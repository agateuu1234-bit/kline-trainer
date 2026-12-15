"""WP-B4 Cross-Device Sync B-Path DTOs, strict raw JSON scanner, and Swift-fidelity validators."""
from __future__ import annotations

import base64
import json
import math
import unicodedata
from typing import Annotated, Any, Literal, Optional, Union

from pydantic import BeforeValidator, Field, ValidationError, model_validator

from .sync_settled_models import (
    INT32_MAX,
    INT64_MAX,
    CanonicalUUID,
    FeeSnapshotPayload,
    FiniteFloat,
    StrictBool,
    StrictInt,
    SyncError,
    SyncSettledBaseModel,
    TradeOpPayload,
    VALID_PERIODS,
    _validate_finite_float,
    _validate_strict_bool,
    _validate_strict_int,
    _validate_training_set_filename,
    canonical_json_bytes_text,
    normalize_signed_zero,
)

INT64_MIN = -(2**63)

VALID_DISPLAY_MODES = ("system", "light", "dark")
VALID_CHART_SKINS = ("normal", "biReport", "grafana", "inkPaper")
VALID_COPY_SANITIZATION_MODES = ("colorsOnly", "neutralTerms")
VALID_PENDING_SLOTS = ("pending_training", "pending_replay")
VALID_B_NAMESPACES = ("settings", "pending_states", "review_archives")

VALID_CANDLE_GLYPH_STYLES = (
    "allSolid",
    "hollowUpSolidDown",
    "allHollow",
    "bodyOnlyNoWick",
    "ohlcBar",
    "heikinAshi",
    "tightWaterfallBlocks",
    "roundedCapsule",
    "dumbbell",
    "ellipseBubble",
    "soft3DCylinder",
    "stepRibbonBlocks",
    "extremeEnvelope",
    "openCloseRibbon",
    "closeLineExtremeDots",
    "ecgPathLine",
    "statisticalErrorBar",
    "horizontalDash",
    "directionalChevron",
)

VALID_SUB_CHART_BAR_STYLES = (
    "classicBars",
    "tightGaplessBars",
    "gaplessStepArea",
    "continuousMountain",
    "symmetricZeroWave",
    "compactHeatmapStrip",
    "lollipopPins",
)

KNOWN_DRAWING_TOOL_TYPES = frozenset(
    {
        "horizontal",
        "trend",
        "channel",
        "rect",
        "polyline",
        "golden",
        "wave",
        "cycle",
        "fib",
        "timeRuler",
        "text",
        "ray",
        "time",
    }
)

MAIN_CHART_STORAGE_REQUIRED_KEYS = frozenset(
    {
        "nakedMode",
        "mainOrder",
        "maLines",
        "emaLines",
        "wmaLines",
        "temaLines",
        "hmaLines",
        "boll",
        "bbi",
        "sar",
        "superTrend",
        "kc",
        "dc",
        "env",
        "vwap",
    }
)


def _check_clean_string(value: str, *, context: str = "string") -> str:
    if "\x00" in value:
        raise SyncError(422, "validation_error", f"NUL U+0000 byte not allowed in {context}")
    for ch in value:
        code = ord(ch)
        if 0xD800 <= code <= 0xDFFF:
            raise SyncError(422, "validation_error", f"lone UTF-16 surrogate not allowed in {context}")
    return value


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    seen_nfc: set[str] = set()
    for raw_key, val in pairs:
        _check_clean_string(raw_key, context="JSON object key")
        nfc = unicodedata.normalize("NFC", raw_key)
        if nfc in seen_nfc:
            raise SyncError(
                422,
                "validation_error",
                f"duplicate JSON object key after Unicode NFC normalization: {raw_key!r}",
            )
        seen_nfc.add(nfc)
        out[raw_key] = val
    return out


def _strict_parse_constant(token: str) -> Any:
    raise SyncError(422, "validation_error", f"non-finite JSON constant not allowed: {token}")


def _strict_parse_float(token: str) -> float:
    try:
        fval = float(token)
    except (OverflowError, ValueError) as exc:
        raise SyncError(422, "validation_error", f"float overflow: {token}") from exc
    if not math.isfinite(fval):
        raise SyncError(422, "validation_error", f"non-finite float literal: {token}")
    return 0.0 if fval == 0.0 else fval


def _strict_parse_int(token: str) -> int:
    try:
        ival = int(token)
    except ValueError as exc:
        raise SyncError(422, "validation_error", f"invalid integer literal: {token}") from exc
    if ival < INT64_MIN or ival > INT64_MAX:
        raise SyncError(422, "validation_error", "integer out of Swift Int64 bounds")
    return ival


def _validate_decoded_strings(value: Any) -> Any:
    if isinstance(value, str):
        return _check_clean_string(value, context="JSON string value")
    if isinstance(value, float):
        if not math.isfinite(value):
            raise SyncError(422, "validation_error", "non-finite float")
        return 0.0 if value == 0.0 else value
    if isinstance(value, int) and not isinstance(value, bool):
        if value < INT64_MIN or value > INT64_MAX:
            raise SyncError(422, "validation_error", "integer out of Swift Int64 bounds")
        return value
    if isinstance(value, list):
        return [_validate_decoded_strings(item) for item in value]
    if isinstance(value, dict):
        for k, v in value.items():
            _check_clean_string(k, context="JSON object key")
            value[k] = _validate_decoded_strings(v)
        return value
    return value


