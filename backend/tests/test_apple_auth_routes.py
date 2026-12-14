"""HTTP route tests for WP-B2 Sign in with Apple, link, UserProfile, and DELETE /auth/account."""
from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
from pathlib import Path
import ssl
import threading
import time
from typing import Any, Callable, Optional
from urllib.parse import parse_qs

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import NameOID
from fastapi.testclient import TestClient
import jwt
import pytest

import app.auth_routes as auth_routes
import app.routes as lease_routes
from app.apple_auth import AppleAuthService
from app.auth_repo import InMemoryAuthRepository
from app.config import AppSettings
from app.lease_repo import InMemoryLeaseRepository
from app.main import app
from app.rate_limit import BoundedSlidingWindowRateLimiter
from app.scrypt_pool import BoundedScryptPool

VALID_SECRET = "test-secret-key-with-at-least-32-bytes!!"
APPLE_ENC_KEY = b"\x33" * 32


def _b64url_uint(val: int) -> str:
    import base64

    length = max(1, (val.bit_length() + 7) // 8)
    return base64.urlsafe_b64encode(val.to_bytes(length, "big")).rstrip(b"=").decode("ascii")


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
    cert_path = tmp_path / "apple-server.crt"
    key_path = tmp_path / "apple-server.key"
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


class _MockAppleHttpsServer:
    def __init__(self, tmp_path: Path) -> None:
        self.rsa_priv = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        self.rsa_kid = "apple-rsa-kid-1"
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
        self.jwks_status: int = 200
        self.jwks_raw_bytes: Optional[bytes] = None
        self.token_raw_bytes: Optional[bytes] = None
        self.token_calls: list[dict[str, str]] = []
        self.revoke_calls: list[dict[str, str]] = []
        self.jwks_calls: int = 0

        cert_path, key_path, client_ctx = _generate_self_signed_tls(tmp_path)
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

            def _send_raw(self, status: int, raw: bytes) -> None:
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def _send_json(self, status: int, body: dict[str, Any]) -> None:
                self._send_raw(status, json.dumps(body).encode("utf-8"))

            def do_GET(self) -> None:
                if self.path == "/auth/keys":
                    outer.jwks_calls += 1
                    if outer.jwks_raw_bytes is not None:
                        self._send_raw(outer.jwks_status, outer.jwks_raw_bytes)
                        return
                    if outer.jwks_status != 200:
                        self._send_json(outer.jwks_status, {"error": "jwks_down"})
                        return
                    self._send_json(200, outer.jwks_payload)
                    return
                self._send_json(404, {"error": "not_found"})

            def do_POST(self) -> None:
                form = self._read_form()
                if self.path == "/auth/token":
                    outer.token_calls.append(form)
                    if outer.token_raw_bytes is not None:
                        self._send_raw(200, outer.token_raw_bytes)
                        return
                    if outer.token_handler is not None:
                        status, body = outer.token_handler(form)
                        self._send_json(status, body)
                        return
                    self._send_json(400, {"error": "invalid_grant"})
                    return
                if self.path == "/auth/revoke":
                    outer.revoke_calls.append(form)
                    if outer.revoke_handler is not None:
                        status, body = outer.revoke_handler(form)
                        if status == 204:
                            self.send_response(204)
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
        self.port = server.server_address[1]
        self.origin = f"https://127.0.0.1:{self.port}"
        self._thread = threading.Thread(target=server.serve_forever, daemon=True)
        self._thread.start()

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)

    def sign_id_token(
        self,
        *,
        sub: str = "apple-sub-001",
        aud: Any = "com.kline.app",
        nonce: Optional[str] = None,
        email: Optional[str] = "apple@example.com",
        iss: str = "https://appleid.apple.com",
        exp_offset: int = 300,
        kid: Optional[str] = None,
        alg: str = "RS256",
        sign_key: Any = None,
    ) -> str:
        now = int(time.time())
        claims: dict[str, Any] = {
            "iss": iss,
            "sub": sub,
            "aud": aud,
            "iat": now - 5,
            "exp": now + exp_offset,
        }
        if nonce is not None:
            claims["nonce"] = nonce
        if email is not None:
            claims["email"] = email
        return jwt.encode(
            claims,
            sign_key or self.rsa_priv,
            algorithm=alg,
            headers={"kid": kid or self.rsa_kid},
        )


