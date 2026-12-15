"""Repositories and shared state transitions for WP-B3 Sync Settled Stream."""
from __future__ import annotations

from abc import ABC, abstractmethod
import copy
from dataclasses import dataclass, field
from datetime import datetime, timezone
import json
from typing import Any, Optional

from app.auth_routes import is_db_unavailable_error
from app.config import AppSettings
from app.sync_settled_models import (
    INT32_MAX,
    DeletedIdentityItem,
    EpochCreateOp,
    EpochDeleteOp,
    EpochItem,
    EpochPayload,
    EpochResetEmptyOp,
    EpochRolloverOp,
    EpochUpdateOp,
    RecordCreateOp,
    RecordItem,
    RecordPayload,
    SettledPullResponse,
    SettledPushRequest,
    SettledPushResultItem,
    SettledPushResponse,
    SyncError,
    TradeOpItem,
    TradeOpPayload,
    canonical_json_bytes_text,
    compute_op_digest,
    epoch_payload_to_canonical_dict,
    normalize_signed_zero,
    record_payload_to_canonical_dict,
    retype_epoch_payload_from_jsonb,
    retype_record_payload_from_jsonb,
    retype_trade_op_payload_from_jsonb,
    trade_op_payload_to_canonical_dict,
    verify_record_and_fold,
)


def _uuid_str(val: Any) -> str:
    return str(val).lower()


uuid_str = _uuid_str


def _opt_uuid_str(val: Any) -> Optional[str]:
    return None if val is None else str(val).lower()


def _decode_jsonb_obj(raw: Any) -> dict[str, Any]:
    if isinstance(raw, str):
        raw = json.loads(raw)
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "expected JSONB object")
    return raw


decode_jsonb_obj = _decode_jsonb_obj


@dataclass
class SyncUserCounters:
    sync_payload_bytes: int = 0
    sync_live_epochs: int = 0
    sync_total_epochs: int = 0
    sync_live_records: int = 0
    sync_deleted_records: int = 0
    sync_live_trade_ops: int = 0
    sync_deleted_trade_ops: int = 0
    settled_seq_watermark: int = 0
    sync_live_review_archives: int = 0
    sync_total_review_archives: int = 0
    state_seq_watermark: int = 0


def _check_quotas(
    counters: SyncUserCounters,
    settings: AppSettings,
    *,
    delta_bytes: int = 0,
    delta_live_epochs: int = 0,
    delta_total_epochs: int = 0,
    delta_live_records: int = 0,
    delta_deleted_records: int = 0,
    delta_live_trade_ops: int = 0,
    delta_deleted_trade_ops: int = 0,
) -> SyncUserCounters:
    projected = SyncUserCounters(
        sync_payload_bytes=counters.sync_payload_bytes + delta_bytes,
        sync_live_epochs=counters.sync_live_epochs + delta_live_epochs,
        sync_total_epochs=counters.sync_total_epochs + delta_total_epochs,
        sync_live_records=counters.sync_live_records + delta_live_records,
        sync_deleted_records=counters.sync_deleted_records + delta_deleted_records,
        sync_live_trade_ops=counters.sync_live_trade_ops + delta_live_trade_ops,
        sync_deleted_trade_ops=counters.sync_deleted_trade_ops + delta_deleted_trade_ops,
        settled_seq_watermark=counters.settled_seq_watermark,
        sync_live_review_archives=counters.sync_live_review_archives,
        sync_total_review_archives=counters.sync_total_review_archives,
        state_seq_watermark=counters.state_seq_watermark,
    )
    if (
        projected.sync_payload_bytes < 0
        or projected.sync_live_epochs < 0
        or projected.sync_total_epochs < projected.sync_live_epochs
        or projected.sync_live_records < 0
        or projected.sync_deleted_records < 0
        or projected.sync_live_trade_ops < 0
        or projected.sync_deleted_trade_ops < 0
    ):
        raise SyncError(500, "internal_error", "negative sync counter projection")
    _assert_b_counter_invariants(projected)

    if delta_bytes > 0 and projected.sync_payload_bytes > settings.sync_max_payload_bytes:
        raise SyncError(409, "sync_quota_exceeded", "sync payload byte quota exceeded")
    if delta_live_epochs > 0 and projected.sync_live_epochs > settings.sync_max_live_epochs:
        raise SyncError(409, "sync_quota_exceeded", "sync live epoch quota exceeded")
    if delta_total_epochs > 0 and projected.sync_total_epochs > 10 * settings.sync_max_live_epochs:
        raise SyncError(409, "sync_quota_exceeded", "sync physical epoch quota exceeded")
    if delta_live_records > 0 and projected.sync_live_records > settings.sync_max_live_records:
        raise SyncError(409, "sync_quota_exceeded", "sync live record quota exceeded")
    if (
        delta_live_records > 0 or delta_deleted_records > 0
    ) and (
        projected.sync_live_records + projected.sync_deleted_records
    ) > 10 * settings.sync_max_live_records:
        raise SyncError(409, "sync_quota_exceeded", "sync physical record quota exceeded")
    if delta_live_trade_ops > 0 and projected.sync_live_trade_ops > settings.sync_max_live_trade_ops:
        raise SyncError(409, "sync_quota_exceeded", "sync live trade op quota exceeded")
    if (
        delta_live_trade_ops > 0 or delta_deleted_trade_ops > 0
    ) and (
        projected.sync_live_trade_ops + projected.sync_deleted_trade_ops
    ) > 10 * settings.sync_max_live_trade_ops:
        raise SyncError(409, "sync_quota_exceeded", "sync physical trade op quota exceeded")
    return projected


def _assert_b_counter_invariants(projected: SyncUserCounters) -> None:
    if (
        projected.sync_payload_bytes < 0
        or projected.sync_live_review_archives < 0
        or projected.sync_total_review_archives < projected.sync_live_review_archives
        or projected.settled_seq_watermark < 0
        or projected.state_seq_watermark < 0
    ):
        raise SyncError(500, "internal_error", "negative sync state counter projection")


def _check_b_quota_bounds(
    projected: SyncUserCounters,
    settings: AppSettings,
    deltas: tuple[int, int, int],
) -> None:
    delta_bytes, delta_live, delta_total = deltas
    _assert_b_counter_invariants(projected)
    checks = (
        (
            delta_bytes,
            projected.sync_payload_bytes,
            settings.sync_max_payload_bytes,
            "sync payload byte",
        ),
        (
            delta_live,
            projected.sync_live_review_archives,
            settings.sync_max_live_review_archives,
            "sync live review archive",
        ),
        (
            delta_total,
            projected.sync_total_review_archives,
            settings.sync_max_total_review_archives,
            "sync physical review archive",
        ),
    )
    for delta_v, projected_v, limit_v, label in checks:
        if delta_v > 0 and projected_v > limit_v:
            raise SyncError(409, "sync_quota_exceeded", f"{label} quota exceeded")


def apply_b_archive_quotas(
    counters: SyncUserCounters,
    settings: AppSettings,
    *,
    delta_bytes: int = 0,
    delta_live_review_archives: int = 0,
    delta_total_review_archives: int = 0,
) -> SyncUserCounters:
    """Apply and enforce WP-B4 B-path payload byte and review-archive count quotas."""
    projected = SyncUserCounters(
        sync_payload_bytes=counters.sync_payload_bytes + delta_bytes,
        sync_live_epochs=counters.sync_live_epochs,
        sync_total_epochs=counters.sync_total_epochs,
        sync_live_records=counters.sync_live_records,
        sync_deleted_records=counters.sync_deleted_records,
        sync_live_trade_ops=counters.sync_live_trade_ops,
        sync_deleted_trade_ops=counters.sync_deleted_trade_ops,
        settled_seq_watermark=counters.settled_seq_watermark,
        sync_live_review_archives=counters.sync_live_review_archives + delta_live_review_archives,
        sync_total_review_archives=(
            counters.sync_total_review_archives + delta_total_review_archives
        ),
        state_seq_watermark=counters.state_seq_watermark,
    )
    _check_b_quota_bounds(
        projected,
        settings,
        (delta_bytes, delta_live_review_archives, delta_total_review_archives),
    )
    return projected


check_sync_quotas = apply_b_archive_quotas


def _digest_epoch_create(epoch_id: str, payload: EpochPayload) -> str:
    return compute_op_digest("epoch_create", epoch_id, epoch_payload_to_canonical_dict(payload))


def _digest_epoch_update(op: EpochUpdateOp) -> str:
    return compute_op_digest("epoch_update", op.base_epoch_version, op.custom_name, op.note)


def _digest_epoch_rollover(op: EpochRolloverOp) -> str:
    return compute_op_digest(
        "epoch_rollover",
        op.retire_epoch_id,
        op.base_epoch_version,
        op.ended_at,
        op.new_epoch_id,
        epoch_payload_to_canonical_dict(op.new_payload),
    )


def _digest_epoch_reset_empty(op: EpochResetEmptyOp) -> str:
    return compute_op_digest(
        "epoch_reset_empty",
        op.base_epoch_version,
        op.started_at,
        normalize_signed_zero(op.initial_capital),
        op.custom_name,
        op.note,
    )


def _digest_record_create_inputs(
    record_id: str,
    epoch_id: str,
    epoch_revision: int,
    canon_record: dict[str, Any],
    canon_ops: list[tuple[str, int, dict[str, Any]]],
) -> str:
    canonical_order_ops = sorted(canon_ops, key=lambda item: (item[1], item[0]))
    return compute_op_digest(
        "record_create", record_id, epoch_id, epoch_revision, canon_record, canonical_order_ops
    )


def _digest_record_create_op(op: RecordCreateOp) -> str:
    canon_rec = record_payload_to_canonical_dict(op.record)
    canon_ops = [
        (t.op_id, t.op_index, trade_op_payload_to_canonical_dict(t.payload))
        for t in sorted(op.trade_operations, key=lambda item: (item.op_index, item.op_id))
    ]
    return _digest_record_create_inputs(op.record_id, op.epoch_id, op.epoch_revision, canon_rec, canon_ops)


def _epoch_row_to_item(
    *,
    epoch_id: str,
    epoch_number: int,
    revision: int,
    epoch_version: int,
    status: str,
    current_capital: float,
    last_record_id: Optional[str],
    supersedes_epoch_id: Optional[str],
    created_seq: int,
    archived_seq: Optional[int],
    sync_seq: int,
    raw_payload: Any,
) -> EpochItem:
    retyped = retype_epoch_payload_from_jsonb(_decode_jsonb_obj(raw_payload))
    return EpochItem(
        epoch_id=_uuid_str(epoch_id),
        epoch_number=int(epoch_number),
        revision=int(revision),
        epoch_version=int(epoch_version),
        status=status,  # type: ignore[arg-type]
        current_capital=float(current_capital),
        last_record_id=_opt_uuid_str(last_record_id),
        supersedes_epoch_id=_opt_uuid_str(supersedes_epoch_id),
        created_seq=int(created_seq),
        archived_seq=None if archived_seq is None else int(archived_seq),
        sync_seq=int(sync_seq),
        payload=EpochPayload.model_validate(retyped),
    )


