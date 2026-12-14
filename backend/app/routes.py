# backend/app/routes.py
# Spec: kline_trainer_modules_v1.4.md §四 B3 + backend/openapi.yaml (1.5)
#       + P0-2 design spec §3.2, §4.1-4.4, §7.1-7.2
"""FastAPI 路由层：认证租户边界、多租户租约预占/下载/确认、Local/S3 StorageProvider 与就绪探针。"""
from __future__ import annotations

import asyncio
import logging
from datetime import datetime, timezone
from typing import Any, Literal, Optional
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse

from app.auth import AuthError, TenantIdentity, is_managed_user_id, resolve_tenant_identity
from app.config import AppSettings, ConfigError, load_settings_from_env
from app.lease_logic import LEASE_TTL, ConfirmOutcome, DownloadOutcome, format_expires_at
from app.lease_repo import AsyncpgLeaseRepository, LeaseRepository, ManagedUserInactiveError
from app.storage import (
    LocalStorageProvider, PresignedUrlTarget, S3CompatibleStorageProvider,
    StorageError, StorageLeaseExpiredError, StorageProvider,
)
from app.training_set_paths import (
    TrainingSetLeafError, TrainingSetLeafNotFoundError, TrainingSetRootError,
)

logger = logging.getLogger(__name__)
router = APIRouter()

READYZ_DB_TIMEOUT_SECONDS = 2.0

# 进程级装配默认（main.py lifespan 装配；测试可经 app.dependency_overrides 覆写）
_default_repo: Optional[LeaseRepository] = None
_default_training_sets_dir: Optional[str] = None
_default_training_sets_root_identity: Optional[tuple[int, int]] = None
_default_settings: Optional[AppSettings] = None
_default_storage_provider: Optional[StorageProvider] = None
_default_rate_limiter: Optional[Any] = None


def set_default_repo(repo: LeaseRepository) -> None:
    global _default_repo
    _default_repo = repo


def get_repository() -> LeaseRepository:
    if _default_repo is None:
        raise RuntimeError("repository_not_configured")
    return _default_repo


get_repo = get_repository


def set_default_training_sets_dir(
    path: Optional[str],
    *,
    root_identity: Optional[tuple[int, int]] = None,
) -> None:
    global _default_training_sets_dir, _default_training_sets_root_identity
    _default_training_sets_dir = path
    _default_training_sets_root_identity = None if path is None else root_identity


def get_training_sets_dir() -> Optional[str]:
    return _default_training_sets_dir


def set_default_settings(settings: Optional[AppSettings]) -> None:
    global _default_settings
    _default_settings = settings


def get_settings() -> AppSettings:
    if _default_settings is not None:
        return _default_settings
    return load_settings_from_env()


def set_default_storage_provider(provider: Optional[StorageProvider]) -> None:
    global _default_storage_provider
    _default_storage_provider = provider


def build_storage_provider(
    settings: AppSettings,
    *,
    normalized_root: Optional[str] = None,
    root_identity: Optional[tuple[int, int]] = None,
) -> StorageProvider:
    if settings.storage_backend == "s3":
        if not (
            settings.s3_bucket
            and settings.s3_endpoint_url
            and settings.s3_region
            and settings.s3_access_key_id
            and settings.s3_secret_access_key
        ):
            raise ConfigError("S3 storage backend requires bucket, endpoint, region, and keys")
        return S3CompatibleStorageProvider(
            bucket=settings.s3_bucket, endpoint_url=settings.s3_endpoint_url,
            region_name=settings.s3_region, access_key_id=settings.s3_access_key_id,
            secret_access_key=settings.s3_secret_access_key, key_prefix=settings.s3_key_prefix,
            presign_ttl_seconds=settings.s3_presign_ttl_seconds,
            addressing_style=settings.s3_addressing_style,
            cache_policy=settings.training_set_cache_policy,
            strict_mode=(settings.auth_mode == "strict"),
            allow_insecure_http=settings.s3_allow_insecure_http,
        )
    root = normalized_root if normalized_root is not None else settings.training_sets_dir
    return LocalStorageProvider(
        root, expected_root_identity=root_identity, cache_policy=settings.training_set_cache_policy
    )


