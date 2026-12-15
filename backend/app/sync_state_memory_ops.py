"""In-memory helpers for archive/pending mutations and ordered pull collection."""
from __future__ import annotations

from collections.abc import Callable
from datetime import datetime
import json
from typing import Any

from app.config import AppSettings
from app.sync_settled_models import SyncError
from app.sync_settled_repo import (
    MemPendingStateRow,
    MemReviewArchiveRow,
    MemUserSyncState,
    check_sync_quotas,
)
from app.sync_state_common import (
    archive_item_dict,
    build_archive_response,
    build_pending_response,
    pending_item_dict,
    raise_version_conflict,
)
from app.sync_state_models import (
    PendingReplayPutRequest,
    PendingStatePutResponse,
    PendingTrainingPutRequest,
    ReviewArchivePutResponse,
)


def mem_require_active_user(auth_repo: Any, user_id: str) -> None:
    """Raise 401 SyncError when the in-memory user is absent or inactive."""
    if not auth_repo.is_user_active_sync(user_id):
        raise SyncError(401, "unauthorized", "user missing or inactive")


def _mem_archive_snapshot(
    archive_id: str, existing: MemReviewArchiveRow | None
) -> tuple[int, dict[str, Any] | None]:
    if existing is None:
        return 0, None
    return existing.version, archive_item_dict(
        archive_id,
        version=existing.version,
        state_seq=existing.state_seq,
        deleted_at=existing.deleted_at,
        updated_at=existing.updated_at,
        payload=existing.payload,
    )


def _mem_pending_snapshot(
    slot: str, existing: MemPendingStateRow | None
) -> tuple[int, dict[str, Any] | None]:
    if existing is None:
        return 0, None
    return existing.version, pending_item_dict(
        slot,
        version=existing.version,
        state_seq=existing.state_seq,
        training_meta=(existing.training_set_filename, existing.training_set_schema_version),
        updated_at=existing.updated_at,
        payload=existing.payload,
    )


def _mem_assert_replay_record(
    st: MemUserSyncState,
    rec_id: str,
    conflict_extra: dict[str, Any],
) -> None:
    if ("record", rec_id) in st.deleted:
        raise SyncError(
            409,
            "settled_record_deleted",
            "settled record was deleted",
            extra=conflict_extra,
        )
    if rec_id not in st.records:
        raise SyncError(
            409,
            "settled_record_not_found",
            "referenced settled record not synced",
            extra=conflict_extra,
        )


def _mem_assert_training_epoch(
    st: MemUserSyncState,
    ep_id: str,
    ep_rev: int | None,
    conflict_extra: dict[str, Any],
) -> None:
    if ("epoch", ep_id) in st.deleted:
        raise SyncError(
            409,
            "settled_record_deleted",
            "referenced epoch was deleted",
            extra=conflict_extra,
        )
    ep_row = st.epochs.get(ep_id)
    if ep_row is None or ep_row.deleted_at is not None:
        raise SyncError(409, "epoch_not_found", "referenced epoch not synced", extra=conflict_extra)
    if ep_row.status != "active":
        raise SyncError(
            409, "epoch_not_active", "referenced epoch is archived", extra=conflict_extra
        )
    if ep_row.revision != ep_rev:
        raise SyncError(
            409,
            "stale_epoch_revision",
            "pending training epochRevision mismatches server active epoch",
            extra=conflict_extra,
        )


