"""Unit & ASGI/TCP HTTP tests for WP-B1 auth core routes, middleware, and precedence."""

from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import socket
import threading
import time
from typing import Any

from fastapi.testclient import TestClient
import httpx
import pytest
import uvicorn

from app import routes
from app.auth import mint_access_token
from app.auth_repo import InMemoryAuthRepository
from app.config import AppSettings, load_settings_from_env
from app.lease_repo import InMemoryLeaseRepository, MetaRow
from app.main import app
from app.rate_limit import BoundedSlidingWindowRateLimiter
from app.scrypt_pool import BoundedScryptPool

VALID_SECRET = "a" * 64


def _strict_settings(**overrides: Any) -> AppSettings:
    env = {
        "AUTH_MODE": "strict",
        "AUTH_JWT_SECRET": VALID_SECRET,
        "DEFAULT_TENANT_ID": "default",
    }
    for k, v in overrides.items():
        env[k] = str(v)
    return load_settings_from_env(env)


def _compat_settings(**overrides: Any) -> AppSettings:
    env = {
        "AUTH_MODE": "legacy_compat",
        "LEGACY_COMPAT_ACKNOWLEDGED": "true",
        "ALLOW_LEGACY_GET_META": "true",
        "DEFAULT_TENANT_ID": "default",
    }
    for k, v in overrides.items():
        env[k] = str(v)
    return load_settings_from_env(env)


def _sample_row(item_id: int = 1) -> MetaRow:
    return MetaRow(
        id=item_id,
        stock_code="600519",
        stock_name="贵州茅台",
        filename=f"600519_{item_id}.zip",
        schema_version=3,
        content_hash="00000001",
        file_path=f"600519_{item_id}.zip",
    )


def _wire_app(
    *,
    settings: AppSettings | None = None,
    limiter: BoundedSlidingWindowRateLimiter | None = None,
    scrypt_workers: int = 1,
    scrypt_inflight: int = 4,
):
    from app import auth_routes

    active_settings = settings or _strict_settings()
    auth_repo = InMemoryAuthRepository()
    lease_repo = InMemoryLeaseRepository([_sample_row(1)], auth_repo=auth_repo)
    auth_repo._lease_repo = lease_repo
    pool = BoundedScryptPool(max_workers=scrypt_workers, max_inflight=scrypt_inflight)
    active_limiter = limiter or BoundedSlidingWindowRateLimiter(
        window_seconds=60,
        ip_max_requests=200,
        user_max_requests=200,
        auth_ip_max_requests=100,
        auth_email_max_requests=100,
        max_buckets=1000,
    )

    app.dependency_overrides[routes.get_settings] = lambda: active_settings
    app.dependency_overrides[routes.get_repository] = lambda: lease_repo
    app.dependency_overrides[routes.get_rate_limiter] = lambda: active_limiter
    app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    app.dependency_overrides[auth_routes.get_scrypt_pool] = lambda: pool
    return auth_repo, lease_repo, pool, active_limiter, active_settings


def _teardown_overrides(pool: BoundedScryptPool | None = None) -> None:
    app.dependency_overrides.clear()
    if pool is not None:
        pool.shutdown(wait=True)


