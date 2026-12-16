"""Ordered in-memory delta collection helpers for WP-B4 Sync State pull."""
from __future__ import annotations

from typing import Any

from app.sync_settled_repo import MemUserSyncState
from app.sync_state_common import (
    CANONICAL_STAGE_ORDER,
    DecodedStateCursor,
    PullQuerySpec,
    SnapshotWindow,
    archive_item_dict,
    pending_item_dict,
    settings_item_dict,
)
from app.sync_state_models import (
    SyncPendingStateItem,
    SyncReviewArchiveItem,
    SyncSettingsItem,
)


def _collect_mem_settings(
    st: MemUserSyncState,
    query: PullQuerySpec,
    window: SnapshotWindow,
    decoded_cursor: DecodedStateCursor | None,
    emitted: list[tuple[str, int, str, Any]],
) -> None:
    if decoded_cursor is not None and decoded_cursor.stage == "settings":
        return
    sr = st.settings_row
    if sr is not None and query.since_state_seq < sr.state_seq <= window.max_state_seq:
        item = SyncSettingsItem.model_validate(
            settings_item_dict(
                version=sr.version,
                state_seq=sr.state_seq,
                updated_at=sr.updated_at,
                payload=sr.payload,
            )
        )
        emitted.append(("settings", sr.state_seq, "settings", item))


def _collect_mem_pending(
    st: MemUserSyncState,
    query: PullQuerySpec,
    window: SnapshotWindow,
    decoded_cursor: DecodedStateCursor | None,
    emitted: list[tuple[str, int, str, Any]],
) -> None:
    for pr in sorted(st.pending_states.values(), key=lambda x: (x.state_seq, x.slot)):
        if not (query.since_state_seq < pr.state_seq <= window.max_state_seq):
            continue
        if (
            decoded_cursor is not None
            and decoded_cursor.stage == "pending_states"
            and (pr.state_seq, pr.slot) <= (decoded_cursor.last_state_seq, decoded_cursor.last_key)
        ):
            continue
        item = SyncPendingStateItem.model_validate(
            pending_item_dict(
                pr.slot,
                version=pr.version,
                state_seq=pr.state_seq,
                training_meta=(pr.training_set_filename, pr.training_set_schema_version),
                updated_at=pr.updated_at,
                payload=pr.payload,
            )
        )
        emitted.append(("pending_states", pr.state_seq, pr.slot, item))


def _collect_mem_archives(
    st: MemUserSyncState,
    query: PullQuerySpec,
    window: SnapshotWindow,
    decoded_cursor: DecodedStateCursor | None,
    emitted: list[tuple[str, int, str, Any]],
) -> None:
    for ar in sorted(st.review_archives.values(), key=lambda x: (x.state_seq, x.archive_id)):
        if not (query.since_state_seq < ar.state_seq <= window.max_state_seq):
            continue
        if (
            decoded_cursor is not None
            and decoded_cursor.stage == "review_archives"
            and (ar.state_seq, ar.archive_id)
            <= (decoded_cursor.last_state_seq, decoded_cursor.last_key)
        ):
            continue
        item = SyncReviewArchiveItem.model_validate(
            archive_item_dict(
                ar.archive_id,
                version=ar.version,
                state_seq=ar.state_seq,
                deleted_at=ar.deleted_at,
                updated_at=ar.updated_at,
                payload=ar.payload,
            )
        )
        emitted.append(("review_archives", ar.state_seq, ar.archive_id, item))


def mem_collect_pull_items(
    st: MemUserSyncState,
    *,
    query: PullQuerySpec,
    window: SnapshotWindow,
    decoded_cursor: DecodedStateCursor | None,
) -> list[tuple[str, int, str, Any]]:
    """Collect ordered state delta items across requested stages from memory state."""
    emitted: list[tuple[str, int, str, Any]] = []
    cursor_stage_idx = (
        CANONICAL_STAGE_ORDER.index(decoded_cursor.stage) if decoded_cursor is not None else -1
    )
    collectors = {
        "settings": _collect_mem_settings,
        "pending_states": _collect_mem_pending,
        "review_archives": _collect_mem_archives,
    }
    for stage in query.namespaces:
        if decoded_cursor is not None and CANONICAL_STAGE_ORDER.index(stage) < cursor_stage_idx:
            continue
        collectors[stage](st, query, window, decoded_cursor, emitted)
    return emitted