def _record_row_to_item(
    *,
    record_id: str,
    epoch_id: str,
    epoch_revision: int,
    sync_seq: int,
    raw_payload: Any,
) -> RecordItem:
    retyped = retype_record_payload_from_jsonb(_decode_jsonb_obj(raw_payload))
    return RecordItem(
        record_id=_uuid_str(record_id),
        epoch_id=_uuid_str(epoch_id),
        epoch_revision=int(epoch_revision),
        sync_seq=int(sync_seq),
        payload=RecordPayload.model_validate(retyped),
    )


def _trade_op_row_to_item(
    *,
    op_id: str,
    record_id: str,
    epoch_id: str,
    op_index: int,
    sync_seq: int,
    raw_payload: Any,
) -> TradeOpItem:
    retyped = retype_trade_op_payload_from_jsonb(_decode_jsonb_obj(raw_payload))
    return TradeOpItem(
        op_id=_uuid_str(op_id),
        record_id=_uuid_str(record_id),
        epoch_id=_uuid_str(epoch_id),
        op_index=int(op_index),
        sync_seq=int(sync_seq),
        payload=TradeOpPayload.model_validate(retyped),
    )


def _select_seq_groups(
    *,
    ep_keys: list[tuple[int, str]],
    rec_keys: list[tuple[int, str]],
    del_rows: list[DeletedIdentityItem],
    op_counts_by_record: dict[str, int],
    limit: int,
    max_trade_ops: int,
) -> tuple[list[str], list[str], list[DeletedIdentityItem], Optional[int], bool]:
    """Walk merged sync_seq groups whole; stop before subsequent groups exceed limit or max_trade_ops."""
    groups: dict[int, tuple[list[str], list[str], list[DeletedIdentityItem]]] = {}
    for seq, eid in ep_keys:
        bucket = groups.setdefault(seq, ([], [], []))
        bucket[0].append(eid)
    for seq, rid in rec_keys:
        bucket = groups.setdefault(seq, ([], [], []))
        bucket[1].append(rid)
    for item in del_rows:
        bucket = groups.setdefault(item.sync_seq, ([], [], []))
        bucket[2].append(item)

    sorted_seqs = sorted(groups.keys())
    emitted_epoch_ids: list[str] = []
    emitted_record_ids: list[str] = []
    emitted_deleted: list[DeletedIdentityItem] = []
    total_cursor = 0
    total_ops = 0
    page_max_seq: Optional[int] = None
    has_more = False

    for idx, seq in enumerate(sorted_seqs):
        eids, rids, dels = groups[seq]
        group_cursor = len(eids) + len(rids) + len(dels)
        group_ops = sum(op_counts_by_record.get(rid, 0) for rid in rids)
        if idx > 0 and (
            total_cursor + group_cursor > limit or total_ops + group_ops > max_trade_ops
        ):
            has_more = True
            break
        emitted_epoch_ids.extend(eids)
        emitted_record_ids.extend(rids)
        emitted_deleted.extend(dels)
        total_cursor += group_cursor
        total_ops += group_ops
        page_max_seq = seq

    return emitted_epoch_ids, emitted_record_ids, emitted_deleted, page_max_seq, has_more


def _retirement_probe_ids(
    *,
    admitted_epochs: list[EpochItem],
    closure_epochs: list[EpochItem],
    admitted_deleted: list[DeletedIdentityItem],
    active_epoch_id: Optional[str],
) -> list[str]:
    """Collect distinct predecessor/client-active epoch IDs needed for retirement closure."""
    already_seen = (
        {e.epoch_id for e in admitted_epochs}
        | {e.epoch_id for e in closure_epochs}
        | {d.entity_id for d in admitted_deleted if d.entity_type == "epoch"}
    )
    active_incoming = [
        e for e in (admitted_epochs + closure_epochs) if e.status == "active"
    ]
    probe: list[str] = []
    if active_incoming:
        incoming_ids = {e.epoch_id for e in active_incoming}
        if (
            active_epoch_id is not None
            and active_epoch_id not in incoming_ids
            and active_epoch_id not in already_seen
        ):
            probe.append(active_epoch_id)
            already_seen.add(active_epoch_id)
        for ep in active_incoming:
            sup = ep.supersedes_epoch_id
            if sup is not None and sup not in already_seen:
                probe.append(sup)
                already_seen.add(sup)
    return probe


def _finalize_pull_response(
    *,
    since_seq: int,
    page_max_seq: Optional[int],
    watermark: int,
    has_more: bool,
    epochs: list[EpochItem],
    closure_epochs: list[EpochItem],
    records: list[RecordItem],
    trade_operations: list[TradeOpItem],
    deleted_identities: list[DeletedIdentityItem],
    closure_deleted_identities: list[DeletedIdentityItem],
) -> SettledPullResponse:
    # Strict non-rewinding cursor per Spec §5: closure_* NEVER advance next_seq.
    next_seq = page_max_seq if page_max_seq is not None else since_seq
    return SettledPullResponse(
        epochs=epochs,
        closure_epochs=closure_epochs,
        records=records,
        trade_operations=trade_operations,
        deleted_identities=deleted_identities,
        closure_deleted_identities=closure_deleted_identities,
        next_seq=next_seq,
        settled_seq_watermark=watermark,
        has_more=has_more,
    )


class SyncSettledRepository(ABC):
    """Abstract repository interface for WP-B3 A-Path settled sync stream."""

    @abstractmethod
    async def push_ops(
        self,
        user_id: str,
        req: SettledPushRequest,
        *,
        settings: AppSettings,
    ) -> SettledPushResponse:
        raise NotImplementedError

    @abstractmethod
    async def pull_since(
        self,
        user_id: str,
        *,
        since_seq: int,
        limit: int,
        settings: AppSettings,
        active_epoch_id: Optional[str] = None,
    ) -> SettledPullResponse:
        raise NotImplementedError


@dataclass
class _MemEpochRow:
    epoch_id: str
    epoch_number: int
    revision: int
    epoch_version: int
    status: str
    created_seq: int
    archived_seq: Optional[int]
    supersedes_epoch_id: Optional[str]
    current_capital: float
    last_record_id: Optional[str]
    last_op_digest: str
    sync_seq: int
    payload: dict[str, Any]
    payload_bytes: int
    created_at: datetime
    updated_at: datetime
    deleted_at: Optional[datetime] = None


@dataclass
class _MemRecordRow:
    record_id: str
    epoch_id: str
    epoch_revision: int
    sync_seq: int
    payload: dict[str, Any]
    payload_bytes: int
    created_at: datetime


@dataclass
class _MemTradeOpRow:
    op_id: str
    record_id: str
    op_index: int
    sync_seq: int
    payload: dict[str, Any]
    payload_bytes: int
    created_at: datetime


@dataclass
class _MemDeletedIdentityRow:
    entity_type: str
    entity_id: str
    cascade_parent_epoch_id: Optional[str]
    deleted_seq: int
    deleted_at: datetime


@dataclass
class _MemSettingsRow:
    version: int
    state_seq: int
    payload: dict[str, Any]
    payload_bytes: int
    updated_at: datetime


@dataclass
class _MemReviewArchiveRow:
    archive_id: str
    version: int
    state_seq: int
    payload: dict[str, Any] | None
    payload_bytes: int
    created_at: datetime
    updated_at: datetime
    deleted_at: datetime | None


@dataclass
class _MemPendingStateRow:
    slot: str
    version: int
    state_seq: int
    payload: dict[str, Any] | None
    training_set_filename: str | None
    training_set_schema_version: int | None
    payload_bytes: int
    updated_at: datetime


@dataclass
class _MemUserSyncState:
    counters: SyncUserCounters = field(default_factory=SyncUserCounters)
    epochs: dict[str, _MemEpochRow] = field(default_factory=dict)
    records: dict[str, _MemRecordRow] = field(default_factory=dict)
    trade_ops: dict[str, _MemTradeOpRow] = field(default_factory=dict)
    deleted: dict[tuple[str, str], _MemDeletedIdentityRow] = field(default_factory=dict)
    settings_row: _MemSettingsRow | None = None
    review_archives: dict[str, _MemReviewArchiveRow] = field(default_factory=dict)
    pending_states: dict[str, _MemPendingStateRow] = field(default_factory=dict)


MemSettingsRow = _MemSettingsRow
MemReviewArchiveRow = _MemReviewArchiveRow
MemPendingStateRow = _MemPendingStateRow
MemUserSyncState = _MemUserSyncState


