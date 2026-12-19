# backend/tests/test_api_routes_hardening.py
"""Spec §3.2, §4.1-4.4 公网路由硬化、租约防越权、S3 307/mode=json、422 统一结构与 iOS 兼容重放测试。"""
from __future__ import annotations

import base64
import hashlib
import logging
import re
import time
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

import boto3
import pytest
from botocore.config import Config
from fastapi.testclient import TestClient

import app.routes as routes
from app.config import AppSettings, ConfigError
from app.lease_repo import InMemoryLeaseRepository, MetaRow
from app.main import app
from app.storage import (
    LocalStorageProvider,
    S3CompatibleStorageProvider,
    StorageOperationalError,
)
from app.training_set_paths import verify_training_sets_root
from tests.test_auth_config_and_jwt import (
    OTHER_SECRET,
    VALID_SECRET,
    _b64url,
    _make_hs256_token,
)


def _row(
    ts_id: int = 101,
    *,
    file_path: str = "600519_202001.zip",
    content_hash: str = "deadbeef",
) -> MetaRow:
    return MetaRow(
        id=ts_id,
        stock_code="600519",
        stock_name="贵州茅台",
        filename=file_path,
        schema_version=3,
        content_hash=content_hash,
        file_path=file_path,
    )


def _make_zip(
    root: Path, filename: str = "600519_202001.zip", body: bytes = b"zip-payload"
) -> bytes:
    p = root / filename
    with zipfile.ZipFile(p, "w") as zf:
        zf.writestr("data.db", body)
    return p.read_bytes()


def _strict_settings(**overrides) -> AppSettings:
    defaults = dict(
        auth_mode="strict",
        auth_jwt_secret=VALID_SECRET,
        rate_limit_enabled=False,
    )
    defaults.update(overrides)
    return AppSettings(**defaults)


def _compat_settings(**overrides) -> AppSettings:
    defaults = dict(
        auth_mode="legacy_compat",
        legacy_compat_acknowledged=True,
        allow_legacy_get_meta=True,
        allow_legacy_leaseless_download=True,
        auth_jwt_secret=VALID_SECRET,
        rate_limit_enabled=False,
    )
    defaults.update(overrides)
    return AppSettings(**defaults)


def _token(sub: str = "user_alpha", *, exp_offset: int = 300, secret: str = VALID_SECRET) -> str:
    return _make_hs256_token({"sub": sub, "exp": int(time.time()) + exp_offset}, secret=secret)


def teardown_function() -> None:
    app.dependency_overrides.clear()


# ---- 1. POST /training-sets/meta 与条件化 GET /training-sets/meta ----


def test_post_meta_partial_200_and_multi_tenant_isolation() -> None:
    repo = InMemoryLeaseRepository(
        rows=[_row(101, file_path="a.zip"), _row(102, file_path="b.zip")]
    )
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    tok_a = _token("tenant_a")
    tok_b = _token("tenant_b")

    # partial-200: 请求 count=5 但仅有 2 条库存，仍返 200
    ra = client.post(
        "/training-sets/meta", params={"count": 5}, headers={"Authorization": f"Bearer {tok_a}"}
    )
    assert ra.status_code == 200
    body_a = ra.json()
    assert len(body_a["sets"]) == 2
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", body_a["expires_at"])

    # 同一公共题库对租户 B 仍可独立抽题 2 条
    rb = client.post(
        "/training-sets/meta", params={"count": 5}, headers={"Authorization": f"Bearer {tok_b}"}
    )
    assert rb.status_code == 200
    assert len(rb.json()["sets"]) == 2
    assert rb.json()["lease_id"] != body_a["lease_id"]

    # 租户 A 再次抽题无剩余未抽取题 → 200 空 sets
    ra2 = client.post(
        "/training-sets/meta", params={"count": 5}, headers={"Authorization": f"Bearer {tok_a}"}
    )
    assert ra2.status_code == 200
    assert ra2.json()["sets"] == []


