"""Live PostgreSQL 15.12 concurrency & durability integration suite for WP-B2 Apple auth & outbox.

Intentionally named without `test_*.py` prefix so unit CI without live PG does not
collect it; executed explicitly in isolated PostgreSQL 15.12 verification.
"""

from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import re
import signal
import ssl
import subprocess
import sys
import threading
import time
from typing import Any, Callable, Optional
from urllib.parse import parse_qs, urlparse
from uuid import UUID, uuid4

import asyncpg
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import NameOID
import httpx
import jwt

from app import auth_routes, routes
from app.apple_auth import AppleAuthService
from app.apple_outbox import deliver_outbox_items
from app.auth_repo import AsyncpgAuthRepository
from app.config import load_settings_from_env
from app.lease_repo import AsyncpgLeaseRepository
from app.main import app
from app.rate_limit import BoundedSlidingWindowRateLimiter
from app.scrypt_pool import BoundedScryptPool

_SAFE_TEST_DB_RE = re.compile(r"\A(?:kt_auth_int(?:_[a-z0-9_]+)?|test_wp_b[12]_[a-z0-9_]+)\Z")
_JWT_SECRET = "pg-test-jwt-secret-key-at-least-32-bytes!!"
_ENC_KEY_B64 = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="


def _b64url_uint(val: int) -> str:
    import base64

    length = max(1, (val.bit_length() + 7) // 8)
    return base64.urlsafe_b64encode(val.to_bytes(length, "big")).rstrip(b"=").decode("ascii")


def _db_url() -> str:
    url = os.environ.get("AUTH_TEST_DATABASE_URL", "").strip()
    if not url:
        raise RuntimeError(
            "AUTH_TEST_DATABASE_URL must be explicitly set to a dedicated disposable test database "
            "(DATABASE_URL fallback is prohibited)."
        )
    db_name = urlparse(url).path.lstrip("/")
    if not _SAFE_TEST_DB_RE.fullmatch(db_name):
        raise RuntimeError(
            f"Refusing to run destructive Apple PG integration suite against non-test database {db_name!r}"
        )
    return url


async def _reset_all(pool: asyncpg.Pool) -> None:
    async with pool.acquire() as conn:
        info = await conn.fetchrow(
            "SELECT current_database() AS db_name, to_regclass('public.pilot_meta') AS pilot_meta"
        )
        db_name = info["db_name"] if info is not None else ""
        if not _SAFE_TEST_DB_RE.fullmatch(db_name) or (info is not None and info["pilot_meta"] is not None):
            raise RuntimeError(
                f"Refusing TRUNCATE CASCADE on unsafe/non-disposable database db={db_name!r}"
            )
        await conn.execute(
            """
            TRUNCATE
                public.apple_revocation_outbox,
                public.apple_auth_challenges,
                public.user_identities,
                public.refresh_tokens,
                public.user_training_sets,
                public.users,
                public.training_sets
            RESTART IDENTITY CASCADE
            """
        )


def _generate_self_signed_tls(tmp_path: Path) -> tuple[str, str, ssl.SSLContext]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    now = datetime.now(timezone.utc)
    subject = issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(minutes=5))
        .not_valid_after(now + timedelta(days=2))
        .add_extension(
            x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]),
            critical=False,
        )
        .sign(key, hashes.SHA256())
    )
    cert_path = tmp_path / "pg-apple-ca.crt"
    key_path = tmp_path / "pg-apple-srv.key"
    cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    client_ctx = ssl.create_default_context(cafile=str(cert_path))
    return str(cert_path), str(key_path), client_ctx


class _PgMockAppleHttpsServer:
    def __init__(self, tmp_path: Path) -> None:
        self.rsa_priv = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        self.rsa_kid = "pg-apple-rsa-1"
        pub_numbers = self.rsa_priv.public_key().public_numbers()
        self.jwks_payload: dict[str, Any] = {
            "keys": [
                {
                    "kty": "RSA",
                    "kid": self.rsa_kid,
                    "use": "sig",
                    "alg": "RS256",
                    "n": _b64url_uint(pub_numbers.n),
                    "e": _b64url_uint(pub_numbers.e),
                }
            ]
        }
        self.ec_priv = ec.generate_private_key(ec.SECP256R1())
        self.ec_pem = self.ec_priv.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        ).decode("ascii")
        self.token_handler: Optional[Callable[[dict[str, str]], tuple[int, dict[str, Any]]]] = None
        self.revoke_handler: Optional[Callable[[dict[str, str]], tuple[int, dict[str, Any]]]] = None
        self.token_calls: list[dict[str, str]] = []
        self.revoke_calls: list[dict[str, str]] = []
        self._lock = threading.Lock()

        cert_path, key_path, client_ctx = _generate_self_signed_tls(tmp_path)
        self.cert_path = cert_path
        self.client_ssl_context = client_ctx
        outer = self

        class _Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def _read_form(self) -> dict[str, str]:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length).decode("utf-8")
                parsed = parse_qs(raw, keep_blank_values=True)
                return {k: v[0] for k, v in parsed.items()}

            def _send_json(self, status: int, body: dict[str, Any]) -> None:
                raw = json.dumps(body).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def do_GET(self) -> None:
                if self.path == "/auth/keys":
                    self._send_json(200, outer.jwks_payload)
                    return
                self._send_json(404, {"error": "not_found"})

            def do_POST(self) -> None:
                form = self._read_form()
                if self.path == "/auth/token":
                    with outer._lock:
                        outer.token_calls.append(form)
                    if outer.token_handler is not None:
                        status, body = outer.token_handler(form)
                        self._send_json(status, body)
                        return
                    self._send_json(400, {"error": "invalid_grant"})
                    return
                if self.path == "/auth/revoke":
                    with outer._lock:
                        outer.revoke_calls.append(form)
                    if outer.revoke_handler is not None:
                        status, body = outer.revoke_handler(form)
                        if status in (200, 202, 204):
                            self.send_response(status)
                            if status != 204:
                                self.send_header("Content-Length", "0")
                            self.end_headers()
                            return
                        self._send_json(status, body)
                        return
                    self.send_response(200)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                self._send_json(404, {"error": "not_found"})

        server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        srv_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        srv_ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)
        server.socket = srv_ctx.wrap_socket(server.socket, server_side=True)
        self._server = server
        self.origin = f"https://127.0.0.1:{server.server_address[1]}"
        self._thread = threading.Thread(target=server.serve_forever, daemon=True)
        self._thread.start()

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)

    def sign_id_token(
        self,
        *,
        sub: str,
        aud: str = "com.kline.app",
        nonce: Optional[str] = None,
        email: Optional[str] = None,
    ) -> str:
        now = int(time.time())
        claims: dict[str, Any] = {
            "iss": "https://appleid.apple.com",
            "sub": sub,
            "aud": aud,
            "iat": now - 5,
            "exp": now + 300,
        }
        if nonce is not None:
            claims["nonce"] = nonce
        if email is not None:
            claims["email"] = email
        return jwt.encode(
            claims,
            self.rsa_priv,
            algorithm="RS256",
            headers={"kid": self.rsa_kid},
        )


