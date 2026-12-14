# backend/tests/test_rate_limit_and_probes.py
"""Spec §7.1-7.2 有界滑动窗口限流器（溢出桶/XFF CIDR/防驱逐）与 /health /healthz /readyz 探针测试。"""
from __future__ import annotations

import asyncio
import logging
import sys
import time
import types

import httpx
import jwt
import pytest
from fastapi.testclient import TestClient

import app.routes as routes
from app.config import AppSettings, ConfigError
from app.lease_repo import AsyncpgLeaseRepository, InMemoryLeaseRepository, MetaRow
from app.main import app
from app.rate_limit import (
    EXEMPT_PROBE_PATHS,
    MAX_XFF_HEADER_BYTES,
    MAX_XFF_HOPS,
    OVERFLOW_IP_KEY,
    OVERFLOW_USER_KEY,
    BoundedSlidingWindowRateLimiter,
)
from app.storage import LocalStorageProvider, S3CompatibleStorageProvider
from app.training_set_paths import verify_training_sets_root

VALID_SECRET = "test-jwt-secret-key-at-least-32-bytes-long!"


class _FakeClock:
    def __init__(self, start: float = 1000.0) -> None:
        self.now = start

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> float:
        self.now += seconds
        return self.now


def _make_token(sub: str, *, secret: str = VALID_SECRET) -> str:
    return jwt.encode({"sub": sub, "exp": int(time.time()) + 300}, secret, algorithm="HS256")


def _row(ts_id: int = 101) -> MetaRow:
    return MetaRow(
        id=ts_id,
        stock_code="600519",
        stock_name="贵州茅台",
        filename="600519_202001.zip",
        schema_version=3,
        content_hash="deadbeef",
        file_path="600519_202001.zip",
    )


def teardown_function() -> None:
    app.dependency_overrides.clear()


# ---- BoundedSlidingWindowRateLimiter 单元测试 ----


def test_rate_limiter_sliding_window_blocks_and_recovers_with_retry_after() -> None:
    clk = _FakeClock(100.0)
    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=2,
        user_max_requests=5,
        max_buckets=100,
        clock=clk,
    )

    assert limiter.check_ip(peer_ip="198.51.100.10").allowed is True
    clk.advance(10.0)
    assert limiter.check_ip(peer_ip="198.51.100.10").allowed is True

    # 第 3 次超限：最早时间戳为 100.0，当前 110.0 → 剩余 50s
    denied = limiter.check_ip(peer_ip="198.51.100.10")
    assert denied.allowed is False
    assert denied.retry_after == 50
    assert denied.dimension == "ip"

    # 推进到 t=160.0 (100.0 + 60.0)：最早请求滑出窗口，恢复放行 1 次
    clk.advance(50.0)
    assert limiter.check_ip(peer_ip="198.51.100.10").allowed is True
    assert limiter.check_ip(peer_ip="198.51.100.10").allowed is False


