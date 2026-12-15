"""WP-B4 Cross-Device Sync B-Path Repositories, HMAC Cursor & MVCC Snapshot Pull."""
from __future__ import annotations

from abc import ABC, abstractmethod
import base64
import copy
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import hmac
import json
import re
from typing import Any, Optional, Sequence

from app.auth_routes import is_db_unavailable_error
from app.config import AppSettings
from app.sync_settled_models import (
    CANONICAL_LOWERCASE_UUID_RE,
    INT64_MAX,
    SyncError,
    canonical_json_bytes_text,
)
from app.sync_settled_repo import (
    InMemorySyncSettledRepository,
    SyncUserCounters,
    _MemPendingStateRow,
    _MemReviewArchiveRow,
    _MemSettingsRow,
    _MemUserSyncState,
    _check_quotas,
    _decode_jsonb_obj,
    _uuid_str,
)
from app.sync_state_models import (
    VALID_B_NAMESPACES,
    VALID_PENDING_SLOTS,
    PendingReplayPutRequest,
    PendingStatePutResponse,
    PendingTrainingPutRequest,
    PullStateResponse,
    ReviewArchivePutRequest,
    ReviewArchivePutResponse,
    SettingsPutRequest,
    SettingsPutResponse,
    SyncPendingStateItem,
    SyncReviewArchiveItem,
    SyncSettingsItem,
    canonical_pending_payload_to_dict,
    canonical_review_archive_payload_to_dict,
    canonical_settings_payload_to_dict,
    retype_pending_payload_from_jsonb,
    retype_review_archive_payload_from_jsonb,
    retype_settings_payload_from_jsonb,
)

# Canonical stage order across GET /sync/state responses and resume cursors
CANONICAL_STAGE_ORDER = ("settings", "pending_states", "review_archives")
_CURSOR_B64URL_RE = re.compile(r"^[A-Za-z0-9_-]+$")
MAX_CURSOR_TOKEN_CHARS = 4096


def _iso_utc(dt: Optional[datetime]) -> Optional[str]:
    if dt is None:
        return None
    return dt.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _b64url_decode(token: str) -> bytes:
    if (
        not token
        or not isinstance(token, str)
        or not token.isascii()
        or _CURSOR_B64URL_RE.fullmatch(token) is None
    ):
        raise ValueError("invalid b64url segment")
    pad_len = (-len(token)) % 4
    return base64.urlsafe_b64decode((token + ("=" * pad_len)).encode("ascii"))


@dataclass(frozen=True)
class _DecodedStateCursor:
    since_state_seq: int
    max_state_seq: int
    at_settled_seq: int
    namespaces: tuple[str, ...]
    stage: str
    last_state_seq: int
    last_key: str


def encode_state_cursor(
    *,
    user_id: str,
    since_state_seq: int,
    max_state_seq: int,
    at_settled_seq: int,
    namespaces: Sequence[str],
    stage: str,
    last_state_seq: int,
    last_key: str,
    settings: AppSettings,
) -> str:
    canonical_ns = [ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces]
    body_obj = {
        "atSettledSeq": at_settled_seq,
        "lastKey": last_key,
        "lastStateSeq": last_state_seq,
        "maxStateSeq": max_state_seq,
        "namespaces": canonical_ns,
        "sinceStateSeq": since_state_seq,
        "stage": stage,
        "uid": user_id,
        "v": 1,
    }
    body_bytes = json.dumps(body_obj, sort_keys=True, separators=(",", ":")).encode("utf-8")
    body_b64 = _b64url_encode(body_bytes)
    sig = hmac.new(settings.effective_sync_cursor_hmac_key(), body_b64.encode("ascii"), hashlib.sha256).digest()
    return f"{body_b64}.{_b64url_encode(sig)}"


def decode_and_verify_state_cursor(
    token: str,
    *,
    user_id: str,
    since_state_seq: int,
    namespaces: Sequence[str],
    at_settled_seq: Optional[int],
    max_state_seq: Optional[int],
    settings: AppSettings,
) -> _DecodedStateCursor:
    if (
        not isinstance(token, str)
        or len(token) > MAX_CURSOR_TOKEN_CHARS
        or not token.isascii()
        or token.count(".") != 1
    ):
        raise SyncError(422, "validation_error", "invalid cursor token format")
    body_b64, sig_b64 = token.split(".", 1)
    if (
        _CURSOR_B64URL_RE.fullmatch(body_b64) is None
        or _CURSOR_B64URL_RE.fullmatch(sig_b64) is None
    ):
        raise SyncError(422, "validation_error", "invalid cursor token format")
    expected_sig = _b64url_encode(
        hmac.new(settings.effective_sync_cursor_hmac_key(), body_b64.encode("ascii"), hashlib.sha256).digest()
    )
    if not hmac.compare_digest(expected_sig, sig_b64):
        raise SyncError(422, "validation_error", "invalid cursor signature")
    try:
        obj = json.loads(_b64url_decode(body_b64).decode("utf-8"))
    except Exception as exc:
        raise SyncError(422, "validation_error", "corrupted cursor payload") from exc
    if not isinstance(obj, dict) or obj.get("v") != 1 or obj.get("uid") != user_id:
        raise SyncError(422, "validation_error", "cursor binding mismatch")

    c_ns = obj.get("namespaces")
    req_ns = [ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces]
    if not isinstance(c_ns, list) or c_ns != req_ns:
        raise SyncError(422, "validation_error", "cursor namespaces mismatch")

    stage = obj.get("stage")
    if not isinstance(stage, str) or stage not in CANONICAL_STAGE_ORDER or stage not in c_ns:
        raise SyncError(422, "validation_error", "cursor stage invalid")

    for int_key in ("sinceStateSeq", "maxStateSeq", "atSettledSeq", "lastStateSeq"):
        iv = obj.get(int_key)
        min_v = 1 if int_key == "lastStateSeq" else 0
        if isinstance(iv, bool) or not isinstance(iv, int) or iv < min_v or iv > INT64_MAX:
            raise SyncError(422, "validation_error", f"cursor.{int_key} out of range")

    if obj["sinceStateSeq"] != since_state_seq:
        raise SyncError(422, "validation_error", "cursor since_state_seq mismatch")
    if max_state_seq is not None and obj["maxStateSeq"] != max_state_seq:
        raise SyncError(422, "validation_error", "cursor max_state_seq mismatch")
    if at_settled_seq is not None and obj["atSettledSeq"] != at_settled_seq:
        raise SyncError(422, "validation_error", "cursor at_settled_seq mismatch")

    last_key = obj.get("lastKey")
    if not isinstance(last_key, str):
        raise SyncError(422, "validation_error", "cursor.lastKey must be string")
    if stage == "settings" and last_key != "settings":
        raise SyncError(422, "validation_error", "cursor.lastKey invalid for settings stage")
    elif stage == "pending_states" and last_key not in VALID_PENDING_SLOTS:
        raise SyncError(422, "validation_error", "cursor.lastKey invalid for pending_states stage")
    elif stage == "review_archives" and CANONICAL_LOWERCASE_UUID_RE.fullmatch(last_key) is None:
        raise SyncError(422, "validation_error", "cursor.lastKey invalid UUID for review_archives stage")

    return _DecodedStateCursor(
        since_state_seq=obj["sinceStateSeq"],
        max_state_seq=obj["maxStateSeq"],
        at_settled_seq=obj["atSettledSeq"],
        namespaces=tuple(c_ns),
        stage=stage,
        last_state_seq=obj["lastStateSeq"],
        last_key=last_key,
    )


def _settings_item_dict(
    *,
    version: int,
    state_seq: int,
    updated_at: datetime,
    payload: dict[str, Any],
) -> dict[str, Any]:
    return {
        "version": int(version),
        "stateSeq": int(state_seq),
        "updatedAt": _iso_utc(updated_at),
        "payload": retype_settings_payload_from_jsonb(payload),
    }


def _archive_item_dict(
    *,
    archive_id: str,
    version: int,
    state_seq: int,
    deleted_at: Optional[datetime],
    updated_at: datetime,
    payload: Optional[dict[str, Any]],
) -> dict[str, Any]:
    return {
        "archiveId": archive_id,
        "version": int(version),
        "stateSeq": int(state_seq),
        "deletedAt": _iso_utc(deleted_at),
        "updatedAt": _iso_utc(updated_at),
        "payload": None if payload is None else retype_review_archive_payload_from_jsonb(payload),
    }