def test_get_meta_strict_405_and_legacy_compat_deprecation_header() -> None:
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    # 1. strict 模式：GET /training-sets/meta 固定 405 + Allow: POST（即使未带 count 或未带 token）
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    tok = _token("user_a")
    for headers in ({}, {"Authorization": f"Bearer {tok}"}):
        r_strict = client.get("/training-sets/meta", params={"count": 1}, headers=headers)
        assert r_strict.status_code == 405
        assert r_strict.json() == {"error": "method_not_allowed"}
        assert r_strict.headers["allow"] == "POST"

    r_no_query = client.get("/training-sets/meta")
    assert r_no_query.status_code == 405
    assert r_no_query.json() == {"error": "method_not_allowed"}
    assert r_no_query.headers["allow"] == "POST"

    # 2. legacy_compat 但 ALLOW_LEGACY_GET_META=false：同样 405 + Allow: POST
    app.dependency_overrides[routes.get_settings] = lambda: _compat_settings(
        allow_legacy_get_meta=False
    )
    r_disabled = client.get("/training-sets/meta", params={"count": 1})
    assert r_disabled.status_code == 405
    assert r_disabled.json() == {"error": "method_not_allowed"}
    assert r_disabled.headers["allow"] == "POST"

    # 3. legacy_compat 且 ALLOW_LEGACY_GET_META=true：放行 200 并附 Deprecation: true
    app.dependency_overrides[routes.get_settings] = lambda: _compat_settings()
    r_compat = client.get("/training-sets/meta", params={"count": 1})
    assert r_compat.status_code == 200
    assert r_compat.headers.get("deprecation") == "true"
    assert len(r_compat.json()["sets"]) == 1

    # 4. Unicode 非 ASCII 数字（如上标 "²" / 全角外数字）不得触发 500 ValueError，统一返 422
    for unicode_count in ("\u00b2", "²", "\u0661"):
        r_uni = client.get("/training-sets/meta", params={"count": unicode_count})
        assert r_uni.status_code == 422
        assert r_uni.json() == {"error": "validation_error"}


# ---- 2. 路由级 401 + WWW-Authenticate 与 422 统一结构 ----


def test_route_401_includes_www_authenticate_and_rejects_bad_headers_even_in_compat(caplog) -> None:
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    # strict 下缺失 Authorization 头 → 401 + WWW-Authenticate: Bearer
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    for method, url in (
        ("POST", "/training-sets/meta?count=1"),
        ("POST", "/training-sets/meta"),
        ("GET", "/training-set/101/download?lease_id=6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d"),
        ("POST", "/training-set/101/confirm?lease_id=6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d"),
    ):
        r = client.request(method, url)
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized"}
        assert r.headers["www-authenticate"] == "Bearer"

    # legacy_compat 下携带空/错误/伪造/保留 sub 的 Authorization 头同样必返 401
    app.dependency_overrides[routes.get_settings] = lambda: _compat_settings()
    alg_none = (
        f"{_b64url({'alg': 'none', 'typ': 'JWT'})}."
        f"{_b64url({'sub': 'u1', 'exp': int(time.time()) + 300})}."
    )
    bad_tokens = [
        "",
        "Bearer ",
        "Basic dXNlcjpwYXNz",
        f"Bearer {_token('u1', secret=OTHER_SECRET)}",
        f"Bearer {_token('u1', exp_offset=-120)}",
        f"Bearer {_token('anonymous_default')}",
        f"Bearer {alg_none}",
    ]
    with caplog.at_level(logging.DEBUG):
        for auth_header in bad_tokens:
            r = client.post(
                "/training-sets/meta",
                params={"count": 1},
                headers={"Authorization": auth_header},
            )
            assert r.status_code == 401
            assert r.json() == {"error": "unauthorized"}
            assert r.headers["www-authenticate"] == "Bearer"

    assert VALID_SECRET not in caplog.text
    assert OTHER_SECRET not in caplog.text


