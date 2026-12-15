# backend/app/config.py
# Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §3.1-3.2, §4.1-4.2, §5.2, §7.1-7.3
"""Fail-closed 应用启动配置解析与校验。"""
from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import ipaddress
import os
import re
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Any, Mapping, Optional
from urllib.parse import urlsplit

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

DEFAULT_APPLE_ISSUER = "https://appleid.apple.com"
DEFAULT_APPLE_ALLOWED_ORIGIN = "https://appleid.apple.com"
DEFAULT_APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys"
DEFAULT_APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token"
DEFAULT_APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke"
DEFAULT_APPLE_CHALLENGE_TTL_SECONDS = 300
DEFAULT_APPLE_JWKS_CACHE_TTL_SECONDS = 300
DEFAULT_APPLE_HTTP_TIMEOUT_SECONDS = 10
DEFAULT_APPLE_HTTP_MAX_INFLIGHT = 8
DEFAULT_APPLE_REVOCATION_POLL_INTERVAL_SECONDS = 15
DEFAULT_APPLE_REVOCATION_LEASE_SECONDS = 60
DEFAULT_APPLE_REVOCATION_MAX_ATTEMPTS = 8
APPLE_KID_RE = re.compile(r"\A[A-Za-z0-9._-]{1,64}\Z")
MAX_APPLE_ALLOWED_AUDIENCES = 8
MIN_APPLE_ENCRYPTION_KEY_BYTES = 32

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


def _origin_tuple(url: str, *, field_name: str) -> tuple[str, str, int]:
    if not isinstance(url, str) or not url.strip():
        raise ConfigError(f"{field_name} must be a non-empty https URL")
    stripped = url.strip()
    if any(ch.isspace() for ch in stripped):
        raise ConfigError(f"{field_name} must not contain whitespace")
    parsed = urlsplit(stripped)
    if parsed.scheme.lower() != "https":
        raise ConfigError(f"{field_name} must use https://")
    if "@" in parsed.netloc or parsed.username is not None or parsed.password is not None:
        raise ConfigError(f"{field_name} must not contain userinfo")
    if parsed.fragment != "":
        raise ConfigError(f"{field_name} must not contain a URL fragment")
    try:
        port = parsed.port
    except ValueError as exc:
        raise ConfigError(f"{field_name} has invalid port: {exc}") from exc
    host = parsed.hostname
    if not host:
        raise ConfigError(f"{field_name} must include a non-empty hostname")
    return ("https", host.lower(), 443 if port is None else port)


def validate_apple_allowed_origin(origin: str) -> str:
    scheme, host, port = _origin_tuple(origin, field_name="APPLE_ALLOWED_ORIGIN")
    parsed = urlsplit(origin.strip())
    if parsed.path != "" or parsed.query != "":
        raise ConfigError(
            "APPLE_ALLOWED_ORIGIN must be a bare origin (no path, query, or fragment)"
        )
    if (
        (parsed.port is not None)
        and port == 443
        and ":" in parsed.netloc
    ):
        return f"{scheme}://{host}:443"
    return origin.strip()


def validate_apple_issuer(issuer: str) -> str:
    _origin_tuple(issuer, field_name="APPLE_ISSUER")
    parsed = urlsplit(issuer.strip())
    if parsed.query != "":
        raise ConfigError("APPLE_ISSUER must not contain a query string")
    return issuer.strip()


def validate_apple_endpoint_url(
    url: str,
    *,
    allowed_origin: str,
    field_name: str,
) -> str:
    expected = _origin_tuple(allowed_origin, field_name="APPLE_ALLOWED_ORIGIN")
    actual = _origin_tuple(url, field_name=field_name)
    if actual != expected:
        raise ConfigError(
            f"{field_name} origin {actual!r} must match APPLE_ALLOWED_ORIGIN {expected!r}"
        )
    return url.strip()


