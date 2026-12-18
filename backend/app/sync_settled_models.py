"""WP-B3 Wire DTOs, canonical JSONB retyping, quote math & binary64 ReviewLedger fold."""
from __future__ import annotations

from dataclasses import dataclass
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
    SerializerFunctionWrapHandler,
    ValidationError,
    model_serializer,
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


def strict_jsonb_int(value: Any, *, field_name: str) -> int:
    """Validate PG JSONB integer without bool/str/float coercion."""
    if isinstance(value, bool) or not isinstance(value, int):
        raise SyncError(500, "internal_error", f"{field_name} JSONB must be strict int")
    return value


def strict_jsonb_float(value: Any, *, field_name: str) -> float:
    """Validate PG JSONB finite float (JSON int->float ok, bool/str/NaN/Inf rejected)."""
    try:
        return _validate_finite_float(value)
    except ValueError as exc:
        raise SyncError(
            500, "internal_error", f"{field_name} JSONB must be finite float: {exc}"
        ) from exc


def strict_jsonb_bool(value: Any, *, field_name: str) -> bool:
    """Validate PG JSONB boolean without int/str coercion."""
    if not isinstance(value, bool):
        raise SyncError(500, "internal_error", f"{field_name} JSONB must be strict bool")
    return value


def _norm_zero_float(value: float) -> float:
    return 0.0 if value == 0.0 else value


def _assert_v1_drawdown_range(max_drawdown: float) -> None:
    if not (-1.0 <= max_drawdown <= 0.0):
        raise ValueError("maxDrawdown must satisfy -1.0 <= maxDrawdown <= 0.0 for writerVersion=1")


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
    closingCash: FiniteFloat | None = Field(default=None, ge=0.0)
    writerVersion: StrictInt | None = Field(default=None)

    @model_validator(mode="after")
    def _validate_record_strings_and_drawdown(self) -> RecordPayload:
        self.trainingSetFilename = _validate_training_set_filename(self.trainingSetFilename)
        self.stockCode = _check_plain_record_str(
            self.stockCode, field_name="stockCode", min_len=1, max_len=16
        )
        self.stockName = _check_plain_record_str(
            self.stockName, field_name="stockName", min_len=1, max_len=64
        )
        if self.writerVersion not in (None, 1):
            raise ValueError("writerVersion must be null or 1")
        if (self.closingCash is None) != (self.writerVersion is None):
            raise ValueError("closingCash and writerVersion must both be present or both be null")
        if self.writerVersion == 1:
            if self.trainingSetSchemaVersion != 3:
                raise ValueError("writerVersion=1 requires trainingSetSchemaVersion=3")
            _assert_v1_drawdown_range(self.maxDrawdown)
        else:
            if not (-1.0 - 1e-6 <= self.maxDrawdown <= 0.0):
                raise ValueError("maxDrawdown must satisfy -1.0 - 1e-6 <= maxDrawdown <= 0.0")
        return self

    @model_serializer(mode="wrap")
    def _serialize_selectively(self, handler: SerializerFunctionWrapHandler) -> dict[str, Any]:
        data = handler(self)
        # Only omit optional v1 ledger extension fields when writerVersion is None so legacy HTTP
        # payloads & canonical digests remain unchanged without stripping unrelated explicit nulls.
        if isinstance(data, dict) and self.writerVersion is None:
            data.pop("closingCash", None)
            data.pop("writerVersion", None)
        return data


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


def _retype_jsonb_mapping_fields(
    raw: Any,
    *,
    label: str,
    int_keys: tuple[str, ...] = (),
    nullable_int_keys: tuple[str, ...] = (),
    float_keys: tuple[str, ...] = (),
) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", f"{label} JSONB must be object")
    out = dict(raw)
    for k in int_keys:
        if k in out:
            out[k] = strict_jsonb_int(out[k], field_name=k)
    for k in nullable_int_keys:
        if out.get(k) is not None:
            out[k] = strict_jsonb_int(out[k], field_name=k)
    for k in float_keys:
        if k in out:
            out[k] = strict_jsonb_float(out[k], field_name=k)
    return out