def _build_strict_decoder() -> json.JSONDecoder:
    return json.JSONDecoder(
        object_pairs_hook=_strict_object_pairs_hook,
        parse_constant=_strict_parse_constant,
        parse_float=_strict_parse_float,
        parse_int=_strict_parse_int,
        strict=True,
    )


def strict_json_loads(raw_bytes: bytes) -> Any:
    """Decode strict UTF-8 JSON enforcing Swift Int64 bounds, finite floats,
    no U+0000, no lone UTF-16 surrogates, and no NFC-normalized duplicate keys.
    """
    if not isinstance(raw_bytes, (bytes, bytearray)):
        raise SyncError(422, "validation_error", "expected raw bytes")
    try:
        text = bytes(raw_bytes).decode("utf-8", errors="strict")
    except UnicodeDecodeError as exc:
        raise SyncError(422, "validation_error", "invalid UTF-8 JSON body") from exc
    _check_clean_string(text, context="raw JSON text")
    try:
        parsed = _build_strict_decoder().decode(text)
    except SyncError:
        raise
    except (json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise SyncError(422, "validation_error", f"invalid JSON: {exc}") from exc
    return _validate_decoded_strings(parsed)


def _validate_strict_json_object_raw(raw: str, *, field_name: str) -> str:
    if not isinstance(raw, str):
        raise ValueError(f"{field_name} must be a JSON string")
    parsed = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(parsed, dict):
        raise SyncError(422, "validation_error", f"{field_name} must decode to a JSON object")
    return raw


def _validate_strict_int64(value: Any) -> int:
    ival = _validate_strict_int(value)
    if ival < INT64_MIN or ival > INT64_MAX:
        raise ValueError("integer out of Swift Int64 bounds")
    return ival


StrictInt64 = Annotated[int, BeforeValidator(_validate_strict_int64)]


def _validate_base64_nonempty(value: Any) -> str:
    if not isinstance(value, str) or len(value) == 0:
        raise ValueError("positionData must be a non-empty base64 string")
    if value.strip() != value:
        raise ValueError("positionData must not contain surrounding whitespace")
    try:
        ascii_bytes = value.encode("ascii")
        base64.b64decode(ascii_bytes, validate=True)
    except (UnicodeEncodeError, ValueError) as exc:
        raise ValueError("positionData must be valid padded base64") from exc
    return value


StrictBase64 = Annotated[str, BeforeValidator(_validate_base64_nonempty)]

PeriodLiteral = Literal["monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m"]


def _validate_drawing_anchor_dict(anchor: Any) -> None:
    if not isinstance(anchor, dict):
        raise SyncError(422, "validation_error", "drawing anchor must be an object")
    period = anchor.get("period")
    if not isinstance(period, str) or (period != "" and period not in VALID_PERIODS):
        raise SyncError(422, "validation_error", "drawing anchor.period must be empty or a valid Period")
    if "candleIndex" not in anchor:
        raise SyncError(422, "validation_error", "drawing anchor missing candleIndex")
    ci = anchor["candleIndex"]
    if isinstance(ci, bool) or not isinstance(ci, int) or ci < INT64_MIN or ci > INT64_MAX:
        raise SyncError(422, "validation_error", "drawing anchor.candleIndex must be Int64")
    if "price" not in anchor:
        raise SyncError(422, "validation_error", "drawing anchor missing price")
    price = anchor["price"]
    if isinstance(price, bool) or not isinstance(price, (int, float)) or not math.isfinite(float(price)):
        raise SyncError(422, "validation_error", "drawing anchor.price must be a finite number")


def _validate_known_drawing_object(elem: dict[str, Any]) -> None:
    if "anchors" not in elem or not isinstance(elem["anchors"], list):
        raise SyncError(422, "validation_error", "known drawing requires anchors array")
    for anchor in elem["anchors"]:
        _validate_drawing_anchor_dict(anchor)
    if "isExtended" not in elem or not isinstance(elem["isExtended"], bool):
        raise SyncError(422, "validation_error", "known drawing requires strict boolean isExtended")
    if "panelPosition" not in elem:
        raise SyncError(422, "validation_error", "known drawing requires panelPosition")
    pp = elem["panelPosition"]
    if isinstance(pp, bool) or not isinstance(pp, int) or pp < INT64_MIN or pp > INT64_MAX:
        raise SyncError(422, "validation_error", "known drawing panelPosition must be Int64")

    for opt_str in (
        "id",
        "period",
        "lineSubType",
        "lineStyle",
        "colorToken",
        "labelMode",
        "textColorToken",
        "textForm",
        "text",
    ):
        if opt_str in elem and elem[opt_str] is not None and not isinstance(elem[opt_str], str):
            raise SyncError(422, "validation_error", f"known drawing.{opt_str} must be string or null")
    if "period" in elem and elem["period"] is not None:
        if elem["period"] != "" and elem["period"] not in VALID_PERIODS:
            raise SyncError(422, "validation_error", "known drawing.period must be empty or valid Period")

    for opt_int in ("thickness", "fontSize", "revealTick"):
        if opt_int in elem and elem[opt_int] is not None:
            v = elem[opt_int]
            if isinstance(v, bool) or not isinstance(v, int) or v < INT64_MIN or v > INT64_MAX:
                raise SyncError(422, "validation_error", f"known drawing.{opt_int} must be Int64 or null")

    if "locked" in elem and elem["locked"] is not None and not isinstance(elem["locked"], bool):
        raise SyncError(422, "validation_error", "known drawing.locked must be boolean or null")

    if "tailAnchor" in elem and elem["tailAnchor"] is not None:
        _validate_drawing_anchor_dict(elem["tailAnchor"])


def _validate_lossy_drawing_array_raw(raw: str) -> str:
    """Validate Swift LossyDrawingArray JSON bytes strictly while preserving element fragments verbatim."""
    if not isinstance(raw, str):
        raise SyncError(422, "validation_error", "lossyRaw must be a JSON string")
    _check_clean_string(raw, context="lossyRaw")
    stripped = raw.strip()
    if not stripped.startswith("[") or not stripped.endswith("]"):
        raise SyncError(422, "validation_error", "lossyRaw must be a JSON array")

    decoder = _build_strict_decoder()
    n = len(stripped)
    idx = 1
    while idx < n and stripped[idx] in " \t\r\n":
        idx += 1

    slices: list[str] = []
    if idx < n and stripped[idx] == "]":
        idx += 1
        while idx < n and stripped[idx] in " \t\r\n":
            idx += 1
        if idx != n:
            raise SyncError(422, "validation_error", "trailing data in lossyRaw")
        return "[]"

    while idx < n:
        while idx < n and stripped[idx] in " \t\r\n":
            idx += 1
        start = idx
        try:
            elem, end_idx = decoder.raw_decode(stripped, idx)
        except SyncError:
            raise
        except (json.JSONDecodeError, ValueError, RecursionError) as exc:
            raise SyncError(422, "validation_error", f"invalid JSON element in lossyRaw: {exc}") from exc

        _validate_decoded_strings(elem)
        if not isinstance(elem, dict):
            raise SyncError(422, "validation_error", "lossyRaw elements must be JSON objects")
        tool_type = elem.get("toolType")
        if not isinstance(tool_type, str) or len(tool_type) == 0:
            raise SyncError(422, "validation_error", "every drawing object must carry non-empty string toolType")
        if tool_type in KNOWN_DRAWING_TOOL_TYPES:
            _validate_known_drawing_object(elem)

        slices.append(stripped[start:end_idx])
        idx = end_idx
        while idx < n and stripped[idx] in " \t\r\n":
            idx += 1
        if idx >= n:
            raise SyncError(422, "validation_error", "unterminated lossyRaw array")
        if stripped[idx] == ",":
            idx += 1
            continue
        if stripped[idx] == "]":
            idx += 1
            break
        raise SyncError(422, "validation_error", "expected ',' or ']' in lossyRaw")

    while idx < n and stripped[idx] in " \t\r\n":
        idx += 1
    if idx != n:
        raise SyncError(422, "validation_error", "trailing data after lossyRaw array")
    return f"[{','.join(slices)}]"


# ---- Nested Typed Config Validators (Tier A -> canonical UTF-8 strings) ----


def _require_bool(d: dict[str, Any], key: str, *, context: str) -> bool:
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    v = d[key]
    if not isinstance(v, bool):
        raise SyncError(422, "validation_error", f"{context}.{key} must be bool")
    return v


def _require_int64_range(d: dict[str, Any], key: str, *, min_val: int, max_val: int, context: str) -> int:
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    v = d[key]
    if isinstance(v, bool) or not isinstance(v, int) or v < min_val or v > max_val:
        raise SyncError(422, "validation_error", f"{context}.{key} must be int in [{min_val}, {max_val}]")
    return v


def _require_finite_float_gt(d: dict[str, Any], key: str, *, min_exclusive: float | None = None, context: str) -> float:
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    try:
        fval = _validate_finite_float(d[key])
    except ValueError as exc:
        raise SyncError(422, "validation_error", f"{context}.{key}: {exc}") from exc
    if min_exclusive is not None and not (fval > min_exclusive):
        raise SyncError(422, "validation_error", f"{context}.{key} must be > {min_exclusive}")
    return fval


def _require_nonempty_str(d: dict[str, Any], key: str, *, context: str) -> str:
    if key not in d or not isinstance(d[key], str) or len(d[key]) == 0:
        raise SyncError(422, "validation_error", f"{context}.{key} must be non-empty string")
    return d[key]


def _validate_and_canonicalize_drawing_global_defaults_raw(raw: str) -> str:
    obj = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", "drawingGlobalDefaultsRaw must decode to JSON object")
    required = {
        "version",
        "snapEnabled",
        "snapTargets",
        "loupeMagnification",
        "continuousDrawingEnabled",
        "geometricStyles",
        "textStyle",
    }
    if set(obj.keys()) != required:
        raise SyncError(422, "validation_error", "drawingGlobalDefaultsRaw keys mismatch")

    _require_int64_range(obj, "version", min_val=1, max_val=INT64_MAX, context="drawingGlobalDefaults")
    _require_bool(obj, "snapEnabled", context="drawingGlobalDefaults")
    _require_bool(obj, "continuousDrawingEnabled", context="drawingGlobalDefaults")
    _require_finite_float_gt(obj, "loupeMagnification", min_exclusive=0.0, context="drawingGlobalDefaults")

    snap = obj["snapTargets"]
    if not isinstance(snap, dict) or set(snap.keys()) != {"high", "low", "open", "close"}:
        raise SyncError(422, "validation_error", "drawingGlobalDefaults.snapTargets invalid")
    for k in ("high", "low", "open", "close"):
        _require_bool(snap, k, context="drawingGlobalDefaults.snapTargets")

    geo = obj["geometricStyles"]
    if not isinstance(geo, dict):
        raise SyncError(422, "validation_error", "drawingGlobalDefaults.geometricStyles must be object")
    for tool_key, style in geo.items():
        if not isinstance(tool_key, str) or not tool_key or not isinstance(style, dict):
            raise SyncError(422, "validation_error", "drawingGlobalDefaults.geometricStyles entry invalid")
        if set(style.keys()) != {"lineSubType", "lineStyle", "thickness", "colorToken", "labelMode"}:
            raise SyncError(422, "validation_error", f"geometricStyles[{tool_key!r}] keys invalid")
        for sk in ("lineSubType", "lineStyle", "colorToken", "labelMode"):
            _require_nonempty_str(style, sk, context=f"geometricStyles[{tool_key!r}]")
        _require_int64_range(style, "thickness", min_val=1, max_val=5, context=f"geometricStyles[{tool_key!r}]")

    text_style = obj["textStyle"]
    if not isinstance(text_style, dict) or set(text_style.keys()) != {"fontSize", "textColorToken", "textForm"}:
        raise SyncError(422, "validation_error", "drawingGlobalDefaults.textStyle invalid")
    _require_int64_range(text_style, "fontSize", min_val=1, max_val=INT64_MAX, context="textStyle")
    _require_nonempty_str(text_style, "textColorToken", context="textStyle")
    _require_nonempty_str(text_style, "textForm", context="textStyle")

    text, _ = canonical_json_bytes_text(normalize_signed_zero(obj))
    return text


def _validate_and_canonicalize_chart_indicator_config_raw(raw: str) -> str:
    obj = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", "chartIndicatorConfigRaw must decode to JSON object")
    allowed_root = {"main", "subChartSlots", "subChart1", "subChart2", "subChartParams"}
    required_root = {"main", "subChartSlots", "subChartParams"}
    keys = set(obj.keys())
    if not required_root <= keys or not keys <= allowed_root:
        raise SyncError(422, "validation_error", "chartIndicatorConfigRaw keys invalid")

    main = obj["main"]
    if not isinstance(main, dict) or "selectedType" in main or set(main.keys()) != MAIN_CHART_STORAGE_REQUIRED_KEYS:
        raise SyncError(422, "validation_error", "chartIndicatorConfig.main must match MainChartIndicatorStorage")
    _require_bool(main, "nakedMode", context="chartIndicatorConfig.main")
    main_order = main["mainOrder"]
    if not isinstance(main_order, list) or not all(isinstance(x, str) and x for x in main_order):
        raise SyncError(422, "validation_error", "chartIndicatorConfig.main.mainOrder invalid")
    for list_key in ("maLines", "emaLines", "wmaLines", "temaLines", "hmaLines"):
        if not isinstance(main[list_key], list) or not all(isinstance(item, dict) for item in main[list_key]):
            raise SyncError(422, "validation_error", f"chartIndicatorConfig.main.{list_key} must be array of objects")
    for obj_key in ("boll", "bbi", "sar", "superTrend", "kc", "dc", "env", "vwap"):
        if not isinstance(main[obj_key], dict):
            raise SyncError(422, "validation_error", f"chartIndicatorConfig.main.{obj_key} must be object")

    slots = obj["subChartSlots"]
    if not isinstance(slots, list) or len(slots) != 4:
        raise SyncError(422, "validation_error", "chartIndicatorConfig.subChartSlots must contain 4 slots")
    normalized_slots: list[dict[str, list[str]]] = []
    for idx, slot_obj in enumerate(slots):
        if not isinstance(slot_obj, dict) or set(slot_obj.keys()) != {"items"}:
            raise SyncError(422, "validation_error", f"chartIndicatorConfig.subChartSlots[{idx}] invalid")
        items = slot_obj["items"]
        if not isinstance(items, list) or not all(isinstance(it, str) and it and it != "none" for it in items):
            raise SyncError(422, "validation_error", f"chartIndicatorConfig.subChartSlots[{idx}].items invalid")
        normalized_slots.append({"items": items})

    expected_s1 = normalized_slots[0]["items"][0] if normalized_slots[0]["items"] else "none"
    expected_s2 = normalized_slots[1]["items"][0] if normalized_slots[1]["items"] else "none"
    if "subChart1" in obj and obj["subChart1"] != expected_s1:
        raise SyncError(422, "validation_error", "chartIndicatorConfig.subChart1 mismatches subChartSlots[0]")
    if "subChart2" in obj and obj["subChart2"] != expected_s2:
        raise SyncError(422, "validation_error", "chartIndicatorConfig.subChart2 mismatches subChartSlots[1]")

    sub_params = obj["subChartParams"]
    if not isinstance(sub_params, dict) or len(sub_params) == 0:
        raise SyncError(422, "validation_error", "chartIndicatorConfig.subChartParams must be non-empty object")
    for pk, pv in sub_params.items():
        if not isinstance(pk, str) or not pk or not isinstance(pv, dict):
            raise SyncError(422, "validation_error", f"chartIndicatorConfig.subChartParams[{pk!r}] must be object")

    canonical_obj = {
        "main": main,
        "subChartSlots": normalized_slots,
        "subChart1": expected_s1,
        "subChart2": expected_s2,
        "subChartParams": sub_params,
    }
    text, _ = canonical_json_bytes_text(normalize_signed_zero(canonical_obj))
    return text


def _validate_and_canonicalize_period_pane_config_raw(raw: str) -> str:
    obj = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", "periodPaneConfigRaw must decode to JSON object")
    required = {
        "schemaVersion",
        "enabledOrder",
        "defaultPaneMode",
        "defaultDualPair",
        "defaultSinglePeriod",
    }
    if set(obj.keys()) != required:
        raise SyncError(422, "validation_error", "periodPaneConfigRaw keys mismatch")

    _require_int64_range(obj, "schemaVersion", min_val=1, max_val=INT64_MAX, context="periodPaneConfig")
    enabled_order = obj["enabledOrder"]
    if (
        not isinstance(enabled_order, list)
        or len(enabled_order) < 2
        or not all(isinstance(p, str) and p in VALID_PERIODS for p in enabled_order)
    ):
        raise SyncError(422, "validation_error", "periodPaneConfig.enabledOrder invalid")
    if obj["defaultPaneMode"] not in ("dual", "single"):
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultPaneMode must be dual or single")
    dual = obj["defaultDualPair"]
    if not isinstance(dual, dict) or set(dual.keys()) != {"upper", "lower"}:
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultDualPair invalid")
    if dual["upper"] not in VALID_PERIODS or dual["lower"] not in VALID_PERIODS:
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultDualPair periods invalid")
    if not isinstance(obj["defaultSinglePeriod"], str) or obj["defaultSinglePeriod"] not in VALID_PERIODS:
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultSinglePeriod invalid")

    text, _ = canonical_json_bytes_text(normalize_signed_zero(obj))
    return text


def _validate_and_canonicalize_period_pane_state_raw(raw: str) -> str:
    obj = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", "periodPaneStateRaw must decode to JSON object")
    required = {"periodOrder", "paneMode", "activePanel", "singlePaneReturnSide"}
    if set(obj.keys()) != required:
        raise SyncError(422, "validation_error", "periodPaneStateRaw requires all 4 SessionPeriodPaneState fields")
    order = obj["periodOrder"]
    if (
        not isinstance(order, list)
        or len(order) == 0
        or not all(isinstance(p, str) and p in VALID_PERIODS for p in order)
    ):
        raise SyncError(422, "validation_error", "periodPaneState.periodOrder invalid")
    mode = obj["paneMode"]
    if not isinstance(mode, dict) or "kind" not in mode:
        raise SyncError(422, "validation_error", "periodPaneState.paneMode invalid")
    if mode["kind"] == "dual":
        if set(mode.keys()) != {"kind"}:
            raise SyncError(422, "validation_error", "periodPaneState.paneMode dual has unexpected keys")
    elif mode["kind"] == "single":
        if set(mode.keys()) != {"kind", "panel"} or mode.get("panel") not in ("upper", "lower"):
            raise SyncError(422, "validation_error", "periodPaneState.paneMode single requires panel upper|lower")
    else:
        raise SyncError(422, "validation_error", "periodPaneState.paneMode.kind must be dual or single")
    if obj["activePanel"] not in ("upper", "lower"):
        raise SyncError(422, "validation_error", "periodPaneState.activePanel must be upper or lower")
    if obj["singlePaneReturnSide"] not in ("upper", "lower"):
        raise SyncError(422, "validation_error", "periodPaneState.singlePaneReturnSide must be upper or lower")

    text, _ = canonical_json_bytes_text(normalize_signed_zero(obj))
    return text


# ---- Top-Level Resource Payloads ----


class SettingsPayload(SyncSettledBaseModel):
    commissionRate: FiniteFloat = Field(ge=0.0)
    minCommissionEnabled: StrictBool
    displayMode: Literal["system", "light", "dark"]
    initialCapital: FiniteFloat = Field(ge=10_000.0, le=100_000_000.0)
    candleGlyphStyle: Literal[
        "allSolid",
        "hollowUpSolidDown",
        "allHollow",
        "bodyOnlyNoWick",
        "ohlcBar",
        "heikinAshi",
        "tightWaterfallBlocks",
        "roundedCapsule",
        "dumbbell",
        "ellipseBubble",
        "soft3DCylinder",
        "stepRibbonBlocks",
        "extremeEnvelope",
        "openCloseRibbon",
        "closeLineExtremeDots",
        "ecgPathLine",
        "statisticalErrorBar",
        "horizontalDash",
        "directionalChevron",
    ]
    subChartBarStyle: Literal[
        "classicBars",
        "tightGaplessBars",
        "gaplessStepArea",
        "continuousMountain",
        "symmetricZeroWave",
        "compactHeatmapStrip",
        "lollipopPins",
    ]
    chartSkin: Literal["normal", "biReport", "grafana", "inkPaper"]
    copySanitizationMode: Literal["colorsOnly", "neutralTerms"]
    drawingGlobalDefaultsRaw: str
    chartIndicatorConfigRaw: str
    periodPaneConfigRaw: str
    unknownFieldsRaw: Optional[str] = None

    @model_validator(mode="after")
    def _validate_settings_raws(self) -> SettingsPayload:
        self.drawingGlobalDefaultsRaw = _validate_and_canonicalize_drawing_global_defaults_raw(
            self.drawingGlobalDefaultsRaw
        )
        self.chartIndicatorConfigRaw = _validate_and_canonicalize_chart_indicator_config_raw(
            self.chartIndicatorConfigRaw
        )
        self.periodPaneConfigRaw = _validate_and_canonicalize_period_pane_config_raw(
            self.periodPaneConfigRaw
        )
        if self.unknownFieldsRaw is not None:
            self.unknownFieldsRaw = _validate_strict_json_object_raw(
                self.unknownFieldsRaw, field_name="unknownFieldsRaw"
            )
        return self


class UnknownTopLevelEntry(SyncSettledBaseModel):
    key: str
    rawValue: str

    @model_validator(mode="after")
    def _validate_entry(self) -> UnknownTopLevelEntry:
        _check_clean_string(self.key, context="unknownTopLevel.key")
        _check_clean_string(self.rawValue, context="unknownTopLevel.rawValue")
        try:
            decoded_key = strict_json_loads(f'"{self.key}"'.encode("utf-8"))
        except SyncError as exc:
            raise SyncError(422, "validation_error", f"invalid escaped unknownTopLevel.key: {exc.message}") from exc
        if not isinstance(decoded_key, str):
            raise SyncError(422, "validation_error", "unknownTopLevel.key must decode to string")
        # Validate rawValue as a complete strict JSON value while preserving verbatim text
        strict_json_loads(self.rawValue.encode("utf-8"))
        return self


def _validate_unknown_top_level_list(entries: list[UnknownTopLevelEntry]) -> list[UnknownTopLevelEntry]:
    seen_nfc: set[str] = set()
    for entry in entries:
        decoded_key = strict_json_loads(f'"{entry.key}"'.encode("utf-8"))
        nfc = unicodedata.normalize("NFC", decoded_key)
        if nfc in ("drawings", "hiddenIds"):
            raise SyncError(422, "validation_error", f"unknownTopLevel key cannot collide with reserved key {nfc!r}")
        if nfc in seen_nfc:
            raise SyncError(
                422,
                "validation_error",
                f"duplicate unknownTopLevel key after NFC normalization: {decoded_key!r}",
            )
        seen_nfc.add(nfc)
    return entries


class WorkingDrawingContainer(SyncSettledBaseModel):
    stepTick: StrictInt64 = Field(ge=0)
    lossyRaw: str
    hiddenIds: list[str]
    unknownTopLevel: list[UnknownTopLevelEntry] = Field(default_factory=list)

    @model_validator(mode="after")
    def _validate_container(self) -> WorkingDrawingContainer:
        self.lossyRaw = _validate_lossy_drawing_array_raw(self.lossyRaw)
        for hid in self.hiddenIds:
            _check_clean_string(hid, context="hiddenIds[]")
        _validate_unknown_top_level_list(self.unknownTopLevel)
        return self


class SavedDrawingContainer(SyncSettledBaseModel):
    lossyRaw: str
    hiddenIds: list[str]
    unknownTopLevel: list[UnknownTopLevelEntry] = Field(default_factory=list)

    @model_validator(mode="after")
    def _validate_container(self) -> SavedDrawingContainer:
        self.lossyRaw = _validate_lossy_drawing_array_raw(self.lossyRaw)
        for hid in self.hiddenIds:
            _check_clean_string(hid, context="hiddenIds[]")
        _validate_unknown_top_level_list(self.unknownTopLevel)
        return self


class ReviewArchivePayload(SyncSettledBaseModel):
    working: Optional[WorkingDrawingContainer] = None
    saved: Optional[SavedDrawingContainer] = None
    reviewStateRaw: Optional[str] = None

    @model_validator(mode="after")
    def _validate_archive(self) -> ReviewArchivePayload:
        if self.working is None and self.saved is None:
            raise SyncError(422, "validation_error", "review archive payload must include working and/or saved")
        if self.reviewStateRaw is not None:
            self.reviewStateRaw = _validate_strict_json_object_raw(
                self.reviewStateRaw, field_name="reviewStateRaw"
            )
        return self


class DrawdownPayload(SyncSettledBaseModel):
    peakCapital: FiniteFloat = Field(ge=0.0)
    maxDrawdown: FiniteFloat = Field(ge=0.0)


class DrawingDefaultStylePayload(SyncSettledBaseModel):
    lineSubType: Literal["straight", "ray", "segment"]
    lineStyle: Literal["solid", "dash1", "dash2", "dash3", "dash4"]
    thickness: StrictInt = Field(ge=1, le=5)
    colorToken: Literal["red", "orange", "yellow", "green", "cyan", "blue", "purple", "black", "white"]
    labelMode: Literal["hidden", "show", "left", "right"]


class _PendingBasePayload(SyncSettledBaseModel):
    trainingSetFilename: str
    trainingSetSchemaVersion: StrictInt = Field(ge=1, le=INT32_MAX)
    globalTickIndex: StrictInt64 = Field(ge=0)
    upperPeriod: PeriodLiteral
    lowerPeriod: PeriodLiteral
    positionData: StrictBase64
    cashBalance: FiniteFloat = Field(ge=0.0)
    feeSnapshot: FeeSnapshotPayload
    tradeOperations: list[TradeOpPayload]
    lossyRaw: str
    startedAt: StrictInt64 = Field(ge=0)
    accumulatedCapital: FiniteFloat = Field(gt=0.0)
    drawdown: DrawdownPayload
    drawingDefaultStyle: Optional[DrawingDefaultStylePayload] = None
    periodPaneStateRaw: Optional[str] = None
    unknownFieldsRaw: Optional[str] = None

    @model_validator(mode="after")
    def _validate_shared_pending(self) -> _PendingBasePayload:
        self.trainingSetFilename = _validate_training_set_filename(self.trainingSetFilename)
        self.lossyRaw = _validate_lossy_drawing_array_raw(self.lossyRaw)
        if self.periodPaneStateRaw is not None:
            self.periodPaneStateRaw = _validate_and_canonicalize_period_pane_state_raw(self.periodPaneStateRaw)
        if self.unknownFieldsRaw is not None:
            self.unknownFieldsRaw = _validate_strict_json_object_raw(
                self.unknownFieldsRaw, field_name="unknownFieldsRaw"
            )
        return self


class PendingTrainingPayload(_PendingBasePayload):
    sessionKey: str
    epochClientId: Optional[CanonicalUUID] = None
    epochRevision: Optional[StrictInt] = Field(default=None, ge=1, le=INT32_MAX)

    @model_validator(mode="after")
    def _validate_training_specific(self) -> PendingTrainingPayload:
        _check_clean_string(self.sessionKey, context="sessionKey")
        if len(self.sessionKey.strip()) == 0:
            raise SyncError(422, "validation_error", "sessionKey must be non-empty")
        if (self.epochClientId is None) != (self.epochRevision is None):
            raise SyncError(
                422,
                "validation_error",
                "epochClientId and epochRevision must both be present or both be null",
            )
        return self


class PendingReplayPayload(_PendingBasePayload):
    recordClientId: CanonicalUUID


PendingStatePayload = Union[PendingTrainingPayload, PendingReplayPayload]


# ---- PUT Requests, Item Snapshots & Responses ----


class SettingsPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: SettingsPayload


class ReviewArchivePutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: Optional[ReviewArchivePayload] = None


class PendingTrainingPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: Optional[PendingTrainingPayload] = None


class PendingReplayPutRequest(SyncSettledBaseModel):
    expectedVersion: StrictInt64 = Field(ge=0)
    payload: Optional[PendingReplayPayload] = None


PendingStatePutRequest = Union[PendingTrainingPutRequest, PendingReplayPutRequest]


class SyncSettingsItem(SyncSettledBaseModel):
    version: int
    stateSeq: int
    updatedAt: str
    payload: dict[str, Any]


class SyncReviewArchiveItem(SyncSettledBaseModel):
    archiveId: str
    version: int
    stateSeq: int
    deletedAt: Optional[str]
    updatedAt: str
    payload: Optional[dict[str, Any]]


class SyncPendingStateItem(SyncSettledBaseModel):
    slot: Literal["pending_training", "pending_replay"]
    version: int
    stateSeq: int
    trainingSetFilename: Optional[str]
    trainingSetSchemaVersion: Optional[int]
    updatedAt: str
    payload: Optional[dict[str, Any]]


class SettingsPutResponse(SyncSettledBaseModel):
    version: int
    stateSeq: int
    updatedAt: str
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: dict[str, Any]


class ReviewArchivePutResponse(SyncSettledBaseModel):
    archiveId: str
    version: int
    stateSeq: Optional[int]
    deletedAt: Optional[str]
    updatedAt: Optional[str]
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: Optional[dict[str, Any]]


class PendingStatePutResponse(SyncSettledBaseModel):
    slot: Literal["pending_training", "pending_replay"]
    version: int
    stateSeq: Optional[int]
    trainingSetFilename: Optional[str]
    trainingSetSchemaVersion: Optional[int]
    updatedAt: Optional[str]
    changed: bool
    settledSeqWatermark: int
    stateSeqWatermark: int
    payload: Optional[dict[str, Any]]


class PullStateResponse(SyncSettledBaseModel):
    settings: Optional[SyncSettingsItem]
    pendingStates: list[SyncPendingStateItem]
    reviewArchives: list[SyncReviewArchiveItem]
    hasMore: bool
    nextCursor: Optional[str]
    latestStateSeq: int
    settledSeqWatermark: int
    snapshotMaxStateSeq: int
    commitStateSeq: Optional[int]


# ---- Parsers ----


def parse_settings_put_request(raw_bytes: bytes) -> SettingsPutRequest:
    raw = strict_json_loads(raw_bytes)
    if not isinstance(raw, dict):
        raise SyncError(422, "validation_error", "request body must be JSON object")
    try:
        return SettingsPutRequest.model_validate(raw)
    except SyncError:
        raise
    except ValidationError as exc:
        raise SyncError(422, "validation_error", f"invalid settings PUT body: {exc}") from exc


def parse_review_archive_put_request(raw_bytes: bytes) -> ReviewArchivePutRequest:
    raw = strict_json_loads(raw_bytes)
    if not isinstance(raw, dict):
        raise SyncError(422, "validation_error", "request body must be JSON object")
    try:
        return ReviewArchivePutRequest.model_validate(raw)
    except SyncError:
        raise
    except ValidationError as exc:
        raise SyncError(422, "validation_error", f"invalid review archive PUT body: {exc}") from exc


def parse_pending_put_request(slot: str, raw_bytes: bytes) -> PendingTrainingPutRequest | PendingReplayPutRequest:
    if slot not in VALID_PENDING_SLOTS:
        raise SyncError(422, "validation_error", f"invalid pending slot: {slot!r}")
    raw = strict_json_loads(raw_bytes)
    if not isinstance(raw, dict):
        raise SyncError(422, "validation_error", "request body must be JSON object")
    model_cls = PendingTrainingPutRequest if slot == "pending_training" else PendingReplayPutRequest
    try:
        return model_cls.model_validate(raw)
    except SyncError:
        raise
    except ValidationError as exc:
        raise SyncError(422, "validation_error", f"invalid {slot} PUT body: {exc}") from exc


# ---- Canonical Dict Serialization & Matching PG JSONB Retypers ----


def canonical_settings_payload_to_dict(payload: SettingsPayload) -> dict[str, Any]:
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_settings_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "settings JSONB must be object")
    out = dict(raw)
    for fkey in ("commissionRate", "initialCapital"):
        if fkey in out:
            out[fkey] = _validate_finite_float(out[fkey])
    if "minCommissionEnabled" in out:
        out["minCommissionEnabled"] = bool(out["minCommissionEnabled"])
    return normalize_signed_zero(out)


