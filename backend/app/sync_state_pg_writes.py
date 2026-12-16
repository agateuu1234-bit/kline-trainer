"""PostgreSQL transaction write operations for settings, review_archives, and pending_states."""
from __future__ import annotations

from dataclasses import dataclass
import json
from typing import Any

from app.config import AppSettings
from app.sync_settled_repo import SyncUserCounters, check_sync_quotas, decode_jsonb_obj
from app.sync_state_common import (
    archive_item_dict,
    build_archive_response,
    build_pending_response,
    build_settings_response,
    pending_item_dict,
    raise_version_conflict,
    settings_item_dict,
)
from app.sync_state_models import (
    PendingReplayPutRequest,
    PendingStatePutResponse,
    PendingTrainingPutRequest,
    ReviewArchivePutResponse,
    SettingsPutResponse,
)
from app.sync_state_pg_ops import (
    pg_assert_settled_epoch_active,
    pg_assert_settled_record_live,
    pg_is_entity_tombstoned,
    pg_next_state_seq,
    pg_save_user_b_counters,
)


@dataclass(frozen=True)
class PgWriteEnv:
    """Bundled PostgreSQL transaction handle, tenant user_id, counters, and settings."""

    conn: Any
    user_id: str
    counters: SyncUserCounters
    settings: AppSettings


def archive_snapshot_pg(archive_id: str, existing: Any) -> tuple[int, dict[str, Any] | None]:
    """Extract current archive version and JSON snapshot from PG row."""
    if existing is None:
        return 0, None
    cur_ver = int(existing["version"])
    payload = decode_jsonb_obj(existing["payload"]) if existing["payload"] is not None else None
    return cur_ver, archive_item_dict(
        archive_id,
        version=cur_ver,
        state_seq=int(existing["state_seq"]),
        deleted_at=existing["deleted_at"],
        updated_at=existing["updated_at"],
        payload=payload,
    )


def pending_snapshot_pg(slot: str, existing: Any) -> tuple[int, dict[str, Any] | None]:
    """Extract current pending slot version and JSON snapshot from PG row."""
    if existing is None:
        return 0, None
    cur_ver = int(existing["version"])
    payload = decode_jsonb_obj(existing["payload"]) if existing["payload"] is not None else None
    return cur_ver, pending_item_dict(
        slot,
        version=cur_ver,
        state_seq=int(existing["state_seq"]),
        training_meta=(existing["training_set_filename"], existing["training_set_schema_version"]),
        updated_at=existing["updated_at"],
        payload=payload,
    )


async def pg_put_settings_txn(
    env: PgWriteEnv,
    *,
    expected_version: int,
    canon_text: str,
    new_bytes: int,
) -> SettingsPutResponse:
    """Execute settings optimistic-locked insert or update inside open PG transaction."""
    existing = await env.conn.fetchrow(
        """
        SELECT version, state_seq, payload, payload_bytes, updated_at
          FROM public.sync_user_settings
         WHERE user_id = $1
        """,
        env.user_id,
    )
    if existing is None:
        if expected_version != 0:
            raise_version_conflict(
                "expectedVersion must be 0 when settings absent",
                current_version=0,
                current_snapshot=None,
            )
        next_c = check_sync_quotas(env.counters, env.settings, delta_bytes=new_bytes)
        b_seq = await pg_next_state_seq(env.conn)
        updated = await env.conn.fetchval(
            """
            INSERT INTO public.sync_user_settings (
                user_id, version, state_seq, payload, payload_bytes, updated_at
            ) VALUES ($1, 1, $2, $3::jsonb, $4, NOW())
            RETURNING updated_at
            """,
            env.user_id,
            b_seq,
            canon_text,
            new_bytes,
        )
        new_ver = 1
    else:
        cur_ver = int(existing["version"])
        if expected_version != cur_ver:
            cur_snap = settings_item_dict(
                version=cur_ver,
                state_seq=int(existing["state_seq"]),
                updated_at=existing["updated_at"],
                payload=decode_jsonb_obj(existing["payload"]),
            )
            raise_version_conflict(
                "settings version mismatch",
                current_version=cur_ver,
                current_snapshot=cur_snap,
            )
        delta_bytes = new_bytes - int(existing["payload_bytes"])
        next_c = check_sync_quotas(env.counters, env.settings, delta_bytes=delta_bytes)
        b_seq = await pg_next_state_seq(env.conn)
        new_ver = cur_ver + 1
        updated = await env.conn.fetchval(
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
            env.user_id,
            new_ver,
            b_seq,
            canon_text,
            new_bytes,
        )
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    await pg_save_user_b_counters(env.conn, env.user_id, next_c)
    return build_settings_response(
        version=new_ver,
        state_seq=b_seq,
        updated_at=updated,
        counters=next_c,
        payload_obj=json.loads(canon_text),
    )