def test_uniform_422_validation_error_shape_for_all_invalid_inputs() -> None:
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    headers = {"Authorization": f"Bearer {_token('user_v')}"}
    lid_sample = "6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d"
    invalid_requests = [
        ("POST", "/training-sets/meta"),
        ("POST", "/training-sets/meta?count=0"),
        ("POST", "/training-sets/meta?count=101"),
        ("POST", "/training-sets/meta?count=abc"),
        ("GET", f"/training-set/not-an-int/download?lease_id={lid_sample}"),
        ("GET", "/training-set/101/download"),  # strict 缺 lease_id
        ("GET", "/training-set/101/download?lease_id=bad-uuid"),
        ("GET", f"/training-set/101/download?lease_id={lid_sample}&mode=xml"),
        ("POST", "/training-set/101/confirm"),
        ("POST", "/training-set/101/confirm?lease_id=bad-uuid"),
    ]
    for method, url in invalid_requests:
        r = client.request(method, url, headers=headers)
        assert r.status_code == 422, f"{method} {url} -> {r.status_code} {r.text}"
        assert r.json() == {"error": "validation_error"}


# ---- 3. 跨租户防越权、post-confirm 409 与 Local/S3 mode=stream|json 契约 ----


def test_cross_tenant_lease_and_post_confirm_download_rejected_with_409(tmp_path) -> None:
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "600519_202001.zip")
    normalized, identity = verify_training_sets_root(str(ts_dir))

    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity, cache_policy="strict-v1"
    )
    client = TestClient(app)

    tok_a = _token("tenant_a")
    tok_b = _token("tenant_b")
    lease_a = client.post(
        "/training-sets/meta", params={"count": 1}, headers={"Authorization": f"Bearer {tok_a}"}
    ).json()["lease_id"]

    # 租户 B 持租户 A 的 lease_id 调用 download/confirm 均返 409 lease_expired
    r_b_dl = client.get(
        "/training-set/101/download",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_b}"},
    )
    assert r_b_dl.status_code == 409
    assert r_b_dl.json() == {"error": "lease_expired"}

    r_b_cf = client.post(
        "/training-set/101/confirm",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_b}"},
    )
    assert r_b_cf.status_code == 409
    assert r_b_cf.json() == {"error": "lease_expired"}

    # 租户 A 正常 stream 下载携带 MD5、SHA256、Cache-Policy
    r_a_dl = client.get(
        "/training-set/101/download",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_a}"},
    )
    assert r_a_dl.status_code == 200
    assert r_a_dl.content == zip_bytes
    expected_md5 = base64.b64encode(hashlib.md5(zip_bytes).digest()).decode("ascii")
    assert r_a_dl.headers["content-md5"] == expected_md5
    assert r_a_dl.headers["x-content-sha256"] == hashlib.sha256(zip_bytes).hexdigest()
    assert r_a_dl.headers["x-training-set-cache-policy"] == "strict-v1"

    # Local mode=json 返回完整校验描述符与 Cache-Control: no-store
    r_a_json = client.get(
        "/training-set/101/download",
        params={"lease_id": lease_a, "mode": "json"},
        headers={"Authorization": f"Bearer {tok_a}"},
    )
    assert r_a_json.status_code == 200
    assert r_a_json.headers["cache-control"] == "no-store"
    desc = r_a_json.json()
    assert desc["sha256"] == hashlib.sha256(zip_bytes).hexdigest()
    assert desc["cache_policy"] == "strict-v1"
    assert desc["content_hash"] == "deadbeef"

    # confirm 后租户 A 再次请求 download 固定返 409 lease_expired（禁止无限续签）
    assert client.post(
        "/training-set/101/confirm",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_a}"},
    ).status_code == 200

    r_post_confirm = client.get(
        "/training-set/101/download",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_a}"},
    )
    assert r_post_confirm.status_code == 409
    assert r_post_confirm.json() == {"error": "lease_expired"}

    # 未知 ID 返 404
    r_missing = client.get(
        "/training-set/999/download",
        params={"lease_id": lease_a},
        headers={"Authorization": f"Bearer {tok_a}"},
    )
    assert r_missing.status_code == 404
    assert r_missing.json() == {"error": "not_found"}


