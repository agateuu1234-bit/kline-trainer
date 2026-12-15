"""WP-B3 Wire DTOs, canonical JSONB retyping, quote math & binary64 ReviewLedger fold."""
from __future__ import annotations

import hashlib
import json
import math
import re
from typing import Annotated, Any, Literal, Union

from pydantic import (
    BaseModel,
    BeforeValidator,
    ConfigDict,
    Field,
    ValidationError,
    model_validator,
)

from app.uax29_grapheme import grapheme_len

INT32_MAX = 2_147_483_647
INT64_MAX = 9_223_372_036_854_775_807

CANONICAL_LOWERCASE_UUID_RE = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
)
_EPOCH_TEXT_CTRL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
_RECORD_CTRL_RE = re.compile(r"[\x00-\x1f\x7f]")

VALID_EPOCHS_STATUS = ("active", "archived")
VALID_PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")
VALID_DIRECTIONS = ("buy", "sell")
VALID_POSITION_TIERS = ("1/5", "2/5", "3/5", "4/5", "5/5")
VALID_ENTITY_TYPES = ("epoch", "record", "trade_operation")


class SyncError(Exception):
    """Domain error with explicit HTTP status code and machine-readable code."""

    def __init__(
        self,
        status_code: int,
        code: str,
        message: str = "",
        *,
        extra: dict[str, Any] | None = None,
    ) -> None:
        self.status_code = status_code
        self.code = code
        self.message = message or code
        self.extra = extra
        super().__init__(self.message)