def _settings_for(
    mock_srv: _MockAppleHttpsServer,
    *,
    apple_auth_enabled: bool = True,
    auth_mode: str = "strict",
    rate_limit_enabled: bool = False,
    auth_rate_limit_ip_max_requests: int = 100,
    audiences: tuple[str, ...] = ("com.kline.app", "com.kline.ipad"),
    max_attempts: int = 8,
) -> AppSettings:
    legacy = auth_mode == "legacy_compat"
    return AppSettings(
        auth_mode=auth_mode,
        legacy_compat_acknowledged=legacy,
        allow_legacy_get_meta=legacy,
        allow_legacy_leaseless_download=legacy,
        auth_jwt_secret=VALID_SECRET,
        rate_limit_enabled=rate_limit_enabled,
        auth_rate_limit_ip_max_requests=auth_rate_limit_ip_max_requests,
        apple_auth_enabled=apple_auth_enabled,
        apple_issuer="https://appleid.apple.com",
        apple_allowed_audiences=audiences,
        apple_allowed_origin=mock_srv.origin,
        apple_jwks_url=f"{mock_srv.origin}/auth/keys",
        apple_token_url=f"{mock_srv.origin}/auth/token",
        apple_revoke_url=f"{mock_srv.origin}/auth/revoke",
        apple_team_id="TEAM123456",
        apple_key_id="KEY1234567",
        apple_private_key_pem=mock_srv.ec_pem,
        apple_token_encryption_keys={"k1": APPLE_ENC_KEY},
        apple_token_encryption_active_key_id="k1",
        apple_revocation_max_attempts=max_attempts,
        database_url="postgresql://u:p@127.0.0.1:5432/kline_test",
    )


def _wire_route_app(
    mock_srv: _MockAppleHttpsServer,
    settings: AppSettings,
    *,
    auth_repo: Optional[InMemoryAuthRepository] = None,
    scrypt_pool: Optional[BoundedScryptPool] = None,
    limiter: Optional[BoundedSlidingWindowRateLimiter] = None,
    enable_service: bool = True,
) -> tuple[TestClient, InMemoryAuthRepository, Optional[AppleAuthService]]:
    ar = auth_repo or InMemoryAuthRepository()
    lr = InMemoryLeaseRepository(auth_repo=ar)
    ar._lease_repo = lr
    svc = (
        AppleAuthService.from_settings(settings, ssl_context=mock_srv.client_ssl_context)
        if enable_service and settings.apple_auth_enabled
        else None
    )
    pool = scrypt_pool or BoundedScryptPool(max_workers=2, max_inflight=8)
    app.dependency_overrides[lease_routes.get_settings] = lambda: settings
    app.dependency_overrides[lease_routes.get_repository] = lambda: lr
    app.dependency_overrides[auth_routes.get_auth_repository] = lambda: ar
    app.dependency_overrides[auth_routes.get_scrypt_pool] = lambda: pool
    app.dependency_overrides[lease_routes.get_rate_limiter] = lambda: limiter
    app.dependency_overrides[auth_routes.get_apple_auth_service] = lambda: svc
    return TestClient(app), ar, svc


def teardown_function() -> None:
    app.dependency_overrides.clear()


def _issue_challenge(client: TestClient, purpose: str, headers: Optional[dict[str, str]] = None) -> str:
    resp = client.post("/auth/apple/challenge", json={"purpose": purpose}, headers=headers or {})
    assert resp.status_code == 200, resp.text
    assert resp.headers["cache-control"] == "no-store"
    data = resp.json()
    assert data["purpose"] == purpose
    assert data["expires_at"].endswith("Z")
    return data["nonce"]