def get_storage_provider(
    request: Request,
    settings: AppSettings = Depends(get_settings),
    training_sets_dir: Optional[str] = Depends(get_training_sets_dir),
) -> StorageProvider:
    if get_training_sets_dir in request.app.dependency_overrides:
        return LocalStorageProvider(
            training_sets_dir, cache_policy=settings.training_set_cache_policy
        )
    if _default_storage_provider is not None and settings is _default_settings:
        return _default_storage_provider
    if settings.storage_backend == "s3":
        return build_storage_provider(settings)
    root = training_sets_dir if training_sets_dir is not None else settings.training_sets_dir
    expected_id = (
        _default_training_sets_root_identity
        if root is not None and root == _default_training_sets_dir
        else None
    )
    return LocalStorageProvider(
        root, expected_root_identity=expected_id, cache_policy=settings.training_set_cache_policy
    )


def set_default_rate_limiter(limiter: Optional[Any]) -> None:
    global _default_rate_limiter
    _default_rate_limiter = limiter


def get_rate_limiter() -> Optional[Any]:
    return _default_rate_limiter


def current_repository_kind() -> str:
    """当前进程装配的 repository 种类（仅字面量 asyncpg | inmemory）。"""
    return "asyncpg" if isinstance(_default_repo, AsyncpgLeaseRepository) else "inmemory"


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _authorize_tenant(
    request: Request,
    settings: AppSettings,
    limiter: Optional[Any],
) -> TenantIdentity:
    auth_headers = request.headers.getlist("authorization")
    if len(auth_headers) > 1:
        logger.warning("Authentication rejected: reason=auth_invalid_duplicate_header")
        raise AuthError("auth_invalid_duplicate_header")
    auth_header = auth_headers[0] if auth_headers else None
    tenant = resolve_tenant_identity(auth_header, settings)
    if limiter is not None and limiter.enabled and not tenant.is_anonymous_compat:
        decision = limiter.check_user(tenant.user_id)
        if not decision.allowed:
            raise HTTPException(
                status_code=429,
                detail="rate_limited",
                headers={"Retry-After": str(decision.retry_after)},
            )
    return tenant


async def _ensure_managed_tenant_live(
    request: Request,
    tenant: TenantIdentity,
    repo: LeaseRepository,
) -> None:
    if tenant.is_anonymous_compat or not is_managed_user_id(tenant.user_id):
        return
    from app.auth_routes import is_db_unavailable_error, resolve_auth_repo_for_request

    auth_repo = resolve_auth_repo_for_request(request, repo)
    if auth_repo is None:
        raise AuthError("auth_user_inactive")
    try:
        user = await auth_repo.get_user_by_id(tenant.user_id)
    except Exception as exc:
        if is_db_unavailable_error(exc):
            raise HTTPException(status_code=503, detail="service_unavailable") from None
        raise
    if user is None or user.status != "active":
        raise AuthError("auth_user_inactive")


async def require_tenant(
    request: Request,
    settings: AppSettings = Depends(get_settings),
    limiter: Optional[Any] = Depends(get_rate_limiter),
    repo: LeaseRepository = Depends(get_repository),
) -> TenantIdentity:
    tenant = _authorize_tenant(request, settings, limiter)
    await _ensure_managed_tenant_live(request, tenant, repo)
    return tenant


def require_tenant_ctx(
    tenant: TenantIdentity = Depends(require_tenant),
    settings: AppSettings = Depends(get_settings),
) -> tuple[TenantIdentity, AppSettings]:
    return tenant, settings


def _parse_bounded_count(raw: Optional[str]) -> Optional[int]:
    if raw is None:
        return None
    stripped = raw.strip()
    if not stripped or not (stripped.isascii() and stripped.isdigit()):
        return None
    try:
        value = int(stripped, 10)
    except ValueError:
        return None
    if not (1 <= value <= 100):
        return None
    return value


