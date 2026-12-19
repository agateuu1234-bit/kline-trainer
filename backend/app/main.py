# backend/app/main.py
"""FastAPI 应用组合根：Fail-Closed 配置加载、0007 Schema 门禁、限流中间件、异常收口与 /health。"""
from __future__ import annotations

from contextlib import asynccontextmanager
from typing import Any, Mapping, Optional

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, PlainTextResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

import app.auth_routes as auth_routes
import app.routes as routes
import app.sync_settled_routes as sync_settled_routes
import app.sync_state_routes as sync_state_routes
from app.apple_auth import AppleAuthService
from app.auth import AuthError
from app.auth_repo import AsyncpgAuthRepository, InMemoryAuthRepository
from app.config import load_settings_from_env
from app.lease_repo import AsyncpgLeaseRepository, InMemoryLeaseRepository
from app.rate_limit import (
    EXEMPT_PROBE_PATHS,
    BoundedSlidingWindowRateLimiter,
)
from app.scrypt_pool import BoundedScryptPool
from app.sync_settled_models import SyncError
from app.sync_settled_repo import (
    AsyncpgSyncSettledRepository,
    InMemorySyncSettledRepository,
)
from app.sync_state_repo import (
    AsyncpgSyncStateRepository,
    InMemorySyncStateRepository,
)
from app.training_set_paths import verify_training_sets_root


