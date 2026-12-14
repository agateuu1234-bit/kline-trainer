# backend/app/config.py
# Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §3.1-3.2, §4.1-4.2, §5.2, §7.1-7.3
"""Fail-closed 应用启动配置解析与校验。"""
from __future__ import annotations

import ipaddress
import os
import re
from dataclasses import dataclass
from typing import Mapping, Optional

from app.lease_logic import DEFAULT_TENANT_ID
from app.scheduler import DEFAULT_RECLAIM_INTERVAL_SECONDS
from app.storage import (
    DEFAULT_CACHE_POLICY,
    DEFAULT_PRESIGN_TTL_SECONDS,
    VALID_ADDRESSING_STYLES,
    StorageConfigError,
    _normalize_key_prefix,
    _validate_cache_policy,
    _validate_endpoint_url,
    _validate_presign_ttl_seconds,
)

VALID_AUTH_MODES = frozenset({"strict", "legacy_compat"})
VALID_STORAGE_BACKENDS = frozenset({"local", "s3"})
VALID_SCHEDULER_MODES = frozenset({"full", "reclaim_only"})

TENANT_ID_RE = re.compile(r"\A[A-Za-z0-9._:@-]{1,128}\Z")
MANAGED_USER_ID_RE = re.compile(r"\Ausr_[0-9a-f]{32}\Z")

MIN_JWT_SECRET_BYTES = 32
MIN_JWT_LEEWAY_SECONDS = 0
MAX_JWT_LEEWAY_SECONDS = 120
DEFAULT_JWT_LEEWAY_SECONDS = 30

WEAK_JWT_SECRETS = frozenset(
    {
        "changeme",
        "secret",
        "dev-secret",
        "dev_secret",
        "test-secret",
        "test_secret",
        "placeholder",
        "default",
        "password",
        "change-me",
        "change_me",
        "replace-me",
        "replace_me",
        "your-secret",
        "your-secret-here",
        "jwt-secret",
    }
)

DEFAULT_RATE_LIMIT_WINDOW_SECONDS = 60
DEFAULT_RATE_LIMIT_IP_MAX_REQUESTS = 120
DEFAULT_RATE_LIMIT_USER_MAX_REQUESTS = 60
DEFAULT_MAX_RATE_LIMIT_BUCKETS = 10000
DEFAULT_AUTH_ACCESS_TOKEN_TTL_SECONDS = 900
DEFAULT_AUTH_REFRESH_TOKEN_TTL_SECONDS = 2592000
DEFAULT_AUTH_DELETE_REAUTH_MAX_AGE_SECONDS = 300
DEFAULT_AUTH_SCRYPT_MAX_WORKERS = 2
DEFAULT_AUTH_SCRYPT_MAX_INFLIGHT = 8
DEFAULT_AUTH_RATE_LIMIT_IP_MAX_REQUESTS = 20
DEFAULT_AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS = 10

_TRUE_STRINGS = frozenset({"true", "1", "yes", "on"})
_FALSE_STRINGS = frozenset({"false", "0", "no", "off"})


class ConfigError(ValueError, RuntimeError):
    """启动配置校验失败（fail-closed）。"""


def _parse_bool(raw: Optional[str], *, default: bool, name: str) -> bool:
    if raw is None or raw.strip() == "":
        return default
    normalized = raw.strip().lower()
    if normalized in _TRUE_STRINGS:
        return True
    if normalized in _FALSE_STRINGS:
        return False
    raise ConfigError(f"Invalid boolean value for {name}: {raw!r}")


def _parse_int(
    raw: Optional[str],
    *,
    default: int,
    name: str,
    min_value: Optional[int] = None,
    max_value: Optional[int] = None,
) -> int:
    if raw is None or raw.strip() == "":
        return default
    stripped = raw.strip()
    try:
        value = int(stripped, 10)
    except ValueError as exc:
        raise ConfigError(f"Invalid integer value for {name}: {raw!r}") from exc
    if min_value is not None and value < min_value:
        raise ConfigError(f"{name} must be >= {min_value}, got {value}")
    if max_value is not None and value > max_value:
        raise ConfigError(f"{name} must be <= {max_value}, got {value}")
    return value


def _parse_optional_str(raw: Optional[str]) -> Optional[str]:
    if raw is None:
        return None
    stripped = raw.strip()
    return stripped if stripped else None