def test_user_profile_linked_providers_and_passwordless_login_guard(tmp_path: Path) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, _ar, _svc = _wire_route_app(mock_srv, settings)

        # 1. Email-only register/login/refresh/me -> linked_providers == []
        reg = client.post(
            "/auth/register",
            json={"email": "email_only@example.com", "password": "Password123!"},
        )
        assert reg.status_code == 201
        assert reg.json()["user"]["linked_providers"] == []
        tok = reg.json()["tokens"]["access_token"]
        rt = reg.json()["tokens"]["refresh_token"]

        login = client.post(
            "/auth/login",
            json={"email": "email_only@example.com", "password": "Password123!"},
        )
        assert login.status_code == 200
        assert login.json()["user"]["linked_providers"] == []

        ref = client.post("/auth/refresh", json={"refresh_token": rt})
        assert ref.status_code == 200
        assert ref.json()["user"]["linked_providers"] == []

        me = client.get("/auth/me", headers={"Authorization": f"Bearer {tok}"})
        assert me.status_code == 200
        assert me.json()["user"]["linked_providers"] == []

        # 2. Passwordless Apple signup with email=None -> UserProfile.email is None & linked_providers=["apple"]
        nonce = _issue_challenge(client, "login")
        id_tok = mock_srv.sign_id_token(sub="sub-no-email", nonce=nonce, email=None)

        def _token_ok(form: dict[str, str]):
            ex_id = mock_srv.sign_id_token(sub="sub-no-email", aud=form["client_id"], email=None)
            return 200, {"refresh_token": "apple-rt-1", "id_token": ex_id}

        mock_srv.token_handler = _token_ok
        apple_res = client.post(
            "/auth/apple",
            json={"identity_token": id_tok, "authorization_code": "code-1", "display_name": "Apple Only"},
        )
        assert apple_res.status_code == 200, apple_res.text
        body = apple_res.json()
        assert body["user"]["email"] is None
        assert body["user"]["linked_providers"] == ["apple"]

        apple_me = client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {body['tokens']['access_token']}"},
        )
        assert apple_me.status_code == 200
        assert apple_me.json()["user"]["email"] is None
        assert apple_me.json()["user"]["linked_providers"] == ["apple"]

        # 3. Passwordless Apple user WITH an email still rejects /auth/login safely with 401
        nonce2 = _issue_challenge(client, "login")
        id_tok2 = mock_srv.sign_id_token(
            sub="sub-with-email", nonce=nonce2, email="apple_with_mail@example.com"
        )
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": "apple-rt-2",
                "id_token": mock_srv.sign_id_token(
                    sub="sub-with-email", aud=form["client_id"], email="apple_with_mail@example.com"
                ),
            },
        )
        res2 = client.post(
            "/auth/apple",
            json={"identity_token": id_tok2, "authorization_code": "code-2"},
        )
        assert res2.status_code == 200
        assert res2.json()["user"]["email"] == "apple_with_mail@example.com"
        bad_pw_login = client.post(
            "/auth/login",
            json={"email": "apple_with_mail@example.com", "password": "Password123!"},
        )
        assert bad_pw_login.status_code == 401
        assert bad_pw_login.json() == {"error": "invalid_credentials"}
    finally:
        mock_srv.close()


def test_apple_challenge_security_rate_limit_body_cap_and_legacy_compat(tmp_path: Path) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        # 1. Disabled -> 503
        s_off = _settings_for(mock_srv, apple_auth_enabled=False)
        client_off, _ar_off, _ = _wire_route_app(mock_srv, s_off, enable_service=False)
        assert client_off.post("/auth/apple/challenge", json={"purpose": "login"}).status_code == 503

        # 2. Link requires managed Bearer even when AUTH_MODE=legacy_compat (no anonymous fallback)
        s_compat = _settings_for(mock_srv, auth_mode="legacy_compat")
        client_compat, ar_compat, _ = _wire_route_app(mock_srv, s_compat)
        assert client_compat.post("/auth/apple/challenge", json={"purpose": "link"}).status_code == 401
        now_u = int(time.time())
        anon_tok = jwt.encode(
            {"sub": "anonymous_legacy_user", "iat": now_u, "exp": now_u + 300},
            VALID_SECRET,
            algorithm="HS256",
        )
        assert (
            client_compat.post(
                "/auth/apple/challenge",
                json={"purpose": "link"},
                headers={"Authorization": f"Bearer {anon_tok}"},
            ).status_code
            == 401
        )
        reg = client_compat.post(
            "/auth/register", json={"email": "u@example.com", "password": "Password123!"}
        )
        managed_tok = reg.json()["tokens"]["access_token"]
        assert (
            client_compat.post(
                "/auth/apple/challenge",
                json={"purpose": "link"},
                headers={"Authorization": f"Bearer {managed_tok}"},
            ).status_code
            == 200
        )

        # 3. IP Rate limit on login challenge + 64 KiB body cap (413)
        limiter = BoundedSlidingWindowRateLimiter(
            enabled=True,
            window_seconds=60,
            ip_max_requests=100,
            user_max_requests=100,
            auth_ip_max_requests=1,
            auth_email_max_requests=100,
            max_buckets=64,
        )
        s_rl = _settings_for(mock_srv, rate_limit_enabled=True, auth_rate_limit_ip_max_requests=1)
        client_rl, _ar_rl, _ = _wire_route_app(mock_srv, s_rl, limiter=limiter)
        assert client_rl.post("/auth/apple/challenge", json={"purpose": "login"}).status_code == 200
        r429 = client_rl.post("/auth/apple/challenge", json={"purpose": "login"})
        assert r429.status_code == 429
        assert r429.json() == {"error": "rate_limited"}

        big = b'{"purpose":"login","pad":"' + b"x" * 66000 + b'"}'
        r413 = client_compat.post(
            "/auth/apple/challenge",
            content=big,
            headers={"Content-Type": "application/json"},
        )
        assert r413.status_code == 413
        assert r413.json() == {"error": "payload_too_large"}
    finally:
        mock_srv.close()