def test_s3_download_307_and_mode_json_headers_omitted_sha256_and_log_redaction(
    monkeypatch, tmp_path, caplog
) -> None:
    for var in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_PROFILE"):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv("AWS_SHARED_CREDENTIALS_FILE", str(tmp_path / "missing-creds"))

    raw_s3 = boto3.client(
        "s3",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        aws_access_key_id="AKIA_TEST_KEY",
        aws_secret_access_key="SUPER_SECRET_S3_VALUE",
        aws_session_token=None,
        config=Config(
            signature_version="s3v4",
            s3={"addressing_style": "path"},
            request_checksum_calculation="when_required",
            response_checksum_validation="when_required",
        ),
    )

    class _SpyS3:
        def __init__(self) -> None:
            self.calls: list[str] = []

        def generate_presigned_url(
            self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None
        ):
            self.calls.append(ClientMethod)
            return raw_s3.generate_presigned_url(
                ClientMethod, Params=Params, ExpiresIn=ExpiresIn, HttpMethod=HttpMethod
            )

        def __getattr__(self, name: str):
            raise AssertionError(f"Unexpected hot-path S3 call: {name}")

    spy_s3 = _SpyS3()
    s3_provider = S3CompatibleStorageProvider(
        bucket="kline-private",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="AKIA_TEST_KEY",
        secret_access_key="SUPER_SECRET_S3_VALUE",
        key_prefix="prod/v3/",
        presign_ttl_seconds=300,
        cache_policy="s3-v1",
        strict_mode=True,
        client=spy_s3,
    )

    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings(
        storage_backend="s3",
        s3_bucket="kline-private",
        s3_endpoint_url="https://s3.example.com",
        s3_region="us-east-1",
        s3_access_key_id="AKIA_TEST_KEY",
        s3_secret_access_key="SUPER_SECRET_S3_VALUE",
        scheduler_mode="reclaim_only",
    )
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: s3_provider
    client = TestClient(app)

    tok = _token("s3_user")
    lease_id = client.post(
        "/training-sets/meta", params={"count": 1}, headers={"Authorization": f"Bearer {tok}"}
    ).json()["lease_id"]

    with caplog.at_level(logging.INFO):
        with caplog.at_level(logging.DEBUG, logger="app"):
            # 1. mode=stream → 307 + Location + Cache-Control: no-store + Vary: Authorization
            r_redirect = client.get(
                "/training-set/101/download",
                params={"lease_id": lease_id},
                headers={"Authorization": f"Bearer {tok}"},
                follow_redirects=False,
            )
            assert r_redirect.status_code == 307
            assert r_redirect.headers["cache-control"] == "no-store"
            assert "authorization" in r_redirect.headers["vary"].lower()
            assert r_redirect.headers["x-training-set-cache-policy"] == "s3-v1"
            assert "x-content-sha256" not in {k.lower() for k in r_redirect.headers}
            loc = r_redirect.headers["location"]
            parsed = urlsplit(loc)
            assert parsed.path == "/kline-private/prod/v3/600519_202001.zip"
            qs = parse_qs(parsed.query)
            assert "X-Amz-Signature" in qs

            # 2. mode=json → 200 + Cache-Control: no-store，未提供 sha256 时干净省略该字段
            r_json = client.get(
                "/training-set/101/download",
                params={"lease_id": lease_id, "mode": "json"},
                headers={"Authorization": f"Bearer {tok}"},
            )
            assert r_json.status_code == 200
            assert r_json.headers["cache-control"] == "no-store"
            assert "authorization" in r_json.headers["vary"].lower()
            payload = r_json.json()
            expected_prefix = "https://s3.example.com/kline-private/prod/v3/600519_202001.zip"
            assert payload["download_url"].startswith(expected_prefix)
            assert 1 <= payload["expires_in"] <= 300
            assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", payload["expires_at"])
            assert payload["content_hash"] == "deadbeef"
            assert payload["cache_policy"] == "s3-v1"
            assert "sha256" not in payload

            # 3. confirm 转 sent 后，S3 下载同样返回 409 lease_expired（绝不重新签发预签名 URL）
            assert client.post(
                "/training-set/101/confirm",
                params={"lease_id": lease_id},
                headers={"Authorization": f"Bearer {tok}"},
            ).status_code == 200
            r_after = client.get(
                "/training-set/101/download",
                params={"lease_id": lease_id},
                headers={"Authorization": f"Bearer {tok}"},
                follow_redirects=False,
            )
            assert r_after.status_code == 409
            assert r_after.json() == {"error": "lease_expired"}

    assert spy_s3.calls == ["get_object", "get_object"]
    # 日志不得泄露 token、JWT secret、S3 密钥或签名 query
    forbidden_logs = (
        tok, VALID_SECRET, "AKIA_TEST_KEY", "SUPER_SECRET_S3_VALUE", "X-Amz-Signature"
    )
    for secret_str in forbidden_logs:
        assert secret_str not in caplog.text