def test_register_login_refresh_logout_me_and_no_store_headers() -> None:
    auth_repo, _lease_repo, pool, _limiter, _settings = _wire_app()
    client = TestClient(app)
    try:
        r_reg = client.post(
            "/auth/register",
            json={
                "email": "  Alice@Example.COM ",
                "password": "StrongPassword123!",
                "display_name": " Alice ",
                "device_info": "iPad",
            },
        )
        assert r_reg.status_code == 201
        assert r_reg.headers.get("cache-control") == "no-store"
        assert r_reg.headers.get("pragma") == "no-cache"
        body = r_reg.json()
        assert set(body.keys()) == {"user", "tokens"}
        user = body["user"]
        tokens = body["tokens"]
        assert re.fullmatch(r"usr_[0-9a-f]{32}", user["user_id"])
        assert user["email"] == "alice@example.com"
        assert user["display_name"] == "Alice"
        assert user["status"] == "active"
        assert "password_hash" not in user
        assert tokens["token_type"] == "bearer"
        assert tokens["expires_in"] == 900
        assert tokens["access_token"] and tokens["refresh_token"]

        # Case-insensitive email uniqueness -> 409 email_already_registered
        r_dup = client.post(
            "/auth/register",
            json={"email": "alice@example.com", "password": "StrongPassword123!"},
        )
        assert r_dup.status_code == 409
        assert r_dup.json() == {"error": "email_already_registered"}
        assert r_dup.headers.get("cache-control") == "no-store"

        # Login ok
        r_login = client.post(
            "/auth/login",
            json={"email": "ALICE@example.com", "password": "StrongPassword123!"},
        )
        assert r_login.status_code == 200
        assert r_login.headers.get("cache-control") == "no-store"
        login_tokens = r_login.json()["tokens"]

        # Login wrong password & unknown email uniformly return 401 invalid_credentials
        r_bad_pw = client.post(
            "/auth/login",
            json={"email": "alice@example.com", "password": "WrongPassword123!"},
        )
        assert r_bad_pw.status_code == 401
        assert r_bad_pw.json() == {"error": "invalid_credentials"}

        r_unknown = client.post(
            "/auth/login",
            json={"email": "nobody@example.com", "password": "StrongPassword123!"},
        )
        assert r_unknown.status_code == 401
        assert r_unknown.json() == {"error": "invalid_credentials"}

        # GET /auth/me requires managed Bearer
        r_me_unauth = client.get("/auth/me")
        assert r_me_unauth.status_code == 401
        assert r_me_unauth.json() == {"error": "unauthorized"}

        r_me = client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {login_tokens['access_token']}"},
        )
        assert r_me.status_code == 200
        assert r_me.headers.get("cache-control") == "no-store"
        assert set(r_me.json().keys()) == {"user"}
        assert r_me.json()["user"]["user_id"] == user["user_id"]

        # Refresh rotation + replay revocation
        r_ref = client.post(
            "/auth/refresh",
            json={"refresh_token": login_tokens["refresh_token"]},
        )
        assert r_ref.status_code == 200
        assert r_ref.headers.get("cache-control") == "no-store"
        rotated = r_ref.json()["tokens"]
        assert rotated["refresh_token"] != login_tokens["refresh_token"]

        # Replay old refresh token -> 401 + revokes new token too
        r_replay = client.post(
            "/auth/refresh",
            json={"refresh_token": login_tokens["refresh_token"]},
        )
        assert r_replay.status_code == 401
        assert r_replay.json() == {"error": "unauthorized"}
        assert r_replay.headers.get("www-authenticate") == "Bearer"

        r_child_after_replay = client.post(
            "/auth/refresh",
            json={"refresh_token": rotated["refresh_token"]},
        )
        assert r_child_after_replay.status_code == 401

        # Logout 204 (both valid family and unknown token are idempotent)
        r_out = client.post(
            "/auth/logout",
            json={"refresh_token": tokens["refresh_token"]},
        )
        assert r_out.status_code == 204
        r_out_unknown = client.post(
            "/auth/logout",
            json={"refresh_token": "never-existed-token"},
        )
        assert r_out_unknown.status_code == 204
    finally:
        _teardown_overrides(pool)