def parse_apple_allowed_audiences(raw: Optional[str]) -> tuple[str, ...]:
    if raw is None or not raw.strip():
        return ()
    seen: list[str] = []
    for chunk in raw.split(","):
        candidate = chunk.strip()
        if not candidate:
            continue
        if any(ch.isspace() for ch in candidate):
            raise ConfigError("APPLE_ALLOWED_AUDIENCES entries must not contain internal whitespace")
        if len(candidate) > 255:
            raise ConfigError("APPLE_ALLOWED_AUDIENCES entries must be <= 255 characters")
        if candidate not in seen:
            seen.append(candidate)
    if len(seen) > MAX_APPLE_ALLOWED_AUDIENCES:
        raise ConfigError(
            f"APPLE_ALLOWED_AUDIENCES supports at most {MAX_APPLE_ALLOWED_AUDIENCES} entries"
        )
    return tuple(seen)


def _decode_apple_encryption_key_material(raw_secret: str, *, kid: str) -> bytes:
    if not raw_secret or not raw_secret.strip():
        raise ConfigError(f"Empty key material for APPLE_TOKEN_ENCRYPTION_KEYS entry {kid!r}")
    trimmed = raw_secret.strip()
    if trimmed.lower() in WEAK_JWT_SECRETS:
        raise ConfigError(f"APPLE_TOKEN_ENCRYPTION_KEYS entry {kid!r} uses a weak placeholder")
    if trimmed.startswith("b64:"):
        payload = trimmed[4:]
        if not payload:
            raise ConfigError(f"Empty b64 key material for {kid!r}")
        try:
            key_bytes = base64.b64decode(payload, validate=True)
        except (ValueError, binascii.Error) as exc:
            raise ConfigError(f"Invalid base64 key material for {kid!r}") from exc
    elif trimmed.startswith("hex:"):
        payload = trimmed[4:]
        if not payload or any(ch.isspace() for ch in payload):
            raise ConfigError(f"Invalid hex key material for {kid!r}")
        try:
            key_bytes = bytes.fromhex(payload)
        except ValueError as exc:
            raise ConfigError(f"Invalid hex key material for {kid!r}") from exc
    else:
        key_bytes = raw_secret.encode("utf-8")

    if len(key_bytes) < MIN_APPLE_ENCRYPTION_KEY_BYTES:
        raise ConfigError(
            f"APPLE_TOKEN_ENCRYPTION_KEYS entry {kid!r} must decode to at least "
            f"{MIN_APPLE_ENCRYPTION_KEY_BYTES} bytes"
        )
    decoded_text = key_bytes.decode("utf-8", errors="ignore").strip().lower()
    if decoded_text in WEAK_JWT_SECRETS:
        raise ConfigError(f"APPLE_TOKEN_ENCRYPTION_KEYS entry {kid!r} uses a weak secret")
    return key_bytes


def parse_apple_token_encryption_keyring(raw: Optional[str]) -> dict[str, bytes]:
    if raw is None or not raw.strip():
        return {}
    keyring: dict[str, bytes] = {}
    for item in raw.split(","):
        entry = item.strip()
        if not entry:
            raise ConfigError("APPLE_TOKEN_ENCRYPTION_KEYS must not contain empty entries")
        if ":" not in entry:
            raise ConfigError(
                "APPLE_TOKEN_ENCRYPTION_KEYS entries must follow '<kid>:<secret>' syntax"
            )
        kid, secret_spec = entry.split(":", 1)
        if not APPLE_KID_RE.fullmatch(kid):
            raise ConfigError(
                f"Invalid key ID {kid!r} in APPLE_TOKEN_ENCRYPTION_KEYS; "
                "expected ^[A-Za-z0-9._-]{1,64}$"
            )
        if kid in keyring:
            raise ConfigError(f"Duplicate key ID {kid!r} in APPLE_TOKEN_ENCRYPTION_KEYS")
        keyring[kid] = _decode_apple_encryption_key_material(secret_spec, kid=kid)
    return keyring