class InMemorySyncSettledRepository(SyncSettledRepository):
    """Thread-safe in-memory SyncSettledRepository sharing AuthRepository._lock with CoW rollback."""

    def __init__(self, *, auth_repo: Any) -> None:
        self._auth_repo = auth_repo
        self._lock = auth_repo._lock
        self._seq_counter = 0
        self._b_seq_counter = 0
        self._states: dict[str, _MemUserSyncState] = {}
        if hasattr(auth_repo, "attach_sync_repo"):
            auth_repo.attach_sync_repo(self)

    def purge_user_unlocked(self, user_id: str) -> None:
        """Purge all A+B state for user_id while caller holds auth_repo._lock."""
        self._states.pop(user_id, None)

    def get_or_create_user_state_unlocked(self, user_id: str) -> _MemUserSyncState:
        return self._states.setdefault(user_id, _MemUserSyncState())

    def peek_user_state_unlocked(self, user_id: str) -> _MemUserSyncState | None:
        return self._states.get(user_id)

    def allocate_b_seq_unlocked(self) -> int:
        self._b_seq_counter += 1
        return self._b_seq_counter

    def peek_b_seq_counter_unlocked(self) -> int:
        return self._b_seq_counter

    def has_any_rows_for_user(self, user_id: str) -> bool:
        with self._lock:
            st = self._states.get(user_id)
            if st is None:
                return False
            return bool(
                st.epochs
                or st.records
                or st.trade_ops
                or st.deleted
                or st.settings_row is not None
                or st.review_archives
                or st.pending_states
            )

    def get_user_counters(self, user_id: str) -> SyncUserCounters:
        with self._lock:
            st = self._states.get(user_id)
            return copy.deepcopy(st.counters) if st is not None else SyncUserCounters()

    def _require_active_user_unlocked(self, user_id: str) -> None:
        if not self._auth_repo.is_user_active_sync(user_id):
            raise SyncError(401, "unauthorized", "user missing or inactive")

    async def push_ops(
        self,
        user_id: str,
        req: SettledPushRequest,
        *,
        settings: AppSettings,
    ) -> SettledPushResponse:
        now = datetime.now(timezone.utc)
        with self._lock:
            self._require_active_user_unlocked(user_id)
            orig_state = self._states.get(user_id)
            work = copy.deepcopy(orig_state) if orig_state is not None else _MemUserSyncState()
            work_seq = [self._seq_counter, self._b_seq_counter]
            applied_flags = [False, False]
            results: list[SettledPushResultItem] = []

            def next_seq(*, is_b: bool = False) -> int:
                slot = 1 if is_b else 0
                work_seq[slot] += 1
                applied_flags[slot] = True
                return work_seq[slot]

            for idx, op in enumerate(req.ops):
                results.append(self._dispatch_mem_op(work, op, idx, (now, next_seq, settings)))

            self._finalize_mem_push_watermarks(work, work_seq, applied_flags)
            self._states[user_id] = work
            return SettledPushResponse(
                results=results,
                settled_seq_watermark=work.counters.settled_seq_watermark,
            )

    def _dispatch_mem_op(
        self,
        work: _MemUserSyncState,
        op: Any,
        idx: int,
        ctx: tuple[datetime, Any, AppSettings],
    ) -> SettledPushResultItem:
        now, next_seq, settings = ctx
        handlers = {
            EpochCreateOp: self._mem_epoch_create,
            EpochUpdateOp: self._mem_epoch_update,
            EpochRolloverOp: self._mem_epoch_rollover,
            EpochResetEmptyOp: self._mem_epoch_reset_empty,
            EpochDeleteOp: self._mem_epoch_delete,
            RecordCreateOp: self._mem_record_create,
        }
        handler = handlers.get(type(op))
        if handler is None:  # pragma: no cover
            raise SyncError(422, "validation_error", "unknown op kind")
        return handler(work, op, idx, now, next_seq, settings)

    def _finalize_mem_push_watermarks(
        self,
        work: _MemUserSyncState,
        work_seq: list[int],
        applied_flags: list[bool],
    ) -> None:
        if applied_flags[0]:
            work.counters.settled_seq_watermark = max(
                work.counters.settled_seq_watermark, work_seq[0]
            )
            self._seq_counter = work_seq[0]
        if applied_flags[1]:
            work.counters.state_seq_watermark = max(work.counters.state_seq_watermark, work_seq[1])
            self._b_seq_counter = work_seq[1]

    def _mem_epoch_create(
        self,
        work: _MemUserSyncState,
        op: EpochCreateOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        if ("epoch", op.epoch_id) in work.deleted:
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        digest = _digest_epoch_create(op.epoch_id, op.payload)
        existing = work.epochs.get(op.epoch_id)
        if existing is not None:
            if existing.deleted_at is not None:
                raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
            if existing.epoch_version == 1 and existing.last_op_digest == digest:
                return SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=existing.created_seq,
                    epoch_version=1,
                    revision=existing.revision,
                )
            raise SyncError(409, "epoch_id_conflict", "epoch_id already exists")

        if op.payload.status != "active":
            raise SyncError(409, "epoch_transition_forbidden", "initial epoch must be active")
        if work.counters.sync_live_epochs > 0:
            raise SyncError(409, "epoch_transition_forbidden", "subsequent epochs require epoch_rollover")
        max_num = max((e.epoch_number for e in work.epochs.values()), default=0)
        if op.payload.epochNumber <= max_num:
            raise SyncError(409, "epoch_number_conflict", "epochNumber must exceed max historical epoch_number")

        canon_dict = epoch_payload_to_canonical_dict(op.payload)
        _, pbytes = canonical_json_bytes_text(canon_dict)
        work.counters = _check_quotas(
            work.counters,
            settings,
            delta_bytes=pbytes,
            delta_live_epochs=1,
            delta_total_epochs=1,
        )
        seq = next_seq()
        work.epochs[op.epoch_id] = _MemEpochRow(
            epoch_id=op.epoch_id,
            epoch_number=op.payload.epochNumber,
            revision=op.payload.revision,
            epoch_version=1,
            status="active",
            created_seq=seq,
            archived_seq=None,
            supersedes_epoch_id=None,
            current_capital=float(op.payload.initialCapital),
            last_record_id=None,
            last_op_digest=digest,
            sync_seq=seq,
            payload=canon_dict,
            payload_bytes=pbytes,
            created_at=now,
            updated_at=now,
            deleted_at=None,
        )
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=1,
            revision=op.payload.revision,
        )

    def _mem_epoch_update(
        self,
        work: _MemUserSyncState,
        op: EpochUpdateOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        if ("epoch", op.epoch_id) in work.deleted:
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        row = work.epochs.get(op.epoch_id)
        if row is None or row.deleted_at is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        digest = _digest_epoch_update(op)
        if row.last_op_digest == digest and row.epoch_version == op.base_epoch_version + 1:
            return SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="idempotent",
                sync_seq=row.sync_seq,
                epoch_version=row.epoch_version,
                revision=row.revision,
            )
        if row.epoch_version != op.base_epoch_version or row.epoch_version >= INT32_MAX:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version conflict")

        new_payload = dict(row.payload)
        new_payload["customName"] = op.custom_name
        new_payload["note"] = op.note
        _, new_bytes = canonical_json_bytes_text(new_payload)
        work.counters = _check_quotas(
            work.counters, settings, delta_bytes=new_bytes - row.payload_bytes
        )
        seq = next_seq()
        row.epoch_version += 1
        row.last_op_digest = digest
        row.sync_seq = seq
        row.payload = new_payload
        row.payload_bytes = new_bytes
        row.updated_at = now
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=row.epoch_version,
            revision=row.revision,
        )

    def _mem_epoch_rollover(
        self,
        work: _MemUserSyncState,
        op: EpochRolloverOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        if ("epoch", op.retire_epoch_id) in work.deleted or ("epoch", op.new_epoch_id) in work.deleted:
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        digest = _digest_epoch_rollover(op)
        retire_row = work.epochs.get(op.retire_epoch_id)
        new_row = work.epochs.get(op.new_epoch_id)
        if (
            retire_row is not None
            and retire_row.deleted_at is None
            and retire_row.status == "archived"
            and retire_row.epoch_version == op.base_epoch_version + 1
            and retire_row.last_op_digest == digest
            and new_row is not None
            and new_row.deleted_at is None
            and new_row.supersedes_epoch_id == op.retire_epoch_id
        ):
            assert retire_row.archived_seq is not None
            return SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="idempotent",
                sync_seq=retire_row.archived_seq,
                epoch_version=new_row.epoch_version,
                revision=new_row.revision,
            )
        if new_row is not None:
            raise SyncError(409, "epoch_id_conflict", "new_epoch_id already exists")
        if retire_row is None or retire_row.deleted_at is not None:
            raise SyncError(409, "epoch_not_found", "retire_epoch_id does not exist")
        if retire_row.epoch_version != op.base_epoch_version or retire_row.epoch_version >= INT32_MAX:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version conflict")
        if retire_row.status != "active":
            raise SyncError(409, "epoch_not_active", "cannot rollover non-active epoch")
        if op.ended_at < int(retire_row.payload["startedAt"]):
            raise SyncError(422, "validation_error", "ended_at must be >= retire epoch startedAt")
        max_num = max((e.epoch_number for e in work.epochs.values()), default=0)
        if max_num >= INT32_MAX or op.new_payload.epochNumber <= max_num:
            raise SyncError(409, "epoch_number_conflict", "new_payload.epochNumber must exceed max historical epoch_number")

        retire_new_payload = dict(retire_row.payload)
        retire_new_payload["status"] = "archived"
        retire_new_payload["endedAt"] = op.ended_at
        _, retire_new_bytes = canonical_json_bytes_text(retire_new_payload)
        canon_new = epoch_payload_to_canonical_dict(op.new_payload)
        _, new_bytes = canonical_json_bytes_text(canon_new)

        work.counters = _check_quotas(
            work.counters,
            settings,
            delta_bytes=(retire_new_bytes - retire_row.payload_bytes) + new_bytes,
            delta_live_epochs=1,
            delta_total_epochs=1,
        )
        seq = next_seq()
        retire_row.status = "archived"
        retire_row.archived_seq = seq
        retire_row.sync_seq = seq
        retire_row.epoch_version += 1
        retire_row.last_op_digest = digest
        retire_row.payload = retire_new_payload
        retire_row.payload_bytes = retire_new_bytes
        retire_row.updated_at = now

        work.epochs[op.new_epoch_id] = _MemEpochRow(
            epoch_id=op.new_epoch_id,
            epoch_number=op.new_payload.epochNumber,
            revision=1,
            epoch_version=1,
            status="active",
            created_seq=seq,
            archived_seq=None,
            supersedes_epoch_id=op.retire_epoch_id,
            current_capital=float(op.new_payload.initialCapital),
            last_record_id=None,
            last_op_digest=_digest_epoch_create(op.new_epoch_id, op.new_payload),
            sync_seq=seq,
            payload=canon_new,
            payload_bytes=new_bytes,
            created_at=now,
            updated_at=now,
            deleted_at=None,
        )
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=1,
            revision=1,
        )

    def _mem_cascade_b_on_epoch_reset(
        self,
        work: _MemUserSyncState,
        epoch_id: str,
        now: datetime,
        next_seq: Any,
    ) -> None:
        pt_row = work.pending_states.get("pending_training")
        if (
            pt_row is None
            or pt_row.payload is None
            or pt_row.payload.get("epochClientId") != epoch_id
        ):
            return
        pt_row.version += 1
        pt_row.state_seq = next_seq(is_b=True)
        pt_row.payload = None
        pt_row.training_set_filename = None
        pt_row.training_set_schema_version = None
        pt_row.payload_bytes = 0
        pt_row.updated_at = now

    @staticmethod
    def _mem_pending_reset_bytes(work: _MemUserSyncState, epoch_id: str) -> int:
        pt_row = work.pending_states.get("pending_training")
        if pt_row is None or pt_row.payload is None:
            return 0
        return pt_row.payload_bytes if pt_row.payload.get("epochClientId") == epoch_id else 0

    def _mem_epoch_reset_empty(
        self,
        work: _MemUserSyncState,
        op: EpochResetEmptyOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        if ("epoch", op.epoch_id) in work.deleted:
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        row = work.epochs.get(op.epoch_id)
        if row is None or row.deleted_at is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        digest = _digest_epoch_reset_empty(op)
        if row.last_op_digest == digest and row.epoch_version == op.base_epoch_version + 1:
            return SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="idempotent",
                sync_seq=row.sync_seq,
                epoch_version=row.epoch_version,
                revision=row.revision,
            )
        if (
            row.epoch_version != op.base_epoch_version
            or row.epoch_version >= INT32_MAX
            or row.revision >= INT32_MAX
        ):
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version or revision bound conflict")
        if row.status != "active":
            raise SyncError(409, "epoch_not_active", "cannot reset archived epoch")
        if row.last_record_id is not None or any(r.epoch_id == op.epoch_id for r in work.records.values()):
            raise SyncError(409, "epoch_not_empty", "cannot reset epoch with existing records")

        new_revision = row.revision + 1
        new_payload = dict(row.payload)
        new_payload["revision"] = new_revision
        new_payload["startedAt"] = op.started_at
        new_payload["initialCapital"] = normalize_signed_zero(float(op.initial_capital))
        new_payload["customName"] = op.custom_name
        new_payload["note"] = op.note
        _, new_bytes = canonical_json_bytes_text(new_payload)

        old_pending_bytes = self._mem_pending_reset_bytes(work, op.epoch_id)
        work.counters = _check_quotas(
            work.counters,
            settings,
            delta_bytes=(new_bytes - row.payload_bytes) - old_pending_bytes,
        )
        seq = next_seq()
        self._mem_cascade_b_on_epoch_reset(work, op.epoch_id, now, next_seq)
        row.revision = new_revision
        row.epoch_version += 1
        row.current_capital = float(op.initial_capital)
        row.last_op_digest = digest
        row.sync_seq = seq
        row.payload = new_payload
        row.payload_bytes = new_bytes
        row.updated_at = now
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=row.epoch_version,
            revision=new_revision,
        )

    @staticmethod
    def _mem_matching_pending_slots(
        work: _MemUserSyncState, epoch_id: str, child_rec_set: set[str]
    ) -> list[str]:
        targets = (
            ("pending_training", "epochClientId", {epoch_id}),
            ("pending_replay", "recordClientId", child_rec_set),
        )
        matched: list[str] = []
        for slot_name, target_key, allowed in targets:
            prow = work.pending_states.get(slot_name)
            if prow is not None and prow.payload is not None and (
                prow.payload.get(target_key) in allowed
            ):
                matched.append(slot_name)
        return matched

    def _collect_mem_b_cascade_targets(
        self, work: _MemUserSyncState, epoch_id: str, child_rec_ids: list[str]
    ) -> tuple[list[str], list[str], int, int, int]:
        arch_ids = [aid for aid in child_rec_ids if aid in work.review_archives]
        del_arch_bytes = sum(work.review_archives[aid].payload_bytes for aid in arch_ids)
        del_live_arch = sum(1 for aid in arch_ids if work.review_archives[aid].deleted_at is None)
        pending_slots = self._mem_matching_pending_slots(work, epoch_id, set(child_rec_ids))
        del_pending_bytes = sum(work.pending_states[s].payload_bytes for s in pending_slots)
        total_b_bytes = del_arch_bytes + del_pending_bytes
        return arch_ids, pending_slots, total_b_bytes, del_live_arch, len(arch_ids)

    def _apply_mem_b_cascade_delete(
        self,
        work: _MemUserSyncState,
        arch_ids: list[str],
        pending_slots: list[str],
        now: datetime,
        next_seq: Any,
    ) -> None:
        for aid in arch_ids:
            del work.review_archives[aid]
        for slot_name in pending_slots:
            prow = work.pending_states[slot_name]
            prow.version += 1
            prow.state_seq = next_seq(is_b=True)
            prow.payload = None
            prow.training_set_filename = None
            prow.training_set_schema_version = None
            prow.payload_bytes = 0
            prow.updated_at = now

    def _mem_epoch_delete(
        self,
        work: _MemUserSyncState,
        op: EpochDeleteOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        del_row = work.deleted.get(("epoch", op.epoch_id))
        row = work.epochs.get(op.epoch_id)
        if del_row is not None:
            return SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="idempotent",
                sync_seq=del_row.deleted_seq,
                epoch_version=row.epoch_version if row is not None else None,
                revision=row.revision if row is not None else None,
            )
        if row is None or row.deleted_at is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        if row.status != "archived":
            raise SyncError(409, "cannot_delete_active_epoch", "cannot delete active epoch")
        if row.epoch_version != op.base_epoch_version:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version mismatch")

        child_rec_ids = [r.record_id for r in work.records.values() if r.epoch_id == op.epoch_id]
        child_rec_set = set(child_rec_ids)
        child_op_ids = [t.op_id for t in work.trade_ops.values() if t.record_id in child_rec_set]
        del_rec_bytes = sum(work.records[rid].payload_bytes for rid in child_rec_ids)
        del_op_bytes = sum(work.trade_ops[oid].payload_bytes for oid in child_op_ids)
        arch_ids, pending_slots, del_b_bytes, del_live_arch, del_total_arch = (
            self._collect_mem_b_cascade_targets(work, op.epoch_id, child_rec_ids)
        )

        next_counters = _check_quotas(
            work.counters,
            settings,
            delta_bytes=-(row.payload_bytes + del_rec_bytes + del_op_bytes + del_b_bytes),
            delta_live_epochs=-1,
            delta_live_records=-len(child_rec_ids),
            delta_deleted_records=len(child_rec_ids),
            delta_live_trade_ops=-len(child_op_ids),
            delta_deleted_trade_ops=len(child_op_ids),
        )
        work.counters = apply_b_archive_quotas(
            next_counters,
            settings,
            delta_live_review_archives=-del_live_arch,
            delta_total_review_archives=-del_total_arch,
        )
        seq = next_seq()
        for oid in child_op_ids:
            del work.trade_ops[oid]
            work.deleted[("trade_operation", oid)] = _MemDeletedIdentityRow(
                entity_type="trade_operation",
                entity_id=oid,
                cascade_parent_epoch_id=op.epoch_id,
                deleted_seq=seq,
                deleted_at=now,
            )
        for rid in child_rec_ids:
            del work.records[rid]
            work.deleted[("record", rid)] = _MemDeletedIdentityRow(
                entity_type="record",
                entity_id=rid,
                cascade_parent_epoch_id=op.epoch_id,
                deleted_seq=seq,
                deleted_at=now,
            )
        self._apply_mem_b_cascade_delete(work, arch_ids, pending_slots, now, next_seq)
        work.deleted[("epoch", op.epoch_id)] = _MemDeletedIdentityRow(
            entity_type="epoch",
            entity_id=op.epoch_id,
            cascade_parent_epoch_id=None,
            deleted_seq=seq,
            deleted_at=now,
        )
        row.deleted_at = now
        row.sync_seq = seq
        row.updated_at = now
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=row.epoch_version,
            revision=row.revision,
        )

    def _mem_record_create(
        self,
        work: _MemUserSyncState,
        op: RecordCreateOp,
        idx: int,
        now: datetime,
        next_seq: Any,
        settings: AppSettings,
    ) -> SettledPushResultItem:
        if ("epoch", op.epoch_id) in work.deleted or ("record", op.record_id) in work.deleted:
            raise SyncError(409, "identity_tombstoned", "target identity was deleted")
        for top in op.trade_operations:
            if ("trade_operation", top.op_id) in work.deleted:
                raise SyncError(409, "identity_tombstoned", "trade operation id was deleted")

        # Exact Spec §4.2.6 retry-before-fold order
        digest = _digest_record_create_op(op)
        existing_rec = work.records.get(op.record_id)
        if existing_rec is not None:
            existing_ops = sorted(
                [t for t in work.trade_ops.values() if t.record_id == op.record_id],
                key=lambda item: item.op_index,
            )
            existing_digest = _digest_record_create_inputs(
                existing_rec.record_id,
                existing_rec.epoch_id,
                existing_rec.epoch_revision,
                existing_rec.payload,
                [(t.op_id, t.op_index, t.payload) for t in existing_ops],
            )
            if existing_digest == digest:
                return SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=existing_rec.sync_seq,
                    epoch_version=None,
                    revision=existing_rec.epoch_revision,
                )
            raise SyncError(409, "record_id_conflict", "record_id already exists with different payload")

        for top in op.trade_operations:
            if top.op_id in work.trade_ops:
                raise SyncError(409, "record_id_conflict", "op_id already belongs to another record")

        parent_ep = work.epochs.get(op.epoch_id)
        if parent_ep is None or parent_ep.deleted_at is not None:
            raise SyncError(409, "epoch_not_found", "parent epoch does not exist")
        if parent_ep.status != "active":
            raise SyncError(409, "epoch_archived", "parent epoch is archived")
        if parent_ep.revision != op.epoch_revision:
            raise SyncError(409, "stale_epoch_revision", "epoch_revision mismatch")

        next_capital = verify_record_and_fold(
            canonical_opening=parent_ep.current_capital,
            record=op.record,
            trade_operations=op.trade_operations,
            max_ops_per_record=settings.sync_max_ops_per_record,
        )

        canon_rec = record_payload_to_canonical_dict(op.record)
        _, rec_bytes = canonical_json_bytes_text(canon_rec)
        op_canon_pairs: list[tuple[str, int, dict[str, Any], int]] = []
        total_op_bytes = 0
        for top in op.trade_operations:
            c_op = trade_op_payload_to_canonical_dict(top.payload)
            _, obytes = canonical_json_bytes_text(c_op)
            op_canon_pairs.append((top.op_id, top.op_index, c_op, obytes))
            total_op_bytes += obytes

        work.counters = _check_quotas(
            work.counters,
            settings,
            delta_bytes=rec_bytes + total_op_bytes,
            delta_live_records=1,
            delta_live_trade_ops=len(op.trade_operations),
        )
        seq = next_seq()
        work.records[op.record_id] = _MemRecordRow(
            record_id=op.record_id,
            epoch_id=op.epoch_id,
            epoch_revision=op.epoch_revision,
            sync_seq=seq,
            payload=canon_rec,
            payload_bytes=rec_bytes,
            created_at=now,
        )
        for oid, op_idx, c_op, obytes in op_canon_pairs:
            work.trade_ops[oid] = _MemTradeOpRow(
                op_id=oid,
                record_id=op.record_id,
                op_index=op_idx,
                sync_seq=seq,
                payload=c_op,
                payload_bytes=obytes,
                created_at=now,
            )
        parent_ep.current_capital = next_capital
        parent_ep.last_record_id = op.record_id
        parent_ep.sync_seq = seq
        parent_ep.updated_at = now
        return SettledPushResultItem(
            op_index=idx,
            kind=op.kind,
            status="applied",
            sync_seq=seq,
            epoch_version=None,
            revision=op.epoch_revision,
        )

    async def pull_since(
        self,
        user_id: str,
        *,
        since_seq: int,
        limit: int,
        settings: AppSettings,
        active_epoch_id: Optional[str] = None,
    ) -> SettledPullResponse:
        with self._lock:
            self._require_active_user_unlocked(user_id)
            st = self._states.get(user_id)
            if st is None:
                return _finalize_pull_response(
                    since_seq=since_seq,
                    page_max_seq=None,
                    watermark=0,
                    has_more=False,
                    epochs=[],
                    closure_epochs=[],
                    records=[],
                    trade_operations=[],
                    deleted_identities=[],
                    closure_deleted_identities=[],
                )

            key_limit = limit + 2
            ep_cands = sorted(
                (e for e in st.epochs.values() if e.deleted_at is None and e.sync_seq > since_seq),
                key=lambda e: (e.sync_seq, e.epoch_id),
            )[:key_limit]
            rec_cands = sorted(
                (r for r in st.records.values() if r.sync_seq > since_seq),
                key=lambda r: (r.sync_seq, r.record_id),
            )[:key_limit]
            del_cands = sorted(
                (
                    d
                    for d in st.deleted.values()
                    if d.cascade_parent_epoch_id is None and d.deleted_seq > since_seq
                ),
                key=lambda d: (d.deleted_seq, d.entity_type, d.entity_id),
            )[:key_limit]

            rec_cand_ids = {r.record_id for r in rec_cands}
            op_counts: dict[str, int] = {}
            for t in st.trade_ops.values():
                if t.record_id in rec_cand_ids:
                    op_counts[t.record_id] = op_counts.get(t.record_id, 0) + 1

            emitted_ep_ids, emitted_rec_ids, emitted_deleted, page_max_seq, has_more = _select_seq_groups(
                ep_keys=[(e.sync_seq, e.epoch_id) for e in ep_cands],
                rec_keys=[(r.sync_seq, r.record_id) for r in rec_cands],
                del_rows=[
                    DeletedIdentityItem(
                        entity_type=d.entity_type,  # type: ignore[arg-type]
                        entity_id=d.entity_id,
                        cascade_parent_epoch_id=d.cascade_parent_epoch_id,
                        sync_seq=d.deleted_seq,
                    )
                    for d in del_cands
                ],
                op_counts_by_record=op_counts,
                limit=limit,
                max_trade_ops=settings.sync_max_pull_trade_ops,
            )

            admitted_epochs = [
                _epoch_row_to_item(
                    epoch_id=st.epochs[eid].epoch_id,
                    epoch_number=st.epochs[eid].epoch_number,
                    revision=st.epochs[eid].revision,
                    epoch_version=st.epochs[eid].epoch_version,
                    status=st.epochs[eid].status,
                    current_capital=st.epochs[eid].current_capital,
                    last_record_id=st.epochs[eid].last_record_id,
                    supersedes_epoch_id=st.epochs[eid].supersedes_epoch_id,
                    created_seq=st.epochs[eid].created_seq,
                    archived_seq=st.epochs[eid].archived_seq,
                    sync_seq=st.epochs[eid].sync_seq,
                    raw_payload=st.epochs[eid].payload,
                )
                for eid in emitted_ep_ids
            ]
            admitted_records = [
                _record_row_to_item(
                    record_id=st.records[rid].record_id,
                    epoch_id=st.records[rid].epoch_id,
                    epoch_revision=st.records[rid].epoch_revision,
                    sync_seq=st.records[rid].sync_seq,
                    raw_payload=st.records[rid].payload,
                )
                for rid in emitted_rec_ids
            ]
            rec_epoch_map = {r.record_id: r.epoch_id for r in admitted_records}
            admitted_ops = sorted(
                (
                    _trade_op_row_to_item(
                        op_id=t.op_id,
                        record_id=t.record_id,
                        epoch_id=rec_epoch_map[t.record_id],
                        op_index=t.op_index,
                        sync_seq=t.sync_seq,
                        raw_payload=t.payload,
                    )
                    for t in st.trade_ops.values()
                    if t.record_id in rec_epoch_map
                ),
                key=lambda t: (t.sync_seq, t.record_id, t.op_index),
            )

            # Parent closure: distinct record.epoch_id not already in epochs[]
            ep_id_set = {e.epoch_id for e in admitted_epochs}
            parent_ids = sorted({r.epoch_id for r in admitted_records} - ep_id_set)
            closure_epochs: list[EpochItem] = []
            for pid in parent_ids:
                row = st.epochs.get(pid)
                if row is not None and row.deleted_at is None:
                    closure_epochs.append(
                        _epoch_row_to_item(
                            epoch_id=row.epoch_id,
                            epoch_number=row.epoch_number,
                            revision=row.revision,
                            epoch_version=row.epoch_version,
                            status=row.status,
                            current_capital=row.current_capital,
                            last_record_id=row.last_record_id,
                            supersedes_epoch_id=row.supersedes_epoch_id,
                            created_seq=row.created_seq,
                            archived_seq=row.archived_seq,
                            sync_seq=row.sync_seq,
                            raw_payload=row.payload,
                        )
                    )

            # Active retirement closure across BOTH epochs[] and closure_epochs[] (O(1) PK lookups)
            closure_deleted: list[DeletedIdentityItem] = []
            for eid in _retirement_probe_ids(
                admitted_epochs=admitted_epochs,
                closure_epochs=closure_epochs,
                admitted_deleted=emitted_deleted,
                active_epoch_id=active_epoch_id,
            ):
                ep_row = st.epochs.get(eid)
                if ep_row is not None and ep_row.deleted_at is None:
                    closure_epochs.append(
                        _epoch_row_to_item(
                            epoch_id=ep_row.epoch_id,
                            epoch_number=ep_row.epoch_number,
                            revision=ep_row.revision,
                            epoch_version=ep_row.epoch_version,
                            status=ep_row.status,
                            current_capital=ep_row.current_capital,
                            last_record_id=ep_row.last_record_id,
                            supersedes_epoch_id=ep_row.supersedes_epoch_id,
                            created_seq=ep_row.created_seq,
                            archived_seq=ep_row.archived_seq,
                            sync_seq=ep_row.sync_seq,
                            raw_payload=ep_row.payload,
                        )
                    )
                else:
                    del_row = st.deleted.get(("epoch", eid))
                    if del_row is not None:
                        closure_deleted.append(
                            DeletedIdentityItem(
                                entity_type="epoch",
                                entity_id=del_row.entity_id,
                                cascade_parent_epoch_id=None,
                                sync_seq=del_row.deleted_seq,
                            )
                        )

            return _finalize_pull_response(
                since_seq=since_seq,
                page_max_seq=page_max_seq,
                watermark=st.counters.settled_seq_watermark,
                has_more=has_more,
                epochs=admitted_epochs,
                closure_epochs=closure_epochs,
                records=admitted_records,
                trade_operations=admitted_ops,
                deleted_identities=emitted_deleted,
                closure_deleted_identities=closure_deleted,
            )


