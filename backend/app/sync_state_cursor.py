"""HMAC-SHA256 B-path pagination cursor codec, snapshot window, and PullStateResponse builder."""
from __future__ import annotations

import base64
from collections.abc import Sequence
from dataclasses import dataclass
import hashlib
import hmac
import json
import re
from typing import Any

from app.config import AppSettings
from app.sync_settled_models import CANONICAL_LOWERCASE_UUID_RE, INT64_MAX, SyncError
from app.sync_state_models import (
    VALID_B_NAMESPACES,
    VALID_PENDING_SLOTS,
    PullStateResponse,
    SyncPendingStateItem,
    SyncReviewArchiveItem,
    SyncSettingsItem,
)

CANONICAL_STAGE_ORDER = ("settings", "pending_states", "review_archives")
_CURSOR_B64URL_RE = re.compile(r"^[A-Za-z0-9_-]+$")
MAX_CURSOR_TOKEN_CHARS = 4096


def _b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _b64url_decode(token: str) -> bytes:
    if (
        not token
        or not isinstance(token, str)
        or not token.isascii()
        or _CURSOR_B64URL_RE.fullmatch(token) is None
    ):
        raise ValueError("invalid b64url segment")
    pad_len = (-len(token)) % 4
    return base64.urlsafe_b64decode((token + ("=" * pad_len)).encode("ascii"))


@dataclass(frozen=True)
class DecodedStateCursor:
    """Validated resume cursor for GET /sync/state pagination."""

    since_state_seq: int
    max_state_seq: int
    at_settled_seq: int
    namespaces: tuple[str, ...]
    stage: str
    last_state_seq: int
    last_key: str


@dataclass(frozen=True)
class PullQuerySpec:
    """Validated pull parameters for cursor binding and response construction."""

    since_state_seq: int
    namespaces: tuple[str, ...]
    at_settled_seq: int | None
    max_state_seq: int | None


@dataclass(frozen=True)
class SnapshotWindow:
    """Resolved A/B watermarks and pinned snapshot ceiling for one pull call."""

    a_wm: int
    b_wm: int
    settled_seq: int
    max_state_seq: int


@dataclass(frozen=True)
class CursorBounds:
    """Snapshot watermarks encoded into a resume cursor."""

    since_state_seq: int
    max_state_seq: int
    at_settled_seq: int


def encode_state_cursor(
    *,
    user_id: str,
    bounds: CursorBounds,
    namespaces: Sequence[str],
    position: tuple[str, int, str],
    settings: AppSettings,
) -> str:
    """Sign and encode an HMAC-SHA256 pagination cursor."""
    stage, last_state_seq, last_key = position
    canonical_ns = [ns for ns in CANONICAL_STAGE_ORDER if ns in namespaces]
    body_obj = {
        "atSettledSeq": bounds.at_settled_seq,
        "lastKey": last_key,
        "lastStateSeq": last_state_seq,
        "maxStateSeq": bounds.max_state_seq,
        "namespaces": canonical_ns,
        "sinceStateSeq": bounds.since_state_seq,
        "stage": stage,
        "uid": user_id,
        "v": 1,
    }
    body_bytes = json.dumps(body_obj, sort_keys=True, separators=(",", ":")).encode("utf-8")
    body_b64 = _b64url_encode(body_bytes)
    sig = hmac.new(
        settings.effective_sync_cursor_hmac_key(),
        body_b64.encode("ascii"),
        hashlib.sha256,
    ).digest()
    return f"{body_b64}.{_b64url_encode(sig)}"


def _verify_cursor_signature(token: str, settings: AppSettings) -> dict[str, Any]:
    if (
        not isinstance(token, str)
        or len(token) > MAX_CURSOR_TOKEN_CHARS
        or not token.isascii()
        or token.count(".") != 1
    ):
        raise SyncError(422, "validation_error", "invalid cursor token format")
    body_b64, sig_b64 = token.split(".", 1)
    if (
        _CURSOR_B64URL_RE.fullmatch(body_b64) is None
        or _CURSOR_B64URL_RE.fullmatch(sig_b64) is None
    ):
        raise SyncError(422, "validation_error", "invalid cursor token format")
    expected_sig = _b64url_encode(
        hmac.new(
            settings.effective_sync_cursor_hmac_key(),
            body_b64.encode("ascii"),
            hashlib.sha256,
        ).digest()
    )
    if not hmac.compare_digest(expected_sig, sig_b64):
        raise SyncError(422, "validation_error", "invalid cursor signature")
    try:
        obj = json.loads(_b64url_decode(body_b64).decode("utf-8"))
    except Exception as exc:
        raise SyncError(422, "validation_error", "corrupted cursor payload") from exc
    if not isinstance(obj, dict):
        raise SyncError(422, "validation_error", "cursor binding mismatch")
    return obj


def _validate_cursor_last_key(stage: str, last_key: Any) -> str:
    if not isinstance(last_key, str):
        raise SyncError(422, "validation_error", "cursor.lastKey must be string")
    if stage == "settings" and last_key != "settings":
        raise SyncError(422, "validation_error", "cursor.lastKey invalid for settings stage")
    if stage == "pending_states" and last_key not in VALID_PENDING_SLOTS:
        raise SyncError(
            422,
            "validation_error",
            "cursor.lastKey invalid for pending_states stage",
        )
    if stage == "review_archives" and CANONICAL_LOWERCASE_UUID_RE.fullmatch(last_key) is None:
        raise SyncError(
            422,
            "validation_error",
            "cursor.lastKey invalid UUID for review_archives stage",
        )
    return last_key


