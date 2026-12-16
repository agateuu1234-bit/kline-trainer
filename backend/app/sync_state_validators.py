"""Strict JSON decoding, Int64/finite-float checks, and LossyDrawingArray validators."""
from __future__ import annotations

import base64
import json
import math
from typing import Annotated, Any
import unicodedata

from pydantic import BeforeValidator

from .sync_settled_models import (
    INT64_MAX,
    SyncError,
    validate_finite_float,
    validate_strict_int,
)

INT64_MIN = -(2**63)
MAX_JSON_DEPTH = 64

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

_DRAWING_OPT_STR_FIELDS = (
    "id",
    "period",
    "lineSubType",
    "lineStyle",
    "colorToken",
    "labelMode",
    "textColorToken",
    "textForm",
    "text",
)
_DRAWING_OPT_INT_FIELDS = ("thickness", "fontSize", "revealTick")


def check_clean_string(value: str, *, context: str = "string") -> str:
    """Reject NUL U+0000 and lone UTF-16 surrogates in strings."""
    if "\x00" in value:
        raise SyncError(422, "validation_error", f"NUL U+0000 byte not allowed in {context}")
    for ch in value:
        if 0xD800 <= ord(ch) <= 0xDFFF:
            raise SyncError(
                422,
                "validation_error",
                f"lone UTF-16 surrogate not allowed in {context}",
            )
    return value