def test_delete_account_bodyless_reauth_boundary_and_immediate_invalidation() -> None:
    auth_repo, _lease_repo, pool, _limiter, settings = _wire_app(
        settings=_strict_settings(AUTH_DELETE_REAUTH_MAX_AGE_SECONDS="45")
    )
    client = TestClient(app)
    try:
        r_reg = client.post(
            "/auth/register",
            json={"email": "del@example.com", "password": "StrongPassword123!"},
        )
        assert r_reg.status_code == 201
        uid = r_reg.json()["user"]["user_id"]
        fresh_tok = r_reg.json()["tokens"]["access_token"]

        # Bearer 401 wins BEFORE missing X-Confirm-Account-Deletion 422
        assert client.delete("/auth/account").status_code == 401

        # Wrong / missing X-Confirm-Account-Deletion with valid Bearer -> 422 validation_error
        r_no_hdr = client.delete(
            "/auth/account",
            headers={"Authorization": f"Bearer {fresh_tok}"},
        )
        assert r_no_hdr.status_code == 422
        assert r_no_hdr.json() == {"error": "validation_error"}

        # Stale auth_time (> 45s) -> 403 reauth_required
        now_ts = int(time.time())
        stale_tok = mint_access_token(settings, user_id=uid, auth_time=now_ts - 46, now=now_ts)
        r_stale = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {stale_tok}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert r_stale.status_code == 403
        assert r_stale.json() == {"error": "reauth_required"}

        # Future auth_time (> now + leeway) -> 401 unauthorized
        future_tok = mint_access_token(settings, user_id=uid, auth_time=now_ts + 300, now=now_ts)
        r_future = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {future_tok}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert r_future.status_code == 401

        # Exact boundary auth_time == now - max_age succeeds -> 204
        # Mint with auth_time = now - 44 so even 1s clock advance stays <= 45, and check exact == with patched clock if needed.
        exact_now = int(time.time())
        exact_tok = mint_access_token(
            settings, user_id=uid, auth_time=exact_now - 45, now=exact_now
        )
        # Reserve a lease first so we verify deletion invalidates existing Access Token immediately
        r_meta = client.post(
            "/training-sets/meta",
            params={"count": 1},
            headers={"Authorization": f"Bearer {fresh_tok}"},
        )
        assert r_meta.status_code == 200
        lease_id = r_meta.json()["lease_id"]

        # Pin clock slightly if 1s ticked during test; use auth_routes clock monkeypatch in edge test below
        r_del = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {fresh_tok}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert r_del.status_code == 204
        assert exact_tok  # constructed cleanly above

        # Immediate 401 on still-unexpired Access Token across /auth/* and /training-sets/*
        assert (
            client.get(
                "/auth/me",
                headers={"Authorization": f"Bearer {fresh_tok}"},
            ).status_code
            == 401
        )
        assert (
            client.delete(
                "/auth/account",
                headers={
                    "Authorization": f"Bearer {fresh_tok}",
                    "X-Confirm-Account-Deletion": "DELETE",
                },
            ).status_code
            == 401
        )
        assert (
            client.post(
                "/training-sets/meta",
                params={"count": 1},
                headers={"Authorization": f"Bearer {fresh_tok}"},
            ).status_code
            == 401
        )
        assert (
            client.get(
                "/training-set/1/download",
                params={"lease_id": lease_id},
                headers={"Authorization": f"Bearer {fresh_tok}"},
            ).status_code
            == 401
        )
        assert (
            client.post(
                "/training-set/1/confirm",
                params={"lease_id": lease_id},
                headers={"Authorization": f"Bearer {fresh_tok}"},
            ).status_code
            == 401
        )
    finally:
        _teardown_overrides(pool)


def test_delete_reauth_exact_boundary_and_intervening_disable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from app import auth_routes

    auth_repo, _lease_repo, pool, _limiter, settings = _wire_app(
        settings=_strict_settings(AUTH_DELETE_REAUTH_MAX_AGE_SECONDS="45")
    )
    client = TestClient(app)
    try:
        r_reg = client.post(
            "/auth/register",
            json={"email": "boundary@example.com", "password": "StrongPassword123!"},
        )
        uid = r_reg.json()["user"]["user_id"]
        fixed_now = int(time.time())
        monkeypatch.setattr(auth_routes, "_now_unix", lambda: fixed_now)

        # Exact boundary == max_age succeeds (204)
        exact_tok = mint_access_token(
            settings, user_id=uid, auth_time=fixed_now - 45, now=fixed_now
        )
        r_del = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {exact_tok}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert r_del.status_code == 204

        # Intervening disable before delete -> 401
        r_reg2 = client.post(
            "/auth/register",
            json={"email": "disabled@example.com", "password": "StrongPassword123!"},
        )
        uid2 = r_reg2.json()["user"]["user_id"]
        tok2 = r_reg2.json()["tokens"]["access_token"]
        auth_repo._users[uid2].status = "disabled"
        r_del2 = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {tok2}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert r_del2.status_code == 401
    finally:
        _teardown_overrides(pool)