def _check_cursor_int_bounds(obj: dict[str, Any]) -> None:
    for int_key in ("sinceStateSeq", "maxStateSeq", "atSettledSeq", "lastStateSeq"):
        iv = obj.get(int_key)
        min_v = 1 if int_key == "lastStateSeq" else 0
        if isinstance(iv, bool) or not isinstance(iv, int) or iv < min_v or iv > INT64_MAX:
            raise SyncError(422, "validation_error", f"cursor.{int_key} out of range")


def _validate_cursor_ints(obj: dict[str, Any], query: PullQuerySpec) -> None:
    _check_cursor_int_bounds(obj)
    if obj["sinceStateSeq"] != query.since_state_seq:
        raise SyncError(422, "validation_error", "cursor since_state_seq mismatch")
    if query.max_state_seq is not None and obj["maxStateSeq"] != query.max_state_seq:
        raise SyncError(422, "validation_error", "cursor max_state_seq mismatch")
    if query.at_settled_seq is not None and obj["atSettledSeq"] != query.at_settled_seq:
        raise SyncError(422, "validation_error", "cursor at_settled_seq mismatch")


def decode_and_verify_state_cursor(
    token: str,
    *,
    user_id: str,
    query: PullQuerySpec,
    settings: AppSettings,
) -> DecodedStateCursor:
    """Verify cursor signature, structure, and query parameter bindings."""
    obj = _verify_cursor_signature(token, settings)
    if obj.get("v") != 1 or obj.get("uid") != user_id:
        raise SyncError(422, "validation_error", "cursor binding mismatch")

    c_ns = obj.get("namespaces")
    req_ns = [ns for ns in CANONICAL_STAGE_ORDER if ns in query.namespaces]
    if not isinstance(c_ns, list) or c_ns != req_ns:
        raise SyncError(422, "validation_error", "cursor namespaces mismatch")

    stage = obj.get("stage")
    if not isinstance(stage, str) or stage not in CANONICAL_STAGE_ORDER or stage not in c_ns:
        raise SyncError(422, "validation_error", "cursor stage invalid")

    _validate_cursor_ints(obj, query)
    last_key = _validate_cursor_last_key(stage, obj.get("lastKey"))

    return DecodedStateCursor(
        since_state_seq=obj["sinceStateSeq"],
        max_state_seq=obj["maxStateSeq"],
        at_settled_seq=obj["atSettledSeq"],
        namespaces=tuple(c_ns),
        stage=stage,
        last_state_seq=obj["lastStateSeq"],
        last_key=last_key,
    )


def resolve_pull_snapshot_window(
    a_wm: int,
    b_wm: int,
    *,
    decoded_cursor: DecodedStateCursor | None,
    query: PullQuerySpec,
) -> SnapshotWindow:
    """Validate cross-stream A/B watermarks and return pinned pull snapshot window."""
    if decoded_cursor is None:
        if query.at_settled_seq is not None and query.at_settled_seq != a_wm:
            raise SyncError(
                409,
                "snapshot_expired",
                "settled watermark changed",
                extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
            )
        if query.max_state_seq is not None and b_wm > query.max_state_seq:
            raise SyncError(
                409,
                "snapshot_expired",
                "state watermark exceeded max_state_seq",
                extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
            )
        return SnapshotWindow(a_wm=a_wm, b_wm=b_wm, settled_seq=a_wm, max_state_seq=b_wm)

    if a_wm != decoded_cursor.at_settled_seq or b_wm != decoded_cursor.max_state_seq:
        raise SyncError(
            409,
            "snapshot_expired",
            "cross-stream snapshot expired during pagination",
            extra={"settledSeqWatermark": a_wm, "stateSeqWatermark": b_wm},
        )
    return SnapshotWindow(
        a_wm=a_wm,
        b_wm=b_wm,
        settled_seq=decoded_cursor.at_settled_seq,
        max_state_seq=decoded_cursor.max_state_seq,
    )


def build_pull_state_response(
    user_id: str,
    *,
    query: PullQuerySpec,
    window: SnapshotWindow,
    emitted: list[tuple[str, int, str, Any]],
    limit: int,
    settings: AppSettings,
) -> PullStateResponse:
    """Slice page items, mint nextCursor when needed, and build PullStateResponse."""
    has_more = len(emitted) > limit
    page_items = emitted[:limit]
    next_cursor: str | None = None
    if has_more and page_items:
        last_stage, last_seq, last_key, _ = page_items[-1]
        next_cursor = encode_state_cursor(
            user_id=user_id,
            bounds=CursorBounds(
                since_state_seq=query.since_state_seq,
                max_state_seq=window.max_state_seq,
                at_settled_seq=window.settled_seq,
            ),
            namespaces=query.namespaces,
            position=(last_stage, last_seq, last_key),
            settings=settings,
        )

    out_settings: SyncSettingsItem | None = None
    out_pending: list[SyncPendingStateItem] = []
    out_archives: list[SyncReviewArchiveItem] = []
    for stg, _, _, item in page_items:
        if stg == "settings":
            out_settings = item
        elif stg == "pending_states":
            out_pending.append(item)
        elif stg == "review_archives":
            out_archives.append(item)

    all_ns = set(query.namespaces) == set(VALID_B_NAMESPACES)
    commit_seq = (
        max(query.since_state_seq, window.max_state_seq) if (not has_more and all_ns) else None
    )
    return PullStateResponse(
        settings=out_settings,
        pendingStates=out_pending,
        reviewArchives=out_archives,
        hasMore=has_more,
        nextCursor=next_cursor,
        latestStateSeq=window.b_wm,
        settledSeqWatermark=window.settled_seq,
        snapshotMaxStateSeq=window.max_state_seq,
        commitStateSeq=commit_seq,
    )