def test_apple_auth_login_signup_validation_isolation_outage_and_handoff(tmp_path: Path) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, ar, svc = _wire_route_app(mock_srv, settings)
        assert svc is not None

        # Pre-existing email+password user with same email MUST NEVER auto-merge
        reg_pw = client.post(
            "/auth/register",
            json={"email": "shared@example.com", "password": "Password123!"},
        )
        assert reg_pw.status_code == 201
        pw_user_id = reg_pw.json()["user"]["user_id"]

        # 1. Missing authorization_code on first signup -> 422 (challenge already consumed atomically)
        n_no_code = _issue_challenge(client, "login")
        tok_no_code = mock_srv.sign_id_token(sub="sub-shared", nonce=n_no_code, email="shared@example.com")
        r422 = client.post("/auth/apple", json={"identity_token": tok_no_code})
        assert r422.status_code == 422

        # Replay of n_no_code -> 401 unauthorized
        r_rep = client.post(
            "/auth/apple",
            json={"identity_token": tok_no_code, "authorization_code": "code-x"},
        )
        assert r_rep.status_code == 401

        # 2. First signup succeeds, creates distinct user_id (no auto-merge with pw_user_id)
        n1 = _issue_challenge(client, "login")
        tok1 = mock_srv.sign_id_token(
            sub="sub-shared", aud="com.kline.app", nonce=n1, email="shared@example.com"
        )
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": f"rt-{form['client_id']}",
                "id_token": mock_srv.sign_id_token(
                    sub="sub-shared", aud=form["client_id"], nonce=n1, email="shared@example.com"
                ),
            },
        )
        r_signup = client.post(
            "/auth/apple",
            json={"identity_token": tok1, "authorization_code": "auth-code-1"},
        )
        assert r_signup.status_code == 200, r_signup.text
        apple_uid = r_signup.json()["user"]["user_id"]
        assert apple_uid != pw_user_id

        # 3. Repeat login on second audience without email & without authorization_code, then WITH authorization_code
        n2 = _issue_challenge(client, "login")
        tok2 = mock_srv.sign_id_token(sub="sub-shared", aud="com.kline.app", nonce=n2, email=None)
        r_relogin = client.post("/auth/apple", json={"identity_token": tok2})
        assert r_relogin.status_code == 200
        assert r_relogin.json()["user"]["user_id"] == apple_uid

        n3 = _issue_challenge(client, "login")
        tok3 = mock_srv.sign_id_token(sub="sub-shared", aud="com.kline.ipad", nonce=n3, email=None)
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": "rt-ipad",
                "id_token": mock_srv.sign_id_token(
                    sub="sub-shared", aud="com.kline.ipad", nonce=n3, email=None
                ),
            },
        )
        r_ipad = client.post(
            "/auth/apple",
            json={"identity_token": tok3, "authorization_code": "auth-code-ipad"},
        )
        assert r_ipad.status_code == 200
        ident = ar._identities_by_subject["sub-shared"]
        assert set(ident.revocation_credentials.keys()) == {"com.kline.app", "com.kline.ipad"}

        # 4. Invalid sig / wrong aud / list aud / expired / wrong purpose challenge -> 401
        n4 = _issue_challenge(client, "login")
        bad_rsa = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        for bad_tok in (
            mock_srv.sign_id_token(sub="sub-bad", nonce=n4, sign_key=bad_rsa),
            mock_srv.sign_id_token(sub="sub-bad", aud="com.evil.app", nonce=n4),
            mock_srv.sign_id_token(sub="sub-bad", aud=["com.kline.app"], nonce=n4),
            mock_srv.sign_id_token(sub="sub-bad", nonce=n4, exp_offset=-120),
        ):
            assert client.post("/auth/apple", json={"identity_token": bad_tok}).status_code == 401

        link_nonce = _issue_challenge(
            client, "link", headers={"Authorization": f"Bearer {reg_pw.json()['tokens']['access_token']}"}
        )
        tok_wrong_purpose = mock_srv.sign_id_token(sub="sub-bad", nonce=link_nonce)
        assert (
            client.post("/auth/apple", json={"identity_token": tok_wrong_purpose}).status_code == 401
        )

        # 5. Disabled Apple user -> 401
        ar._users[apple_uid].status = "disabled"
        n5 = _issue_challenge(client, "login")
        tok5 = mock_srv.sign_id_token(sub="sub-shared", nonce=n5)
        assert client.post("/auth/apple", json={"identity_token": tok5}).status_code == 401
        ar._users[apple_uid].status = "active"

        # 6. Upstream token endpoint outage -> 503
        n6 = _issue_challenge(client, "login")
        tok6 = mock_srv.sign_id_token(sub="sub-shared", nonce=n6)
        mock_srv.token_handler = lambda _form: (500, {"error": "server_error"})
        r503 = client.post(
            "/auth/apple",
            json={"identity_token": tok6, "authorization_code": "code-500"},
        )
        assert r503.status_code == 503

        # 7. Late-exchange deletion commits outbox handoff BEFORE returning 401
        mock_srv.revoke_calls.clear()

        def _delete_user_during_exchange(form: dict[str, str]):
            ar._users.pop(apple_uid, None)
            return 200, {
                "refresh_token": "rt-late-orphan",
                "id_token": mock_srv.sign_id_token(sub="sub-shared", aud=form["client_id"]),
            }

        mock_srv.token_handler = _delete_user_during_exchange
        mock_srv.revoke_handler = lambda _form: (503, {"error": "unavailable"})
        n7 = _issue_challenge(client, "login")
        tok7 = mock_srv.sign_id_token(sub="sub-shared", aud="com.kline.app", nonce=n7)
        r_late = client.post(
            "/auth/apple",
            json={"identity_token": tok7, "authorization_code": "code-late"},
        )
        assert r_late.status_code == 401
        assert len(mock_srv.revoke_calls) == 1
        assert len(ar._outbox) >= 1
    finally:
        mock_srv.close()