def test_rate_limiter_bucket_saturation_never_evicts_active_buckets_and_uses_overflow() -> None:
    clk = _FakeClock(500.0)
    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=2,
        user_max_requests=2,
        max_buckets=3,
        clock=clk,
    )

    # 填满 3 个活跃 IP 桶：ip1 用 1 次，ip2 用满 2 次，ip3 用 1 次
    assert limiter.check_ip(peer_ip="192.0.2.1").allowed is True
    assert limiter.check_ip(peer_ip="192.0.2.2").allowed is True
    assert limiter.check_ip(peer_ip="192.0.2.2").allowed is True
    assert limiter.check_ip(peer_ip="192.0.2.3").allowed is True

    # 洪泛 20 个新未知 IP：不得驱逐已有活跃桶，新键全部走 __overflow_ip__ 保守共享配额
    overflow_allowed = 0
    overflow_denied = 0
    for idx in range(1, 21):
        res = limiter.check_ip(peer_ip=f"198.51.100.{idx}")
        assert res.ip_key == OVERFLOW_IP_KEY
        if res.allowed:
            overflow_allowed += 1
        else:
            overflow_denied += 1

    assert overflow_allowed == 2
    assert overflow_denied == 18

    # 验证已有活跃桶未被驱逐/重置
    assert limiter.check_ip(peer_ip="192.0.2.2").allowed is False  # 仍超限
    assert limiter.check_ip(peer_ip="192.0.2.1").allowed is True   # 第 2 次通过
    assert limiter.check_ip(peer_ip="192.0.2.1").allowed is False  # 第 3 次拦截

    # 验证用户维度饱和也不驱逐活跃用户桶，新用户走 __overflow_user__
    assert limiter.check_user("user_a").allowed is True
    assert limiter.check_user("user_a").allowed is True
    assert limiter.check_user("user_b").allowed is True
    assert limiter.check_user("user_c").allowed is True  # max_buckets=3 第 3 个用户

    u_over_1 = limiter.check_user("user_d")
    u_over_2 = limiter.check_user("user_e")
    u_over_3 = limiter.check_user("user_f")
    assert u_over_1.allowed is True and u_over_1.user_key == OVERFLOW_USER_KEY
    assert u_over_2.allowed is True and u_over_2.user_key == OVERFLOW_USER_KEY
    assert u_over_3.allowed is False and u_over_3.user_key == OVERFLOW_USER_KEY
    assert limiter.check_user("user_a").allowed is False  # user_a 未被重置

    # 窗口过期后，新请求应先清理过期桶并重新获得独立槽位（不永久卡死在溢出桶）
    clk.advance(61.0)
    recovered = limiter.check_ip(peer_ip="203.0.113.77")
    assert recovered.allowed is True
    assert recovered.ip_key == "203.0.113.77"
    assert len(limiter._ip_buckets) <= 3


def test_rate_limiter_trusted_proxies_cidr_and_xff_guards(caplog) -> None:
    clk = _FakeClock(1000.0)
    # 1. 默认无 trusted_proxies：无条件忽略 X-Forwarded-For
    no_proxy_limiter = BoundedSlidingWindowRateLimiter(
        ip_max_requests=2,
        trusted_proxies=(),
        clock=clk,
    )
    assert no_proxy_limiter.resolve_client_ip("198.51.100.5", "203.0.113.1") == "198.51.100.5"
    assert no_proxy_limiter.resolve_client_ip("198.51.100.5", "203.0.113.2") == "198.51.100.5"

    # 2. 配置 trusted_proxies 后：未命中白名单的对端仍无条件忽略 XFF
    proxy_limiter = BoundedSlidingWindowRateLimiter(
        ip_max_requests=2,
        trusted_proxies=("172.28.0.0/24", "10.0.0.1"),
        clock=clk,
    )
    assert proxy_limiter.resolve_client_ip("198.51.100.5", "203.0.113.9") == "198.51.100.5"

    # 3. 命中 trusted_proxies 时：自右向左跳过可信代理 CIDR，取首个非可信源 IP
    assert (
        proxy_limiter.resolve_client_ip(
            "172.28.0.9", "198.51.100.1, 203.0.113.55, 10.0.0.1, 172.28.0.2"
        )
        == "203.0.113.55"
    )
    # 仅带单跳客户端 IP
    assert proxy_limiter.resolve_client_ip("10.0.0.1", "2001:0db8::1") == "2001:db8::1"

    # 4. 超长 (>2048B)、超跳数 (>32)、空值或畸形 IP 全部落入 malformed_xff:<peer_ip>
    oversized_xff = ",".join(["203.0.113.1"] * 200)
    assert len(oversized_xff.encode("utf-8")) > MAX_XFF_HEADER_BYTES
    too_many_hops_xff = ", ".join(f"192.0.2.{i}" for i in range(1, MAX_XFF_HOPS + 2))

    with caplog.at_level(logging.DEBUG):
        for bad_xff in (
            "",
            "   ",
            "not-an-ip",
            "203.0.113.9, bad-hop, 172.28.0.2",
            "203.0.113.9, ",
            "1.2.3.4:8080",
            oversized_xff,
            too_many_hops_xff,
        ):
            resolved = proxy_limiter.resolve_client_ip("172.28.0.5", bad_xff)
            assert resolved == "malformed_xff:172.28.0.5", f"failed for {bad_xff!r}"

    # 原始畸形 XFF 串不得出现在日志中
    assert "bad-hop" not in caplog.text
    assert "not-an-ip" not in caplog.text


