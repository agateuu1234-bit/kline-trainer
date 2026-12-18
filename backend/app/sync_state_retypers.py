"""Request body parsers, canonical dict serializers, and PG JSONB retypers for B-path."""
from __future__ import annotations

from typing import TYPE_CHECKING, Any

from pydantic import ValidationError

from .sync_settled_models import (
    SyncError,
    normalize_signed_zero,
    strict_jsonb_bool,
    strict_jsonb_float,
    strict_jsonb_int,
)
from .sync_state_chart_constants import VALID_PENDING_SLOTS
from .sync_state_validators import check_clean_string, strict_json_loads

if TYPE_CHECKING:
    from .sync_state_models import (
        PendingReplayPayload,
        PendingReplayPutRequest,
        PendingTrainingPayload,
        PendingTrainingPutRequest,
        ReviewArchivePayload,
        ReviewArchivePutRequest,
        SettingsPayload,
        SettingsPutRequest,
    )


def _parse_put_request_body(raw_bytes: bytes, model_cls: type[Any], err_prefix: str) -> Any:
    raw = strict_json_loads(raw_bytes)
    if not isinstance(raw, dict):
        raise SyncError(422, "validation_error", "request body must be JSON object")
    try:
        return model_cls.model_validate(raw)
    except SyncError:
        raise
    except ValidationError as exc:
        raise SyncError(422, "validation_error", f"{err_prefix}: {exc}") from exc


def parse_settings_put_request(raw_bytes: bytes) -> SettingsPutRequest:
    """Strictly parse PUT /sync/state/settings body."""
    from .sync_state_models import SettingsPutRequest

    return _parse_put_request_body(raw_bytes, SettingsPutRequest, "invalid settings PUT body")


def parse_review_archive_put_request(raw_bytes: bytes) -> ReviewArchivePutRequest:
    """Strictly parse PUT /sync/state/review-archives/{archive_id} body."""
    from .sync_state_models import ReviewArchivePutRequest

    return _parse_put_request_body(
        raw_bytes,
        ReviewArchivePutRequest,
        "invalid review archive PUT body",
    )


def parse_pending_put_request(
    slot: str,
    raw_bytes: bytes,
) -> PendingTrainingPutRequest | PendingReplayPutRequest:
    """Strictly parse PUT /sync/state/pending/{slot} body."""
    from .sync_state_models import PendingReplayPutRequest, PendingTrainingPutRequest

    if slot not in VALID_PENDING_SLOTS:
        raise SyncError(422, "validation_error", f"invalid pending slot: {slot!r}")
    model_cls = PendingTrainingPutRequest if slot == "pending_training" else PendingReplayPutRequest
    return _parse_put_request_body(raw_bytes, model_cls, f"invalid {slot} PUT body")


def canonical_settings_payload_to_dict(payload: SettingsPayload) -> dict[str, Any]:
    """Serialize SettingsPayload into canonical Python dict."""
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_settings_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Validate and restore canonical Python numeric/bool types from PG JSONB settings dict."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "settings JSONB must be object")
    out = dict(raw)
    for fkey in ("commissionRate", "initialCapital"):
        if fkey in out:
            out[fkey] = strict_jsonb_float(out[fkey], field_name=fkey)
    if "minCommissionEnabled" in out:
        out["minCommissionEnabled"] = strict_jsonb_bool(
            out["minCommissionEnabled"], field_name="minCommissionEnabled"
        )
    return normalize_signed_zero(out)