@asynccontextmanager
async def lifespan(app: FastAPI):
    """加载并严格校验 AppSettings → 校验本地目录/构造 StorageProvider → 建池并校验 0007 表 →
    装配限流器与默认仓储；退出时在最内层 finally 中关闭连接池并复原全局状态。"""
    settings = load_settings_from_env()
    normalized_root: Optional[str] = None
    root_identity: Optional[tuple[int, int]] = None

    if settings.storage_backend == "local":
        if settings.database_url and not settings.training_sets_dir:
            raise RuntimeError("TRAINING_SETS_DIR must be set when DATABASE_URL is configured")
        if settings.training_sets_dir:
            normalized_root, root_identity = verify_training_sets_root(settings.training_sets_dir)

    storage_provider = routes.build_storage_provider(
        settings,
        normalized_root=normalized_root,
        root_identity=root_identity,
    )
    rate_limiter = BoundedSlidingWindowRateLimiter(
        enabled=settings.rate_limit_enabled,
        window_seconds=settings.rate_limit_window_seconds,
        ip_max_requests=settings.rate_limit_ip_max_requests,
        user_max_requests=settings.rate_limit_user_max_requests,
        auth_ip_max_requests=settings.auth_rate_limit_ip_max_requests,
        auth_email_max_requests=settings.auth_rate_limit_email_max_requests,
        max_buckets=settings.max_rate_limit_buckets,
        trusted_proxies=settings.rate_limit_trusted_proxies,
    )
    scrypt_pool = BoundedScryptPool(
        max_workers=settings.auth_scrypt_max_workers,
        max_inflight=settings.auth_scrypt_max_inflight,
    )

    pool = None
    try:
        if settings.database_url:
            import asyncpg

            pool = await asyncpg.create_pool(settings.database_url)
            conn = await pool.acquire()
            try:
                schema_ready = await conn.fetchval(
                    """
                    SELECT to_regclass('public.user_training_sets') IS NOT NULL
                       AND to_regclass('public.users') IS NOT NULL
                       AND to_regclass('public.refresh_tokens') IS NOT NULL
                       AND to_regclass('public.user_identities') IS NOT NULL
                       AND to_regclass('public.apple_auth_challenges') IS NOT NULL
                       AND to_regclass('public.apple_revocation_outbox') IS NOT NULL
                       AND to_regclass('public.sync_training_epochs') IS NOT NULL
                       AND to_regclass('public.sync_training_records') IS NOT NULL
                       AND to_regclass('public.sync_trade_operations') IS NOT NULL
                       AND to_regclass('public.sync_deleted_identities') IS NOT NULL
                       AND to_regclass('public.sync_settled_seq') IS NOT NULL
                       AND to_regclass('public.sync_user_settings') IS NOT NULL
                       AND to_regclass('public.sync_review_archives') IS NOT NULL
                       AND to_regclass('public.sync_pending_states') IS NOT NULL
                       AND to_regclass('public.sync_state_seq') IS NOT NULL
                    """
                )
            finally:
                await pool.release(conn)
            if not schema_ready:
                raise RuntimeError(
                    "Schema migration 0007/0008/0009/0010/0011 required: "
                    "public.user_training_sets, public.users, public.refresh_tokens, "
                    "public.user_identities, public.apple_auth_challenges, "
                    "public.apple_revocation_outbox, public.sync_training_epochs, "
                    "public.sync_training_records, public.sync_trade_operations, "
                    "public.sync_deleted_identities, public.sync_settled_seq, "
                    "public.sync_user_settings, public.sync_review_archives, "
                    "public.sync_pending_states, and public.sync_state_seq must exist"
                )
            routes.set_default_repo(AsyncpgLeaseRepository(pool))
            auth_routes.set_default_auth_repo(AsyncpgAuthRepository(pool))
            sync_settled_routes.set_default_sync_repo(AsyncpgSyncSettledRepository(pool))
            sync_state_routes.set_default_state_repo(AsyncpgSyncStateRepository(pool))
        else:
            mem_auth = InMemoryAuthRepository()
            mem_lease = InMemoryLeaseRepository(auth_repo=mem_auth)
            mem_auth._lease_repo = mem_lease
            mem_sync = InMemorySyncSettledRepository(auth_repo=mem_auth)
            mem_state = InMemorySyncStateRepository(auth_repo=mem_auth, settled_repo=mem_sync)
            routes.set_default_repo(mem_lease)
            auth_routes.set_default_auth_repo(mem_auth)
            sync_settled_routes.set_default_sync_repo(mem_sync)
            sync_state_routes.set_default_state_repo(mem_state)

        apple_auth_service = (
            AppleAuthService.from_settings(settings)
            if settings.apple_auth_enabled
            else None
        )
        routes.set_default_training_sets_dir(normalized_root, root_identity=root_identity)
        routes.set_default_settings(settings)
        routes.set_default_storage_provider(storage_provider)
        routes.set_default_rate_limiter(rate_limiter)
        auth_routes.set_default_scrypt_pool(scrypt_pool)
        auth_routes.set_default_apple_auth_service(apple_auth_service)

        yield
    finally:
        try:
            scrypt_pool.shutdown(wait=True)
        finally:
            try:
                if pool is not None:
                    await pool.close()
            finally:
                mem_auth_reset = InMemoryAuthRepository()
                mem_lease_reset = InMemoryLeaseRepository(auth_repo=mem_auth_reset)
                mem_auth_reset._lease_repo = mem_lease_reset
                mem_sync_reset = InMemorySyncSettledRepository(auth_repo=mem_auth_reset)
                mem_state_reset = InMemorySyncStateRepository(
                    auth_repo=mem_auth_reset, settled_repo=mem_sync_reset
                )
                routes.set_default_repo(mem_lease_reset)
                routes.set_default_training_sets_dir(None)
                routes.set_default_settings(None)
                routes.set_default_storage_provider(None)
                routes.set_default_rate_limiter(None)
                auth_routes.set_default_auth_repo(mem_auth_reset)
                auth_routes.set_default_scrypt_pool(None)
                auth_routes.set_default_apple_auth_service(None)
                sync_settled_routes.set_default_sync_repo(mem_sync_reset)
                sync_state_routes.set_default_state_repo(mem_state_reset)


app = FastAPI(title="Kline Trainer API", version="1.10", lifespan=lifespan)

# 默认 repo：无 DATABASE_URL 时用 InMemory（本地 dev / 测试基线）；
# 有 DSN 时 lifespan startup 覆盖为 Asyncpg*Repository(pool)。
_init_auth_repo = InMemoryAuthRepository()
_init_lease_repo = InMemoryLeaseRepository(auth_repo=_init_auth_repo)
_init_auth_repo._lease_repo = _init_lease_repo
_init_sync_repo = InMemorySyncSettledRepository(auth_repo=_init_auth_repo)
_init_state_repo = InMemorySyncStateRepository(
    auth_repo=_init_auth_repo, settled_repo=_init_sync_repo
)
routes.set_default_repo(_init_lease_repo)
auth_routes.set_default_auth_repo(_init_auth_repo)
sync_settled_routes.set_default_sync_repo(_init_sync_repo)
sync_state_routes.set_default_state_repo(_init_state_repo)

# 注册顺序：先加内层 BodyLimitMiddleware，再注册外层 rate_limit_middleware（后注册在最外层）
app.add_middleware(auth_routes.AuthBodyLimitMiddleware)
app.add_middleware(sync_settled_routes.SyncBodyLimitMiddleware)