def test_apple_link_password_checks_required_auth_code_conflicts_and_handoff(tmp_path: Path) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv, auth_mode="legacy_compat")
        client, ar, _ = _wire_route_app(mock_srv, settings)

        # Register two managed password users + 1 anonymous token
        r1 = client.post("/auth/register", json={"email": "a@example.com", "password": "Password123!"})
        r2 = client.post("/auth/register", json={"email": "b@example.com", "password": "Password123!"})
        tok_a = r1.json()["tokens"]["access_token"]
        uid_a = r1.json()["user"]["user_id"]
        tok_b = r2.json()["tokens"]["access_token"]
        now_u = int(time.time())
        anon_tok = jwt.encode(
            {"sub": "anonymous_legacy_user", "iat": now_u, "exp": now_u + 300},
            VALID_SECRET,
            algorithm="HS256",
        )

        # 1. Anonymous / unauthenticated rejected
        assert (
            client.post(
                "/auth/apple/link",
                json={"password": "Password123!", "identity_token": "x", "authorization_code": "c"},
                headers={"Authorization": f"Bearer {anon_tok}"},
            ).status_code
            == 401
        )

        # 2. Missing authorization_code (including on relink) -> 422
        assert (
            client.post(
                "/auth/apple/link",
                json={"password": "Password123!", "identity_token": "x"},
                headers={"Authorization": f"Bearer {tok_a}"},
            ).status_code
            == 422
        )

        # 3. Wrong password -> 401 invalid_credentials (challenge NOT consumed before scrypt check? Wait: check!)
        n_link = _issue_challenge(client, "link", headers={"Authorization": f"Bearer {tok_a}"})
        id_tok = mock_srv.sign_id_token(sub="sub-link-a", nonce=n_link)
        r_bad_pw = client.post(
            "/auth/apple/link",
            json={"password": "WrongPassword!", "identity_token": id_tok, "authorization_code": "c1"},
            headers={"Authorization": f"Bearer {tok_a}"},
        )
        assert r_bad_pw.status_code == 401
        assert r_bad_pw.json() == {"error": "invalid_credentials"}

        # 4. Successful link with valid password + link challenge + exchange
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": f"rt-{form['client_id']}",
                "id_token": mock_srv.sign_id_token(sub="sub-link-a", aud=form["client_id"]),
            },
        )
        # Re-use n_link (because password failed BEFORE challenge consumption!)
        r_ok = client.post(
            "/auth/apple/link",
            json={"password": "Password123!", "identity_token": id_tok, "authorization_code": "c1"},
            headers={"Authorization": f"Bearer {tok_a}"},
        )
        assert r_ok.status_code == 200, r_ok.text
        assert r_ok.json()["user"]["linked_providers"] == ["apple"]

        # 5. Idempotent same-sub relink on second audience -> 200 merges credential
        n_link2 = _issue_challenge(client, "link", headers={"Authorization": f"Bearer {tok_a}"})
        id_tok2 = mock_srv.sign_id_token(sub="sub-link-a", aud="com.kline.ipad", nonce=n_link2)
        r_relink = client.post(
            "/auth/apple/link",
            json={"password": "Password123!", "identity_token": id_tok2, "authorization_code": "c2"},
            headers={"Authorization": f"Bearer {tok_a}"},
        )
        assert r_relink.status_code == 200
        assert set(ar._identities_by_subject["sub-link-a"].revocation_credentials.keys()) == {
            "com.kline.app",
            "com.kline.ipad",
        }

        # 6. Same-user different-sub -> 409 apple_identity_conflict
        n_diff = _issue_challenge(client, "link", headers={"Authorization": f"Bearer {tok_a}"})
        id_diff = mock_srv.sign_id_token(sub="sub-other", nonce=n_diff)
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": "rt-other",
                "id_token": mock_srv.sign_id_token(sub="sub-other", aud=form["client_id"]),
            },
        )
        r_diff = client.post(
            "/auth/apple/link",
            json={"password": "Password123!", "identity_token": id_diff, "authorization_code": "c3"},
            headers={"Authorization": f"Bearer {tok_a}"},
        )
        assert r_diff.status_code == 409
        assert r_diff.json() == {"error": "apple_identity_conflict"}

        # 7. Cross-user conflict (user B links sub-link-a) -> 409 apple_identity_conflict
        n_cross = _issue_challenge(client, "link", headers={"Authorization": f"Bearer {tok_b}"})
        id_cross = mock_srv.sign_id_token(sub="sub-link-a", nonce=n_cross)
        mock_srv.token_handler = lambda form: (
            200,
            {
                "refresh_token": "rt-cross",
                "id_token": mock_srv.sign_id_token(sub="sub-link-a", aud=form["client_id"]),
            },
        )
        r_cross = client.post(
            "/auth/apple/link",
            json={"password": "Password123!", "identity_token": id_cross, "authorization_code": "c4"},
            headers={"Authorization": f"Bearer {tok_b}"},
        )
        assert r_cross.status_code == 409
        assert r_cross.json() == {"error": "apple_identity_conflict"}

        # 8. Late-exchange deletion during link commits outbox handoff BEFORE returning 401
        n_late = _issue_challenge(client, "link", headers={"Authorization": f"Bearer {tok_a}"})
        id_late = mock_srv.sign_id_token(sub="sub-link-a", nonce=n_late)

        def _delete_during_link(form: dict[str, str]):
            ar._users.pop(uid_a, None)
            return 200, {
                "refresh_token": "rt-link-orphan",
                "id_token": mock_srv.sign_id_token(sub="sub-link-a", aud=form["client_id"]),
            }

        mock_srv.token_handler = _delete_during_link
        mock_srv.revoke_handler = lambda _form: (503, {"error": "unavailable"})
        r_late = client.post(
            "/auth/apple/link",
            json={"password": "Password123!", "identity_token": id_late, "authorization_code": "c5"},
            headers={"Authorization": f"Bearer {tok_a}"},
        )
        assert r_late.status_code == 401
        assert len(ar._outbox) >= 1
    finally:
        mock_srv.close()