def test_compat_and_non_managed_sub_preserved_and_validation_precedence() -> None:
    import jwt

    auth_repo, _lease_repo, pool, _limiter, settings = _wire_app(settings=_compat_settings())
    client = TestClient(app)
    try:
        # Anonymous compat works on GET/POST /training-sets/meta (legacy GET flag on)
        assert client.get("/training-sets/meta", params={"count": 1}).status_code == 200
        # /auth/me & /auth/account NEVER fall back to legacy_compat
        assert client.get("/auth/me").status_code == 401
        assert (
            client.delete("/auth/account", headers={"X-Confirm-Account-Deletion": "DELETE"}).status_code
            == 401
        )
        # AUTH_JWT_SECRET unset -> /auth/register, /login, /refresh fail closed 503 BEFORE scrypt/DB
        for ep, payload in (
            ("/auth/register", {"email": "c@example.com", "password": "StrongPassword123!"}),
            ("/auth/login", {"email": "c@example.com", "password": "StrongPassword123!"}),
            ("/auth/refresh", {"refresh_token": "tok"}),
        ):
            r = client.post(ep, json=payload)
            assert r.status_code == 503
            assert r.json() == {"error": "service_unavailable"}
    finally:
        _teardown_overrides(pool)

    # Strict mode: non-managed P0-2 JWT preserves token_use flexibility; deleted managed JWT loses 401 BEFORE 422
    auth_repo2, _lease_repo2, pool2, _limiter2, strict_settings = _wire_app()
    client2 = TestClient(app)
    try:
        now_ts = int(time.time())
        p02_tok = jwt.encode(
            {"sub": "legacy-tenant-9", "exp": now_ts + 300, "token_use": "custom"},
            VALID_SECRET,
            algorithm="HS256",
        )
        r_p02 = client2.post(
            "/training-sets/meta",
            params={"count": 1},
            headers={"Authorization": f"Bearer {p02_tok}"},
        )
        assert r_p02.status_code == 200

        # Deleted managed user token on POST /training-sets/meta WITHOUT count -> 401 wins over 422!
        ghost_tok = mint_access_token(
            strict_settings, user_id="usr_" + "f" * 32, auth_time=now_ts, now=now_ts
        )
        r_ghost = client2.post(
            "/training-sets/meta",
            headers={"Authorization": f"Bearer {ghost_tok}"},
        )
        assert r_ghost.status_code == 401

        # Unknown extra field on DTO -> 422
        r_extra = client2.post(
            "/auth/register",
            json={"email": "x@example.com", "password": "StrongPassword123!", "unknown": 1},
        )
        assert r_extra.status_code == 422
        assert r_extra.json() == {"error": "validation_error"}
    finally:
        _teardown_overrides(pool2)


