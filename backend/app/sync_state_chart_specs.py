"""B-path nested chart/indicator/period/drawing-default JSON validators & canonicalizers."""
from __future__ import annotations

from typing import Any

from .sync_settled_models import (
    INT64_MAX,
    SyncError,
    VALID_PERIODS,
    canonical_json_bytes_text,
    normalize_signed_zero,
)
from .sync_state_chart_constants import (
    MAIN_CHART_STORAGE_REQUIRED_KEYS,
    MAIN_OVERLAY_FIELD_SPECS,
    SUB_PARAM_FIELD_SPECS,
    VALID_INDICATOR_DASH_STYLES,
    VALID_MAIN_INDICATORS,
    VALID_SUB_CHART_INDICATORS,
    VALID_VWAP_MODES,
)
from .sync_state_validators import (
    INT64_MIN,
    require_bool,
    require_finite_float_gt,
    require_int64_range,
    require_nonempty_str,
    strict_json_loads,
)


def _decode_json_object_raw(raw: str, *, field_name: str) -> dict[str, Any]:
    obj = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", f"{field_name} must decode to JSON object")
    return obj


def _canonical_json_text(obj: dict[str, Any]) -> str:
    text, _ = canonical_json_bytes_text(normalize_signed_zero(obj))
    return text


def _validate_snap_targets(snap: Any) -> None:
    if not isinstance(snap, dict) or set(snap.keys()) != {"high", "low", "open", "close"}:
        raise SyncError(422, "validation_error", "drawingGlobalDefaults.snapTargets invalid")
    for k in ("high", "low", "open", "close"):
        require_bool(snap, k, context="drawingGlobalDefaults.snapTargets")


def _validate_geometric_styles(geo: Any) -> None:
    if not isinstance(geo, dict):
        raise SyncError(
            422,
            "validation_error",
            "drawingGlobalDefaults.geometricStyles must be object",
        )
    expected_keys = {"lineSubType", "lineStyle", "thickness", "colorToken", "labelMode"}
    for tool_key, style in geo.items():
        if not isinstance(tool_key, str) or not tool_key or not isinstance(style, dict):
            raise SyncError(
                422,
                "validation_error",
                "drawingGlobalDefaults.geometricStyles entry invalid",
            )
        if set(style.keys()) != expected_keys:
            raise SyncError(422, "validation_error", f"geometricStyles[{tool_key!r}] keys invalid")
        for sk in ("lineSubType", "lineStyle", "colorToken", "labelMode"):
            require_nonempty_str(style, sk, context=f"geometricStyles[{tool_key!r}]")
        require_int64_range(
            style,
            "thickness",
            min_val=1,
            max_val=5,
            context=f"geometricStyles[{tool_key!r}]",
        )


def _validate_text_style(text_style: Any) -> None:
    expected = {"fontSize", "textColorToken", "textForm"}
    if not isinstance(text_style, dict) or set(text_style.keys()) != expected:
        raise SyncError(422, "validation_error", "drawingGlobalDefaults.textStyle invalid")
    require_int64_range(text_style, "fontSize", min_val=1, max_val=INT64_MAX, context="textStyle")
    require_nonempty_str(text_style, "textColorToken", context="textStyle")
    require_nonempty_str(text_style, "textForm", context="textStyle")


def validate_and_canonicalize_drawing_global_defaults_raw(raw: str) -> str:
    """Validate drawingGlobalDefaultsRaw JSON object and return canonical text."""
    obj = _decode_json_object_raw(raw, field_name="drawingGlobalDefaultsRaw")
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

    require_int64_range(
        obj, "version", min_val=1, max_val=INT64_MAX, context="drawingGlobalDefaults"
    )
    require_bool(obj, "snapEnabled", context="drawingGlobalDefaults")
    require_bool(obj, "continuousDrawingEnabled", context="drawingGlobalDefaults")
    require_finite_float_gt(
        obj,
        "loupeMagnification",
        min_exclusive=0.0,
        context="drawingGlobalDefaults",
    )
    _validate_snap_targets(obj["snapTargets"])
    _validate_geometric_styles(obj["geometricStyles"])
    _validate_text_style(obj["textStyle"])
    return _canonical_json_text(obj)


def _validate_optional_hex_field(d: dict[str, Any], key: str, *, context: str) -> None:
    if key in d and d[key] is not None and (not isinstance(d[key], str) or len(d[key]) == 0):
        raise SyncError(
            422,
            "validation_error",
            f"{context}.{key} must be non-empty string or null",
        )