def _parse_trusted_proxies(raw: Optional[str]) -> tuple[str, ...]:
    if raw is None or raw.strip() == "":
        return ()
    networks: list[str] = []
    for item in raw.split(","):
        candidate = item.strip()
        if not candidate:
            continue
        try:
            net = ipaddress.ip_network(candidate, strict=False)
        except ValueError as exc:
            raise ConfigError(
                f"Invalid IP/CIDR in RATE_LIMIT_TRUSTED_PROXIES: {candidate!r}"
            ) from exc
        networks.append(str(net))
    return tuple(networks)


def validate_tenant_id(tenant_id: str, *, field_name: str = "DEFAULT_TENANT_ID") -> str:
    if not isinstance(tenant_id, str) or not TENANT_ID_RE.fullmatch(tenant_id):
        raise ConfigError(
            f"{field_name} must match ^[A-Za-z0-9._:@-]{{1,128}}$"
        )
    if MANAGED_USER_ID_RE.fullmatch(tenant_id):
        raise ConfigError(
            f"{field_name} cannot match managed user namespace ^usr_[0-9a-f]{{32}}$"
        )
    return tenant_id


def validate_jwt_secret(secret: str) -> str:
    if not isinstance(secret, str) or not secret.strip():
        raise ConfigError("AUTH_JWT_SECRET must not be empty or blank")
    trimmed = secret.strip()
    if trimmed.lower() in WEAK_JWT_SECRETS:
        raise ConfigError("AUTH_JWT_SECRET must not use a weak placeholder value")
    if len(trimmed.encode("utf-8")) < MIN_JWT_SECRET_BYTES:
        raise ConfigError(
            f"AUTH_JWT_SECRET must be at least {MIN_JWT_SECRET_BYTES} UTF-8 bytes"
        )
    return secret