def _is_no_store_json_path(path: str) -> bool:
    return (
        auth_routes.AuthBodyLimitMiddleware._is_auth_path(path)
        or sync_settled_routes.SyncBodyLimitMiddleware._is_sync_path(path)
    )


def _with_auth_headers(
    request: Request,
    headers: Optional[Mapping[str, str]] = None,
    *,
    force_no_store: bool = False,
) -> Optional[dict[str, str]]:
    merged = dict(headers) if headers else {}
    if force_no_store or _is_no_store_json_path(request.url.path):
        merged["Cache-Control"] = "no-store"
        merged["Pragma"] = "no-cache"
    return merged or None


@app.middleware("http")
async def rate_limit_middleware(request: Request, call_next):
    if request.url.path in EXEMPT_PROBE_PATHS:
        return await call_next(request)
    override = app.dependency_overrides.get(routes.get_rate_limiter)
    limiter = override() if override is not None else routes.get_rate_limiter()
    if limiter is not None and limiter.enabled:
        peer_ip = request.client.host if request.client else None
        xff_values = request.headers.getlist("x-forwarded-for")
        xff = ", ".join(xff_values) if xff_values else None
        decision = limiter.check_ip(peer_ip=peer_ip, x_forwarded_for=xff)
        if not decision.allowed:
            return JSONResponse(
                status_code=429,
                content={"error": "rate_limited"},
                headers=_with_auth_headers(
                    request, {"Retry-After": str(decision.retry_after)}
                ),
            )
    response = await call_next(request)
    if _is_no_store_json_path(request.url.path):
        response.headers.setdefault("Cache-Control", "no-store")
        response.headers.setdefault("Pragma", "no-cache")
    return response


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(request: Request, _exc: RequestValidationError):
    return JSONResponse(
        status_code=422,
        content={"error": "validation_error"},
        headers=_with_auth_headers(request),
    )


@app.exception_handler(AuthError)
async def auth_exception_handler(request: Request, exc: AuthError):
    return JSONResponse(
        status_code=exc.status_code,
        content=exc.body,
        headers=_with_auth_headers(request, exc.headers, force_no_store=True),
    )


@app.exception_handler(SyncError)
async def sync_exception_handler(request: Request, exc: SyncError):
    body: dict[str, Any] = {"error": exc.code}
    if exc.extra:
        body.update(exc.extra)
    return JSONResponse(
        status_code=exc.status_code,
        content=body,
        headers=_with_auth_headers(request, force_no_store=True),
    )


@app.exception_handler(StarletteHTTPException)
async def http_exception_handler(request: Request, exc: StarletteHTTPException):
    headers = _with_auth_headers(request, exc.headers)
    if exc.status_code == 405:
        return JSONResponse(
            status_code=405,
            content={"error": "method_not_allowed"},
            headers=headers,
        )
    if exc.status_code == 429:
        return JSONResponse(
            status_code=429,
            content={"error": "rate_limited"},
            headers=headers,
        )
    if exc.status_code == 503 and exc.detail == "service_unavailable":
        return JSONResponse(
            status_code=503,
            content={"error": "service_unavailable"},
            headers=headers,
        )
    if _is_no_store_json_path(request.url.path):
        code_map = {
            400: "validation_error",
            401: "unauthorized",
            403: "unauthorized",
            404: "not_found",
            405: "method_not_allowed",
            409: "validation_error",
            413: "payload_too_large",
            422: "validation_error",
            429: "rate_limited",
            503: "service_unavailable",
        }
        default_code = "internal_error" if exc.status_code >= 500 else "validation_error"
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": code_map.get(exc.status_code, default_code)},
            headers=headers,
        )
    return JSONResponse(
        status_code=exc.status_code,
        content={"detail": exc.detail},
        headers=headers,
    )


@app.exception_handler(Exception)
async def internal_exception_handler(request: Request, _exc: Exception):
    if _is_no_store_json_path(request.url.path):
        return JSONResponse(
            status_code=500,
            content={"error": "internal_error"},
            headers=_with_auth_headers(request, force_no_store=True),
        )
    return PlainTextResponse("Internal Server Error", status_code=500)


app.include_router(routes.router)
app.include_router(auth_routes.router)
app.include_router(sync_settled_routes.router)
app.include_router(sync_state_routes.router)


@app.get("/health")
async def health():
    """既有部署身份端点：保持原契约与响应体不变。"""
    return {"status": "ok", "repository": routes.current_repository_kind()}
