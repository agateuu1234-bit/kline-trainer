"""FastAPI router and 2 MiB ASGI body limit middleware for WP-B3 Sync Settled Stream."""
from __future__ import annotations

import json
import re
from typing import Annotated, Any, Optional

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse
from starlette.types import ASGIApp, Message, Receive, Scope, Send

import app.auth_routes as auth_routes
from app.sync_settled_models import (
    CANONICAL_LOWERCASE_UUID_RE,
    INT64_MAX,
    SyncError,
    parse_push_request,
)
from app.sync_settled_repo import SyncSettledRepository

MAX_SYNC_BODY_BYTES = 2_097_152  # 2 MiB
_ASCII_UINT_RE = re.compile(r"^[0-9]{1,20}$")
_NO_STORE_HEADERS = {"Cache-Control": "no-store", "Pragma": "no-cache"}
NO_STORE_HEADERS = _NO_STORE_HEADERS

router = APIRouter(tags=["sync"])

_default_sync_repo: Optional[SyncSettledRepository] = None


def _is_sync_path(path: str) -> bool:
    return path == "/sync" or path.startswith("/sync/")


def set_default_sync_repo(repo: Optional[SyncSettledRepository]) -> None:
    global _default_sync_repo
    _default_sync_repo = repo


def get_sync_repo() -> SyncSettledRepository:
    if _default_sync_repo is None:
        raise RuntimeError("SyncSettledRepository not initialized")
    return _default_sync_repo


def _parse_strict_uint_query(raw_values: list[str], *, name: str, minimum: int, maximum: int, default: int) -> int:
    if not raw_values:
        return default
    if len(raw_values) != 1:
        raise SyncError(422, "validation_error", f"duplicate query parameter {name}")
    raw = raw_values[0]
    if _ASCII_UINT_RE.fullmatch(raw) is None:
        raise SyncError(422, "validation_error", f"{name} must be an unsigned integer")
    val = int(raw)
    if val < minimum or val > maximum:
        raise SyncError(422, "validation_error", f"{name} must be in [{minimum}, {maximum}]")
    return val


parse_strict_uint_query = _parse_strict_uint_query


class SyncBodyLimitMiddleware:
    """Pure ASGI 2 MiB body cap for /sync and /sync/* ensuring no-store headers on every response."""

    def __init__(self, app: ASGIApp, *, max_body_bytes: int = MAX_SYNC_BODY_BYTES) -> None:
        self.app = app
        self.max_body_bytes = max_body_bytes

    @staticmethod
    def _is_sync_path(path: str) -> bool:
        return _is_sync_path(path)

    @staticmethod
    async def _send_json(send: Send, status_code: int, error_code: str) -> None:
        body = json.dumps({"error": error_code}).encode("utf-8")
        await send(
            {
                "type": "http.response.start",
                "status": status_code,
                "headers": [
                    (b"content-type", b"application/json"),
                    (b"content-length", str(len(body)).encode("ascii")),
                    (b"cache-control", b"no-store"),
                    (b"pragma", b"no-cache"),
                ],
            }
        )
        await send({"type": "http.response.body", "body": body, "more_body": False})

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope.get("type") != "http" or not _is_sync_path(scope.get("path", "")):
            await self.app(scope, receive, send)
            return

        async def send_with_no_store(message: Message) -> None:
            if message["type"] == "http.response.start":
                raw_hdrs = list(message.get("headers") or [])
                filtered = [
                    (k, v)
                    for k, v in raw_hdrs
                    if k.lower() not in (b"cache-control", b"pragma")
                ]
                filtered.append((b"cache-control", b"no-store"))
                filtered.append((b"pragma", b"no-cache"))
                message = {**message, "headers": filtered}
            await send(message)

        declared_lengths: list[int] = []
        for raw_name, raw_val in scope.get("headers") or ():
            if raw_name.lower() == b"content-length":
                text = raw_val.decode("latin-1").strip()
                if not text.isdigit():
                    await self._send_json(send, 422, "validation_error")
                    return
                declared_lengths.append(int(text))

        if declared_lengths:
            if len(set(declared_lengths)) != 1:
                await self._send_json(send, 422, "validation_error")
                return
            declared_length: Optional[int] = declared_lengths[0]
            if declared_length > self.max_body_bytes:
                await self._send_json(send, 413, "payload_too_large")
                return
        else:
            declared_length = None

        chunks: list[bytes] = []
        total = 0
        more_body = True
        while more_body:
            msg = await receive()
            mtype = msg.get("type")
            if mtype == "http.disconnect":
                await self._send_json(send, 422, "validation_error")
                return
            if mtype != "http.request":
                continue
            chunk = msg.get("body", b"")
            if chunk:
                total += len(chunk)
                if total > self.max_body_bytes:
                    await self._send_json(send, 413, "payload_too_large")
                    return
                if declared_length is not None and total > declared_length:
                    await self._send_json(send, 422, "validation_error")
                    return
                chunks.append(chunk)
            more_body = bool(msg.get("more_body", False))

        if declared_length is not None and total != declared_length:
            await self._send_json(send, 422, "validation_error")
            return

        full_body = b"".join(chunks)
        sent = False

        async def replay_receive() -> Message:
            nonlocal sent
            if not sent:
                sent = True
                return {"type": "http.request", "body": full_body, "more_body": False}
            return await receive()

        await self.app(scope, replay_receive, send_with_no_store)


@router.post("/sync/settled/push")
async def sync_settled_push(
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    sync_repo: Annotated[SyncSettledRepository, Depends(get_sync_repo)],
) -> JSONResponse:
    """Push settled A-path epoch and completed-record operations atomically."""
    _tenant, settings, user = managed
    raw_bytes = await request.body()
    try:
        raw_obj = json.loads(raw_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise SyncError(422, "validation_error", "request body must be valid UTF-8 JSON") from exc

    push_req = parse_push_request(raw_obj, max_ops_per_push=settings.sync_max_ops_per_push)
    res = await sync_repo.push_ops(user.user_id, push_req, settings=settings)
    return JSONResponse(status_code=200, content=res.model_dump(), headers=_NO_STORE_HEADERS)


@router.get("/sync/settled/pull")
async def sync_settled_pull(
    request: Request,
    managed: Annotated[Any, Depends(auth_routes._require_managed_user)],
    sync_repo: Annotated[SyncSettledRepository, Depends(get_sync_repo)],
) -> JSONResponse:
    """Pull bounded topological delta of A-path settled epochs, records, ops, and tombstones."""
    _tenant, settings, user = managed
    qp = request.query_params
    allowed_keys = {"since_seq", "limit", "active_epoch_id"}
    for key in qp.keys():
        if key not in allowed_keys:
            raise SyncError(422, "validation_error", f"unexpected query parameter {key}")

    since_seq = _parse_strict_uint_query(
        qp.getlist("since_seq"),
        name="since_seq",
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
    active_vals = qp.getlist("active_epoch_id")
    active_epoch_id: Optional[str] = None
    if len(active_vals) > 1:
        raise SyncError(422, "validation_error", "duplicate query parameter active_epoch_id")
    if len(active_vals) == 1:
        cand = active_vals[0]
        if CANONICAL_LOWERCASE_UUID_RE.fullmatch(cand) is None:
            raise SyncError(422, "validation_error", "active_epoch_id must be canonical lowercase UUID")
        active_epoch_id = cand

    res = await sync_repo.pull_since(
        user.user_id,
        since_seq=since_seq,
        limit=limit,
        settings=settings,
        active_epoch_id=active_epoch_id,
    )
    return JSONResponse(status_code=200, content=res.model_dump(), headers=_NO_STORE_HEADERS)
