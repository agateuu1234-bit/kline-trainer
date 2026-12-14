# backend/app/auth.py
# Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §4.1-4.3, §4.5
"""PyJWT HS256 无状态验签与 TenantIdentity 租户边界解析。"""
from __future__ import annotations

import logging
import math
import time
from dataclasses import dataclass
from typing import Any, Optional

import jwt
from jwt import exceptions as jwt_exceptions

from app.config import MANAGED_USER_ID_RE, TENANT_ID_RE, AppSettings

logger = logging.getLogger(__name__)

_UNAUTHORIZED_BODY = {"error": "unauthorized"}
_UNAUTHORIZED_HEADERS = {"WWW-Authenticate": "Bearer"}

_JWT_ERROR_REASONS: tuple[tuple[type[jwt_exceptions.InvalidTokenError], str], ...] = (
    (jwt_exceptions.ExpiredSignatureError, "auth_invalid_expired"),
    (jwt_exceptions.MissingRequiredClaimError, "auth_invalid_missing_claim"),
    (jwt_exceptions.InvalidAlgorithmError, "auth_invalid_algorithm"),
    (jwt_exceptions.InvalidSignatureError, "auth_invalid_signature"),
    (jwt_exceptions.InvalidIssuerError, "auth_invalid_issuer"),
    (jwt_exceptions.InvalidAudienceError, "auth_invalid_audience"),
    (jwt_exceptions.InvalidSubjectError, "auth_invalid_sub"),
    (jwt_exceptions.ImmatureSignatureError, "auth_invalid_immature"),
    (jwt_exceptions.DecodeError, "auth_invalid_malformed_token"),
)


@dataclass(frozen=True)
class TenantIdentity:
    """经过认证或受控 compat 边界解析后的请求租户身份。"""

    user_id: str
    is_anonymous_compat: bool = False
    auth_time: Optional[int] = None


def is_managed_user_id(user_id: str) -> bool:
    """Return True if user_id belongs to the managed account namespace (usr_<32hex>)."""
    return isinstance(user_id, str) and bool(MANAGED_USER_ID_RE.fullmatch(user_id))


def mint_access_token(
    settings: AppSettings,
    *,
    user_id: str,
    auth_time: int,
    now: Optional[int] = None,
) -> str:
    """Mint an HS256 Access Token for a managed user account."""
    if settings.auth_jwt_secret is None:
        raise ValueError("auth_jwt_secret must be configured to mint access tokens")
    if not is_managed_user_id(user_id):
        raise ValueError("mint_access_token requires a managed user_id")
    if isinstance(auth_time, bool) or not isinstance(auth_time, int) or auth_time <= 0:
        raise ValueError("auth_time must be a positive integer")

    issued_at = int(time.time()) if now is None else int(now)
    payload: dict[str, Any] = {
        "sub": user_id,
        "iat": issued_at,
        "exp": issued_at + settings.auth_access_token_ttl_seconds,
        "token_use": "access",
        "auth_time": auth_time,
    }
    if settings.auth_jwt_issuer is not None:
        payload["iss"] = settings.auth_jwt_issuer
    if settings.auth_jwt_audience is not None:
        payload["aud"] = settings.auth_jwt_audience
    return str(jwt.encode(payload, settings.auth_jwt_secret, algorithm="HS256"))


class AuthError(Exception):
    """受控认证失败异常（对外统一 401，仅内部日志保留脱敏原因码）。"""

    def __init__(self, reason: str) -> None:
        self.status_code: int = 401
        self.body: dict[str, str] = dict(_UNAUTHORIZED_BODY)
        self.headers: dict[str, str] = dict(_UNAUTHORIZED_HEADERS)
        self.reason: str = reason
        super().__init__(reason)


def _fail_auth(reason: str) -> AuthError:
    logger.warning("Authentication rejected: reason=%s", reason)
    return AuthError(reason)


def _extract_bearer_token(authorization_header: str) -> str:
    if any(ch in authorization_header for ch in ("\r", "\n", "\x00")):
        raise _fail_auth("auth_invalid_malformed_header")

    stripped = authorization_header.strip()
    if not stripped:
        raise _fail_auth("auth_invalid_empty_header")

    parts = stripped.split()
    if parts[0].lower() != "bearer":
        raise _fail_auth("auth_invalid_scheme")
    if len(parts) != 2 or not parts[1]:
        raise _fail_auth("auth_invalid_malformed_header")

    return parts[1]


def _map_jwt_error_reason(exc: jwt_exceptions.InvalidTokenError) -> str:
    for exc_type, reason in _JWT_ERROR_REASONS:
        if isinstance(exc, exc_type):
            return reason
    return "auth_invalid_token"


def resolve_tenant_identity(
    authorization_header: Optional[str],
    settings: AppSettings,
    *,
    now: Optional[int] = None,
) -> TenantIdentity:
    """解析请求租户身份：仅严格缺失 Authorization 头且已确认 legacy_compat 时回落匿名默认租户。"""
    if authorization_header is None:
        if settings.auth_mode == "legacy_compat" and settings.legacy_compat_acknowledged:
            logger.warning(
                "auth_missing: falling back to compat default tenant default_tenant_id=%s",
                settings.default_tenant_id,
            )
            return TenantIdentity(
                user_id=settings.default_tenant_id,
                is_anonymous_compat=True,
            )
        raise _fail_auth("auth_missing")

    token = _extract_bearer_token(authorization_header)

    if settings.auth_jwt_secret is None:
        raise _fail_auth("auth_invalid_unconfigured_secret")

    try:
        claims = jwt.decode(
            token,
            settings.auth_jwt_secret,
            algorithms=["HS256"],
            issuer=settings.auth_jwt_issuer,
            audience=settings.auth_jwt_audience,
            leeway=settings.auth_jwt_leeway_seconds,
            options={"require": ["exp", "sub"]},
        )
    except jwt_exceptions.InvalidTokenError as exc:
        raise _fail_auth(_map_jwt_error_reason(exc)) from None
    except (TypeError, ValueError, OverflowError):
        raise _fail_auth("auth_invalid_malformed_token") from None

    exp = claims.get("exp")
    if isinstance(exp, bool) or not isinstance(exp, (int, float)):
        raise _fail_auth("auth_invalid_malformed_token")
    try:
        is_finite_exp = math.isfinite(exp)
    except OverflowError:
        raise _fail_auth("auth_invalid_malformed_token") from None
    if not is_finite_exp:
        raise _fail_auth("auth_invalid_malformed_token")

    sub = claims.get("sub")
    if not isinstance(sub, str) or not TENANT_ID_RE.fullmatch(sub):
        raise _fail_auth("auth_invalid_sub")

    if sub == settings.default_tenant_id:
        raise _fail_auth("auth_invalid_reserved_sub")

    if is_managed_user_id(sub):
        if claims.get("token_use") != "access":
            raise _fail_auth("auth_invalid_token_use")
        auth_time = claims.get("auth_time")
        if (
            isinstance(auth_time, bool)
            or not isinstance(auth_time, int)
            or auth_time <= 0
        ):
            raise _fail_auth("auth_invalid_auth_time")
        check_now = int(time.time()) if now is None else int(now)
        if auth_time > check_now + settings.auth_jwt_leeway_seconds:
            raise _fail_auth("auth_invalid_auth_time")
        return TenantIdentity(user_id=sub, is_anonymous_compat=False, auth_time=auth_time)

    return TenantIdentity(user_id=sub, is_anonymous_compat=False)