def _strict_object_pairs_hook(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    seen_nfc: set[str] = set()
    for raw_key, val in pairs:
        check_clean_string(raw_key, context="JSON object key")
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


def _validate_decoded_scalar(value: Any) -> Any:
    if isinstance(value, str):
        return check_clean_string(value, context="JSON string value")
    if isinstance(value, float):
        if not math.isfinite(value):
            raise SyncError(422, "validation_error", "non-finite float")
        return 0.0 if value == 0.0 else value
    if (
        isinstance(value, int)
        and not isinstance(value, bool)
        and (value < INT64_MIN or value > INT64_MAX)
    ):
        raise SyncError(422, "validation_error", "integer out of Swift Int64 bounds")
    return value


def _clean_container_child(
    container: Any,
    key: Any,
    item: Any,
    next_depth: int,
    max_depth: int,
    stack: list[tuple[Any, int]],
) -> None:
    cleaned = _validate_decoded_scalar(item)
    if cleaned is not item:
        container[key] = cleaned
    if isinstance(cleaned, (dict, list)):
        if next_depth > max_depth:
            raise SyncError(
                422,
                "validation_error",
                f"JSON nesting depth exceeds limit ({max_depth})",
            )
        stack.append((cleaned, next_depth))


def validate_decoded_strings(root: Any, *, max_depth: int = MAX_JSON_DEPTH) -> Any:
    """Iteratively validate scalars, keys, and nesting depth without recursion overflow."""
    root = _validate_decoded_scalar(root)
    if not isinstance(root, (dict, list)):
        return root

    stack: list[tuple[Any, int]] = [(root, 1)]
    while stack:
        node, depth = stack.pop()
        if depth > max_depth:
            raise SyncError(
                422,
                "validation_error",
                f"JSON nesting depth exceeds limit ({max_depth})",
            )
        next_depth = depth + 1
        if isinstance(node, list):
            for idx, item in enumerate(node):
                _clean_container_child(node, idx, item, next_depth, max_depth, stack)
        else:
            for k, val in node.items():
                check_clean_string(k, context="JSON object key")
                _clean_container_child(node, k, val, next_depth, max_depth, stack)
    return root


def build_strict_decoder() -> json.JSONDecoder:
    """Build strict JSONDecoder enforcing Swift Int64, finite floats, and NFC unique keys."""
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
    check_clean_string(text, context="raw JSON text")
    try:
        parsed = build_strict_decoder().decode(text)
    except SyncError:
        raise
    except (json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise SyncError(422, "validation_error", f"invalid JSON: {exc}") from exc
    return validate_decoded_strings(parsed)


def validate_strict_json_object_raw(raw: str, *, field_name: str) -> str:
    """Validate raw string decodes via strict_json_loads to a JSON object."""
    if not isinstance(raw, str):
        raise ValueError(f"{field_name} must be a JSON string")
    parsed = strict_json_loads(raw.encode("utf-8"))
    if not isinstance(parsed, dict):
        raise SyncError(422, "validation_error", f"{field_name} must decode to a JSON object")
    return raw


def _validate_strict_int64(value: Any) -> int:
    ival = validate_strict_int(value)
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


def _is_valid_int64(value: Any) -> bool:
    return (
        not isinstance(value, bool)
        and isinstance(value, int)
        and INT64_MIN <= value <= INT64_MAX
    )


def validate_drawing_anchor_dict(anchor: Any) -> None:
    """Validate anchor dictionary fields matching Swift DrawingAnchor."""
    if not isinstance(anchor, dict):
        raise SyncError(422, "validation_error", "drawing anchor must be an object")
    if not isinstance(anchor.get("period"), str):
        raise SyncError(422, "validation_error", "drawing anchor.period must be a string")
    if "candleIndex" not in anchor:
        raise SyncError(422, "validation_error", "drawing anchor missing candleIndex")
    if not _is_valid_int64(anchor["candleIndex"]):
        raise SyncError(422, "validation_error", "drawing anchor.candleIndex must be Int64")
    if "price" not in anchor:
        raise SyncError(422, "validation_error", "drawing anchor missing price")
    price = anchor["price"]
    if (
        isinstance(price, bool)
        or not isinstance(price, (int, float))
        or not math.isfinite(float(price))
    ):
        raise SyncError(422, "validation_error", "drawing anchor.price must be a finite number")


def _check_known_drawing_required(elem: dict[str, Any]) -> None:
    anchors = elem.get("anchors")
    if not isinstance(anchors, list):
        raise SyncError(422, "validation_error", "known drawing requires anchors array")
    for anchor in anchors:
        validate_drawing_anchor_dict(anchor)
    if not isinstance(elem.get("isExtended"), bool):
        raise SyncError(422, "validation_error", "known drawing requires strict boolean isExtended")
    if "panelPosition" not in elem:
        raise SyncError(422, "validation_error", "known drawing requires panelPosition")
    if not _is_valid_int64(elem["panelPosition"]):
        raise SyncError(422, "validation_error", "known drawing panelPosition must be Int64")


def _check_known_drawing_optional(elem: dict[str, Any]) -> None:
    for opt_str in _DRAWING_OPT_STR_FIELDS:
        val = elem.get(opt_str)
        if val is not None and not isinstance(val, str):
            raise SyncError(
                422, "validation_error", f"known drawing.{opt_str} must be string or null"
            )
    for opt_int in _DRAWING_OPT_INT_FIELDS:
        val = elem.get(opt_int)
        if val is not None and not _is_valid_int64(val):
            raise SyncError(
                422, "validation_error", f"known drawing.{opt_int} must be Int64 or null"
            )
    locked = elem.get("locked")
    if locked is not None and not isinstance(locked, bool):
        raise SyncError(422, "validation_error", "known drawing.locked must be boolean or null")
    tail_anchor = elem.get("tailAnchor")
    if tail_anchor is not None:
        validate_drawing_anchor_dict(tail_anchor)


def validate_known_drawing_object(elem: dict[str, Any]) -> None:
    """Validate known drawing payload fields matching Swift ChartDrawingObject."""
    _check_known_drawing_required(elem)
    _check_known_drawing_optional(elem)


def _skip_ws(text: str, idx: int) -> int:
    n = len(text)
    while idx < n and text[idx] in " \t\r\n":
        idx += 1
    return idx


def _decode_one_lossy_element(
    decoder: json.JSONDecoder, stripped: str, idx: int
) -> tuple[str, int]:
    start = idx
    try:
        elem, end_idx = decoder.raw_decode(stripped, idx)
    except SyncError:
        raise
    except (json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise SyncError(
            422, "validation_error", f"invalid JSON element in lossyRaw: {exc}"
        ) from exc
    validate_decoded_strings(elem)
    if not isinstance(elem, dict):
        raise SyncError(422, "validation_error", "lossyRaw elements must be JSON objects")
    tool_type = elem.get("toolType")
    if not isinstance(tool_type, str) or len(tool_type) == 0:
        raise SyncError(
            422,
            "validation_error",
            "every drawing object must carry non-empty string toolType",
        )
    if tool_type in KNOWN_DRAWING_TOOL_TYPES:
        validate_known_drawing_object(elem)
    return stripped[start:end_idx], end_idx


def _advance_lossy_delimiter(stripped: str, idx: int) -> tuple[int, bool]:
    idx = _skip_ws(stripped, idx)
    if idx >= len(stripped):
        raise SyncError(422, "validation_error", "unterminated lossyRaw array")
    ch = stripped[idx]
    if ch == ",":
        return idx + 1, False
    if ch == "]":
        return idx + 1, True
    raise SyncError(422, "validation_error", "expected ',' or ']' in lossyRaw")


def validate_lossy_drawing_array_raw(raw: str) -> str:
    """Validate Swift LossyDrawingArray JSON bytes strictly while keeping elements verbatim."""
    if not isinstance(raw, str):
        raise SyncError(422, "validation_error", "lossyRaw must be a JSON string")
    check_clean_string(raw, context="lossyRaw")
    stripped = raw.strip()
    if not stripped.startswith("[") or not stripped.endswith("]"):
        raise SyncError(422, "validation_error", "lossyRaw must be a JSON array")

    decoder = build_strict_decoder()
    idx = _skip_ws(stripped, 1)
    if idx < len(stripped) and stripped[idx] == "]":
        if _skip_ws(stripped, idx + 1) != len(stripped):
            raise SyncError(422, "validation_error", "trailing data in lossyRaw")
        return "[]"

    slices: list[str] = []
    while idx < len(stripped):
        idx = _skip_ws(stripped, idx)
        raw_slice, end_idx = _decode_one_lossy_element(decoder, stripped, idx)
        slices.append(raw_slice)
        idx, done = _advance_lossy_delimiter(stripped, end_idx)
        if done:
            break
    if _skip_ws(stripped, idx) != len(stripped):
        raise SyncError(422, "validation_error", "trailing data after lossyRaw array")
    return f"[{','.join(slices)}]"


def require_bool(d: dict[str, Any], key: str, *, context: str) -> bool:
    """Require strict bool field in dict."""
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    val = d[key]
    if not isinstance(val, bool):
        raise SyncError(422, "validation_error", f"{context}.{key} must be bool")
    return val


def require_int64_range(
    d: dict[str, Any],
    key: str,
    *,
    min_val: int,
    max_val: int,
    context: str,
) -> int:
    """Require strict integer in [min_val, max_val]."""
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    val = d[key]
    if isinstance(val, bool) or not isinstance(val, int) or val < min_val or val > max_val:
        raise SyncError(
            422,
            "validation_error",
            f"{context}.{key} must be int in [{min_val}, {max_val}]",
        )
    return val


def require_finite_float_gt(
    d: dict[str, Any],
    key: str,
    *,
    min_exclusive: float | None = None,
    context: str,
) -> float:
    """Require finite float (optionally > min_exclusive)."""
    if key not in d:
        raise SyncError(422, "validation_error", f"{context} missing {key}")
    try:
        fval = validate_finite_float(d[key])
    except ValueError as exc:
        raise SyncError(422, "validation_error", f"{context}.{key}: {exc}") from exc
    if min_exclusive is not None and not (fval > min_exclusive):
        raise SyncError(422, "validation_error", f"{context}.{key} must be > {min_exclusive}")
    return fval


def require_nonempty_str(d: dict[str, Any], key: str, *, context: str) -> str:
    """Require non-empty string field in dict."""
    val = d.get(key)
    if not isinstance(val, str) or len(val) == 0:
        raise SyncError(422, "validation_error", f"{context}.{key} must be non-empty string")
    return val