@dataclass(frozen=True)
class AppSettings:
    """不可变运行时配置；构造时强制执行 fail-closed 边界校验。"""

    auth_mode: str = "strict"
    legacy_compat_acknowledged: bool = False
    allow_legacy_get_meta: bool = False
    allow_legacy_leaseless_download: bool = False
    default_tenant_id: str = DEFAULT_TENANT_ID
    auth_jwt_secret: Optional[str] = None
    auth_jwt_issuer: Optional[str] = None
    auth_jwt_audience: Optional[str] = None
    auth_jwt_leeway_seconds: int = DEFAULT_JWT_LEEWAY_SECONDS

    storage_backend: str = "local"
    training_sets_dir: Optional[str] = None
    training_set_cache_policy: str = DEFAULT_CACHE_POLICY

    s3_endpoint_url: Optional[str] = None
    s3_bucket: Optional[str] = None
    s3_region: Optional[str] = None
    s3_access_key_id: Optional[str] = None
    s3_secret_access_key: Optional[str] = None
    s3_addressing_style: str = "path"
    s3_key_prefix: str = ""
    s3_presign_ttl_seconds: int = DEFAULT_PRESIGN_TTL_SECONDS
    s3_allow_insecure_http: bool = False

    scheduler_mode: str = "full"
    lease_reclaim_interval_seconds: int = DEFAULT_RECLAIM_INTERVAL_SECONDS

    rate_limit_enabled: bool = True
    rate_limit_window_seconds: int = DEFAULT_RATE_LIMIT_WINDOW_SECONDS
    rate_limit_ip_max_requests: int = DEFAULT_RATE_LIMIT_IP_MAX_REQUESTS
    rate_limit_user_max_requests: int = DEFAULT_RATE_LIMIT_USER_MAX_REQUESTS
    max_rate_limit_buckets: int = DEFAULT_MAX_RATE_LIMIT_BUCKETS
    rate_limit_trusted_proxies: tuple[str, ...] = ()
    auth_access_token_ttl_seconds: int = DEFAULT_AUTH_ACCESS_TOKEN_TTL_SECONDS
    auth_refresh_token_ttl_seconds: int = DEFAULT_AUTH_REFRESH_TOKEN_TTL_SECONDS
    auth_delete_reauth_max_age_seconds: int = DEFAULT_AUTH_DELETE_REAUTH_MAX_AGE_SECONDS
    auth_scrypt_max_workers: int = DEFAULT_AUTH_SCRYPT_MAX_WORKERS
    auth_scrypt_max_inflight: int = DEFAULT_AUTH_SCRYPT_MAX_INFLIGHT
    auth_rate_limit_ip_max_requests: int = DEFAULT_AUTH_RATE_LIMIT_IP_MAX_REQUESTS
    auth_rate_limit_email_max_requests: int = DEFAULT_AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS

    database_url: Optional[str] = None

    def __post_init__(self) -> None:
        if self.auth_mode not in VALID_AUTH_MODES:
            raise ConfigError(
                f"Unsupported AUTH_MODE={self.auth_mode!r}; expected {sorted(VALID_AUTH_MODES)}"
            )

        for flag_name in (
            "legacy_compat_acknowledged",
            "allow_legacy_get_meta",
            "allow_legacy_leaseless_download",
            "s3_allow_insecure_http",
            "rate_limit_enabled",
        ):
            if not isinstance(getattr(self, flag_name), bool):
                raise ConfigError(f"{flag_name} must be a bool")

        if self.auth_mode == "strict":
            if (
                self.legacy_compat_acknowledged
                or self.allow_legacy_get_meta
                or self.allow_legacy_leaseless_download
            ):
                raise ConfigError(
                    "Legacy compatibility flags are forbidden when AUTH_MODE=strict"
                )
            if self.auth_jwt_secret is None:
                raise ConfigError("AUTH_JWT_SECRET is required when AUTH_MODE=strict")
            validate_jwt_secret(self.auth_jwt_secret)
        else:
            if not self.legacy_compat_acknowledged:
                raise ConfigError(
                    "LEGACY_COMPAT_ACKNOWLEDGED=true is required when AUTH_MODE=legacy_compat"
                )
            if self.auth_jwt_secret is not None:
                validate_jwt_secret(self.auth_jwt_secret)

        validate_tenant_id(self.default_tenant_id, field_name="DEFAULT_TENANT_ID")

        if (
            isinstance(self.auth_jwt_leeway_seconds, bool)
            or not isinstance(self.auth_jwt_leeway_seconds, int)
            or not (
                MIN_JWT_LEEWAY_SECONDS
                <= self.auth_jwt_leeway_seconds
                <= MAX_JWT_LEEWAY_SECONDS
            )
        ):
            raise ConfigError(
                f"AUTH_JWT_LEEWAY_SECONDS must be an integer in "
                f"{MIN_JWT_LEEWAY_SECONDS}..{MAX_JWT_LEEWAY_SECONDS}"
            )

        if self.storage_backend not in VALID_STORAGE_BACKENDS:
            raise ConfigError(
                f"Unsupported STORAGE_BACKEND={self.storage_backend!r}; "
                f"expected {sorted(VALID_STORAGE_BACKENDS)}"
            )

        try:
            _validate_cache_policy(self.training_set_cache_policy)
            _validate_presign_ttl_seconds(self.s3_presign_ttl_seconds)
            _normalize_key_prefix(self.s3_key_prefix)
        except StorageConfigError as exc:
            raise ConfigError(str(exc)) from exc

        if self.s3_addressing_style not in VALID_ADDRESSING_STYLES:
            raise ConfigError(
                f"S3_ADDRESSING_STYLE must be one of {sorted(VALID_ADDRESSING_STYLES)}"
            )

        if self.storage_backend == "s3":
            if not self.s3_bucket or "/" in self.s3_bucket.strip():
                raise ConfigError("S3_BUCKET must be a non-empty bucket name without '/'")
            if not self.s3_region or not self.s3_region.strip():
                raise ConfigError("S3_REGION is required when STORAGE_BACKEND=s3")
            if not self.s3_access_key_id or not self.s3_access_key_id.strip():
                raise ConfigError("S3_ACCESS_KEY_ID is required when STORAGE_BACKEND=s3")
            if not self.s3_secret_access_key or not self.s3_secret_access_key.strip():
                raise ConfigError("S3_SECRET_ACCESS_KEY is required when STORAGE_BACKEND=s3")
            try:
                _validate_endpoint_url(
                    self.s3_endpoint_url or "",
                    strict_mode=(self.auth_mode == "strict"),
                    allow_insecure_http=self.s3_allow_insecure_http,
                )
            except StorageConfigError as exc:
                raise ConfigError(str(exc)) from exc

        if self.scheduler_mode not in VALID_SCHEDULER_MODES:
            raise ConfigError(
                f"Unsupported SCHEDULER_MODE={self.scheduler_mode!r}; "
                f"expected {sorted(VALID_SCHEDULER_MODES)}"
            )
        if self.storage_backend == "s3" and self.scheduler_mode == "full":
            raise ConfigError(
                "SCHEDULER_MODE=full is forbidden when STORAGE_BACKEND=s3"
            )

        for int_name in (
            "lease_reclaim_interval_seconds",
            "rate_limit_window_seconds",
            "rate_limit_ip_max_requests",
            "rate_limit_user_max_requests",
            "max_rate_limit_buckets",
            "auth_rate_limit_ip_max_requests",
            "auth_rate_limit_email_max_requests",
        ):
            val = getattr(self, int_name)
            if isinstance(val, bool) or not isinstance(val, int) or val < 1:
                raise ConfigError(f"{int_name} must be an integer >= 1")

        for bounded_name, low, high in (
            ("auth_access_token_ttl_seconds", 60, 3600),
            ("auth_refresh_token_ttl_seconds", 300, 7776000),
            ("auth_delete_reauth_max_age_seconds", 30, 900),
            ("auth_scrypt_max_workers", 1, 8),
            ("auth_scrypt_max_inflight", 1, 64),
        ):
            val = getattr(self, bounded_name)
            if isinstance(val, bool) or not isinstance(val, int) or val < low or val > high:
                raise ConfigError(f"{bounded_name} must be an integer in [{low}, {high}]")
        if self.auth_scrypt_max_inflight < self.auth_scrypt_max_workers:
            raise ConfigError(
                "auth_scrypt_max_inflight must be >= auth_scrypt_max_workers"
            )

        for proxy in self.rate_limit_trusted_proxies:
            try:
                ipaddress.ip_network(proxy, strict=False)
            except ValueError as exc:
                raise ConfigError(f"Invalid CIDR in rate_limit_trusted_proxies: {proxy!r}") from exc

        if self.database_url is not None and (
            not isinstance(self.database_url, str) or not self.database_url.strip()
        ):
            raise ConfigError(
                "DATABASE_URL is set but empty/whitespace-only; "
                "unset DATABASE_URL for local InMemory dev or provide a valid PostgreSQL DSN"
            )

    def __repr__(self) -> str:
        masked_jwt = "***" if self.auth_jwt_secret is not None else None
        masked_ak = "***" if self.s3_access_key_id is not None else None
        masked_sk = "***" if self.s3_secret_access_key is not None else None
        masked_dsn = "***" if self.database_url is not None else None
        return (
            "AppSettings("
            f"auth_mode={self.auth_mode!r}, "
            f"legacy_compat_acknowledged={self.legacy_compat_acknowledged!r}, "
            f"allow_legacy_get_meta={self.allow_legacy_get_meta!r}, "
            f"allow_legacy_leaseless_download={self.allow_legacy_leaseless_download!r}, "
            f"default_tenant_id={self.default_tenant_id!r}, "
            f"auth_jwt_secret={masked_jwt!r}, "
            f"auth_jwt_issuer={self.auth_jwt_issuer!r}, "
            f"auth_jwt_audience={self.auth_jwt_audience!r}, "
            f"auth_jwt_leeway_seconds={self.auth_jwt_leeway_seconds!r}, "
            f"storage_backend={self.storage_backend!r}, "
            f"training_sets_dir={self.training_sets_dir!r}, "
            f"training_set_cache_policy={self.training_set_cache_policy!r}, "
            f"s3_endpoint_url={self.s3_endpoint_url!r}, "
            f"s3_bucket={self.s3_bucket!r}, "
            f"s3_region={self.s3_region!r}, "
            f"s3_access_key_id={masked_ak!r}, "
            f"s3_secret_access_key={masked_sk!r}, "
            f"s3_addressing_style={self.s3_addressing_style!r}, "
            f"s3_key_prefix={self.s3_key_prefix!r}, "
            f"s3_presign_ttl_seconds={self.s3_presign_ttl_seconds!r}, "
            f"s3_allow_insecure_http={self.s3_allow_insecure_http!r}, "
            f"scheduler_mode={self.scheduler_mode!r}, "
            f"lease_reclaim_interval_seconds={self.lease_reclaim_interval_seconds!r}, "
            f"rate_limit_enabled={self.rate_limit_enabled!r}, "
            f"rate_limit_window_seconds={self.rate_limit_window_seconds!r}, "
            f"rate_limit_ip_max_requests={self.rate_limit_ip_max_requests!r}, "
            f"rate_limit_user_max_requests={self.rate_limit_user_max_requests!r}, "
            f"max_rate_limit_buckets={self.max_rate_limit_buckets!r}, "
            f"rate_limit_trusted_proxies={self.rate_limit_trusted_proxies!r}, "
            f"auth_access_token_ttl_seconds={self.auth_access_token_ttl_seconds!r}, "
            f"auth_refresh_token_ttl_seconds={self.auth_refresh_token_ttl_seconds!r}, "
            f"auth_delete_reauth_max_age_seconds={self.auth_delete_reauth_max_age_seconds!r}, "
            f"auth_scrypt_max_workers={self.auth_scrypt_max_workers!r}, "
            f"auth_scrypt_max_inflight={self.auth_scrypt_max_inflight!r}, "
            f"auth_rate_limit_ip_max_requests={self.auth_rate_limit_ip_max_requests!r}, "
            f"auth_rate_limit_email_max_requests={self.auth_rate_limit_email_max_requests!r}, "
            f"database_url={masked_dsn!r}"
            ")"
        )


