"""Low-level PostgreSQL SQL helpers for WP-B4 Sync State preconditions and pull queries."""
from __future__ import annotations

from typing import Any, NoReturn

from app.auth_routes import is_db_unavailable_error
from app.sync_settled_models import SyncError
from app.sync_settled_repo import SyncUserCounters, decode_jsonb_obj, uuid_str
from app.sync_state_common import (
    CANONICAL_STAGE_ORDER,
    DecodedStateCursor,
    PullQuerySpec,
    archive_item_dict,
    pending_item_dict,
    settings_item_dict,
)
from app.sync_state_models import (
    SyncPendingStateItem,
    SyncReviewArchiveItem,
    SyncSettingsItem,
)

_PENDING_STAGE_SQL = """
    SELECT slot, version, state_seq, payload,
           training_set_filename, training_set_schema_version, updated_at
      FROM public.sync_pending_states
     WHERE user_id = $1
       AND state_seq > $2
       AND state_seq <= $3
       AND ($4::bigint IS NULL OR state_seq > $4 OR (state_seq = $4 AND slot > $5::text))
     ORDER BY state_seq ASC, slot ASC
     LIMIT $6
"""

_ARCHIVE_STAGE_SQL = """
    SELECT archive_id, version, state_seq, payload, updated_at, deleted_at
      FROM public.sync_review_archives
     WHERE user_id = $1
       AND state_seq > $2
       AND state_seq <= $3
       AND ($4::bigint IS NULL OR state_seq > $4 OR (state_seq = $4 AND archive_id > $5::uuid))
     ORDER BY state_seq ASC, archive_id ASC
     LIMIT $6
"""


def raise_pg_unavailable_if_db_error(exc: Exception) -> NoReturn:
    """Translate transient DB errors to 503 SyncError; re-raise others unchanged."""
    if is_db_unavailable_error(exc):
        raise SyncError(503, "service_unavailable", "database unavailable") from None
    raise exc


async def pg_lock_active_user(conn: Any, user_id: str) -> SyncUserCounters:
    """Lock user row FOR UPDATE and return active A+B counters."""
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


async def pg_save_user_b_counters(conn: Any, user_id: str, counters: SyncUserCounters) -> None:
    """Persist updated B-path user counters and state_seq_watermark."""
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


async def pg_next_state_seq(conn: Any) -> int:
    """Allocate next monotonic sequence value from public.sync_state_seq."""
    return int(await conn.fetchval("SELECT nextval('public.sync_state_seq')"))


async def pg_is_entity_tombstoned(
    conn: Any,
    user_id: str,
    entity_type: str,
    entity_id: str,
) -> bool:
    """Check whether entity_id has an A-path deletion tombstone."""
    val = await conn.fetchval(
        """
        SELECT EXISTS (
            SELECT 1 FROM public.sync_deleted_identities
             WHERE user_id = $1 AND entity_type = $2 AND entity_id = $3::uuid
        )
        """,
        user_id,
        entity_type,
        entity_id,
    )
    return bool(val)


async def pg_assert_settled_record_live(
    conn: Any,
    user_id: str,
    record_id: str,
    *,
    conflict_extra: dict[str, Any],
) -> None:
    """Ensure referenced settled record exists and is not tombstoned."""
    if await pg_is_entity_tombstoned(conn, user_id, "record", record_id):
        raise SyncError(
            409,
            "settled_record_deleted",
            "settled record was deleted",
            extra=conflict_extra,
        )
    has_rec = await conn.fetchval(
        """
        SELECT EXISTS (
            SELECT 1 FROM public.sync_training_records
             WHERE user_id = $1 AND record_id = $2::uuid
        )
        """,
        user_id,
        record_id,
    )
    if not bool(has_rec):
        raise SyncError(
            409,
            "settled_record_not_found",
            "referenced settled record not synced",
            extra=conflict_extra,
        )


async def pg_assert_settled_epoch_active(
    conn: Any,
    user_id: str,
    epoch_id: str,
    epoch_revision: int | None,
    *,
    conflict_extra: dict[str, Any],
) -> None:
    """Ensure referenced training epoch is active at the expected revision."""
    if await pg_is_entity_tombstoned(conn, user_id, "epoch", epoch_id):
        raise SyncError(
            409,
            "settled_record_deleted",
            "referenced epoch was deleted",
            extra=conflict_extra,
        )
    ep_row = await conn.fetchrow(
        """
        SELECT status, revision, deleted_at
          FROM public.sync_training_epochs
         WHERE user_id = $1 AND epoch_id = $2::uuid
        """,
        user_id,
        epoch_id,
    )
    if ep_row is None or ep_row["deleted_at"] is not None:
        raise SyncError(
            409,
            "epoch_not_found",
            "referenced epoch not synced",
            extra=conflict_extra,
        )
    if ep_row["status"] != "active":
        raise SyncError(
            409,
            "epoch_not_active",
            "referenced epoch is archived",
            extra=conflict_extra,
        )
    if int(ep_row["revision"]) != epoch_revision:
        raise SyncError(
            409,
            "stale_epoch_revision",
            "pending training epochRevision mismatches server active epoch",
            extra=conflict_extra,
        )