# ---- HTTP 429、豁免路径与双维度限流测试 ----


def test_http_rate_limit_429_retry_after_spoof_ignored_and_probes_exempt(
    monkeypatch, tmp_path
) -> None:
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    normalized, identity = verify_training_sets_root(str(ts_dir))

    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("TRAINING_SETS_DIR", normalized)
    monkeypatch.setenv("RATE_LIMIT_ENABLED", "true")
    monkeypatch.setenv("RATE_LIMIT_WINDOW_SECONDS", "60")
    monkeypatch.setenv("RATE_LIMIT_IP_MAX_REQUESTS", "2")
    monkeypatch.setenv("RATE_LIMIT_USER_MAX_REQUESTS", "5")
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.delenv("RATE_LIMIT_TRUSTED_PROXIES", raising=False)

    app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository(rows=[_row()])
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity
    )

    tok = _make_token("user_rate_1")
    with TestClient(app) as client:
        r1 = client.post(
            "/training-sets/meta",
            params={"count": 1},
            headers={"Authorization": f"Bearer {tok}", "X-Forwarded-For": "198.51.100.1"},
        )
        r2 = client.post(
            "/training-sets/meta",
            params={"count": 1},
            # 不可信对端伪造不同 XFF 与 X-Real-IP，仍命中同一 IP 桶
            headers={
                "Authorization": f"Bearer {tok}",
                "X-Forwarded-For": "198.51.100.2",
                "X-Real-IP": "198.51.100.99",
            },
        )
        r3 = client.post(
            "/training-sets/meta",
            params={"count": 1},
            headers={"Authorization": f"Bearer {tok}", "X-Forwarded-For": "198.51.100.3"},
        )
        assert r1.status_code == 200
        assert r2.status_code == 200
        assert r3.status_code == 429
        assert r3.json() == {"error": "rate_limited"}
        assert int(r3.headers["retry-after"]) >= 1

        # 探针路径豁免限流（IP 已达 429，探针仍必须 200）
        for probe in EXEMPT_PROBE_PATHS:
            pr = client.get(probe)
            assert pr.status_code == 200, f"probe {probe} should be exempt from rate limit"


def test_http_user_dimension_rate_limit_isolates_tenants_behind_trusted_proxy() -> None:
    settings = AppSettings(
        auth_mode="strict",
        auth_jwt_secret=VALID_SECRET,
        rate_limit_enabled=True,
        rate_limit_ip_max_requests=50,
        rate_limit_user_max_requests=2,
        rate_limit_trusted_proxies=("172.28.0.0/24",),
    )
    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=50,
        user_max_requests=2,
        max_buckets=100,
        trusted_proxies=settings.rate_limit_trusted_proxies,
    )
    app.dependency_overrides[routes.get_settings] = lambda: settings
    app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
    app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository(
        rows=[_row(1), _row(2), _row(3)]
    )

    client = TestClient(app)
    tok_a = _make_token("tenant_a")
    tok_b = _make_token("tenant_b")

    h_a = {"Authorization": f"Bearer {tok_a}"}
    assert client.post("/training-sets/meta", params={"count": 1}, headers=h_a).status_code == 200
    assert client.post("/training-sets/meta", params={"count": 1}, headers=h_a).status_code == 200
    limited_a = client.post("/training-sets/meta", params={"count": 1}, headers=h_a)
    assert limited_a.status_code == 429
    assert limited_a.json() == {"error": "rate_limited"}
    assert int(limited_a.headers["retry-after"]) >= 1

    # 同 IP 下租户 B 拥有独立用户维度配额，不受租户 A 限流影响
    ok_b = client.post(
        "/training-sets/meta", params={"count": 1}, headers={"Authorization": f"Bearer {tok_b}"}
    )
    assert ok_b.status_code == 200