def _wire_pg_apple_app(
    pool: asyncpg.Pool,
    mock_srv: _PgMockAppleHttpsServer,
    *,
    max_attempts: int = 8,
    lease_seconds: int = 30,
) -> tuple[AsyncpgAuthRepository, AppleAuthService, BoundedScryptPool, dict[str, str]]:
    env = {
        "AUTH_MODE": "strict",
        "AUTH_JWT_SECRET": _JWT_SECRET,
        "DEFAULT_TENANT_ID": "default",
        "DATABASE_URL": _db_url(),
        "STORAGE_BACKEND": "local",
        "TRAINING_SETS_DIR": "/tmp",
        "AUTH_SCRYPT_MAX_WORKERS": "2",
        "AUTH_SCRYPT_MAX_INFLIGHT": "16",
        "APPLE_AUTH_ENABLED": "true",
        "APPLE_ISSUER": "https://appleid.apple.com",
        "APPLE_ALLOWED_AUDIENCES": "com.kline.app,com.kline.ipad",
        "APPLE_ALLOWED_ORIGIN": mock_srv.origin,
        "APPLE_JWKS_URL": f"{mock_srv.origin}/auth/keys",
        "APPLE_TOKEN_URL": f"{mock_srv.origin}/auth/token",
        "APPLE_REVOKE_URL": f"{mock_srv.origin}/auth/revoke",
        "APPLE_TEAM_ID": "TEAM123456",
        "APPLE_KEY_ID": "KEY1234567",
        "APPLE_PRIVATE_KEY_PEM": mock_srv.ec_pem,
        "APPLE_TOKEN_ENCRYPTION_KEYS": f"k1:{_ENC_KEY_B64}",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID": "k1",
        "APPLE_REVOCATION_MAX_ATTEMPTS": str(max_attempts),
        "APPLE_REVOCATION_LEASE_SECONDS": str(lease_seconds),
        "APPLE_REVOCATION_POLL_INTERVAL_SECONDS": "1",
        "APPLE_HTTP_TIMEOUT_SECONDS": "5",
    }
    settings = load_settings_from_env(env)
    auth_repo = AsyncpgAuthRepository(pool)
    lease_repo = AsyncpgLeaseRepository(pool)
    apple_svc = AppleAuthService.from_settings(settings, ssl_context=mock_srv.client_ssl_context)
    scrypt_pool = BoundedScryptPool(max_workers=2, max_inflight=16)
    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=500,
        user_max_requests=500,
        auth_ip_max_requests=500,
        auth_email_max_requests=500,
        max_buckets=1000,
    )
    app.dependency_overrides[routes.get_settings] = lambda: settings
    app.dependency_overrides[routes.get_repository] = lambda: lease_repo
    app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
    app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    app.dependency_overrides[auth_routes.get_scrypt_pool] = lambda: scrypt_pool
    app.dependency_overrides[auth_routes.get_apple_auth_service] = lambda: apple_svc
    return auth_repo, apple_svc, scrypt_pool, env


def _cleanup(scrypt_pool: Optional[BoundedScryptPool]) -> None:
    app.dependency_overrides.clear()
    if scrypt_pool is not None:
        scrypt_pool.shutdown(wait=True)