def validate_indicator_line_style(d: Any, *, context: str) -> None:
    """Validate indicator line style dict."""
    if not isinstance(d, dict):
        raise SyncError(422, "validation_error", f"{context} must be object")
    required = {"colorIndex", "lineWidth", "dashStyle"}
    allowed = required | {"customColorHex"}
    keys = set(d.keys())
    if not required <= keys or not keys <= allowed:
        raise SyncError(422, "validation_error", f"{context} keys invalid")
    require_int64_range(d, "colorIndex", min_val=INT64_MIN, max_val=INT64_MAX, context=context)
    require_int64_range(d, "lineWidth", min_val=0, max_val=6, context=context)
    dash = d["dashStyle"]
    if not isinstance(dash, str) or dash not in VALID_INDICATOR_DASH_STYLES:
        raise SyncError(422, "validation_error", f"{context}.dashStyle invalid")
    _validate_optional_hex_field(d, "customColorHex", context=context)


def validate_indicator_point_style(d: Any, *, context: str) -> None:
    """Validate indicator point style dict."""
    if not isinstance(d, dict):
        raise SyncError(422, "validation_error", f"{context} must be object")
    required = {"bullishColorIndex", "bearishColorIndex", "sizeTier"}
    allowed = required | {"bullishCustomColorHex", "bearishCustomColorHex"}
    keys = set(d.keys())
    if not required <= keys or not keys <= allowed:
        raise SyncError(422, "validation_error", f"{context} keys invalid")
    require_int64_range(
        d, "bullishColorIndex", min_val=INT64_MIN, max_val=INT64_MAX, context=context
    )
    require_int64_range(
        d, "bearishColorIndex", min_val=INT64_MIN, max_val=INT64_MAX, context=context
    )
    require_int64_range(d, "sizeTier", min_val=1, max_val=4, context=context)
    _validate_optional_hex_field(d, "bullishCustomColorHex", context=context)
    _validate_optional_hex_field(d, "bearishCustomColorHex", context=context)


def validate_ma_line_slots(lines: Any, *, context: str) -> None:
    """Validate MA-style indicator slot list."""
    if not isinstance(lines, list):
        raise SyncError(422, "validation_error", f"{context} must be array")
    required = {"slotIndex", "isEnabled", "period", "colorIndex", "lineWidth", "dashStyle"}
    allowed = required | {"customColorHex"}
    for idx, item in enumerate(lines):
        ctx = f"{context}[{idx}]"
        if not isinstance(item, dict):
            raise SyncError(422, "validation_error", f"{ctx} must be object")
        keys = set(item.keys())
        if not required <= keys or not keys <= allowed:
            raise SyncError(422, "validation_error", f"{ctx} keys invalid")
        require_int64_range(item, "slotIndex", min_val=0, max_val=INT64_MAX, context=ctx)
        require_bool(item, "isEnabled", context=ctx)
        require_int64_range(item, "period", min_val=1, max_val=INT64_MAX, context=ctx)
        require_int64_range(item, "colorIndex", min_val=INT64_MIN, max_val=INT64_MAX, context=ctx)
        require_int64_range(item, "lineWidth", min_val=0, max_val=6, context=ctx)
        dash = item["dashStyle"]
        if not isinstance(dash, str) or dash not in VALID_INDICATOR_DASH_STYLES:
            raise SyncError(422, "validation_error", f"{ctx}.dashStyle invalid")
        _validate_optional_hex_field(item, "customColorHex", context=ctx)


def _validate_vwap_mode(val: Any, *, field_name: str, context: str) -> None:
    if not isinstance(val, str) or val not in VALID_VWAP_MODES:
        raise SyncError(422, "validation_error", f"{context}.{field_name} invalid")


_CHART_FIELD_VALIDATORS = {
    "bool": lambda d, fn, ctx: require_bool(d, fn, context=ctx),
    "int": lambda d, fn, ctx: require_int64_range(
        d, fn, min_val=INT64_MIN, max_val=INT64_MAX, context=ctx
    ),
    "float": lambda d, fn, ctx: require_finite_float_gt(d, fn, context=ctx),
    "lineStyle": lambda d, fn, ctx: validate_indicator_line_style(d[fn], context=f"{ctx}.{fn}"),
    "pointStyle": lambda d, fn, ctx: validate_indicator_point_style(d[fn], context=f"{ctx}.{fn}"),
    "maSlots": lambda d, fn, ctx: validate_ma_line_slots(d[fn], context=f"{ctx}.{fn}"),
    "vwapMode": lambda d, fn, ctx: _validate_vwap_mode(d[fn], field_name=fn, context=ctx),
}