def _validate_strict_int(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("expected strict int (bool and float rejected)")
    return value


def _validate_finite_float(value: Any) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("expected finite float (bool rejected)")
    try:
        fval = float(value)
    except (OverflowError, TypeError, ValueError) as exc:
        raise ValueError("expected finite float (overflow or invalid numeric)") from exc
    if not math.isfinite(fval):
        raise ValueError("expected finite float (NaN/Inf rejected)")
    return 0.0 if fval == 0.0 else fval


def _validate_strict_bool(value: Any) -> bool:
    if not isinstance(value, bool):
        raise ValueError("expected strict bool")
    return value


def _validate_canonical_uuid(value: Any) -> str:
    if not isinstance(value, str) or CANONICAL_LOWERCASE_UUID_RE.fullmatch(value) is None:
        raise ValueError("expected canonical lowercase UUID")
    return value


StrictInt = Annotated[int, BeforeValidator(_validate_strict_int)]
FiniteFloat = Annotated[float, BeforeValidator(_validate_finite_float)]
StrictBool = Annotated[bool, BeforeValidator(_validate_strict_bool)]
CanonicalUUID = Annotated[str, BeforeValidator(_validate_canonical_uuid)]

validate_strict_int = _validate_strict_int
validate_finite_float = _validate_finite_float


def normalize_signed_zero(value: Any) -> Any:
    """Recursively normalize IEEE -0.0 floats to +0.0 inside dicts/lists."""
    if isinstance(value, float):
        if not math.isfinite(value):
            raise SyncError(422, "validation_error", "non-finite float")
        return 0.0 if value == 0.0 else value
    if isinstance(value, dict):
        return {k: normalize_signed_zero(v) for k, v in value.items()}
    if isinstance(value, list):
        return [normalize_signed_zero(v) for v in value]
    return value


def canonical_json_bytes_text(obj: Any) -> tuple[str, int]:
    """Serialize canonically (sort_keys, compact separators, UTF-8) and return text + byte length."""
    norm = normalize_signed_zero(obj)
    text = json.dumps(norm, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return text, len(text.encode("utf-8"))


def canonical_json_bytes(obj: Any) -> int:
    """Compute canonical compact UTF-8 JSON byte length."""
    _, nbytes = canonical_json_bytes_text(obj)
    return nbytes


def compute_op_digest(*parts: Any) -> str:
    """Compute SHA-256 hex digest over canonical compact UTF-8 JSON array."""
    text, _ = canonical_json_bytes_text(list(parts))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def normalize_epoch_metadata_text(
    raw: str | None,
    *,
    field_name: str,
    max_graphemes: int,
    max_bytes: int,
) -> str | None:
    """Apply Spec §3.2.1 deterministic trimming, CRLF normalization & UAX #29 checks."""
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise SyncError(422, "validation_error", f"{field_name} must be string or null")
    if _EPOCH_TEXT_CTRL_RE.search(raw) is not None:
        raise SyncError(422, "validation_error", f"{field_name} contains disallowed control char")
    normalized = raw.replace("\r\n", "\n").replace("\r", "\n").strip()
    if not normalized:
        return None
    if _EPOCH_TEXT_CTRL_RE.search(normalized) is not None:
        raise SyncError(422, "validation_error", f"{field_name} contains disallowed control char")
    if grapheme_len(normalized) > max_graphemes:
        raise SyncError(
            422,
            "validation_error",
            f"{field_name} exceeds max grapheme clusters ({max_graphemes})",
        )
    if len(normalized.encode("utf-8")) > max_bytes:
        raise SyncError(
            422,
            "validation_error",
            f"{field_name} exceeds max UTF-8 bytes ({max_bytes})",
        )
    return normalized


def _check_plain_record_str(value: str, *, field_name: str, min_len: int, max_len: int) -> str:
    if not isinstance(value, str):
        raise ValueError(f"{field_name} must be string")
    if len(value) < min_len or len(value) > max_len:
        raise ValueError(f"{field_name} length must be in [{min_len}, {max_len}]")
    if _RECORD_CTRL_RE.search(value) is not None:
        raise ValueError(f"{field_name} contains control characters")
    return value


def _validate_training_set_filename(value: str) -> str:
    value = _check_plain_record_str(value, field_name="trainingSetFilename", min_len=5, max_len=255)
    if "/" in value or "\\" in value or ".." in value:
        raise ValueError("trainingSetFilename must not contain path separators or '..'")
    if value.startswith(".staging-"):
        raise ValueError("trainingSetFilename must not start with '.staging-'")
    lower = value.lower()
    if not (lower.endswith(".zip") or lower.endswith(".sqlite")):
        raise ValueError("trainingSetFilename must end with .zip or .sqlite")
    stem = lower[: -4 if lower.endswith(".zip") else -7]
    if not stem:
        raise ValueError("trainingSetFilename stem must be non-empty")
    return value


validate_training_set_filename = _validate_training_set_filename


class SyncSettledBaseModel(BaseModel):
    """Strict DTO base converting Pydantic ValidationError into SyncError(422)."""

    model_config = ConfigDict(extra="forbid")

    @classmethod
    def model_validate(cls, obj: Any, *args: Any, **kwargs: Any):  # type: ignore[override]
        try:
            return super().model_validate(obj, *args, **kwargs)
        except ValidationError as exc:
            raise SyncError(422, "validation_error", str(exc)) from exc


class EpochPayload(SyncSettledBaseModel):
    epochNumber: StrictInt = Field(ge=1, le=INT32_MAX)
    customName: str | None = None
    note: str | None = None
    initialCapital: FiniteFloat = Field(gt=0.0)
    startedAt: StrictInt = Field(ge=0, le=INT64_MAX)
    endedAt: StrictInt | None = Field(default=None, ge=0, le=INT64_MAX)
    status: Literal["active", "archived"]
    revision: StrictInt = Field(ge=1, le=INT32_MAX)

    @model_validator(mode="after")
    def _validate_epoch_invariants(self) -> EpochPayload:
        try:
            self.customName = normalize_epoch_metadata_text(
                self.customName, field_name="customName", max_graphemes=30, max_bytes=512
            )
            self.note = normalize_epoch_metadata_text(
                self.note, field_name="note", max_graphemes=120, max_bytes=2048
            )
        except SyncError as exc:
            raise ValueError(exc.message) from exc
        if self.status == "active":
            if self.endedAt is not None:
                raise ValueError("active epoch must have endedAt = null")
        else:
            if self.endedAt is None or self.endedAt < self.startedAt:
                raise ValueError("archived epoch must have endedAt >= startedAt")
        return self


class FeeSnapshotPayload(SyncSettledBaseModel):
    commissionRate: FiniteFloat = Field(ge=0.0)
    minCommissionEnabled: StrictBool


class RecordPayload(SyncSettledBaseModel):
    trainingSetFilename: str
    trainingSetSchemaVersion: StrictInt = Field(ge=1, le=100)
    createdAt: StrictInt = Field(ge=0, le=INT64_MAX)
    stockCode: str
    stockName: str
    startYear: StrictInt = Field(ge=1900, le=2200)
    startMonth: StrictInt = Field(ge=1, le=12)
    totalCapital: FiniteFloat = Field(gt=0.0)
    profit: FiniteFloat
    returnRate: FiniteFloat
    maxDrawdown: FiniteFloat
    buyCount: StrictInt = Field(ge=0, le=INT32_MAX)
    sellCount: StrictInt = Field(ge=0, le=INT32_MAX)
    feeSnapshot: FeeSnapshotPayload
    finalTick: StrictInt = Field(ge=0, le=INT32_MAX)
    epochId: CanonicalUUID
    epochRevision: StrictInt = Field(ge=1, le=INT32_MAX)

    @model_validator(mode="after")
    def _validate_record_strings_and_drawdown(self) -> RecordPayload:
        self.trainingSetFilename = _validate_training_set_filename(self.trainingSetFilename)
        self.stockCode = _check_plain_record_str(
            self.stockCode, field_name="stockCode", min_len=1, max_len=16
        )
        self.stockName = _check_plain_record_str(
            self.stockName, field_name="stockName", min_len=1, max_len=64
        )
        if not (-1.0 - 1e-6 <= self.maxDrawdown <= 0.0):
            raise ValueError("maxDrawdown must satisfy -1.0 - 1e-6 <= maxDrawdown <= 0.0")
        return self


class TradeOpPayload(SyncSettledBaseModel):
    globalTick: StrictInt = Field(ge=0, le=INT32_MAX)
    period: Literal["monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m"]
    direction: Literal["buy", "sell"]
    price: FiniteFloat = Field(gt=0.0)
    shares: StrictInt = Field(ge=1, le=INT32_MAX)
    positionTier: Literal["1/5", "2/5", "3/5", "4/5", "5/5"]
    commission: FiniteFloat = Field(ge=0.0)
    stampDuty: FiniteFloat = Field(ge=0.0)
    totalCost: FiniteFloat
    createdAt: StrictInt = Field(ge=0, le=INT64_MAX)

    @model_validator(mode="after")
    def _validate_trade_direction_basics(self) -> TradeOpPayload:
        if self.direction == "buy":
            if self.shares % 100 != 0:
                raise ValueError("buy shares must be multiple of 100")
            if self.stampDuty != 0.0:
                raise ValueError("buy stampDuty must be 0.0")
            if self.totalCost <= 0.0:
                raise ValueError("buy totalCost must be > 0.0")
        return self


class TradeOpPushItem(SyncSettledBaseModel):
    op_id: CanonicalUUID
    op_index: StrictInt = Field(ge=0, le=INT32_MAX)
    payloadVersion: Literal[1]
    payload: TradeOpPayload


class EpochCreateOp(SyncSettledBaseModel):
    kind: Literal["epoch_create"]
    payloadVersion: Literal[1]
    epoch_id: CanonicalUUID
    payload: EpochPayload


class EpochUpdateOp(SyncSettledBaseModel):
    kind: Literal["epoch_update"]
    payloadVersion: Literal[1]
    epoch_id: CanonicalUUID
    base_epoch_version: StrictInt = Field(ge=1, le=INT32_MAX)
    custom_name: str | None
    note: str | None

    @model_validator(mode="after")
    def _normalize_update_metadata(self) -> EpochUpdateOp:
        try:
            self.custom_name = normalize_epoch_metadata_text(
                self.custom_name, field_name="custom_name", max_graphemes=30, max_bytes=512
            )
            self.note = normalize_epoch_metadata_text(
                self.note, field_name="note", max_graphemes=120, max_bytes=2048
            )
        except SyncError as exc:
            raise ValueError(exc.message) from exc
        return self


class EpochRolloverOp(SyncSettledBaseModel):
    kind: Literal["epoch_rollover"]
    payloadVersion: Literal[1]
    retire_epoch_id: CanonicalUUID
    base_epoch_version: StrictInt = Field(ge=1, le=INT32_MAX)
    ended_at: StrictInt = Field(ge=0, le=INT64_MAX)
    new_epoch_id: CanonicalUUID
    new_payload: EpochPayload

    @model_validator(mode="after")
    def _validate_rollover(self) -> EpochRolloverOp:
        if self.new_epoch_id == self.retire_epoch_id:
            raise ValueError("new_epoch_id must differ from retire_epoch_id")
        if self.new_payload.status != "active" or self.new_payload.endedAt is not None:
            raise ValueError("new_payload must be active with endedAt = null")
        if self.new_payload.revision != 1:
            raise ValueError("new_payload.revision must be 1")
        if self.new_payload.startedAt < self.ended_at:
            raise ValueError("new_payload.startedAt must be >= ended_at")
        return self


class EpochResetEmptyOp(SyncSettledBaseModel):
    kind: Literal["epoch_reset_empty"]
    payloadVersion: Literal[1]
    epoch_id: CanonicalUUID
    base_epoch_version: StrictInt = Field(ge=1, le=INT32_MAX)
    started_at: StrictInt = Field(ge=0, le=INT64_MAX)
    initial_capital: FiniteFloat = Field(gt=0.0)
    custom_name: str | None
    note: str | None

    @model_validator(mode="after")
    def _normalize_reset_metadata(self) -> EpochResetEmptyOp:
        try:
            self.custom_name = normalize_epoch_metadata_text(
                self.custom_name, field_name="custom_name", max_graphemes=30, max_bytes=512
            )
            self.note = normalize_epoch_metadata_text(
                self.note, field_name="note", max_graphemes=120, max_bytes=2048
            )
        except SyncError as exc:
            raise ValueError(exc.message) from exc
        return self


class EpochDeleteOp(SyncSettledBaseModel):
    kind: Literal["epoch_delete"]
    payloadVersion: Literal[1]
    epoch_id: CanonicalUUID
    base_epoch_version: StrictInt = Field(ge=1, le=INT32_MAX)


class RecordCreateOp(SyncSettledBaseModel):
    kind: Literal["record_create"]
    payloadVersion: Literal[1]
    record_id: CanonicalUUID
    epoch_id: CanonicalUUID
    epoch_revision: StrictInt = Field(ge=1, le=INT32_MAX)
    record: RecordPayload
    trade_operations: list[TradeOpPushItem]

    @model_validator(mode="after")
    def _validate_record_header_links(self) -> RecordCreateOp:
        if self.record.epochId != self.epoch_id:
            raise ValueError("record.epochId must match epoch_id")
        if self.record.epochRevision != self.epoch_revision:
            raise ValueError("record.epochRevision must match epoch_revision")
        return self


PushOperation = Annotated[
    Union[
        EpochCreateOp,
        EpochUpdateOp,
        EpochRolloverOp,
        EpochResetEmptyOp,
        EpochDeleteOp,
        RecordCreateOp,
    ],
    Field(discriminator="kind"),
]


class SettledPushRequest(SyncSettledBaseModel):
    ops: list[PushOperation] = Field(min_length=1)


class SettledPushResultItem(SyncSettledBaseModel):
    op_index: int
    kind: str
    status: Literal["applied", "idempotent"]
    sync_seq: int
    epoch_version: int | None = None
    revision: int | None = None


class SettledPushResponse(SyncSettledBaseModel):
    results: list[SettledPushResultItem]
    settled_seq_watermark: int


class EpochItem(SyncSettledBaseModel):
    epoch_id: CanonicalUUID
    epoch_number: int
    revision: int
    epoch_version: int
    status: Literal["active", "archived"]
    current_capital: FiniteFloat
    last_record_id: CanonicalUUID | None
    supersedes_epoch_id: CanonicalUUID | None
    created_seq: int
    archived_seq: int | None
    sync_seq: int
    payloadVersion: Literal[1] = 1
    payload: EpochPayload


class RecordItem(SyncSettledBaseModel):
    record_id: CanonicalUUID
    epoch_id: CanonicalUUID
    epoch_revision: int
    sync_seq: int
    payloadVersion: Literal[1] = 1
    payload: RecordPayload


class TradeOpItem(SyncSettledBaseModel):
    op_id: CanonicalUUID
    record_id: CanonicalUUID
    epoch_id: CanonicalUUID
    op_index: int
    sync_seq: int
    payloadVersion: Literal[1] = 1
    payload: TradeOpPayload


class DeletedIdentityItem(SyncSettledBaseModel):
    entity_type: Literal["epoch", "record", "trade_operation"]
    entity_id: CanonicalUUID
    cascade_parent_epoch_id: CanonicalUUID | None
    sync_seq: int


class SettledPullResponse(SyncSettledBaseModel):
    epochs: list[EpochItem]
    closure_epochs: list[EpochItem]
    records: list[RecordItem]
    trade_operations: list[TradeOpItem]
    deleted_identities: list[DeletedIdentityItem]
    closure_deleted_identities: list[DeletedIdentityItem]
    next_seq: int
    settled_seq_watermark: int
    has_more: bool


def parse_push_request(raw: Any, *, max_ops_per_push: int) -> SettledPushRequest:
    req = SettledPushRequest.model_validate(raw)
    if len(req.ops) > max_ops_per_push:
        raise SyncError(
            422,
            "validation_error",
            f"ops count {len(req.ops)} exceeds SYNC_MAX_OPS_PER_PUSH ({max_ops_per_push})",
        )
    return req


def epoch_payload_to_canonical_dict(payload: EpochPayload) -> dict[str, Any]:
    return normalize_signed_zero(payload.model_dump(mode="python"))


def record_payload_to_canonical_dict(payload: RecordPayload) -> dict[str, Any]:
    return normalize_signed_zero(payload.model_dump(mode="python"))


def trade_op_payload_to_canonical_dict(payload: TradeOpPayload) -> dict[str, Any]:
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_epoch_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Coerce PG JSONB epoch dict back to exact Python int/float schema types."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "epoch payload JSONB must be object")
    out = dict(raw)
    for k in ("epochNumber", "startedAt", "revision"):
        if k in out and out[k] is not None:
            out[k] = int(out[k])
    if out.get("endedAt") is not None:
        out["endedAt"] = int(out["endedAt"])
    out["initialCapital"] = _validate_finite_float(out["initialCapital"])
    return normalize_signed_zero(out)


def retype_record_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Coerce PG JSONB record dict back to exact Python int/float schema types."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "record payload JSONB must be object")
    out = dict(raw)
    for k in (
        "trainingSetSchemaVersion",
        "createdAt",
        "startYear",
        "startMonth",
        "buyCount",
        "sellCount",
        "finalTick",
        "epochRevision",
    ):
        if k in out:
            out[k] = int(out[k])
    for k in ("totalCapital", "profit", "returnRate", "maxDrawdown"):
        if k in out:
            out[k] = _validate_finite_float(out[k])
    fee = dict(out["feeSnapshot"])
    fee["commissionRate"] = _validate_finite_float(fee["commissionRate"])
    fee["minCommissionEnabled"] = bool(fee["minCommissionEnabled"])
    out["feeSnapshot"] = fee
    return normalize_signed_zero(out)


def retype_trade_op_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Coerce PG JSONB trade operation dict back to exact Python int/float schema types."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "trade op payload JSONB must be object")
    out = dict(raw)
    for k in ("globalTick", "shares", "createdAt"):
        if k in out:
            out[k] = int(out[k])
    for k in ("price", "commission", "stampDuty", "totalCost"):
        if k in out:
            out[k] = _validate_finite_float(out[k])
    return normalize_signed_zero(out)


def _quote_tol(expected: float) -> float:
    return max(1e-6, 1e-12 * abs(expected))


def _check_position_invariants(shares: int, average_cost: float, total_invested: float) -> None:
    if shares < 0:
        raise SyncError(422, "validation_error", "negative shares invariant violated")
    if shares == 0:
        if average_cost != 0.0 or total_invested != 0.0:
            raise SyncError(422, "validation_error", "flat position invariant violated")
        return
    if (
        not math.isfinite(average_cost)
        or not math.isfinite(total_invested)
        or average_cost <= 0.0
        or total_invested <= 0.0
    ):
        raise SyncError(422, "validation_error", "holding position invariant violated")
    expected_invested = average_cost * shares
    if (
        not math.isfinite(expected_invested)
        or abs(expected_invested - total_invested) > 1e-9 * max(1.0, abs(total_invested))
    ):
        raise SyncError(422, "validation_error", "holding position invariant violated")


def verify_record_and_fold(
    canonical_opening: float,
    record: RecordPayload,
    trade_operations: list[TradeOpPushItem],
    *,
    max_ops_per_record: int,
) -> float:
    """Validate Swift ReviewLedger + TradeCalculator invariants and return next epoch capital."""
    if len(trade_operations) > max_ops_per_record:
        raise SyncError(
            422,
            "validation_error",
            f"trade_operations count {len(trade_operations)} exceeds limit {max_ops_per_record}",
        )
    if not math.isfinite(canonical_opening) or canonical_opening <= 0.0:
        raise SyncError(409, "zero_opening_capital", "epoch opening capital must be > 0")
    if abs(record.totalCapital - canonical_opening) > 1e-6:
        raise SyncError(
            409,
            "capital_chain_conflict",
            f"record.totalCapital ({record.totalCapital}) != epoch current_capital ({canonical_opening})",
        )

    indices = {item.op_index for item in trade_operations}
    if indices != set(range(len(trade_operations))):
        raise SyncError(422, "validation_error", "trade_operations op_index must be contiguous 0..N-1")
    op_ids = {item.op_id for item in trade_operations}
    if len(op_ids) != len(trade_operations):
        raise SyncError(422, "validation_error", "duplicate op_id in record_create")

    actual_buys = sum(1 for item in trade_operations if item.payload.direction == "buy")
    actual_sells = len(trade_operations) - actual_buys
    if actual_buys != record.buyCount or actual_sells != record.sellCount:
        raise SyncError(422, "validation_error", "buyCount/sellCount mismatch")

    ordered = sorted(trade_operations, key=lambda item: (item.payload.globalTick, item.op_index))
    comm_rate = record.feeSnapshot.commissionRate
    min_comm_enabled = record.feeSnapshot.minCommissionEnabled

    cash = float(canonical_opening)
    shares = 0
    average_cost = 0.0
    total_invested = 0.0
    # Mirror Swift ReviewLedger.swift exactly against persisted op values and record.totalCapital
    # so accepted settlements can never throw AppError.persistence(.dbCorrupted) on device replay.
    swift_initial = float(record.totalCapital)
    swift_cash = swift_initial
    swift_invested = 0.0
    swift_avg = 0.0

    for item in ordered:
        op = item.payload
        if op.globalTick > record.finalTick:
            raise SyncError(422, "validation_error", "op.globalTick exceeds record.finalTick")

        notional = op.price * op.shares
        if not math.isfinite(notional) or notional <= 0.0:
            raise SyncError(422, "validation_error", "non-finite or non-positive trade notional")

        expected_commission = (
            max(5.0, notional * comm_rate) if min_comm_enabled else notional * comm_rate
        )
        if not math.isfinite(expected_commission) or expected_commission < 0.0:
            raise SyncError(422, "validation_error", "non-finite expected commission")
        if abs(op.commission - expected_commission) > _quote_tol(expected_commission):
            raise SyncError(422, "validation_error", "commission quote mismatch")
        if min_comm_enabled and op.commission < 5.0 - 1e-9:
            raise SyncError(422, "validation_error", "commission violates minimum 5.0 rule")

        if op.direction == "buy":
            if op.shares % 100 != 0 or op.stampDuty != 0.0:
                raise SyncError(422, "validation_error", "invalid buy lot or stampDuty")
            expected_total_cost = notional + expected_commission
            cost_tol = max(
                1e-6,
                1e-12 * max(abs(notional), abs(expected_commission), abs(expected_total_cost)),
            )
            if (
                not math.isfinite(expected_total_cost)
                or expected_total_cost <= 0.0
                or op.totalCost <= 0.0
                or abs(op.totalCost - expected_total_cost) > cost_tol
            ):
                raise SyncError(422, "validation_error", "buy totalCost quote mismatch")
            if op.shares > INT64_MAX - shares:
                raise SyncError(422, "validation_error", "shares overflow")
            next_invested = total_invested + expected_total_cost
            new_cash = cash - expected_total_cost
            swift_next_invested = swift_invested + op.totalCost
            swift_new_cash = swift_cash - op.totalCost
            if (
                not math.isfinite(next_invested)
                or not math.isfinite(new_cash)
                or new_cash < -1e-6
                or not math.isfinite(swift_next_invested)
                or not math.isfinite(swift_new_cash)
                or swift_new_cash < -1e-6
            ):
                raise SyncError(422, "validation_error", "insufficient cash or overflow on buy")
            shares += op.shares
            total_invested = next_invested
            average_cost = total_invested / shares
            cash = new_cash
            swift_invested = swift_next_invested
            swift_avg = swift_invested / shares
            swift_cash = swift_new_cash
            _check_position_invariants(shares, average_cost, total_invested)
            _check_position_invariants(shares, swift_avg, swift_invested)
        else:
            if op.shares > shares or (op.shares != shares and op.shares % 100 != 0):
                raise SyncError(422, "validation_error", "sell exceeds shares or violates lot size")
            expected_stamp = notional * 0.0005
            if not math.isfinite(expected_stamp) or abs(op.stampDuty - expected_stamp) > _quote_tol(expected_stamp):
                raise SyncError(422, "validation_error", "sell stampDuty quote mismatch")
            expected_proceeds = notional - expected_commission - expected_stamp
            proc_tol = max(
                1e-6,
                1e-12 * max(abs(notional), abs(expected_commission), abs(expected_stamp), abs(expected_proceeds)),
            )
            if not math.isfinite(expected_proceeds) or abs(op.totalCost - expected_proceeds) > proc_tol:
                raise SyncError(422, "validation_error", "sell proceeds quote mismatch")
            new_cash = cash + expected_proceeds
            swift_proceeds = notional - op.commission - op.stampDuty
            swift_new_cash = swift_cash + swift_proceeds
            if (
                not math.isfinite(new_cash)
                or new_cash < 0.0
                or not math.isfinite(swift_proceeds)
                or not math.isfinite(swift_new_cash)
            ):
                raise SyncError(422, "validation_error", "negative cash after sell")
            remaining = shares - op.shares
            shares = remaining
            cash = new_cash
            swift_cash = swift_new_cash
            if remaining == 0:
                average_cost = 0.0
                total_invested = 0.0
                swift_invested = 0.0
                swift_avg = 0.0
            else:
                total_invested = average_cost * remaining
                swift_invested = swift_avg * remaining
            _check_position_invariants(shares, average_cost, total_invested)
            _check_position_invariants(shares, swift_avg, swift_invested)

    if shares != 0 or not math.isfinite(cash) or cash < 0.0 or not math.isfinite(swift_cash):
        raise SyncError(422, "validation_error", "record must close position cleanly with non-negative cash")

    expected_profit = cash - float(canonical_opening)
    expected_return_rate = expected_profit / float(canonical_opening)
    next_capital_raw = float(canonical_opening) + float(record.profit)
    if (
        not math.isfinite(expected_profit)
        or not math.isfinite(expected_return_rate)
        or not math.isfinite(next_capital_raw)
    ):
        raise SyncError(422, "validation_error", "non-finite terminal settlement math")

    profit_tol = max(1e-6, 1e-12 * max(abs(canonical_opening), abs(cash)))
    if abs(record.profit - expected_profit) > profit_tol:
        raise SyncError(422, "validation_error", "record.profit mismatch")
    ret_tol = 1e-6 * max(1.0, abs(expected_return_rate))
    if abs(record.returnRate - expected_return_rate) > ret_tol:
        raise SyncError(422, "validation_error", "record.returnRate mismatch")

    _verify_swift_review_endpoint(swift_cash, swift_initial, record)

    return max(0.0, next_capital_raw)


def _verify_swift_review_endpoint(
    swift_cash: float,
    swift_initial: float,
    record: RecordPayload,
) -> None:
    """Enforce TrainingSessionCoordinator+Review.swift endpoint invariants against Swift replay."""
    swift_initial_cash_balance = swift_initial + float(record.profit)
    if not math.isfinite(swift_initial_cash_balance) or swift_initial_cash_balance < 0.0:
        raise SyncError(422, "validation_error", "Swift initialCashBalance must be finite and non-negative")
    swift_final_profit = swift_cash - swift_initial
    swift_final_return_rate = 0.0 if swift_initial == 0.0 else swift_final_profit / swift_initial
    if not math.isfinite(swift_final_profit) or not math.isfinite(swift_final_return_rate):
        raise SyncError(422, "validation_error", "non-finite Swift ReviewLedger endpoint math")
    if abs(swift_final_profit - record.profit) > 1e-4:
        raise SyncError(422, "validation_error", "Swift ReviewLedger endpoint profit mismatch")
    if abs(swift_final_return_rate - record.returnRate) > 1e-7:
        raise SyncError(422, "validation_error", "Swift ReviewLedger endpoint returnRate mismatch")
