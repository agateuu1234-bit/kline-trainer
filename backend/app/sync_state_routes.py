"""FastAPI router for WP-B4 Sync State Stream (B-path)."""
from __future__ import annotations

from typing import Annotated, Any, Optional

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse

import app.auth_routes as auth_routes
from app.sync_settled_models import CANONICAL_LOWERCASE_UUID_RE, INT64_MAX, SyncError
from app.sync_settled_routes import _NO_STORE_HEADERS, _parse_strict_uint_query
from app.sync_state_models import (
    VALID_B_NAMESPACES,
    VALID_PENDING_SLOTS,
    parse_pending_put_request,
    parse_review_archive_put_request,
    parse_settings_put_request,
)
from app.sync_state_repo import CANONICAL_STAGE_ORDER, SyncStateRepository

router = APIRouter(tags=["sync"])

_default_state_repo: Optional[SyncStateRepository] = None


def set_default_state_repo(repo: Optional[SyncStateRepository]) -> None:
    """Override module default SyncStateRepository (used by lifespan & tests)."""
    global _default_state_repo
    _default_state_repo = repo


def get_state_repo() -> SyncStateRepository:
    """FastAPI dependency returning active SyncStateRepository."""
    if _default_state_repo is None:
        raise RuntimeError("SyncStateRepository not initialized")
    return _default_state_repo


def _parse_optional_uint_query(
    raw_values: list[str],
    *,
    name: str,
    minimum: int,
    maximum: int,
) -> Optional[int]:
    if not raw_values:
        return None
    return _parse_strict_uint_query(
        raw_values,
        name=name,
        minimum=minimum,
        maximum=maximum,
        default=minimum,
    )


def _parse_namespaces_query(raw_values: list[str]) -> tuple[str, ...]:
    if not raw_values:
        return CANONICAL_STAGE_ORDER
    chosen: set[str] = set()
    for raw in raw_values:
        if raw == "":
            raise SyncError(422, "validation_error", "namespaces must not be empty")
        for seg in raw.split(","):
            if seg not in VALID_B_NAMESPACES:
                raise SyncError(422, "validation_error", f"invalid namespace: {seg!r}")
            chosen.add(seg)
    if not chosen:
        raise SyncError(422, "validation_error", "namespaces must select at least one stream")
    return tuple(ns for ns in CANONICAL_STAGE_ORDER if ns in chosen)


@router.get("/sync/state")
async def sync_state_pull(
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    state_repo: Annotated[SyncStateRepository, Depends(get_state_repo)],
) -> JSONResponse:
    """Pull bounded B-path mutable state delta under REPEATABLE READ A/B watermark snapshot."""
    _tenant, settings, user = managed
    qp = request.query_params
    allowed_keys = {
        "since_state_seq",
        "limit",
        "namespaces",
        "at_settled_seq",
        "max_state_seq",
        "cursor",
    }
    for key in qp.keys():
        if key not in allowed_keys:
            raise SyncError(422, "validation_error", f"unexpected query parameter {key}")

    since_state_seq = _parse_strict_uint_query(
        qp.getlist("since_state_seq"),
        name="since_state_seq",
        minimum=0,
        maximum=INT64_MAX,
        default=0,
    )
    limit = _parse_strict_uint_query(
        qp.getlist("limit"),
        name="limit",
        minimum=1,
        maximum=settings.sync_max_pull_limit,
        default=min(100, settings.sync_max_pull_limit),
    )
    namespaces = _parse_namespaces_query(qp.getlist("namespaces"))
    at_settled_seq = _parse_optional_uint_query(
        qp.getlist("at_settled_seq"),
        name="at_settled_seq",
        minimum=0,
        maximum=INT64_MAX,
    )
    max_state_seq = _parse_optional_uint_query(
        qp.getlist("max_state_seq"),
        name="max_state_seq",
        minimum=0,
        maximum=INT64_MAX,
    )
    cursor_vals = qp.getlist("cursor")
    cursor: Optional[str] = None
    if len(cursor_vals) > 1:
        raise SyncError(422, "validation_error", "duplicate query parameter cursor")
    if len(cursor_vals) == 1:
        cursor = cursor_vals[0]
        if not cursor:
            raise SyncError(422, "validation_error", "cursor must be non-empty")

    res = await state_repo.pull_state(
        user.user_id,
        since_state_seq=since_state_seq,
        limit=limit,
        namespaces=namespaces,
        at_settled_seq=at_settled_seq,
        max_state_seq=max_state_seq,
        cursor=cursor,
        settings=settings,
    )
    return JSONResponse(status_code=200, content=res.model_dump(mode="json"), headers=_NO_STORE_HEADERS)


@router.put("/sync/state/settings")
async def sync_state_put_settings(
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    state_repo: Annotated[SyncStateRepository, Depends(get_state_repo)],
) -> JSONResponse:
    """Update user-wide B-path AppSettings snapshot with optimistic locking."""
    _tenant, settings, user = managed
    raw_bytes = await request.body()
    req = parse_settings_put_request(raw_bytes)
    res = await state_repo.put_settings(user.user_id, req, settings=settings)
    return JSONResponse(status_code=200, content=res.model_dump(mode="json"), headers=_NO_STORE_HEADERS)


@router.put("/sync/state/review-archives/{archive_id}")
async def sync_state_put_review_archive(
    archive_id: str,
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    state_repo: Annotated[SyncStateRepository, Depends(get_state_repo)],
) -> JSONResponse:
    """Upsert or tombstone a per-record review archive with optimistic locking."""
    _tenant, settings, user = managed
    if CANONICAL_LOWERCASE_UUID_RE.fullmatch(archive_id) is None:
        raise SyncError(422, "validation_error", "archive_id must be canonical lowercase UUID")
    raw_bytes = await request.body()
    req = parse_review_archive_put_request(raw_bytes)
    res = await state_repo.put_review_archive(user.user_id, archive_id, req, settings=settings)
    return JSONResponse(status_code=200, content=res.model_dump(mode="json"), headers=_NO_STORE_HEADERS)


@router.put("/sync/state/pending/{slot}")
async def sync_state_put_pending(
    slot: str,
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    state_repo: Annotated[SyncStateRepository, Depends(get_state_repo)],
) -> JSONResponse:
    """Upsert or clear a user pending state slot with optimistic locking."""
    _tenant, settings, user = managed
    if slot not in VALID_PENDING_SLOTS:
        raise SyncError(422, "validation_error", "slot must be pending_training or pending_replay")
    raw_bytes = await request.body()
    req = parse_pending_put_request(slot, raw_bytes)
    res = await state_repo.put_pending_state(user.user_id, slot, req, settings=settings)
    return JSONResponse(status_code=200, content=res.model_dump(mode="json"), headers=_NO_STORE_HEADERS)