def test_http_duplicate_xff_headers_folded_right_to_left_for_trusted_proxy() -> None:
    """多条 X-Forwarded-For 头必须按 RFC 9110 §5.3 折叠，防止攻击者首条头旁路限流。"""
    settings = AppSettings(
        auth_mode="strict",
        auth_jwt_secret=VALID_SECRET,
        rate_limit_enabled=True,
        rate_limit_ip_max_requests=2,
        rate_limit_user_max_requests=50,
        rate_limit_trusted_proxies=("172.28.0.0/24",),
    )
    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=2,
        user_max_requests=50,
        max_buckets=100,
        trusted_proxies=settings.rate_limit_trusted_proxies,
    )
    app.dependency_overrides[routes.get_settings] = lambda: settings
    app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
    app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository(
        rows=[_row(1), _row(2), _row(3)]
    )

    tok = _make_token("xff_multi_user")

    async def _run() -> None:
        transport = httpx.ASGITransport(app=app, client=("172.28.0.5", 12345))
        async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as ac:
            r1 = await ac.post(
                "/training-sets/meta?count=1",
                headers=[
                    ("Authorization", f"Bearer {tok}"),
                    ("X-Forwarded-For", "198.51.100.1"),
                    ("X-Forwarded-For", "203.0.113.50"),
                ],
            )
            r2 = await ac.post(
                "/training-sets/meta?count=1",
                headers=[
                    ("Authorization", f"Bearer {tok}"),
                    ("X-Forwarded-For", "198.51.100.2"),
                    ("X-Forwarded-For", "203.0.113.50"),
                ],
            )
            # 攻击者变更首条 XFF 伪造源 IP，但可信代理追加的第二条头仍为 203.0.113.50 → 必须 429
            r3 = await ac.post(
                "/training-sets/meta?count=1",
                headers=[
                    ("Authorization", f"Bearer {tok}"),
                    ("X-Forwarded-For", "198.51.100.99"),
                    ("X-Forwarded-For", "203.0.113.50"),
                ],
            )
            # 另一真实客户端 IP 拥有独立桶 → 200
            r_other = await ac.post(
                "/training-sets/meta?count=1",
                headers=[
                    ("Authorization", f"Bearer {tok}"),
                    ("X-Forwarded-For", "198.51.100.99"),
                    ("X-Forwarded-For", "203.0.113.51"),
                ],
            )
            assert r1.status_code == 200
            assert r2.status_code == 200
            assert r3.status_code == 429
            assert r3.json() == {"error": "rate_limited"}
            assert r_other.status_code == 200

    asyncio.run(_run())


# ---- /health、/healthz、/readyz 探针测试 ----


def test_healthz_always_200_even_when_storage_unconfigured() -> None:
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(None)
    client = TestClient(app)
    r = client.get("/healthz")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_readyz_inmemory_local_ok_and_missing_root_503(tmp_path) -> None:
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    normalized, identity = verify_training_sets_root(str(ts_dir))

    app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository()
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity
    )
    client = TestClient(app)
    r_ok = client.get("/readyz")
    assert r_ok.status_code == 200
    assert r_ok.json() == {"status": "ok", "database": "inmemory", "storage": "local_ok"}

    # 目录被删除 → 503 not_ready
    ts_dir.rmdir()
    r_fail = client.get("/readyz")
    assert r_fail.status_code == 503
    assert r_fail.json()["status"] == "not_ready"
    assert r_fail.json()["database"] == "inmemory"
    assert r_fail.json()["storage"] == "local_root_unavailable"