def _retype_record_v1_fields(out: dict[str, Any]) -> None:
    raw_writer_version = out.get("writerVersion")
    raw_closing_cash = out.get("closingCash")
    if raw_writer_version is None and raw_closing_cash is None:
        out.pop("writerVersion", None)
        out.pop("closingCash", None)
        return
    if raw_writer_version is None or raw_closing_cash is None:
        raise SyncError(500, "internal_error", "half-paired closingCash/writerVersion in JSONB")
    wv = strict_jsonb_int(raw_writer_version, field_name="writerVersion")
    cc = strict_jsonb_float(raw_closing_cash, field_name="closingCash")
    if wv != 1 or cc < 0.0 or out.get("trainingSetSchemaVersion") != 3:
        raise SyncError(500, "internal_error", "invalid versioned record JSONB state")
    out["writerVersion"] = wv
    out["closingCash"] = cc


def retype_epoch_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Validate and restore PG JSONB epoch dict to exact Python int/float schema types."""
    out = _retype_jsonb_mapping_fields(
        raw,
        label="epoch payload",
        nullable_int_keys=("epochNumber", "startedAt", "revision", "endedAt"),
        float_keys=("initialCapital",),
    )
    return normalize_signed_zero(out)


def retype_record_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Validate PG JSONB record dict strictly & selectively omit unset v1 keys."""
    out = _retype_jsonb_mapping_fields(
        raw,
        label="record payload",
        int_keys=(
            "trainingSetSchemaVersion",
            "createdAt",
            "startYear",
            "startMonth",
            "buyCount",
            "sellCount",
            "finalTick",
            "epochRevision",
        ),
        float_keys=("totalCapital", "profit", "returnRate", "maxDrawdown"),
    )
    fee_raw = out.get("feeSnapshot")
    if not isinstance(fee_raw, dict):
        raise SyncError(500, "internal_error", "feeSnapshot JSONB must be object")
    fee = dict(fee_raw)
    fee["commissionRate"] = strict_jsonb_float(
        fee["commissionRate"], field_name="feeSnapshot.commissionRate"
    )
    fee["minCommissionEnabled"] = strict_jsonb_bool(
        fee["minCommissionEnabled"], field_name="feeSnapshot.minCommissionEnabled"
    )
    out["feeSnapshot"] = fee
    _retype_record_v1_fields(out)
    return normalize_signed_zero(out)


