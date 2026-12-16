"""Thread-safe in-memory SyncStateRepository sharing lock and state with Auth + Settled repos."""
from __future__ import annotations

import copy
from datetime import UTC, datetime
import json
from typing import Any

from app.config import AppSettings
from app.sync_settled_repo import (
    InMemorySyncSettledRepository,
    MemSettingsRow,
    MemUserSyncState,
    check_sync_quotas,
)
from app.sync_state_common import (
    CANONICAL_STAGE_ORDER,
    DecodedStateCursor,
    PullQuerySpec,
    SyncStateRepository,
    build_pull_state_response,
    build_settings_response,
    decode_and_verify_state_cursor,
    prepare_archive_put,
    prepare_pending_put,
    prepare_settings_put,
    raise_version_conflict,
    resolve_pull_snapshot_window,
    settings_item_dict,
)
from app.sync_state_memory_ops import (
    mem_clear_archive_unlocked,
    mem_clear_pending_unlocked,
    mem_require_active_user,
    mem_upsert_archive_unlocked,
    mem_upsert_pending_unlocked,
)
from app.sync_state_memory_pull import mem_collect_pull_items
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


class InMemorySyncStateRepository(SyncStateRepository):
    """Thread-safe in-memory SyncStateRepository sharing lock and state with Auth + Settled."""

    def __init__(
        self,
        *,
        auth_repo: Any,
        settled_repo: InMemorySyncSettledRepository | None = None,
    ) -> None:
        self._auth_repo = auth_repo
        self._settled_repo = settled_repo
        self._lock = auth_repo.lock
        self._fallback_states: dict[str, MemUserSyncState] = {}
        self._fallback_b_seq = 0
        if hasattr(auth_repo, "attach_sync_state_repo"):
            auth_repo.attach_sync_state_repo(self)

    def purge_user_unlocked(self, user_id: str) -> None:
        """Delete all stored state for user_id while caller holds lock."""
        self._fallback_states.pop(user_id, None)
        if self._settled_repo is not None:
            self._settled_repo.purge_user_unlocked(user_id)

    def has_any_rows_for_user(self, user_id: str) -> bool:
        """Return whether any B-path rows exist in memory for user_id."""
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
        """Return current B-path monotonic sequence counter."""
        with self._lock:
            if self._settled_repo is not None:
                return self._settled_repo.peek_b_seq_counter_unlocked()
            return self._fallback_b_seq

    def _get_or_create_state_unlocked(self, user_id: str) -> MemUserSyncState:
        if self._settled_repo is not None:
            return self._settled_repo.get_or_create_user_state_unlocked(user_id)
        return self._fallback_states.setdefault(user_id, MemUserSyncState())

    def _peek_state_unlocked(self, user_id: str) -> MemUserSyncState | None:
        if self._settled_repo is not None:
            return self._settled_repo.peek_user_state_unlocked(user_id)
        return self._fallback_states.get(user_id)

    def _alloc_b_seq_unlocked(self) -> int:
        if self._settled_repo is not None:
            return self._settled_repo.allocate_b_seq_unlocked()
        self._fallback_b_seq += 1
        return self._fallback_b_seq

    def _require_active_user_unlocked(self, user_id: str) -> None:
        mem_require_active_user(self._auth_repo, user_id)

    async def put_settings(
        self,
        user_id: str,
        req: SettingsPutRequest,
        *,
        settings: AppSettings,
    ) -> SettingsPutResponse:
        canon_text, new_bytes = prepare_settings_put(req, settings)
        now = datetime.now(UTC)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            existing = st.settings_row
            stored_payload = json.loads(canon_text)
            if existing is None:
                if req.expectedVersion != 0:
                    raise_version_conflict(
                        "expectedVersion must be 0 when settings absent",
                        current_version=0,
                        current_snapshot=None,
                    )
                next_c = check_sync_quotas(st.counters, settings, delta_bytes=new_bytes)
                b_seq = self._alloc_b_seq_unlocked()
                st.settings_row = MemSettingsRow(
                    version=1,
                    state_seq=b_seq,
                    payload=stored_payload,
                    payload_bytes=new_bytes,
                    updated_at=now,
                )
                next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
                st.counters = next_c
                return build_settings_response(
                    version=1,
                    state_seq=b_seq,
                    updated_at=now,
                    counters=next_c,
                    payload_obj=stored_payload,
                )

            if req.expectedVersion != existing.version:
                cur_snap = settings_item_dict(
                    version=existing.version,
                    state_seq=existing.state_seq,
                    updated_at=existing.updated_at,
                    payload=existing.payload,
                )
                raise_version_conflict(
                    "settings version mismatch",
                    current_version=existing.version,
                    current_snapshot=cur_snap,
                )
            next_c = check_sync_quotas(
                st.counters,
                settings,
                delta_bytes=new_bytes - existing.payload_bytes,
            )
            b_seq = self._alloc_b_seq_unlocked()
            existing.version += 1
            existing.state_seq = b_seq
            existing.payload = stored_payload
            existing.payload_bytes = new_bytes
            existing.updated_at = now
            next_c.state_seq_watermark = max(next_c.state_seq_watermark, b_seq)
            st.counters = next_c
            return build_settings_response(
                version=existing.version,
                state_seq=b_seq,
                updated_at=now,
                counters=next_c,
                payload_obj=stored_payload,
            )

    async def put_review_archive(
        self,
        user_id: str,
        archive_id: str,
        req: ReviewArchivePutRequest,
        *,
        settings: AppSettings,
    ) -> ReviewArchivePutResponse:
        canon_text, new_bytes = prepare_archive_put(archive_id, req, settings)
        now = datetime.now(UTC)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            if req.payload is None:
                return mem_clear_archive_unlocked(
                    st,
                    archive_id,
                    self._alloc_b_seq_unlocked,
                    expected_version=req.expectedVersion,
                    now=now,
                    settings=settings,
                )
            return mem_upsert_archive_unlocked(
                st,
                archive_id,
                self._alloc_b_seq_unlocked,
                expected_version=req.expectedVersion,
                payload_ctx=(canon_text, new_bytes, now),
                settings=settings,
            )

    async def put_pending_state(
        self,
        user_id: str,
        slot: str,
        req: PendingTrainingPutRequest | PendingReplayPutRequest,
        *,
        settings: AppSettings,
    ) -> PendingStatePutResponse:
        canon_text, new_bytes, ts_filename, ts_schema_ver = prepare_pending_put(slot, req, settings)
        now = datetime.now(UTC)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._get_or_create_state_unlocked(user_id)
            if req.payload is None:
                return mem_clear_pending_unlocked(
                    st,
                    slot,
                    self._alloc_b_seq_unlocked,
                    expected_version=req.expectedVersion,
                    now=now,
                    settings=settings,
                )
            return mem_upsert_pending_unlocked(
                st,
                slot,
                self._alloc_b_seq_unlocked,
                req=req,
                payload_ctx=(canon_text, new_bytes, ts_filename, ts_schema_ver, now),
                settings=settings,
            )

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
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = copy.deepcopy(self._peek_state_unlocked(user_id) or MemUserSyncState())
            window = resolve_pull_snapshot_window(
                st.counters.settled_seq_watermark,
                st.counters.state_seq_watermark,
                decoded_cursor=decoded_cursor,
                query=query,
            )
            emitted = mem_collect_pull_items(
                st,
                query=query,
                window=window,
                decoded_cursor=decoded_cursor,
            )
            return build_pull_state_response(
                user_id,
                query=query,
                window=window,
                emitted=emitted,
                limit=limit,
                settings=settings,
            )