def test_delete_account_status_mapping_worker_fence_win_and_disabled_pause(tmp_path: Path) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, ar, _ = _wire_route_app(mock_srv, settings)

        # 1. Email-only user -> 204 bodyless
        r_email = client.post("/auth/register", json={"email": "e@example.com", "password": "Password123!"})
        d_email = client.delete(
            "/auth/account",
            headers={
                "Authorization": f"Bearer {r_email.json()['tokens']['access_token']}",
                "X-Confirm-Account-Deletion": "DELETE",
            },
        )
        assert d_email.status_code == 204
        assert d_email.content == b""

        def _create_multi_aud_apple_user(sub: str) -> str:
            tok_resp: Optional[dict[str, Any]] = None
            for aud, code in (("com.kline.app", "c1"), ("com.kline.ipad", "c2")):
                n = _issue_challenge(client, "login")
                it = mock_srv.sign_id_token(sub=sub, aud=aud, nonce=n)
                mock_srv.token_handler = lambda form, s=sub, a=aud: (
                    200,
                    {
                        "refresh_token": f"rt-{s}-{a}",
                        "id_token": mock_srv.sign_id_token(sub=s, aud=form["client_id"]),
                    },
                )
                resp = client.post(
                    "/auth/apple",
                    json={"identity_token": it, "authorization_code": code},
                )
                assert resp.status_code == 200
                tok_resp = resp.json()
            assert tok_resp is not None
            return tok_resp["tokens"]["access_token"]

        # 2. All succeeded (200 / 204) -> 204 bodyless, ciphertexts scrubbed
        tok_all_ok = _create_multi_aud_apple_user("sub-del-ok")
        mock_srv.revoke_handler = lambda _form: (204, {})
        d_ok = client.delete(
            "/auth/account",
            headers={"Authorization": f"Bearer {tok_all_ok}", "X-Confirm-Account-Deletion": "DELETE"},
        )
        assert d_ok.status_code == 204
        assert d_ok.content == b""
        assert all(row.token_ciphertext is None and row.status == "succeeded" for row in ar._outbox.values())

        # 3. Mixed (1 dead_letter + 1 pending_retry) -> 202 pending_retry takes precedence
        ar._outbox.clear()
        tok_mixed = _create_multi_aud_apple_user("sub-del-mixed")
        mock_srv.revoke_handler = lambda form: (
            (400, {"error": "invalid_client"})
            if form["client_id"] == "com.kline.app"
            else (503, {"error": "temporarily_unavailable"})
        )
        d_mixed = client.delete(
            "/auth/account",
            headers={"Authorization": f"Bearer {tok_mixed}", "X-Confirm-Account-Deletion": "DELETE"},
        )
        assert d_mixed.status_code == 202
        body_mixed = d_mixed.json()
        assert body_mixed["account_deleted"] is True
        assert body_mixed["revocation_status"] == "pending_retry"
        assert len(body_mixed["outbox_ids"]) == 2

        # 4. All non-succeeded dead_letter (e.g. 1 succeeded + 1 dead_letter) -> 200 dead_letter
        ar._outbox.clear()
        tok_dl = _create_multi_aud_apple_user("sub-del-dl")
        mock_srv.revoke_handler = lambda form: (
            (200, {}) if form["client_id"] == "com.kline.app" else (400, {"error": "invalid_client"})
        )
        d_dl = client.delete(
            "/auth/account",
            headers={"Authorization": f"Bearer {tok_dl}", "X-Confirm-Account-Deletion": "DELETE"},
        )
        assert d_dl.status_code == 200
        body_dl = d_dl.json()
        assert body_dl["account_deleted"] is True
        assert body_dl["revocation_status"] == "dead_letter"
        assert len(body_dl["outbox_ids"]) == 2

        # 5. Concurrent worker wins fence while slow foreground hits 503 -> foreground returns 204
        ar._outbox.clear()
        n_single = _issue_challenge(client, "login")
        it_single = mock_srv.sign_id_token(sub="sub-fence", aud="com.kline.app", nonce=n_single)
        mock_srv.token_handler = lambda form: (
            200,
            {"refresh_token": "rt-fence", "id_token": mock_srv.sign_id_token(sub="sub-fence", aud=form["client_id"])},
        )
        tok_fence = client.post(
            "/auth/apple", json={"identity_token": it_single, "authorization_code": "c-f"}
        ).json()["tokens"]["access_token"]

        async def _fake_slow_deliver(repo, _svc, *, outbox_ids=None, **kwargs):
            # Simulate worker stealing expired lease & completing 'succeeded' while foreground fails
            assert outbox_ids and len(outbox_ids) == 1
            oid = outbox_ids[0]
            later = datetime.now(timezone.utc) + timedelta(seconds=120)
            claimed_fg = await repo.claim_apple_revocation_outbox_by_ids(
                outbox_ids, lease_seconds=1, max_attempts=8, now=datetime.now(timezone.utc)
            )
            claimed_bg = await repo.claim_apple_revocation_outbox_by_ids(
                outbox_ids, lease_seconds=30, max_attempts=8, now=later
            )
            assert len(claimed_fg) == 1 and len(claimed_bg) == 1
            assert (
                await repo.complete_apple_revocation_attempt(
                    oid,
                    lease_token=claimed_bg[0].lease_token,
                    new_status="succeeded",
                    http_status=200,
                    error_code=None,
                    next_retry_at=None,
                    now=later,
                )
            ) is True
            assert (
                await repo.complete_apple_revocation_attempt(
                    oid,
                    lease_token=claimed_fg[0].lease_token,
                    new_status="dead_letter",
                    http_status=400,
                    error_code="stale",
                    next_retry_at=None,
                    now=later,
                )
            ) is False
            return []

        orig_deliver = auth_routes.deliver_outbox_items
        auth_routes.deliver_outbox_items = _fake_slow_deliver
        try:
            d_fence = client.delete(
                "/auth/account",
                headers={"Authorization": f"Bearer {tok_fence}", "X-Confirm-Account-Deletion": "DELETE"},
            )
            assert d_fence.status_code == 204
        finally:
            auth_routes.deliver_outbox_items = orig_deliver

        # 6. APPLE_AUTH_ENABLED=false -> 202 pending_retry & attempt_count stays 0
        ar._outbox.clear()
        n_dis = _issue_challenge(client, "login")
        it_dis = mock_srv.sign_id_token(sub="sub-dis", aud="com.kline.app", nonce=n_dis)
        mock_srv.token_handler = lambda form: (
            200,
            {"refresh_token": "rt-dis", "id_token": mock_srv.sign_id_token(sub="sub-dis", aud=form["client_id"])},
        )
        tok_dis_resp = client.post(
            "/auth/apple", json={"identity_token": it_dis, "authorization_code": "c-d"}
        )
        assert tok_dis_resp.status_code == 200
        tok_dis = tok_dis_resp.json()["tokens"]["access_token"]
        s_off = _settings_for(mock_srv, apple_auth_enabled=False)
        app.dependency_overrides[lease_routes.get_settings] = lambda: s_off
        app.dependency_overrides[auth_routes.get_apple_auth_service] = lambda: None
        d_dis = client.delete(
            "/auth/account",
            headers={"Authorization": f"Bearer {tok_dis}", "X-Confirm-Account-Deletion": "DELETE"},
        )
        assert d_dis.status_code == 202
        dis_body = d_dis.json()
        assert dis_body["revocation_status"] == "pending_retry"
        assert all(row.attempt_count == 0 and row.status == "pending_retry" for row in ar._outbox.values())
    finally:
        mock_srv.close()