def canonical_review_archive_payload_to_dict(payload: ReviewArchivePayload) -> dict[str, Any]:
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_review_archive_payload_from_jsonb(raw: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "review archive JSONB must be object")
    out = dict(raw)
    if isinstance(out.get("working"), dict):
        w = dict(out["working"])
        if "stepTick" in w:
            w["stepTick"] = int(w["stepTick"])
        w.setdefault("unknownTopLevel", [])
        out["working"] = w
    if isinstance(out.get("saved"), dict):
        s = dict(out["saved"])
        s.setdefault("unknownTopLevel", [])
        out["saved"] = s
    return normalize_signed_zero(out)


def canonical_pending_payload_to_dict(slot: str, payload: PendingTrainingPayload | PendingReplayPayload) -> dict[str, Any]:
    if slot == "pending_training" and not isinstance(payload, PendingTrainingPayload):
        raise SyncError(422, "validation_error", "slot pending_training requires PendingTrainingPayload")
    if slot == "pending_replay" and not isinstance(payload, PendingReplayPayload):
        raise SyncError(422, "validation_error", "slot pending_replay requires PendingReplayPayload")
    return normalize_signed_zero(payload.model_dump(mode="python"))


def retype_pending_payload_from_jsonb(slot: str, raw: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise SyncError(500, "internal_error", "pending state JSONB must be object")
    out = dict(raw)
    for ikey in ("trainingSetSchemaVersion", "globalTickIndex", "startedAt", "epochRevision"):
        if ikey in out and out[ikey] is not None:
            out[ikey] = int(out[ikey])
    for fkey in ("cashBalance", "accumulatedCapital"):
        if fkey in out:
            out[fkey] = _validate_finite_float(out[fkey])
    if isinstance(out.get("feeSnapshot"), dict):
        fs = dict(out["feeSnapshot"])
        if "commissionRate" in fs:
            fs["commissionRate"] = _validate_finite_float(fs["commissionRate"])
        if "minCommissionEnabled" in fs:
            fs["minCommissionEnabled"] = bool(fs["minCommissionEnabled"])
        out["feeSnapshot"] = fs
    if isinstance(out.get("drawdown"), dict):
        dd = dict(out["drawdown"])
        for dk in ("peakCapital", "maxDrawdown"):
            if dk in dd:
                dd[dk] = _validate_finite_float(dd[dk])
        out["drawdown"] = dd
    if isinstance(out.get("drawingDefaultStyle"), dict):
        ds = dict(out["drawingDefaultStyle"])
        if "thickness" in ds:
            ds["thickness"] = int(ds["thickness"])
        out["drawingDefaultStyle"] = ds
    if isinstance(out.get("tradeOperations"), list):
        retyped_ops = []
        for op in out["tradeOperations"]:
            o = dict(op)
            for oik in ("globalTick", "shares", "createdAt"):
                if oik in o:
                    o[oik] = int(o[oik])
            for ofk in ("price", "commission", "stampDuty", "totalCost"):
                if ofk in o:
                    o[ofk] = _validate_finite_float(o[ofk])
            retyped_ops.append(o)
        out["tradeOperations"] = retyped_ops
    return normalize_signed_zero(out)
