"""Shared B-path DTO builders, precondition helpers, and abstract repository contract."""
from __future__ import annotations

from abc import ABC, abstractmethod
from datetime import UTC, datetime
from typing import Any, NoReturn

from app.config import AppSettings
from app.sync_settled_models import (
    CANONICAL_LOWERCASE_UUID_RE,
    SyncError,
    canonical_json_bytes_text,
)
from app.sync_state_cursor import (  # noqa: F401
    CANONICAL_STAGE_ORDER,
    MAX_CURSOR_TOKEN_CHARS,
    CursorBounds,
    DecodedStateCursor,
    PullQuerySpec,
    SnapshotWindow,
    build_pull_state_response,
    decode_and_verify_state_cursor,
    encode_state_cursor,
    resolve_pull_snapshot_window,
)
from app.sync_state_models import (
    VALID_PENDING_SLOTS,
    PendingReplayPutRequest,
    PendingStatePutResponse,
    PendingTrainingPutRequest,
    PullStateResponse,
    ReviewArchivePutRequest,
    ReviewArchivePutResponse,
    SettingsPutRequest,
    SettingsPutResponse,
)
from app.sync_state_retypers import (
    canonical_pending_payload_to_dict,
    canonical_review_archive_payload_to_dict,
    canonical_settings_payload_to_dict,
    retype_pending_payload_from_jsonb,
    retype_review_archive_payload_from_jsonb,
    retype_settings_payload_from_jsonb,
)


def iso_utc(dt: datetime | None) -> str | None:
    """Format aware datetime in UTC ISO-8601 with trailing Z."""
    if dt is None:
        return None
    return dt.astimezone(UTC).isoformat().replace("+00:00", "Z")


def settings_item_dict(
    *,
    version: int,
    state_seq: int,
    updated_at: datetime,
    payload: dict[str, Any],
) -> dict[str, Any]:
    """Serialize a settings snapshot dict for responses and 409 conflicts."""
    return {
        "version": int(version),
        "stateSeq": int(state_seq),
        "updatedAt": iso_utc(updated_at),
        "payload": retype_settings_payload_from_jsonb(payload),
    }


def archive_item_dict(
    archive_id: str,
    *,
    version: int,
    state_seq: int,
    deleted_at: datetime | None,
    updated_at: datetime,
    payload: dict[str, Any] | None,
) -> dict[str, Any]:
    """Serialize a review archive snapshot dict for responses and 409 conflicts."""
    return {
        "archiveId": archive_id,
        "version": int(version),
        "stateSeq": int(state_seq),
        "deletedAt": iso_utc(deleted_at),
        "updatedAt": iso_utc(updated_at),
        "payload": None if payload is None else retype_review_archive_payload_from_jsonb(payload),
    }


def pending_item_dict(
    slot: str,
    *,
    version: int,
    state_seq: int,
    training_meta: tuple[str | None, int | None],
    updated_at: datetime,
    payload: dict[str, Any] | None,
) -> dict[str, Any]:
    """Serialize a pending state snapshot dict for responses and 409 conflicts."""
    ts_filename, ts_schema_ver = training_meta
    return {
        "slot": slot,
        "version": int(version),
        "stateSeq": int(state_seq),
        "trainingSetFilename": ts_filename,
        "trainingSetSchemaVersion": int(ts_schema_ver) if ts_schema_ver is not None else None,
        "updatedAt": iso_utc(updated_at),
        "payload": None if payload is None else retype_pending_payload_from_jsonb(slot, payload),
    }


def raise_version_conflict(
    message: str,
    *,
    current_version: int,
    current_snapshot: dict[str, Any] | None,
) -> NoReturn:
    """Raise 409 version_conflict with authoritative currentVersion and snapshot."""
    raise SyncError(
        409,
        "version_conflict",
        message,
        extra={"currentVersion": current_version, "current": current_snapshot},
    )


def prepare_settings_put(req: SettingsPutRequest, settings: AppSettings) -> tuple[str, int]:
    """Canonicalize SettingsPayload and enforce single-row size limit."""
    canon_dict = canonical_settings_payload_to_dict(req.payload)
    canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
    if new_bytes > settings.sync_state_max_row_bytes:
        raise SyncError(413, "payload_too_large", "settings payload exceeds single-row limit")
    return canon_text, new_bytes


