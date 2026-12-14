# backend/tests/test_auth_config_and_jwt.py
"""Spec §4.1-4.2 & §7.1-7.3 启动配置、PyJWT 验签与 TenantIdentity 边界单元测试。"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import logging
import time

import jwt
import pytest

from app.auth import AuthError, TenantIdentity, resolve_tenant_identity
from app.config import AppSettings, ConfigError, load_settings_from_env

VALID_SECRET = "test-jwt-secret-key-at-least-32-bytes-long!"
OTHER_SECRET = "other-jwt-secret-key-at-least-32-bytes-long!"


def _b64url(data: dict) -> str:
    raw = json.dumps(data, separators=(",", ":")).encode("utf-8")
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _strict_env(**overrides: str) -> dict[str, str]:
    env = {
        "AUTH_MODE": "strict",
        "AUTH_JWT_SECRET": VALID_SECRET,
    }
    env.update(overrides)
    return env


def _compat_env(**overrides: str) -> dict[str, str]:
    env = {
        "AUTH_MODE": "legacy_compat",
        "LEGACY_COMPAT_ACKNOWLEDGED": "true",
    }
    env.update(overrides)
    return env


def _s3_env(**overrides: str) -> dict[str, str]:
    env = _strict_env(
        STORAGE_BACKEND="s3",
        S3_BUCKET="kline-private-bucket",
        S3_ENDPOINT_URL="https://s3.example.com",
        S3_REGION="us-east-1",
        S3_ACCESS_KEY_ID="AKIAEXAMPLEKEY",
        S3_SECRET_ACCESS_KEY="very-secret-s3-access-key-value",
    )
    env.update(overrides)
    return env


def _make_hs256_token(
    payload: dict,
    *,
    secret: str = VALID_SECRET,
) -> str:
    return jwt.encode(payload, secret, algorithm="HS256")


# ── 1. Startup fail-closed configuration checks ───────────────────────────────


def test_empty_env_defaults_to_strict_and_fails_without_jwt_secret() -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env({})


@pytest.mark.parametrize("bad_mode", ["", "   ", "off", "compat", "disabled", "DEBUG"])
def test_invalid_auth_mode_fails_closed(bad_mode: str) -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env({"AUTH_MODE": bad_mode, "AUTH_JWT_SECRET": VALID_SECRET})


@pytest.mark.parametrize(
    "ack_value",
    [None, "", "false", "0", "no", "maybe", "TRUE_ISH"],
)
def test_legacy_compat_without_explicit_acknowledgement_fails_closed(
    ack_value: str | None,
) -> None:
    env = {"AUTH_MODE": "legacy_compat"}
    if ack_value is not None:
        env["LEGACY_COMPAT_ACKNOWLEDGED"] = ack_value
    with pytest.raises(ConfigError):
        load_settings_from_env(env)


@pytest.mark.parametrize(
    "forbidden_flag",
    [
        "LEGACY_COMPAT_ACKNOWLEDGED",
        "ALLOW_LEGACY_GET_META",
        "ALLOW_LEGACY_LEASELESS_DOWNLOAD",
    ],
)
def test_strict_mode_rejects_any_legacy_compat_flag(forbidden_flag: str) -> None:
    with pytest.raises((ConfigError, RuntimeError, ValueError)):
        load_settings_from_env(_strict_env(**{forbidden_flag: "true"}))


def test_legacy_compat_defaults_legacy_endpoints_disabled_unless_explicit() -> None:
    settings = load_settings_from_env(_compat_env())
    assert settings.auth_mode == "legacy_compat"
    assert settings.legacy_compat_acknowledged is True
    assert settings.allow_legacy_get_meta is False
    assert settings.allow_legacy_leaseless_download is False
    assert settings.auth_jwt_secret is None
    assert settings.default_tenant_id == "anonymous_default"


def test_legacy_compat_explicit_flags_and_custom_tenant_succeed() -> None:
    settings = load_settings_from_env(
        _compat_env(
            ALLOW_LEGACY_GET_META="true",
            ALLOW_LEGACY_LEASELESS_DOWNLOAD="true",
            DEFAULT_TENANT_ID="nas_legacy:01@host-a",
        )
    )
    assert settings.allow_legacy_get_meta is True
    assert settings.allow_legacy_leaseless_download is True
    assert settings.default_tenant_id == "nas_legacy:01@host-a"


@pytest.mark.parametrize(
    "weak_secret",
    [
        "",
        "   ",
        "short-secret-under-32-bytes",
        "   short-padded   " + " " * 20,
        "x" * 31,
        "秘" * 10,  # 30 UTF-8 bytes < 32
        "changeme",
        "CHANGEME",
        "  changeme  ",
        "secret",
        "dev-secret",
        "dev_secret",
        "password",
        "placeholder",
        "test-secret",
        "default",
    ],
)
def test_short_or_weak_jwt_secret_fails_closed_in_strict_and_compat(
    weak_secret: str,
) -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(AUTH_JWT_SECRET=weak_secret))

    # Empty string in legacy_compat means unconfigured; non-empty weak secrets must still fail.
    if weak_secret != "":
        with pytest.raises(ConfigError):
            load_settings_from_env(_compat_env(AUTH_JWT_SECRET=weak_secret))


def test_multibyte_utf8_jwt_secret_at_least_32_bytes_is_accepted() -> None:
    # 11 CJK characters = 33 UTF-8 bytes (>= 32)
    secret_33_bytes = "秘" * 11
    settings = load_settings_from_env(_strict_env(AUTH_JWT_SECRET=secret_33_bytes))
    assert settings.auth_jwt_secret == secret_33_bytes


@pytest.mark.parametrize("bad_leeway", ["-1", "121", "999", "abc", "1.5", "true", "false"])
def test_invalid_jwt_leeway_seconds_fails_closed(bad_leeway: str) -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(AUTH_JWT_LEEWAY_SECONDS=bad_leeway))


def test_bool_jwt_leeway_rejected_on_direct_settings_construction() -> None:
    with pytest.raises(ConfigError):
        AppSettings(
            auth_mode="strict",
            auth_jwt_secret=VALID_SECRET,
            auth_jwt_leeway_seconds=True,  # type: ignore[arg-type]
        )


@pytest.mark.parametrize("valid_leeway", ["0", "1", "30", "120"])
def test_valid_jwt_leeway_bounds_accepted(valid_leeway: str) -> None:
    settings = load_settings_from_env(_strict_env(AUTH_JWT_LEEWAY_SECONDS=valid_leeway))
    assert settings.auth_jwt_leeway_seconds == int(valid_leeway)


@pytest.mark.parametrize(
    "bad_tenant",
    ["", "   ", "bad tenant", "bad/tenant", "bad$tenant", "tenant\n", "a" * 129],
)
def test_invalid_default_tenant_id_fails_closed(bad_tenant: str) -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(DEFAULT_TENANT_ID=bad_tenant))


def test_strict_s3_non_loopback_http_fails_closed_without_explicit_flag() -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env(_s3_env(S3_ENDPOINT_URL="http://minio:9000"))


@pytest.mark.parametrize(
    "loopback_url",
    ["http://127.0.0.1:9000", "http://localhost:9000", "http://[::1]:9000"],
)
def test_strict_s3_loopback_http_allowed_without_insecure_flag(loopback_url: str) -> None:
    settings = load_settings_from_env(_s3_env(S3_ENDPOINT_URL=loopback_url))
    assert settings.storage_backend == "s3"
    assert settings.s3_endpoint_url == loopback_url
    assert settings.scheduler_mode == "reclaim_only"


def test_strict_s3_non_loopback_http_allowed_only_with_explicit_insecure_flag() -> None:
    settings = load_settings_from_env(
        _s3_env(S3_ENDPOINT_URL="http://minio:9000", S3_ALLOW_INSECURE_HTTP="true")
    )
    assert settings.s3_allow_insecure_http is True
    assert settings.s3_endpoint_url == "http://minio:9000"


def test_s3_missing_required_vars_and_full_scheduler_mode_fail_closed() -> None:
    for missing_key in (
        "S3_BUCKET",
        "S3_ENDPOINT_URL",
        "S3_REGION",
        "S3_ACCESS_KEY_ID",
        "S3_SECRET_ACCESS_KEY",
    ):
        env = _s3_env()
        del env[missing_key]
        with pytest.raises(ConfigError):
            load_settings_from_env(env)

    with pytest.raises(ConfigError):
        load_settings_from_env(_s3_env(SCHEDULER_MODE="full"))

    with pytest.raises(ConfigError):
        load_settings_from_env(_s3_env(S3_PRESIGN_TTL_SECONDS="29"))

    with pytest.raises(ConfigError):
        load_settings_from_env(_s3_env(S3_PRESIGN_TTL_SECONDS="901"))


def test_rate_limit_and_scheduler_validation_and_trusted_proxy_cidrs() -> None:
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(RATE_LIMIT_TRUSTED_PROXIES="10.0.0.1,not-a-cidr"))
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(MAX_RATE_LIMIT_BUCKETS="0"))
    with pytest.raises(ConfigError):
        load_settings_from_env(_strict_env(LEASE_RECLAIM_INTERVAL_SECONDS="0"))

    settings = load_settings_from_env(
        _strict_env(
            RATE_LIMIT_TRUSTED_PROXIES="172.28.0.0/24, 10.0.0.5",
            TRAINING_SET_CACHE_POLICY="immutable-v1",
        )
    )
    assert settings.rate_limit_trusted_proxies == ("172.28.0.0/24", "10.0.0.5/32")
    assert settings.training_set_cache_policy == "immutable-v1"


def test_settings_repr_masks_secrets_and_loads_from_os_environ(monkeypatch) -> None:
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("S3_BUCKET", "kline-private-bucket")
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("S3_REGION", "us-east-1")
    monkeypatch.setenv("S3_ACCESS_KEY_ID", "AKIA_MASKED_TEST_KEY")
    monkeypatch.setenv("S3_SECRET_ACCESS_KEY", "SUPER_SECRET_S3_KEY_DO_NOT_LEAK")
    monkeypatch.setenv("DATABASE_URL", "postgresql://kline:SUPER_SECRET_DB_PASS@db:5432/kline")

    settings = load_settings_from_env()
    rendered = repr(settings)
    assert VALID_SECRET not in rendered
    assert "SUPER_SECRET_S3_KEY_DO_NOT_LEAK" not in rendered
    assert "AKIA_MASKED_TEST_KEY" not in rendered
    assert "SUPER_SECRET_DB_PASS" not in rendered
    assert "***" in rendered


def test_absent_database_url_resolves_none_and_present_blank_fails_closed() -> None:
    absent_settings = load_settings_from_env(_strict_env())
    assert absent_settings.database_url is None

    for blank_dsn in ("", "   ", "\t\n"):
        with pytest.raises(ConfigError, match="DATABASE_URL"):
            load_settings_from_env(_strict_env(DATABASE_URL=blank_dsn))
        with pytest.raises(ConfigError, match="DATABASE_URL"):
            AppSettings(
                auth_mode="strict",
                auth_jwt_secret=VALID_SECRET,
                database_url=blank_dsn,
            )


# ── 2. JWT rejection matrix & TenantIdentity boundary ─────────────────────────


def test_missing_header_rejected_in_strict_mode_with_401_and_audit_log(caplog) -> None:
    settings = load_settings_from_env(_strict_env())
    with caplog.at_level(logging.DEBUG):
        with pytest.raises(AuthError) as exc_info:
            resolve_tenant_identity(None, settings)

    err = exc_info.value
    assert err.status_code == 401
    assert err.body == {"error": "unauthorized"}
    assert err.headers == {"WWW-Authenticate": "Bearer"}
    assert err.reason == "auth_missing"
    assert "auth_missing" in caplog.text


@pytest.mark.parametrize(
    "bad_header",
    [
        "",
        "   ",
        "Basic dXNlcjpwYXNz",
        "Token some-token",
        "Bearer",
        "Bearer ",
        "Bearer   ",
        "Bearer part1 part2",
        "just-a-raw-token",
        "Bearer tok\r\n",
    ],
)
def test_invalid_or_empty_authorization_header_fails_in_both_strict_and_compat(
    bad_header: str,
    caplog,
) -> None:
    strict_settings = load_settings_from_env(_strict_env())
    compat_settings = load_settings_from_env(_compat_env(AUTH_JWT_SECRET=VALID_SECRET))

    for settings in (strict_settings, compat_settings):
        caplog.clear()
        with caplog.at_level(logging.DEBUG):
            with pytest.raises(AuthError) as exc_info:
                resolve_tenant_identity(bad_header, settings)
        assert exc_info.value.status_code == 401
        assert exc_info.value.body == {"error": "unauthorized"}
        assert exc_info.value.headers == {"WWW-Authenticate": "Bearer"}
        assert exc_info.value.reason.startswith("auth_invalid_")
        assert VALID_SECRET not in caplog.text
        if bad_header.strip():
            assert bad_header.strip() not in caplog.text


def test_bearer_token_in_compat_without_configured_secret_returns_401() -> None:
    compat_no_secret = load_settings_from_env(_compat_env())
    tok = _make_hs256_token({"sub": "user_1", "exp": int(time.time()) + 300})
    with pytest.raises(AuthError) as exc_info:
        resolve_tenant_identity(f"Bearer {tok}", compat_no_secret)
    assert exc_info.value.status_code == 401
    assert exc_info.value.reason == "auth_invalid_unconfigured_secret"


def test_jwt_wrong_signature_alg_none_and_rs256_rejected(caplog) -> None:
    settings = load_settings_from_env(_strict_env())
    now = int(time.time())

    wrong_sig = _make_hs256_token({"sub": "user_1", "exp": now + 300}, secret=OTHER_SECRET)
    alg_none = f"{_b64url({'alg': 'none', 'typ': 'JWT'})}.{_b64url({'sub': 'user_1', 'exp': now + 300})}."
    rs256 = f"{_b64url({'alg': 'RS256', 'typ': 'JWT'})}.{_b64url({'sub': 'user_1', 'exp': now + 300})}.fakesig"

    for tok in (wrong_sig, alg_none, rs256):
        caplog.clear()
        with caplog.at_level(logging.DEBUG):
            with pytest.raises(AuthError) as exc_info:
                resolve_tenant_identity(f"Bearer {tok}", settings)
        assert exc_info.value.status_code == 401
        assert exc_info.value.body == {"error": "unauthorized"}
        assert exc_info.value.reason.startswith("auth_invalid_")
        assert tok not in caplog.text
        assert tok not in str(exc_info.value)
        assert VALID_SECRET not in caplog.text
        assert VALID_SECRET not in str(exc_info.value)


def test_jwt_missing_exp_and_expired_beyond_leeway_rejected() -> None:
    settings = load_settings_from_env(_strict_env(AUTH_JWT_LEEWAY_SECONDS="30"))
    now = int(time.time())

    missing_exp = _make_hs256_token({"sub": "user_1"})
    expired_beyond_leeway = _make_hs256_token({"sub": "user_1", "exp": now - 35})

    for tok in (missing_exp, expired_beyond_leeway):
        with pytest.raises(AuthError) as exc_info:
            resolve_tenant_identity(f"Bearer {tok}", settings)
        assert exc_info.value.status_code == 401
        assert exc_info.value.reason.startswith("auth_invalid_")

    within_leeway = _make_hs256_token({"sub": "user_1", "exp": now - 10})
    identity = resolve_tenant_identity(f"Bearer {within_leeway}", settings)
    assert identity == TenantIdentity(user_id="user_1", is_anonymous_compat=False)


@pytest.mark.parametrize(
    "bad_sub",
    [
        None,
        12345,
        ["user_1"],
        "",
        "   ",
        " user_1",
        "user_1 ",
        "user/1",
        "user$1",
        "user\n1",
        "a" * 129,
    ],
)
def test_jwt_missing_blank_nonstring_or_invalid_sub_rejected(bad_sub) -> None:
    settings = load_settings_from_env(_strict_env())
    payload: dict = {"exp": int(time.time()) + 300}
    if bad_sub is not None:
        payload["sub"] = bad_sub
    tok = _make_hs256_token(payload)

    with pytest.raises(AuthError) as exc_info:
        resolve_tenant_identity(f"Bearer {tok}", settings)
    assert exc_info.value.status_code == 401
    assert exc_info.value.reason.startswith("auth_invalid_")


def test_jwt_sub_colliding_with_default_tenant_id_rejected() -> None:
    default_settings = load_settings_from_env(_strict_env())
    tok_default = _make_hs256_token(
        {"sub": "anonymous_default", "exp": int(time.time()) + 300}
    )
    with pytest.raises(AuthError) as exc_info:
        resolve_tenant_identity(f"Bearer {tok_default}", default_settings)
    assert exc_info.value.status_code == 401
    assert exc_info.value.reason == "auth_invalid_reserved_sub"

    custom_settings = load_settings_from_env(
        _strict_env(DEFAULT_TENANT_ID="nas_legacy_01")
    )
    tok_custom = _make_hs256_token(
        {"sub": "nas_legacy_01", "exp": int(time.time()) + 300}
    )
    with pytest.raises(AuthError) as exc_info2:
        resolve_tenant_identity(f"Bearer {tok_custom}", custom_settings)
    assert exc_info2.value.status_code == 401
    assert exc_info2.value.reason == "auth_invalid_reserved_sub"


def test_jwt_issuer_and_audience_enforcement() -> None:
    settings = load_settings_from_env(
        _strict_env(
            AUTH_JWT_ISSUER="https://auth.kline.local",
            AUTH_JWT_AUDIENCE="kline-api",
        )
    )
    now = int(time.time())

    # Missing iss / wrong iss / missing aud / wrong aud
    bad_payloads = [
        {"sub": "u1", "exp": now + 300, "aud": "kline-api"},
        {"sub": "u1", "exp": now + 300, "iss": "wrong-iss", "aud": "kline-api"},
        {"sub": "u1", "exp": now + 300, "iss": "https://auth.kline.local"},
        {"sub": "u1", "exp": now + 300, "iss": "https://auth.kline.local", "aud": "other-aud"},
    ]
    for payload in bad_payloads:
        tok = _make_hs256_token(payload)
        with pytest.raises(AuthError) as exc_info:
            resolve_tenant_identity(f"Bearer {tok}", settings)
        assert exc_info.value.status_code == 401

    # Unexpected aud when audience is not configured is also rejected by PyJWT
    no_aud_settings = load_settings_from_env(_strict_env())
    tok_unexpected_aud = _make_hs256_token(
        {"sub": "u1", "exp": now + 300, "aud": "other-service"}
    )
    with pytest.raises(AuthError):
        resolve_tenant_identity(f"Bearer {tok_unexpected_aud}", no_aud_settings)

    # Matching iss & aud succeeds
    good_tok = _make_hs256_token(
        {
            "sub": "user.1:ok@host-a",
            "exp": now + 300,
            "iss": "https://auth.kline.local",
            "aud": "kline-api",
        }
    )
    identity = resolve_tenant_identity(f"Bearer {good_tok}", settings)
    assert identity == TenantIdentity(user_id="user.1:ok@host-a", is_anonymous_compat=False)


# ── 3. Accepted paths & legacy_compat warning log ─────────────────────────────


def test_valid_hs256_accepted_and_zero_secret_or_token_in_logs(caplog) -> None:
    settings = load_settings_from_env(_strict_env())
    tok = _make_hs256_token({"sub": "tenant_alpha", "exp": int(time.time()) + 300})

    with caplog.at_level(logging.DEBUG):
        identity = resolve_tenant_identity(f"Bearer {tok}", settings)

    assert identity == TenantIdentity(user_id="tenant_alpha", is_anonymous_compat=False)
    assert tok not in caplog.text
    assert VALID_SECRET not in caplog.text


def test_missing_header_allowed_only_in_acknowledged_legacy_compat_with_warning(
    caplog,
) -> None:
    settings = load_settings_from_env(_compat_env(DEFAULT_TENANT_ID="nas_compat_user"))

    with caplog.at_level(logging.WARNING):
        identity = resolve_tenant_identity(None, settings)

    assert identity == TenantIdentity(
        user_id="nas_compat_user",
        is_anonymous_compat=True,
    )
    assert any(
        rec.levelno == logging.WARNING and "auth_missing" in rec.getMessage()
        for rec in caplog.records
    )


def _raw_hs256_token(payload_json: str, *, secret: str = VALID_SECRET) -> str:
    header_b64 = _b64url({"alg": "HS256", "typ": "JWT"})
    payload_b64 = base64.urlsafe_b64encode(payload_json.encode("utf-8")).rstrip(b"=").decode("ascii")
    signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
    sig = hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
    sig_b64 = base64.urlsafe_b64encode(sig).rstrip(b"=").decode("ascii")
    return f"{header_b64}.{payload_b64}.{sig_b64}"


@pytest.mark.parametrize(
    "bad_exp_json",
    [
        '"not-a-number"',
        '"9999999999"',
        "null",
        "[123]",
        "true",
        "false",
        '{"a":1}',
        "1e1000",
        str(10**400),
        str(-(10**400)),
    ],
)
def test_jwt_malformed_numeric_date_exp_rejected_without_500(bad_exp_json: str) -> None:
    settings = load_settings_from_env(_strict_env())
    tok = _raw_hs256_token(f'{{"sub":"user_1","exp":{bad_exp_json}}}')
    with pytest.raises(AuthError) as exc_info:
        resolve_tenant_identity(f"Bearer {tok}", settings)
    assert exc_info.value.status_code == 401
    assert exc_info.value.body == {"error": "unauthorized"}
    assert exc_info.value.headers == {"WWW-Authenticate": "Bearer"}
    assert exc_info.value.reason.startswith("auth_invalid_")


@pytest.mark.parametrize("huge_exp", [10**400, -(10**400)])
def test_jwt_signed_huge_int_exp_rejected_with_auth_error_not_overflow(huge_exp: int) -> None:
    settings = load_settings_from_env(_strict_env())
    tok = _make_hs256_token({"sub": "user_1", "exp": huge_exp})
    with pytest.raises(AuthError) as exc_info:
        resolve_tenant_identity(f"Bearer {tok}", settings)
    assert exc_info.value.status_code == 401
    assert exc_info.value.body == {"error": "unauthorized"}
    assert exc_info.value.headers == {"WWW-Authenticate": "Bearer"}
    assert exc_info.value.reason.startswith("auth_invalid_")



def test_default_tenant_id_rejects_managed_user_namespace() -> None:
    from app.config import ConfigError, load_settings_from_env

    env = _compat_env()
    env["DEFAULT_TENANT_ID"] = "usr_" + "a" * 32
    with pytest.raises(ConfigError):
        load_settings_from_env(env)


def test_wp_b1_auth_settings_defaults_bounds_and_repr() -> None:
    from app.config import ConfigError, load_settings_from_env

    settings = load_settings_from_env(_strict_env())
    assert settings.auth_access_token_ttl_seconds == 900
    assert settings.auth_refresh_token_ttl_seconds == 2592000
    assert settings.auth_delete_reauth_max_age_seconds == 300
    assert settings.auth_scrypt_max_workers == 2
    assert settings.auth_scrypt_max_inflight == 8
    assert settings.auth_rate_limit_ip_max_requests == 20
    assert settings.auth_rate_limit_email_max_requests == 10
    assert VALID_SECRET not in repr(settings)

    invalid_cases = [
        ("AUTH_ACCESS_TOKEN_TTL_SECONDS", "59"),
        ("AUTH_ACCESS_TOKEN_TTL_SECONDS", "3601"),
        ("AUTH_REFRESH_TOKEN_TTL_SECONDS", "299"),
        ("AUTH_REFRESH_TOKEN_TTL_SECONDS", "7776001"),
        ("AUTH_DELETE_REAUTH_MAX_AGE_SECONDS", "29"),
        ("AUTH_DELETE_REAUTH_MAX_AGE_SECONDS", "901"),
        ("AUTH_SCRYPT_MAX_WORKERS", "0"),
        ("AUTH_SCRYPT_MAX_WORKERS", "9"),
        ("AUTH_SCRYPT_MAX_INFLIGHT", "0"),
        ("AUTH_SCRYPT_MAX_INFLIGHT", "65"),
        ("AUTH_RATE_LIMIT_IP_MAX_REQUESTS", "0"),
        ("AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS", "0"),
    ]
    for key, val in invalid_cases:
        env = _strict_env()
        env[key] = val
        with pytest.raises(ConfigError):
            load_settings_from_env(env)


def test_managed_sub_jwt_validation_mint_rotation_and_p02_compat() -> None:
    from starlette.requests import Request

    from app.auth import (
        AuthError,
        is_managed_user_id,
        mint_access_token,
        resolve_tenant_identity,
    )
    from app.config import load_settings_from_env

    managed_uid = "usr_" + "0123456789abcdef" * 2
    assert is_managed_user_id(managed_uid) is True
    assert is_managed_user_id("tenant-a") is False
    assert is_managed_user_id("usr_short") is False

    settings = load_settings_from_env(_strict_env())
    now = int(time.time())

    def _auth_hdr(tok: str) -> str:
        return f"Bearer {tok}"

    # Minted managed access token succeeds with auth_time populated
    minted = mint_access_token(settings, user_id=managed_uid, auth_time=now, now=now)
    ident = resolve_tenant_identity(_auth_hdr(minted), settings, now=now)
    assert ident.user_id == managed_uid
    assert ident.is_anonymous_compat is False
    assert ident.auth_time == now

    # Legacy P0-2 non-managed sub continues to work without token_use/auth_time
    p02_tok = _make_hs256_token({"sub": "tenant-legacy", "exp": now + 300})
    p02_ident = resolve_tenant_identity(_auth_hdr(p02_tok), settings, now=now)
    assert p02_ident.user_id == "tenant-legacy"
    assert p02_ident.auth_time is None

    # Managed sub missing token_use or wrong token_use fails 401
    bad_use_1 = _make_hs256_token({"sub": managed_uid, "exp": now + 300, "auth_time": now})
    with pytest.raises(AuthError):
        resolve_tenant_identity(_auth_hdr(bad_use_1), settings, now=now)

    bad_use_2 = _make_hs256_token(
        {"sub": managed_uid, "exp": now + 300, "token_use": "refresh", "auth_time": now}
    )
    with pytest.raises(AuthError):
        resolve_tenant_identity(_auth_hdr(bad_use_2), settings, now=now)

    # Managed sub missing / bool / <=0 / future auth_time fails 401
    for bad_auth_time in (None, True, False, 0, -5, now + 600):
        claims: dict[str, object] = {
            "sub": managed_uid,
            "exp": now + 300,
            "token_use": "access",
        }
        if bad_auth_time is not None:
            claims["auth_time"] = bad_auth_time
        tok = _make_hs256_token(claims)
        with pytest.raises(AuthError):
            resolve_tenant_identity(_auth_hdr(tok), settings, now=now)

    # Secret rotation invalidates old managed token
    rotated_env = _strict_env()
    rotated_env["AUTH_JWT_SECRET"] = "b" * 64
    rotated_settings = load_settings_from_env(rotated_env)
    with pytest.raises(AuthError):
        resolve_tenant_identity(_auth_hdr(minted), rotated_settings, now=now)


# ── 2. WP-B2 Apple Sign-In & Outbox configuration invariants ───────────────────


def _generate_test_p256_pem(*, escape_newlines: bool = False) -> str:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("ascii")
    return pem.replace("\n", "\\n") if escape_newlines else pem


def test_apple_disabled_defaults_allow_clean_startup_without_credentials() -> None:
    s_strict = load_settings_from_env(_strict_env())
    assert s_strict.apple_auth_enabled is False
    assert s_strict.apple_issuer == "https://appleid.apple.com"
    assert s_strict.apple_allowed_audiences == ()
    assert s_strict.apple_allowed_origin == "https://appleid.apple.com"
    assert s_strict.apple_jwks_url == "https://appleid.apple.com/auth/keys"
    assert s_strict.apple_token_url == "https://appleid.apple.com/auth/token"
    assert s_strict.apple_revoke_url == "https://appleid.apple.com/auth/revoke"
    assert s_strict.apple_challenge_ttl_seconds == 300
    assert s_strict.apple_jwks_cache_ttl_seconds == 300
    assert s_strict.apple_http_timeout_seconds == 10
    assert s_strict.apple_http_max_inflight == 8
    assert s_strict.apple_revocation_poll_interval_seconds == 15
    assert s_strict.apple_revocation_lease_seconds == 60
    assert s_strict.apple_revocation_max_attempts == 8

    s_compat = load_settings_from_env(_compat_env())
    assert s_compat.apple_auth_enabled is False


@pytest.mark.parametrize(
    "bad_origin",
    [
        "http://appleid.apple.com",
        "https://appleid.apple.com/auth",
        "https://appleid.apple.com/?x=1",
        "https://appleid.apple.com/#frag",
        "https://user:pass@appleid.apple.com",
        "https://appleid.apple.com/",
    ],
)
@pytest.mark.parametrize("mode", ["strict", "legacy_compat"])
def test_apple_origin_validation_rejects_bad_origin_even_when_disabled(
    mode: str, bad_origin: str
) -> None:
    base = _strict_env() if mode == "strict" else _compat_env()
    base["APPLE_AUTH_ENABLED"] = "false"
    base["APPLE_ALLOWED_ORIGIN"] = bad_origin
    with pytest.raises(ConfigError):
        load_settings_from_env(base)


@pytest.mark.parametrize("url_key", ["APPLE_JWKS_URL", "APPLE_TOKEN_URL", "APPLE_REVOKE_URL"])
@pytest.mark.parametrize(
    "bad_url",
    [
        "http://appleid.apple.com/auth/keys",
        "https://evil.example.com/auth/keys",
        "https://appleid.apple.com:8443/auth/keys",
        "https://user@appleid.apple.com/auth/keys",
        "https://appleid.apple.com/auth/keys#frag",
    ],
)
@pytest.mark.parametrize("mode", ["strict", "legacy_compat"])
def test_apple_endpoint_urls_must_match_allowed_origin_even_when_disabled(
    mode: str, url_key: str, bad_url: str
) -> None:
    base = _strict_env() if mode == "strict" else _compat_env()
    base["APPLE_AUTH_ENABLED"] = "false"
    base[url_key] = bad_url
    with pytest.raises(ConfigError):
        load_settings_from_env(base)


@pytest.mark.parametrize("mode", ["strict", "legacy_compat"])
def test_apple_keyring_validated_and_jwt_reuse_rejected_even_when_disabled(mode: str) -> None:
    base = _strict_env() if mode == "strict" else _compat_env(AUTH_JWT_SECRET=VALID_SECRET)
    base["APPLE_AUTH_ENABLED"] = "false"

    # Reusing AUTH_JWT_SECRET inside APPLE_TOKEN_ENCRYPTION_KEYS fails closed
    env_reuse = dict(
        base,
        APPLE_TOKEN_ENCRYPTION_KEYS=f"k1:{VALID_SECRET}",
        APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID="k1",
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(env_reuse)

    # Active KID missing or absent from keyring fails closed
    env_missing_active = dict(
        base,
        APPLE_TOKEN_ENCRYPTION_KEYS="k1:apple-token-enc-secret-at-least-32-bytes!",
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(env_missing_active)

    env_unknown_active = dict(
        base,
        APPLE_TOKEN_ENCRYPTION_KEYS="k1:apple-token-enc-secret-at-least-32-bytes!",
        APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID="k2",
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(env_unknown_active)

    # Weak or short key fails closed
    env_short = dict(
        base,
        APPLE_TOKEN_ENCRYPTION_KEYS="k1:short-key",
        APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID="k1",
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(env_short)


def test_apple_enabled_requires_db_jwt_audiences_p256_and_keyring() -> None:
    pem = _generate_test_p256_pem(escape_newlines=True)
    enc_secret = "b64:" + base64.b64encode(b"A" * 32).decode("ascii")
    valid_enabled = _strict_env(
        DATABASE_URL="postgresql://kline:pw@127.0.0.1:5433/kline_trainer",
        APPLE_AUTH_ENABLED="true",
        APPLE_ALLOWED_AUDIENCES="com.kline.app,com.kline.web",
        APPLE_TEAM_ID="TEAM123456",
        APPLE_KEY_ID="KEY1234567",
        APPLE_PRIVATE_KEY_PEM=pem,
        APPLE_TOKEN_ENCRYPTION_KEYS=f"k1:{enc_secret},k2:{'hex:' + ('ab' * 32)}",
        APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID="k1",
    )
    settings = load_settings_from_env(valid_enabled)
    assert settings.apple_auth_enabled is True
    assert settings.apple_allowed_audiences == ("com.kline.app", "com.kline.web")
    assert set(settings.apple_token_encryption_keys) == {"k1", "k2"}

    # Missing each critical field fails closed
    for drop_key in (
        "DATABASE_URL",
        "AUTH_JWT_SECRET",
        "APPLE_ALLOWED_AUDIENCES",
        "APPLE_TEAM_ID",
        "APPLE_KEY_ID",
        "APPLE_PRIVATE_KEY_PEM",
        "APPLE_TOKEN_ENCRYPTION_KEYS",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID",
    ):
        broken = dict(valid_enabled)
        if drop_key == "AUTH_JWT_SECRET":
            broken = _compat_env(
                **{k: v for k, v in valid_enabled.items() if k not in {"AUTH_MODE", "AUTH_JWT_SECRET"}}
            )
        else:
            broken.pop(drop_key)
        with pytest.raises(ConfigError):
            load_settings_from_env(broken)

    # Too many audiences (> 8) rejected
    too_many_auds = dict(
        valid_enabled,
        APPLE_ALLOWED_AUDIENCES=",".join(f"com.app.a{i}" for i in range(9)),
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(too_many_auds)

    # Non-P256 / invalid PEM rejected
    bad_pem = dict(valid_enabled, APPLE_PRIVATE_KEY_PEM="not-a-pem")
    with pytest.raises(ConfigError):
        load_settings_from_env(bad_pem)

    # Out-of-bounds ints and unsafe lease < timeout + 2 rejected
    for key, val in [
        ("APPLE_CHALLENGE_TTL_SECONDS", "29"),
        ("APPLE_CHALLENGE_TTL_SECONDS", "901"),
        ("APPLE_JWKS_CACHE_TTL_SECONDS", "59"),
        ("APPLE_JWKS_CACHE_TTL_SECONDS", "3601"),
        ("APPLE_HTTP_TIMEOUT_SECONDS", "0"),
        ("APPLE_HTTP_TIMEOUT_SECONDS", "31"),
        ("APPLE_HTTP_MAX_INFLIGHT", "0"),
        ("APPLE_HTTP_MAX_INFLIGHT", "65"),
        ("APPLE_REVOCATION_POLL_INTERVAL_SECONDS", "0"),
        ("APPLE_REVOCATION_POLL_INTERVAL_SECONDS", "301"),
        ("APPLE_REVOCATION_LEASE_SECONDS", "14"),
        ("APPLE_REVOCATION_LEASE_SECONDS", "601"),
        ("APPLE_REVOCATION_MAX_ATTEMPTS", "0"),
        ("APPLE_REVOCATION_MAX_ATTEMPTS", "51"),
    ]:
        env_bad = dict(valid_enabled)
        env_bad[key] = val
        with pytest.raises(ConfigError):
            load_settings_from_env(env_bad)

    unsafe_lease = dict(
        valid_enabled,
        APPLE_HTTP_TIMEOUT_SECONDS="20",
        APPLE_REVOCATION_LEASE_SECONDS="21",
    )
    with pytest.raises(ConfigError):
        load_settings_from_env(unsafe_lease)


def test_no_static_jwks_env_var_exists() -> None:
    from pathlib import Path

    env_example = (Path(__file__).resolve().parents[1] / ".env.example").read_text(encoding="utf-8")
    assert "APPLE_STATIC_JWKS" not in env_example
    config_text = (Path(__file__).resolve().parents[1] / "app" / "config.py").read_text(encoding="utf-8")
    assert "APPLE_STATIC_JWKS" not in config_text


def test_load_apple_settings_from_env_least_privilege_for_scheduler() -> None:
    from app.config import load_apple_settings_from_env

    pem = _generate_test_p256_pem(escape_newlines=True)
    enc_secret = "b64:" + base64.b64encode(b"B" * 32).decode("ascii")
    worker_env = {
        "APPLE_AUTH_ENABLED": "true",
        "APPLE_ALLOWED_AUDIENCES": "com.kline.app",
        "APPLE_TEAM_ID": "TEAM123456",
        "APPLE_KEY_ID": "KEY1234567",
        "APPLE_PRIVATE_KEY_PEM": pem,
        "APPLE_TOKEN_ENCRYPTION_KEYS": f"k1:{enc_secret}",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID": "k1",
    }

    # Succeeds without AUTH_JWT_SECRET when DATABASE_URL is in env or passed as database_url=
    s_env_dsn = load_apple_settings_from_env(
        {**worker_env, "DATABASE_URL": "postgresql://kline:pw@127.0.0.1:5433/kline_trainer"}
    )
    assert s_env_dsn.apple_auth_enabled is True
    assert s_env_dsn.auth_jwt_secret is None
    assert s_env_dsn.database_url == "postgresql://kline:pw@127.0.0.1:5433/kline_trainer"

    s_kw_dsn = load_apple_settings_from_env(
        worker_env, database_url="postgresql://kline:pw@127.0.0.1:5433/kline_trainer"
    )
    assert s_kw_dsn.apple_auth_enabled is True
    assert s_kw_dsn.database_url == "postgresql://kline:pw@127.0.0.1:5433/kline_trainer"

    # Rejects missing DB when APPLE_AUTH_ENABLED=true
    with pytest.raises(ConfigError, match="DATABASE_URL"):
        load_apple_settings_from_env(worker_env)

    # Still rejects key reuse when AUTH_JWT_SECRET IS present
    with pytest.raises(ConfigError, match="AUTH_JWT_SECRET"):
        load_apple_settings_from_env(
            {
                **worker_env,
                "DATABASE_URL": "postgresql://kline:pw@127.0.0.1:5433/kline_trainer",
                "AUTH_JWT_SECRET": VALID_SECRET,
                "APPLE_TOKEN_ENCRYPTION_KEYS": f"k1:{VALID_SECRET}",
            }
        )