async def _reserve_meta_impl(count: int, repo: LeaseRepository, tenant: TenantIdentity) -> dict:
    from app.auth_routes import is_db_unavailable_error

    now = datetime.now(timezone.utc)
    lease_id = uuid4()
    expires_at = now + LEASE_TTL
    try:
        sets = await repo.reserve_meta(
            count=count, lease_id=lease_id, expires_at=expires_at, now=now, user_id=tenant.user_id
        )
    except ManagedUserInactiveError:
        raise AuthError("auth_user_inactive") from None
    except Exception as exc:
        if is_db_unavailable_error(exc):
            raise HTTPException(status_code=503, detail="service_unavailable") from None
        raise
    return {"lease_id": str(lease_id), "expires_at": format_expires_at(expires_at), "sets": sets}


@router.post("/training-sets/meta")
async def reserve_training_sets(
    count: Optional[int] = Query(default=None, ge=1, le=100),
    tenant: TenantIdentity = Depends(require_tenant),
    repo: LeaseRepository = Depends(get_repository),
):
    """主抽题入口（POST）：按 tenant.user_id 批量预占，保持 partial-200 契约。"""
    if count is None:
        return JSONResponse(status_code=422, content={"error": "validation_error"})
    return await _reserve_meta_impl(count, repo, tenant)


@router.get("/training-sets/meta")
async def reserve_training_sets_legacy_get(
    request: Request,
    count: Optional[str] = Query(default=None),
    settings: AppSettings = Depends(get_settings),
    limiter: Optional[Any] = Depends(get_rate_limiter),
    repo: LeaseRepository = Depends(get_repository),
):
    """兼容期过渡别名：仅 legacy_compat + ALLOW_LEGACY_GET_META=true 放行并附 Deprecation: true。"""
    if not (settings.auth_mode == "legacy_compat" and settings.allow_legacy_get_meta):
        return JSONResponse(
            status_code=405,
            content={"error": "method_not_allowed"},
            headers={"Allow": "POST"},
        )

    tenant = _authorize_tenant(request, settings, limiter)
    await _ensure_managed_tenant_live(request, tenant, repo)
    parsed_count = _parse_bounded_count(count)
    if parsed_count is None:
        return JSONResponse(status_code=422, content={"error": "validation_error"})
    payload = await _reserve_meta_impl(parsed_count, repo, tenant)
    return JSONResponse(content=payload, headers={"Deprecation": "true"})


def _resolve_storage_target(
    training_set_id: int,
    file_path: str,
    storage_provider: StorageProvider,
    authz: Any,
    *,
    tenant_user_id: str,
    now: datetime,
) -> tuple[Optional[Any], Optional[JSONResponse]]:
    try:
        target = storage_provider.resolve_download(
            file_path,
            content_hash=authz.content_hash,
            lease_expires_at=authz.lease_expires_at,
            now=now,
        )
        return target, None
    except TrainingSetLeafNotFoundError:
        return None, JSONResponse(status_code=404, content={"error": "not_found"})
    except TrainingSetLeafError as exc:
        logger.warning(
            "训练组叶子校验异常: id=%s file_path=%r error=%s",
            training_set_id, file_path, type(exc).__name__,
        )
        return None, JSONResponse(status_code=404, content={"error": "not_found"})
    except (TrainingSetRootError, OSError):
        logger.exception("读取训练组文件故障: id=%s file_path=%r", training_set_id, file_path)
        return None, JSONResponse(status_code=500, content={"error": "internal_error"})
    except StorageLeaseExpiredError:
        return None, JSONResponse(status_code=409, content={"error": "lease_expired"})
    except StorageError as exc:
        logger.error(
            "对象存储下载解析失败: id=%s user_id=%s error=%s",
            training_set_id, tenant_user_id, type(exc).__name__,
        )
        return None, JSONResponse(status_code=503, content={"error": "internal_error"})