def test_pg_1_concurrent_challenge_replay_10_racers(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            _repo, _svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            mock_srv.token_handler = lambda form: (
                200,
                {
                    "refresh_token": "rt-challenge-win",
                    "id_token": mock_srv.sign_id_token(sub="sub-replay", aud=form["client_id"]),
                },
            )
            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                ch = await ac.post("/auth/apple/challenge", json={"purpose": "login"})
                assert ch.status_code == 200
                nonce = ch.json()["nonce"]
                id_tok = mock_srv.sign_id_token(sub="sub-replay", nonce=nonce)
                resps = await asyncio.gather(
                    *[
                        ac.post(
                            "/auth/apple",
                            json={"identity_token": id_tok, "authorization_code": f"code-{i}"},
                        )
                        for i in range(10)
                    ]
                )
                codes = sorted(r.status_code for r in resps)
                assert codes == [200] + [401] * 9
                assert len(mock_srv.token_calls) == 1
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_2_concurrent_first_signup_race_reencrypts_under_winning_aad(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, apple_svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            barrier = asyncio.Barrier(2)
            orig_lookup = auth_repo.get_user_by_apple_subject

            async def _synced_lookup(sub: str):
                res = await orig_lookup(sub)
                await asyncio.wait_for(barrier.wait(), timeout=5.0)
                return res

            auth_repo.get_user_by_apple_subject = _synced_lookup  # type: ignore[method-assign]
            mock_srv.token_handler = lambda form: (
                200,
                {
                    "refresh_token": f"rt-{form['client_id']}",
                    "id_token": mock_srv.sign_id_token(sub="sub-signup-race", aud=form["client_id"]),
                },
            )
            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                c1 = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                c2 = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                t1 = mock_srv.sign_id_token(sub="sub-signup-race", aud="com.kline.app", nonce=c1)
                t2 = mock_srv.sign_id_token(sub="sub-signup-race", aud="com.kline.ipad", nonce=c2)
                r1, r2 = await asyncio.gather(
                    ac.post("/auth/apple", json={"identity_token": t1, "authorization_code": "code-1"}),
                    ac.post("/auth/apple", json={"identity_token": t2, "authorization_code": "code-2"}),
                )
                assert r1.status_code == 200 and r2.status_code == 200
                win_uid = r1.json()["user"]["user_id"]
                assert r2.json()["user"]["user_id"] == win_uid

            async with pool.acquire() as conn:
                row = await conn.fetchrow(
                    "SELECT user_id, revocation_credentials FROM public.user_identities WHERE provider_subject = 'sub-signup-race'"
                )
                assert row is not None and row["user_id"] == win_uid
                creds = json.loads(row["revocation_credentials"]) if isinstance(row["revocation_credentials"], str) else dict(row["revocation_credentials"])
                assert set(creds.keys()) == {"com.kline.app", "com.kline.ipad"}
                assert apple_svc.cipher.decrypt(creds["com.kline.app"], user_id=win_uid, apple_client_id="com.kline.app") == "rt-com.kline.app"
                assert apple_svc.cipher.decrypt(creds["com.kline.ipad"], user_id=win_uid, apple_client_id="com.kline.ipad") == "rt-com.kline.ipad"
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_3_first_signup_race_vs_winner_deleted_persists_loser_outbox_401(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, _svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)

            # Force loser's first-signup conflict lookup to observe deleted winner
            winner_deleted_event = asyncio.Event()
            delete_once = {"armed": False, "win_uid": None}

            mock_srv.token_handler = lambda form: (
                200,
                {
                    "refresh_token": f"rt-loser-{form['client_id']}",
                    "id_token": mock_srv.sign_id_token(sub="sub-race-del", aud=form["client_id"]),
                },
            )

            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                # Step A: Winner completes signup cleanly first
                c_win = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                t_win = mock_srv.sign_id_token(sub="sub-race-del", aud="com.kline.app", nonce=c_win)
                r_win = await ac.post(
                    "/auth/apple", json={"identity_token": t_win, "authorization_code": "c-win"}
                )
                assert r_win.status_code == 200
                win_uid = r_win.json()["user"]["user_id"]
                delete_once["win_uid"] = win_uid

                # Step B: Loser enters signup seeing stale known_user_id=None and hits UniqueViolationError,
                # at which moment winner deletes their account before loser looks up winning user_id.
                async def _stale_none(_sub: str):
                    delete_once["armed"] = True
                    return None

                class _ProxyConn:
                    def __init__(self, inner) -> None:
                        self._inner = inner

                    def __getattr__(self, item: str) -> Any:
                        return getattr(self._inner, item)

                    def transaction(self):
                        return self._inner.transaction()

                    async def fetchrow(self, sql: str, *args: Any):
                        if (
                            delete_once["armed"]
                            and "FROM public.user_identities" in sql
                            and "provider_subject = $1" in sql
                        ):
                            delete_once["armed"] = False
                            await auth_repo.delete_user_account_and_enqueue_apple_revocations(
                                win_uid, now=datetime.now(timezone.utc)
                            )
                            winner_deleted_event.set()
                        return await self._inner.fetchrow(sql, *args)

                class _ProxyAcquireCtx:
                    def __init__(self, ctx) -> None:
                        self._ctx = ctx

                    async def __aenter__(self):
                        return _ProxyConn(await self._ctx.__aenter__())

                    async def __aexit__(self, *args: Any):
                        return await self._ctx.__aexit__(*args)

                class _ProxyPool:
                    def __init__(self, inner) -> None:
                        self._inner = inner

                    def __getattr__(self, item: str) -> Any:
                        return getattr(self._inner, item)

                    def acquire(self):
                        return _ProxyAcquireCtx(self._inner.acquire())

                auth_repo.get_user_by_apple_subject = _stale_none  # type: ignore[method-assign]
                auth_repo._pool = _ProxyPool(pool)  # type: ignore[assignment]
                mock_srv.revoke_handler = lambda _form: (503, {"error": "unavailable"})

                c_lose = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                t_lose = mock_srv.sign_id_token(sub="sub-race-del", aud="com.kline.ipad", nonce=c_lose)
                r_lose = await ac.post(
                    "/auth/apple", json={"identity_token": t_lose, "authorization_code": "c-lose"}
                )
                assert winner_deleted_event.is_set()
                assert r_lose.status_code == 401
                assert "rt-loser-com.kline.ipad" in [c["token"] for c in mock_srv.revoke_calls]
                auth_repo._pool = pool

            async with pool.acquire() as conn:
                rows = await conn.fetch(
                    "SELECT user_id, apple_client_id, status FROM public.apple_revocation_outbox WHERE apple_client_id = 'com.kline.ipad'"
                )
                assert len(rows) == 1
                assert rows[0]["user_id"].startswith("usr_")
                assert rows[0]["user_id"] != win_uid
                assert rows[0]["status"] == "pending_retry"
                # Restore 200 and verify worker completes loser's revocation
                mock_srv.revoke_handler = lambda _form: (200, {})
                await conn.execute(
                    "UPDATE public.apple_revocation_outbox SET next_retry_at = NOW() - INTERVAL '1 second'"
                )
            await deliver_outbox_items(auth_repo, _svc, enabled=True)
            async with pool.acquire() as conn:
                st = await conn.fetchval(
                    "SELECT status FROM public.apple_revocation_outbox WHERE apple_client_id = 'com.kline.ipad'"
                )
                assert st == "succeeded"
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_10_empty_credentials_and_worker_first_429_backoff(tmp_path: Path) -> None:
    from datetime import datetime, timedelta, timezone
    import pytest
    from app.apple_outbox import deliver_outbox_items

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, apple_svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            now = datetime(2026, 12, 14, 15, 0, 0, tzinfo=timezone.utc)

            # New user creation without encrypted_refresh_token is rejected fail-closed
            with pytest.raises(ValueError, match="encrypted_refresh_token"):
                await auth_repo.authenticate_or_create_apple_user(
                    provider_subject="pg-sub-empty",
                    apple_client_id="com.kline.app",
                    email=None,
                    display_name=None,
                    known_user_id=None,
                    candidate_new_user_id="usr_" + "d" * 32,
                    encrypted_refresh_token="",
                    refresh_ttl_seconds=3600,
                    now=now,
                )
            assert await auth_repo.get_user_by_apple_subject("pg-sub-empty") is None

            # Real user creation with ciphertext succeeds; DB rejects {} or omitted column
            cand_uid = "usr_" + "d" * 32
            ct = apple_svc.cipher.encrypt("rt-pg-10", user_id=cand_uid, apple_client_id="com.kline.app")
            created = await auth_repo.authenticate_or_create_apple_user(
                provider_subject="pg-sub-empty",
                apple_client_id="com.kline.app",
                email=None,
                display_name="PgApple",
                known_user_id=None,
                candidate_new_user_id=cand_uid,
                encrypted_refresh_token=ct,
                refresh_ttl_seconds=3600,
                now=now,
            )
            assert created.created_new_user is True

            # Returning user without token succeeds
            ret = await auth_repo.authenticate_or_create_apple_user(
                provider_subject="pg-sub-empty",
                apple_client_id="com.kline.app",
                email=None,
                display_name=None,
                known_user_id=created.user.user_id,
                candidate_new_user_id=None,
                encrypted_refresh_token=None,
                refresh_ttl_seconds=3600,
                now=now + timedelta(seconds=5),
            )
            assert ret.created_new_user is False and ret.user.user_id == created.user.user_id

            # link_apple_identity rejects empty token
            em_user, _t, _f, _e = await auth_repo.create_user_with_refresh_session(
                email="pg-link-empty@example.com",
                password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
                display_name="Owner",
                now=now,
                refresh_ttl_seconds=3600,
            )
            with pytest.raises(ValueError, match="encrypted_refresh_token"):
                await auth_repo.link_apple_identity(
                    user_id=em_user.user_id,
                    provider_subject="pg-sub-link-empty",
                    apple_client_id="com.kline.app",
                    email=None,
                    encrypted_refresh_token="   ",
                    now=now,
                )

            async with pool.acquire() as conn:
                with pytest.raises(asyncpg.CheckViolationError):
                    await conn.execute(
                        "INSERT INTO public.user_identities (user_id, provider, provider_subject, revocation_credentials) "
                        "VALUES ($1, 'apple', 'sub-empty-json', '{}'::jsonb)",
                        em_user.user_id,
                    )
                with pytest.raises(asyncpg.NotNullViolationError):
                    await conn.execute(
                        "INSERT INTO public.user_identities (user_id, provider, provider_subject) "
                        "VALUES ($1, 'apple', 'sub-null-creds')",
                        em_user.user_id,
                    )

            # Worker-first 429 Retry-After skips foreground by-ID claim until next_retry_at
            oids = await auth_repo.delete_user_account_and_enqueue_apple_revocations(
                created.user.user_id, now=now + timedelta(seconds=10)
            )
            assert len(oids) == 1
            mock_srv.revoke_handler = lambda _form: (429, {"error": "rate_limit"})
            worker_res = await deliver_outbox_items(
                auth_repo,
                apple_svc,
                batch_limit=4,
                enabled=True,
                max_attempts=8,
                now_fn=lambda: now + timedelta(seconds=10),
            )
            assert len(worker_res) == 1 and worker_res[0].final_status == "pending_retry"
            assert len(mock_srv.revoke_calls) == 1

            mock_srv.revoke_handler = lambda _form: (200, {})
            early_fg = await deliver_outbox_items(
                auth_repo,
                apple_svc,
                outbox_ids=oids,
                enabled=True,
                max_attempts=8,
                now_fn=lambda: now + timedelta(seconds=15),
            )
            assert early_fg == []
            assert len(mock_srv.revoke_calls) == 1

            due_fg = await deliver_outbox_items(
                auth_repo,
                apple_svc,
                outbox_ids=oids,
                enabled=True,
                max_attempts=8,
                now_fn=lambda: now + timedelta(seconds=3600),
            )
            assert len(due_fg) == 1 and due_fg[0].final_status == "succeeded"
            assert len(mock_srv.revoke_calls) == 2
        finally:
            if scrypt_pool is not None:
                scrypt_pool.shutdown(wait=True)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_4_concurrent_link_vs_link_and_link_vs_signup_races(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, _svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            mock_srv.token_handler = lambda form: (
                200,
                {
                    "refresh_token": "rt-shared",
                    "id_token": mock_srv.sign_id_token(sub="sub-link-race", aud=form["client_id"]),
                },
            )
            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                r_a = await ac.post("/auth/register", json={"email": "la@example.com", "password": "Password123!"})
                r_b = await ac.post("/auth/register", json={"email": "lb@example.com", "password": "Password123!"})
                tok_a = r_a.json()["tokens"]["access_token"]
                tok_b = r_b.json()["tokens"]["access_token"]

                c_a = (
                    await ac.post(
                        "/auth/apple/challenge",
                        json={"purpose": "link"},
                        headers={"Authorization": f"Bearer {tok_a}"},
                    )
                ).json()["nonce"]
                c_b = (
                    await ac.post(
                        "/auth/apple/challenge",
                        json={"purpose": "link"},
                        headers={"Authorization": f"Bearer {tok_b}"},
                    )
                ).json()["nonce"]
                t_a = mock_srv.sign_id_token(sub="sub-link-race", nonce=c_a)
                t_b = mock_srv.sign_id_token(sub="sub-link-race", nonce=c_b)

                barrier = asyncio.Barrier(2)
                orig_link = auth_repo.link_apple_identity

                async def _synced_link(**kwargs):
                    await asyncio.wait_for(barrier.wait(), timeout=5.0)
                    return await orig_link(**kwargs)

                auth_repo.link_apple_identity = _synced_link  # type: ignore[method-assign]
                resps = await asyncio.gather(
                    ac.post(
                        "/auth/apple/link",
                        json={"password": "Password123!", "identity_token": t_a, "authorization_code": "ca"},
                        headers={"Authorization": f"Bearer {tok_a}"},
                    ),
                    ac.post(
                        "/auth/apple/link",
                        json={"password": "Password123!", "identity_token": t_b, "authorization_code": "cb"},
                        headers={"Authorization": f"Bearer {tok_b}"},
                    ),
                )
                assert sorted(r.status_code for r in resps) == [200, 409]
                winner_resp = next(r for r in resps if r.status_code == 200)
                winner_uid = winner_resp.json()["user"]["user_id"]

                # Link-vs-signup race on fresh user_c & sub-lvs-2
                auth_repo.link_apple_identity = orig_link  # type: ignore[method-assign]
                r_c = await ac.post("/auth/register", json={"email": "lc@example.com", "password": "Password123!"})
                tok_c = r_c.json()["tokens"]["access_token"]
                uid_c = r_c.json()["user"]["user_id"]

                mock_srv.token_handler = lambda form: (
                    200,
                    {
                        "refresh_token": "rt-lvs",
                        "id_token": mock_srv.sign_id_token(sub="sub-lvs-2", aud=form["client_id"]),
                    },
                )
                n_lc = (
                    await ac.post(
                        "/auth/apple/challenge",
                        json={"purpose": "link"},
                        headers={"Authorization": f"Bearer {tok_c}"},
                    )
                ).json()["nonce"]
                n_sc = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]

                barrier2 = asyncio.Barrier(2)
                orig_auth = auth_repo.authenticate_or_create_apple_user

                async def _synced_link_c(**kwargs):
                    await asyncio.wait_for(barrier2.wait(), timeout=5.0)
                    return await orig_link(**kwargs)

                async def _synced_signup_c(**kwargs):
                    await asyncio.wait_for(barrier2.wait(), timeout=5.0)
                    return await orig_auth(**kwargs)

                auth_repo.link_apple_identity = _synced_link_c  # type: ignore[method-assign]
                auth_repo.authenticate_or_create_apple_user = _synced_signup_c  # type: ignore[method-assign]

                res_l, res_s = await asyncio.gather(
                    ac.post(
                        "/auth/apple/link",
                        json={
                            "password": "Password123!",
                            "identity_token": mock_srv.sign_id_token(sub="sub-lvs-2", nonce=n_lc),
                            "authorization_code": "clvs",
                        },
                        headers={"Authorization": f"Bearer {tok_c}"},
                    ),
                    ac.post(
                        "/auth/apple",
                        json={
                            "identity_token": mock_srv.sign_id_token(sub="sub-lvs-2", nonce=n_sc),
                            "authorization_code": "cslvs",
                        },
                    ),
                )
                assert winner_uid is not None
                # Either link won (200) and signup joined uid_c (200), or signup won (200) and link returned 409!
                assert res_s.status_code == 200
                if res_l.status_code == 200:
                    assert res_s.json()["user"]["user_id"] == uid_c
                else:
                    assert res_l.status_code == 409
                    assert res_l.json() == {"error": "apple_identity_conflict"}
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_5_deterministic_exchange_vs_delete_handoffs_new_and_same_audience(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, apple_svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                # Create user with com.kline.app credential
                mock_srv.token_handler = lambda form: (
                    200,
                    {
                        "refresh_token": "rt-orig-app",
                        "id_token": mock_srv.sign_id_token(sub="sub-handoff", aud=form["client_id"]),
                    },
                )
                n0 = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                r0 = await ac.post(
                    "/auth/apple",
                    json={
                        "identity_token": mock_srv.sign_id_token(sub="sub-handoff", aud="com.kline.app", nonce=n0),
                        "authorization_code": "c0",
                    },
                )
                assert r0.status_code == 200
                tok0 = r0.json()["tokens"]["access_token"]
                uid0 = r0.json()["user"]["user_id"]

                # During exchange for SAME audience (com.kline.app), delete account while /auth/revoke returns 503
                mock_srv.revoke_handler = lambda _form: (503, {"error": "down"})

                def _delete_during_exchange(form: dict[str, str]):
                    # Run synchronous PG deletion out-of-band via helper loop would deadlock this thread
                    return 200, {
                        "refresh_token": "rt-new-same-aud",
                        "id_token": mock_srv.sign_id_token(sub="sub-handoff", aud=form["client_id"]),
                    }

                mock_srv.token_handler = _delete_during_exchange
                orig_ex = apple_svc.exchange_authorization_code

                async def _ex_and_delete(*args, **kwargs):
                    ex_res = await orig_ex(*args, **kwargs)
                    del_r = await ac.delete(
                        "/auth/account",
                        headers={"Authorization": f"Bearer {tok0}", "X-Confirm-Account-Deletion": "DELETE"},
                    )
                    assert del_r.status_code == 202
                    return ex_res

                apple_svc.exchange_authorization_code = _ex_and_delete  # type: ignore[method-assign]
                n1 = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                r_late = await ac.post(
                    "/auth/apple",
                    json={
                        "identity_token": mock_srv.sign_id_token(sub="sub-handoff", aud="com.kline.app", nonce=n1),
                        "authorization_code": "c1",
                    },
                )
                assert r_late.status_code == 401
                apple_svc.exchange_authorization_code = orig_ex  # type: ignore[method-assign]

            # Assert TWO distinct pending_retry rows exist for SAME (user_id, 'com.kline.app')!
            async with pool.acquire() as conn:
                rows = await conn.fetch(
                    "SELECT id, apple_client_id, status FROM public.apple_revocation_outbox WHERE user_id = $1",
                    uid0,
                )
                assert len(rows) == 2
                assert all(r["apple_client_id"] == "com.kline.app" and r["status"] == "pending_retry" for r in rows)
                await conn.execute("UPDATE public.apple_revocation_outbox SET next_retry_at = NOW() - INTERVAL '1 second'")

            mock_srv.revoke_handler = lambda _form: (200, {})
            mock_srv.revoke_calls.clear()
            await deliver_outbox_items(auth_repo, apple_svc, enabled=True)
            assert sorted(c["token"] for c in mock_srv.revoke_calls) == ["rt-new-same-aud", "rt-orig-app"]
            assert await auth_repo.count_unresolved_apple_revocation_outbox() == 0
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_6_multi_audience_deletion_and_mixed_status_precedence(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            _repo, _svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                async def _create_two_aud_user(sub: str) -> str:
                    tok = ""
                    for aud, code in (("com.kline.app", "c1"), ("com.kline.ipad", "c2")):
                        n = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                        mock_srv.token_handler = lambda form, s=sub: (
                            200,
                            {
                                "refresh_token": f"rt-{s}-{form['client_id']}",
                                "id_token": mock_srv.sign_id_token(sub=s, aud=form["client_id"]),
                            },
                        )
                        r = await ac.post(
                            "/auth/apple",
                            json={
                                "identity_token": mock_srv.sign_id_token(sub=sub, aud=aud, nonce=n),
                                "authorization_code": code,
                            },
                        )
                        assert r.status_code == 200
                        tok = r.json()["tokens"]["access_token"]
                    return tok

                tok1 = await _create_two_aud_user("sub-multi-ok")
                mock_srv.revoke_calls.clear()
                mock_srv.revoke_handler = lambda _form: (204, {})
                d1 = await ac.delete(
                    "/auth/account",
                    headers={"Authorization": f"Bearer {tok1}", "X-Confirm-Account-Deletion": "DELETE"},
                )
                assert d1.status_code == 204
                assert sorted(c["token"] for c in mock_srv.revoke_calls) == [
                    "rt-sub-multi-ok-com.kline.app",
                    "rt-sub-multi-ok-com.kline.ipad",
                ]

                tok2 = await _create_two_aud_user("sub-multi-mix")
                mock_srv.revoke_handler = lambda form: (
                    (400, {"error": "invalid_client"})
                    if form["client_id"] == "com.kline.app"
                    else (503, {"error": "unavailable"})
                )
                d2 = await ac.delete(
                    "/auth/account",
                    headers={"Authorization": f"Bearer {tok2}", "X-Confirm-Account-Deletion": "DELETE"},
                )
                assert d2.status_code == 202
                b2 = d2.json()
                assert b2["revocation_status"] == "pending_retry"
                assert len(b2["outbox_ids"]) == 2
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_7_and_8_fencing_lowered_max_attempts_and_abandoned_lease_reap(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        try:
            await _reset_all(pool)
            auth_repo, apple_svc, scrypt_pool, _env = _wire_pg_apple_app(pool, mock_srv)
            now = datetime.now(timezone.utc)
            uid1 = f"usr_{uuid4().hex}"
            uid2 = f"usr_{uuid4().hex}"
            ct1 = apple_svc.cipher.encrypt("rt-fence-pg", user_id=uid1, apple_client_id="com.kline.app")
            ct2 = apple_svc.cipher.encrypt("rt-reap-pg", user_id=uid2, apple_client_id="com.kline.app")
            oid1 = await auth_repo.enqueue_apple_revocation_handoff(
                user_id=uid1,
                apple_client_id="com.kline.app",
                token_ciphertext=ct1,
                now=now,
            )

            # 7. Lease fencing across PG workers
            claimed_a = await auth_repo.claim_apple_revocation_outbox_by_ids(
                [oid1], lease_seconds=30, max_attempts=8, now=now
            )
            assert len(claimed_a) == 1
            async with pool.acquire() as conn:
                await conn.execute(
                    "UPDATE public.apple_revocation_outbox SET lease_expires_at = $2 WHERE id = $1",
                    oid1,
                    now - timedelta(seconds=10),
                )
            claimed_b = await auth_repo.claim_apple_revocation_outbox_by_ids(
                [oid1], lease_seconds=30, max_attempts=8, now=now + timedelta(seconds=1)
            )
            assert len(claimed_b) == 1
            assert (
                await auth_repo.complete_apple_revocation_attempt(
                    oid1,
                    lease_token=claimed_b[0].lease_token,
                    new_status="succeeded",
                    http_status=200,
                    error_code=None,
                    next_retry_at=None,
                    now=now + timedelta(seconds=2),
                )
            ) is True
            assert (
                await auth_repo.complete_apple_revocation_attempt(
                    oid1,
                    lease_token=claimed_a[0].lease_token,
                    new_status="dead_letter",
                    http_status=400,
                    error_code="stale_worker",
                    next_retry_at=None,
                    now=now + timedelta(seconds=3),
                )
            ) is False
            row1 = (await auth_repo.get_apple_revocation_outbox_statuses([oid1]))[oid1]
            assert row1.status == "succeeded" and row1.token_ciphertext is None

            # 8. Lowered max_attempts across restart + abandoned lease reaping -> dead_letter
            oid2 = await auth_repo.enqueue_apple_revocation_handoff(
                user_id=uid2,
                apple_client_id="com.kline.app",
                token_ciphertext=ct2,
                now=now,
            )
            c2 = await auth_repo.claim_due_apple_revocation_outbox(
                limit=4, lease_seconds=30, max_attempts=8, now=now
            )
            assert [x.id for x in c2] == [oid2]
            # Simulate process crash + restart later with lowered max_attempts=1
            async with pool.acquire() as conn:
                await conn.execute(
                    "UPDATE public.apple_revocation_outbox SET lease_expires_at = $2 WHERE id = $1",
                    oid2,
                    now - timedelta(seconds=1),
                )
            reaped = await auth_repo.reap_abandoned_and_exhausted_apple_outbox(
                now=now + timedelta(seconds=5),
                max_attempts=1,
            )
            assert reaped == 1
            row2 = (await auth_repo.get_apple_revocation_outbox_statuses([oid2]))[oid2]
            assert row2.status == "dead_letter"
            assert row2.lease_token is None
            assert row2.next_retry_at is None
            assert row2.token_ciphertext == ct2
        finally:
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_9_end_to_end_scheduler_subprocess_with_ssl_cert_file(tmp_path: Path) -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        scrypt_pool: Optional[BoundedScryptPool] = None
        proc: Optional[subprocess.Popen[str]] = None
        try:
            await _reset_all(pool)
            _repo, _svc, scrypt_pool, base_env = _wire_pg_apple_app(pool, mock_srv)

            mock_srv.token_handler = lambda form: (
                200,
                {
                    "refresh_token": "rt-e2e-sched",
                    "id_token": mock_srv.sign_id_token(sub="sub-e2e-sched", aud=form["client_id"]),
                },
            )
            mock_srv.revoke_handler = lambda _form: (503, {"error": "unavailable"})

            async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://pg-apple"
            ) as ac:
                n = (await ac.post("/auth/apple/challenge", json={"purpose": "login"})).json()["nonce"]
                r_auth = await ac.post(
                    "/auth/apple",
                    json={
                        "identity_token": mock_srv.sign_id_token(sub="sub-e2e-sched", nonce=n),
                        "authorization_code": "c-e2e",
                    },
                )
                assert r_auth.status_code == 200
                tok = r_auth.json()["tokens"]["access_token"]

                r_del = await ac.delete(
                    "/auth/account",
                    headers={"Authorization": f"Bearer {tok}", "X-Confirm-Account-Deletion": "DELETE"},
                )
                assert r_del.status_code == 202
                outbox_id = UUID(r_del.json()["outbox_ids"][0])

            # Make due immediately and switch mock server to 200 OK
            async with pool.acquire() as conn:
                await conn.execute(
                    "UPDATE public.apple_revocation_outbox SET next_retry_at = NOW() - INTERVAL '1 second' WHERE id = $1",
                    outbox_id,
                )
            mock_srv.revoke_calls.clear()
            mock_srv.revoke_handler = lambda _form: (200, {})

            sub_env = os.environ.copy()
            sub_env.update(base_env)
            sub_env.pop("AUTH_JWT_SECRET", None)
            sub_env.update(
                {
                    "STORAGE_BACKEND": "s3",
                    "SCHEDULER_MODE": "reclaim_only",
                    "S3_ENDPOINT_URL": "https://s3.example.com",
                    "S3_BUCKET": "b",
                    "S3_REGION": "us-east-1",
                    "S3_ACCESS_KEY_ID": "ak",
                    "S3_SECRET_ACCESS_KEY": "sk",
                    "SSL_CERT_FILE": mock_srv.cert_path,
                    "APPLE_REVOCATION_POLL_INTERVAL_SECONDS": "1",
                }
            )
            backend_dir = str(Path(__file__).resolve().parent.parent)
            proc = subprocess.Popen(
                [sys.executable, "-m", "app.scheduler_main"],
                cwd=backend_dir,
                env=sub_env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            deadline = time.monotonic() + 8.0
            final_row = None
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    out, err = proc.communicate(timeout=2)
                    raise AssertionError(
                        f"scheduler_main exited early rc={proc.returncode} stdout={out!r} stderr={err!r}"
                    )
                async with pool.acquire() as conn:
                    final_row = await conn.fetchrow(
                        "SELECT status, token_ciphertext FROM public.apple_revocation_outbox WHERE id = $1",
                        outbox_id,
                    )
                if final_row is not None and final_row["status"] == "succeeded":
                    break
                await asyncio.sleep(0.2)

            assert final_row is not None and final_row["status"] == "succeeded"
            assert final_row["token_ciphertext"] is None
            assert [c["token"] for c in mock_srv.revoke_calls] == ["rt-e2e-sched"]

            proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=5.0)
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=2.0)
            _cleanup(scrypt_pool)
            mock_srv.close()
            await pool.close()

    asyncio.run(scenario())


def test_pg_11_restricted_runtime_role_and_malformed_metadata_persistence(tmp_path: Path) -> None:
    async def scenario() -> None:
        base_url = _db_url()
        parsed = urlparse(base_url)
        suffix = uuid4().hex[:8]
        temp_db = f"kt_auth_int_r5_{suffix}"
        app_role = f"kt_r5_runtime_app_{suffix}"
        admin_dsn = parsed._replace(path="/postgres").geturl()
        temp_admin_dsn = parsed._replace(path=f"/{temp_db}").geturl()
        host_port = f"{parsed.hostname or '127.0.0.1'}:{parsed.port or 5432}"
        role_dsn = f"postgresql://{app_role}:r5_app_pw@{host_port}/{temp_db}"

        repo_root = Path(__file__).resolve().parents[2]
        pre_0009_sql = subprocess.run(
            ["git", "show", "a145a51e:backend/sql/schema.sql"],
            cwd=str(repo_root),
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        forward_0009_sql = (
            repo_root / "backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql"
        ).read_text(encoding="utf-8")
        forward_0010_sql = (
            repo_root / "backend/sql/migrations/0010_sync_settled_stream/forward.sql"
        ).read_text(encoding="utf-8")
        forward_0011_sql = (
            repo_root / "backend/sql/migrations/0011_sync_state_stream/forward.sql"
        ).read_text(encoding="utf-8")

        admin_conn = await asyncpg.connect(admin_dsn)
        mock_srv = _PgMockAppleHttpsServer(tmp_path)
        role_pool: Optional[asyncpg.Pool] = None
        temp_admin_conn: Optional[asyncpg.Connection] = None
        try:
            await admin_conn.execute(f"DROP DATABASE IF EXISTS {temp_db}")
            await admin_conn.execute(f"DROP ROLE IF EXISTS {app_role}")
            await admin_conn.execute(
                f"CREATE ROLE {app_role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD 'r5_app_pw'"
            )
            await admin_conn.execute(f"CREATE DATABASE {temp_db} TEMPLATE template0")

            temp_admin_conn = await asyncpg.connect(temp_admin_dsn)
            await temp_admin_conn.execute(pre_0009_sql)
            await temp_admin_conn.execute(
                f"REVOKE CREATE ON SCHEMA public FROM PUBLIC, {app_role}; "
                f"GRANT CONNECT ON DATABASE {temp_db} TO {app_role}; "
                f"GRANT USAGE ON SCHEMA public TO {app_role}; "
                "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE "
                "public.stocks, public.klines, public.stock_coverage, public.training_sets, "
                f"public.user_training_sets, public.users, public.refresh_tokens TO {app_role}; "
                f"GRANT USAGE, SELECT ON SEQUENCE public.klines_id_seq, public.training_sets_id_seq TO {app_role};"
            )
            # Apply 0009, 0010 & 0011 forward migrations as DB owner (postgres)
            await temp_admin_conn.execute(forward_0009_sql)
            await temp_admin_conn.execute(forward_0010_sql)
            await temp_admin_conn.execute(forward_0011_sql)
            await temp_admin_conn.close()
            temp_admin_conn = None

            # Authenticate strictly as the restricted non-superuser runtime role
            role_pool = await asyncpg.create_pool(role_dsn)
            role_repo = AsyncpgAuthRepository(role_pool)
            now = datetime.now(timezone.utc)

            # 1. Email user creation + email login query (reads public.user_identities)
            email_user, _raw_rt, _fid, _exp = await role_repo.create_user_with_refresh_session(
                email="restricted-role@example.com",
                password_hash="scrypt$n=16384$r=8$p=1$abcd$efgh",
                display_name="Restricted",
                now=now,
                refresh_ttl_seconds=3600,
            )
            fetched_email = await role_repo.get_user_by_email("restricted-role@example.com")
            assert fetched_email is not None
            assert fetched_email.user_id == email_user.user_id
            assert fetched_email.linked_providers == ()

            # 2. Scheduler challenge pruning with Apple auth disabled
            await role_repo.create_apple_challenge(
                purpose="login",
                user_id=None,
                expires_at=now - timedelta(seconds=10),
                now=now - timedelta(seconds=60),
            )
            pruned = await role_repo.prune_expired_apple_challenges(now=now, older_than_seconds=0)
            assert pruned == 1

            # 3. Apple signup + delete + outbox claim + malformed metadata completion under restricted role
            p256_priv = ec.generate_private_key(ec.SECP256R1())
            p256_pem = p256_priv.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            ).decode("ascii")
            from app.apple_auth import AppleTokenCipher

            cipher = AppleTokenCipher(keyring={"k1": b"\x33" * 32}, active_key_id="k1")
            svc = AppleAuthService(
                issuer="https://appleid.apple.com",
                allowed_audiences=("com.kline.app", "com.kline.b", "com.kline.c", "com.kline.d"),
                team_id="TEAM123456",
                key_id="KEY1234567",
                private_key_pem=p256_pem,
                cipher=cipher,
                allowed_origin=mock_srv.origin,
                jwks_url=f"{mock_srv.origin}/auth/keys",
                token_url=f"{mock_srv.origin}/auth/token",
                revoke_url=f"{mock_srv.origin}/auth/revoke",
                jwks_cache_ttl_seconds=300,
                http_timeout_seconds=3,
                http_max_inflight=4,
                ssl_context=mock_srv.client_ssl_context,
            )
            uid = f"usr_{uuid4().hex}"
            await role_repo.authenticate_or_create_apple_user(
                provider_subject="sub-restricted-role",
                apple_client_id="com.kline.app",
                email=None,
                display_name="AppleRestricted",
                known_user_id=None,
                candidate_new_user_id=uid,
                encrypted_refresh_token=cipher.encrypt("rt-400-nul", user_id=uid, apple_client_id="com.kline.app"),
                refresh_ttl_seconds=3600,
                now=now,
            )
            for extra_cid, extra_tok in (
                ("com.kline.b", "rt-429-sup"),
                ("com.kline.c", "rt-777"),
                ("com.kline.d", "rt-204-ok"),
            ):
                await role_repo.authenticate_or_create_apple_user(
                    provider_subject="sub-restricted-role",
                    apple_client_id=extra_cid,
                    email=None,
                    display_name="AppleRestricted",
                    known_user_id=uid,
                    candidate_new_user_id=None,
                    encrypted_refresh_token=cipher.encrypt(extra_tok, user_id=uid, apple_client_id=extra_cid),
                    refresh_ttl_seconds=3600,
                    now=now,
                )
            oids = await role_repo.delete_user_account_and_enqueue_apple_revocations(uid, now=now)
            assert len(oids) == 4

            def _malformed_handler(form: dict[str, str]) -> tuple[int, dict[str, Any]]:
                tok = form["token"]
                if tok == "rt-400-nul":
                    return 400, {"error": "bad\x00code"}
                if tok == "rt-429-sup":
                    return 429, {"error": "rate_limited"}
                if tok == "rt-777":
                    return 777, {}
                return 204, {}

            # Preserve real PG outbox completion; exercise _parse_retry_after with '²' & status 777
            mock_srv.revoke_handler = _malformed_handler
            # Run deliver_outbox_items against mock_srv (with Retry-After: '²' injected via helper)
            from app.apple_auth import HttpResponse

            orig_post_form = svc._http_client.post_form

            async def _post_form_with_sup(url: str, form_data: dict[str, str], *, max_bytes: int):
                if form_data.get("token") == "rt-429-sup":
                    return HttpResponse(status=429, headers={"retry-after": "²"}, body=b'{"error":"rate_limited"}')
                return await orig_post_form(url, form_data, max_bytes=max_bytes)

            svc._http_client.post_form = _post_form_with_sup  # type: ignore[method-assign]
            results = await deliver_outbox_items(
                role_repo, svc, outbox_ids=oids, enabled=True, max_attempts=8, now_fn=lambda: now
            )
            statuses = await role_repo.get_apple_revocation_outbox_statuses(oids)
            by_cid = {statuses[r.outbox_id].apple_client_id: statuses[r.outbox_id] for r in results}

            assert by_cid["com.kline.app"].status == "dead_letter"
            assert by_cid["com.kline.app"].last_http_status == 400
            assert by_cid["com.kline.app"].last_error_code == "http_400"
            assert by_cid["com.kline.app"].token_ciphertext is not None

            assert by_cid["com.kline.b"].status == "pending_retry"
            assert by_cid["com.kline.b"].last_http_status == 429
            assert by_cid["com.kline.b"].last_error_code == "rate_limited"
            assert by_cid["com.kline.b"].token_ciphertext is not None

            assert by_cid["com.kline.c"].status == "pending_retry"
            assert by_cid["com.kline.c"].last_http_status is None
            assert by_cid["com.kline.c"].last_error_code == "upstream_transport_error"
            assert by_cid["com.kline.c"].token_ciphertext is not None

            assert by_cid["com.kline.d"].status == "succeeded"
            assert by_cid["com.kline.d"].last_http_status == 204
            assert by_cid["com.kline.d"].token_ciphertext is None
        finally:
            if temp_admin_conn is not None:
                await temp_admin_conn.close()
            if role_pool is not None:
                await role_pool.close()
            mock_srv.close()
            await admin_conn.execute(f"DROP DATABASE IF EXISTS {temp_db} WITH (FORCE)")
            await admin_conn.execute(f"DROP ROLE IF EXISTS {app_role}")
            await admin_conn.close()

    asyncio.run(scenario())