def prepare_archive_put(
    archive_id: str,
    req: ReviewArchivePutRequest,
    settings: AppSettings,
) -> tuple[str, int]:
    """Validate archive_id UUID, canonicalize payload if live, and enforce single-row limit."""
    if CANONICAL_LOWERCASE_UUID_RE.fullmatch(archive_id) is None:
        raise SyncError(422, "validation_error", "archive_id must be canonical lowercase UUID")
    if req.payload is None:
        return "", 0
    canon_dict = canonical_review_archive_payload_to_dict(req.payload)
    canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
    if new_bytes > settings.sync_state_max_row_bytes:
        raise SyncError(
            413, "payload_too_large", "review archive payload exceeds single-row limit"
        )
    return canon_text, new_bytes


def prepare_pending_put(
    slot: str,
    req: PendingTrainingPutRequest | PendingReplayPutRequest,
    settings: AppSettings,
) -> tuple[str, int, str | None, int | None]:
    """Validate slot, canonicalize payload if live, and enforce single-row limit."""
    if slot not in VALID_PENDING_SLOTS:
        raise SyncError(422, "validation_error", f"invalid slot: {slot!r}")
    if req.payload is None:
        return "", 0, None, None
    canon_dict = canonical_pending_payload_to_dict(slot, req.payload)
    canon_text, new_bytes = canonical_json_bytes_text(canon_dict)
    if new_bytes > settings.sync_state_max_row_bytes:
        raise SyncError(
            413, "payload_too_large", "pending state payload exceeds single-row limit"
        )
    return (
        canon_text,
        new_bytes,
        req.payload.trainingSetFilename,
        req.payload.trainingSetSchemaVersion,
    )


def build_settings_response(
    *,
    version: int,
    state_seq: int,
    updated_at: datetime,
    counters: Any,
    payload_obj: dict[str, Any],
) -> SettingsPutResponse:
    """Build SettingsPutResponse with retyped JSON payload and current watermarks."""
    return SettingsPutResponse(
        version=version,
        stateSeq=state_seq,
        updatedAt=iso_utc(updated_at),
        changed=True,
        settledSeqWatermark=counters.settled_seq_watermark,
        stateSeqWatermark=counters.state_seq_watermark,
        payload=retype_settings_payload_from_jsonb(payload_obj),
    )


def build_archive_response(
    archive_id: str,
    *,
    version: int,
    state_seq: int | None,
    timestamps: tuple[datetime | None, datetime | None],
    counters: Any,
    meta: tuple[bool, dict[str, Any] | None],
) -> ReviewArchivePutResponse:
    """Build ReviewArchivePutResponse cleanly within max-args limit."""
    deleted_at, updated_at = timestamps
    changed, payload_obj = meta
    retyped = (
        None if payload_obj is None else retype_review_archive_payload_from_jsonb(payload_obj)
    )
    return ReviewArchivePutResponse(
        archiveId=archive_id,
        version=version,
        stateSeq=state_seq,
        deletedAt=iso_utc(deleted_at),
        updatedAt=iso_utc(updated_at),
        changed=changed,
        settledSeqWatermark=counters.settled_seq_watermark,
        stateSeqWatermark=counters.state_seq_watermark,
        payload=retyped,
    )


def build_pending_response(
    slot: str,
    *,
    version: int,
    state_seq: int | None,
    training_meta: tuple[str | None, int | None],
    counters: Any,
    outcome: tuple[datetime | None, bool, dict[str, Any] | None],
) -> PendingStatePutResponse:
    """Build PendingStatePutResponse cleanly within max-args limit."""
    ts_filename, ts_schema_ver = training_meta
    updated_at, changed, payload_obj = outcome
    retyped = None if payload_obj is None else retype_pending_payload_from_jsonb(slot, payload_obj)
    return PendingStatePutResponse(
        slot=slot,
        version=version,
        stateSeq=state_seq,
        trainingSetFilename=ts_filename,
        trainingSetSchemaVersion=ts_schema_ver,
        updatedAt=iso_utc(updated_at),
        changed=changed,
        settledSeqWatermark=counters.settled_seq_watermark,
        stateSeqWatermark=counters.state_seq_watermark,
        payload=retyped,
    )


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
        at_settled_seq: int | None,
        max_state_seq: int | None,
        cursor: str | None,
        settings: AppSettings,
    ) -> PullStateResponse:
        ...