def validate_apple_private_key_pem(raw_pem: str) -> str:
    if not isinstance(raw_pem, str) or not raw_pem.strip():
        raise ConfigError("APPLE_PRIVATE_KEY_PEM must be a non-empty EC P-256 PEM private key")
    normalized = raw_pem.replace("\\n", "\n").strip()
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    try:
        key = serialization.load_pem_private_key(normalized.encode("utf-8"), password=None)
    except Exception as exc:  # noqa: BLE001 - fail closed on any PEM parse failure
        raise ConfigError(f"Invalid APPLE_PRIVATE_KEY_PEM: {exc}") from exc
    if not isinstance(key, ec.EllipticCurvePrivateKey) or not isinstance(
        key.curve, ec.SECP256R1
    ):
        raise ConfigError("APPLE_PRIVATE_KEY_PEM must be an EC P-256 (SECP256R1) private key")
    return normalized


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

    apple_auth_enabled: bool = False
    apple_issuer: str = DEFAULT_APPLE_ISSUER
    apple_allowed_audiences: tuple[str, ...] = ()
    apple_allowed_origin: str = DEFAULT_APPLE_ALLOWED_ORIGIN
    apple_jwks_url: str = DEFAULT_APPLE_JWKS_URL
    apple_token_url: str = DEFAULT_APPLE_TOKEN_URL
    apple_revoke_url: str = DEFAULT_APPLE_REVOKE_URL
    apple_team_id: Optional[str] = None
    apple_key_id: Optional[str] = None
    apple_private_key_pem: Optional[str] = None
    apple_token_encryption_keys: Mapping[str, bytes] = field(
        default_factory=lambda: MappingProxyType({})
    )
    apple_token_encryption_active_key_id: Optional[str] = None
    apple_challenge_ttl_seconds: int = DEFAULT_APPLE_CHALLENGE_TTL_SECONDS
    apple_jwks_cache_ttl_seconds: int = DEFAULT_APPLE_JWKS_CACHE_TTL_SECONDS
    apple_http_timeout_seconds: int = DEFAULT_APPLE_HTTP_TIMEOUT_SECONDS
    apple_http_max_inflight: int = DEFAULT_APPLE_HTTP_MAX_INFLIGHT
    apple_revocation_poll_interval_seconds: int = DEFAULT_APPLE_REVOCATION_POLL_INTERVAL_SECONDS
    apple_revocation_lease_seconds: int = DEFAULT_APPLE_REVOCATION_LEASE_SECONDS
    apple_revocation_max_attempts: int = DEFAULT_APPLE_REVOCATION_MAX_ATTEMPTS
    require_auth_jwt_for_apple: bool = field(default=True, repr=False)

    # WP-B3: 跨设备同步 A 路配额与分页限制
    sync_max_ops_per_push: int = 200
    sync_max_ops_per_record: int = 2000
    sync_max_pull_limit: int = 500
    sync_max_pull_trade_ops: int = 5000
    sync_max_payload_bytes: int = 32 * 1024 * 1024
    sync_max_live_epochs: int = 1000
    sync_max_live_records: int = 20000
    sync_max_live_trade_ops: int = 200000

    # WP-B4: 跨设备同步 B 路配额与游标 HMAC 签名
    sync_state_max_row_bytes: int = 524_288
    sync_max_live_review_archives: int = 20_000
    sync_max_total_review_archives: int = 50_000
    sync_cursor_hmac_secret: str = field(default="", repr=False)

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
            "apple_auth_enabled",
            "require_auth_jwt_for_apple",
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

        validate_apple_issuer(self.apple_issuer)
        validate_apple_allowed_origin(self.apple_allowed_origin)
        validate_apple_endpoint_url(
            self.apple_jwks_url,
            allowed_origin=self.apple_allowed_origin,
            field_name="APPLE_JWKS_URL",
        )
        validate_apple_endpoint_url(
            self.apple_token_url,
            allowed_origin=self.apple_allowed_origin,
            field_name="APPLE_TOKEN_URL",
        )
        validate_apple_endpoint_url(
            self.apple_revoke_url,
            allowed_origin=self.apple_allowed_origin,
            field_name="APPLE_REVOKE_URL",
        )

        if len(self.apple_allowed_audiences) > MAX_APPLE_ALLOWED_AUDIENCES:
            raise ConfigError(
                f"APPLE_ALLOWED_AUDIENCES supports at most {MAX_APPLE_ALLOWED_AUDIENCES} entries"
            )
        for aud in self.apple_allowed_audiences:
            if not isinstance(aud, str) or not aud.strip() or any(ch.isspace() for ch in aud):
                raise ConfigError("APPLE_ALLOWED_AUDIENCES contains an invalid audience identifier")

        for bounded_apple_name, low, high in (
            ("apple_challenge_ttl_seconds", 30, 900),
            ("apple_jwks_cache_ttl_seconds", 60, 3600),
            ("apple_http_timeout_seconds", 1, 30),
            ("apple_http_max_inflight", 1, 64),
            ("apple_revocation_poll_interval_seconds", 1, 300),
            ("apple_revocation_lease_seconds", 15, 600),
            ("apple_revocation_max_attempts", 1, 50),
        ):
            val = getattr(self, bounded_apple_name)
            if isinstance(val, bool) or not isinstance(val, int) or val < low or val > high:
                raise ConfigError(f"{bounded_apple_name} must be an integer in [{low}, {high}]")
        if self.apple_revocation_lease_seconds < self.apple_http_timeout_seconds + 2:
            raise ConfigError(
                "APPLE_REVOCATION_LEASE_SECONDS must be >= APPLE_HTTP_TIMEOUT_SECONDS + 2"
            )

        for sync_name, low, high in (
            ("sync_max_ops_per_push", 1, 10_000),
            ("sync_max_ops_per_record", 1, 100_000),
            ("sync_max_pull_limit", 1, 500),
            ("sync_max_pull_trade_ops", 1, 1_000_000),
            ("sync_max_payload_bytes", 1, 1_073_741_824),
            ("sync_max_live_epochs", 1, 1_000_000),
            ("sync_max_live_records", 1, 10_000_000),
            ("sync_max_live_trade_ops", 1, 100_000_000),
        ):
            sval = getattr(self, sync_name)
            if isinstance(sval, bool) or not isinstance(sval, int) or sval < low or sval > high:
                raise ConfigError(f"{sync_name} must be an integer in [{low}, {high}]")
        self._validate_sync_state_settings()

        keyring = dict(self.apple_token_encryption_keys)
        if keyring or self.apple_token_encryption_active_key_id is not None:
            if not keyring:
                raise ConfigError(
                    "APPLE_TOKEN_ENCRYPTION_KEYS is required when APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID is set"
                )
            for kid, key_bytes in keyring.items():
                if not isinstance(kid, str) or not APPLE_KID_RE.fullmatch(kid):
                    raise ConfigError(
                        f"Invalid APPLE_TOKEN_ENCRYPTION_KEYS key ID {kid!r}"
                    )
                if not isinstance(key_bytes, (bytes, bytearray)) or len(bytes(key_bytes)) < MIN_APPLE_ENCRYPTION_KEY_BYTES:
                    raise ConfigError(
                        f"APPLE_TOKEN_ENCRYPTION_KEYS entry {kid!r} must be >= {MIN_APPLE_ENCRYPTION_KEY_BYTES} bytes"
                    )
                if self.auth_jwt_secret is not None:
                    raw_jwt_bytes = self.auth_jwt_secret.encode("utf-8")
                    trimmed_jwt_bytes = self.auth_jwt_secret.strip().encode("utf-8")
                    kb = bytes(key_bytes)
                    if hmac.compare_digest(kb, raw_jwt_bytes) or hmac.compare_digest(
                        kb, trimmed_jwt_bytes
                    ):
                        raise ConfigError(
                            "APPLE_TOKEN_ENCRYPTION_KEYS must not reuse AUTH_JWT_SECRET material"
                        )
            active_kid = self.apple_token_encryption_active_key_id
            if not active_kid or active_kid not in keyring:
                raise ConfigError(
                    "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID must reference an entry in APPLE_TOKEN_ENCRYPTION_KEYS"
                )
        object.__setattr__(
            self,
            "apple_token_encryption_keys",
            MappingProxyType({k: bytes(v) for k, v in keyring.items()}),
        )

        if self.apple_private_key_pem is not None:
            validate_apple_private_key_pem(self.apple_private_key_pem)

        if self.apple_auth_enabled:
            if not self.database_url:
                raise ConfigError("DATABASE_URL is required when APPLE_AUTH_ENABLED=true")
            if self.require_auth_jwt_for_apple and not self.auth_jwt_secret:
                raise ConfigError("AUTH_JWT_SECRET is required when APPLE_AUTH_ENABLED=true")
            if not self.apple_allowed_audiences:
                raise ConfigError(
                    "APPLE_ALLOWED_AUDIENCES must define 1..8 entries when APPLE_AUTH_ENABLED=true"
                )
            if not self.apple_team_id or not self.apple_team_id.strip():
                raise ConfigError("APPLE_TEAM_ID is required when APPLE_AUTH_ENABLED=true")
            if not self.apple_key_id or not self.apple_key_id.strip():
                raise ConfigError("APPLE_KEY_ID is required when APPLE_AUTH_ENABLED=true")
            if not self.apple_private_key_pem:
                raise ConfigError("APPLE_PRIVATE_KEY_PEM is required when APPLE_AUTH_ENABLED=true")
            if not self.apple_token_encryption_keys or not self.apple_token_encryption_active_key_id:
                raise ConfigError(
                    "APPLE_TOKEN_ENCRYPTION_KEYS and APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID "
                    "are required when APPLE_AUTH_ENABLED=true"
                )

    def __repr__(self) -> str:
        masked_jwt = "***" if self.auth_jwt_secret is not None else None
        masked_ak = "***" if self.s3_access_key_id is not None else None
        masked_sk = "***" if self.s3_secret_access_key is not None else None
        masked_dsn = "***" if self.database_url is not None else None
        masked_apple_pem = "***" if self.apple_private_key_pem is not None else None
        masked_apple_keys = (
            tuple(self.apple_token_encryption_keys.keys())
            if self.apple_token_encryption_keys
            else ()
        )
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
            f"apple_auth_enabled={self.apple_auth_enabled!r}, "
            f"apple_issuer={self.apple_issuer!r}, "
            f"apple_allowed_audiences={self.apple_allowed_audiences!r}, "
            f"apple_allowed_origin={self.apple_allowed_origin!r}, "
            f"apple_jwks_url={self.apple_jwks_url!r}, "
            f"apple_token_url={self.apple_token_url!r}, "
            f"apple_revoke_url={self.apple_revoke_url!r}, "
            f"apple_team_id={self.apple_team_id!r}, "
            f"apple_key_id={self.apple_key_id!r}, "
            f"apple_private_key_pem={masked_apple_pem!r}, "
            f"apple_token_encryption_key_ids={masked_apple_keys!r}, "
            f"apple_token_encryption_active_key_id={self.apple_token_encryption_active_key_id!r}, "
            f"sync_max_ops_per_push={self.sync_max_ops_per_push!r}, "
            f"sync_max_ops_per_record={self.sync_max_ops_per_record!r}, "
            f"sync_max_pull_limit={self.sync_max_pull_limit!r}, "
            f"sync_max_pull_trade_ops={self.sync_max_pull_trade_ops!r}, "
            f"sync_max_payload_bytes={self.sync_max_payload_bytes!r}, "
            f"sync_max_live_epochs={self.sync_max_live_epochs!r}, "
            f"sync_max_live_records={self.sync_max_live_records!r}, "
            f"sync_max_live_trade_ops={self.sync_max_live_trade_ops!r}, "
            f"sync_state_max_row_bytes={self.sync_state_max_row_bytes!r}, "
            f"sync_max_live_review_archives={self.sync_max_live_review_archives!r}, "
            f"sync_max_total_review_archives={self.sync_max_total_review_archives!r}, "
            f"sync_cursor_hmac_secret={'***' if self.sync_cursor_hmac_secret else ''!r}, "
            f"database_url={masked_dsn!r}"
            ")"
        )

    def _validate_sync_state_settings(self) -> None:
        for sync_name, low, high in (
            ("sync_state_max_row_bytes", 65_536, 1_048_576),
            ("sync_max_live_review_archives", 1, 1_000_000),
            ("sync_max_total_review_archives", 1, 5_000_000),
        ):
            sval = getattr(self, sync_name)
            if isinstance(sval, bool) or not isinstance(sval, int) or sval < low or sval > high:
                raise ConfigError(f"{sync_name} must be an integer in [{low}, {high}]")
        if not isinstance(self.sync_cursor_hmac_secret, str):
            raise ConfigError("sync_cursor_hmac_secret must be a string")
        if self.sync_cursor_hmac_secret and len(self.sync_cursor_hmac_secret) < 16:
            raise ConfigError("SYNC_CURSOR_HMAC_SECRET must be at least 16 characters when set")

    def effective_sync_cursor_hmac_key(self) -> bytes:
        """Derive a 32-byte HMAC key for B-path pagination cursors."""
        secret = (
            self.sync_cursor_hmac_secret
            or self.auth_jwt_secret
            or "kline-legacy-compat-cursor-fallback"
        )
        return hashlib.sha256(b"kline-sync-state-cursor:" + secret.encode("utf-8")).digest()

    def __deepcopy__(self, _memo: dict[int, Any]) -> AppSettings:
        """All fields on frozen AppSettings are immutable (including MappingProxyType)."""
        return self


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

    database_url = _parse_database_url(env)
    apple_fields = _parse_apple_fields_from_env(env)
    sync_fields = _parse_sync_fields_from_env(env)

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
        **apple_fields,
        **sync_fields,
    )