def validate_typed_chart_struct(d: Any, field_spec: dict[str, str], *, context: str) -> None:
    """Validate chart parameter struct against typed field specification."""
    if not isinstance(d, dict) or set(d.keys()) != set(field_spec.keys()):
        raise SyncError(422, "validation_error", f"{context} keys invalid")
    for field_name, kind in field_spec.items():
        validator = _CHART_FIELD_VALIDATORS.get(kind)
        if validator is not None:
            validator(d, field_name, context)


def _validate_main_chart_storage(main: Any) -> None:
    if (
        not isinstance(main, dict)
        or "selectedType" in main
        or set(main.keys()) != MAIN_CHART_STORAGE_REQUIRED_KEYS
    ):
        raise SyncError(
            422,
            "validation_error",
            "chartIndicatorConfig.main must match MainChartIndicatorStorage",
        )
    require_bool(main, "nakedMode", context="chartIndicatorConfig.main")
    main_order = main["mainOrder"]
    if not isinstance(main_order, list) or not all(
        isinstance(x, str) and x in VALID_MAIN_INDICATORS for x in main_order
    ):
        raise SyncError(422, "validation_error", "chartIndicatorConfig.main.mainOrder invalid")
    for list_key in ("maLines", "emaLines", "wmaLines", "temaLines", "hmaLines"):
        validate_ma_line_slots(main[list_key], context=f"chartIndicatorConfig.main.{list_key}")
    for obj_key, spec in MAIN_OVERLAY_FIELD_SPECS.items():
        validate_typed_chart_struct(
            main[obj_key], spec, context=f"chartIndicatorConfig.main.{obj_key}"
        )


def _validate_sub_chart_slot_item(idx: int, slot_obj: Any) -> dict[str, list[str]]:
    if not isinstance(slot_obj, dict) or set(slot_obj.keys()) != {"items"}:
        raise SyncError(
            422,
            "validation_error",
            f"chartIndicatorConfig.subChartSlots[{idx}] invalid",
        )
    items = slot_obj["items"]
    valid = isinstance(items, list) and all(
        isinstance(it, str) and it != "none" and it in VALID_SUB_CHART_INDICATORS for it in items
    )
    if not valid:
        raise SyncError(
            422,
            "validation_error",
            f"chartIndicatorConfig.subChartSlots[{idx}].items invalid",
        )
    return {"items": items}


def _validate_sub_chart_slots(slots: Any) -> list[dict[str, list[str]]]:
    if not isinstance(slots, list) or len(slots) != 4:
        raise SyncError(
            422,
            "validation_error",
            "chartIndicatorConfig.subChartSlots must contain 4 slots",
        )
    return [_validate_sub_chart_slot_item(idx, slot_obj) for idx, slot_obj in enumerate(slots)]


def _validate_sub_chart_params(sub_params: Any) -> None:
    if not isinstance(sub_params, dict) or len(sub_params) == 0:
        raise SyncError(
            422,
            "validation_error",
            "chartIndicatorConfig.subChartParams must be non-empty object",
        )
    for pk, pv in sub_params.items():
        if not isinstance(pk, str) or not pk or not isinstance(pv, dict):
            raise SyncError(
                422,
                "validation_error",
                f"chartIndicatorConfig.subChartParams[{pk!r}] must be object",
            )
        sub_spec = SUB_PARAM_FIELD_SPECS.get(pk)
        if sub_spec is not None:
            validate_typed_chart_struct(
                pv,
                sub_spec,
                context=f"chartIndicatorConfig.subChartParams.{pk}",
            )


def validate_and_canonicalize_chart_indicator_config_raw(raw: str) -> str:
    """Validate chartIndicatorConfigRaw JSON object and return canonical text."""
    obj = _decode_json_object_raw(raw, field_name="chartIndicatorConfigRaw")
    allowed_root = {"main", "subChartSlots", "subChart1", "subChart2", "subChartParams"}
    required_root = {"main", "subChartSlots", "subChartParams"}
    keys = set(obj.keys())
    if not required_root <= keys or not keys <= allowed_root:
        raise SyncError(422, "validation_error", "chartIndicatorConfigRaw keys invalid")

    _validate_main_chart_storage(obj["main"])
    normalized_slots = _validate_sub_chart_slots(obj["subChartSlots"])
    expected_s1 = normalized_slots[0]["items"][0] if normalized_slots[0]["items"] else "none"
    expected_s2 = normalized_slots[1]["items"][0] if normalized_slots[1]["items"] else "none"
    if "subChart1" in obj and obj["subChart1"] != expected_s1:
        raise SyncError(
            422,
            "validation_error",
            "chartIndicatorConfig.subChart1 mismatches subChartSlots[0]",
        )
    if "subChart2" in obj and obj["subChart2"] != expected_s2:
        raise SyncError(
            422,
            "validation_error",
            "chartIndicatorConfig.subChart2 mismatches subChartSlots[1]",
        )
    _validate_sub_chart_params(obj["subChartParams"])

    canonical_obj = {
        "main": obj["main"],
        "subChartSlots": normalized_slots,
        "subChart1": expected_s1,
        "subChart2": expected_s2,
        "subChartParams": obj["subChartParams"],
    }
    return _canonical_json_text(canonical_obj)