async def _pg_fetch_settings_stage(
    conn: Any,
    user_id: str,
    *,
    bounds: tuple[int, int, int],
    decoded_cursor: DecodedStateCursor | None,
    emitted: list[tuple[str, int, str, Any]],
) -> None:
    if decoded_cursor is not None and decoded_cursor.stage == "settings":
        return
    since_state_seq, max_state_seq, _ = bounds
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
        max_state_seq,
    )
    if s_row is None:
        return
    s_seq = int(s_row["state_seq"])
    item = SyncSettingsItem.model_validate(
        settings_item_dict(
            version=int(s_row["version"]),
            state_seq=s_seq,
            updated_at=s_row["updated_at"],
            payload=decode_jsonb_obj(s_row["payload"]),
        )
    )
    emitted.append(("settings", s_seq, "settings", item))


def _cursor_pair_for(
    decoded_cursor: DecodedStateCursor | None, stage: str
) -> tuple[int | None, str | None]:
    if decoded_cursor is not None and decoded_cursor.stage == stage:
        return decoded_cursor.last_state_seq, decoded_cursor.last_key
    return None, None


def _build_pending_entry(pr: Any) -> tuple[str, int, str, Any]:
    p_seq = int(pr["state_seq"])
    p_slot = str(pr["slot"])
    payload = decode_jsonb_obj(pr["payload"]) if pr["payload"] is not None else None
    item = SyncPendingStateItem.model_validate(
        pending_item_dict(
            p_slot,
            version=int(pr["version"]),
            state_seq=p_seq,
            training_meta=(pr["training_set_filename"], pr["training_set_schema_version"]),
            updated_at=pr["updated_at"],
            payload=payload,
        )
    )
    return ("pending_states", p_seq, p_slot, item)


def _build_archive_entry(ar: Any) -> tuple[str, int, str, Any]:
    a_seq = int(ar["state_seq"])
    aid = uuid_str(ar["archive_id"])
    payload = decode_jsonb_obj(ar["payload"]) if ar["payload"] is not None else None
    item = SyncReviewArchiveItem.model_validate(
        archive_item_dict(
            aid,
            version=int(ar["version"]),
            state_seq=a_seq,
            deleted_at=ar["deleted_at"],
            updated_at=ar["updated_at"],
            payload=payload,
        )
    )
    return ("review_archives", a_seq, aid, item)


async def _pg_fetch_keyed_stage(
    conn: Any,
    user_id: str,
    *,
    stage_spec: tuple[str, str, Any],
    bounds: tuple[int, int, int],
    decoded_cursor: DecodedStateCursor | None,
    emitted: list[tuple[str, int, str, Any]],
) -> None:
    stage_name, sql, builder = stage_spec
    last_seq, last_key = _cursor_pair_for(decoded_cursor, stage_name)
    rows = await conn.fetch(sql, user_id, *bounds[:2], last_seq, last_key, bounds[2])
    emitted.extend(builder(row) for row in rows)


async def pg_collect_pull_rows(
    conn: Any,
    user_id: str,
    *,
    query: PullQuerySpec,
    max_state_seq: int,
    decoded_cursor: DecodedStateCursor | None,
    limit: int,
) -> list[tuple[str, int, str, Any]]:
    """Collect up to limit + 1 ordered state items across requested stages in PostgreSQL."""
    emitted: list[tuple[str, int, str, Any]] = []
    remaining = limit + 1
    cursor_stage_idx = (
        CANONICAL_STAGE_ORDER.index(decoded_cursor.stage) if decoded_cursor is not None else -1
    )
    stage_specs = {
        "pending_states": ("pending_states", _PENDING_STAGE_SQL, _build_pending_entry),
        "review_archives": ("review_archives", _ARCHIVE_STAGE_SQL, _build_archive_entry),
    }
    for stage in query.namespaces:
        if remaining <= 0:
            break
        if decoded_cursor is not None and CANONICAL_STAGE_ORDER.index(stage) < cursor_stage_idx:
            continue
        bounds = (query.since_state_seq, max_state_seq, remaining)
        if stage == "settings":
            await _pg_fetch_settings_stage(
                conn, user_id, bounds=bounds, decoded_cursor=decoded_cursor, emitted=emitted
            )
        else:
            await _pg_fetch_keyed_stage(
                conn,
                user_id,
                stage_spec=stage_specs[stage],
                bounds=bounds,
                decoded_cursor=decoded_cursor,
                emitted=emitted,
            )
        remaining = (limit + 1) - len(emitted)
    return emitted