def canonical_review_archive_payload_to_dict(payload: ReviewArchivePayload) -> dict[str, Any]:
    """Serialize ReviewArchivePayload into canonical Python dict."""
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_review_archive_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    """Validate and restore canonical Python int/default types from PG JSONB review archive dict."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "review archive JSONB must be object")
    out = dict(raw)
    if isinstance(out.get("working"), dict):
        w = dict(out["working"])
        if "stepTick" in w:
            w["stepTick"] = strict_jsonb_int(w["stepTick"], field_name="working.stepTick")
        w.setdefault("unknownTopLevel", [])
        out["working"] = w
    if isinstance(out.get("saved"), dict):
        s = dict(out["saved"])
        s.setdefault("unknownTopLevel", [])
        out["saved"] = s
    return normalize_signed_zero(out)


def canonical_pending_payload_to_dict(
    slot: str,
    payload: PendingTrainingPayload | PendingReplayPayload,
) -> dict[str, Any]:
    """Validate slot matches payload subclass and serialize to canonical Python dict."""
    from .sync_state_models import PendingReplayPayload, PendingTrainingPayload

    if slot == "pending_training" and not isinstance(payload, PendingTrainingPayload):
        raise SyncError(
            422,
            "validation_error",
            "slot pending_training requires PendingTrainingPayload",
        )
    if slot == "pending_replay" and not isinstance(payload, PendingReplayPayload):
        raise SyncError(
            422,
            "validation_error",
            "slot pending_replay requires PendingReplayPayload",
        )
    return normalize_signed_zero(payload.model_dump(mode="python"))


def _retype_dict_fields(
    mapping: Any,
    *,
    int_keys: tuple[str, ...] = (),
    float_keys: tuple[str, ...] = (),
    bool_keys: tuple[str, ...] = (),
) -> dict[str, Any]:
    if not isinstance(mapping, dict):
        raise SyncError(500, "internal_error", "pending state JSONB nested entry must be object")
    out = dict(mapping)
    for key in int_keys:
        if key in out and out[key] is not None:
            out[key] = strict_jsonb_int(out[key], field_name=key)
    for key in float_keys:
        if key in out:
            out[key] = strict_jsonb_float(out[key], field_name=key)
    for key in bool_keys:
        if key in out:
            out[key] = strict_jsonb_bool(out[key], field_name=key)
    return out


def _retype_pending_replay_session_key(slot: str, out: dict[str, Any]) -> None:
    if "replaySessionKey" not in out:
        if slot == "pending_replay" and out.get("writerVersion") == 1:
            raise SyncError(
                500, "internal_error", "v1 pending_replay JSONB requires replaySessionKey"
            )
        return
    if slot == "pending_training":
        raise SyncError(
            500,
            "internal_error",
            "pending_training JSONB must not contain replaySessionKey",
        )
    raw_rsk = out["replaySessionKey"]
    if raw_rsk is None:
        out.pop("replaySessionKey", None)
        if out.get("writerVersion") == 1:
            raise SyncError(
                500, "internal_error", "v1 pending_replay JSONB requires replaySessionKey"
            )
        return
    if not isinstance(raw_rsk, str):
        raise SyncError(500, "internal_error", "replaySessionKey JSONB must be strict string")
    check_clean_string(raw_rsk, context="replaySessionKey")
    if len(raw_rsk.strip()) == 0:
        raise SyncError(500, "internal_error", "replaySessionKey JSONB must be non-empty")


def _retype_pending_versioned_fields(slot: str, out: dict[str, Any]) -> None:
    raw_writer_version = out.get("writerVersion")
    if raw_writer_version is None:
        out.pop("writerVersion", None)
    else:
        wv = strict_jsonb_int(raw_writer_version, field_name="writerVersion")
        if wv != 1 or out.get("trainingSetSchemaVersion") != 3:
            raise SyncError(
                500, "internal_error", "invalid versioned pending JSONB writerVersion"
            )
        out["writerVersion"] = wv
    _retype_pending_replay_session_key(slot, out)


def retype_pending_payload_from_jsonb(slot: str, raw: dict[str, Any]) -> dict[str, Any]:
    """Validate PG JSONB pending state without implicit coercion & omit unset v1 keys."""
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "pending state JSONB must be object")
    out = _retype_dict_fields(
        raw,
        int_keys=("trainingSetSchemaVersion", "globalTickIndex", "startedAt", "epochRevision"),
        float_keys=("cashBalance", "accumulatedCapital"),
    )
    if isinstance(out.get("feeSnapshot"), dict):
        out["feeSnapshot"] = _retype_dict_fields(
            out["feeSnapshot"],
            float_keys=("commissionRate",),
            bool_keys=("minCommissionEnabled",),
        )
    if isinstance(out.get("drawdown"), dict):
        out["drawdown"] = _retype_dict_fields(
            out["drawdown"],
            float_keys=("peakCapital", "maxDrawdown"),
        )
    if isinstance(out.get("drawingDefaultStyle"), dict):
        out["drawingDefaultStyle"] = _retype_dict_fields(
            out["drawingDefaultStyle"],
            int_keys=("thickness",),
        )
    if isinstance(out.get("tradeOperations"), list):
        out["tradeOperations"] = [
            _retype_dict_fields(
                op,
                int_keys=("globalTick", "shares", "createdAt"),
                float_keys=("price", "commission", "stampDuty", "totalCost"),
            )
            for op in out["tradeOperations"]
        ]
    _retype_pending_versioned_fields(slot, out)
    return normalize_signed_zero(out)