def _pending_item_dict(
    *,
    slot: str,
    version: int,
    state_seq: int,
    training_set_filename: Optional[str],
    training_set_schema_version: Optional[int],
    updated_at: datetime,
    payload: Optional[dict[str, Any]],
) -> dict[str, Any]:
    return {
        "slot": slot,
        "version": int(version),
        "stateSeq": int(state_seq),
        "trainingSetFilename": training_set_filename,
        "trainingSetSchemaVersion": int(training_set_schema_version)
        if training_set_schema_version is not None
        else None,
        "updatedAt": _iso_utc(updated_at),
        "payload": None if payload is None else retype_pending_payload_from_jsonb(slot, payload),
    }


class SyncStateRepository(ABC):
    """Abstract repository interface for WP-B4 Sync State Stream."""

    @abstractmethod
    async def put_settings(
        self,
        user_id: str,
        req: SettingsPutRequest,
        *,
        settings: AppSettings,
    ) -> SettingsPutResponse:
        ...

    @abstractmethod
    async def put_review_archive(
        self,
        user_id: str,
        archive_id: str,
        req: ReviewArchivePutRequest,
        *,
        settings: AppSettings,
    ) -> ReviewArchivePutResponse:
        ...

    @abstractmethod
    async def put_pending_state(
        self,
        user_id: str,
        slot: str,
        req: PendingTrainingPutRequest | PendingReplayPutRequest,
        *,
        settings: AppSettings,
    ) -> PendingStatePutResponse:
        ...

    @abstractmethod
    async def pull_state(
        self,
        user_id: str,
        *,
        since_state_seq: int,
        limit: int,
        namespaces: tuple[str, ...],
        at_settled_seq: Optional[int],
        max_state_seq: Optional[int],
        cursor: Optional[str],
        settings: AppSettings,
    ) -> PullStateResponse:
        ...