def _check_version_eq(
    expected_version: int, cur_ver: int, cur_snap: dict[str, Any] | None, entity_label: str
) -> None:
    if expected_version != cur_ver:
        raise_version_conflict(
            f"{entity_label} version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )


def _check_clear_preconditions(
    existing: Any,
    expected_version: int,
    cur_ver: int,
    cur_snap: dict[str, Any] | None,
    *,
    is_cleared: bool,
    entity_label: str,
) -> str:
    if existing is None:
        if expected_version == 0:
            return "absent_noop"
        raise_version_conflict(
            f"expectedVersion must be 0 when {entity_label} absent",
            current_version=0,
            current_snapshot=None,
        )
    if is_cleared:
        if expected_version in (cur_ver, cur_ver - 1):
            return "cleared_noop"
        raise_version_conflict(
            f"{entity_label} version conflict",
            current_version=cur_ver,
            current_snapshot=cur_snap,
        )
    _check_version_eq(expected_version, cur_ver, cur_snap, entity_label)
    return "clear_now"


def _check_upsert_version(
    existing: Any, expected_version: int, cur_ver: int, cur_snap: dict[str, Any] | None, label: str
) -> None:
    if existing is None:
        if expected_version != 0:
            raise_version_conflict(
                f"expectedVersion must be 0 when {label} absent",
                current_version=0,
                current_snapshot=None,
            )
        return
    _check_version_eq(expected_version, cur_ver, cur_snap, label)


async def pg_clear_review_archive(
    env: PgWriteEnv,
    archive_id: str,
    *,
    expected_version: int,
    snapshot_ctx: tuple[Any, int, dict[str, Any] | None],
) -> ReviewArchivePutResponse:
    """Execute tombstoning or idempotent no-op for PUT review archive with payload=None."""
    existing, cur_ver, cur_snap = snapshot_ctx
    if existing is None and await pg_is_entity_tombstoned(
        env.conn, env.user_id, "record", archive_id
    ):
        return build_archive_response(
            archive_id, version=0, state_seq=None, timestamps=(None, None),
            counters=env.counters, meta=(False, None),
        )
    action = _check_clear_preconditions(
        existing, expected_version, cur_ver, cur_snap,
        is_cleared=(existing is not None and existing["deleted_at"] is not None),
        entity_label="review archive",
    )
    if action == "absent_noop":
        return build_archive_response(
            archive_id, version=0, state_seq=None, timestamps=(None, None),
            counters=env.counters, meta=(False, None),
        )
    if action == "cleared_noop":
        return build_archive_response(
            archive_id, version=cur_ver, state_seq=int(existing["state_seq"]),
            timestamps=(existing["deleted_at"], existing["updated_at"]),
            counters=env.counters, meta=(False, None),
        )
    next_c = check_sync_quotas(
        env.counters,
        env.settings,
        delta_bytes=-int(existing["payload_bytes"]),
        delta_live_review_archives=-1,
    )
    b_seq = await pg_next_state_seq(env.conn)
    new_ver = cur_ver + 1
    row_ts = await env.conn.fetchrow(
        """
        UPDATE public.sync_review_archives
           SET version = $3, state_seq = $4, payload = NULL, payload_bytes = 0,
               updated_at = NOW(), deleted_at = NOW()
         WHERE user_id = $1 AND archive_id = $2::uuid
        RETURNING updated_at, deleted_at
        """,
        env.user_id, archive_id, new_ver, b_seq,
    )
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    await pg_save_user_b_counters(env.conn, env.user_id, next_c)
    return build_archive_response(
        archive_id, version=new_ver, state_seq=b_seq,
        timestamps=(row_ts["deleted_at"], row_ts["updated_at"]),
        counters=next_c, meta=(True, None),
    )


async def _pg_insert_archive_row(
    env: PgWriteEnv, archive_id: str, canon_text: str, new_bytes: int
) -> tuple[int, int, Any, SyncUserCounters]:
    next_c = check_sync_quotas(
        env.counters, env.settings, delta_bytes=new_bytes,
        delta_live_review_archives=1, delta_total_review_archives=1,
    )
    b_seq = await pg_next_state_seq(env.conn)
    updated = await env.conn.fetchval(
        """
        INSERT INTO public.sync_review_archives (
            user_id, archive_id, version, state_seq, payload, payload_bytes,
            created_at, updated_at, deleted_at
        ) VALUES ($1, $2::uuid, 1, $3, $4::jsonb, $5, NOW(), NOW(), NULL)
        RETURNING updated_at
        """,
        env.user_id, archive_id, b_seq, canon_text, new_bytes,
    )
    return 1, b_seq, updated, next_c


async def _pg_update_archive_row(
    env: PgWriteEnv, archive_id: str, existing: Any, payload_ctx: tuple[str, int]
) -> tuple[int, int, Any, SyncUserCounters]:
    canon_text, new_bytes = payload_ctx
    was_tomb = existing["deleted_at"] is not None
    next_c = check_sync_quotas(
        env.counters, env.settings,
        delta_bytes=new_bytes - int(existing["payload_bytes"]),
        delta_live_review_archives=1 if was_tomb else 0,
    )
    b_seq = await pg_next_state_seq(env.conn)
    new_ver = int(existing["version"]) + 1
    updated = await env.conn.fetchval(
        """
        UPDATE public.sync_review_archives
           SET version = $3, state_seq = $4, payload = $5::jsonb, payload_bytes = $6,
               updated_at = NOW(), deleted_at = NULL
         WHERE user_id = $1 AND archive_id = $2::uuid
        RETURNING updated_at
        """,
        env.user_id, archive_id, new_ver, b_seq, canon_text, new_bytes,
    )
    return new_ver, b_seq, updated, next_c


async def pg_upsert_review_archive(
    env: PgWriteEnv, archive_id: str, *, expected_version: int,
    snapshot_ctx: tuple[Any, int, dict[str, Any] | None], payload_ctx: tuple[str, int],
) -> ReviewArchivePutResponse:
    """Insert or update a live review archive after verifying settled record preconditions."""
    existing, cur_ver, cur_snap = snapshot_ctx
    canon_text, new_bytes = payload_ctx
    await pg_assert_settled_record_live(
        env.conn, env.user_id, archive_id,
        conflict_extra={"currentVersion": cur_ver, "current": cur_snap},
    )
    _check_upsert_version(existing, expected_version, cur_ver, cur_snap, "review archive")
    if existing is None:
        new_ver, b_seq, updated, next_c = await _pg_insert_archive_row(
            env, archive_id, canon_text, new_bytes
        )
    else:
        new_ver, b_seq, updated, next_c = await _pg_update_archive_row(
            env, archive_id, existing, payload_ctx
        )
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    await pg_save_user_b_counters(env.conn, env.user_id, next_c)
    return build_archive_response(
        archive_id, version=new_ver, state_seq=b_seq, timestamps=(None, updated),
        counters=next_c, meta=(True, json.loads(canon_text)),
    )


async def pg_clear_pending_state(
    env: PgWriteEnv, slot: str, *, expected_version: int,
    snapshot_ctx: tuple[Any, int, dict[str, Any] | None],
) -> PendingStatePutResponse:
    """Clear a pending state slot or return idempotent no-op when already cleared."""
    existing, cur_ver, cur_snap = snapshot_ctx
    action = _check_clear_preconditions(
        existing, expected_version, cur_ver, cur_snap,
        is_cleared=(existing is not None and existing["payload"] is None),
        entity_label="pending state",
    )
    if action == "absent_noop":
        return build_pending_response(
            slot, version=0, state_seq=None, training_meta=(None, None),
            counters=env.counters, outcome=(None, False, None),
        )
    if action == "cleared_noop":
        return build_pending_response(
            slot, version=cur_ver, state_seq=int(existing["state_seq"]),
            training_meta=(None, None), counters=env.counters,
            outcome=(existing["updated_at"], False, None),
        )
    next_c = check_sync_quotas(
        env.counters, env.settings, delta_bytes=-int(existing["payload_bytes"])
    )
    b_seq = await pg_next_state_seq(env.conn)
    new_ver = cur_ver + 1
    updated = await env.conn.fetchval(
        """
        UPDATE public.sync_pending_states
           SET version = $3, state_seq = $4, payload = NULL,
               training_set_filename = NULL, training_set_schema_version = NULL,
               payload_bytes = 0, updated_at = NOW()
         WHERE user_id = $1 AND slot = $2
        RETURNING updated_at
        """,
        env.user_id, slot, new_ver, b_seq,
    )
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    await pg_save_user_b_counters(env.conn, env.user_id, next_c)
    return build_pending_response(
        slot, version=new_ver, state_seq=b_seq, training_meta=(None, None),
        counters=next_c, outcome=(updated, True, None),
    )


async def _pg_insert_pending_row(
    env: PgWriteEnv, slot: str, payload_ctx: tuple[str, int, str | None, int | None]
) -> tuple[int, int, Any, SyncUserCounters]:
    canon_text, new_bytes, ts_filename, ts_schema_ver = payload_ctx
    next_c = check_sync_quotas(env.counters, env.settings, delta_bytes=new_bytes)
    b_seq = await pg_next_state_seq(env.conn)
    updated = await env.conn.fetchval(
        """
        INSERT INTO public.sync_pending_states (
            user_id, slot, version, state_seq, payload,
            training_set_filename, training_set_schema_version, payload_bytes, updated_at
        ) VALUES ($1, $2, 1, $3, $4::jsonb, $5, $6, $7, NOW())
        RETURNING updated_at
        """,
        env.user_id, slot, b_seq, canon_text, ts_filename, ts_schema_ver, new_bytes,
    )
    return 1, b_seq, updated, next_c


async def _pg_update_pending_row(
    env: PgWriteEnv, slot: str, existing: Any, payload_ctx: tuple[str, int, str | None, int | None]
) -> tuple[int, int, Any, SyncUserCounters]:
    canon_text, new_bytes, ts_filename, ts_schema_ver = payload_ctx
    delta = new_bytes - int(existing["payload_bytes"])
    next_c = check_sync_quotas(env.counters, env.settings, delta_bytes=delta)
    b_seq = await pg_next_state_seq(env.conn)
    new_ver = int(existing["version"]) + 1
    updated = await env.conn.fetchval(
        """
        UPDATE public.sync_pending_states
           SET version = $3, state_seq = $4, payload = $5::jsonb,
               training_set_filename = $6, training_set_schema_version = $7,
               payload_bytes = $8, updated_at = NOW()
         WHERE user_id = $1 AND slot = $2
        RETURNING updated_at
        """,
        env.user_id, slot, new_ver, b_seq, canon_text, ts_filename, ts_schema_ver, new_bytes,
    )
    return new_ver, b_seq, updated, next_c


async def pg_upsert_pending_state(
    env: PgWriteEnv,
    slot: str,
    *,
    req: PendingTrainingPutRequest | PendingReplayPutRequest,
    snapshot_ctx: tuple[Any, int, dict[str, Any] | None],
    payload_ctx: tuple[str, int, str | None, int | None],
) -> PendingStatePutResponse:
    """Insert or update a live pending state slot after settled precondition checks."""
    existing, cur_ver, cur_snap = snapshot_ctx
    canon_text, _new_bytes, ts_filename, ts_schema_ver = payload_ctx
    conflict_extra = {"currentVersion": cur_ver, "current": cur_snap}
    if slot == "pending_replay":
        rec_id = req.payload.recordClientId  # type: ignore[union-attr]
        await pg_assert_settled_record_live(
            env.conn, env.user_id, rec_id, conflict_extra=conflict_extra
        )
    else:
        ep_id = req.payload.epochClientId  # type: ignore[union-attr]
        ep_rev = req.payload.epochRevision  # type: ignore[union-attr]
        if ep_id is not None:
            await pg_assert_settled_epoch_active(
                env.conn, env.user_id, ep_id, ep_rev, conflict_extra=conflict_extra
            )

    _check_upsert_version(existing, req.expectedVersion, cur_ver, cur_snap, "pending state")
    if existing is None:
        new_ver, b_seq, updated, next_c = await _pg_insert_pending_row(env, slot, payload_ctx)
    else:
        new_ver, b_seq, updated, next_c = await _pg_update_pending_row(
            env, slot, existing, payload_ctx
        )
    next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
    await pg_save_user_b_counters(env.conn, env.user_id, next_c)
    return build_pending_response(
        slot,
        version=new_ver,
        state_seq=b_seq,
        training_meta=(ts_filename, ts_schema_ver),
        counters=next_c,
        outcome=(updated, True, json.loads(canon_text)),
    )