def test_s3_operational_error_maps_to_503_without_leaking_url() -> None:
    class _FailingStorage:
        def resolve_download(self, *args, **kwargs):
            raise StorageOperationalError("S3 presign failed for key=x.zip: RuntimeError")

        def check_readiness(self):
            return True, "s3_configured"

    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: _FailingStorage()
    client = TestClient(app)

    tok = _token("user_s3_err")
    lease_id = client.post(
        "/training-sets/meta", params={"count": 1}, headers={"Authorization": f"Bearer {tok}"}
    ).json()["lease_id"]
    r = client.get(
        "/training-set/101/download",
        params={"lease_id": lease_id},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert r.status_code == 503
    assert r.json() == {"error": "internal_error"}


def test_s3_ttl_expired_in_storage_maps_to_409() -> None:
    # 模拟租约剩余不足 1 秒（刚处于边界）：repo 已放行但 compute_effective_presign_ttl 截断不足 1s → 409
    now = datetime.now(timezone.utc)
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    lid = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")
    import asyncio

    asyncio.run(
        repo.reserve_meta(
            1,
            lid,
            now + timedelta(milliseconds=400),
            now,
            user_id="ttl_user",
        )
    )
    provider = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
    )
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: provider
    client = TestClient(app)

    r = client.get(
        "/training-set/101/download",
        params={"lease_id": str(lid)},
        headers={"Authorization": f"Bearer {_token('ttl_user')}"},
        follow_redirects=False,
    )
    assert r.status_code == 409
    assert r.json() == {"error": "lease_expired"}


# ---- 4. DefaultAPIClient.swift HTTP 序列重放与 JWT 禁无 lease 下载 ----


def test_default_api_client_swift_http_sequence_replay_and_jwt_leaseless_rejected(tmp_path) -> None:
    """精确重放 ios/.../DefaultAPIClient.swift L48-140 的 HTTP 序列：
    1) GET /health
    2) GET /training-sets/meta?count=2 (无 Authorization)
    3) GET /training-set/{id}/download (无 lease_id, 无 Authorization)
    4) POST /training-set/{id}/confirm?lease_id=... (无 Authorization)
    同时验证在同一 legacy_compat 环境下，携带有效 JWT 的用户不允许省略 lease_id 下载。
    """
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "600519_202001.zip")
    normalized, identity = verify_training_sets_root(str(ts_dir))

    repo = InMemoryLeaseRepository(rows=[_row(101, file_path="600519_202001.zip")])
    app.dependency_overrides[routes.get_settings] = lambda: _compat_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity
    )
    client = TestClient(app)

    # Step 1: /health
    r_health = client.get("/health")
    assert r_health.status_code == 200
    assert r_health.json() == {"status": "ok", "repository": "inmemory"}

    # Step 2: GET /training-sets/meta?count=2 (无 Authorization)
    r_meta = client.get("/training-sets/meta", params={"count": 2})
    assert r_meta.status_code == 200
    assert r_meta.headers.get("deprecation") == "true"
    meta_body = r_meta.json()
    lease_id = meta_body["lease_id"]
    assert UUID(lease_id)
    assert len(meta_body["sets"]) == 1
    item_id = meta_body["sets"][0]["id"]

    # Step 3: GET /training-set/{id}/download (无 lease_id, 无 Authorization)
    r_dl = client.get(f"/training-set/{item_id}/download")
    assert r_dl.status_code == 200
    assert r_dl.content == zip_bytes
    expected_md5 = base64.b64encode(hashlib.md5(zip_bytes).digest()).decode("ascii")
    assert r_dl.headers["content-md5"] == expected_md5

    # Step 4: POST /training-set/{id}/confirm?lease_id=...
    r_cf = client.post(f"/training-set/{item_id}/confirm", params={"lease_id": lease_id})
    assert r_cf.status_code == 200
    assert r_cf.json() == {"ok": True}

    # 同一 legacy_compat 配置下，持 JWT 用户调用无 lease_id /download 必须被拒绝
    jwt_tok = _token("jwt_user_in_compat")
    jwt_lease = client.post(
        "/training-sets/meta",
        params={"count": 1},
        headers={"Authorization": f"Bearer {jwt_tok}"},
    ).json()["lease_id"]

    r_jwt_leaseless = client.get(
        f"/training-set/{item_id}/download",
        headers={"Authorization": f"Bearer {jwt_tok}"},
    )
    assert r_jwt_leaseless.status_code == 422
    assert r_jwt_leaseless.json() == {"error": "validation_error"}

    # 持 lease_id 则正常放行
    r_jwt_leased = client.get(
        f"/training-set/{item_id}/download",
        params={"lease_id": jwt_lease},
        headers={"Authorization": f"Bearer {jwt_tok}"},
    )
    assert r_jwt_leased.status_code == 200
    assert r_jwt_leased.content == zip_bytes