@pytest.mark.parametrize(
    "raw_payload",
    [
        pytest.param(b'{"v":' + (b"9" * 4500) + b"}", id="oversized_json_integer"),
        pytest.param((b"[" * 2000) + (b"]" * 2000), id="deep_json_recursion"),
    ],
)
def test_apple_auth_route_maps_upstream_json_limit_errors_to_503(
    tmp_path: Path,
    raw_payload: bytes,
) -> None:
    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, _ar, _ = _wire_route_app(mock_srv, settings)

        # 1. /auth/keys returns HTTP 200 with Python JSON limit payload -> 503 (never 500)
        mock_srv.jwks_raw_bytes = raw_payload
        n1 = _issue_challenge(client, "login")
        it1 = mock_srv.sign_id_token(sub="sub-json-jwks", nonce=n1)
        r1 = client.post(
            "/auth/apple",
            json={"identity_token": it1, "authorization_code": "code-1"},
        )
        assert r1.status_code == 503
        assert r1.json() == {"error": "service_unavailable"}

        # 2. /auth/keys succeeds, /auth/token returns HTTP 200 with Python JSON limit payload -> 503
        mock_srv.jwks_raw_bytes = None
        mock_srv.token_raw_bytes = raw_payload
        n2 = _issue_challenge(client, "login")
        it2 = mock_srv.sign_id_token(sub="sub-json-tok", nonce=n2)
        r2 = client.post(
            "/auth/apple",
            json={"identity_token": it2, "authorization_code": "code-2"},
        )
        assert r2.status_code == 503
        assert r2.json() == {"error": "service_unavailable"}
    finally:
        mock_srv.close()