def retype_trade_op_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Validate and restore PG JSONB trade operation dict without implicit coercion."""
    out = _retype_jsonb_mapping_fields(
        raw,
        label="trade op payload",
        int_keys=("globalTick", "shares", "createdAt"),
        float_keys=("price", "commission", "stampDuty", "totalCost"),
    )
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


@dataclass
class _FoldTrackers:
    cash: float
    swift_cash: float
    shares: int = 0
    average_cost: float = 0.0
    total_invested: float = 0.0
    swift_avg: float = 0.0
    swift_invested: float = 0.0


def _check_quote_match(
    actual: float, expected: float, *, exact_v1: bool, tol: float, detail: str
) -> None:
    if exact_v1:
        if _norm_zero_float(actual) != _norm_zero_float(expected):
            raise SyncError(422, "validation_error", detail)
    elif abs(actual - expected) > tol:
        raise SyncError(422, "validation_error", detail)


def _validate_fold_opening(
    canonical_opening: float, record: RecordPayload, *, exact_v1: bool
) -> None:
    if not math.isfinite(canonical_opening) or canonical_opening <= 0.0:
        raise SyncError(409, "zero_opening_capital", "epoch opening capital must be > 0")
    if exact_v1:
        # Mode distinction (writerVersion=1 / .v3Versioned): zero tolerance on opening,
        # fee quotes, cash floors, profit, returnRate & closingCash.
        bad_v1 = (
            record.trainingSetSchemaVersion != 3
            or record.closingCash is None
            or not math.isfinite(record.closingCash)
            or record.closingCash < 0.0
        )
        if bad_v1:
            raise SyncError(
                422,
                "validation_error",
                "writerVersion=1 requires schemaVersion=3 and finite non-negative closingCash",
            )
        matches = _norm_zero_float(float(record.totalCapital)) == _norm_zero_float(
            float(canonical_opening)
        )
    else:
        # Mode distinction (writerVersion=None / legacy): preserves <=1e-6 opening tolerance.
        matches = abs(record.totalCapital - canonical_opening) <= 1e-6
    if not matches:
        raise SyncError(
            409,
            "capital_chain_conflict",
            f"record.totalCapital ({record.totalCapital}) != epoch current_capital "
            f"({canonical_opening})",
        )


def _prepare_ordered_ops(
    record: RecordPayload,
    trade_operations: list[TradeOpPushItem],
    *,
    max_ops_per_record: int,
) -> list[TradeOpPushItem]:
    if len(trade_operations) > max_ops_per_record:
        raise SyncError(
            422,
            "validation_error",
            f"trade_operations count {len(trade_operations)} exceeds limit {max_ops_per_record}",
        )
    indices = {item.op_index for item in trade_operations}
    if indices != set(range(len(trade_operations))):
        raise SyncError(422, "validation_error", "trade_operations op_index must be contiguous 0..N-1")
    if len({item.op_id for item in trade_operations}) != len(trade_operations):
        raise SyncError(422, "validation_error", "duplicate op_id in record_create")
    actual_buys = sum(1 for item in trade_operations if item.payload.direction == "buy")
    actual_sells = len(trade_operations) - actual_buys
    if actual_buys != record.buyCount or actual_sells != record.sellCount:
        raise SyncError(422, "validation_error", "buyCount/sellCount mismatch")
    return sorted(trade_operations, key=lambda item: (item.payload.globalTick, item.op_index))


def _validated_op_commission(
    op: TradeOpPayload,
    record: RecordPayload,
    *,
    exact_v1: bool,
) -> tuple[float, float]:
    if op.globalTick < 0 or op.globalTick > record.finalTick:
        raise SyncError(
            422, "validation_error", "op.globalTick out of [0, record.finalTick] bounds"
        )
    if op.shares < 1 or op.shares > INT32_MAX:
        raise SyncError(422, "validation_error", "op.shares exceeds INT32 bounds")
    if not math.isfinite(op.price) or op.price <= 0.0:
        raise SyncError(422, "validation_error", "non-finite or non-positive op.price")
    notional = op.price * op.shares
    if not math.isfinite(notional) or notional <= 0.0:
        raise SyncError(422, "validation_error", "non-finite or non-positive trade notional")
    comm_rate = record.feeSnapshot.commissionRate
    min_comm_enabled = record.feeSnapshot.minCommissionEnabled
    raw_commission = notional * comm_rate
    expected_commission = 5.0 if (min_comm_enabled and raw_commission < 5.0) else raw_commission
    if not math.isfinite(expected_commission) or expected_commission < 0.0:
        raise SyncError(422, "validation_error", "non-finite expected commission")
    _check_quote_match(
        op.commission,
        expected_commission,
        exact_v1=exact_v1,
        tol=_quote_tol(expected_commission),
        detail="commission quote mismatch",
    )
    comm_floor = 5.0 if exact_v1 else 5.0 - 1e-9
    if min_comm_enabled and op.commission < comm_floor:
        raise SyncError(422, "validation_error", "commission violates minimum 5.0 rule")
    return notional, expected_commission


def _apply_fold_buy_op(
    st: _FoldTrackers,
    op: TradeOpPayload,
    notional: float,
    expected_commission: float,
    *,
    exact_v1: bool,
) -> None:
    if op.shares % 100 != 0 or _norm_zero_float(op.stampDuty) != 0.0:
        raise SyncError(422, "validation_error", "invalid buy lot or stampDuty")
    expected_total_cost = notional + expected_commission
    if not math.isfinite(expected_total_cost) or expected_total_cost <= 0.0 or op.totalCost <= 0.0:
        raise SyncError(422, "validation_error", "buy totalCost must be finite positive")
    cost_tol = max(
        1e-6,
        1e-12 * max(abs(notional), abs(expected_commission), abs(expected_total_cost)),
    )
    _check_quote_match(
        op.totalCost,
        expected_total_cost,
        exact_v1=exact_v1,
        tol=cost_tol,
        detail="buy totalCost quote mismatch",
    )
    share_cap = INT32_MAX if exact_v1 else INT64_MAX
    if op.shares > share_cap - st.shares:
        raise SyncError(422, "validation_error", "shares overflow")
    cash_floor = 0.0 if exact_v1 else -1e-6
    next_invested = st.total_invested + expected_total_cost
    new_cash = st.cash - expected_total_cost
    swift_next_invested = st.swift_invested + op.totalCost
    swift_new_cash = st.swift_cash - op.totalCost
    if (
        not math.isfinite(next_invested)
        or not math.isfinite(new_cash)
        or new_cash < cash_floor
        or not math.isfinite(swift_next_invested)
        or not math.isfinite(swift_new_cash)
        or swift_new_cash < cash_floor
    ):
        raise SyncError(422, "validation_error", "insufficient cash or overflow on buy")
    st.shares += op.shares
    st.total_invested = next_invested
    st.average_cost = st.total_invested / st.shares
    st.cash = _norm_zero_float(new_cash)
    st.swift_invested = swift_next_invested
    st.swift_avg = st.swift_invested / st.shares
    st.swift_cash = _norm_zero_float(swift_new_cash)
    _check_position_invariants(st.shares, st.average_cost, st.total_invested)
    _check_position_invariants(st.shares, st.swift_avg, st.swift_invested)


def _apply_fold_sell_op(
    st: _FoldTrackers,
    op: TradeOpPayload,
    notional: float,
    expected_commission: float,
    *,
    exact_v1: bool,
) -> None:
    if op.shares > st.shares or (op.shares != st.shares and op.shares % 100 != 0):
        raise SyncError(422, "validation_error", "sell exceeds shares or violates lot size")
    expected_stamp = notional * 0.0005
    if not math.isfinite(expected_stamp):
        raise SyncError(422, "validation_error", "non-finite sell stampDuty")
    _check_quote_match(
        op.stampDuty,
        expected_stamp,
        exact_v1=exact_v1,
        tol=_quote_tol(expected_stamp),
        detail="sell stampDuty quote mismatch",
    )
    # Left-associative IEEE binary64 subtraction matches Swift TradeCalculator & LedgerKernel.
    expected_proceeds = (notional - expected_commission) - expected_stamp
    if not math.isfinite(expected_proceeds):
        raise SyncError(422, "validation_error", "non-finite sell proceeds")
    proc_tol = max(
        1e-6,
        1e-12
        * max(abs(notional), abs(expected_commission), abs(expected_stamp), abs(expected_proceeds)),
    )
    _check_quote_match(
        op.totalCost,
        expected_proceeds,
        exact_v1=exact_v1,
        tol=proc_tol,
        detail="sell proceeds quote mismatch",
    )
    new_cash = st.cash + expected_proceeds
    swift_proceeds = (notional - op.commission) - op.stampDuty
    swift_new_cash = st.swift_cash + swift_proceeds
    if (
        not math.isfinite(new_cash)
        or new_cash < 0.0
        or not math.isfinite(swift_proceeds)
        or not math.isfinite(swift_new_cash)
        or (exact_v1 and swift_new_cash < 0.0)
    ):
        raise SyncError(422, "validation_error", "negative cash after sell")
    remaining = st.shares - op.shares
    st.shares = remaining
    st.cash = _norm_zero_float(new_cash)
    st.swift_cash = _norm_zero_float(swift_new_cash)
    if remaining == 0:
        st.average_cost = 0.0
        st.total_invested = 0.0
        st.swift_invested = 0.0
        st.swift_avg = 0.0
    else:
        st.total_invested = st.average_cost * remaining
        st.swift_invested = st.swift_avg * remaining
    _check_position_invariants(st.shares, st.average_cost, st.total_invested)
    _check_position_invariants(st.shares, st.swift_avg, st.swift_invested)


def _verify_terminal_v1(
    canonical_opening: float,
    st: _FoldTrackers,
    swift_initial: float,
    record: RecordPayload,
    op_count: int,
) -> float:
    assert record.closingCash is not None
    expected_closing = _norm_zero_float(float(record.closingCash))
    if _norm_zero_float(st.cash) != expected_closing or (
        _norm_zero_float(st.swift_cash) != expected_closing
    ):
        raise SyncError(422, "validation_error", "record.closingCash mismatch with replayed cash")
    if not (-1.0 <= record.maxDrawdown <= 0.0):
        raise SyncError(422, "validation_error", "v1 maxDrawdown outside [-1.0, 0.0]")
    if op_count == 0 and _norm_zero_float(float(record.maxDrawdown)) != 0.0:
        raise SyncError(422, "validation_error", "0-op v1 record requires maxDrawdown == 0.0")
    expected_profit = _norm_zero_float(expected_closing - float(canonical_opening))
    expected_return_rate = _norm_zero_float(expected_profit / float(canonical_opening))
    if not math.isfinite(expected_profit) or not math.isfinite(expected_return_rate):
        raise SyncError(422, "validation_error", "non-finite terminal v1 settlement math")
    if _norm_zero_float(float(record.profit)) != expected_profit:
        raise SyncError(422, "validation_error", "record.profit exact mismatch")
    if _norm_zero_float(float(record.returnRate)) != expected_return_rate:
        raise SyncError(422, "validation_error", "record.returnRate exact mismatch")
    _verify_swift_review_endpoint(st.swift_cash, swift_initial, record)
    return expected_closing


def verify_record_and_fold(
    canonical_opening: float,
    record: RecordPayload,
    trade_operations: list[TradeOpPushItem],
    *,
    max_ops_per_record: int,
) -> float:
    """Validate Swift ReviewLedger / v3 exact LedgerKernel invariants and return next capital."""
    exact_v1 = record.writerVersion == 1
    _validate_fold_opening(canonical_opening, record, exact_v1=exact_v1)
    ordered = _prepare_ordered_ops(record, trade_operations, max_ops_per_record=max_ops_per_record)

    comm_rate = record.feeSnapshot.commissionRate
    if not math.isfinite(comm_rate) or comm_rate < 0.0:
        raise SyncError(422, "validation_error", "invalid feeSnapshot.commissionRate")

    swift_initial = _norm_zero_float(float(record.totalCapital))
    st = _FoldTrackers(
        cash=_norm_zero_float(float(canonical_opening)),
        swift_cash=swift_initial,
    )
    for item in ordered:
        op = item.payload
        notional, expected_commission = _validated_op_commission(op, record, exact_v1=exact_v1)
        if op.direction == "buy":
            _apply_fold_buy_op(st, op, notional, expected_commission, exact_v1=exact_v1)
        else:
            _apply_fold_sell_op(st, op, notional, expected_commission, exact_v1=exact_v1)

    bad_end = (
        st.shares != 0
        or not math.isfinite(st.cash)
        or st.cash < 0.0
        or not math.isfinite(st.swift_cash)
        or (exact_v1 and st.swift_cash < 0.0)
    )
    if bad_end:
        raise SyncError(
            422, "validation_error", "record must close position cleanly with non-negative cash"
        )

    if exact_v1:
        return _verify_terminal_v1(
            canonical_opening, st, swift_initial, record, len(trade_operations)
        )

    expected_profit = st.cash - float(canonical_opening)
    expected_return_rate = expected_profit / float(canonical_opening)
    next_capital_raw = float(canonical_opening) + float(record.profit)
    if (
        not math.isfinite(expected_profit)
        or not math.isfinite(expected_return_rate)
        or not math.isfinite(next_capital_raw)
    ):
        raise SyncError(422, "validation_error", "non-finite terminal settlement math")

    profit_tol = max(1e-6, 1e-12 * max(abs(canonical_opening), abs(st.cash)))
    if abs(record.profit - expected_profit) > profit_tol:
        raise SyncError(422, "validation_error", "record.profit mismatch")
    ret_tol = 1e-6 * max(1.0, abs(expected_return_rate))
    if abs(record.returnRate - expected_return_rate) > ret_tol:
        raise SyncError(422, "validation_error", "record.returnRate mismatch")

    _verify_swift_review_endpoint(st.swift_cash, swift_initial, record)
    return max(0.0, next_capital_raw)


def _verify_swift_review_v1(swift_cash: float, swift_initial: float, record: RecordPayload) -> None:
    if record.closingCash is None or not math.isfinite(swift_cash) or swift_cash < 0.0:
        raise SyncError(
            422, "validation_error", "Swift v1 closingCash must be finite and non-negative"
        )
    if _norm_zero_float(swift_cash) != _norm_zero_float(float(record.closingCash)):
        raise SyncError(422, "validation_error", "Swift v1 replay closingCash mismatch")
    swift_final_profit = _norm_zero_float(swift_cash - swift_initial)
    swift_final_return_rate = (
        0.0 if swift_initial == 0.0 else _norm_zero_float(swift_final_profit / swift_initial)
    )
    if not math.isfinite(swift_final_profit) or not math.isfinite(swift_final_return_rate):
        raise SyncError(422, "validation_error", "non-finite Swift v1 endpoint math")
    if _norm_zero_float(float(record.profit)) != swift_final_profit:
        raise SyncError(422, "validation_error", "Swift v1 endpoint profit mismatch")
    if _norm_zero_float(float(record.returnRate)) != swift_final_return_rate:
        raise SyncError(422, "validation_error", "Swift v1 endpoint returnRate mismatch")


def _verify_swift_review_endpoint(
    swift_cash: float,
    swift_initial: float,
    record: RecordPayload,
) -> None:
    """Enforce Swift LedgerKernel / Review endpoint invariants against Swift replay."""
    if record.writerVersion == 1:
        _verify_swift_review_v1(swift_cash, swift_initial, record)
        return

    swift_initial_cash_balance = swift_initial + float(record.profit)
    if not math.isfinite(swift_initial_cash_balance) or swift_initial_cash_balance < 0.0:
        raise SyncError(
            422, "validation_error", "Swift initialCashBalance must be finite and non-negative"
        )
    swift_final_profit = swift_cash - swift_initial
    swift_final_return_rate = 0.0 if swift_initial == 0.0 else swift_final_profit / swift_initial
    if not math.isfinite(swift_final_profit) or not math.isfinite(swift_final_return_rate):
        raise SyncError(422, "validation_error", "non-finite Swift ReviewLedger endpoint math")
    if abs(swift_final_profit - record.profit) > 1e-4:
        raise SyncError(422, "validation_error", "Swift ReviewLedger endpoint profit mismatch")
    if abs(swift_final_return_rate - record.returnRate) > 1e-7:
        raise SyncError(422, "validation_error", "Swift ReviewLedger endpoint returnRate mismatch")