def _parse_sync_fields_from_env(environ: Mapping[str, str]) -> dict[str, Any]:
    raw_cursor_secret = environ.get("SYNC_CURSOR_HMAC_SECRET", "")
    if raw_cursor_secret is None:
        raw_cursor_secret = ""
    cursor_secret = raw_cursor_secret.strip()
    if cursor_secret and len(cursor_secret) < 16:
        raise ConfigError("SYNC_CURSOR_HMAC_SECRET must be at least 16 characters when set")
    return {
        "sync_max_ops_per_push": _parse_int(
            environ.get("SYNC_MAX_OPS_PER_PUSH"),
            name="SYNC_MAX_OPS_PER_PUSH",
            default=200,
            min_value=1,
            max_value=10_000,
        ),
        "sync_max_ops_per_record": _parse_int(
            environ.get("SYNC_MAX_OPS_PER_RECORD"),
            name="SYNC_MAX_OPS_PER_RECORD",
            default=2000,
            min_value=1,
            max_value=100_000,
        ),
        "sync_max_pull_limit": _parse_int(
            environ.get("SYNC_MAX_PULL_LIMIT"),
            name="SYNC_MAX_PULL_LIMIT",
            default=500,
            min_value=1,
            max_value=500,
        ),
        "sync_max_pull_trade_ops": _parse_int(
            environ.get("SYNC_MAX_PULL_TRADE_OPS"),
            name="SYNC_MAX_PULL_TRADE_OPS",
            default=5000,
            min_value=1,
            max_value=1_000_000,
        ),
        "sync_max_payload_bytes": _parse_int(
            environ.get("SYNC_MAX_PAYLOAD_BYTES"),
            name="SYNC_MAX_PAYLOAD_BYTES",
            default=32 * 1024 * 1024,
            min_value=1,
            max_value=1_073_741_824,
        ),
        "sync_max_live_epochs": _parse_int(
            environ.get("SYNC_MAX_LIVE_EPOCHS"),
            name="SYNC_MAX_LIVE_EPOCHS",
            default=1000,
            min_value=1,
            max_value=1_000_000,
        ),
        "sync_max_live_records": _parse_int(
            environ.get("SYNC_MAX_LIVE_RECORDS"),
            name="SYNC_MAX_LIVE_RECORDS",
            default=20000,
            min_value=1,
            max_value=10_000_000,
        ),
        "sync_max_live_trade_ops": _parse_int(
            environ.get("SYNC_MAX_LIVE_TRADE_OPS"),
            name="SYNC_MAX_LIVE_TRADE_OPS",
            default=200000,
            min_value=1,
            max_value=100_000_000,
        ),
        "sync_state_max_row_bytes": _parse_int(
            environ.get("SYNC_STATE_MAX_ROW_BYTES"),
            name="SYNC_STATE_MAX_ROW_BYTES",
            default=524_288,
            min_value=65_536,
            max_value=1_048_576,
        ),
        "sync_max_live_review_archives": _parse_int(
            environ.get("SYNC_MAX_LIVE_REVIEW_ARCHIVES"),
            name="SYNC_MAX_LIVE_REVIEW_ARCHIVES",
            default=20_000,
            min_value=1,
            max_value=1_000_000,
        ),
        "sync_max_total_review_archives": _parse_int(
            environ.get("SYNC_MAX_TOTAL_REVIEW_ARCHIVES"),
            name="SYNC_MAX_TOTAL_REVIEW_ARCHIVES",
            default=50_000,
            min_value=1,
            max_value=5_000_000,
        ),
        "sync_cursor_hmac_secret": cursor_secret,
    }


