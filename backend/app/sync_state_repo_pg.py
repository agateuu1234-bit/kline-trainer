"""PostgreSQL-backed SyncStateRepository for WP-B4 Sync State Stream."""
from __future__ import annotations

from typing import Any

from app.config import AppSettings
from app.sync_settled_models import SyncError
from app.sync_state_common import (
    CANONICAL_STAGE_ORDER,
    DecodedStateCursor,
    PullQuerySpec,
    SyncStateRepository,
    build_pull_state_response,
    decode_and_verify_state_cursor,
    prepare_archive_put,
    prepare_pending_put,
    prepare_settings_put,
    resolve_pull_snapshot_window,
)
from app.sync_state_models import (
    PendingReplayPutRequest,
    PendingStatePutResponse,
    PendingTrainingPutRequest,
    PullStateResponse,
    ReviewArchivePutRequest,
    ReviewArchivePutResponse,
    SettingsPutRequest,
    SettingsPutResponse,
)
from app.sync_state_pg_ops import (
    pg_collect_pull_rows,
    pg_lock_active_user,
    raise_pg_unavailable_if_db_error,
)
from app.sync_state_pg_writes import (
    PgWriteEnv,
    archive_snapshot_pg,
    pending_snapshot_pg,
    pg_clear_pending_state,
    pg_clear_review_archive,
    pg_put_settings_txn,
    pg_upsert_pending_state,
    pg_upsert_review_archive,
)


class AsyncpgSyncStateRepository(SyncStateRepository):
    """PostgreSQL SyncStateRepository with FOR UPDATE mutations & REPEATABLE READ pulls."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool

    async def put_settings(
        self,
        user_id: str,
        req: SettingsPutRequest,
        *,
        settings: AppSettings,
    ) -> SettingsPutResponse:
        canon_text, new_bytes = prepare_settings_put(req, settings)
        try:
            async with self._pool.acquire() as conn, conn.transaction():
                counters = await pg_lock_active_user(conn, user_id)
                env = PgWriteEnv(conn=conn, user_id=user_id, counters=counters, settings=settings)
                return await pg_put_settings_txn(
                    env,
                    expected_version=req.expectedVersion,
                    canon_text=canon_text,
                    new_bytes=new_bytes,
                )
        except SyncError:
            raise
        except Exception as exc:
            raise_pg_unavailable_if_db_error(exc)

    async def put_review_archive(
        self,
        user_id: str,
        archive_id: str,
        req: ReviewArchivePutRequest,
        *,
        settings: AppSettings,
    ) -> ReviewArchivePutResponse:
        canon_text, new_bytes = prepare_archive_put(archive_id, req, settings)
        try:
            async with self._pool.acquire() as conn, conn.transaction():
                counters = await pg_lock_active_user(conn, user_id)
                existing = await conn.fetchrow(
                    """
                    SELECT version, state_seq, payload, payload_bytes, updated_at, deleted_at
                      FROM public.sync_review_archives
                     WHERE user_id = $1 AND archive_id = $2::uuid
                    """,
                    user_id,
                    archive_id,
                )
                env = PgWriteEnv(conn=conn, user_id=user_id, counters=counters, settings=settings)
                snapshot_ctx = (existing, *archive_snapshot_pg(archive_id, existing))
                if req.payload is None:
                    return await pg_clear_review_archive(
                        env,
                        archive_id,
                        expected_version=req.expectedVersion,
                        snapshot_ctx=snapshot_ctx,
                    )
                return await pg_upsert_review_archive(
                    env,
                    archive_id,
                    expected_version=req.expectedVersion,
                    snapshot_ctx=snapshot_ctx,
                    payload_ctx=(canon_text, new_bytes),
                )
        except SyncError:
            raise
        except Exception as exc:
            raise_pg_unavailable_if_db_error(exc)

    async def put_pending_state(
        self,
        user_id: str,
        slot: str,
        req: PendingTrainingPutRequest | PendingReplayPutRequest,
        *,
        settings: AppSettings,
    ) -> PendingStatePutResponse:
        payload_ctx = prepare_pending_put(slot, req, settings)
        try:
            async with self._pool.acquire() as conn, conn.transaction():
                counters = await pg_lock_active_user(conn, user_id)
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
                env = PgWriteEnv(conn=conn, user_id=user_id, counters=counters, settings=settings)
                snapshot_ctx = (existing, *pending_snapshot_pg(slot, existing))
                if req.payload is None:
                    return await pg_clear_pending_state(
                        env,
                        slot,
                        expected_version=req.expectedVersion,
                        snapshot_ctx=snapshot_ctx,
                    )
                return await pg_upsert_pending_state(
                    env,
                    slot,
                    req=req,
                    snapshot_ctx=snapshot_ctx,
                    payload_ctx=payload_ctx,
                )
        except SyncError:
            raise
        except Exception as exc:
            raise_pg_unavailable_if_db_error(exc)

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
        query = PullQuerySpec(
            since_state_seq=since_state_seq,
            namespaces=tuple(ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces),
            at_settled_seq=at_settled_seq,
            max_state_seq=max_state_seq,
        )
        decoded_cursor: DecodedStateCursor | None = None
        if cursor is not None:
            decoded_cursor = decode_and_verify_state_cursor(
                cursor,
                user_id=user_id,
                query=query,
                settings=settings,
            )
        try:
            async with (
                self._pool.acquire() as conn,
                conn.transaction(isolation="repeatable_read"),
            ):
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
                window = resolve_pull_snapshot_window(
                    int(user_row["settled_seq_watermark"]),
                    int(user_row["state_seq_watermark"]),
                    decoded_cursor=decoded_cursor,
                    query=query,
                )
                emitted = await pg_collect_pull_rows(
                    conn,
                    user_id,
                    query=query,
                    max_state_seq=window.max_state_seq,
                    decoded_cursor=decoded_cursor,
                    limit=limit,
                )
                return build_pull_state_response(
                    user_id,
                    query=query,
                    window=window,
                    emitted=emitted,
                    limit=limit,
                    settings=settings,
                )
        except SyncError:
            raise
        except Exception as exc:
            raise_pg_unavailable_if_db_error(exc)