def test_readyz_asyncpg_ok_schema_missing_error_and_bounded_2s_timeout(
    monkeypatch, tmp_path
) -> None:
    assert routes.READYZ_DB_TIMEOUT_SECONDS == 2.0

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    normalized, identity = verify_training_sets_root(str(ts_dir))
    app.dependency_overrides[routes.get_storage_provider] = lambda: LocalStorageProvider(
        normalized, expected_root_identity=identity
    )

    class _ConfigurablePool:
        def __init__(self, *, select_val=1, schema_ready=True, sleep_s=0.0, exc=None):
            self.select_val = select_val
            self.schema_ready = schema_ready
            self.sleep_s = sleep_s
            self.exc = exc

        class _Conn:
            def __init__(self, outer):
                self.outer = outer

            async def fetchval(self, q, *a):
                if self.outer.sleep_s:
                    await asyncio.sleep(self.outer.sleep_s)
                if self.outer.exc is not None:
                    raise self.outer.exc
                if "SELECT 1" in q:
                    return self.outer.select_val
                if "to_regclass" in q:
                    return self.outer.schema_ready
                return None

        class _Acq:
            def __init__(self, outer):
                self.outer = outer

            async def __aenter__(self):
                return _ConfigurablePool._Conn(self.outer)

            async def __aexit__(self, *a):
                return False

        def acquire(self):
            return _ConfigurablePool._Acq(self)

    client = TestClient(app)

    # 1. 健康 asyncpg + 0007 就绪 → 200
    app.dependency_overrides[routes.get_repository] = lambda: AsyncpgLeaseRepository(
        _ConfigurablePool()
    )
    r_ok = client.get("/readyz")
    assert r_ok.status_code == 200
    assert r_ok.json() == {"status": "ok", "database": "asyncpg_ok", "storage": "local_ok"}

    # 2. 缺失 0007 表 → 503 schema_not_ready
    app.dependency_overrides[routes.get_repository] = lambda: AsyncpgLeaseRepository(
        _ConfigurablePool(schema_ready=False)
    )
    r_schema = client.get("/readyz")
    assert r_schema.status_code == 503
    assert r_schema.json() == {
        "status": "not_ready",
        "database": "schema_not_ready",
        "storage": "local_ok",
    }

    # 3. 连接异常 → 503 db_unavailable
    app.dependency_overrides[routes.get_repository] = lambda: AsyncpgLeaseRepository(
        _ConfigurablePool(exc=OSError("pg unreachable"))
    )
    r_err = client.get("/readyz")
    assert r_err.status_code == 503
    assert r_err.json() == {
        "status": "not_ready",
        "database": "db_unavailable",
        "storage": "local_ok",
    }

    # 4. 超时边界（通过缩短 READYZ_DB_TIMEOUT_SECONDS 快速验证 asyncio.wait_for 截断返回 503）
    monkeypatch.setattr(routes, "READYZ_DB_TIMEOUT_SECONDS", 0.05)
    app.dependency_overrides[routes.get_repository] = lambda: AsyncpgLeaseRepository(
        _ConfigurablePool(sleep_s=0.3)
    )
    t0 = time.monotonic()
    r_timeout = client.get("/readyz")
    elapsed = time.monotonic() - t0
    assert elapsed < 0.25
    assert r_timeout.status_code == 503
    assert r_timeout.json() == {
        "status": "not_ready",
        "database": "db_timeout",
        "storage": "local_ok",
    }


def test_readyz_s3_reports_s3_configured_without_live_head_bucket() -> None:
    calls: list[str] = []

    class _NoCallS3Client:
        def __getattr__(self, name: str):
            def _boom(*args, **kwargs):
                calls.append(name)
                raise AssertionError(f"/readyz must NOT invoke remote S3 call {name}")

            return _boom

    provider = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="minioadmin",
        secret_access_key="minioadminsecret",
        client=_NoCallS3Client(),
    )
    app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository()
    app.dependency_overrides[routes.get_storage_provider] = lambda: provider

    client = TestClient(app)
    r = client.get("/readyz")
    assert r.status_code == 200
    assert r.json() == {"status": "ok", "database": "inmemory", "storage": "s3_configured"}
    assert calls == []