def load_settings_from_env(environ: Optional[Mapping[str, str]] = None) -> AppSettings:
    """从环境变量映射（默认 os.environ）加载并 fail-closed 校验全部运行配置。"""
    env = os.environ if environ is None else environ

    if "AUTH_MODE" in env:
        auth_mode = env["AUTH_MODE"].strip().lower()
    else:
        auth_mode = "strict"
    if auth_mode not in VALID_AUTH_MODES:
        raise ConfigError(
            f"Unsupported AUTH_MODE={auth_mode!r}; expected {sorted(VALID_AUTH_MODES)}"
        )

    legacy_compat_acknowledged = _parse_bool(
        env.get("LEGACY_COMPAT_ACKNOWLEDGED"),
        default=False,
        name="LEGACY_COMPAT_ACKNOWLEDGED",
    )
    allow_legacy_get_meta = _parse_bool(
        env.get("ALLOW_LEGACY_GET_META"),
        default=False,
        name="ALLOW_LEGACY_GET_META",
    )
    allow_legacy_leaseless_download = _parse_bool(
        env.get("ALLOW_LEGACY_LEASELESS_DOWNLOAD"),
        default=False,
        name="ALLOW_LEGACY_LEASELESS_DOWNLOAD",
    )

    if "DEFAULT_TENANT_ID" in env:
        default_tenant_id = validate_tenant_id(
            env["DEFAULT_TENANT_ID"],
            field_name="DEFAULT_TENANT_ID",
        )
    else:
        default_tenant_id = DEFAULT_TENANT_ID

    raw_jwt_secret = env.get("AUTH_JWT_SECRET")
    if auth_mode == "strict":
        if raw_jwt_secret is None:
            raise ConfigError("AUTH_JWT_SECRET is required when AUTH_MODE=strict")
        auth_jwt_secret: Optional[str] = validate_jwt_secret(raw_jwt_secret)
    else:
        if raw_jwt_secret is None or raw_jwt_secret == "":
            auth_jwt_secret = None
        else:
            auth_jwt_secret = validate_jwt_secret(raw_jwt_secret)

    auth_jwt_issuer = _parse_optional_str(env.get("AUTH_JWT_ISSUER"))
    auth_jwt_audience = _parse_optional_str(env.get("AUTH_JWT_AUDIENCE"))
    auth_jwt_leeway_seconds = _parse_int(
        env.get("AUTH_JWT_LEEWAY_SECONDS"),
        default=DEFAULT_JWT_LEEWAY_SECONDS,
        name="AUTH_JWT_LEEWAY_SECONDS",
        min_value=MIN_JWT_LEEWAY_SECONDS,
        max_value=MAX_JWT_LEEWAY_SECONDS,
    )

    raw_backend = env.get("STORAGE_BACKEND")
    storage_backend = (
        "local" if raw_backend is None or raw_backend.strip() == "" else raw_backend.strip().lower()
    )
    if storage_backend not in VALID_STORAGE_BACKENDS:
        raise ConfigError(
            f"Unsupported STORAGE_BACKEND={storage_backend!r}; "
            f"expected {sorted(VALID_STORAGE_BACKENDS)}"
        )

    training_sets_dir = _parse_optional_str(env.get("TRAINING_SETS_DIR"))
    raw_cache_policy = env.get("TRAINING_SET_CACHE_POLICY")
    training_set_cache_policy = (
        DEFAULT_CACHE_POLICY
        if raw_cache_policy is None or raw_cache_policy.strip() == ""
        else raw_cache_policy.strip()
    )

    s3_endpoint_url = _parse_optional_str(env.get("S3_ENDPOINT_URL"))
    s3_bucket = _parse_optional_str(env.get("S3_BUCKET"))
    s3_region = _parse_optional_str(env.get("S3_REGION"))
    s3_access_key_id = _parse_optional_str(env.get("S3_ACCESS_KEY_ID"))
    s3_secret_access_key = _parse_optional_str(env.get("S3_SECRET_ACCESS_KEY"))

    raw_addr_style = env.get("S3_ADDRESSING_STYLE")
    s3_addressing_style = (
        "path"
        if raw_addr_style is None or raw_addr_style.strip() == ""
        else raw_addr_style.strip().lower()
    )
    raw_key_prefix = env.get("S3_KEY_PREFIX")
    try:
        s3_key_prefix = _normalize_key_prefix("" if raw_key_prefix is None else raw_key_prefix)
    except StorageConfigError as exc:
        raise ConfigError(str(exc)) from exc

    s3_presign_ttl_seconds = _parse_int(
        env.get("S3_PRESIGN_TTL_SECONDS"),
        default=DEFAULT_PRESIGN_TTL_SECONDS,
        name="S3_PRESIGN_TTL_SECONDS",
    )
    s3_allow_insecure_http = _parse_bool(
        env.get("S3_ALLOW_INSECURE_HTTP"),
        default=False,
        name="S3_ALLOW_INSECURE_HTTP",
    )

    raw_scheduler_mode = env.get("SCHEDULER_MODE")
    if raw_scheduler_mode is None or raw_scheduler_mode.strip() == "":
        scheduler_mode = "reclaim_only" if storage_backend == "s3" else "full"
    else:
        scheduler_mode = raw_scheduler_mode.strip().lower()

    lease_reclaim_interval_seconds = _parse_int(
        env.get("LEASE_RECLAIM_INTERVAL_SECONDS"),
        default=DEFAULT_RECLAIM_INTERVAL_SECONDS,
        name="LEASE_RECLAIM_INTERVAL_SECONDS",
        min_value=1,
    )

    rate_limit_enabled = _parse_bool(
        env.get("RATE_LIMIT_ENABLED"),
        default=True,
        name="RATE_LIMIT_ENABLED",
    )
    rate_limit_window_seconds = _parse_int(
        env.get("RATE_LIMIT_WINDOW_SECONDS"),
        default=DEFAULT_RATE_LIMIT_WINDOW_SECONDS,
        name="RATE_LIMIT_WINDOW_SECONDS",
        min_value=1,
    )
    rate_limit_ip_max_requests = _parse_int(
        env.get("RATE_LIMIT_IP_MAX_REQUESTS"),
        default=DEFAULT_RATE_LIMIT_IP_MAX_REQUESTS,
        name="RATE_LIMIT_IP_MAX_REQUESTS",
        min_value=1,
    )
    rate_limit_user_max_requests = _parse_int(
        env.get("RATE_LIMIT_USER_MAX_REQUESTS"),
        default=DEFAULT_RATE_LIMIT_USER_MAX_REQUESTS,
        name="RATE_LIMIT_USER_MAX_REQUESTS",
        min_value=1,
    )
    max_rate_limit_buckets = _parse_int(
        env.get("MAX_RATE_LIMIT_BUCKETS"),
        default=DEFAULT_MAX_RATE_LIMIT_BUCKETS,
        name="MAX_RATE_LIMIT_BUCKETS",
        min_value=1,
    )
    rate_limit_trusted_proxies = _parse_trusted_proxies(env.get("RATE_LIMIT_TRUSTED_PROXIES"))
    auth_access_token_ttl_seconds = _parse_int(
        env.get("AUTH_ACCESS_TOKEN_TTL_SECONDS"),
        default=DEFAULT_AUTH_ACCESS_TOKEN_TTL_SECONDS,
        name="AUTH_ACCESS_TOKEN_TTL_SECONDS",
        min_value=60,
    )
    auth_refresh_token_ttl_seconds = _parse_int(
        env.get("AUTH_REFRESH_TOKEN_TTL_SECONDS"),
        default=DEFAULT_AUTH_REFRESH_TOKEN_TTL_SECONDS,
        name="AUTH_REFRESH_TOKEN_TTL_SECONDS",
        min_value=300,
    )
    auth_delete_reauth_max_age_seconds = _parse_int(
        env.get("AUTH_DELETE_REAUTH_MAX_AGE_SECONDS"),
        default=DEFAULT_AUTH_DELETE_REAUTH_MAX_AGE_SECONDS,
        name="AUTH_DELETE_REAUTH_MAX_AGE_SECONDS",
        min_value=30,
    )
    auth_scrypt_max_workers = _parse_int(
        env.get("AUTH_SCRYPT_MAX_WORKERS"),
        default=DEFAULT_AUTH_SCRYPT_MAX_WORKERS,
        name="AUTH_SCRYPT_MAX_WORKERS",
        min_value=1,
    )
    auth_scrypt_max_inflight = _parse_int(
        env.get("AUTH_SCRYPT_MAX_INFLIGHT"),
        default=DEFAULT_AUTH_SCRYPT_MAX_INFLIGHT,
        name="AUTH_SCRYPT_MAX_INFLIGHT",
        min_value=1,
    )
    auth_rate_limit_ip_max_requests = _parse_int(
        env.get("AUTH_RATE_LIMIT_IP_MAX_REQUESTS"),
        default=DEFAULT_AUTH_RATE_LIMIT_IP_MAX_REQUESTS,
        name="AUTH_RATE_LIMIT_IP_MAX_REQUESTS",
        min_value=1,
    )
    auth_rate_limit_email_max_requests = _parse_int(
        env.get("AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS"),
        default=DEFAULT_AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS,
        name="AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS",
        min_value=1,
    )

    raw_database_url = env.get("DATABASE_URL")
    if raw_database_url is not None and not raw_database_url.strip():
        raise ConfigError(
            "DATABASE_URL is set but empty/whitespace-only; "
            "unset DATABASE_URL for local InMemory dev or provide a valid PostgreSQL DSN"
        )
    database_url = _parse_optional_str(raw_database_url)

    return AppSettings(
        auth_mode=auth_mode,
        legacy_compat_acknowledged=legacy_compat_acknowledged,
        allow_legacy_get_meta=allow_legacy_get_meta,
        allow_legacy_leaseless_download=allow_legacy_leaseless_download,
        default_tenant_id=default_tenant_id,
        auth_jwt_secret=auth_jwt_secret,
        auth_jwt_issuer=auth_jwt_issuer,
        auth_jwt_audience=auth_jwt_audience,
        auth_jwt_leeway_seconds=auth_jwt_leeway_seconds,
        storage_backend=storage_backend,
        training_sets_dir=training_sets_dir,
        training_set_cache_policy=training_set_cache_policy,
        s3_endpoint_url=s3_endpoint_url,
        s3_bucket=s3_bucket,
        s3_region=s3_region,
        s3_access_key_id=s3_access_key_id,
        s3_secret_access_key=s3_secret_access_key,
        s3_addressing_style=s3_addressing_style,
        s3_key_prefix=s3_key_prefix,
        s3_presign_ttl_seconds=s3_presign_ttl_seconds,
        s3_allow_insecure_http=s3_allow_insecure_http,
        scheduler_mode=scheduler_mode,
        lease_reclaim_interval_seconds=lease_reclaim_interval_seconds,
        rate_limit_enabled=rate_limit_enabled,
        rate_limit_window_seconds=rate_limit_window_seconds,
        rate_limit_ip_max_requests=rate_limit_ip_max_requests,
        rate_limit_user_max_requests=rate_limit_user_max_requests,
        max_rate_limit_buckets=max_rate_limit_buckets,
        rate_limit_trusted_proxies=rate_limit_trusted_proxies,
        auth_access_token_ttl_seconds=auth_access_token_ttl_seconds,
        auth_refresh_token_ttl_seconds=auth_refresh_token_ttl_seconds,
        auth_delete_reauth_max_age_seconds=auth_delete_reauth_max_age_seconds,
        auth_scrypt_max_workers=auth_scrypt_max_workers,
        auth_scrypt_max_inflight=auth_scrypt_max_inflight,
        auth_rate_limit_ip_max_requests=auth_rate_limit_ip_max_requests,
        auth_rate_limit_email_max_requests=auth_rate_limit_email_max_requests,
        database_url=database_url,
    )
