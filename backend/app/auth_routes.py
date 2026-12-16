"""FastAPI auth routes & pure ASGI 64 KiB pre-routing body limit middleware."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
import json
import re
import time
from typing import Annotated, Any, Literal, Optional
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, field_validator
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from app import routes as lease_routes
from app.apple_auth import (
    AppleAuthService,
    AppleTokenExchangeAuthError,
    AppleTokenInvalidError,
    AppleUpstreamUnavailableError,
)
from app.apple_outbox import deliver_outbox_items
from app.auth import AuthError, TenantIdentity, is_managed_user_id, mint_access_token
from app.auth_repo import (
    AccountInactiveError,
    AppleIdentityConflictError,
    AppleOutboxHandoffCommittedError,
    ApplePasswordRequiredError,
    AsyncpgAuthRepository,
    AuthRepository,
    EmailAlreadyExistsError,
    InMemoryAuthRepository,
    InvalidRefreshTokenError,
    UserNotFoundError,
    UserRecord,
)
from app.config import AppSettings
from app.scrypt_pool import BoundedScryptPool, ScryptPoolSaturatedError

MAX_AUTH_BODY_BYTES = 65536
_NO_STORE_HEADERS = {
    "Cache-Control": "no-store",
    "Pragma": "no-cache",
}
_EMAIL_RE = re.compile(
    r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$"
)
_CTRL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")

router = APIRouter()

_default_auth_repo: Optional[AuthRepository] = None
_default_scrypt_pool: Optional[BoundedScryptPool] = None
_default_apple_auth_service: Optional[AppleAuthService] = None


def set_default_auth_repo(repo: Optional[AuthRepository]) -> None:
    global _default_auth_repo
    _default_auth_repo = repo


def get_auth_repository() -> AuthRepository:
    global _default_auth_repo
    if _default_auth_repo is None:
        _default_auth_repo = InMemoryAuthRepository()
    return _default_auth_repo


def set_default_scrypt_pool(pool: Optional[BoundedScryptPool]) -> None:
    global _default_scrypt_pool
    _default_scrypt_pool = pool


def get_scrypt_pool() -> BoundedScryptPool:
    global _default_scrypt_pool
    if _default_scrypt_pool is None:
        settings = lease_routes.get_settings()
        _default_scrypt_pool = BoundedScryptPool(
            max_workers=settings.auth_scrypt_max_workers,
            max_inflight=settings.auth_scrypt_max_inflight,
        )
    return _default_scrypt_pool


def set_default_apple_auth_service(service: Optional[AppleAuthService]) -> None:
    global _default_apple_auth_service
    _default_apple_auth_service = service


def get_apple_auth_service() -> Optional[AppleAuthService]:
    return _default_apple_auth_service


def _now_unix() -> int:
    return int(time.time())


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def is_db_unavailable_error(exc: BaseException) -> bool:
    """Return True when an exception indicates DB unavailability rather than domain/constraint failure."""
    if isinstance(exc, (TimeoutError, ConnectionError)):
        return True
    mod = getattr(type(exc), "__module__", "")
    if mod.startswith("asyncpg"):
        sqlstate = getattr(exc, "sqlstate", None)
        # Integrity / check violations are domain-level, not DB outages.
        if isinstance(sqlstate, str) and sqlstate.startswith(("22", "23")):
            return False
        return True
    return False


def _format_utc_z(dt: datetime) -> str:
    utc_dt = dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)
    return utc_dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def _no_store_json(
    status_code: int,
    content: dict[str, Any],
    extra_headers: Optional[dict[str, str]] = None,
) -> JSONResponse:
    headers = dict(_NO_STORE_HEADERS)
    if extra_headers:
        headers.update(extra_headers)
    return JSONResponse(status_code=status_code, content=content, headers=headers)


def _service_unavailable_response(*, retry_after: Optional[str] = None) -> JSONResponse:
    headers = {"Retry-After": retry_after} if retry_after is not None else None
    return _no_store_json(503, {"error": "service_unavailable"}, headers)


def _has_control_chars(value: str) -> bool:
    return bool(_CTRL_CHARS_RE.search(value))


def _normalize_and_validate_email(value: Any) -> str:
    if not isinstance(value, str) or _has_control_chars(value):
        raise ValueError("invalid email")
    normalized = value.strip().lower()
    if (
        not normalized.isascii()
        or not (3 <= len(normalized) <= 254)
        or not _EMAIL_RE.fullmatch(normalized)
    ):
        raise ValueError("invalid email")
    return normalized


def _validate_password_bounds(value: Any, *, min_len: int) -> str:
    if not isinstance(value, str):
        raise ValueError("invalid password")
    if len(value) < min_len or len(value) > 128 or len(value.encode("utf-8")) > 256:
        raise ValueError("invalid password length")
    if not value.strip():
        raise ValueError("password cannot be whitespace only")
    return value


def _normalize_optional_text(
    value: Any, *, max_chars: int, max_utf8_bytes: int
) -> Optional[str]:
    if value is None:
        return None
    if not isinstance(value, str) or _has_control_chars(value):
        raise ValueError("invalid text field")
    trimmed = value.strip()
    if not trimmed:
        return None
    if len(trimmed) > max_chars or len(trimmed.encode("utf-8")) > max_utf8_bytes:
        raise ValueError("text field too long")
    return trimmed


def _validate_refresh_token(value: Any) -> str:
    if not isinstance(value, str) or _has_control_chars(value):
        raise ValueError("invalid refresh_token")
    if not (1 <= len(value) <= 512) or any(ch.isspace() for ch in value):
        raise ValueError("invalid refresh_token")
    return value


class RegisterRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    email: str
    password: str
    display_name: Optional[str] = None
    device_info: Optional[str] = None

    @field_validator("email")
    @classmethod
    def _v_email(cls, v: Any) -> str:
        return _normalize_and_validate_email(v)

    @field_validator("password")
    @classmethod
    def _v_password(cls, v: Any) -> str:
        return _validate_password_bounds(v, min_len=8)

    @field_validator("display_name")
    @classmethod
    def _v_display_name(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=64, max_utf8_bytes=256)

    @field_validator("device_info")
    @classmethod
    def _v_device_info(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=256, max_utf8_bytes=512)


class LoginRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    email: str
    password: str
    device_info: Optional[str] = None

    @field_validator("email")
    @classmethod
    def _v_email(cls, v: Any) -> str:
        return _normalize_and_validate_email(v)

    @field_validator("password")
    @classmethod
    def _v_password(cls, v: Any) -> str:
        return _validate_password_bounds(v, min_len=1)

    @field_validator("device_info")
    @classmethod
    def _v_device_info(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=256, max_utf8_bytes=512)


class RefreshRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    refresh_token: str
    device_info: Optional[str] = None

    @field_validator("refresh_token")
    @classmethod
    def _v_refresh_token(cls, v: Any) -> str:
        return _validate_refresh_token(v)

    @field_validator("device_info")
    @classmethod
    def _v_device_info(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=256, max_utf8_bytes=512)


class LogoutRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    refresh_token: str

    @field_validator("refresh_token")
    @classmethod
    def _v_refresh_token(cls, v: Any) -> str:
        return _validate_refresh_token(v)


def _validate_nonempty_token(
    value: Any, *, field_name: str, max_len: int
) -> str:
    if not isinstance(value, str) or _has_control_chars(value):
        raise ValueError(f"invalid {field_name}")
    trimmed = value.strip()
    if not trimmed or len(trimmed) > max_len:
        raise ValueError(f"invalid {field_name}")
    return trimmed


class AppleChallengeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    purpose: Literal["login", "link"]


class AppleAuthRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    identity_token: str
    authorization_code: Optional[str] = None
    display_name: Optional[str] = None
    device_info: Optional[str] = None

    @field_validator("identity_token")
    @classmethod
    def _v_identity_token(cls, v: Any) -> str:
        return _validate_nonempty_token(v, field_name="identity_token", max_len=16384)

    @field_validator("authorization_code")
    @classmethod
    def _v_auth_code(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=2048, max_utf8_bytes=2048)

    @field_validator("display_name")
    @classmethod
    def _v_display_name(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=64, max_utf8_bytes=256)

    @field_validator("device_info")
    @classmethod
    def _v_device_info(cls, v: Any) -> Optional[str]:
        return _normalize_optional_text(v, max_chars=256, max_utf8_bytes=512)


class AppleLinkRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    password: str
    identity_token: str
    authorization_code: str

    @field_validator("password")
    @classmethod
    def _v_password(cls, v: Any) -> str:
        return _validate_password_bounds(v, min_len=1)

    @field_validator("identity_token")
    @classmethod
    def _v_identity_token(cls, v: Any) -> str:
        return _validate_nonempty_token(v, field_name="identity_token", max_len=16384)

    @field_validator("authorization_code")
    @classmethod
    def _v_auth_code(cls, v: Any) -> str:
        return _validate_nonempty_token(v, field_name="authorization_code", max_len=2048)


def _user_profile_dict(user: UserRecord) -> dict[str, Any]:
    return {
        "user_id": user.user_id,
        "email": user.email,
        "display_name": user.display_name,
        "status": user.status,
        "created_at": _format_utc_z(user.created_at),
        "linked_providers": list(user.linked_providers),
    }


def _session_payload(
    *,
    settings: AppSettings,
    user: UserRecord,
    refresh_token: str,
    auth_time_unix: int,
    now_unix: int,
) -> dict[str, Any]:
    access_token = mint_access_token(
        settings,
        user_id=user.user_id,
        auth_time=auth_time_unix,
        now=now_unix,
    )
    return {
        "user": _user_profile_dict(user),
        "tokens": {
            "access_token": access_token,
            "refresh_token": refresh_token,
            "token_type": "bearer",
            "expires_in": settings.auth_access_token_ttl_seconds,
        },
    }


class AuthBodyLimitMiddleware:
    """Pure ASGI pre-routing 64 KiB body cap for all /auth and /auth/* requests."""

    def __init__(self, app: ASGIApp, max_body_bytes: int = MAX_AUTH_BODY_BYTES) -> None:
        self.app = app
        self.max_body_bytes = max_body_bytes

    @staticmethod
    def _is_auth_path(path: str) -> bool:
        return path == "/auth" or path.startswith("/auth/")

    @staticmethod
    async def _send_json(send: Send, status: int, error_code: str) -> None:
        payload = json.dumps({"error": error_code}, separators=(",", ":")).encode("utf-8")
        await send(
            {
                "type": "http.response.start",
                "status": status,
                "headers": [
                    (b"content-type", b"application/json"),
                    (b"content-length", str(len(payload)).encode("ascii")),
                    (b"cache-control", b"no-store"),
                    (b"pragma", b"no-cache"),
                ],
            }
        )
        await send({"type": "http.response.body", "body": payload, "more_body": False})

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        path = scope.get("path", "")
        if not self._is_auth_path(path):
            await self.app(scope, receive, send)
            return

        # Inspect Content-Length before reading body
        cl_values: list[int] = []
        for name, raw_val in scope.get("headers") or ():
            if name.lower() == b"content-length":
                try:
                    decoded = raw_val.decode("ascii").strip()
                except UnicodeDecodeError:
                    await self._send_json(send, 422, "validation_error")
                    return
                if not decoded or not decoded.isdigit():
                    await self._send_json(send, 422, "validation_error")
                    return
                cl_values.append(int(decoded, 10))

        if len(set(cl_values)) > 1:
            await self._send_json(send, 422, "validation_error")
            return
        if cl_values and cl_values[0] > self.max_body_bytes:
            await self._send_json(send, 413, "payload_too_large")
            return

        # Eagerly buffer up to max_body_bytes before routing; return 422 without invoking
        # downstream app on partial disconnect so any wrapping BaseHTTPMiddleware never hits NoResponse.
        chunks: list[bytes] = []
        total_bytes = 0
        body_complete = False
        while True:
            event = await receive()
            ev_type = event.get("type")
            if ev_type == "http.disconnect":
                await self._send_json(send, 422, "validation_error")
                return
            if ev_type != "http.request":
                continue
            chunk = event.get("body", b"")
            if chunk:
                total_bytes += len(chunk)
                if total_bytes > self.max_body_bytes:
                    await self._send_json(send, 413, "payload_too_large")
                    return
                chunks.append(chunk)
            if not event.get("more_body", False):
                body_complete = True
                break

        if not body_complete:
            await self._send_json(send, 422, "validation_error")
            return

        buffered = b"".join(chunks)
        body_sent = False

        async def replay_receive() -> Message:
            nonlocal body_sent
            if not body_sent:
                body_sent = True
                return {"type": "http.request", "body": buffered, "more_body": False}
            return await receive()

        await self.app(scope, replay_receive, send)


def _check_auth_rate_limits(
    request: Request,
    limiter: Optional[Any],
    *,
    email: Optional[str] = None,
) -> Optional[JSONResponse]:
    if limiter is None or not limiter.enabled:
        return None
    peer_ip = request.client.host if request.client else None
    xff_values = request.headers.getlist("x-forwarded-for")
    xff = ", ".join(xff_values) if xff_values else None

    ip_dec = limiter.check_auth_ip(peer_ip=peer_ip, x_forwarded_for=xff)
    if not ip_dec.allowed:
        return _no_store_json(
            429,
            {"error": "rate_limited"},
            {"Retry-After": str(ip_dec.retry_after)},
        )
    if email is not None:
        email_dec = limiter.check_auth_email(
            peer_ip=peer_ip, email=email, x_forwarded_for=xff
        )
        if not email_dec.allowed:
            return _no_store_json(
                429,
                {"error": "rate_limited"},
                {"Retry-After": str(email_dec.retry_after)},
            )
    return None


@router.post("/auth/register")
async def auth_register(
    request: Request,
    body: RegisterRequest,
    settings: AppSettings = Depends(lease_routes.get_settings),
    limiter: Optional[Any] = Depends(lease_routes.get_rate_limiter),
    auth_repo: AuthRepository = Depends(get_auth_repository),
    scrypt_pool: BoundedScryptPool = Depends(get_scrypt_pool),
):
    rl_resp = _check_auth_rate_limits(request, limiter, email=body.email)
    if rl_resp is not None:
        return rl_resp

    if settings.auth_jwt_secret is None:
        return _service_unavailable_response()

    try:
        password_hash = await scrypt_pool.hash_password(body.password)
    except ScryptPoolSaturatedError:
        return _service_unavailable_response(retry_after="1")

    now_dt = _utc_now()
    now_unix = int(now_dt.timestamp())
    try:
        user, raw_refresh, _family_id, _exp = await auth_repo.create_user_with_refresh_session(
            email=body.email,
            password_hash=password_hash,
            display_name=body.display_name,
            now=now_dt,
            refresh_ttl_seconds=settings.auth_refresh_token_ttl_seconds,
            device_info=body.device_info,
        )
    except EmailAlreadyExistsError:
        return _no_store_json(409, {"error": "email_already_registered"})
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return _no_store_json(
        201,
        _session_payload(
            settings=settings,
            user=user,
            refresh_token=raw_refresh,
            auth_time_unix=now_unix,
            now_unix=now_unix,
        ),
    )


@router.post("/auth/login")
async def auth_login(
    request: Request,
    body: LoginRequest,
    settings: AppSettings = Depends(lease_routes.get_settings),
    limiter: Optional[Any] = Depends(lease_routes.get_rate_limiter),
    auth_repo: AuthRepository = Depends(get_auth_repository),
    scrypt_pool: BoundedScryptPool = Depends(get_scrypt_pool),
):
    rl_resp = _check_auth_rate_limits(request, limiter, email=body.email)
    if rl_resp is not None:
        return rl_resp

    if settings.auth_jwt_secret is None:
        return _service_unavailable_response()

    try:
        user = await auth_repo.get_user_by_email(body.email)
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    if user is None or user.password_hash is None:
        try:
            await scrypt_pool.verify_dummy_password(body.password)
        except ScryptPoolSaturatedError:
            return _service_unavailable_response(retry_after="1")
        return _no_store_json(401, {"error": "invalid_credentials"})

    try:
        verified = await scrypt_pool.verify_password(body.password, user.password_hash)
    except ScryptPoolSaturatedError:
        return _service_unavailable_response(retry_after="1")

    if not verified or user.status != "active":
        return _no_store_json(401, {"error": "invalid_credentials"})

    now_dt = _utc_now()
    now_unix = int(now_dt.timestamp())
    expires_at = now_dt + timedelta(seconds=settings.auth_refresh_token_ttl_seconds)
    try:
        raw_refresh, _family_id = await auth_repo.issue_refresh_session(
            user.user_id,
            auth_time=now_dt,
            expires_at=expires_at,
            device_info=body.device_info,
        )
    except (UserNotFoundError, AccountInactiveError):
        return _no_store_json(401, {"error": "invalid_credentials"})
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return _no_store_json(
        200,
        _session_payload(
            settings=settings,
            user=user,
            refresh_token=raw_refresh,
            auth_time_unix=now_unix,
            now_unix=now_unix,
        ),
    )


@router.post("/auth/refresh")
async def auth_refresh(
    request: Request,
    body: RefreshRequest,
    settings: AppSettings = Depends(lease_routes.get_settings),
    limiter: Optional[Any] = Depends(lease_routes.get_rate_limiter),
    auth_repo: AuthRepository = Depends(get_auth_repository),
):
    rl_resp = _check_auth_rate_limits(request, limiter)
    if rl_resp is not None:
        return rl_resp

    if settings.auth_jwt_secret is None:
        return _service_unavailable_response()

    try:
        res = await auth_repo.rotate_refresh_token(
            body.refresh_token,
            now_fn=_utc_now,
            device_info=body.device_info,
        )
    except InvalidRefreshTokenError:
        return _no_store_json(
            401,
            {"error": "unauthorized"},
            {"WWW-Authenticate": "Bearer"},
        )
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return _no_store_json(
        200,
        _session_payload(
            settings=settings,
            user=res.user,
            refresh_token=res.new_refresh_token,
            auth_time_unix=int(res.auth_time.timestamp()),
            now_unix=int(res.rotated_at.timestamp()),
        ),
    )


@router.post("/auth/logout")
async def auth_logout(
    request: Request,
    body: LogoutRequest,
    limiter: Optional[Any] = Depends(lease_routes.get_rate_limiter),
    auth_repo: AuthRepository = Depends(get_auth_repository),
):
    rl_resp = _check_auth_rate_limits(request, limiter)
    if rl_resp is not None:
        return rl_resp

    try:
        await auth_repo.revoke_refresh_token(body.refresh_token, now=_utc_now())
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return Response(status_code=204, headers=_NO_STORE_HEADERS)


async def _require_managed_user(
    request: Request,
    settings: AppSettings = Depends(lease_routes.get_settings),
    limiter: Optional[Any] = Depends(lease_routes.get_rate_limiter),
    auth_repo: AuthRepository = Depends(get_auth_repository),
) -> tuple[TenantIdentity, AppSettings, UserRecord]:
    # Never fall back to legacy_compat on /auth/me or /auth/account.
    auth_headers = request.headers.getlist("authorization")
    if not auth_headers:
        raise AuthError("auth_missing")
    tenant = lease_routes._authorize_tenant(request, settings, limiter)
    if (
        tenant.is_anonymous_compat
        or not is_managed_user_id(tenant.user_id)
        or tenant.auth_time is None
    ):
        raise AuthError("auth_managed_user_required")

    try:
        user = await auth_repo.get_user_by_id(tenant.user_id)
    except Exception as exc:
        if is_db_unavailable_error(exc):
            raise HTTPException(
                status_code=503,
                detail="service_unavailable",
                headers=_NO_STORE_HEADERS,
            ) from None
        raise

    if user is None or user.status != "active":
        raise AuthError("auth_user_inactive")

    return tenant, settings, user


require_managed_user = _require_managed_user


@router.get("/auth/me")
async def auth_me(
    ctx: tuple[TenantIdentity, AppSettings, UserRecord] = Depends(_require_managed_user),
):
    _tenant, _settings, user = ctx
    return _no_store_json(200, {"user": _user_profile_dict(user)})


def _unauthorized_no_store() -> JSONResponse:
    return _no_store_json(
        401,
        {"error": "unauthorized"},
        {"WWW-Authenticate": "Bearer"},
    )


async def _best_effort_deliver_handoff(
    auth_repo: AuthRepository,
    apple_auth_service: AppleAuthService,
    settings: AppSettings,
    outbox_id: UUID,
) -> None:
    try:
        await deliver_outbox_items(
            auth_repo,
            apple_auth_service,
            outbox_ids=[outbox_id],
            enabled=settings.apple_auth_enabled,
            lease_seconds=settings.apple_revocation_lease_seconds,
            max_attempts=settings.apple_revocation_max_attempts,
            now_fn=_utc_now,
        )
    except Exception:  # noqa: BLE001
        return


@router.post("/auth/apple/challenge")
async def auth_apple_challenge(
    request: Request,
    body: AppleChallengeRequest,
    settings: Annotated[AppSettings, Depends(lease_routes.get_settings)],
    limiter: Annotated[Optional[Any], Depends(lease_routes.get_rate_limiter)],
    auth_repo: Annotated[AuthRepository, Depends(get_auth_repository)],
    apple_auth_service: Annotated[Optional[AppleAuthService], Depends(get_apple_auth_service)],
):
    target_user_id: Optional[str] = None
    if body.purpose == "link":
        tenant, settings, _user = await _require_managed_user(
            request, settings, limiter, auth_repo
        )
        target_user_id = tenant.user_id
    else:
        rl_resp = _check_auth_rate_limits(request, limiter)
        if rl_resp is not None:
            return rl_resp

    if not settings.apple_auth_enabled or apple_auth_service is None:
        return _service_unavailable_response()

    now_dt = _utc_now()
    expires_at = now_dt + timedelta(seconds=settings.apple_challenge_ttl_seconds)
    try:
        nonce = await auth_repo.create_apple_challenge(
            purpose=body.purpose,
            user_id=target_user_id,
            expires_at=expires_at,
            now=now_dt,
        )
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return _no_store_json(
        200,
        {
            "nonce": nonce,
            "purpose": body.purpose,
            "expires_at": _format_utc_z(expires_at),
        },
    )


@router.post("/auth/apple")
async def auth_apple(
    request: Request,
    body: AppleAuthRequest,
    settings: Annotated[AppSettings, Depends(lease_routes.get_settings)],
    limiter: Annotated[Optional[Any], Depends(lease_routes.get_rate_limiter)],
    auth_repo: Annotated[AuthRepository, Depends(get_auth_repository)],
    apple_auth_service: Annotated[Optional[AppleAuthService], Depends(get_apple_auth_service)],
):
    rl_resp = _check_auth_rate_limits(request, limiter)
    if rl_resp is not None:
        return rl_resp

    if (
        settings.auth_jwt_secret is None
        or not settings.apple_auth_enabled
        or apple_auth_service is None
    ):
        return _service_unavailable_response()

    try:
        verified = await apple_auth_service.verify_identity_token(body.identity_token)
    except (AppleTokenInvalidError, AppleTokenExchangeAuthError):
        return _unauthorized_no_store()
    except AppleUpstreamUnavailableError:
        return _service_unavailable_response()

    now_dt = _utc_now()
    try:
        consumed = await auth_repo.consume_apple_challenge(
            verified.nonce,
            purpose="login",
            user_id=None,
            now=now_dt,
        )
        if not consumed:
            return _unauthorized_no_store()
        existing_user = await auth_repo.get_user_by_apple_subject(verified.subject)
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    if existing_user is not None and existing_user.status != "active":
        return _unauthorized_no_store()
    if existing_user is None and not body.authorization_code:
        return _no_store_json(422, {"error": "validation_error"})

    candidate_new_user_id = (
        None if existing_user is not None else f"usr_{uuid4().hex}"
    )
    target_user_id = (
        existing_user.user_id
        if existing_user is not None
        else candidate_new_user_id
    )
    assert target_user_id is not None

    encrypted_ct: Optional[str] = None
    resolved_email = verified.email
    reencrypt_fn = None

    if body.authorization_code is not None:
        try:
            ex = await apple_auth_service.exchange_authorization_code(
                body.authorization_code,
                client_id=verified.audience,
                expected_subject=verified.subject,
                expected_nonce=verified.nonce,
            )
        except (AppleTokenInvalidError, AppleTokenExchangeAuthError):
            return _unauthorized_no_store()
        except AppleUpstreamUnavailableError:
            return _service_unavailable_response()

        encrypted_ct = apple_auth_service.cipher.encrypt(
            ex.refresh_token,
            user_id=target_user_id,
            apple_client_id=verified.audience,
        )
        if ex.email is not None:
            resolved_email = ex.email
        reencrypt_fn = lambda win_uid, rt=ex.refresh_token, aud=verified.audience: (
            apple_auth_service.cipher.encrypt(
                rt,
                user_id=win_uid,
                apple_client_id=aud,
            )
        )

    persist_now = _utc_now()
    try:
        auth_res = await auth_repo.authenticate_or_create_apple_user(
            provider_subject=verified.subject,
            apple_client_id=verified.audience,
            email=resolved_email,
            display_name=body.display_name,
            known_user_id=existing_user.user_id if existing_user is not None else None,
            candidate_new_user_id=candidate_new_user_id,
            encrypted_refresh_token=encrypted_ct,
            now=persist_now,
            refresh_ttl_seconds=settings.auth_refresh_token_ttl_seconds,
            device_info=body.device_info,
            reencrypt_for_user=reencrypt_fn,
        )
    except AppleOutboxHandoffCommittedError as exc:
        await _best_effort_deliver_handoff(
            auth_repo, apple_auth_service, settings, exc.outbox_id
        )
        return _unauthorized_no_store()
    except (UserNotFoundError, AccountInactiveError):
        return _unauthorized_no_store()
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    now_unix = int(auth_res.auth_time.timestamp())
    return _no_store_json(
        200,
        _session_payload(
            settings=settings,
            user=auth_res.user,
            refresh_token=auth_res.raw_refresh_token,
            auth_time_unix=now_unix,
            now_unix=now_unix,
        ),
    )


@router.post("/auth/apple/link")
async def auth_apple_link(
    request: Request,
    body: AppleLinkRequest,
    ctx: Annotated[tuple[TenantIdentity, AppSettings, UserRecord], Depends(_require_managed_user)],
    limiter: Annotated[Optional[Any], Depends(lease_routes.get_rate_limiter)],
    auth_repo: Annotated[AuthRepository, Depends(get_auth_repository)],
    scrypt_pool: Annotated[BoundedScryptPool, Depends(get_scrypt_pool)],
    apple_auth_service: Annotated[Optional[AppleAuthService], Depends(get_apple_auth_service)],
):
    tenant, settings, user = ctx
    rl_resp = _check_auth_rate_limits(request, limiter)
    if rl_resp is not None:
        return rl_resp

    if not settings.apple_auth_enabled or apple_auth_service is None:
        return _service_unavailable_response()

    if user.password_hash is None:
        try:
            await scrypt_pool.verify_dummy_password(body.password)
        except ScryptPoolSaturatedError:
            return _no_store_json(
                503,
                {"error": "service_unavailable"},
                {"Retry-After": "1"},
            )
        return _no_store_json(401, {"error": "invalid_credentials"})

    try:
        verified_pw = await scrypt_pool.verify_password(body.password, user.password_hash)
    except ScryptPoolSaturatedError:
        return _no_store_json(
            503,
            {"error": "service_unavailable"},
            {"Retry-After": "1"},
        )
    if not verified_pw:
        return _no_store_json(401, {"error": "invalid_credentials"})

    try:
        verified = await apple_auth_service.verify_identity_token(body.identity_token)
    except (AppleTokenInvalidError, AppleTokenExchangeAuthError):
        return _unauthorized_no_store()
    except AppleUpstreamUnavailableError:
        return _service_unavailable_response()

    now_dt = _utc_now()
    try:
        consumed = await auth_repo.consume_apple_challenge(
            verified.nonce,
            purpose="link",
            user_id=tenant.user_id,
            now=now_dt,
        )
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise
    if not consumed:
        return _unauthorized_no_store()

    try:
        ex = await apple_auth_service.exchange_authorization_code(
            body.authorization_code,
            client_id=verified.audience,
            expected_subject=verified.subject,
            expected_nonce=verified.nonce,
        )
    except (AppleTokenInvalidError, AppleTokenExchangeAuthError):
        return _unauthorized_no_store()
    except AppleUpstreamUnavailableError:
        return _service_unavailable_response()

    encrypted_ct = apple_auth_service.cipher.encrypt(
        ex.refresh_token,
        user_id=tenant.user_id,
        apple_client_id=verified.audience,
    )
    resolved_email = ex.email if ex.email is not None else verified.email

    try:
        updated_user = await auth_repo.link_apple_identity(
            user_id=tenant.user_id,
            provider_subject=verified.subject,
            apple_client_id=verified.audience,
            email=resolved_email,
            encrypted_refresh_token=encrypted_ct,
            now=_utc_now(),
        )
    except AppleOutboxHandoffCommittedError as exc:
        await _best_effort_deliver_handoff(
            auth_repo, apple_auth_service, settings, exc.outbox_id
        )
        return _unauthorized_no_store()
    except AppleIdentityConflictError:
        return _no_store_json(409, {"error": "apple_identity_conflict"})
    except (UserNotFoundError, AccountInactiveError, ApplePasswordRequiredError):
        return _unauthorized_no_store()
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    return _no_store_json(200, {"user": _user_profile_dict(updated_user)})


@router.delete("/auth/account")
async def auth_delete_account(
    ctx: Annotated[tuple[TenantIdentity, AppSettings, UserRecord], Depends(_require_managed_user)],
    auth_repo: Annotated[AuthRepository, Depends(get_auth_repository)],
    apple_auth_service: Annotated[Optional[AppleAuthService], Depends(get_apple_auth_service)],
    x_confirm_account_deletion: Annotated[
        Optional[str], Header(alias="X-Confirm-Account-Deletion")
    ] = None,
):
    tenant, settings, _user = ctx
    if x_confirm_account_deletion != "DELETE":
        return _no_store_json(422, {"error": "validation_error"})

    now_unix = _now_unix()
    if tenant.auth_time is None or (now_unix - tenant.auth_time) > settings.auth_delete_reauth_max_age_seconds:
        return _no_store_json(403, {"error": "reauth_required"})

    try:
        outbox_ids = await auth_repo.delete_user_account_and_enqueue_apple_revocations(
            tenant.user_id,
            now=_utc_now(),
        )
    except (UserNotFoundError, AccountInactiveError):
        raise AuthError("auth_user_inactive") from None
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _service_unavailable_response()
        raise

    if not outbox_ids:
        return Response(status_code=204, headers=_NO_STORE_HEADERS)

    if settings.apple_auth_enabled and apple_auth_service is not None:
        try:
            await deliver_outbox_items(
                auth_repo,
                apple_auth_service,
                outbox_ids=outbox_ids,
                enabled=True,
                lease_seconds=settings.apple_revocation_lease_seconds,
                max_attempts=settings.apple_revocation_max_attempts,
                now_fn=_utc_now,
            )
        except Exception as exc:
            if not is_db_unavailable_error(exc):
                raise

    id_strs = [str(oid) for oid in outbox_ids]
    try:
        statuses_map = await auth_repo.get_apple_revocation_outbox_statuses(outbox_ids)
    except Exception as exc:
        if is_db_unavailable_error(exc):
            return _no_store_json(
                202,
                {
                    "account_deleted": True,
                    "revocation_status": "pending_retry",
                    "outbox_ids": id_strs,
                },
            )
        raise

    statuses = [
        statuses_map[oid].status if oid in statuses_map else "pending_retry"
        for oid in outbox_ids
    ]
    if all(s == "succeeded" for s in statuses):
        return Response(status_code=204, headers=_NO_STORE_HEADERS)
    if any(s == "pending_retry" for s in statuses):
        return _no_store_json(
            202,
            {
                "account_deleted": True,
                "revocation_status": "pending_retry",
                "outbox_ids": id_strs,
            },
        )
    return _no_store_json(
        200,
        {
            "account_deleted": True,
            "revocation_status": "dead_letter",
            "outbox_ids": id_strs,
        },
    )


def resolve_auth_repo_for_request(
    request: Request, lease_repo: Any
) -> Optional[AuthRepository]:
    """Resolve AuthRepository matching request overrides or LeaseRepository backing."""
    overrides = request.app.dependency_overrides
    if get_auth_repository in overrides:
        return overrides[get_auth_repository]()
    paired = getattr(lease_repo, "_auth_repo", None)
    if paired is not None:
        return paired
    pool = getattr(lease_repo, "_pool", None)
    if pool is not None:
        return AsyncpgAuthRepository(pool)
    return _default_auth_repo