def _parse_apple_fields_from_env(environ: Mapping[str, str]) -> dict[str, Any]:
    apple_auth_enabled = _parse_bool(
        environ.get("APPLE_AUTH_ENABLED"),
        default=False,
        name="APPLE_AUTH_ENABLED",
    )
    raw_apple_issuer = _parse_optional_str(environ.get("APPLE_ISSUER"))
    apple_issuer = validate_apple_issuer(raw_apple_issuer or DEFAULT_APPLE_ISSUER)

    apple_allowed_audiences = parse_apple_allowed_audiences(environ.get("APPLE_ALLOWED_AUDIENCES"))

    raw_apple_origin = _parse_optional_str(environ.get("APPLE_ALLOWED_ORIGIN"))
    apple_allowed_origin = validate_apple_allowed_origin(
        raw_apple_origin or DEFAULT_APPLE_ALLOWED_ORIGIN
    )

    apple_jwks_url = validate_apple_endpoint_url(
        _parse_optional_str(environ.get("APPLE_JWKS_URL")) or DEFAULT_APPLE_JWKS_URL,
        allowed_origin=apple_allowed_origin,
        field_name="APPLE_JWKS_URL",
    )
    apple_token_url = validate_apple_endpoint_url(
        _parse_optional_str(environ.get("APPLE_TOKEN_URL")) or DEFAULT_APPLE_TOKEN_URL,
        allowed_origin=apple_allowed_origin,
        field_name="APPLE_TOKEN_URL",
    )
    apple_revoke_url = validate_apple_endpoint_url(
        _parse_optional_str(environ.get("APPLE_REVOKE_URL")) or DEFAULT_APPLE_REVOKE_URL,
        allowed_origin=apple_allowed_origin,
        field_name="APPLE_REVOKE_URL",
    )

    apple_team_id = _parse_optional_str(environ.get("APPLE_TEAM_ID"))
    apple_key_id = _parse_optional_str(environ.get("APPLE_KEY_ID"))
    raw_apple_pem = _parse_optional_str(environ.get("APPLE_PRIVATE_KEY_PEM"))
    apple_private_key_pem = (
        validate_apple_private_key_pem(raw_apple_pem) if raw_apple_pem is not None else None
    )

    raw_enc_keys = environ.get("APPLE_TOKEN_ENCRYPTION_KEYS")
    apple_token_encryption_keys = parse_apple_token_encryption_keyring(raw_enc_keys)
    apple_token_encryption_active_key_id = _parse_optional_str(
        environ.get("APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID")
    )

    apple_challenge_ttl_seconds = _parse_int(
        environ.get("APPLE_CHALLENGE_TTL_SECONDS"),
        default=DEFAULT_APPLE_CHALLENGE_TTL_SECONDS,
        name="APPLE_CHALLENGE_TTL_SECONDS",
        min_value=30,
        max_value=900,
    )
    apple_jwks_cache_ttl_seconds = _parse_int(
        environ.get("APPLE_JWKS_CACHE_TTL_SECONDS"),
        default=DEFAULT_APPLE_JWKS_CACHE_TTL_SECONDS,
        name="APPLE_JWKS_CACHE_TTL_SECONDS",
        min_value=60,
        max_value=3600,
    )
    apple_http_timeout_seconds = _parse_int(
        environ.get("APPLE_HTTP_TIMEOUT_SECONDS"),
        default=DEFAULT_APPLE_HTTP_TIMEOUT_SECONDS,
        name="APPLE_HTTP_TIMEOUT_SECONDS",
        min_value=1,
        max_value=30,
    )
    apple_http_max_inflight = _parse_int(
        environ.get("APPLE_HTTP_MAX_INFLIGHT"),
        default=DEFAULT_APPLE_HTTP_MAX_INFLIGHT,
        name="APPLE_HTTP_MAX_INFLIGHT",
        min_value=1,
        max_value=64,
    )
    apple_revocation_poll_interval_seconds = _parse_int(
        environ.get("APPLE_REVOCATION_POLL_INTERVAL_SECONDS"),
        default=DEFAULT_APPLE_REVOCATION_POLL_INTERVAL_SECONDS,
        name="APPLE_REVOCATION_POLL_INTERVAL_SECONDS",
        min_value=1,
        max_value=300,
    )
    apple_revocation_lease_seconds = _parse_int(
        environ.get("APPLE_REVOCATION_LEASE_SECONDS"),
        default=DEFAULT_APPLE_REVOCATION_LEASE_SECONDS,
        name="APPLE_REVOCATION_LEASE_SECONDS",
        min_value=15,
        max_value=600,
    )
    apple_revocation_max_attempts = _parse_int(
        environ.get("APPLE_REVOCATION_MAX_ATTEMPTS"),
        default=DEFAULT_APPLE_REVOCATION_MAX_ATTEMPTS,
        name="APPLE_REVOCATION_MAX_ATTEMPTS",
        min_value=1,
        max_value=50,
    )

    return {
        "apple_auth_enabled": apple_auth_enabled,
        "apple_issuer": apple_issuer,
        "apple_allowed_audiences": apple_allowed_audiences,
        "apple_allowed_origin": apple_allowed_origin,
        "apple_jwks_url": apple_jwks_url,
        "apple_token_url": apple_token_url,
        "apple_revoke_url": apple_revoke_url,
        "apple_team_id": apple_team_id,
        "apple_key_id": apple_key_id,
        "apple_private_key_pem": apple_private_key_pem,
        "apple_token_encryption_keys": apple_token_encryption_keys,
        "apple_token_encryption_active_key_id": apple_token_encryption_active_key_id,
        "apple_challenge_ttl_seconds": apple_challenge_ttl_seconds,
        "apple_jwks_cache_ttl_seconds": apple_jwks_cache_ttl_seconds,
        "apple_http_timeout_seconds": apple_http_timeout_seconds,
        "apple_http_max_inflight": apple_http_max_inflight,
        "apple_revocation_poll_interval_seconds": apple_revocation_poll_interval_seconds,
        "apple_revocation_lease_seconds": apple_revocation_lease_seconds,
        "apple_revocation_max_attempts": apple_revocation_max_attempts,
    }


def _parse_database_url(environ: Mapping[str, str]) -> Optional[str]:
    raw_database_url = environ.get("DATABASE_URL")
    if raw_database_url is not None and not raw_database_url.strip():
        raise ConfigError(
            "DATABASE_URL is set but empty/whitespace-only; "
            "unset DATABASE_URL for local InMemory dev or provide a valid PostgreSQL DSN"
        )
    return _parse_optional_str(raw_database_url)


def load_apple_settings_from_env(
    environ: Optional[Mapping[str, str]] = None,
    *,
    database_url: Optional[str] = None,
) -> AppSettings:
    """Validate and load Apple auth / revocation outbox settings for standalone workers."""
    env = os.environ if environ is None else environ
    apple_fields = _parse_apple_fields_from_env(env)
    resolved_dsn = _parse_database_url(env) or (
        database_url.strip() if database_url and database_url.strip() else None
    )
    return AppSettings(
        auth_mode="legacy_compat",
        legacy_compat_acknowledged=True,
        auth_jwt_secret=_parse_optional_str(env.get("AUTH_JWT_SECRET")),
        database_url=resolved_dsn,
        require_auth_jwt_for_apple=False,
        **apple_fields,
    )