@pytest.mark.parametrize(
    "header_bytes",
    [
        pytest.param((b"[" * 2000) + (b"]" * 2000), id="deep_jwt_header_recursion"),
        pytest.param(b'{"alg":"RS256","n":' + (b"9" * 4500) + b"}", id="oversized_jwt_header_int"),
    ],
)
def test_apple_auth_route_rejects_malformed_jwt_header_json_limits_with_401_no_jwks(
    tmp_path: Path,
    header_bytes: bytes,
) -> None:
    import base64

    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, _ar, _ = _wire_route_app(mock_srv, settings)
        hdr_b64 = base64.urlsafe_b64encode(header_bytes).rstrip(b"=").decode("ascii")
        crafted_jwt = f"{hdr_b64}.e30.c2ln"
        assert len(crafted_jwt) <= 16384
        r = client.post(
            "/auth/apple",
            json={"identity_token": crafted_jwt},
        )
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized"}
        assert mock_srv.jwks_calls == 0
    finally:
        mock_srv.close()


@pytest.mark.parametrize(
    "claims_bytes",
    [
        pytest.param(b'{"n":' + (b"9" * 4500) + b"}", id="oversized_jwt_claims_int"),
        pytest.param((b'{"a":' * 1200) + b"1" + (b"}" * 1200), id="deep_jwt_claims_recursion"),
    ],
)
def test_apple_auth_route_rejects_malformed_jwt_claims_json_limits_with_401(
    tmp_path: Path,
    claims_bytes: bytes,
) -> None:
    import base64
    from cryptography.hazmat.primitives import hashes as crypto_hashes
    from cryptography.hazmat.primitives.asymmetric import padding as crypto_padding

    mock_srv = _MockAppleHttpsServer(tmp_path)
    try:
        settings = _settings_for(mock_srv)
        client, _ar, _ = _wire_route_app(mock_srv, settings)
        header_bytes = json.dumps(
            {"alg": "RS256", "kid": mock_srv.rsa_kid}, separators=(",", ":")
        ).encode("utf-8")
        hdr_b64 = base64.urlsafe_b64encode(header_bytes).rstrip(b"=").decode("ascii")
        claims_b64 = base64.urlsafe_b64encode(claims_bytes).rstrip(b"=").decode("ascii")
        signing_input = f"{hdr_b64}.{claims_b64}".encode("ascii")
        sig = mock_srv.rsa_priv.sign(
            signing_input,
            crypto_padding.PKCS1v15(),
            crypto_hashes.SHA256(),
        )
        sig_b64 = base64.urlsafe_b64encode(sig).rstrip(b"=").decode("ascii")
        crafted_jwt = f"{hdr_b64}.{claims_b64}.{sig_b64}"
        assert len(crafted_jwt) <= 16384
        r = client.post(
            "/auth/apple",
            json={"identity_token": crafted_jwt},
        )
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized"}
    finally:
        mock_srv.close()