def test_main_lifespan_fails_closed_on_invalid_startup_config(monkeypatch) -> None:
    monkeypatch.delenv("AUTH_MODE", raising=False)
    monkeypatch.delenv("AUTH_JWT_SECRET", raising=False)
    monkeypatch.delenv("LEGACY_COMPAT_ACKNOWLEDGED", raising=False)
    with pytest.raises(ConfigError):
        with TestClient(app):
            pass


def test_duplicate_authorization_headers_rejected_401_in_strict_and_compat() -> None:
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    tok_a = _token("tenant_a")
    tok_b = _token("tenant_b")
    lid = "6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d"

    for settings in (_strict_settings(), _compat_settings()):
        app.dependency_overrides[routes.get_settings] = lambda s=settings: s
        for dup_headers in (
            [("Authorization", f"Bearer {tok_a}"), ("Authorization", f"Bearer {tok_b}")],
            [("Authorization", f"Bearer {tok_a}"), ("authorization", "Bearer invalid")],
        ):
            for method, url in (
                ("POST", "/training-sets/meta?count=1"),
                ("GET", f"/training-set/101/download?lease_id={lid}"),
                ("POST", f"/training-set/101/confirm?lease_id={lid}"),
            ):
                r = client.request(method, url, headers=dup_headers)
                assert r.status_code == 401
                assert r.json() == {"error": "unauthorized"}
                assert r.headers["www-authenticate"] == "Bearer"

        if settings.auth_mode == "legacy_compat":
            r_get_meta = client.get(
                "/training-sets/meta",
                params={"count": 1},
                headers=[("Authorization", f"Bearer {tok_a}"), ("Authorization", f"Bearer {tok_b}")],
            )
            assert r_get_meta.status_code == 401
            assert r_get_meta.json() == {"error": "unauthorized"}
            assert r_get_meta.headers["www-authenticate"] == "Bearer"


def test_malformed_numeric_date_exp_returns_401_on_route() -> None:
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    client = TestClient(app)

    for bad_exp in ("not-a-number", None, [123], True):
        payload: dict[str, object] = {"sub": "user_bad_exp"}
        if bad_exp is not None:
            payload["exp"] = bad_exp
        tok = _make_hs256_token(payload)
        r = client.post(
            "/training-sets/meta",
            params={"count": 1},
            headers={"Authorization": f"Bearer {tok}"},
        )
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized"}
        assert r.headers["www-authenticate"] == "Bearer"