def _is_valid_period(val: Any) -> bool:
    return isinstance(val, str) and val in VALID_PERIODS


def _is_valid_period_list(val: Any, *, min_len: int) -> bool:
    return isinstance(val, list) and len(val) >= min_len and all(_is_valid_period(p) for p in val)


def _validate_dual_pair(dual: Any) -> None:
    if not isinstance(dual, dict) or set(dual.keys()) != {"upper", "lower"}:
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultDualPair invalid")
    if not (_is_valid_period(dual["upper"]) and _is_valid_period(dual["lower"])):
        raise SyncError(
            422, "validation_error", "periodPaneConfig.defaultDualPair periods invalid"
        )


def validate_and_canonicalize_period_pane_config_raw(raw: str) -> str:
    """Validate periodPaneConfigRaw JSON object and return canonical text."""
    obj = _decode_json_object_raw(raw, field_name="periodPaneConfigRaw")
    required = {
        "schemaVersion",
        "enabledOrder",
        "defaultPaneMode",
        "defaultDualPair",
        "defaultSinglePeriod",
    }
    if set(obj.keys()) != required:
        raise SyncError(422, "validation_error", "periodPaneConfigRaw keys mismatch")

    require_int64_range(
        obj, "schemaVersion", min_val=1, max_val=INT64_MAX, context="periodPaneConfig"
    )
    if not _is_valid_period_list(obj["enabledOrder"], min_len=2):
        raise SyncError(422, "validation_error", "periodPaneConfig.enabledOrder invalid")
    pane_mode = obj["defaultPaneMode"]
    if not isinstance(pane_mode, str) or pane_mode not in ("dual", "single"):
        raise SyncError(
            422, "validation_error", "periodPaneConfig.defaultPaneMode must be dual or single"
        )
    _validate_dual_pair(obj["defaultDualPair"])
    if not _is_valid_period(obj["defaultSinglePeriod"]):
        raise SyncError(422, "validation_error", "periodPaneConfig.defaultSinglePeriod invalid")
    return _canonical_json_text(obj)


def _validate_pane_mode(mode: Any) -> None:
    if not isinstance(mode, dict) or "kind" not in mode:
        raise SyncError(422, "validation_error", "periodPaneState.paneMode invalid")
    kind = mode["kind"]
    if kind == "dual":
        if set(mode.keys()) != {"kind"}:
            raise SyncError(
                422, "validation_error", "periodPaneState.paneMode dual has unexpected keys"
            )
        return
    if kind == "single":
        panel = mode.get("panel")
        if (
            set(mode.keys()) != {"kind", "panel"}
            or not isinstance(panel, str)
            or panel not in ("upper", "lower")
        ):
            raise SyncError(
                422,
                "validation_error",
                "periodPaneState.paneMode single requires panel upper|lower",
            )
        return
    raise SyncError(422, "validation_error", "periodPaneState.paneMode.kind must be dual or single")


def validate_and_canonicalize_period_pane_state_raw(raw: str) -> str:
    """Validate periodPaneStateRaw JSON object and return canonical text."""
    obj = _decode_json_object_raw(raw, field_name="periodPaneStateRaw")
    required = {"periodOrder", "paneMode", "activePanel", "singlePaneReturnSide"}
    if set(obj.keys()) != required:
        raise SyncError(
            422,
            "validation_error",
            "periodPaneStateRaw requires all 4 SessionPeriodPaneState fields",
        )
    if not _is_valid_period_list(obj["periodOrder"], min_len=1):
        raise SyncError(422, "validation_error", "periodPaneState.periodOrder invalid")
    _validate_pane_mode(obj["paneMode"])
    for side_key in ("activePanel", "singlePaneReturnSide"):
        side_val = obj[side_key]
        if not isinstance(side_val, str) or side_val not in ("upper", "lower"):
            raise SyncError(
                422,
                "validation_error",
                f"periodPaneState.{side_key} must be upper or lower",
            )
    return _canonical_json_text(obj)