def mem_clear_archive_unlocked(
    st: MemUserSyncState,
    archive_id: str,
    alloc_seq: Callable[[], int],
    *,
    expected_version: int,
    now: datetime,
    settings: AppSettings,
) -> ReviewArchivePutResponse:
    """Tombstone or return idempotent no-op for an in-memory review archive."""
    existing = st.review_archives.get(archive_id)
    cur_ver, cur_snap = _mem_archive_snapshot(archive_id, existing)
    is_tomb = ("record", archive_id) in st.deleted
    if existing is None:
        if is_tomb or expected_version == 0:
            return build_archive_response(
                archive_id,
                version=0,
                state_seq=None,
                timestamps=(None, None),
                counters=st.counters,
                meta=(False, None),
            )
        raise_version_conflict(
            "expectedVersion must be 0 when review archive absent",
            current_version=0,
            current_snapshot=None,
        )
    if existing.deleted_at is not None:
        if expected_version in (cur_ver, cur_ver - 1):
            return build_archive_response(
                archive_id,
                version=cur_ver,
                state_seq=existing.state_seq,
                timestamps=(existing.deleted_at, existing.updated_at),
                counters=st.counters,
                meta=(False, None),
            )
        raise_version_conflict(
            "review archive version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    if expected_version != cur_ver:
        raise_version_conflict(
            "review archive version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    next_c = check_sync_quotas(
        st.counters,
        settings,
        delta_bytes=-existing.payload_bytes,
        delta_live_review_archives=-1,
    )
    b_seq = alloc_seq()
    existing.version += 1
    existing.state_seq = b_seq
    existing.payload = None
    existing.payload_bytes = 0
    existing.updated_at = now
    existing.deleted_at = now
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    st.counters = next_c
    return build_archive_response(
        archive_id,
        version=existing.version,
        state_seq=b_seq,
        timestamps=(now, now),
        counters=next_c,
        meta=(True, None),
    )


def mem_upsert_archive_unlocked(
    st: MemUserSyncState,
    archive_id: str,
    alloc_seq: Callable[[], int],
    *,
    expected_version: int,
    payload_ctx: tuple[str, int, datetime],
    settings: AppSettings,
) -> ReviewArchivePutResponse:
    """Insert or update an in-memory review archive."""
    canon_text, new_bytes, now = payload_ctx
    existing = st.review_archives.get(archive_id)
    cur_ver, cur_snap = _mem_archive_snapshot(archive_id, existing)
    conflict_extra = {"currentVersion": cur_ver, "current": cur_snap}
    if ("record", archive_id) in st.deleted:
        raise SyncError(
            409, "settled_record_deleted", "settled record was deleted", extra=conflict_extra
        )
    if archive_id not in st.records:
        raise SyncError(
            409,
            "settled_record_not_found",
            "referenced settled record not synced",
            extra=conflict_extra,
        )
    stored_payload = json.loads(canon_text)
    if existing is None:
        if expected_version != 0:
            raise_version_conflict(
                "expectedVersion must be 0 when review archive absent",
                current_version=0,
                current_snapshot=None,
            )
        next_c = check_sync_quotas(
            st.counters,
            settings,
            delta_bytes=new_bytes,
            delta_live_review_archives=1,
            delta_total_review_archives=1,
        )
        b_seq = alloc_seq()
        st.review_archives[archive_id] = MemReviewArchiveRow(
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
        return build_archive_response(
            archive_id,
            version=1,
            state_seq=b_seq,
            timestamps=(None, now),
            counters=next_c,
            meta=(True, stored_payload),
        )
    if expected_version != cur_ver:
        raise_version_conflict(
            "review archive version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    was_tomb = existing.deleted_at is not None
    next_c = check_sync_quotas(
        st.counters,
        settings,
        delta_bytes=new_bytes - existing.payload_bytes,
        delta_live_review_archives=1 if was_tomb else 0,
    )
    b_seq = alloc_seq()
    existing.version += 1
    existing.state_seq = b_seq
    existing.payload = stored_payload
    existing.payload_bytes = new_bytes
    existing.updated_at = now
    existing.deleted_at = None
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    st.counters = next_c
    return build_archive_response(
        archive_id,
        version=existing.version,
        state_seq=b_seq,
        timestamps=(None, now),
        counters=next_c,
        meta=(True, stored_payload),
    )


def mem_clear_pending_unlocked(
    st: MemUserSyncState,
    slot: str,
    alloc_seq: Callable[[], int],
    *,
    expected_version: int,
    now: datetime,
    settings: AppSettings,
) -> PendingStatePutResponse:
    """Clear an in-memory pending state slot or return idempotent no-op."""
    existing = st.pending_states.get(slot)
    cur_ver, cur_snap = _mem_pending_snapshot(slot, existing)
    if existing is None:
        if expected_version == 0:
            return build_pending_response(
                slot,
                version=0,
                state_seq=None,
                training_meta=(None, None),
                counters=st.counters,
                outcome=(None, False, None),
            )
        raise_version_conflict(
            "expectedVersion must be 0 when pending state absent",
            current_version=0,
            current_snapshot=None,
        )
    if existing.payload is None:
        if expected_version in (cur_ver, cur_ver - 1):
            return build_pending_response(
                slot,
                version=cur_ver,
                state_seq=existing.state_seq,
                training_meta=(None, None),
                counters=st.counters,
                outcome=(existing.updated_at, False, None),
            )
        raise_version_conflict(
            "pending state version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    if expected_version != cur_ver:
        raise_version_conflict(
            "pending state version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    next_c = check_sync_quotas(st.counters, settings, delta_bytes=-existing.payload_bytes)
    b_seq = alloc_seq()
    existing.version += 1
    existing.state_seq = b_seq
    existing.payload = None
    existing.training_set_filename = None
    existing.training_set_schema_version = None
    existing.payload_bytes = 0
    existing.updated_at = now
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    st.counters = next_c
    return build_pending_response(
        slot,
        version=existing.version,
        state_seq=b_seq,
        training_meta=(None, None),
        counters=next_c,
        outcome=(now, True, None),
    )


def mem_upsert_pending_unlocked(
    st: MemUserSyncState,
    slot: str,
    alloc_seq: Callable[[], int],
    *,
    req: PendingTrainingPutRequest | PendingReplayPutRequest,
    payload_ctx: tuple[str, int, str | None, int | None, datetime],
    settings: AppSettings,
) -> PendingStatePutResponse:
    """Insert or update an in-memory pending state slot."""
    canon_text, new_bytes, ts_filename, ts_schema_ver, now = payload_ctx
    existing = st.pending_states.get(slot)
    cur_ver, cur_snap = _mem_pending_snapshot(slot, existing)
    conflict_extra = {"currentVersion": cur_ver, "current": cur_snap}
    if slot == "pending_replay":
        _mem_assert_replay_record(st, req.payload.recordClientId, conflict_extra)  # type: ignore[union-attr]
    elif req.payload.epochClientId is not None:  # type: ignore[union-attr]
        _mem_assert_training_epoch(
            st,
            req.payload.epochClientId,  # type: ignore[union-attr]
            req.payload.epochRevision,  # type: ignore[union-attr]
            conflict_extra,
        )
    stored_payload = json.loads(canon_text)
    if existing is None:
        if req.expectedVersion != 0:
            raise_version_conflict(
                "expectedVersion must be 0 when pending state absent",
                current_version=0,
                current_snapshot=None,
            )
        next_c = check_sync_quotas(st.counters, settings, delta_bytes=new_bytes)
        b_seq = alloc_seq()
        st.pending_states[slot] = MemPendingStateRow(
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
        return build_pending_response(
            slot,
            version=1,
            state_seq=b_seq,
            training_meta=(ts_filename, ts_schema_ver),
            counters=next_c,
            outcome=(now, True, stored_payload),
        )
    if req.expectedVersion != cur_ver:
        raise_version_conflict(
            "pending state version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    next_c = check_sync_quotas(
        st.counters, settings, delta_bytes=new_bytes - existing.payload_bytes
    )
    b_seq = alloc_seq()
    existing.version += 1
    existing.state_seq = b_seq
    existing.payload = stored_payload
    existing.training_set_filename = ts_filename
    existing.training_set_schema_version = ts_schema_ver
    existing.payload_bytes = new_bytes
    existing.updated_at = now
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    st.counters = next_c
    return build_pending_response(
        slot,
        version=existing.version,
        state_seq=b_seq,
        training_meta=(ts_filename, ts_schema_ver),
        counters=next_c,
        outcome=(now, True, stored_payload),
    )