def test_download_clock_advance_across_authorize_download_clamps_ttl_and_expires(
    monkeypatch, tmp_path
) -> None:
    import asyncio

    base_now = datetime(2026, 12, 13, 3, 0, 0, tzinfo=timezone.utc)
    lid = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")
    repo = InMemoryLeaseRepository(rows=[_row(101)])
    asyncio.run(
        repo.reserve_meta(
            1,
            lid,
            base_now + timedelta(seconds=120),
            base_now,
            user_id="drift_user",
        )
    )

    recorded_nows: list[datetime] = []

    class _FakePresignClient:
        def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
            del ClientMethod, Params, HttpMethod
            return (
                "https://s3.example.com/b/600519_202001.zip"
                f"?X-Amz-Date={base_now.strftime('%Y%m%dT%H%M%SZ')}&X-Amz-Expires={ExpiresIn}"
            )

    class _SpyProvider(S3CompatibleStorageProvider):
        def resolve_download(self, file_path, *, content_hash, lease_expires_at, now):
            recorded_nows.append(now)
            return super().resolve_download(
                file_path,
                content_hash=content_hash,
                lease_expires_at=lease_expires_at,
                now=now,
            )

    s3_provider = _SpyProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=300,
        client=_FakePresignClient(),
    )

    # 1. 时钟在 authorize_download 之后前进 45s：传入 resolve_download 的 now 必须是 sign_now（+45s），且 TTL 被缩窄为 75s
    ticks = iter([base_now, base_now + timedelta(seconds=45)])
    monkeypatch.setattr(routes, "_utc_now", lambda: next(ticks))
    app.dependency_overrides[routes.get_settings] = lambda: _strict_settings()
    app.dependency_overrides[routes.get_repository] = lambda: repo
    app.dependency_overrides[routes.get_storage_provider] = lambda: s3_provider
    client = TestClient(app)

    r_ok = client.get(
        "/training-set/101/download",
        params={"lease_id": str(lid), "mode": "json"},
        headers={"Authorization": f"Bearer {_token('drift_user')}"},
    )
    assert r_ok.status_code == 200
    assert recorded_nows == [base_now + timedelta(seconds=45)]
    assert r_ok.json()["expires_in"] == 75

    # 2. 时钟在 authorize_download 之后跨越租约过期（>=120s）：S3 返回 409 lease_expired
    expired_ticks = iter([base_now, base_now + timedelta(seconds=121)])
    monkeypatch.setattr(routes, "_utc_now", lambda: next(expired_ticks))
    r_s3_exp = client.get(
        "/training-set/101/download",
        params={"lease_id": str(lid)},
        headers={"Authorization": f"Bearer {_token('drift_user')}"},
        follow_redirects=False,
    )
    assert r_s3_exp.status_code == 409
    assert r_s3_exp.json() == {"error": "lease_expired"}

    # 3. LocalStorageProvider 同样必须在 sign_now 已过期时 fail-closed 返回 409 lease_expired
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    _make_zip(ts_dir, "600519_202001.zip")
    normalized, identity = verify_training_sets_root(str(ts_dir))
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity
    )
    local_ticks = iter([base_now, base_now + timedelta(seconds=121)])
    monkeypatch.setattr(routes, "_utc_now", lambda: next(local_ticks))
    r_local_exp = client.get(
        "/training-set/101/download",
        params={"lease_id": str(lid)},
        headers={"Authorization": f"Bearer {_token('drift_user')}"},
    )
    assert r_local_exp.status_code == 409
    assert r_local_exp.json() == {"error": "lease_expired"}



def test_readyz_requires_all_three_tables_user_training_sets_users_refresh_tokens(tmp_path) -> None:
    from app.lease_repo import AsyncpgLeaseRepository
    from app.storage import LocalStorageProvider

    seen_queries: list[str] = []

    class _PartialSchemaConn:
        async def fetchval(self, sql: str):
            seen_queries.append(sql)
            if "SELECT 1" in sql:
                return 1
            return False

    class _Acq:
        async def __aenter__(self):
            return _PartialSchemaConn()

        async def __aexit__(self, *a):
            return False

    class _Pool:
        def acquire(self):
            return _Acq()

    ts_dir = tmp_path / "ts"
    ts_dir.mkdir()
    app.dependency_overrides[routes.get_repository] = lambda: AsyncpgLeaseRepository(pool=_Pool())
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(str(ts_dir))
    client = TestClient(app)
    try:
        r = client.get("/readyz")
        assert r.status_code == 503
        assert r.json()["database"] == "schema_not_ready"
        joined = "\n".join(seen_queries)
        assert "public.user_training_sets" in joined
        assert "public.users" in joined
        assert "public.refresh_tokens" in joined
    finally:
        app.dependency_overrides.clear()