def test_main_lifespan_s3_with_dsn_does_not_require_training_sets_dir(monkeypatch) -> None:
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("S3_BUCKET", "kline-bucket")
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("S3_REGION", "us-east-1")
    monkeypatch.setenv("S3_ACCESS_KEY_ID", "minioadmin")
    monkeypatch.setenv("S3_SECRET_ACCESS_KEY", "minioadminsecret")
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)

    closed = {"pool": False}

    class _FakeConn:
        async def fetchval(self, q, *_a):
            if "SELECT 1" in q:
                return 1
            if "to_regclass" in q:
                return True
            return None

    class _FakePool:
        async def acquire(self):
            return _FakeConn()

        async def release(self, _conn):
            return None

        async def close(self):
            closed["pool"] = True

    fake_asyncpg = types.ModuleType("asyncpg")

    async def _create_pool(_dsn):
        return _FakePool()

    fake_asyncpg.create_pool = _create_pool  # type: ignore[attr-defined]
    monkeypatch.setitem(sys.modules, "asyncpg", fake_asyncpg)

    with TestClient(app) as client:
        r = client.get("/readyz")
        assert r.status_code == 200
        assert r.json() == {"status": "ok", "database": "asyncpg_ok", "storage": "s3_configured"}
    assert closed["pool"] is True


@pytest.mark.parametrize("blank_dsn", ["", "   ", "\t\n"])
def test_main_lifespan_fails_closed_on_present_blank_database_url(
    monkeypatch, tmp_path, blank_dsn: str
) -> None:
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    monkeypatch.setenv("DATABASE_URL", blank_dsn)

    with pytest.raises(ConfigError, match="DATABASE_URL"):
        with TestClient(app):
            pass


def test_auth_ip_and_auth_email_rate_limits_isolated_and_bounded() -> None:
    from app.rate_limit import BoundedSlidingWindowRateLimiter

    now = 1000.0
    limiter = BoundedSlidingWindowRateLimiter(
        window_seconds=60,
        ip_max_requests=10,
        user_max_requests=10,
        auth_ip_max_requests=2,
        auth_email_max_requests=2,
        max_buckets=2,
        clock=lambda: now,
    )

    # auth_ip limit triggers after 2 requests without draining general ip bucket
    assert limiter.check_auth_ip(peer_ip="1.2.3.4").allowed is True
    assert limiter.check_auth_ip(peer_ip="1.2.3.4").allowed is True
    dec_ip = limiter.check_auth_ip(peer_ip="1.2.3.4")
    assert dec_ip.allowed is False
    assert dec_ip.dimension == "auth_ip"
    assert dec_ip.retry_after >= 1

    # general check_ip for same IP is still unconsumed
    assert limiter.check_ip(peer_ip="1.2.3.4").allowed is True

    # auth_email buckets are keyed by (ip, email) and bounded to max_buckets=2
    assert limiter.check_auth_email(peer_ip="1.2.3.4", email="Alice@Example.com ").allowed is True
    assert limiter.check_auth_email(peer_ip="1.2.3.4", email="bob@example.com").allowed is True
    assert limiter.check_auth_email(peer_ip="1.2.3.4", email="carol@example.com").allowed is True
    assert len(limiter._auth_email_buckets) == 2

    # Re-hitting bob hits auth_email limit
    assert limiter.check_auth_email(peer_ip="1.2.3.4", email="bob@example.com").allowed is True
    dec_email = limiter.check_auth_email(peer_ip="1.2.3.4", email="bob@example.com")
    assert dec_email.allowed is False
    assert dec_email.dimension == "auth_email"
    assert dec_email.retry_after >= 1