class AsyncpgSyncStateRepository(SyncStateRepository):
    """PostgreSQL-backed SyncStateRepository with FOR UPDATE mutations and REPEATABLE READ snapshot pulls."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool

    @staticmethod
    async def _lock_active_user(conn: Any, user_id: str) -> SyncUserCounters:
        row = await conn.fetchrow(
            """
            SELECT status,
                   sync_payload_bytes,
                   sync_live_epochs,
                   sync_total_epochs,
                   sync_live_records,
                   sync_deleted_records,
                   sync_live_trade_ops,
                   sync_deleted_trade_ops,
                   settled_seq_watermark,
                   sync_live_review_archives,
                   sync_total_review_archives,
                   state_seq_watermark
              FROM public.users
             WHERE user_id = $1
             FOR UPDATE
            """,
            user_id,
        )
        if row is None or row["status"] != "active":
            raise SyncError(401, "unauthorized", "user missing or inactive")
        return SyncUserCounters(
            sync_payload_bytes=int(row["sync_payload_bytes"]),
            sync_live_epochs=int(row["sync_live_epochs"]),
            sync_total_epochs=int(row["sync_total_epochs"]),
            sync_live_records=int(row["sync_live_records"]),
            sync_deleted_records=int(row["sync_deleted_records"]),
            sync_live_trade_ops=int(row["sync_live_trade_ops"]),
            sync_deleted_trade_ops=int(row["sync_deleted_trade_ops"]),
            settled_seq_watermark=int(row["settled_seq_watermark"]),
            sync_live_review_archives=int(row["sync_live_review_archives"]),
            sync_total_review_archives=int(row["sync_total_review_archives"]),
            state_seq_watermark=int(row["state_seq_watermark"]),
        )

    @staticmethod
    async def _save_user_b_counters(conn: Any, user_id: str, counters: SyncUserCounters) -> None:
        await conn.execute(
            """
            UPDATE public.users
               SET sync_payload_bytes = $2,
                   sync_live_review_archives = $3,
                   sync_total_review_archives = $4,
                   state_seq_watermark = $5
             WHERE user_id = $1
            """,
            user_id,
            counters.sync_payload_bytes,
            counters.sync_live_review_archives,
            counters.sync_total_review_archives,
            counters.state_seq_watermark,
        )

    @staticmethod
    async def _next_state_seq(conn: Any) -> int:
        return int(await conn.fetchval("SELECT nextval('public.sync_state_seq')"))

    async def put_settings(
        self,
        user_id: str,
        req: SettingsPutRequest,
        *,
        settings: AppSettings,
    ) -> SettingsPutResponse:
        canon_dict = canonical_settings_payload_to_dict(req.payload)
        canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
        if new_bytes > settings.sync_state_max_row_bytes:
            raise SyncError(413, "payload_too_large", "settings payload exceeds single-row limit")
        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction():
                    counters = await self._lock_active_user(conn, user_id)
                    existing = await conn.fetchrow(
                        """
                        SELECT version, state_seq, payload, payload_bytes, updated_at
                          FROM public.sync_user_settings
                         WHERE user_id = $1
                        """,
                        user_id,
                    )
                    if existing is None:
                        if req.expectedVersion != 0:
                            raise SyncError(
                                409,
                                "version_conflict",
                                "expectedVersion must be 0 when settings absent",
                                extra={"currentVersion": 0, "current": None},
                            )
                        next_c = _check_quotas(counters, settings, delta_bytes=new_bytes)
                        b_seq = await self._next_state_seq(conn)
                        updated = await conn.fetchval(
                            """
                            INSERT INTO public.sync_user_settings (
                                user_id, version, state_seq, payload, payload_bytes, updated_at
                            ) VALUES ($1, 1, $2, $3::jsonb, $4, NOW())
                            RETURNING updated_at
                            """,
                            user_id,
                            b_seq,
                            canon_text,
                            new_bytes,
                        )
                        next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                        await self._save_user_b_counters(conn, user_id, next_c)
                        return SettingsPutResponse(
                            version=1,
                            stateSeq=b_seq,
                            updatedAt=_iso_utc(updated),
                            changed=True,
                            settledSeqWatermark=next_c.settled_seq_watermark,
                            stateSeqWatermark=next_c.state_seq_watermark,
                            payload=retype_settings_payload_from_jsonb(json.loads(canon_text)),
                        )

                    cur_ver = int(existing["version"])
                    if req.expectedVersion != cur_ver:
                        cur_snap = _settings_item_dict(
                            version=cur_ver,
                            state_seq=int(existing["state_seq"]),
                            updated_at=existing["updated_at"],
                            payload=_decode_jsonb_obj(existing["payload"]),
                        )
                        raise SyncError(
                            409,
                            "version_conflict",
                            "settings version mismatch",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    old_bytes = int(existing["payload_bytes"])
                    next_c = _check_quotas(counters, settings, delta_bytes=new_bytes - old_bytes)
                    b_seq = await self._next_state_seq(conn)
                    new_ver = cur_ver + 1
                    updated = await conn.fetchval(
                        """
                        UPDATE public.sync_user_settings
                           SET version = $2,
                               state_seq = $3,
                               payload = $4::jsonb,
                               payload_bytes = $5,
                               updated_at = NOW()
                         WHERE user_id = $1
                        RETURNING updated_at
                        """,
                        user_id,
                        new_ver,
                        b_seq,
                        canon_text,
                        new_bytes,
                    )
                    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                    await self._save_user_b_counters(conn, user_id, next_c)
                    return SettingsPutResponse(
                        version=new_ver,
                        stateSeq=b_seq,
                        updatedAt=_iso_utc(updated),
                        changed=True,
                        settledSeqWatermark=next_c.settled_seq_watermark,
                        stateSeqWatermark=next_c.state_seq_watermark,
                        payload=retype_settings_payload_from_jsonb(json.loads(canon_text)),
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise

    async def put_review_archive(
        self,
        user_id: str,
        archive_id: str,
        req: ReviewArchivePutRequest,
        *,
        settings: AppSettings,
    ) -> ReviewArchivePutResponse:
        if CANONICAL_LOWERCASE_UUID_RE.fullmatch(archive_id) is None:
            raise SyncError(422, "validation_error", "archive_id must be canonical lowercase UUID")
        canon_text = ""
        new_bytes = 0
        if req.payload is not None:
            canon_dict = canonical_review_archive_payload_to_dict(req.payload)
            canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
            if new_bytes > settings.sync_state_max_row_bytes:
                raise SyncError(413, "payload_too_large", "review archive payload exceeds single-row limit")

        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction():
                    counters = await self._lock_active_user(conn, user_id)
                    existing = await conn.fetchrow(
                        """
                        SELECT version, state_seq, payload, payload_bytes, updated_at, deleted_at
                          FROM public.sync_review_archives
                         WHERE user_id = $1 AND archive_id = $2::uuid
                        """,
                        user_id,
                        archive_id,
                    )
                    cur_ver = int(existing["version"]) if existing is not None else 0
                    cur_snap = (
                        _archive_item_dict(
                            archive_id=archive_id,
                            version=cur_ver,
                            state_seq=int(existing["state_seq"]),
                            deleted_at=existing["deleted_at"],
                            updated_at=existing["updated_at"],
                            payload=_decode_jsonb_obj(existing["payload"]) if existing["payload"] is not None else None,
                        )
                        if existing is not None
                        else None
                    )

                    if req.payload is None:
                        is_tomb = await conn.fetchval(
                            """
                            SELECT EXISTS (
                                SELECT 1 FROM public.sync_deleted_identities
                                 WHERE user_id = $1 AND entity_type = 'record' AND entity_id = $2::uuid
                            )
                            """,
                            user_id,
                            archive_id,
                        )
                        if existing is None:
                            if bool(is_tomb) or req.expectedVersion == 0:
                                return ReviewArchivePutResponse(
                                    archiveId=archive_id,
                                    version=0,
                                    stateSeq=None,
                                    deletedAt=None,
                                    updatedAt=None,
                                    changed=False,
                                    settledSeqWatermark=counters.settled_seq_watermark,
                                    stateSeqWatermark=counters.state_seq_watermark,
                                    payload=None,
                                )
                            raise SyncError(
                                409,
                                "version_conflict",
                                "expectedVersion must be 0 when review archive absent",
                                extra={"currentVersion": 0, "current": None},
                            )
                        if existing["deleted_at"] is not None:
                            if req.expectedVersion in (cur_ver, cur_ver - 1):
                                return ReviewArchivePutResponse(
                                    archiveId=archive_id,
                                    version=cur_ver,
                                    stateSeq=int(existing["state_seq"]),
                                    deletedAt=_iso_utc(existing["deleted_at"]),
                                    updatedAt=_iso_utc(existing["updated_at"]),
                                    changed=False,
                                    settledSeqWatermark=counters.settled_seq_watermark,
                                    stateSeqWatermark=counters.state_seq_watermark,
                                    payload=None,
                                )
                            raise SyncError(
                                409,
                                "version_conflict",
                                "review archive version conflict",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                        # Live -> Tombstoned
                        if req.expectedVersion != cur_ver:
                            raise SyncError(
                                409,
                                "version_conflict",
                                "review archive version conflict",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                        old_bytes = int(existing["payload_bytes"])
                        next_c = _check_quotas(
                            counters,
                            settings,
                            delta_bytes=-old_bytes,
                            delta_live_review_archives=-1,
                        )
                        b_seq = await self._next_state_seq(conn)
                        new_ver = cur_ver + 1
                        row_ts = await conn.fetchrow(
                            """
                            UPDATE public.sync_review_archives
                               SET version = $3,
                                   state_seq = $4,
                                   payload = NULL,
                                   payload_bytes = 0,
                                   updated_at = NOW(),
                                   deleted_at = NOW()
                             WHERE user_id = $1 AND archive_id = $2::uuid
                            RETURNING updated_at, deleted_at
                            """,
                            user_id,
                            archive_id,
                            new_ver,
                            b_seq,
                        )
                        next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                        await self._save_user_b_counters(conn, user_id, next_c)
                        return ReviewArchivePutResponse(
                            archiveId=archive_id,
                            version=new_ver,
                            stateSeq=b_seq,
                            deletedAt=_iso_utc(row_ts["deleted_at"]),
                            updatedAt=_iso_utc(row_ts["updated_at"]),
                            changed=True,
                            settledSeqWatermark=next_c.settled_seq_watermark,
                            stateSeqWatermark=next_c.state_seq_watermark,
                            payload=None,
                        )

                    # Live Upsert: run settled preconditions BEFORE CAS
                    is_tomb = await conn.fetchval(
                        """
                        SELECT EXISTS (
                            SELECT 1 FROM public.sync_deleted_identities
                             WHERE user_id = $1 AND entity_type = 'record' AND entity_id = $2::uuid
                        )
                        """,
                        user_id,
                        archive_id,
                    )
                    if bool(is_tomb):
                        raise SyncError(
                            409,
                            "settled_record_deleted",
                            "settled record was deleted",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    has_settled = await conn.fetchval(
                        """
                        SELECT EXISTS (
                            SELECT 1 FROM public.sync_training_records
                             WHERE user_id = $1 AND record_id = $2::uuid
                        )
                        """,
                        user_id,
                        archive_id,
                    )
                    if not bool(has_settled):
                        raise SyncError(
                            409,
                            "settled_record_not_found",
                            "referenced settled record not synced",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )

                    if existing is None:
                        if req.expectedVersion != 0:
                            raise SyncError(
                                409,
                                "version_conflict",
                                "expectedVersion must be 0 when review archive absent",
                                extra={"currentVersion": 0, "current": None},
                            )
                        next_c = _check_quotas(
                            counters,
                            settings,
                            delta_bytes=new_bytes,
                            delta_live_review_archives=1,
                            delta_total_review_archives=1,
                        )
                        b_seq = await self._next_state_seq(conn)
                        updated = await conn.fetchval(
                            """
                            INSERT INTO public.sync_review_archives (
                                user_id, archive_id, version, state_seq, payload, payload_bytes, created_at, updated_at, deleted_at
                            ) VALUES ($1, $2::uuid, 1, $3, $4::jsonb, $5, NOW(), NOW(), NULL)
                            RETURNING updated_at
                            """,
                            user_id,
                            archive_id,
                            b_seq,
                            canon_text,
                            new_bytes,
                        )
                        next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                        await self._save_user_b_counters(conn, user_id, next_c)
                        return ReviewArchivePutResponse(
                            archiveId=archive_id,
                            version=1,
                            stateSeq=b_seq,
                            deletedAt=None,
                            updatedAt=_iso_utc(updated),
                            changed=True,
                            settledSeqWatermark=next_c.settled_seq_watermark,
                            stateSeqWatermark=next_c.state_seq_watermark,
                            payload=retype_review_archive_payload_from_jsonb(json.loads(canon_text)),
                        )

                    if req.expectedVersion != cur_ver:
                        raise SyncError(
                            409,
                            "version_conflict",
                            "review archive version conflict",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    was_tombstoned = existing["deleted_at"] is not None
                    old_bytes = int(existing["payload_bytes"])
                    next_c = _check_quotas(
                        counters,
                        settings,
                        delta_bytes=new_bytes - old_bytes,
                        delta_live_review_archives=1 if was_tombstoned else 0,
                    )
                    b_seq = await self._next_state_seq(conn)
                    new_ver = cur_ver + 1
                    updated = await conn.fetchval(
                        """
                        UPDATE public.sync_review_archives
                           SET version = $3,
                               state_seq = $4,
                               payload = $5::jsonb,
                               payload_bytes = $6,
                               updated_at = NOW(),
                               deleted_at = NULL
                         WHERE user_id = $1 AND archive_id = $2::uuid
                        RETURNING updated_at
                        """,
                        user_id,
                        archive_id,
                        new_ver,
                        b_seq,
                        canon_text,
                        new_bytes,
                    )
                    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                    await self._save_user_b_counters(conn, user_id, next_c)
                    return ReviewArchivePutResponse(
                        archiveId=archive_id,
                        version=new_ver,
                        stateSeq=b_seq,
                        deletedAt=None,
                        updatedAt=_iso_utc(updated),
                        changed=True,
                        settledSeqWatermark=next_c.settled_seq_watermark,
                        stateSeqWatermark=next_c.state_seq_watermark,
                        payload=retype_review_archive_payload_from_jsonb(json.loads(canon_text)),
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise

    async def put_pending_state(
        self,
        user_id: str,
        slot: str,
        req: PendingTrainingPutRequest | PendingReplayPutRequest,
        *,
        settings: AppSettings,
    ) -> PendingStatePutResponse:
        if slot not in VALID_PENDING_SLOTS:
            raise SyncError(422, "validation_error", f"invalid slot: {slot!r}")
        canon_text = ""
        new_bytes = 0
        ts_filename: Optional[str] = None
        ts_schema_ver: Optional[int] = None
        if req.payload is not None:
            canon_dict = canonical_pending_payload_to_dict(slot, req.payload)
            canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
            if new_bytes > settings.sync_state_max_row_bytes:
                raise SyncError(413, "payload_too_large", "pending state payload exceeds single-row limit")
            ts_filename = req.payload.trainingSetFilename
            ts_schema_ver = req.payload.trainingSetSchemaVersion

        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction():
                    counters = await self._lock_active_user(conn, user_id)
                    existing = await conn.fetchrow(
                        """
                        SELECT version, state_seq, payload, training_set_filename,
                               training_set_schema_version, payload_bytes, updated_at
                          FROM public.sync_pending_states
                         WHERE user_id = $1 AND slot = $2
                        """,
                        user_id,
                        slot,
                    )
                    cur_ver = int(existing["version"]) if existing is not None else 0
                    cur_snap = (
                        _pending_item_dict(
                            slot=slot,
                            version=cur_ver,
                            state_seq=int(existing["state_seq"]),
                            training_set_filename=existing["training_set_filename"],
                            training_set_schema_version=existing["training_set_schema_version"],
                            updated_at=existing["updated_at"],
                            payload=_decode_jsonb_obj(existing["payload"]) if existing["payload"] is not None else None,
                        )
                        if existing is not None
                        else None
                    )

                    if req.payload is None:
                        if existing is None:
                            if req.expectedVersion == 0:
                                return PendingStatePutResponse(
                                    slot=slot,
                                    version=0,
                                    stateSeq=None,
                                    trainingSetFilename=None,
                                    trainingSetSchemaVersion=None,
                                    updatedAt=None,
                                    changed=False,
                                    settledSeqWatermark=counters.settled_seq_watermark,
                                    stateSeqWatermark=counters.state_seq_watermark,
                                    payload=None,
                                )
                            raise SyncError(
                                409,
                                "version_conflict",
                                "expectedVersion must be 0 when pending state absent",
                                extra={"currentVersion": 0, "current": None},
                            )
                        if existing["payload"] is None:
                            if req.expectedVersion in (cur_ver, cur_ver - 1):
                                return PendingStatePutResponse(
                                    slot=slot,
                                    version=cur_ver,
                                    stateSeq=int(existing["state_seq"]),
                                    trainingSetFilename=None,
                                    trainingSetSchemaVersion=None,
                                    updatedAt=_iso_utc(existing["updated_at"]),
                                    changed=False,
                                    settledSeqWatermark=counters.settled_seq_watermark,
                                    stateSeqWatermark=counters.state_seq_watermark,
                                    payload=None,
                                )
                            raise SyncError(
                                409,
                                "version_conflict",
                                "pending state version conflict",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                        # Live -> Cleared
                        if req.expectedVersion != cur_ver:
                            raise SyncError(
                                409,
                                "version_conflict",
                                "pending state version conflict",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                        old_bytes = int(existing["payload_bytes"])
                        next_c = _check_quotas(counters, settings, delta_bytes=-old_bytes)
                        b_seq = await self._next_state_seq(conn)
                        new_ver = cur_ver + 1
                        updated = await conn.fetchval(
                            """
                            UPDATE public.sync_pending_states
                               SET version = $3,
                                   state_seq = $4,
                                   payload = NULL,
                                   training_set_filename = NULL,
                                   training_set_schema_version = NULL,
                                   payload_bytes = 0,
                                   updated_at = NOW()
                             WHERE user_id = $1 AND slot = $2
                            RETURNING updated_at
                            """,
                            user_id,
                            slot,
                            new_ver,
                            b_seq,
                        )
                        next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                        await self._save_user_b_counters(conn, user_id, next_c)
                        return PendingStatePutResponse(
                            slot=slot,
                            version=new_ver,
                            stateSeq=b_seq,
                            trainingSetFilename=None,
                            trainingSetSchemaVersion=None,
                            updatedAt=_iso_utc(updated),
                            changed=True,
                            settledSeqWatermark=next_c.settled_seq_watermark,
                            stateSeqWatermark=next_c.state_seq_watermark,
                            payload=None,
                        )

                    # Live Upsert: run settled precondition BEFORE CAS
                    if slot == "pending_replay":
                        rec_id = req.payload.recordClientId  # type: ignore[union-attr]
                        is_tomb = await conn.fetchval(
                            """
                            SELECT EXISTS (
                                SELECT 1 FROM public.sync_deleted_identities
                                 WHERE user_id = $1 AND entity_type = 'record' AND entity_id = $2::uuid
                            )
                            """,
                            user_id,
                            rec_id,
                        )
                        if bool(is_tomb):
                            raise SyncError(
                                409,
                                "settled_record_deleted",
                                "settled record was deleted",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                        has_rec = await conn.fetchval(
                            """
                            SELECT EXISTS (
                                SELECT 1 FROM public.sync_training_records
                                 WHERE user_id = $1 AND record_id = $2::uuid
                            )
                            """,
                            user_id,
                            rec_id,
                        )
                        if not bool(has_rec):
                            raise SyncError(
                                409,
                                "settled_record_not_found",
                                "referenced settled record not synced",
                                extra={"currentVersion": cur_ver, "current": cur_snap},
                            )
                    else:
                        ep_id = req.payload.epochClientId  # type: ignore[union-attr]
                        ep_rev = req.payload.epochRevision  # type: ignore[union-attr]
                        if ep_id is not None:
                            is_ep_tomb = await conn.fetchval(
                                """
                                SELECT EXISTS (
                                    SELECT 1 FROM public.sync_deleted_identities
                                     WHERE user_id = $1 AND entity_type = 'epoch' AND entity_id = $2::uuid
                                )
                                """,
                                user_id,
                                ep_id,
                            )
                            if bool(is_ep_tomb):
                                raise SyncError(
                                    409,
                                    "settled_record_deleted",
                                    "referenced epoch was deleted",
                                    extra={"currentVersion": cur_ver, "current": cur_snap},
                                )
                            ep_row = await conn.fetchrow(
                                """
                                SELECT status, revision, deleted_at
                                  FROM public.sync_training_epochs
                                 WHERE user_id = $1 AND epoch_id = $2::uuid
                                """,
                                user_id,
                                ep_id,
                            )
                            if ep_row is None or ep_row["deleted_at"] is not None:
                                raise SyncError(
                                    409,
                                    "epoch_not_found",
                                    "referenced epoch not synced",
                                    extra={"currentVersion": cur_ver, "current": cur_snap},
                                )
                            if ep_row["status"] != "active":
                                raise SyncError(
                                    409,
                                    "epoch_not_active",
                                    "referenced epoch is archived",
                                    extra={"currentVersion": cur_ver, "current": cur_snap},
                                )
                            if int(ep_row["revision"]) != ep_rev:
                                raise SyncError(
                                    409,
                                    "stale_epoch_revision",
                                    "pending training epochRevision mismatches server active epoch",
                                    extra={"currentVersion": cur_ver, "current": cur_snap},
                                )

                    if existing is None:
                        if req.expectedVersion != 0:
                            raise SyncError(
                                409,
                                "version_conflict",
                                "expectedVersion must be 0 when pending state absent",
                                extra={"currentVersion": 0, "current": None},
                            )
                        next_c = _check_quotas(counters, settings, delta_bytes=new_bytes)
                        b_seq = await self._next_state_seq(conn)
                        updated = await conn.fetchval(
                            """
                            INSERT INTO public.sync_pending_states (
                                user_id, slot, version, state_seq, payload,
                                training_set_filename, training_set_schema_version, payload_bytes, updated_at
                            ) VALUES ($1, $2, 1, $3, $4::jsonb, $5, $6, $7, NOW())
                            RETURNING updated_at
                            """,
                            user_id,
                            slot,
                            b_seq,
                            canon_text,
                            ts_filename,
                            ts_schema_ver,
                            new_bytes,
                        )
                        next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                        await self._save_user_b_counters(conn, user_id, next_c)
                        return PendingStatePutResponse(
                            slot=slot,
                            version=1,
                            stateSeq=b_seq,
                            trainingSetFilename=ts_filename,
                            trainingSetSchemaVersion=ts_schema_ver,
                            updatedAt=_iso_utc(updated),
                            changed=True,
                            settledSeqWatermark=next_c.settled_seq_watermark,
                            stateSeqWatermark=next_c.state_seq_watermark,
                            payload=retype_pending_payload_from_jsonb(slot, json.loads(canon_text)),
                        )

                    if req.expectedVersion != cur_ver:
                        raise SyncError(
                            409,
                            "version_conflict",
                            "pending state version conflict",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    old_bytes = int(existing["payload_bytes"])
                    next_c = _check_quotas(counters, settings, delta_bytes=new_bytes - old_bytes)
                    b_seq = await self._next_state_seq(conn)
                    new_ver = cur_ver + 1
                    updated = await conn.fetchval(
                        """
                        UPDATE public.sync_pending_states
                           SET version = $3,
                               state_seq = $4,
                               payload = $5::jsonb,
                               training_set_filename = $6,
                               training_set_schema_version = $7,
                               payload_bytes = $8,
                               updated_at = NOW()
                         WHERE user_id = $1 AND slot = $2
                        RETURNING updated_at
                        """,
                        user_id,
                        slot,
                        new_ver,
                        b_seq,
                        canon_text,
                        ts_filename,
                        ts_schema_ver,
                        new_bytes,
                    )
                    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                    await self._save_user_b_counters(conn, user_id, next_c)
                    return PendingStatePutResponse(
                        slot=slot,
                        version=new_ver,
                        stateSeq=b_seq,
                        trainingSetFilename=ts_filename,
                        trainingSetSchemaVersion=ts_schema_ver,
                        updatedAt=_iso_utc(updated),
                        changed=True,
                        settledSeqWatermark=next_c.settled_seq_watermark,
                        stateSeqWatermark=next_c.state_seq_watermark,
                        payload=retype_pending_payload_from_jsonb(slot, json.loads(canon_text)),
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise

    async def pull_state(
        self,
        user_id: str,
        *,
        since_state_seq: int,
        limit: int,
        namespaces: tuple[str, ...],
        at_settled_seq: Optional[int],
        max_state_seq: Optional[int],
        cursor: Optional[str],
        settings: AppSettings,
    ) -> PullStateResponse:
        # Step 1: 422 cursor validation BEFORE snapshot txn / watermark checks
        decoded_cursor: Optional[_DecodedStateCursor] = None
        if cursor is not None:
            decoded_cursor = decode_and_verify_state_cursor(
                cursor,
                user_id=user_id,
                since_state_seq=since_state_seq,
                namespaces=namespaces,
                at_settled_seq=at_settled_seq,
                max_state_seq=max_state_seq,
                settings=settings,
            )

        selected_ns = tuple(ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces)
        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction(isolation="repeatable_read"):
                    user_row = await conn.fetchrow(
                        """
                        SELECT status, settled_seq_watermark, state_seq_watermark
                          FROM public.users
                         WHERE user_id = $1
                        """,
                        user_id,
                    )
                    if user_row is None or user_row["status"] != "active":
                        raise SyncError(401, "unauthorized", "user missing or inactive")
                    a_wm = int(user_row["settled_seq_watermark"])
                    b_wm = int(user_row["state_seq_watermark"])

                    if decoded_cursor is None:
                        if at_settled_seq is not None and at_settled_seq != a_wm:
                            raise SyncError(
                                409,
                                "snapshot_expired",
                                "settled watermark changed",
                                extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                            )
                        if max_state_seq is not None and b_wm > max_state_seq:
                            raise SyncError(
                                409,
                                "snapshot_expired",
                                "state watermark exceeded max_state_seq",
                                extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                            )
                        snapshot_max_seq = b_wm
                        snapshot_settled_seq = a_wm
                    else:
                        if a_wm != decoded_cursor.at_settled_seq or b_wm != decoded_cursor.max_state_seq:
                            raise SyncError(
                                409,
                                "snapshot_expired",
                                "cross-stream snapshot expired during pagination",
                                extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                            )
                        snapshot_max_seq = decoded_cursor.max_state_seq
                        snapshot_settled_seq = decoded_cursor.at_settled_seq

                    emitted: list[tuple[str, int, str, Any]] = []
                    remaining = limit + 1
                    cursor_stage_idx = (
                        CANONICAL_STAGE_ORDER.index(decoded_cursor.stage) if decoded_cursor is not None else -1
                    )

                    for stage in selected_ns:
                        if remaining <= 0:
                            break
                        stage_idx = CANONICAL_STAGE_ORDER.index(stage)
                        if decoded_cursor is not None and stage_idx < cursor_stage_idx:
                            continue

                        if stage == "settings":
                            if decoded_cursor is not None and decoded_cursor.stage == "settings":
                                continue
                            s_row = await conn.fetchrow(
                                """
                                SELECT version, state_seq, payload, updated_at
                                  FROM public.sync_user_settings
                                 WHERE user_id = $1
                                   AND state_seq > $2
                                   AND state_seq <= $3
                                """,
                                user_id,
                                since_state_seq,
                                snapshot_max_seq,
                            )
                            if s_row is not None:
                                s_seq = int(s_row["state_seq"])
                                item = SyncSettingsItem.model_validate(
                                    _settings_item_dict(
                                        version=int(s_row["version"]),
                                        state_seq=s_seq,
                                        updated_at=s_row["updated_at"],
                                        payload=_decode_jsonb_obj(s_row["payload"]),
                                    )
                                )
                                emitted.append(("settings", s_seq, "settings", item))
                                remaining -= 1

                        elif stage == "pending_states":
                            if decoded_cursor is not None and decoded_cursor.stage == "pending_states":
                                p_rows = await conn.fetch(
                                    """
                                    SELECT slot, version, state_seq, payload,
                                           training_set_filename, training_set_schema_version, updated_at
                                      FROM public.sync_pending_states
                                     WHERE user_id = $1
                                       AND state_seq > $2
                                       AND state_seq <= $3
                                       AND (state_seq > $4 OR (state_seq = $4 AND slot > $5))
                                     ORDER BY state_seq ASC, slot ASC
                                     LIMIT $6
                                    """,
                                    user_id,
                                    since_state_seq,
                                    snapshot_max_seq,
                                    decoded_cursor.last_state_seq,
                                    decoded_cursor.last_key,
                                    remaining,
                                )
                            else:
                                p_rows = await conn.fetch(
                                    """
                                    SELECT slot, version, state_seq, payload,
                                           training_set_filename, training_set_schema_version, updated_at
                                      FROM public.sync_pending_states
                                     WHERE user_id = $1
                                       AND state_seq > $2
                                       AND state_seq <= $3
                                     ORDER BY state_seq ASC, slot ASC
                                     LIMIT $4
                                    """,
                                    user_id,
                                    since_state_seq,
                                    snapshot_max_seq,
                                    remaining,
                                )
                            for pr in p_rows:
                                p_seq = int(pr["state_seq"])
                                p_slot = str(pr["slot"])
                                item = SyncPendingStateItem.model_validate(
                                    _pending_item_dict(
                                        slot=p_slot,
                                        version=int(pr["version"]),
                                        state_seq=p_seq,
                                        training_set_filename=pr["training_set_filename"],
                                        training_set_schema_version=pr["training_set_schema_version"],
                                        updated_at=pr["updated_at"],
                                        payload=_decode_jsonb_obj(pr["payload"]) if pr["payload"] is not None else None,
                                    )
                                )
                                emitted.append(("pending_states", p_seq, p_slot, item))
                                remaining -= 1

                        elif stage == "review_archives":
                            if decoded_cursor is not None and decoded_cursor.stage == "review_archives":
                                a_rows = await conn.fetch(
                                    """
                                    SELECT archive_id, version, state_seq, payload, updated_at, deleted_at
                                      FROM public.sync_review_archives
                                     WHERE user_id = $1
                                       AND state_seq > $2
                                       AND state_seq <= $3
                                       AND (state_seq > $4 OR (state_seq = $4 AND archive_id > $5::uuid))
                                     ORDER BY state_seq ASC, archive_id ASC
                                     LIMIT $6
                                    """,
                                    user_id,
                                    since_state_seq,
                                    snapshot_max_seq,
                                    decoded_cursor.last_state_seq,
                                    decoded_cursor.last_key,
                                    remaining,
                                )
                            else:
                                a_rows = await conn.fetch(
                                    """
                                    SELECT archive_id, version, state_seq, payload, updated_at, deleted_at
                                      FROM public.sync_review_archives
                                     WHERE user_id = $1
                                       AND state_seq > $2
                                       AND state_seq <= $3
                                     ORDER BY state_seq ASC, archive_id ASC
                                     LIMIT $4
                                    """,
                                    user_id,
                                    since_state_seq,
                                    snapshot_max_seq,
                                    remaining,
                                )
                            for ar in a_rows:
                                a_seq = int(ar["state_seq"])
                                aid = _uuid_str(ar["archive_id"])
                                item = SyncReviewArchiveItem.model_validate(
                                    _archive_item_dict(
                                        archive_id=aid,
                                        version=int(ar["version"]),
                                        state_seq=a_seq,
                                        deleted_at=ar["deleted_at"],
                                        updated_at=ar["updated_at"],
                                        payload=_decode_jsonb_obj(ar["payload"]) if ar["payload"] is not None else None,
                                    )
                                )
                                emitted.append(("review_archives", a_seq, aid, item))
                                remaining -= 1

                    has_more = len(emitted) > limit
                    page_items = emitted[:limit]
                    next_cursor: Optional[str] = None
                    if has_more and page_items:
                        last_stage, last_seq, last_key, _ = page_items[-1]
                        next_cursor = encode_state_cursor(
                            user_id=user_id,
                            since_state_seq=since_state_seq,
                            max_state_seq=snapshot_max_seq,
                            at_settled_seq=snapshot_settled_seq,
                            namespaces=selected_ns,
                            stage=last_stage,
                            last_state_seq=last_seq,
                            last_key=last_key,
                            settings=settings,
                        )

                    out_settings: Optional[SyncSettingsItem] = None
                    out_pending: list[SyncPendingStateItem] = []
                    out_archives: list[SyncReviewArchiveItem] = []
                    for stg, _, _, item in page_items:
                        if stg == "settings":
                            out_settings = item
                        elif stg == "pending_states":
                            out_pending.append(item)
                        elif stg == "review_archives":
                            out_archives.append(item)

                    all_ns = set(selected_ns) == set(VALID_B_NAMESPACES)
                    commit_seq = (
                        max(since_state_seq, snapshot_max_seq) if (not has_more and all_ns) else None
                    )
                    return PullStateResponse(
                        settings=out_settings,
                        pendingStates=out_pending,
                        reviewArchives=out_archives,
                        hasMore=has_more,
                        nextCursor=next_cursor,
                        latestStateSeq=b_wm,
                        settledSeqWatermark=a_wm,
                        snapshotMaxStateSeq=snapshot_max_seq,
                        commitStateSeq=commit_seq,
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise


class InMemorySyncStateRepository(SyncStateRepository):
    """Thread-safe in-memory SyncStateRepository sharing lock and unified state with Auth + Settled repos."""

    def __init__(
        self,
        *,
        auth_repo: Any,
        settled_repo: Optional[InMemorySyncSettledRepository] = None,
    ) -> None:
        self._auth_repo = auth_repo
        self._settled_repo = settled_repo
        self._lock = auth_repo._lock
        self._fallback_states: dict[str, _MemUserSyncState] = {}
        self._fallback_b_seq = 0
        if hasattr(auth_repo, "attach_sync_state_repo"):
            auth_repo.attach_sync_state_repo(self)

    def purge_user_unlocked(self, user_id: str) -> None:
        self._fallback_states.pop(user_id, None)
        if self._settled_repo is not None:
            self._settled_repo.purge_user_unlocked(user_id)

    def has_any_rows_for_user(self, user_id: str) -> bool:
        with self._lock:
            st = (
                self._settled_repo.peek_user_state_unlocked(user_id)
                if self._settled_repo is not None
                else self._fallback_states.get(user_id)
            )
            if st is None:
                return False
            return bool(st.settings_row is not None or st.review_archives or st.pending_states)

    def get_seq_counter(self) -> int:
        with self._lock:
            if self._settled_repo is not None:
                return self._settled_repo.peek_b_seq_counter_unlocked()
            return self._fallback_b_seq

    def _get_or_create_state_unlocked(self, user_id: str) -> _MemUserSyncState:
        if self._settled_repo is not None:
            return self._settled_repo.get_or_create_user_state_unlocked(user_id)
        return self._fallback_states.setdefault(user_id, _MemUserSyncState())

    def _peek_state_unlocked(self, user_id: str) -> Optional[_MemUserSyncState]:
        if self._settled_repo is not None:
            return self._settled_repo.peek_user_state_unlocked(user_id)
        return self._fallback_states.get(user_id)

    def _alloc_b_seq_unlocked(self) -> int:
        if self._settled_repo is not None:
            return self._settled_repo.allocate_b_seq_unlocked()
        self._fallback_b_seq += 1
        return self._fallback_b_seq

    def _require_active_user_unlocked(self, user_id: str) -> None:
        if not self._auth_repo.is_user_active_sync(user_id):
            raise SyncError(401, "unauthorized", "user missing or inactive")

    async def put_settings(
        self,
        user_id: str,
        req: SettingsPutRequest,
        *,
        settings: AppSettings,
    ) -> SettingsPutResponse:
        canon_dict = canonical_settings_payload_to_dict(req.payload)
        canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
        if new_bytes > settings.sync_state_max_row_bytes:
            raise SyncError(413, "payload_too_large", "settings payload exceeds single-row limit")
        now = datetime.now(timezone.utc)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            existing = st.settings_row
            stored_payload = json.loads(canon_text)
            if existing is None:
                if req.expectedVersion != 0:
                    raise SyncError(
                        409,
                        "version_conflict",
                        "expectedVersion must be 0 when settings absent",
                        extra={"currentVersion": 0, "current": None},
                    )
                next_c = _check_quotas(st.counters, settings, delta_bytes=new_bytes)
                b_seq = self._alloc_b_seq_unlocked()
                st.settings_row = _MemSettingsRow(
                    version=1,
                    state_seq=b_seq,
                    payload=stored_payload,
                    payload_bytes=new_bytes,
                    updated_at=now,
                )
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return SettingsPutResponse(
                    version=1,
                    stateSeq=b_seq,
                    updatedAt=_iso_utc(now),
                    changed=True,
                    settledSeqWatermark=next_c.settled_seq_watermark,
                    stateSeqWatermark=next_c.state_seq_watermark,
                    payload=retype_settings_payload_from_jsonb(stored_payload),
                )

            if req.expectedVersion != existing.version:
                cur_snap = _settings_item_dict(
                    version=existing.version,
                    state_seq=existing.state_seq,
                    updated_at=existing.updated_at,
                    payload=existing.payload,
                )
                raise SyncError(
                    409,
                    "version_conflict",
                    "settings version mismatch",
                    extra={"currentVersion": existing.version, "current": cur_snap},
                )
            next_c = _check_quotas(st.counters, settings, delta_bytes=new_bytes - existing.payload_bytes)
            b_seq = self._alloc_b_seq_unlocked()
            existing.version += 1
            existing.state_seq = b_seq
            existing.payload = stored_payload
            existing.payload_bytes = new_bytes
            existing.updated_at = now
            next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
            st.counters = next_c
            return SettingsPutResponse(
                version=existing.version,
                stateSeq=b_seq,
                updatedAt=_iso_utc(now),
                changed=True,
                settledSeqWatermark=next_c.settled_seq_watermark,
                stateSeqWatermark=next_c.state_seq_watermark,
                payload=retype_settings_payload_from_jsonb(stored_payload),
            )

    async def put_review_archive(
        self,
        user_id: str,
        archive_id: str,
        req: ReviewArchivePutRequest,
        *,
        settings: AppSettings,
    ) -> ReviewArchivePutResponse:
        if CANONICAL_LOWERCASE_UUID_RE.fullmatch(archive_id) is None:
            raise SyncError(422, "validation_error", "archive_id must be canonical lowercase UUID")
        canon_text = ""
        new_bytes = 0
        if req.payload is not None:
            canon_dict = canonical_review_archive_payload_to_dict(req.payload)
            canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
            if new_bytes > settings.sync_state_max_row_bytes:
                raise SyncError(413, "payload_too_large", "review archive payload exceeds single-row limit")

        now = datetime.now(timezone.utc)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            existing = st.review_archives.get(archive_id)
            cur_ver = existing.version if existing is not None else 0
            cur_snap = (
                _archive_item_dict(
                    archive_id=archive_id,
                    version=existing.version,
                    state_seq=existing.state_seq,
                    deleted_at=existing.deleted_at,
                    updated_at=existing.updated_at,
                    payload=existing.payload,
                )
                if existing is not None
                else None
            )

            is_tomb = ("record", archive_id) in st.deleted
            if req.payload is None:
                if existing is None:
                    if is_tomb or req.expectedVersion == 0:
                        return ReviewArchivePutResponse(
                            archiveId=archive_id,
                            version=0,
                            stateSeq=None,
                            deletedAt=None,
                            updatedAt=None,
                            changed=False,
                            settledSeqWatermark=st.counters.settled_seq_watermark,
                            stateSeqWatermark=st.counters.state_seq_watermark,
                            payload=None,
                        )
                    raise SyncError(
                        409,
                        "version_conflict",
                        "expectedVersion must be 0 when review archive absent",
                        extra={"currentVersion": 0, "current": None},
                    )
                if existing.deleted_at is not None:
                    if req.expectedVersion in (cur_ver, cur_ver - 1):
                        return ReviewArchivePutResponse(
                            archiveId=archive_id,
                            version=cur_ver,
                            stateSeq=existing.state_seq,
                            deletedAt=_iso_utc(existing.deleted_at),
                            updatedAt=_iso_utc(existing.updated_at),
                            changed=False,
                            settledSeqWatermark=st.counters.settled_seq_watermark,
                            stateSeqWatermark=st.counters.state_seq_watermark,
                            payload=None,
                        )
                    raise SyncError(
                        409,
                        "version_conflict",
                        "review archive version conflict",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
                if req.expectedVersion != cur_ver:
                    raise SyncError(
                        409,
                        "version_conflict",
                        "review archive version conflict",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
                next_c = _check_quotas(
                    st.counters,
                    settings,
                    delta_bytes=-existing.payload_bytes,
                    delta_live_review_archives=-1,
                )
                b_seq = self._alloc_b_seq_unlocked()
                existing.version += 1
                existing.state_seq = b_seq
                existing.payload = None
                existing.payload_bytes = 0
                existing.updated_at = now
                existing.deleted_at = now
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return ReviewArchivePutResponse(
                    archiveId=archive_id,
                    version=existing.version,
                    stateSeq=b_seq,
                    deletedAt=_iso_utc(now),
                    updatedAt=_iso_utc(now),
                    changed=True,
                    settledSeqWatermark=next_c.settled_seq_watermark,
                    stateSeqWatermark=next_c.state_seq_watermark,
                    payload=None,
                )

            if is_tomb:
                raise SyncError(
                    409,
                    "settled_record_deleted",
                    "settled record was deleted",
                    extra={"currentVersion": cur_ver, "current": cur_snap},
                )
            if archive_id not in st.records:
                raise SyncError(
                    409,
                    "settled_record_not_found",
                    "referenced settled record not synced",
                    extra={"currentVersion": cur_ver, "current": cur_snap},
                )
            stored_payload = json.loads(canon_text)
            if existing is None:
                if req.expectedVersion != 0:
                    raise SyncError(
                        409,
                        "version_conflict",
                        "expectedVersion must be 0 when review archive absent",
                        extra={"currentVersion": 0, "current": None},
                    )
                next_c = _check_quotas(
                    st.counters,
                    settings,
                    delta_bytes=new_bytes,
                    delta_live_review_archives=1,
                    delta_total_review_archives=1,
                )
                b_seq = self._alloc_b_seq_unlocked()
                st.review_archives[archive_id] = _MemReviewArchiveRow(
                    archive_id=archive_id,
                    version=1,
                    state_seq=b_seq,
                    payload=stored_payload,
                    payload_bytes=new_bytes,
                    created_at=now,
                    updated_at=now,
                    deleted_at=None,
                )
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return ReviewArchivePutResponse(
                    archiveId=archive_id,
                    version=1,
                    stateSeq=b_seq,
                    deletedAt=None,
                    updatedAt=_iso_utc(now),
                    changed=True,
                    settledSeqWatermark=next_c.settled_seq_watermark,
                    stateSeqWatermark=next_c.state_seq_watermark,
                    payload=retype_review_archive_payload_from_jsonb(stored_payload),
                )

            if req.expectedVersion != cur_ver:
                raise SyncError(
                    409,
                    "version_conflict",
                    "review archive version conflict",
                    extra={"currentVersion": cur_ver, "current": cur_snap},
                )
            was_tombstoned = existing.deleted_at is not None
            next_c = _check_quotas(
                st.counters,
                settings,
                delta_bytes=new_bytes - existing.payload_bytes,
                delta_live_review_archives=1 if was_tombstoned else 0,
            )
            b_seq = self._alloc_b_seq_unlocked()
            existing.version += 1
            existing.state_seq = b_seq
            existing.payload = stored_payload
            existing.payload_bytes = new_bytes
            existing.updated_at = now
            existing.deleted_at = None
            next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
            st.counters = next_c
            return ReviewArchivePutResponse(
                archiveId=archive_id,
                version=existing.version,
                stateSeq=b_seq,
                deletedAt=None,
                updatedAt=_iso_utc(now),
                changed=True,
                settledSeqWatermark=next_c.settled_seq_watermark,
                stateSeqWatermark=next_c.state_seq_watermark,
                payload=retype_review_archive_payload_from_jsonb(stored_payload),
            )

    async def put_pending_state(
        self,
        user_id: str,
        slot: str,
        req: PendingTrainingPutRequest | PendingReplayPutRequest,
        *,
        settings: AppSettings,
    ) -> PendingStatePutResponse:
        if slot not in VALID_PENDING_SLOTS:
            raise SyncError(422, "validation_error", f"invalid slot: {slot!r}")
        canon_text = ""
        new_bytes = 0
        ts_filename: Optional[str] = None
        ts_schema_ver: Optional[int] = None
        if req.payload is not None:
            canon_dict = canonical_pending_payload_to_dict(slot, req.payload)
            canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
            if new_bytes > settings.sync_state_max_row_bytes:
                raise SyncError(413, "payload_too_large", "pending state payload exceeds single-row limit")
            ts_filename = req.payload.trainingSetFilename
            ts_schema_ver = req.payload.trainingSetSchemaVersion

        now = datetime.now(timezone.utc)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            existing = st.pending_states.get(slot)
            cur_ver = existing.version if existing is not None else 0
            cur_snap = (
                _pending_item_dict(
                    slot=slot,
                    version=existing.version,
                    state_seq=existing.state_seq,
                    training_set_filename=existing.training_set_filename,
                    training_set_schema_version=existing.training_set_schema_version,
                    updated_at=existing.updated_at,
                    payload=existing.payload,
                )
                if existing is not None
                else None
            )

            if req.payload is None:
                if existing is None:
                    if req.expectedVersion == 0:
                        return PendingStatePutResponse(
                            slot=slot,
                            version=0,
                            stateSeq=None,
                            trainingSetFilename=None,
                            trainingSetSchemaVersion=None,
                            updatedAt=None,
                            changed=False,
                            settledSeqWatermark=st.counters.settled_seq_watermark,
                            stateSeqWatermark=st.counters.state_seq_watermark,
                            payload=None,
                        )
                    raise SyncError(
                        409,
                        "version_conflict",
                        "expectedVersion must be 0 when pending state absent",
                        extra={"currentVersion": 0, "current": None},
                    )
                if existing.payload is None:
                    if req.expectedVersion in (cur_ver, cur_ver - 1):
                        return PendingStatePutResponse(
                            slot=slot,
                            version=cur_ver,
                            stateSeq=existing.state_seq,
                            trainingSetFilename=None,
                            trainingSetSchemaVersion=None,
                            updatedAt=_iso_utc(existing.updated_at),
                            changed=False,
                            settledSeqWatermark=st.counters.settled_seq_watermark,
                            stateSeqWatermark=st.counters.state_seq_watermark,
                            payload=None,
                        )
                    raise SyncError(
                        409,
                        "version_conflict",
                        "pending state version conflict",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
                if req.expectedVersion != cur_ver:
                    raise SyncError(
                        409,
                        "version_conflict",
                        "pending state version conflict",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
                next_c = _check_quotas(st.counters, settings, delta_bytes=-existing.payload_bytes)
                b_seq = self._alloc_b_seq_unlocked()
                existing.version += 1
                existing.state_seq = b_seq
                existing.payload = None
                existing.training_set_filename = None
                existing.training_set_schema_version = None
                existing.payload_bytes = 0
                existing.updated_at = now
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return PendingStatePutResponse(
                    slot=slot,
                    version=existing.version,
                    stateSeq=b_seq,
                    trainingSetFilename=None,
                    trainingSetSchemaVersion=None,
                    updatedAt=_iso_utc(now),
                    changed=True,
                    settledSeqWatermark=next_c.settled_seq_watermark,
                    stateSeqWatermark=next_c.state_seq_watermark,
                    payload=None,
                )

            if slot == "pending_replay":
                rec_id = req.payload.recordClientId  # type: ignore[union-attr]
                if ("record", rec_id) in st.deleted:
                    raise SyncError(
                        409,
                        "settled_record_deleted",
                        "settled record was deleted",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
                if rec_id not in st.records:
                    raise SyncError(
                        409,
                        "settled_record_not_found",
                        "referenced settled record not synced",
                        extra={"currentVersion": cur_ver, "current": cur_snap},
                    )
            else:
                ep_id = req.payload.epochClientId  # type: ignore[union-attr]
                ep_rev = req.payload.epochRevision  # type: ignore[union-attr]
                if ep_id is not None:
                    if ("epoch", ep_id) in st.deleted:
                        raise SyncError(
                            409,
                            "settled_record_deleted",
                            "referenced epoch was deleted",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    ep_row = st.epochs.get(ep_id)
                    if ep_row is None or ep_row.deleted_at is not None:
                        raise SyncError(
                            409,
                            "epoch_not_found",
                            "referenced epoch not synced",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    if ep_row.status != "active":
                        raise SyncError(
                            409,
                            "epoch_not_active",
                            "referenced epoch is archived",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )
                    if ep_row.revision != ep_rev:
                        raise SyncError(
                            409,
                            "stale_epoch_revision",
                            "pending training epochRevision mismatches server active epoch",
                            extra={"currentVersion": cur_ver, "current": cur_snap},
                        )

            stored_payload = json.loads(canon_text)
            if existing is None:
                if req.expectedVersion != 0:
                    raise SyncError(
                        409,
                        "version_conflict",
                        "expectedVersion must be 0 when pending state absent",
                        extra={"currentVersion": 0, "current": None},
                    )
                next_c = _check_quotas(st.counters, settings, delta_bytes=new_bytes)
                b_seq = self._alloc_b_seq_unlocked()
                st.pending_states[slot] = _MemPendingStateRow(
                    slot=slot,
                    version=1,
                    state_seq=b_seq,
                    payload=stored_payload,
                    training_set_filename=ts_filename,
                    training_set_schema_version=ts_schema_ver,
                    payload_bytes=new_bytes,
                    updated_at=now,
                )
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return PendingStatePutResponse(
                    slot=slot,
                    version=1,
                    stateSeq=b_seq,
                    trainingSetFilename=ts_filename,
                    trainingSetSchemaVersion=ts_schema_ver,
                    updatedAt=_iso_utc(now),
                    changed=True,
                    settledSeqWatermark=next_c.settled_seq_watermark,
                    stateSeqWatermark=next_c.state_seq_watermark,
                    payload=retype_pending_payload_from_jsonb(slot, stored_payload),
                )

            if req.expectedVersion != cur_ver:
                raise SyncError(
                    409,
                    "version_conflict",
                    "pending state version conflict",
                    extra={"currentVersion": cur_ver, "current": cur_snap},
                )
            next_c = _check_quotas(st.counters, settings, delta_bytes=new_bytes - existing.payload_bytes)
            b_seq = self._alloc_b_seq_unlocked()
            existing.version += 1
            existing.state_seq = b_seq
            existing.payload = stored_payload
            existing.training_set_filename = ts_filename
            existing.training_set_schema_version = ts_schema_ver
            existing.payload_bytes = new_bytes
            existing.updated_at = now
            next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
            st.counters = next_c
            return PendingStatePutResponse(
                slot=slot,
                version=existing.version,
                stateSeq=b_seq,
                trainingSetFilename=ts_filename,
                trainingSetSchemaVersion=ts_schema_ver,
                updatedAt=_iso_utc(now),
                changed=True,
                settledSeqWatermark=next_c.settled_seq_watermark,
                stateSeqWatermark=next_c.state_seq_watermark,
                payload=retype_pending_payload_from_jsonb(slot, stored_payload),
            )

    async def pull_state(
        self,
        user_id: str,
        *,
        since_state_seq: int,
        limit: int,
        namespaces: tuple[str, ...],
        at_settled_seq: Optional[int],
        max_state_seq: Optional[int],
        cursor: Optional[str],
        settings: AppSettings,
    ) -> PullStateResponse:
        decoded_cursor: Optional[_DecodedStateCursor] = None
        if cursor is not None:
            decoded_cursor = decode_and_verify_state_cursor(
                cursor,
                user_id=user_id,
                since_state_seq=since_state_seq,
                namespaces=namespaces,
                at_settled_seq=at_settled_seq,
                max_state_seq=max_state_seq,
                settings=settings,
            )

        selected_ns = tuple(ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = copy.deepcopy(self._peek_state_unlocked(user_id) or _MemUserSyncState())
            a_wm = st.counters.settled_seq_watermark
            b_wm = st.counters.state_seq_watermark

            if decoded_cursor is None:
                if at_settled_seq is not None and at_settled_seq != a_wm:
                    raise SyncError(
                        409,
                        "snapshot_expired",
                        "settled watermark changed",
                        extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                    )
                if max_state_seq is not None and b_wm > max_state_seq:
                    raise SyncError(
                        409,
                        "snapshot_expired",
                        "state watermark exceeded max_state_seq",
                        extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                    )
                snapshot_max_seq = b_wm
                snapshot_settled_seq = a_wm
            else:
                if a_wm != decoded_cursor.at_settled_seq or b_wm != decoded_cursor.max_state_seq:
                    raise SyncError(
                        409,
                        "snapshot_expired",
                        "cross-stream snapshot expired during pagination",
                        extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
                    )
                snapshot_max_seq = decoded_cursor.max_state_seq
                snapshot_settled_seq = decoded_cursor.at_settled_seq

            emitted: list[tuple[str, int, str, Any]] = []
            cursor_stage_idx = CANONICAL_STAGE_ORDER.index(decoded_cursor.stage) if decoded_cursor is not None else -1

            for stage in selected_ns:
                stage_idx = CANONICAL_STAGE_ORDER.index(stage)
                if decoded_cursor is not None and stage_idx < cursor_stage_idx:
                    continue
                if stage == "settings":
                    if decoded_cursor is not None and decoded_cursor.stage == "settings":
                        continue
                    sr = st.settings_row
                    if sr is not None and since_state_seq < sr.state_seq <= snapshot_max_seq:
                        item = SyncSettingsItem.model_validate(
                            _settings_item_dict(
                                version=sr.version,
                                state_seq=sr.state_seq,
                                updated_at=sr.updated_at,
                                payload=sr.payload,
                            )
                        )
                        emitted.append(("settings", sr.state_seq, "settings", item))
                elif stage == "pending_states":
                    for pr in sorted(st.pending_states.values(), key=lambda x: (x.state_seq, x.slot)):
                        if not (since_state_seq < pr.state_seq <= snapshot_max_seq):
                            continue
                        if (
                            decoded_cursor is not None
                            and decoded_cursor.stage == "pending_states"
                            and (pr.state_seq, pr.slot) <= (decoded_cursor.last_state_seq, decoded_cursor.last_key)
                        ):
                            continue
                        item = SyncPendingStateItem.model_validate(
                            _pending_item_dict(
                                slot=pr.slot,
                                version=pr.version,
                                state_seq=pr.state_seq,
                                training_set_filename=pr.training_set_filename,
                                training_set_schema_version=pr.training_set_schema_version,
                                updated_at=pr.updated_at,
                                payload=pr.payload,
                            )
                        )
                        emitted.append(("pending_states", pr.state_seq, pr.slot, item))
                elif stage == "review_archives":
                    for ar in sorted(st.review_archives.values(), key=lambda x: (x.state_seq, x.archive_id)):
                        if not (since_state_seq < ar.state_seq <= snapshot_max_seq):
                            continue
                        if (
                            decoded_cursor is not None
                            and decoded_cursor.stage == "review_archives"
                            and (ar.state_seq, ar.archive_id)
                            <= (decoded_cursor.last_state_seq, decoded_cursor.last_key)
                        ):
                            continue
                        item = SyncReviewArchiveItem.model_validate(
                            _archive_item_dict(
                                archive_id=ar.archive_id,
                                version=ar.version,
                                state_seq=ar.state_seq,
                                deleted_at=ar.deleted_at,
                                updated_at=ar.updated_at,
                                payload=ar.payload,
                            )
                        )
                        emitted.append(("review_archives", ar.state_seq, ar.archive_id, item))

            has_more = len(emitted) > limit
            page_items = emitted[:limit]
            next_cursor: Optional[str] = None
            if has_more and page_items:
                last_stage, last_seq, last_key, _ = page_items[-1]
                next_cursor = encode_state_cursor(
                    user_id=user_id,
                    since_state_seq=since_state_seq,
                    max_state_seq=snapshot_max_seq,
                    at_settled_seq=snapshot_settled_seq,
                    namespaces=selected_ns,
                    stage=last_stage,
                    last_state_seq=last_seq,
                    last_key=last_key,
                    settings=settings,
                )

            out_settings: Optional[SyncSettingsItem] = None
            out_pending: list[SyncPendingStateItem] = []
            out_archives: list[SyncReviewArchiveItem] = []
            for stg, _, _, item in page_items:
                if stg == "settings":
                    out_settings = item
                elif stg == "pending_states":
                    out_pending.append(item)
                elif stg == "review_archives":
                    out_archives.append(item)

            all_ns = set(selected_ns) == set(VALID_B_NAMESPACES)
            commit_seq = max(since_state_seq, snapshot_max_seq) if (not has_more and all_ns) else None
            return PullStateResponse(
                settings=out_settings,
                pendingStates=out_pending,
                reviewArchives=out_archives,
                hasMore=has_more,
                nextCursor=next_cursor,
                latestStateSeq=b_wm,
                settledSeqWatermark=a_wm,
                snapshotMaxStateSeq=snapshot_max_seq,
                commitStateSeq=commit_seq,
            )