@pytest.mark.parametrize(
    "missing_table",
    ["user_identities", "apple_auth_challenges", "apple_revocation_outbox"],
)
def test_main_lifespan_fails_closed_when_0009_tables_missing(monkeypatch, missing_table) -> None:
    import sys
    import types

    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("S3_BUCKET", "b")
    monkeypatch.setenv("S3_REGION", "us-east-1")
    monkeypatch.setenv("S3_ACCESS_KEY_ID", "ak")
    monkeypatch.setenv("S3_SECRET_ACCESS_KEY", "sk")
    monkeypatch.setenv("DATABASE_URL", "postgresql://u:p@127.0.0.1:5432/kline_test")
    monkeypatch.setenv("APPLE_AUTH_ENABLED", "false")

    closed = {"pool": False}
    seen_queries: list[str] = []

    class _FakeConn:
        async def fetchval(self, sql: str):
            seen_queries.append(sql)
            return missing_table not in sql

    class _FakePool:
        async def acquire(self):
            return _FakeConn()

        async def release(self, conn):
            return None

        async def close(self):
            closed["pool"] = True

    fake_asyncpg = types.ModuleType("asyncpg")

    async def _create_pool(dsn):
        return _FakePool()

    fake_asyncpg.create_pool = _create_pool
    monkeypatch.setitem(sys.modules, "asyncpg", fake_asyncpg)

    with pytest.raises(RuntimeError, match="0009"):
        with TestClient(app):
            pass

    assert closed["pool"] is True
    joined = "\n".join(seen_queries)
    for tbl in (
        "public.user_training_sets",
        "public.users",
        "public.refresh_tokens",
        "public.user_identities",
        "public.apple_auth_challenges",
        "public.apple_revocation_outbox",
    ):
        assert tbl in joined


def test_main_lifespan_wires_and_clears_apple_auth_service(monkeypatch) -> None:
    import sys
    import types

    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    import app.auth_routes as auth_routes

    priv = ec.generate_private_key(ec.SECP256R1())
    pem = priv.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode("ascii")

    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("S3_BUCKET", "b")
    monkeypatch.setenv("S3_REGION", "us-east-1")
    monkeypatch.setenv("S3_ACCESS_KEY_ID", "ak")
    monkeypatch.setenv("S3_SECRET_ACCESS_KEY", "sk")
    monkeypatch.setenv("DATABASE_URL", "postgresql://u:p@127.0.0.1:5432/kline_test")
    monkeypatch.setenv("APPLE_AUTH_ENABLED", "true")
    monkeypatch.setenv("APPLE_ALLOWED_AUDIENCES", "com.kline.app")
    monkeypatch.setenv("APPLE_TEAM_ID", "TEAM123456")
    monkeypatch.setenv("APPLE_KEY_ID", "KEY1234567")
    monkeypatch.setenv("APPLE_PRIVATE_KEY_PEM", pem)
    monkeypatch.setenv("APPLE_TOKEN_ENCRYPTION_KEYS", "k1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
    monkeypatch.setenv("APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID", "k1")

    closed = {"pool": False}

    class _FakeConn:
        async def fetchval(self, sql: str):
            return True

    class _FakePool:
        async def acquire(self):
            return _FakeConn()

        async def release(self, conn):
            return None

        async def close(self):
            closed["pool"] = True

    fake_asyncpg = types.ModuleType("asyncpg")

    async def _create_pool(dsn):
        return _FakePool()

    fake_asyncpg.create_pool = _create_pool
    monkeypatch.setitem(sys.modules, "asyncpg", fake_asyncpg)

    with TestClient(app):
        svc = auth_routes.get_apple_auth_service()
        assert svc is not None
        assert svc.allowed_audiences == ("com.kline.app",)

    assert auth_routes.get_apple_auth_service() is None
    assert closed["pool"] is True


def test_fastapi_app_version_matches_openapi_spec() -> None:
    assert app.version == "1.10"