def _format_download_response(
    training_set_id: int,
    lease_id: Optional[UUID],
    mode: Literal["stream", "json"],
    authz: Any,
    target: Any,
) -> Response:
    no_store = {"Cache-Control": "no-store", "Vary": "Authorization"}
    if isinstance(target, PresignedUrlTarget):
        if mode == "json":
            body: dict[str, object] = {
                "download_url": target.url,
                "expires_in": target.expires_in,
                "expires_at": format_expires_at(target.expires_at),
                "content_hash": target.content_hash,
                "cache_policy": target.cache_policy,
            }
            if target.sha256_hex is not None:
                body["sha256"] = target.sha256_hex
            return JSONResponse(status_code=200, content=body, headers=no_store)
        headers = {
            **no_store,
            "Location": target.url,
            "X-Training-Set-Cache-Policy": target.cache_policy,
        }
        if target.sha256_hex is not None:
            headers["X-Content-SHA256"] = target.sha256_hex
        return Response(status_code=307, headers=headers)

    if mode == "json":
        qs = f"mode=stream&lease_id={lease_id}" if lease_id is not None else "mode=stream"
        local_body: dict[str, object] = {
            "download_url": f"/training-set/{training_set_id}/download?{qs}",
            "content_hash": authz.content_hash or "",
            "content_md5": target.content_md5_b64,
            "sha256": target.sha256_hex,
            "cache_policy": target.cache_policy,
        }
        if authz.lease_expires_at is not None:
            local_body["expires_at"] = format_expires_at(authz.lease_expires_at)
        return JSONResponse(status_code=200, content=local_body, headers=no_store)

    return Response(
        content=target.data,
        media_type="application/zip",
        headers={
            "Content-MD5": target.content_md5_b64,
            "X-Content-SHA256": target.sha256_hex,
            "X-Training-Set-Cache-Policy": target.cache_policy,
        },
    )


@router.get("/training-set/{id}/download")
async def download_training_set(
    id: int,
    lease_id: Optional[UUID] = Query(default=None),
    mode: Literal["stream", "json"] = Query(default="stream"),
    ctx: tuple[TenantIdentity, AppSettings] = Depends(require_tenant_ctx),
    repo: LeaseRepository = Depends(get_repository),
    storage_provider: StorageProvider = Depends(get_storage_provider),
):
    """租约授权校验后通过 StorageProvider 分发（Local 字节流/JSON 或 S3 307/JSON）。"""
    tenant, settings = ctx
    allow_leaseless = settings.allow_legacy_leaseless_download and tenant.is_anonymous_compat
    if lease_id is None and not allow_leaseless:
        return JSONResponse(status_code=422, content={"error": "validation_error"})

    from app.auth_routes import is_db_unavailable_error

    now = _utc_now()
    try:
        authz = await repo.authorize_download(
            id, lease_id=lease_id, user_id=tenant.user_id, allow_leaseless=allow_leaseless,
            default_tenant_id=settings.default_tenant_id, now=now,
        )
    except ManagedUserInactiveError:
        raise AuthError("auth_user_inactive") from None
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return JSONResponse(status_code=503, content={"error": "service_unavailable"})
        raise
    if authz.outcome is DownloadOutcome.NOT_FOUND:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    if authz.outcome is DownloadOutcome.LEASE_INVALID or authz.file_path is None:
        return JSONResponse(status_code=409, content={"error": "lease_expired"})

    sign_now = _utc_now()
    if lease_id is not None and authz.lease_expires_at is not None:
        lease_exp_utc = (
            authz.lease_expires_at.replace(tzinfo=timezone.utc)
            if authz.lease_expires_at.tzinfo is None
            else authz.lease_expires_at.astimezone(timezone.utc)
        )
        if lease_exp_utc < sign_now:
            return JSONResponse(status_code=409, content={"error": "lease_expired"})

    target, err_resp = _resolve_storage_target(
        id, authz.file_path, storage_provider, authz, tenant_user_id=tenant.user_id, now=sign_now
    )
    if err_resp is not None:
        return err_resp
    return _format_download_response(id, lease_id, mode, authz, target)