class AsyncpgSyncSettledRepository(SyncSettledRepository):
    """PostgreSQL 15+ repository implementing serialized FOR UPDATE pushes and REPEATABLE READ pulls."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool

    async def _next_seq(self, conn: Any) -> int:
        return int(await conn.fetchval("SELECT nextval('public.sync_settled_seq')"))

    async def _is_tombstoned(self, conn: Any, user_id: str, entity_type: str, entity_id: str) -> bool:
        val = await conn.fetchval(
            """
            SELECT 1
              FROM public.sync_deleted_identities
             WHERE user_id = $1 AND entity_type = $2 AND entity_id = $3::uuid
            """,
            user_id,
            entity_type,
            entity_id,
        )
        return val is not None

    @staticmethod
    async def _pg_lock_user_counters(conn: Any, user_id: str) -> SyncUserCounters:
        user_row = await conn.fetchrow(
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
        if user_row is None or user_row["status"] != "active":
            raise SyncError(401, "unauthorized", "user missing or inactive")
        return SyncUserCounters(
            sync_payload_bytes=int(user_row["sync_payload_bytes"]),
            sync_live_epochs=int(user_row["sync_live_epochs"]),
            sync_total_epochs=int(user_row["sync_total_epochs"]),
            sync_live_records=int(user_row["sync_live_records"]),
            sync_deleted_records=int(user_row["sync_deleted_records"]),
            sync_live_trade_ops=int(user_row["sync_live_trade_ops"]),
            sync_deleted_trade_ops=int(user_row["sync_deleted_trade_ops"]),
            settled_seq_watermark=int(user_row["settled_seq_watermark"]),
            sync_live_review_archives=int(user_row["sync_live_review_archives"]),
            sync_total_review_archives=int(user_row["sync_total_review_archives"]),
            state_seq_watermark=int(user_row["state_seq_watermark"]),
        )

    @staticmethod
    async def _pg_save_all_user_counters(
        conn: Any, user_id: str, counters: SyncUserCounters
    ) -> None:
        await conn.execute(
            """
            UPDATE public.users
               SET sync_payload_bytes = $2,
                   sync_live_epochs = $3,
                   sync_total_epochs = $4,
                   sync_live_records = $5,
                   sync_deleted_records = $6,
                   sync_live_trade_ops = $7,
                   sync_deleted_trade_ops = $8,
                   settled_seq_watermark = $9,
                   sync_live_review_archives = $10,
                   sync_total_review_archives = $11,
                   state_seq_watermark = $12
             WHERE user_id = $1
            """,
            user_id,
            counters.sync_payload_bytes,
            counters.sync_live_epochs,
            counters.sync_total_epochs,
            counters.sync_live_records,
            counters.sync_deleted_records,
            counters.sync_live_trade_ops,
            counters.sync_deleted_trade_ops,
            counters.settled_seq_watermark,
            counters.sync_live_review_archives,
            counters.sync_total_review_archives,
            counters.state_seq_watermark,
        )

    async def push_ops(
        self,
        user_id: str,
        req: SettledPushRequest,
        *,
        settings: AppSettings,
    ) -> SettledPushResponse:
        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction():
                    counters = await self._pg_lock_user_counters(conn, user_id)
                    results: list[SettledPushResultItem] = []
                    applied_any = False
                    last_seq = counters.settled_seq_watermark

                    for idx, op in enumerate(req.ops):
                        if isinstance(op, EpochCreateOp):
                            res, counters, op_applied = await self._pg_epoch_create(conn, user_id, counters, op, idx, settings)
                        elif isinstance(op, EpochUpdateOp):
                            res, counters, op_applied = await self._pg_epoch_update(conn, user_id, counters, op, idx, settings)
                        elif isinstance(op, EpochRolloverOp):
                            res, counters, op_applied = await self._pg_epoch_rollover(conn, user_id, counters, op, idx, settings)
                        elif isinstance(op, EpochResetEmptyOp):
                            res, counters, op_applied = await self._pg_epoch_reset_empty(conn, user_id, counters, op, idx, settings)
                        elif isinstance(op, EpochDeleteOp):
                            res, counters, op_applied = await self._pg_epoch_delete(conn, user_id, counters, op, idx, settings)
                        elif isinstance(op, RecordCreateOp):
                            res, counters, op_applied = await self._pg_record_create(conn, user_id, counters, op, idx, settings)
                        else:  # pragma: no cover
                            raise SyncError(422, "validation_error", "unknown op kind")
                        if op_applied:
                            applied_any = True
                            last_seq = max(last_seq, res.sync_seq)
                        results.append(res)

                    if applied_any:
                        counters.settled_seq_watermark = max(counters.settled_seq_watermark, last_seq)
                        await self._pg_save_all_user_counters(conn, user_id, counters)
                    return SettledPushResponse(
                        results=results,
                        settled_seq_watermark=counters.settled_seq_watermark,
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise

    async def _pg_epoch_create(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: EpochCreateOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        if await self._is_tombstoned(conn, user_id, "epoch", op.epoch_id):
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        digest = _digest_epoch_create(op.epoch_id, op.payload)
        existing = await conn.fetchrow(
            """
            SELECT epoch_version, revision, created_seq, last_op_digest, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        if existing is not None:
            if existing["deleted_at"] is not None:
                raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
            if int(existing["epoch_version"]) == 1 and existing["last_op_digest"] == digest:
                return (
                    SettledPushResultItem(
                        op_index=idx,
                        kind=op.kind,
                        status="idempotent",
                        sync_seq=int(existing["created_seq"]),
                        epoch_version=1,
                        revision=int(existing["revision"]),
                    ),
                    counters,
                    False,
                )
            raise SyncError(409, "epoch_id_conflict", "epoch_id already exists")

        if op.payload.status != "active":
            raise SyncError(409, "epoch_transition_forbidden", "initial epoch must be active")
        if counters.sync_live_epochs > 0:
            raise SyncError(409, "epoch_transition_forbidden", "subsequent epochs require epoch_rollover")

        max_num = await conn.fetchval(
            """
            SELECT COALESCE(MAX(epoch_number), 0)
              FROM public.sync_training_epochs
             WHERE user_id = $1
            """,
            user_id,
        )
        if op.payload.epochNumber <= int(max_num):
            raise SyncError(409, "epoch_number_conflict", "epochNumber must exceed max historical epoch_number")

        canon_dict = epoch_payload_to_canonical_dict(op.payload)
        canon_text, pbytes = canonical_json_bytes_text(canon_dict)
        next_counters = _check_quotas(
            counters,
            settings,
            delta_bytes=pbytes,
            delta_live_epochs=1,
            delta_total_epochs=1,
        )
        seq = await self._next_seq(conn)
        await conn.execute(
            """
            INSERT INTO public.sync_training_epochs (
                user_id, epoch_id, epoch_number, epoch_version, revision, status,
                created_seq, archived_seq, supersedes_epoch_id, current_capital,
                last_record_id, last_op_digest, sync_seq, payload, payload_bytes
            ) VALUES (
                $1, $2::uuid, $3, 1, $4, 'active',
                $5, NULL, NULL, $6,
                NULL, $7, $5, $8::jsonb, $9
            )
            """,
            user_id,
            op.epoch_id,
            op.payload.epochNumber,
            op.payload.revision,
            seq,
            float(op.payload.initialCapital),
            digest,
            canon_text,
            pbytes,
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=1,
                revision=op.payload.revision,
            ),
            next_counters,
            True,
        )

    async def _pg_epoch_update(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: EpochUpdateOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        if await self._is_tombstoned(conn, user_id, "epoch", op.epoch_id):
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        row = await conn.fetchrow(
            """
            SELECT epoch_version, revision, sync_seq, last_op_digest, payload, payload_bytes, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        if row is None or row["deleted_at"] is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        digest = _digest_epoch_update(op)
        if row["last_op_digest"] == digest and int(row["epoch_version"]) == op.base_epoch_version + 1:
            return (
                SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=int(row["sync_seq"]),
                    epoch_version=int(row["epoch_version"]),
                    revision=int(row["revision"]),
                ),
                counters,
                False,
            )
        if int(row["epoch_version"]) != op.base_epoch_version or int(row["epoch_version"]) >= INT32_MAX:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version conflict")

        cur_payload = retype_epoch_payload_from_jsonb(_decode_jsonb_obj(row["payload"]))
        cur_payload["customName"] = op.custom_name
        cur_payload["note"] = op.note
        canon_text, new_bytes = canonical_json_bytes_text(cur_payload)
        next_counters = _check_quotas(
            counters, settings, delta_bytes=new_bytes - int(row["payload_bytes"])
        )
        seq = await self._next_seq(conn)
        new_ver = int(row["epoch_version"]) + 1
        await conn.execute(
            """
            UPDATE public.sync_training_epochs
               SET epoch_version = $3,
                   last_op_digest = $4,
                   sync_seq = $5,
                   payload = $6::jsonb,
                   payload_bytes = $7,
                   updated_at = NOW()
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
            new_ver,
            digest,
            seq,
            canon_text,
            new_bytes,
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=new_ver,
                revision=int(row["revision"]),
            ),
            next_counters,
            True,
        )

    async def _pg_epoch_rollover(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: EpochRolloverOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        if (
            await self._is_tombstoned(conn, user_id, "epoch", op.retire_epoch_id)
            or await self._is_tombstoned(conn, user_id, "epoch", op.new_epoch_id)
        ):
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        digest = _digest_epoch_rollover(op)
        retire_row = await conn.fetchrow(
            """
            SELECT epoch_number, epoch_version, status, archived_seq, last_op_digest, payload, payload_bytes, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.retire_epoch_id,
        )
        new_row = await conn.fetchrow(
            """
            SELECT epoch_version, revision, supersedes_epoch_id, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.new_epoch_id,
        )
        if (
            retire_row is not None
            and retire_row["deleted_at"] is None
            and retire_row["status"] == "archived"
            and int(retire_row["epoch_version"]) == op.base_epoch_version + 1
            and retire_row["last_op_digest"] == digest
            and new_row is not None
            and new_row["deleted_at"] is None
            and _opt_uuid_str(new_row["supersedes_epoch_id"]) == op.retire_epoch_id
        ):
            return (
                SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=int(retire_row["archived_seq"]),
                    epoch_version=int(new_row["epoch_version"]),
                    revision=int(new_row["revision"]),
                ),
                counters,
                False,
            )
        if new_row is not None:
            raise SyncError(409, "epoch_id_conflict", "new_epoch_id already exists")
        if retire_row is None or retire_row["deleted_at"] is not None:
            raise SyncError(409, "epoch_not_found", "retire_epoch_id does not exist")
        if int(retire_row["epoch_version"]) != op.base_epoch_version or int(retire_row["epoch_version"]) >= INT32_MAX:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version conflict")
        if retire_row["status"] != "active":
            raise SyncError(409, "epoch_not_active", "cannot rollover non-active epoch")

        retire_payload = retype_epoch_payload_from_jsonb(_decode_jsonb_obj(retire_row["payload"]))
        if op.ended_at < int(retire_payload["startedAt"]):
            raise SyncError(422, "validation_error", "ended_at must be >= retire epoch startedAt")
        max_num = await conn.fetchval(
            """
            SELECT COALESCE(MAX(epoch_number), 0)
              FROM public.sync_training_epochs
             WHERE user_id = $1
            """,
            user_id,
        )
        if int(max_num) >= INT32_MAX or op.new_payload.epochNumber <= int(max_num):
            raise SyncError(409, "epoch_number_conflict", "new_payload.epochNumber must exceed max historical epoch_number")

        retire_payload["status"] = "archived"
        retire_payload["endedAt"] = op.ended_at
        retire_text, retire_bytes = canonical_json_bytes_text(retire_payload)
        canon_new = epoch_payload_to_canonical_dict(op.new_payload)
        new_text, new_bytes = canonical_json_bytes_text(canon_new)

        next_counters = _check_quotas(
            counters,
            settings,
            delta_bytes=(retire_bytes - int(retire_row["payload_bytes"])) + new_bytes,
            delta_live_epochs=1,
            delta_total_epochs=1,
        )
        seq = await self._next_seq(conn)
        await conn.execute(
            """
            UPDATE public.sync_training_epochs
               SET status = 'archived',
                   archived_seq = $3,
                   sync_seq = $3,
                   epoch_version = $4,
                   last_op_digest = $5,
                   payload = $6::jsonb,
                   payload_bytes = $7,
                   updated_at = NOW()
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.retire_epoch_id,
            seq,
            int(retire_row["epoch_version"]) + 1,
            digest,
            retire_text,
            retire_bytes,
        )
        await conn.execute(
            """
            INSERT INTO public.sync_training_epochs (
                user_id, epoch_id, epoch_number, epoch_version, revision, status,
                created_seq, archived_seq, supersedes_epoch_id, current_capital,
                last_record_id, last_op_digest, sync_seq, payload, payload_bytes
            ) VALUES (
                $1, $2::uuid, $3, 1, 1, 'active',
                $4, NULL, $5::uuid, $6,
                NULL, $7, $4, $8::jsonb, $9
            )
            """,
            user_id,
            op.new_epoch_id,
            op.new_payload.epochNumber,
            seq,
            op.retire_epoch_id,
            float(op.new_payload.initialCapital),
            _digest_epoch_create(op.new_epoch_id, op.new_payload),
            new_text,
            new_bytes,
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=1,
                revision=1,
            ),
            next_counters,
            True,
        )

    async def _pg_clear_pending_slots(
        self,
        conn: Any,
        user_id: str,
        slots: list[str],
        counters: SyncUserCounters,
    ) -> SyncUserCounters:
        for slot_name in slots:
            b_seq = int(await conn.fetchval("SELECT nextval('public.sync_state_seq')"))
            await conn.execute(
                """
                UPDATE public.sync_pending_states
                   SET version = version + 1,
                       state_seq = $3,
                       payload = NULL,
                       training_set_filename = NULL,
                       training_set_schema_version = NULL,
                       payload_bytes = 0,
                       updated_at = NOW()
                 WHERE user_id = $1 AND slot = $2
                """,
                user_id,
                slot_name,
                b_seq,
            )
            counters.state_seq_watermark = max(counters.state_seq_watermark, b_seq)
        return counters

    async def _pg_apply_b_cascade_reset(
        self, conn: Any, user_id: str, counters: SyncUserCounters, slots: list[str]
    ) -> SyncUserCounters:
        return await self._pg_clear_pending_slots(conn, user_id, slots, counters)

    @staticmethod
    async def _pg_pending_reset_info(
        conn: Any, user_id: str, epoch_id: str
    ) -> tuple[int, list[str]]:
        pt_row = await conn.fetchrow(
            """
            SELECT payload_bytes
              FROM public.sync_pending_states
             WHERE user_id = $1
               AND slot = 'pending_training'
               AND payload IS NOT NULL
               AND payload->>'epochClientId' = $2
            """,
            user_id,
            epoch_id,
        )
        return (
            (int(pt_row["payload_bytes"]), ["pending_training"])
            if pt_row is not None
            else (0, [])
        )

    async def _pg_epoch_reset_empty(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: EpochResetEmptyOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        if await self._is_tombstoned(conn, user_id, "epoch", op.epoch_id):
            raise SyncError(409, "identity_tombstoned", "epoch_id was deleted")
        row = await conn.fetchrow(
            """
            SELECT epoch_version, revision, status, last_record_id, last_op_digest,
                   sync_seq, payload, payload_bytes, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        if row is None or row["deleted_at"] is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        digest = _digest_epoch_reset_empty(op)
        if row["last_op_digest"] == digest and int(row["epoch_version"]) == op.base_epoch_version + 1:
            return (
                SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=int(row["sync_seq"]),
                    epoch_version=int(row["epoch_version"]),
                    revision=int(row["revision"]),
                ),
                counters,
                False,
            )
        if (
            int(row["epoch_version"]) != op.base_epoch_version
            or int(row["epoch_version"]) >= INT32_MAX
            or int(row["revision"]) >= INT32_MAX
        ):
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version or revision bound conflict")
        if row["status"] != "active":
            raise SyncError(409, "epoch_not_active", "cannot reset archived epoch")

        has_rec = await conn.fetchval(
            "SELECT EXISTS (SELECT 1 FROM public.sync_training_records "
            "WHERE user_id = $1 AND epoch_id = $2::uuid)",
            user_id,
            op.epoch_id,
        )
        if row["last_record_id"] is not None or bool(has_rec):
            raise SyncError(409, "epoch_not_empty", "cannot reset epoch with existing records")

        new_rev = int(row["revision"]) + 1
        new_ver = int(row["epoch_version"]) + 1
        cur_payload = retype_epoch_payload_from_jsonb(_decode_jsonb_obj(row["payload"]))
        cur_payload["revision"] = new_rev
        cur_payload["startedAt"] = op.started_at
        cur_payload["initialCapital"] = normalize_signed_zero(float(op.initial_capital))
        cur_payload["customName"] = op.custom_name
        cur_payload["note"] = op.note
        canon_text, new_bytes = canonical_json_bytes_text(cur_payload)

        old_p_bytes, reset_slots = await self._pg_pending_reset_info(conn, user_id, op.epoch_id)
        next_counters = _check_quotas(
            counters,
            settings,
            delta_bytes=(new_bytes - int(row["payload_bytes"])) - old_p_bytes,
        )
        seq = await self._next_seq(conn)
        await conn.execute(
            """
            UPDATE public.sync_training_epochs
               SET revision = $3, epoch_version = $4, current_capital = $5, last_op_digest = $6,
                   sync_seq = $7, payload = $8::jsonb, payload_bytes = $9, updated_at = NOW()
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
            new_rev,
            new_ver,
            float(op.initial_capital),
            digest,
            seq,
            canon_text,
            new_bytes,
        )
        next_counters = await self._pg_apply_b_cascade_reset(
            conn, user_id, next_counters, reset_slots
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=new_ver,
                revision=new_rev,
            ),
            next_counters,
            True,
        )

    async def _collect_pg_b_cascade_targets(
        self,
        conn: Any,
        user_id: str,
        epoch_id: str,
        rec_id_strs: list[str],
    ) -> tuple[list[str], int, int, int]:
        matched_archives = (
            await conn.fetch(
                """
                SELECT archive_id, payload_bytes, (deleted_at IS NULL) AS was_live
                  FROM public.sync_review_archives
                 WHERE user_id = $1 AND archive_id = ANY($2::uuid[])
                """,
                user_id,
                rec_id_strs,
            )
            if rec_id_strs
            else []
        )
        matched_pending = await conn.fetch(
            """
            SELECT slot, payload_bytes
              FROM public.sync_pending_states
             WHERE user_id = $1
               AND payload IS NOT NULL
               AND (
                   (slot = 'pending_training' AND payload->>'epochClientId' = $2)
                   OR
                   (slot = 'pending_replay' AND payload->>'recordClientId' = ANY($3::text[]))
               )
             ORDER BY slot ASC
            """,
            user_id,
            epoch_id,
            rec_id_strs,
        )
        del_b_bytes = sum(int(r["payload_bytes"]) for r in matched_archives) + sum(
            int(r["payload_bytes"]) for r in matched_pending
        )
        del_live_arch = sum(1 for r in matched_archives if bool(r["was_live"]))
        return (
            [str(r["slot"]) for r in matched_pending],
            del_b_bytes,
            del_live_arch,
            len(matched_archives),
        )

    async def _pg_apply_b_cascade_delete(
        self,
        conn: Any,
        user_id: str,
        rec_id_strs: list[str],
        pending_slots: list[str],
        counters: SyncUserCounters,
    ) -> SyncUserCounters:
        if rec_id_strs:
            await conn.execute(
                """
                DELETE FROM public.sync_review_archives
                 WHERE user_id = $1 AND archive_id = ANY($2::uuid[])
                """,
                user_id,
                rec_id_strs,
            )
        return await self._pg_clear_pending_slots(conn, user_id, pending_slots, counters)

    async def _pg_epoch_delete(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: EpochDeleteOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        del_row = await conn.fetchrow(
            """
            SELECT deleted_seq
              FROM public.sync_deleted_identities
             WHERE user_id = $1 AND entity_type = 'epoch' AND entity_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        row = await conn.fetchrow(
            """
            SELECT epoch_version, revision, status, payload_bytes, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        if del_row is not None:
            return (
                SettledPushResultItem(
                    op_index=idx,
                    kind=op.kind,
                    status="idempotent",
                    sync_seq=int(del_row["deleted_seq"]),
                    epoch_version=int(row["epoch_version"]) if row is not None else None,
                    revision=int(row["revision"]) if row is not None else None,
                ),
                counters,
                False,
            )
        if row is None or row["deleted_at"] is not None:
            raise SyncError(409, "epoch_not_found", "epoch does not exist")
        if row["status"] != "archived":
            raise SyncError(409, "cannot_delete_active_epoch", "cannot delete active epoch")
        if int(row["epoch_version"]) != op.base_epoch_version:
            raise SyncError(409, "epoch_version_conflict", "base_epoch_version mismatch")

        deleted_ops = await conn.fetch(
            """
            DELETE FROM public.sync_trade_operations sto
             USING public.sync_training_records str
             WHERE sto.user_id = $1
               AND str.user_id = $1
               AND sto.record_id = str.record_id
               AND str.epoch_id = $2::uuid
            RETURNING sto.op_id, sto.payload_bytes
            """,
            user_id,
            op.epoch_id,
        )
        deleted_recs = await conn.fetch(
            """
            DELETE FROM public.sync_training_records
             WHERE user_id = $1 AND epoch_id = $2::uuid
            RETURNING record_id, payload_bytes
            """,
            user_id,
            op.epoch_id,
        )
        rec_id_strs = [_uuid_str(r["record_id"]) for r in deleted_recs]
        pending_slots, del_b_bytes, del_live_arch, del_total_arch = (
            await self._collect_pg_b_cascade_targets(conn, user_id, op.epoch_id, rec_id_strs)
        )
        del_bytes = (
            int(row["payload_bytes"])
            + sum(int(r["payload_bytes"]) for r in deleted_ops)
            + sum(int(r["payload_bytes"]) for r in deleted_recs)
            + del_b_bytes
        )
        next_counters = _check_quotas(
            counters,
            settings,
            delta_bytes=-del_bytes,
            delta_live_epochs=-1,
            delta_live_records=-len(deleted_recs),
            delta_deleted_records=len(deleted_recs),
            delta_live_trade_ops=-len(deleted_ops),
            delta_deleted_trade_ops=len(deleted_ops),
        )
        next_counters = apply_b_archive_quotas(
            next_counters,
            settings,
            delta_live_review_archives=-del_live_arch,
            delta_total_review_archives=-del_total_arch,
        )
        seq = await self._next_seq(conn)
        tombstone_rows = [
            (user_id, "trade_operation", _uuid_str(r["op_id"]), op.epoch_id, seq)
            for r in deleted_ops
        ] + [
            (user_id, "record", _uuid_str(r["record_id"]), op.epoch_id, seq)
            for r in deleted_recs
        ]
        if tombstone_rows:
            await conn.executemany(
                """
                INSERT INTO public.sync_deleted_identities (
                    user_id, entity_type, entity_id, cascade_parent_epoch_id, deleted_seq
                ) VALUES ($1, $2, $3::uuid, $4::uuid, $5)
                ON CONFLICT (user_id, entity_type, entity_id) DO NOTHING
                """,
                tombstone_rows,
            )
        next_counters = await self._pg_apply_b_cascade_delete(
            conn, user_id, rec_id_strs, pending_slots, next_counters
        )
        await conn.execute(
            """
            INSERT INTO public.sync_deleted_identities (
                user_id, entity_type, entity_id, cascade_parent_epoch_id, deleted_seq
            ) VALUES ($1, 'epoch', $2::uuid, NULL, $3)
            """,
            user_id,
            op.epoch_id,
            seq,
        )
        await conn.execute(
            """
            UPDATE public.sync_training_epochs
               SET deleted_at = NOW(),
                   sync_seq = $3,
                   updated_at = NOW()
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
            seq,
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=int(row["epoch_version"]),
                revision=int(row["revision"]),
            ),
            next_counters,
            True,
        )

    async def _pg_record_create(
        self,
        conn: Any,
        user_id: str,
        counters: SyncUserCounters,
        op: RecordCreateOp,
        idx: int,
        settings: AppSettings,
    ) -> tuple[SettledPushResultItem, SyncUserCounters, bool]:
        if (
            await self._is_tombstoned(conn, user_id, "epoch", op.epoch_id)
            or await self._is_tombstoned(conn, user_id, "record", op.record_id)
        ):
            raise SyncError(409, "identity_tombstoned", "target identity was deleted")
        op_ids = [t.op_id for t in op.trade_operations]
        if op_ids:
            del_op = await conn.fetchval(
                """
                SELECT 1
                  FROM public.sync_deleted_identities
                 WHERE user_id = $1
                   AND entity_type = 'trade_operation'
                   AND entity_id = ANY($2::uuid[])
                 LIMIT 1
                """,
                user_id,
                op_ids,
            )
            if del_op is not None:
                raise SyncError(409, "identity_tombstoned", "trade operation id was deleted")

        digest = _digest_record_create_op(op)
        existing_rec = await conn.fetchrow(
            """
            SELECT record_id, epoch_id, epoch_revision, sync_seq, payload
              FROM public.sync_training_records
             WHERE user_id = $1 AND record_id = $2::uuid
            """,
            user_id,
            op.record_id,
        )
        if existing_rec is not None:
            existing_ops_rows = await conn.fetch(
                """
                SELECT op_id, op_index, payload
                  FROM public.sync_trade_operations
                 WHERE user_id = $1 AND record_id = $2::uuid
                 ORDER BY op_index ASC
                """,
                user_id,
                op.record_id,
            )
            existing_digest = _digest_record_create_inputs(
                _uuid_str(existing_rec["record_id"]),
                _uuid_str(existing_rec["epoch_id"]),
                int(existing_rec["epoch_revision"]),
                retype_record_payload_from_jsonb(_decode_jsonb_obj(existing_rec["payload"])),
                [
                    (
                        _uuid_str(r["op_id"]),
                        int(r["op_index"]),
                        retype_trade_op_payload_from_jsonb(_decode_jsonb_obj(r["payload"])),
                    )
                    for r in existing_ops_rows
                ],
            )
            if existing_digest == digest:
                return (
                    SettledPushResultItem(
                        op_index=idx,
                        kind=op.kind,
                        status="idempotent",
                        sync_seq=int(existing_rec["sync_seq"]),
                        epoch_version=None,
                        revision=int(existing_rec["epoch_revision"]),
                    ),
                    counters,
                    False,
                )
            raise SyncError(409, "record_id_conflict", "record_id already exists with different payload")

        if op_ids:
            conflict_op = await conn.fetchval(
                """
                SELECT 1
                  FROM public.sync_trade_operations
                 WHERE user_id = $1 AND op_id = ANY($2::uuid[])
                 LIMIT 1
                """,
                user_id,
                op_ids,
            )
            if conflict_op is not None:
                raise SyncError(409, "record_id_conflict", "op_id already belongs to another record")

        parent_ep = await conn.fetchrow(
            """
            SELECT revision, status, current_capital, deleted_at
              FROM public.sync_training_epochs
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
        )
        if parent_ep is None or parent_ep["deleted_at"] is not None:
            raise SyncError(409, "epoch_not_found", "parent epoch does not exist")
        if parent_ep["status"] != "active":
            raise SyncError(409, "epoch_archived", "parent epoch is archived")
        if int(parent_ep["revision"]) != op.epoch_revision:
            raise SyncError(409, "stale_epoch_revision", "epoch_revision mismatch")

        next_capital = verify_record_and_fold(
            canonical_opening=float(parent_ep["current_capital"]),
            record=op.record,
            trade_operations=op.trade_operations,
            max_ops_per_record=settings.sync_max_ops_per_record,
        )

        canon_rec = record_payload_to_canonical_dict(op.record)
        rec_text, rec_bytes = canonical_json_bytes_text(canon_rec)
        op_rows: list[tuple[str, int, str, int]] = []
        total_op_bytes = 0
        for top in op.trade_operations:
            otext, obytes = canonical_json_bytes_text(trade_op_payload_to_canonical_dict(top.payload))
            op_rows.append((top.op_id, top.op_index, otext, obytes))
            total_op_bytes += obytes

        next_counters = _check_quotas(
            counters,
            settings,
            delta_bytes=rec_bytes + total_op_bytes,
            delta_live_records=1,
            delta_live_trade_ops=len(op.trade_operations),
        )
        seq = await self._next_seq(conn)
        await conn.execute(
            """
            INSERT INTO public.sync_training_records (
                user_id, record_id, epoch_id, epoch_revision, sync_seq, payload, payload_bytes
            ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6::jsonb, $7)
            """,
            user_id,
            op.record_id,
            op.epoch_id,
            op.epoch_revision,
            seq,
            rec_text,
            rec_bytes,
        )
        await conn.executemany(
            """
            INSERT INTO public.sync_trade_operations (
                user_id, op_id, record_id, op_index, sync_seq, payload, payload_bytes
            ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6::jsonb, $7)
            """,
            [(user_id, oid, op.record_id, op_idx, seq, otext, obytes) for oid, op_idx, otext, obytes in op_rows],
        )
        await conn.execute(
            """
            UPDATE public.sync_training_epochs
               SET current_capital = $3,
                   last_record_id = $4::uuid,
                   sync_seq = $5,
                   updated_at = NOW()
             WHERE user_id = $1 AND epoch_id = $2::uuid
            """,
            user_id,
            op.epoch_id,
            next_capital,
            op.record_id,
            seq,
        )
        return (
            SettledPushResultItem(
                op_index=idx,
                kind=op.kind,
                status="applied",
                sync_seq=seq,
                epoch_version=None,
                revision=op.epoch_revision,
            ),
            next_counters,
            True,
        )

    async def pull_since(
        self,
        user_id: str,
        *,
        since_seq: int,
        limit: int,
        settings: AppSettings,
        active_epoch_id: Optional[str] = None,
    ) -> SettledPullResponse:
        try:
            async with self._pool.acquire() as conn:
                async with conn.transaction(isolation="repeatable_read", readonly=True):
                    user_row = await conn.fetchrow(
                        """
                        SELECT status, settled_seq_watermark
                          FROM public.users
                         WHERE user_id = $1
                        """,
                        user_id,
                    )
                    if user_row is None or user_row["status"] != "active":
                        raise SyncError(401, "unauthorized", "user missing or inactive")
                    watermark = int(user_row["settled_seq_watermark"])
                    key_limit = limit + 2

                    # Key-only bounded fetches (no JSONB payload loaded before cursor selection)
                    ep_cand_rows = await conn.fetch(
                        """
                        SELECT epoch_id, sync_seq
                          FROM public.sync_training_epochs
                         WHERE user_id = $1 AND deleted_at IS NULL AND sync_seq > $2
                         ORDER BY sync_seq ASC, epoch_id ASC
                         LIMIT $3
                        """,
                        user_id,
                        since_seq,
                        key_limit,
                    )
                    rec_cand_rows = await conn.fetch(
                        """
                        SELECT record_id, epoch_id, sync_seq
                          FROM public.sync_training_records
                         WHERE user_id = $1 AND sync_seq > $2
                         ORDER BY sync_seq ASC, record_id ASC
                         LIMIT $3
                        """,
                        user_id,
                        since_seq,
                        key_limit,
                    )
                    del_cand_rows = await conn.fetch(
                        """
                        SELECT entity_type, entity_id, cascade_parent_epoch_id, deleted_seq
                          FROM public.sync_deleted_identities
                         WHERE user_id = $1 AND cascade_parent_epoch_id IS NULL AND deleted_seq > $2
                         ORDER BY deleted_seq ASC, entity_type ASC, entity_id ASC
                         LIMIT $3
                        """,
                        user_id,
                        since_seq,
                        key_limit,
                    )

                    rec_cand_ids = [_uuid_str(r["record_id"]) for r in rec_cand_rows]
                    op_counts: dict[str, int] = {}
                    if rec_cand_ids:
                        count_rows = await conn.fetch(
                            """
                            SELECT record_id, COUNT(*)::bigint AS op_cnt
                              FROM public.sync_trade_operations
                             WHERE user_id = $1 AND record_id = ANY($2::uuid[])
                             GROUP BY record_id
                            """,
                            user_id,
                            rec_cand_ids,
                        )
                        op_counts = {_uuid_str(r["record_id"]): int(r["op_cnt"]) for r in count_rows}

                    emitted_ep_ids, emitted_rec_ids, emitted_deleted, page_max_seq, has_more = _select_seq_groups(
                        ep_keys=[(int(r["sync_seq"]), _uuid_str(r["epoch_id"])) for r in ep_cand_rows],
                        rec_keys=[(int(r["sync_seq"]), _uuid_str(r["record_id"])) for r in rec_cand_rows],
                        del_rows=[
                            DeletedIdentityItem(
                                entity_type=r["entity_type"],
                                entity_id=_uuid_str(r["entity_id"]),
                                cascade_parent_epoch_id=_opt_uuid_str(r["cascade_parent_epoch_id"]),
                                sync_seq=int(r["deleted_seq"]),
                            )
                            for r in del_cand_rows
                        ],
                        op_counts_by_record=op_counts,
                        limit=limit,
                        max_trade_ops=settings.sync_max_pull_trade_ops,
                    )

                    admitted_epochs: list[EpochItem] = []
                    if emitted_ep_ids:
                        ep_full_rows = await conn.fetch(
                            """
                            SELECT epoch_id, epoch_number, revision, epoch_version, status,
                                   current_capital, last_record_id, supersedes_epoch_id,
                                   created_seq, archived_seq, sync_seq, payload
                              FROM public.sync_training_epochs
                             WHERE user_id = $1 AND deleted_at IS NULL AND epoch_id = ANY($2::uuid[])
                             ORDER BY sync_seq ASC, epoch_id ASC
                            """,
                            user_id,
                            emitted_ep_ids,
                        )
                        admitted_epochs = [
                            _epoch_row_to_item(
                                epoch_id=r["epoch_id"],
                                epoch_number=r["epoch_number"],
                                revision=r["revision"],
                                epoch_version=r["epoch_version"],
                                status=r["status"],
                                current_capital=r["current_capital"],
                                last_record_id=r["last_record_id"],
                                supersedes_epoch_id=r["supersedes_epoch_id"],
                                created_seq=r["created_seq"],
                                archived_seq=r["archived_seq"],
                                sync_seq=r["sync_seq"],
                                raw_payload=r["payload"],
                            )
                            for r in ep_full_rows
                        ]

                    admitted_records: list[RecordItem] = []
                    admitted_ops: list[TradeOpItem] = []
                    if emitted_rec_ids:
                        rec_full_rows = await conn.fetch(
                            """
                            SELECT record_id, epoch_id, epoch_revision, sync_seq, payload
                              FROM public.sync_training_records
                             WHERE user_id = $1 AND record_id = ANY($2::uuid[])
                             ORDER BY sync_seq ASC, record_id ASC
                            """,
                            user_id,
                            emitted_rec_ids,
                        )
                        admitted_records = [
                            _record_row_to_item(
                                record_id=r["record_id"],
                                epoch_id=r["epoch_id"],
                                epoch_revision=r["epoch_revision"],
                                sync_seq=r["sync_seq"],
                                raw_payload=r["payload"],
                            )
                            for r in rec_full_rows
                        ]
                        rec_epoch_map = {r.record_id: r.epoch_id for r in admitted_records}
                        op_full_rows = await conn.fetch(
                            """
                            SELECT op_id, record_id, op_index, sync_seq, payload
                              FROM public.sync_trade_operations
                             WHERE user_id = $1 AND record_id = ANY($2::uuid[])
                             ORDER BY sync_seq ASC, record_id ASC, op_index ASC
                            """,
                            user_id,
                            emitted_rec_ids,
                        )
                        admitted_ops = [
                            _trade_op_row_to_item(
                                op_id=r["op_id"],
                                record_id=r["record_id"],
                                epoch_id=rec_epoch_map[_uuid_str(r["record_id"])],
                                op_index=r["op_index"],
                                sync_seq=r["sync_seq"],
                                raw_payload=r["payload"],
                            )
                            for r in op_full_rows
                        ]

                    # Parent closure: distinct record.epoch_id not already in epochs[]
                    ep_id_set = {e.epoch_id for e in admitted_epochs}
                    parent_ids = sorted({r.epoch_id for r in admitted_records} - ep_id_set)
                    closure_epochs: list[EpochItem] = []
                    if parent_ids:
                        parent_rows = await conn.fetch(
                            """
                            SELECT epoch_id, epoch_number, revision, epoch_version, status,
                                   current_capital, last_record_id, supersedes_epoch_id,
                                   created_seq, archived_seq, sync_seq, payload
                              FROM public.sync_training_epochs
                             WHERE user_id = $1 AND deleted_at IS NULL AND epoch_id = ANY($2::uuid[])
                             ORDER BY sync_seq ASC, epoch_id ASC
                            """,
                            user_id,
                            parent_ids,
                        )
                        closure_epochs.extend(
                            _epoch_row_to_item(
                                epoch_id=r["epoch_id"],
                                epoch_number=r["epoch_number"],
                                revision=r["revision"],
                                epoch_version=r["epoch_version"],
                                status=r["status"],
                                current_capital=r["current_capital"],
                                last_record_id=r["last_record_id"],
                                supersedes_epoch_id=r["supersedes_epoch_id"],
                                created_seq=r["created_seq"],
                                archived_seq=r["archived_seq"],
                                sync_seq=r["sync_seq"],
                                raw_payload=r["payload"],
                            )
                            for r in parent_rows
                        )

                    # Active retirement closure across BOTH epochs[] and closure_epochs[] (O(1) PK lookups)
                    closure_deleted: list[DeletedIdentityItem] = []
                    for eid in _retirement_probe_ids(
                        admitted_epochs=admitted_epochs,
                        closure_epochs=closure_epochs,
                        admitted_deleted=emitted_deleted,
                        active_epoch_id=active_epoch_id,
                    ):
                        ep_row = await conn.fetchrow(
                            """
                            SELECT epoch_id, epoch_number, revision, epoch_version, status,
                                   current_capital, last_record_id, supersedes_epoch_id,
                                   created_seq, archived_seq, sync_seq, payload
                              FROM public.sync_training_epochs
                             WHERE user_id = $1 AND epoch_id = $2::uuid AND deleted_at IS NULL
                            """,
                            user_id,
                            eid,
                        )
                        if ep_row is not None:
                            closure_epochs.append(
                                _epoch_row_to_item(
                                    epoch_id=ep_row["epoch_id"],
                                    epoch_number=ep_row["epoch_number"],
                                    revision=ep_row["revision"],
                                    epoch_version=ep_row["epoch_version"],
                                    status=ep_row["status"],
                                    current_capital=ep_row["current_capital"],
                                    last_record_id=ep_row["last_record_id"],
                                    supersedes_epoch_id=ep_row["supersedes_epoch_id"],
                                    created_seq=ep_row["created_seq"],
                                    archived_seq=ep_row["archived_seq"],
                                    sync_seq=ep_row["sync_seq"],
                                    raw_payload=ep_row["payload"],
                                )
                            )
                        else:
                            del_row = await conn.fetchrow(
                                """
                                SELECT deleted_seq
                                  FROM public.sync_deleted_identities
                                 WHERE user_id = $1 AND entity_type = 'epoch' AND entity_id = $2::uuid
                                """,
                                user_id,
                                eid,
                            )
                            if del_row is not None:
                                closure_deleted.append(
                                    DeletedIdentityItem(
                                        entity_type="epoch",
                                        entity_id=eid,
                                        cascade_parent_epoch_id=None,
                                        sync_seq=int(del_row["deleted_seq"]),
                                    )
                                )

                    return _finalize_pull_response(
                        since_seq=since_seq,
                        page_max_seq=page_max_seq,
                        watermark=watermark,
                        has_more=has_more,
                        epochs=admitted_epochs,
                        closure_epochs=closure_epochs,
                        records=admitted_records,
                        trade_operations=admitted_ops,
                        deleted_identities=emitted_deleted,
                        closure_deleted_identities=closure_deleted,
                    )
        except SyncError:
            raise
        except Exception as exc:
            if is_db_unavailable_error(exc):
                raise SyncError(503, "service_unavailable", "database unavailable") from None
            raise