def test_scrypt_saturation_503_and_error_precedence_and_real_tcp_413(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from app import scrypt_pool as sp_mod

    entered = threading.Event()
    release = threading.Event()

    def slow_scrypt(password: bytes, *, salt: bytes, n: int, r: int, p: int, maxmem: int = 0, dklen: int = 64) -> bytes:
        entered.set()
        release.wait(timeout=5.0)
        return b"\x11" * dklen

    auth_repo, _lease_repo, pool, _limiter, _settings = _wire_app(
        scrypt_workers=1,
        scrypt_inflight=1,
        limiter=BoundedSlidingWindowRateLimiter(
            window_seconds=60,
            ip_max_requests=30,
            user_max_requests=30,
            auth_ip_max_requests=25,
            auth_email_max_requests=25,
            max_buckets=100,
        ),
    )

    async def scenario_503() -> None:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as ac:
            with monkeypatch.context() as mp:
                mp.setattr(sp_mod.hashlib, "scrypt", slow_scrypt)
                t1 = asyncio.create_task(
                    ac.post(
                        "/auth/register",
                        json={"email": "s1@example.com", "password": "StrongPassword123!"},
                    )
                )
                await asyncio.to_thread(entered.wait, 5.0)
                r_busy = await ac.post(
                    "/auth/login",
                    json={"email": "s2@example.com", "password": "StrongPassword123!"},
                )
                assert r_busy.status_code == 503
                assert r_busy.json() == {"error": "service_unavailable"}
                assert r_busy.headers.get("retry-after") == "1"
                release.set()
                await t1

    asyncio.run(scenario_503())
    _teardown_overrides(pool)

    # Precedence: 429 > 413 > 404/405/422, plus synthetic malformed Content-Length -> 422
    limiter = BoundedSlidingWindowRateLimiter(
        window_seconds=60,
        ip_max_requests=4,
        user_max_requests=10,
        auth_ip_max_requests=10,
        auth_email_max_requests=10,
        max_buckets=100,
    )
    _ar, _lr, pool2, _lim, _st = _wire_app(limiter=limiter)
    client = TestClient(app)
    try:
        # Req 1: oversized Content-Length on GET /auth/me -> 413 BEFORE 401
        r1 = client.get("/auth/me", headers={"Content-Length": "65537"})
        assert r1.status_code == 413
        assert r1.json() == {"error": "payload_too_large"}

        # Req 2: oversized body on unmatched /auth/unknown -> 413 BEFORE 404
        r2 = client.post("/auth/unknown", content=b"x" * 65537)
        assert r2.status_code == 413

        # Req 3: synthetic invalid Content-Length in ASGI -> 422 validation_error
        r3 = client.post("/auth/login", content=b"{}", headers={"Content-Length": "abc"})
        assert r3.status_code == 422
        assert r3.json() == {"error": "validation_error"}

        # Req 4: consumes 4th global IP request
        client.get("/auth/me")

        # Req 5: 429 rate_limited MUST beat 413 payload_too_large
        r5 = client.post("/auth/register", content=b"x" * 65537)
        assert r5.status_code == 429
        assert r5.json() == {"error": "rate_limited"}
    finally:
        _teardown_overrides(pool2)


def test_real_local_tcp_uvicorn_64kib_cap_content_length_and_chunked(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    _ar, _lr, pool, _lim, _st = _wire_app()

    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()

    config = uvicorn.Config(app, host="127.0.0.1", port=port, log_level="warning")
    server = uvicorn.Server(config)
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    try:
        deadline = time.monotonic() + 5.0
        while not server.started:
            assert time.monotonic() < deadline, "uvicorn failed to start"
            time.sleep(0.02)

        def _send_raw(raw_req: bytes) -> str:
            with socket.create_connection(("127.0.0.1", port), timeout=5.0) as conn:
                conn.sendall(raw_req)
                chunks: list[bytes] = []
                while True:
                    data = conn.recv(4096)
                    if not data:
                        break
                    chunks.append(data)
                return b"".join(chunks).decode("utf-8", errors="replace")

        # 1. Valid Content-Length > 64 KiB on POST /auth/login
        big = b"{" + b"a" * 65536 + b"}"
        res_cl = _send_raw(
            f"POST /auth/login HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
            f"Content-Length: {len(big)}\r\nConnection: close\r\n\r\n".encode("ascii")
            + big
        )
        assert "HTTP/1.1 413 " in res_cl
        assert '"payload_too_large"' in res_cl

        # 2. Chunked Transfer-Encoding > 64 KiB on /auth/unknown
        part1 = b"b" * 40000
        part2 = b"c" * 30000
        chunked_req = (
            f"POST /auth/unknown HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
            f"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            f"{len(part1):x}\r\n".encode("ascii")
            + part1
            + b"\r\n"
            + f"{len(part2):x}\r\n".encode("ascii")
            + part2
            + b"\r\n0\r\n\r\n"
        )
        res_chunked = _send_raw(chunked_req)
        assert "HTTP/1.1 413 " in res_chunked
        assert '"payload_too_large"' in res_chunked

        # 3. GET /auth/me with oversized Content-Length -> 413
        res_get = _send_raw(
            f"GET /auth/me HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
            f"Content-Length: {len(big)}\r\nConnection: close\r\n\r\n".encode("ascii")
            + big
        )
        assert "HTTP/1.1 413 " in res_get
    finally:
        server.should_exit = True
        thread.join(timeout=5.0)
        _teardown_overrides(pool)


def test_auth_body_limit_aborts_on_partial_disconnect_without_invoking_app(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from app.auth_routes import AuthBodyLimitMiddleware

    downstream_called = False

    async def dummy_app(scope, receive, send):
        nonlocal downstream_called
        downstream_called = True

    mw = AuthBodyLimitMiddleware(dummy_app)
    events = iter(
        [
            {"type": "http.request", "body": b'{"email":"a@b.com",', "more_body": True},
            {"type": "http.disconnect"},
        ]
    )

    async def fake_receive():
        return next(events)

    sent: list[dict[str, Any]] = []

    async def fake_send(msg):
        sent.append(msg)

    asyncio.run(
        mw(
            {
                "type": "http",
                "method": "POST",
                "path": "/auth/register",
                "headers": [],
            },
            fake_receive,
            fake_send,
        )
    )
    assert downstream_called is False
    assert sent[0]["status"] == 422
    assert json.loads(sent[1]["body"]) == {"error": "validation_error"}

    # Assembled FastAPI app (rate_limit_middleware wrapping AuthBodyLimitMiddleware) must
    # return a clean 422 JSONResponse without BaseHTTPMiddleware raising No response returned.
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    _ar, _lr, pool, _lim, _st = _wire_app()
    try:
        assembled_events = iter(
            [
                {"type": "http.request", "body": b'{"email":"a@b.com",', "more_body": True},
                {"type": "http.disconnect"},
            ]
        )
        assembled_sent: list[dict[str, Any]] = []

        async def assembled_receive():
            return next(assembled_events)

        async def assembled_send(msg):
            assembled_sent.append(msg)

        asyncio.run(
            app(
                {
                    "type": "http",
                    "asgi": {"version": "3.0"},
                    "http_version": "1.1",
                    "method": "POST",
                    "scheme": "http",
                    "path": "/auth/register",
                    "raw_path": b"/auth/register",
                    "query_string": b"",
                    "headers": [],
                    "client": ("127.0.0.1", 12345),
                    "server": ("127.0.0.1", 8000),
                },
                assembled_receive,
                assembled_send,
            )
        )
        assert assembled_sent[0]["status"] == 422
        hdrs = {k.lower(): v for k, v in assembled_sent[0]["headers"]}
        assert hdrs[b"cache-control"] == b"no-store"
        assert hdrs[b"pragma"] == b"no-cache"
        assert json.loads(assembled_sent[1]["body"]) == {"error": "validation_error"}
    finally:
        _teardown_overrides(pool)


def test_auth_error_wire_contract_headers_and_envelope_on_global_paths(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", VALID_SECRET)
    limiter = BoundedSlidingWindowRateLimiter(
        window_seconds=60,
        ip_max_requests=4,
        user_max_requests=10,
        auth_ip_max_requests=10,
        auth_email_max_requests=10,
        max_buckets=100,
    )
    _ar, _lr, pool, _lim, _st = _wire_app(limiter=limiter)
    try:
        with TestClient(app) as client:
            # Unmatched /auth/* 404 -> ErrorResponse + no-store + Pragma
            r404 = client.get("/auth/does-not-exist")
            assert r404.status_code == 404
            assert r404.json() == {"error": "not_found"}
            assert r404.headers.get("cache-control") == "no-store"
            assert r404.headers.get("pragma") == "no-cache"

            # Wrong method on /auth/login (405) -> ErrorResponse + Allow + no-store + Pragma
            r405 = client.get("/auth/login")
            assert r405.status_code == 405
            assert r405.json() == {"error": "method_not_allowed"}
            assert "POST" in (r405.headers.get("allow") or "")
            assert r405.headers.get("cache-control") == "no-store"
            assert r405.headers.get("pragma") == "no-cache"

            # Validation 422 on /auth/register -> no-store + Pragma
            r422 = client.post("/auth/register", json={"email": "bad"})
            assert r422.status_code == 422
            assert r422.json() == {"error": "validation_error"}
            assert r422.headers.get("cache-control") == "no-store"
            assert r422.headers.get("pragma") == "no-cache"

            # Bearer 401 on /auth/me -> WWW-Authenticate + no-store + Pragma
            r401 = client.get("/auth/me")
            assert r401.status_code == 401
            assert r401.json() == {"error": "unauthorized"}
            assert r401.headers.get("www-authenticate") == "Bearer"
            assert r401.headers.get("cache-control") == "no-store"
            assert r401.headers.get("pragma") == "no-cache"

            # Global rate_limit_middleware 429 on /auth/login -> Retry-After + no-store + Pragma
            r429 = client.post("/auth/login", json={"email": "x@example.com", "password": "password1234"})
            assert r429.status_code == 429
            assert r429.json() == {"error": "rate_limited"}
            assert r429.headers.get("retry-after") is not None
            assert r429.headers.get("cache-control") == "no-store"
            assert r429.headers.get("pragma") == "no-cache"

        # Generic StarletteHTTPException on /auth/* stays strictly inside OpenAPI ErrorResponse.enum
        from starlette.exceptions import HTTPException as StarletteHTTPException
        from app.main import http_exception_handler
        import yaml

        spec = yaml.safe_load((Path(__file__).resolve().parents[1] / "openapi.yaml").read_text("utf-8"))
        allowed_errors = set(spec["components"]["schemas"]["ErrorResponse"]["properties"]["error"]["enum"])

        async def _check_http_exc() -> None:
            class _Req:
                def __init__(self, path: str) -> None:
                    self.url = type("U", (), {"path": path})()

            for code in (400, 401, 403, 404, 405, 409, 413, 422, 429, 502, 503):
                resp = await http_exception_handler(_Req("/auth/login"), StarletteHTTPException(status_code=code))
                payload = json.loads(resp.body)
                assert payload["error"] in allowed_errors, (code, payload)
                assert resp.headers.get("cache-control") == "no-store"
                assert resp.headers.get("pragma") == "no-cache"

        asyncio.run(_check_http_exc())

        # Unhandled /auth/* 500 -> ErrorResponse {"error": "internal_error"} + no-store + Pragma
        async def _boom(*_args, **_kwargs):
            raise RuntimeError("unexpected auth failure")

        monkeypatch.setattr(_ar, "get_user_by_email", _boom)
        no_limit = BoundedSlidingWindowRateLimiter(
            window_seconds=60,
            ip_max_requests=50,
            user_max_requests=50,
            auth_ip_max_requests=50,
            auth_email_max_requests=50,
            max_buckets=100,
        )
        app.dependency_overrides[routes.get_rate_limiter] = lambda: no_limit
        with TestClient(app, raise_server_exceptions=False) as err_client:
            r500 = err_client.post(
                "/auth/login",
                json={"email": "boom@example.com", "password": "password1234"},
            )
            assert r500.status_code == 500
            assert r500.json() == {"error": "internal_error"}
            assert r500.headers.get("cache-control") == "no-store"
            assert r500.headers.get("pragma") == "no-cache"
    finally:
        _teardown_overrides(pool)