@router.post("/training-set/{id}/confirm")
async def confirm_training_set(
    id: int,
    lease_id: Optional[UUID] = Query(default=None),
    tenant: TenantIdentity = Depends(require_tenant),
    repo: LeaseRepository = Depends(get_repository),
):
    """按 tenant.user_id 确认下载完成 → sent；幂等返回 200；越权/过期 409；未知 id 404。"""
    if lease_id is None:
        return JSONResponse(status_code=422, content={"error": "validation_error"})
    from app.auth_routes import is_db_unavailable_error

    now = datetime.now(timezone.utc)
    try:
        outcome = await repo.confirm(id, lease_id, now, user_id=tenant.user_id)
    except ManagedUserInactiveError:
        raise AuthError("auth_user_inactive") from None
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return JSONResponse(status_code=503, content={"error": "service_unavailable"})
        raise
    if outcome in (ConfirmOutcome.COMMIT_SENT, ConfirmOutcome.IDEMPOTENT_OK):
        return {"ok": True}
    if outcome is ConfirmOutcome.NOT_FOUND:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    return JSONResponse(status_code=409, content={"error": "lease_expired"})


async def _probe_conn(conn) -> tuple[bool, str]:
    one = await conn.fetchval("SELECT 1")
    if one != 1:
        return False, "db_select_failed"
    schema_ok = await conn.fetchval(
        """
        SELECT to_regclass('public.user_training_sets') IS NOT NULL
           AND to_regclass('public.users') IS NOT NULL
           AND to_regclass('public.refresh_tokens') IS NOT NULL
        """
    )
    if not schema_ok:
        return False, "schema_not_ready"
    return True, "asyncpg_ok"


async def _check_database_readiness(repo: LeaseRepository) -> tuple[bool, str]:
    if not isinstance(repo, AsyncpgLeaseRepository):
        return True, "inmemory"

    pool = repo._pool

    async def _probe() -> tuple[bool, str]:
        acq = pool.acquire()
        if hasattr(acq, "__aenter__"):
            async with acq as conn:
                return await _probe_conn(conn)
        conn = await acq
        try:
            return await _probe_conn(conn)
        finally:
            await pool.release(conn)

    try:
        return await asyncio.wait_for(_probe(), timeout=READYZ_DB_TIMEOUT_SECONDS)
    except asyncio.TimeoutError:
        return False, "db_timeout"
    except Exception:
        logger.warning("Readiness database probe failed")
        return False, "db_unavailable"


def _check_storage_readiness(request: Request) -> tuple[bool, str]:
    overrides = request.app.dependency_overrides
    if get_storage_provider in overrides:
        provider = overrides[get_storage_provider]()
        return provider.check_readiness()

    ts_dir_overridden = get_training_sets_dir in overrides
    ts_dir = (
        overrides[get_training_sets_dir]() if ts_dir_overridden else _default_training_sets_dir
    )

    if get_settings in overrides:
        settings = overrides[get_settings]()
        provider = get_storage_provider(
            request=request, settings=settings, training_sets_dir=ts_dir
        )
        return provider.check_readiness()

    if _default_storage_provider is not None and not ts_dir_overridden:
        return _default_storage_provider.check_readiness()

    if ts_dir_overridden:
        return LocalStorageProvider(ts_dir).check_readiness()

    try:
        settings = get_settings()
    except ConfigError:
        return LocalStorageProvider(_default_training_sets_dir).check_readiness()

    provider = get_storage_provider(request=request, settings=settings, training_sets_dir=ts_dir)
    return provider.check_readiness()


@router.get("/healthz")
async def healthz():
    """纯进程存活探针：无外部依赖，始终返回 200。"""
    return {"status": "ok"}


@router.get("/readyz")
async def readyz(
    request: Request,
    repo: LeaseRepository = Depends(get_repository),
):
    """依赖就绪探针：DB（2s 有界超时 + 0007 表存在检查，或 inmemory）+ Storage 配置/根目录检查。"""
    db_ready, db_status = await _check_database_readiness(repo)
    storage_ready, storage_status = _check_storage_readiness(request)
    ready = db_ready and storage_ready
    payload = {
        "status": "ok" if ready else "not_ready",
        "database": db_status,
        "storage": storage_status,
    }
    if ready:
        return payload
    return JSONResponse(status_code=503, content=payload)
