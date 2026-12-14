# backend/tests/test_apple_auth.py
"""WP-B2 Task 4: AppleTokenCipher, SingleOriginHttpsClient & AppleAuthService unit/TLS tests."""
from __future__ import annotations

import base64
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import threading
import time
from typing import Any, Callable
import asyncio

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import NameOID
import jwt
import pytest


def _b64url_uint(val: int) -> str:
    raw = val.to_bytes((val.bit_length() + 7) // 8, "big")
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _rsa_jwk(public_key: rsa.RSAPublicKey, *, kid: str, alg: str | None = "RS256") -> dict[str, Any]:
    numbers = public_key.public_numbers()
    jwk: dict[str, Any] = {
        "kty": "RSA",
        "kid": kid,
        "use": "sig",
        "n": _b64url_uint(numbers.n),
        "e": _b64url_uint(numbers.e),
    }
    if alg is not None:
        jwk["alg"] = alg
    return jwk


@dataclass
class _TlsMaterial:
    ca_pem_path: Path
    server_cert_path: Path
    server_key_path: Path
    client_ssl_context: ssl.SSLContext
    server_ssl_context: ssl.SSLContext


def _build_local_tls(tmp_path: Path, *, dns_names: tuple[str, ...] = ("apple.local", "localhost")) -> _TlsMaterial:
    now = datetime.now(timezone.utc)
    ca_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    ca_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Kline Test CA")])
    ca_cert = (
        x509.CertificateBuilder()
        .subject_name(ca_name)
        .issuer_name(ca_name)
        .public_key(ca_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(hours=1))
        .not_valid_after(now + timedelta(days=2))
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .sign(ca_key, hashes.SHA256())
    )

    srv_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    srv_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, dns_names[0])])
    san_entries: list[x509.GeneralName] = [x509.DNSName(name) for name in dns_names]
    san_entries.append(x509.IPAddress(ipaddress.ip_address("127.0.0.1")))
    srv_cert = (
        x509.CertificateBuilder()
        .subject_name(srv_name)
        .issuer_name(ca_name)
        .public_key(srv_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(hours=1))
        .not_valid_after(now + timedelta(days=2))
        .add_extension(x509.SubjectAlternativeName(san_entries), critical=False)
        .sign(ca_key, hashes.SHA256())
    )

    ca_pem_path = tmp_path / "ca.pem"
    server_cert_path = tmp_path / "server.crt"
    server_key_path = tmp_path / "server.key"
    ca_pem_path.write_bytes(ca_cert.public_bytes(serialization.Encoding.PEM))
    server_cert_path.write_bytes(srv_cert.public_bytes(serialization.Encoding.PEM))
    server_key_path.write_bytes(
        srv_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        )
    )

    client_ctx = ssl.create_default_context(cafile=str(ca_pem_path))
    server_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server_ctx.load_cert_chain(certfile=str(server_cert_path), keyfile=str(server_key_path))
    return _TlsMaterial(
        ca_pem_path=ca_pem_path,
        server_cert_path=server_cert_path,
        server_key_path=server_key_path,
        client_ssl_context=client_ctx,
        server_ssl_context=server_ctx,
    )


class _StubHttpsServer:
    def __init__(
        self,
        tls: _TlsMaterial,
        handler: Callable[[str, str, dict[str, str], bytes], tuple[int, dict[str, str], bytes]],
    ) -> None:
        self._handler = handler
        self.requests: list[tuple[str, str, dict[str, str], bytes]] = []
        self._lock = threading.Lock()
        parent = self

        class _ReqHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: object) -> None:  # noqa: A002
                return

            def _handle(self) -> None:
                length = int(self.headers.get("Content-Length", "0") or "0")
                body = self.rfile.read(length) if length > 0 else b""
                hdrs = {k.lower(): v for k, v in self.headers.items()}
                with parent._lock:
                    parent.requests.append((self.command, self.path, hdrs, body))
                status, resp_headers, resp_body = parent._handler(
                    self.command, self.path, hdrs, body
                )
                self.send_response(status)
                has_len = any(k.lower() == "content-length" for k in resp_headers)
                has_te = any(k.lower() == "transfer-encoding" for k in resp_headers)
                for k, v in resp_headers.items():
                    self.send_header(k, v)
                if not has_len and not has_te and status != 204:
                    self.send_header("Content-Length", str(len(resp_body)))
                self.send_header("Connection", "close")
                self.end_headers()
                if status != 204 and resp_body:
                    if isinstance(resp_body, list):
                        for piece, delay in resp_body:
                            if delay:
                                time.sleep(delay)
                            self.wfile.write(piece)
                            self.wfile.flush()
                    else:
                        self.wfile.write(resp_body)

            def do_GET(self) -> None:  # noqa: N802
                self._handle()

            def do_POST(self) -> None:  # noqa: N802
                self._handle()

        self._httpd = ThreadingHTTPServer(("127.0.0.1", 0), _ReqHandler)
        self._httpd.socket = tls.server_ssl_context.wrap_socket(
            self._httpd.socket, server_side=True
        )
        self.port = int(self._httpd.server_address[1])
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    def __enter__(self) -> "_StubHttpsServer":
        self._thread.start()
        return self

    def __exit__(self, *args: object) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=2.0)


def _generate_p256_pem() -> tuple[ec.EllipticCurvePrivateKey, str]:
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("ascii")
    return key, pem


# ── 1. AppleTokenCipher ──────────────────────────────────────────────────────


def test_apple_token_cipher_rotation_aad_and_tamper() -> None:
    from app.apple_auth import AppleTokenCipher, AppleTokenDecryptionError

    cipher_v1 = AppleTokenCipher(
        keyring={
            "k1": b"1" * 32,
            "k2": b"2" * 32,
        },
        active_key_id="k1",
    )
    ct = cipher_v1.encrypt(
        "refresh-secret-token",
        user_id="usr_0123456789abcdef0123456789abcdef",
        apple_client_id="com.kline.app",
    )
    assert ct.startswith("v1:k1:")
    assert 44 <= len(ct) <= 8192

    # Key rotation: active key switches to k2 while k1 remains in keyring
    cipher_v2 = AppleTokenCipher(
        keyring={"k1": b"1" * 32, "k2": b"2" * 32},
        active_key_id="k2",
    )
    assert (
        cipher_v2.decrypt(
            ct,
            user_id="usr_0123456789abcdef0123456789abcdef",
            apple_client_id="com.kline.app",
        )
        == "refresh-secret-token"
    )

    # AAD mismatches fail closed
    with pytest.raises(AppleTokenDecryptionError):
        cipher_v2.decrypt(
            ct,
            user_id="usr_ffffffffffffffffffffffffffffffff",
            apple_client_id="com.kline.app",
        )
    with pytest.raises(AppleTokenDecryptionError):
        cipher_v2.decrypt(
            ct,
            user_id="usr_0123456789abcdef0123456789abcdef",
            apple_client_id="com.kline.web",
        )

    # Tampered tag/body & unknown KID & malformed envelope fail closed
    parts = ct.split(":")
    tampered = ":".join(parts[:-1] + [parts[-1][:-2] + ("AA" if parts[-1][-2:] != "AA" else "BB")])
    with pytest.raises(AppleTokenDecryptionError):
        cipher_v2.decrypt(
            tampered,
            user_id="usr_0123456789abcdef0123456789abcdef",
            apple_client_id="com.kline.app",
        )
    with pytest.raises(AppleTokenDecryptionError):
        cipher_v2.decrypt(
            "v1:unknown:" + parts[2] + ":" + parts[3],
            user_id="usr_0123456789abcdef0123456789abcdef",
            apple_client_id="com.kline.app",
        )
    with pytest.raises(AppleTokenDecryptionError):
        cipher_v2.decrypt(
            "plaintext-not-allowed",
            user_id="usr_0123456789abcdef0123456789abcdef",
            apple_client_id="com.kline.app",
        )


# ── 2. SingleOriginHttpsClient ───────────────────────────────────────────────


def test_single_origin_client_blocks_bad_schemes_redirects_and_oversize_bodies(
    tmp_path: Path,
) -> None:
    from app.apple_auth import (
        AppleTransportError,
        SingleOriginHttpsClient,
    )

    tls = _build_local_tls(tmp_path)

    with _StubHttpsServer(tls, lambda m, p, h, b: (200, {}, b"ok")) as forbidden_target:
        def main_handler(method: str, path: str, headers: dict[str, str], body: bytes):
            if path == "/cross-redirect":
                return 307, {"Location": f"https://127.0.0.1:{forbidden_target.port}/hit"}, b""
            if path == "/post-302":
                return 302, {"Location": "/dest"}, b""
            if path == "/post-307":
                return 307, {"Location": "/post-308"}, b""
            if path == "/post-308":
                return 308, {"Location": "/final"}, b""
            if path == "/final":
                return 200, {"Content-Type": "application/json"}, json.dumps(
                    {"method": method, "body": body.decode("utf-8")}
                ).encode("utf-8")
            if path == "/loop":
                return 307, {"Location": "/loop"}, b""
            if path == "/declared-huge":
                return 200, {"Content-Length": str(70 * 1024)}, b"x" * 100
            if path == "/chunked-ok":
                c1 = b"5\r\nhello\r\n"
                c2 = b"6\r\n world\r\n0\r\n\r\n"
                return 200, {"Transfer-Encoding": "chunked"}, [(c1, 0.0), (c2, 0.0)]
            if path == "/chunked-huge":
                part = b"a" * (33 * 1024)
                chunk = f"{len(part):x}\r\n".encode("ascii") + part + b"\r\n"
                return (
                    200,
                    {"Transfer-Encoding": "chunked"},
                    [(chunk, 0.0), (chunk, 0.0), (b"0\r\n\r\n", 0.0)],
                )
            if path == "/slow-drip":
                return (
                    200,
                    {"Transfer-Encoding": "chunked"},
                    [(b"1\r\na\r\n", 0.0), (b"1\r\nb\r\n0\r\n\r\n", 1.5)],
                )
            return 200, {}, b"{}"

        with _StubHttpsServer(tls, main_handler) as main_srv:
            origin = f"https://127.0.0.1:{main_srv.port}"
            client = SingleOriginHttpsClient(
                allowed_origin=origin,
                timeout_seconds=0.8,
                max_inflight=4,
                ssl_context=tls.client_ssl_context,
            )

            async def _run() -> None:
                # Bad scheme / userinfo / fragment / wrong origin rejected pre-dial
                for bad_url in (
                    f"http://127.0.0.1:{main_srv.port}/auth/keys",
                    f"https://user@127.0.0.1:{main_srv.port}/auth/keys",
                    f"https://127.0.0.1:{main_srv.port}/auth/keys#frag",
                    f"https://127.0.0.1:{forbidden_target.port}/auth/keys",
                ):
                    with pytest.raises(AppleTransportError):
                        await client.get_bytes(bad_url, max_bytes=64 * 1024)

                # Cross-origin redirect blocked BEFORE dialing target
                with pytest.raises(AppleTransportError):
                    await client.get_bytes(f"{origin}/cross-redirect", max_bytes=64 * 1024)
                assert forbidden_target.requests == []

                # POST 302 downgrade blocked
                with pytest.raises(AppleTransportError):
                    await client.post_form(f"{origin}/post-302", {"a": "1"}, max_bytes=64 * 1024)

                # POST 307/308 preserved up to 3 hops
                resp = await client.post_form(
                    f"{origin}/post-307", {"foo": "bar"}, max_bytes=64 * 1024
                )
                assert json.loads(resp.body) == {"method": "POST", "body": "foo=bar"}

                # Too many hops (> 3) rejected
                with pytest.raises(AppleTransportError):
                    await client.get_bytes(f"{origin}/loop", max_bytes=64 * 1024)

                # Body cap enforcement (64 KiB) + valid chunked + slow-drip timeout
                ok_chunked = await client.get_bytes(f"{origin}/chunked-ok", max_bytes=64 * 1024)
                assert ok_chunked.body == b"hello world"
                with pytest.raises(AppleTransportError):
                    await client.get_bytes(f"{origin}/declared-huge", max_bytes=64 * 1024)
                with pytest.raises(AppleTransportError):
                    await client.get_bytes(f"{origin}/chunked-huge", max_bytes=64 * 1024)
                from app.apple_auth import AppleTransportTimeoutError
                with pytest.raises(AppleTransportTimeoutError):
                    await client.get_bytes(f"{origin}/slow-drip", max_bytes=64 * 1024)

            asyncio.run(_run())


def test_single_origin_client_resolved_ip_dial_and_ssl_cert_file(tmp_path: Path, monkeypatch) -> None:
    from app.apple_auth import SingleOriginHttpsClient

    tls = _build_local_tls(tmp_path, dns_names=("apple.local",))

    def handler(method: str, path: str, headers: dict[str, str], body: bytes):
        return 200, {}, json.dumps({"host": headers.get("host")}).encode("utf-8")

    with _StubHttpsServer(tls, handler) as srv:
        origin = f"https://apple.local:{srv.port}"
        dns_calls: list[tuple[str, int]] = []

        def fake_dns(host: str, port: int) -> list[str]:
            dns_calls.append((host, port))
            return ["127.0.0.1"]

        # Fail if unguarded socket.getaddrinfo is called directly during dial
        monkeypatch.setattr(
            socket,
            "getaddrinfo",
            lambda *a, **kw: (_ for _ in ()).throw(AssertionError("unexpected getaddrinfo")),
        )
        monkeypatch.setenv("SSL_CERT_FILE", str(tls.ca_pem_path))

        # No explicit ssl_context passed: honors SSL_CERT_FILE
        client = SingleOriginHttpsClient(
            allowed_origin=origin,
            timeout_seconds=5.0,
            max_inflight=4,
            dns_lookup=fake_dns,
        )
        resp = asyncio.run(client.get_bytes(f"{origin}/auth/keys", max_bytes=256 * 1024))
        assert resp.status == 200
        assert dns_calls == [("apple.local", srv.port)]
        assert json.loads(resp.body)["host"] == f"apple.local:{srv.port}"


def test_single_origin_client_saturates_http_and_dns_separately_and_exits_promptly(
    tmp_path: Path,
) -> None:
    from app.apple_auth import (
        AppleTransportCapacityError,
        AppleTransportTimeoutError,
        SingleOriginHttpsClient,
    )

    tls = _build_local_tls(tmp_path)
    gate = threading.Event()
    entered = threading.Event()

    def slow_handler(method: str, path: str, headers: dict[str, str], body: bytes):
        if path == "/hold":
            entered.set()
            gate.wait(timeout=3.0)
        return 200, {}, b"ok"

    with _StubHttpsServer(tls, slow_handler) as srv:
        origin = f"https://127.0.0.1:{srv.port}"
        client = SingleOriginHttpsClient(
            allowed_origin=origin,
            timeout_seconds=2.0,
            max_inflight=1,
            ssl_context=tls.client_ssl_context,
        )

        async def _test_http_saturation() -> None:
            t1 = asyncio.create_task(client.get_bytes(f"{origin}/hold", max_bytes=64 * 1024))
            try:
                deadline = time.monotonic() + 3.0
                while not entered.is_set():
                    if t1.done():
                        await t1
                        raise AssertionError("slow_handler /hold finished without setting entered")
                    if time.monotonic() >= deadline:
                        raise AssertionError("server handler was never entered before deadline")
                    await asyncio.sleep(0.01)
                with pytest.raises(AppleTransportCapacityError):
                    await client.get_bytes(f"{origin}/fast", max_bytes=64 * 1024)
            finally:
                gate.set()
            res = await t1
            assert res.status == 200

        asyncio.run(_test_http_saturation())

    # Separate DNS saturation test using apple.local
    dns_release = threading.Event()
    dns_entered = threading.Event()

    def blocking_dns(host: str, port: int) -> list[str]:
        dns_entered.set()
        dns_release.wait(timeout=3.0)
        return ["127.0.0.1"]

    with _StubHttpsServer(tls, lambda m, p, h, b: (200, {}, b"ok")) as srv:
        origin = f"https://apple.local:{srv.port}"
        dns_client = SingleOriginHttpsClient(
            allowed_origin=origin,
            timeout_seconds=1.0,
            max_inflight=1,
            ssl_context=tls.client_ssl_context,
            dns_lookup=blocking_dns,
        )

        async def _test_dns_saturation() -> None:
            t_slow = asyncio.create_task(
                dns_client.get_bytes(f"{origin}/auth/keys", max_bytes=64 * 1024)
            )
            try:
                deadline = time.monotonic() + 3.0
                while not dns_entered.is_set():
                    if t_slow.done():
                        await t_slow
                        raise AssertionError("blocking_dns finished without setting dns_entered")
                    if time.monotonic() >= deadline:
                        raise AssertionError("dns handler was never entered before deadline")
                    await asyncio.sleep(0.01)
                with pytest.raises(AppleTransportCapacityError):
                    await dns_client.get_bytes(f"{origin}/auth/keys", max_bytes=64 * 1024)
                with pytest.raises(AppleTransportTimeoutError):
                    await t_slow
            finally:
                dns_release.set()
            await asyncio.sleep(0.05)
            resp = await dns_client.get_bytes(f"{origin}/auth/keys", max_bytes=64 * 1024)
            assert resp.status == 200

        asyncio.run(_test_dns_saturation())

    # Subprocess prompt exit under hung DNS thread
    backend_dir = Path(__file__).resolve().parents[1]
    script = (
        "import asyncio, threading\n"
        "from app.apple_auth import SingleOriginHttpsClient, AppleTransportTimeoutError\n"
        "def hung_dns(h, p):\n"
        "    threading.Event().wait(30.0)\n"
        "    return ['127.0.0.1']\n"
        "async def main():\n"
        "    c = SingleOriginHttpsClient(allowed_origin='https://apple.local', timeout_seconds=0.15, max_inflight=2, dns_lookup=hung_dns)\n"
        "    try:\n"
        "        await c.get_bytes('https://apple.local/auth/keys', max_bytes=65536)\n"
        "    except AppleTransportTimeoutError:\n"
        "        pass\n"
        "asyncio.run(main())\n"
    )
    t0 = time.monotonic()
    proc = subprocess.run(
        [sys.executable, "-c", script],
        cwd=str(backend_dir),
        capture_output=True,
        text=True,
        timeout=5.0,
    )
    elapsed = time.monotonic() - t0
    assert proc.returncode == 0, proc.stderr
    assert elapsed < 2.5


def test_single_origin_client_silent_tls_shutdown_does_not_exceed_deadline(
    tmp_path: Path,
) -> None:
    from app.apple_auth import (
        AppleTransportTimeoutError,
        SingleOriginHttpsClient,
    )

    tls = _build_local_tls(tmp_path)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(4)
    port = srv.getsockname()[1]
    hold_release = threading.Event()
    held_sockets: list[socket.socket] = []

    def _serve_silent_tls() -> None:
        # 1st connection: full Content-Length response, then holds open with NO TLS close_notify
        # 2nd connection: chunked headers then stalls completely mid-body with NO TLS close_notify
        for idx in range(2):
            conn_raw, _addr = srv.accept()
            tls_conn = tls.server_ssl_context.wrap_socket(conn_raw, server_side=True)
            held_sockets.append(tls_conn)
            tls_conn.recv(4096)
            if idx == 0:
                tls_conn.sendall(
                    b"HTTP/1.1 200 OK\r\n"
                    b"Content-Type: application/json\r\n"
                    b"Content-Length: 9\r\n"
                    b"Connection: close\r\n\r\n"
                    b'{"ok": 1}'
                )
            else:
                tls_conn.sendall(
                    b"HTTP/1.1 200 OK\r\n"
                    b"Content-Type: application/json\r\n"
                    b"Transfer-Encoding: chunked\r\n\r\n"
                )
        hold_release.wait(timeout=3.0)
        for s in held_sockets:
            try:
                s.close()
            except OSError:
                pass

    t = threading.Thread(target=_serve_silent_tls, daemon=True)
    t.start()
    try:
        origin = f"https://apple.local:{port}"
        client = SingleOriginHttpsClient(
            allowed_origin=origin,
            timeout_seconds=0.22,
            max_inflight=1,
            ssl_context=tls.client_ssl_context,
            dns_lookup=lambda _h, _p: ["127.0.0.1"],
        )

        async def _run() -> None:
            t0 = time.monotonic()
            resp = await client.get_bytes(f"{origin}/auth/keys", max_bytes=64 * 1024)
            elapsed_ok = time.monotonic() - t0
            assert resp.status == 200
            assert resp.body == b'{"ok": 1}'
            assert elapsed_ok < 0.20
            assert client.available_http_capacity() == 1

            t1 = time.monotonic()
            with pytest.raises(AppleTransportTimeoutError):
                await client.get_bytes(f"{origin}/auth/keys", max_bytes=64 * 1024)
            wait_cap = time.monotonic() + 0.25
            while client.available_http_capacity() < 1 and time.monotonic() < wait_cap:
                await asyncio.sleep(0.005)
            elapsed_timeout = time.monotonic() - t1
            assert elapsed_timeout < 0.45
            assert client.available_http_capacity() == 1

        asyncio.run(_run())
    finally:
        hold_release.set()
        srv.close()
        t.join(timeout=2.0)


# ── 3. AppleAuthService (RS256 JWKS, ES256 exchange, revoke taxonomy) ────────


def test_apple_auth_service_jwks_verification_rotation_exchange_and_revoke(
    tmp_path: Path,
) -> None:
    from app.apple_auth import (
        AppleAuthService,
        AppleTokenCipher,
        AppleTokenExchangeAuthError,
        AppleTokenInvalidError,
        AppleUpstreamUnavailableError,
        RevokeRetryableFailure,
        RevokeSucceeded,
        RevokeTerminalFailure,
    )

    tls = _build_local_tls(tmp_path)
    p256_priv, p256_pem = _generate_p256_pem()
    rsa_k1 = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    rsa_k2 = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    state: dict[str, Any] = {
        "jwks_keys": [_rsa_jwk(rsa_k1.public_key(), kid="rk1")],
        "jwks_fetches": 0,
        "token_status": 200,
        "token_body": {},
        "last_client_secret": None,
        "revoke_status": 200,
        "revoke_headers": {},
        "revoke_body": b"",
    }

    def apple_handler(method: str, path: str, headers: dict[str, str], body: bytes):
        if path == "/auth/keys":
            state["jwks_fetches"] += 1
            return 200, {"Content-Type": "application/json"}, json.dumps(
                {"keys": state["jwks_keys"]}
            ).encode("utf-8")
        if path == "/auth/token":
            from urllib.parse import parse_qs

            form = {k: v[0] for k, v in parse_qs(body.decode("utf-8")).items()}
            state["last_client_secret"] = form.get("client_secret")
            state["last_token_client_id"] = form.get("client_id")
            return (
                state["token_status"],
                {"Content-Type": "application/json"},
                json.dumps(state["token_body"]).encode("utf-8"),
            )
        if path == "/auth/revoke":
            return (
                state["revoke_status"],
                dict(state["revoke_headers"]),
                state["revoke_body"],
            )
        return 404, {}, b""

    with _StubHttpsServer(tls, apple_handler) as srv:
        origin = f"https://127.0.0.1:{srv.port}"
        cipher = AppleTokenCipher(keyring={"k1": b"a" * 32}, active_key_id="k1")
        service = AppleAuthService(
            issuer="https://appleid.apple.com",
            allowed_audiences=("com.kline.app", "com.kline.web"),
            team_id="TEAM123456",
            key_id="KEY1234567",
            private_key_pem=p256_pem,
            cipher=cipher,
            allowed_origin=origin,
            jwks_url=f"{origin}/auth/keys",
            token_url=f"{origin}/auth/token",
            revoke_url=f"{origin}/auth/revoke",
            jwks_cache_ttl_seconds=300,
            http_timeout_seconds=5,
            http_max_inflight=4,
            ssl_context=tls.client_ssl_context,
        )

        now = int(time.time())

        def _sign_apple_id_token(
            *,
            priv=rsa_k1,
            kid: str = "rk1",
            alg: str = "RS256",
            sub: str = "001234.abcdef.5678",
            aud: Any = "com.kline.app",
            iss: str = "https://appleid.apple.com",
            nonce: str | None = "nonce-123",
            exp_offset: int = 300,
            email: str | None = "hidden@privaterelay.appleid.com",
        ) -> str:
            claims: dict[str, Any] = {
                "iss": iss,
                "sub": sub,
                "aud": aud,
                "iat": now,
                "exp": now + exp_offset,
            }
            if nonce is not None:
                claims["nonce"] = nonce
            if email is not None:
                claims["email"] = email
            return jwt.encode(claims, priv, algorithm=alg, headers={"kid": kid})

        async def _run() -> None:
            # Valid verification (with and without caller-supplied expected_nonce)
            id_tok = _sign_apple_id_token()
            verified = await service.verify_identity_token(id_tok, expected_nonce="nonce-123")
            assert verified.subject == "001234.abcdef.5678"
            assert verified.audience == "com.kline.app"
            assert verified.nonce == "nonce-123"
            assert verified.email == "hidden@privaterelay.appleid.com"
            assert state["jwks_fetches"] == 1

            verified_extract = await service.verify_identity_token(id_tok)
            assert verified_extract.nonce == "nonce-123"
            assert service.available_http_capacity() == 4

            # Cached JWKS hit
            await service.verify_identity_token(id_tok, expected_nonce="nonce-123")
            assert state["jwks_fetches"] == 1

            # Array aud MUST fail closed even if allowed audience is present
            list_aud_tok = _sign_apple_id_token(aud=["com.kline.app"])
            with pytest.raises(AppleTokenInvalidError):
                await service.verify_identity_token(list_aud_tok, expected_nonce="nonce-123")

            # Wrong iss / aud / exp / nonce / signature / ES256 alg
            for bad_tok in (
                _sign_apple_id_token(iss="https://evil.example.com"),
                _sign_apple_id_token(aud="com.other.app"),
                _sign_apple_id_token(exp_offset=-120),
                _sign_apple_id_token(nonce="wrong-nonce"),
                _sign_apple_id_token(nonce=None),
                _sign_apple_id_token(priv=rsa_k2, kid="rk1"),
                jwt.encode(
                    {"iss": "https://appleid.apple.com", "sub": "s", "aud": "com.kline.app", "iat": now, "exp": now + 300, "nonce": "nonce-123"},
                    p256_priv,
                    algorithm="ES256",
                    headers={"kid": "rk1"},
                ),
            ):
                with pytest.raises(AppleTokenInvalidError):
                    await service.verify_identity_token(bad_tok, expected_nonce="nonce-123")

            # Unknown kid -> forced single refresh (new key rk2 succeeds)
            state["jwks_keys"] = [_rsa_jwk(rsa_k2.public_key(), kid="rk2")]
            rk2_tok = _sign_apple_id_token(priv=rsa_k2, kid="rk2")
            verified2 = await service.verify_identity_token(rk2_tok, expected_nonce="nonce-123")
            assert verified2.subject == "001234.abcdef.5678"
            assert state["jwks_fetches"] == 2

            # Unknown kid cooldown prevents storming upstream within 30s
            rk3_tok = _sign_apple_id_token(priv=rsa_k2, kid="rk3-missing")
            with pytest.raises(AppleTokenInvalidError):
                await service.verify_identity_token(rk3_tok, expected_nonce="nonce-123")
            assert state["jwks_fetches"] == 2

            # Authorization code exchange verifies ES256 client_secret & subject-bound id_token
            exchange_id_tok = _sign_apple_id_token(
                priv=rsa_k2, kid="rk2", aud="com.kline.app", nonce="nonce-123"
            )
            state["token_status"] = 200
            state["token_body"] = {
                "refresh_token": "apple-rt-1",
                "id_token": exchange_id_tok,
                "token_type": "Bearer",
            }
            exchanged = await service.exchange_authorization_code(
                "code-123",
                client_id="com.kline.app",
                expected_subject="001234.abcdef.5678",
                expected_nonce="nonce-123",
            )
            assert exchanged.refresh_token == "apple-rt-1"
            assert exchanged.subject == "001234.abcdef.5678"
            cs_claims = jwt.decode(
                state["last_client_secret"],
                p256_priv.public_key(),
                algorithms=["ES256"],
                audience="https://appleid.apple.com",
                issuer="TEAM123456",
            )
            assert cs_claims["sub"] == "com.kline.app"
            assert cs_claims["exp"] - cs_claims["iat"] <= 300

            # Code-swap / missing id_token / array aud / subject mismatch -> AppleTokenExchangeAuthError (401)
            for bad_payload in (
                {"refresh_token": "apple-rt-2"},
                {
                    "refresh_token": "apple-rt-2",
                    "id_token": _sign_apple_id_token(priv=rsa_k2, kid="rk2", sub="other-sub", aud="com.kline.app", nonce="nonce-123"),
                },
                {
                    "refresh_token": "apple-rt-2",
                    "id_token": _sign_apple_id_token(priv=rsa_k2, kid="rk2", aud="com.kline.web", nonce="nonce-123"),
                },
                {
                    "refresh_token": "apple-rt-2",
                    "id_token": _sign_apple_id_token(priv=rsa_k2, kid="rk2", aud=["com.kline.app"], nonce="nonce-123"),
                },
            ):
                state["token_status"] = 200
                state["token_body"] = bad_payload
                with pytest.raises(AppleTokenExchangeAuthError):
                    await service.exchange_authorization_code(
                        "code-bad",
                        client_id="com.kline.app",
                        expected_subject="001234.abcdef.5678",
                        expected_nonce="nonce-123",
                    )

            state["token_status"] = 503
            state["token_body"] = {"error": "temporarily_unavailable"}
            with pytest.raises(AppleUpstreamUnavailableError):
                await service.exchange_authorization_code(
                    "code-503",
                    client_id="com.kline.app",
                    expected_subject="001234.abcdef.5678",
                )

            # Revoke taxonomy
            for ok_status in (200, 202, 204):
                state["revoke_status"] = ok_status
                state["revoke_headers"] = {}
                state["revoke_body"] = b""
                assert isinstance(
                    await service.revoke_refresh_token("apple-rt-1", client_id="com.kline.app"),
                    RevokeSucceeded,
                )

            state["revoke_status"] = 201
            assert isinstance(
                await service.revoke_refresh_token("apple-rt-1", client_id="com.kline.app"),
                RevokeRetryableFailure,
            )

            state["revoke_status"] = 429
            state["revoke_headers"] = {"Retry-After": "99999"}
            r_429 = await service.revoke_refresh_token("apple-rt-1", client_id="com.kline.app")
            assert isinstance(r_429, RevokeRetryableFailure)
            assert r_429.http_status == 429
            assert r_429.retry_after_seconds == 3600

            state["revoke_status"] = 400
            state["revoke_headers"] = {"Content-Type": "application/json"}
            state["revoke_body"] = b'{"error":"invalid_client"}'
            r_400 = await service.revoke_refresh_token("apple-rt-1", client_id="com.kline.app")
            assert isinstance(r_400, RevokeTerminalFailure)
            assert r_400.http_status == 400
            assert r_400.error_code == "invalid_client"

        asyncio.run(_run())


def test_single_origin_client_cancels_stalled_tls_handshake_and_releases_slot_after_exit(
    tmp_path: Path,
) -> None:
    from app.apple_auth import SingleOriginHttpsClient

    async def _run() -> None:
        tls_mat = _build_local_tls(tmp_path)
        accepted = threading.Event()
        eof_seen = threading.Event()
        srv_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv_sock.bind(("127.0.0.1", 0))
        srv_sock.listen(1)
        port = srv_sock.getsockname()[1]

        def _stall_server() -> None:
            conn, _addr = srv_sock.accept()
            accepted.set()
            try:
                conn.settimeout(3.0)
                while True:
                    data = conn.recv(1024)
                    if not data:
                        eof_seen.set()
                        break
            except OSError:
                eof_seen.set()
            finally:
                try:
                    conn.close()
                except OSError:
                    pass

        srv_thread = threading.Thread(target=_stall_server, daemon=True)
        srv_thread.start()
        try:
            client = SingleOriginHttpsClient(
                allowed_origin=f"https://127.0.0.1:{port}",
                timeout_seconds=10.0,
                max_inflight=1,
                ssl_context=tls_mat.client_ssl_context,
            )
            task = asyncio.create_task(client.get_bytes(f"https://127.0.0.1:{port}/auth/keys"))
            deadline_wait = time.monotonic() + 2.0
            while not accepted.is_set() and time.monotonic() < deadline_wait:
                await asyncio.sleep(0.01)
            assert accepted.is_set()
            assert client.available_http_capacity() == 0

            cancel_start = time.monotonic()
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            assert time.monotonic() - cancel_start < 1.0

            wait_release = time.monotonic() + 1.0
            while client.available_http_capacity() < 1 and time.monotonic() < wait_release:
                await asyncio.sleep(0.01)
            assert client.available_http_capacity() == 1
            assert eof_seen.wait(timeout=1.0)
        finally:
            try:
                srv_sock.close()
            except OSError:
                pass
            srv_thread.join(timeout=2.0)

    asyncio.run(_run())


def test_truncated_revoke_response_is_retryable_and_retains_outbox_ciphertext(
    tmp_path: Path,
) -> None:
    from uuid import uuid4
    from app.apple_auth import AppleAuthService, AppleTokenCipher
    from app.apple_outbox import deliver_outbox_items
    from app.auth_repo import InMemoryAuthRepository

    async def _run() -> None:
        tls_mat = _build_local_tls(tmp_path)
        srv_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv_sock.bind(("127.0.0.1", 0))
        srv_sock.listen(1)
        port = srv_sock.getsockname()[1]

        def _truncated_tls_server() -> None:
            try:
                raw_conn, _addr = srv_sock.accept()
            except OSError:
                return
            tls_conn = None
            try:
                tls_conn = tls_mat.server_ssl_context.wrap_socket(raw_conn, server_side=True)
                tls_conn.settimeout(3.0)
                buf = b""
                while b"\r\n\r\n" not in buf:
                    chunk = tls_conn.recv(4096)
                    if not chunk:
                        return
                    buf += chunk
                headers_part = buf.split(b"\r\n\r\n", 1)[0].decode("ascii", errors="ignore")
                content_len = 0
                for line in headers_part.split("\r\n")[1:]:
                    if line.lower().startswith("content-length:"):
                        content_len = int(line.split(":", 1)[1].strip())
                already = len(buf.split(b"\r\n\r\n", 1)[1])
                while already < content_len:
                    chunk = tls_conn.recv(4096)
                    if not chunk:
                        break
                    already += len(chunk)
                tls_conn.sendall(
                    b"HTTP/1.1 200 OK\r\n"
                    b"Content-Type: application/json\r\n"
                    b"Content-Length: 64\r\n"
                    b"Connection: close\r\n\r\n"
                    b"12345678"
                )
            finally:
                for s in (tls_conn, raw_conn):
                    if s is not None:
                        try:
                            s.close()
                        except OSError:
                            pass

        srv_thread = threading.Thread(target=_truncated_tls_server, daemon=True)
        srv_thread.start()
        try:
            now = datetime(2026, 12, 14, 16, 0, 0, tzinfo=timezone.utc)
            p256_priv = ec.generate_private_key(ec.SECP256R1())
            p256_pem = p256_priv.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            ).decode("ascii")
            cipher = AppleTokenCipher(keyring={"k1": b"\x22" * 32}, active_key_id="k1")
            svc = AppleAuthService(
                issuer="https://appleid.apple.com",
                allowed_audiences=("com.kline.app",),
                team_id="TEAM123456",
                key_id="KEY1234567",
                private_key_pem=p256_pem,
                cipher=cipher,
                allowed_origin=f"https://127.0.0.1:{port}",
                jwks_url=f"https://127.0.0.1:{port}/auth/keys",
                token_url=f"https://127.0.0.1:{port}/auth/token",
                revoke_url=f"https://127.0.0.1:{port}/auth/revoke",
                jwks_cache_ttl_seconds=300,
                http_timeout_seconds=3,
                http_max_inflight=2,
                ssl_context=tls_mat.client_ssl_context,
            )
            repo = InMemoryAuthRepository()
            cand_uid = f"usr_{uuid4().hex}"
            ct = cipher.encrypt("rt-truncate-test", user_id=cand_uid, apple_client_id="com.kline.app")
            auth_res = await repo.authenticate_or_create_apple_user(
                provider_subject="sub-truncate-1",
                apple_client_id="com.kline.app",
                email=None,
                display_name="Truncate",
                known_user_id=None,
                candidate_new_user_id=cand_uid,
                encrypted_refresh_token=ct,
                refresh_ttl_seconds=3600,
                now=now,
            )
            oids = await repo.delete_user_account_and_enqueue_apple_revocations(
                auth_res.user.user_id, now=now
            )
            assert len(oids) == 1
            results = await deliver_outbox_items(
                repo, svc, outbox_ids=oids, enabled=True, max_attempts=8, now_fn=lambda: now
            )
            assert len(results) == 1
            assert results[0].final_status == "pending_retry"
            row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
            assert row.status == "pending_retry"
            assert row.last_error_code == "upstream_transport_error"
            assert row.token_ciphertext is not None
            assert (
                cipher.decrypt(
                    row.token_ciphertext,
                    user_id=auth_res.user.user_id,
                    apple_client_id="com.kline.app",
                )
                == "rt-truncate-test"
            )
        finally:
            try:
                srv_sock.close()
            except OSError:
                pass
            srv_thread.join(timeout=2.0)

    asyncio.run(_run())


def _run_raw_tls_outbox_sequence(
    tmp_path: Path,
    *,
    responses: Sequence[Callable[[int], tuple[bytes, bool]]],
    tokens: Sequence[str],
) -> tuple[list[Any], dict[Any, Any], Any]:
    """Serve scripted raw TLS responses to a single concurrent deliver_outbox_items batch."""
    from urllib.parse import parse_qs
    from uuid import uuid4
    from app.apple_auth import AppleAuthService, AppleTokenCipher
    from app.apple_outbox import deliver_outbox_items
    from app.auth_repo import InMemoryAuthRepository

    async def _run() -> tuple[list[Any], dict[Any, Any], Any]:
        tls_mat = _build_local_tls(tmp_path)
        srv_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv_sock.bind(("127.0.0.1", 0))
        srv_sock.listen(max(8, len(responses) + 2))
        port = srv_sock.getsockname()[1]
        scripted_by_token = {tok: fn(port) for tok, fn in zip(tokens, responses, strict=True)}
        conn_threads: list[threading.Thread] = []

        def _handle_conn(raw_conn: socket.socket) -> None:
            tls_conn = None
            clean_tls_close = True
            try:
                tls_conn = tls_mat.server_ssl_context.wrap_socket(raw_conn, server_side=True)
                tls_conn.settimeout(3.0)
                buf = b""
                while b"\r\n\r\n" not in buf:
                    chunk = tls_conn.recv(4096)
                    if not chunk:
                        break
                    buf += chunk
                body_bytes = b""
                if b"\r\n\r\n" in buf:
                    raw_head, body_part = buf.split(b"\r\n\r\n", 1)
                    headers_part = raw_head.decode("ascii", errors="ignore")
                    content_len = 0
                    for line in headers_part.split("\r\n")[1:]:
                        if line.lower().startswith("content-length:"):
                            content_len = int(line.split(":", 1)[1].strip())
                    body_buf = bytearray(body_part)
                    while len(body_buf) < content_len:
                        chunk = tls_conn.recv(4096)
                        if not chunk:
                            break
                        body_buf.extend(chunk)
                    body_bytes = bytes(body_buf[:content_len])
                form = parse_qs(body_bytes.decode("utf-8", errors="ignore"), keep_blank_values=True)
                tok = (form.get("token") or [""])[0]
                payload, clean_tls_close = scripted_by_token[tok]
                tls_conn.sendall(payload)
                if clean_tls_close:
                    try:
                        tls_conn.unwrap()
                    except OSError:
                        pass
            finally:
                # Abrupt close skips tls_conn.unwrap() so suppress_ragged_eofs=False fires SSLEOFError
                for s in ((tls_conn, raw_conn) if clean_tls_close else (raw_conn, tls_conn)):
                    if s is not None:
                        try:
                            s.close()
                        except OSError:
                            pass

        def _serve() -> None:
            for _ in range(len(tokens)):
                try:
                    raw_conn, _addr = srv_sock.accept()
                except OSError:
                    break
                t = threading.Thread(target=_handle_conn, args=(raw_conn,), daemon=True)
                t.start()
                conn_threads.append(t)

        srv_thread = threading.Thread(target=_serve, daemon=True)
        srv_thread.start()
        try:
            now = datetime(2026, 12, 14, 16, 5, 0, tzinfo=timezone.utc)
            p256_priv = ec.generate_private_key(ec.SECP256R1())
            p256_pem = p256_priv.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            ).decode("ascii")
            cipher = AppleTokenCipher(keyring={"k1": b"\x22" * 32}, active_key_id="k1")
            svc = AppleAuthService(
                issuer="https://appleid.apple.com",
                allowed_audiences=tuple(f"com.kline.app.{i}" for i in range(len(tokens))),
                team_id="TEAM123456",
                key_id="KEY1234567",
                private_key_pem=p256_pem,
                cipher=cipher,
                allowed_origin=f"https://127.0.0.1:{port}",
                jwks_url=f"https://127.0.0.1:{port}/auth/keys",
                token_url=f"https://127.0.0.1:{port}/auth/token",
                revoke_url=f"https://127.0.0.1:{port}/auth/revoke",
                jwks_cache_ttl_seconds=300,
                http_timeout_seconds=3,
                http_max_inflight=max(8, len(tokens)),
                ssl_context=tls_mat.client_ssl_context,
            )
            repo = InMemoryAuthRepository()
            cand_uid = f"usr_{uuid4().hex}"
            for i, tok in enumerate(tokens):
                client_id = f"com.kline.app.{i}"
                ct = cipher.encrypt(tok, user_id=cand_uid, apple_client_id=client_id)
                if i == 0:
                    auth_res = await repo.authenticate_or_create_apple_user(
                        provider_subject="sub-raw-tls-seq",
                        apple_client_id=client_id,
                        email=None,
                        display_name="RawTlsSeq",
                        known_user_id=None,
                        candidate_new_user_id=cand_uid,
                        encrypted_refresh_token=ct,
                        refresh_ttl_seconds=3600,
                        now=now,
                    )
                    cand_uid = auth_res.user.user_id
                else:
                    await repo.authenticate_or_create_apple_user(
                        provider_subject="sub-raw-tls-seq",
                        apple_client_id=client_id,
                        email=None,
                        display_name="RawTlsSeq",
                        known_user_id=cand_uid,
                        candidate_new_user_id=None,
                        encrypted_refresh_token=ct,
                        refresh_ttl_seconds=3600,
                        now=now,
                    )
            oids = await repo.delete_user_account_and_enqueue_apple_revocations(cand_uid, now=now)
            assert len(oids) == len(tokens)
            # Single concurrent worker batch: every item runs via asyncio.create_task together
            results = await deliver_outbox_items(
                repo, svc, outbox_ids=oids, enabled=True, max_attempts=8, now_fn=lambda: now
            )
            rows = await repo.get_apple_revocation_outbox_statuses(oids)
            return results, rows, cipher
        finally:
            try:
                srv_sock.close()
            except OSError:
                pass
            srv_thread.join(timeout=2.0)
            for t in conn_threads:
                t.join(timeout=2.0)

    return asyncio.run(_run())


@pytest.mark.parametrize(
    "payload,clean_tls_close",
    [
        pytest.param(
            b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"partial\":",
            False,
            id="close_delimited_200_abrupt_eof",
        ),
        pytest.param(
            b"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"error\":\"",
            False,
            id="close_delimited_400_abrupt_eof",
        ),
        pytest.param(
            b"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 64\r\nConnection: close\r\n\r\n{\"error\":",
            True,
            id="content_length_400_truncated",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: xchunked\r\nConnection: close\r\n\r\n4\r\ntest\r\n0\r\n\r\n",
            True,
            id="unsupported_transfer_encoding",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 4\r\nConnection: close\r\n\r\n4\r\ntest\r\n0\r\n\r\n",
            True,
            id="ambiguous_te_and_cl",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nab",
            True,
            id="incomplete_chunked_200",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\ntest\r\n0\r\n",
            True,
            id="incomplete_chunked_trailer_no_final_crlf",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\ntest\r\n0\r\nX-Checksum: abc\r\n",
            True,
            id="incomplete_chunked_trailer_with_header_no_final_crlf",
        ),
        pytest.param(
            b"HTTP/1.1 204 No Content\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n",
            True,
            id="invalid_204_with_transfer_encoding",
        ),
        pytest.param(
            b"HTTP/1.1 204 No Content\r\nContent-Length: 5\r\nConnection: close\r\n\r\n",
            True,
            id="invalid_204_with_nonzero_content_length",
        ),
        pytest.param(
            b"HTTP/1.1 777 Weird\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="out_of_range_http_777",
        ),
        pytest.param(
            b"HTTP/1.1 204 No Content\r\nConnection: close\r\n",
            True,
            id="truncated_204_headers_eof_without_blank_crlf",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4\r\ntest\r\n0\r\nnot-a-header\r\n\r\n",
            True,
            id="malformed_chunked_trailer_line",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nConnection: close\r\n X-Folded: obs\r\nContent-Length: 0\r\n\r\n",
            True,
            id="obs_fold_response_header",
        ),
        pytest.param(
            b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n\r\n",
            True,
            id="reject_101_switching_protocols",
        ),
        pytest.param(
            b"HTTP/1.1 100 Continue\r\n",
            True,
            id="truncated_100_continue_headers_eof",
        ),
        pytest.param(
            (b"HTTP/1.1 100 Continue\r\n\r\n" * 5)
            + b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="too_many_1xx_informational_responses",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4;bad ext\r\ntest\r\n0\r\n\r\n",
            True,
            id="malformed_chunk_ext_space_in_name",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4;\r\ntest\r\n0\r\n\r\n",
            True,
            id="malformed_chunk_ext_empty_after_semicolon",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b'4;k="unterminated\r\ntest\r\n0\r\n\r\n',
            True,
            id="malformed_chunk_ext_unterminated_quote",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4;k=\r\ntest\r\n0\r\n\r\n",
            True,
            id="malformed_chunk_ext_missing_value",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4 trailing\r\ntest\r\n0\r\n\r\n",
            True,
            id="malformed_chunk_size_trailing_garbage",
        ),
        pytest.param(
            b"HTTP/1.1 100 Continue\r\nContent-Length: 0\r\n\r\n"
            b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n",
            True,
            id="invalid_100_with_content_length",
        ),
        pytest.param(
            b"HTTP/1.1 103 Early Hints\r\nTransfer-Encoding: chunked\r\n\r\n"
            b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="invalid_103_with_transfer_encoding",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4;fin \r\ntest\r\n0\r\n\r\n",
            True,
            id="malformed_data_chunk_ext_trailing_space",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"4\r\ntest\r\n0;fin\t\r\n\r\n",
            True,
            id="malformed_final_chunk_ext_trailing_tab",
        ),
        pytest.param(
            b"HTTP/1.0 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n",
            True,
            id="http10_chunked_200",
        ),
        pytest.param(
            b"HTTP/1.0 202 Accepted\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n",
            True,
            id="http10_chunked_202",
        ),
        pytest.param(
            b"HTTP/1.0 100 Continue\r\n\r\n"
            b"HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="http10_100_then_200",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\x00bad\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="status_reason_nul",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"0\r\nTransfer-Encoding: chunked\r\n\r\n",
            True,
            id="chunked_trailer_transfer_encoding",
        ),
        pytest.param(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            b"0\r\nContent-Length: 0\r\n\r\n",
            True,
            id="chunked_trailer_content_length",
        ),
        pytest.param(
            b"HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="invalid_204_with_zero_content_length",
        ),
        pytest.param(
            b"HTTP/1.1 200\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            True,
            id="status_line_missing_reason_separator",
        ),
    ],
)
def test_truncated_and_invalid_framing_responses_stay_pending_retry_with_ciphertext(
    tmp_path: Path,
    payload: bytes,
    clean_tls_close: bool,
) -> None:
    results, rows, cipher = _run_raw_tls_outbox_sequence(
        tmp_path,
        responses=[lambda _port: (payload, clean_tls_close)],
        tokens=["rt-framing-check"],
    )
    assert len(results) == 1
    assert results[0].final_status == "pending_retry"
    row = next(iter(rows.values()))
    assert row.status == "pending_retry"
    assert row.last_http_status is None
    assert row.last_error_code == "upstream_transport_error"
    assert row.token_ciphertext is not None
    assert (
        cipher.decrypt(
            row.token_ciphertext,
            user_id=row.user_id,
            apple_client_id=row.apple_client_id,
        )
        == "rt-framing-check"
    )


def test_valid_204_and_complete_chunked_200_with_trailer_confirm_succeeded(
    tmp_path: Path,
) -> None:
    results, rows, _cipher = _run_raw_tls_outbox_sequence(
        tmp_path,
        responses=[
            lambda _p: (b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n", True),
            lambda _p: (
                b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                b"4\r\ntest\r\n0\r\nX-Trailer: ok\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 100 Continue\r\n\r\n"
                b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 103 Early Hints\r\nLink: </x>; rel=preload\r\n\r\n"
                b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                b'4;foo=bar;baz="a\\"b"\r\ntest\r\n0;fin\r\n\r\n',
                True,
            ),
            lambda _p: (b"HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", True),
            lambda _p: (b"HTTP/1.1 200 \r\nContent-Length: 0\r\nConnection: close\r\n\r\n", True),
        ],
        tokens=[
            "rt-valid-204",
            "rt-valid-chunked-200",
            "rt-100-then-204",
            "rt-103-then-chunk-ext-200",
            "rt-valid-http10-200",
            "rt-valid-empty-reason-200",
        ],
    )
    by_client = {rows[r.outbox_id].apple_client_id: (r, rows[r.outbox_id]) for r in results}
    assert by_client["com.kline.app.0"][0].final_status == "succeeded"
    assert by_client["com.kline.app.0"][1].last_http_status == 204
    assert by_client["com.kline.app.0"][1].token_ciphertext is None
    assert by_client["com.kline.app.1"][0].final_status == "succeeded"
    assert by_client["com.kline.app.1"][1].last_http_status == 200
    assert by_client["com.kline.app.1"][1].token_ciphertext is None
    assert by_client["com.kline.app.2"][0].final_status == "succeeded"
    assert by_client["com.kline.app.2"][1].last_http_status == 204
    assert by_client["com.kline.app.2"][1].token_ciphertext is None
    assert by_client["com.kline.app.3"][0].final_status == "succeeded"
    assert by_client["com.kline.app.3"][1].last_http_status == 200
    assert by_client["com.kline.app.3"][1].token_ciphertext is None
    assert by_client["com.kline.app.4"][0].final_status == "succeeded"
    assert by_client["com.kline.app.4"][1].last_http_status == 200
    assert by_client["com.kline.app.4"][1].token_ciphertext is None
    assert by_client["com.kline.app.5"][0].final_status == "succeeded"
    assert by_client["com.kline.app.5"][1].last_http_status == 200
    assert by_client["com.kline.app.5"][1].token_ciphertext is None


def test_redirect_boundary_and_unhandled_3xx_dead_letter_without_stopping_worker(
    tmp_path: Path,
) -> None:
    expected_specs = [
        ("com.kline.app.0", "rt-malformed", "dead_letter", "unsafe_redirect", None),
        ("com.kline.app.1", "rt-http-downgrade", "dead_letter", "unsafe_redirect", None),
        ("com.kline.app.2", "rt-non-ascii-redirect", "dead_letter", "unsafe_redirect", None),
        ("com.kline.app.3", "rt-300", "dead_letter", "http_300", 300),
        ("com.kline.app.4", "rt-304", "dead_letter", "http_304", 304),
        ("com.kline.app.5", "rt-ok-after", "succeeded", None, 200),
    ]
    results, rows, cipher = _run_raw_tls_outbox_sequence(
        tmp_path,
        responses=[
            lambda _p: (
                b"HTTP/1.1 307 Temporary Redirect\r\nLocation: https://[::1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda p: (
                f"HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:{p}/auth/revoke\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode("ascii"),
                True,
            ),
            lambda _p: (
                "HTTP/1.1 307 Temporary Redirect\r\nLocation: /auth/revoke/中文\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode("utf-8"),
                True,
            ),
            lambda p: (
                f"HTTP/1.1 300 Multiple Choices\r\nLocation: https://127.0.0.1:{p}/auth/revoke\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode("ascii"),
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
        ],
        tokens=[spec[1] for spec in expected_specs],
    )
    by_client = {rows[r.outbox_id].apple_client_id: (r, rows[r.outbox_id]) for r in results}
    for client_id, tok, exp_status, exp_err, exp_http in expected_specs:
        res, row = by_client[client_id]
        assert res.final_status == exp_status
        assert res.error_code == exp_err
        assert res.http_status == exp_http
        assert row.status == exp_status
        assert row.last_http_status == exp_http
        if exp_status == "dead_letter":
            assert row.token_ciphertext is not None
            assert (
                cipher.decrypt(
                    row.token_ciphertext,
                    user_id=row.user_id,
                    apple_client_id=client_id,
                )
                == tok
            )
        else:
            assert row.token_ciphertext is None


def test_malformed_retry_after_and_nul_error_code_sanitized_in_revoke(
    tmp_path: Path,
) -> None:
    results, rows, _cipher = _run_raw_tls_outbox_sequence(
        tmp_path,
        responses=[
            lambda _p: (
                b"HTTP/1.1 429 Too Many Requests\r\nRetry-After: \xc2\xb2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 23\r\nConnection: close\r\n\r\n{\"error\":\"bad\\u0000cd\"}",
                True,
            ),
        ],
        tokens=["rt-unicode-digit", "rt-nul-err"],
    )
    by_client = {rows[r.outbox_id].apple_client_id: (r, rows[r.outbox_id]) for r in results}
    r_429, row_429 = by_client["com.kline.app.0"]
    assert r_429.final_status == "pending_retry"
    assert row_429.last_http_status == 429
    assert row_429.last_error_code == "http_429"
    assert row_429.token_ciphertext is not None

    r_400, row_400 = by_client["com.kline.app.1"]
    assert r_400.final_status == "dead_letter"
    assert row_400.last_http_status == 400
    assert row_400.last_error_code == "http_400"
    assert row_400.token_ciphertext is not None


def test_parse_retry_after_oversized_digits_and_nbsp_safe() -> None:
    from app.apple_auth import _MAX_RETRY_AFTER_SECONDS, _parse_retry_after

    assert _parse_retry_after("9" * 4500) == _MAX_RETRY_AFTER_SECONDS
    assert _parse_retry_after(("0" * 4500) + "5") == 5
    assert _parse_retry_after("120\xa0") is None


def test_oversized_retry_after_and_whitespace_location_preserve_batch_siblings(
    tmp_path: Path,
) -> None:
    oversized_retry = b"9" * 4500
    leading_zero_retry = (b"0" * 4500) + b"45"
    expected_specs = [
        ("com.kline.app.0", "rt-huge-retry", "pending_retry", "http_429", 429),
        ("com.kline.app.1", "rt-zero-retry", "pending_retry", "http_429", 429),
        ("com.kline.app.2", "rt-nbsp-loc", "dead_letter", "unsafe_redirect", None),
        ("com.kline.app.3", "rt-tab-loc", "dead_letter", "unsafe_redirect", None),
        ("com.kline.app.4", "rt-healthy-sibling", "succeeded", None, 200),
    ]
    results, rows, cipher = _run_raw_tls_outbox_sequence(
        tmp_path,
        responses=[
            lambda _p: (
                b"HTTP/1.1 429 Too Many Requests\r\nRetry-After: "
                + oversized_retry
                + b"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 429 Too Many Requests\r\nRetry-After: "
                + leading_zero_retry
                + b"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 307 Temporary Redirect\r\nLocation: /auth/revoke\xa0\r\n"
                b"Content-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 307 Temporary Redirect\r\nLocation: /auth/\trevoke\r\n"
                b"Content-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
            lambda _p: (
                b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                True,
            ),
        ],
        tokens=[spec[1] for spec in expected_specs],
    )
    by_client = {rows[r.outbox_id].apple_client_id: (r, rows[r.outbox_id]) for r in results}
    for client_id, tok, exp_status, exp_err, exp_http in expected_specs:
        res, row = by_client[client_id]
        assert res.final_status == exp_status
        assert res.error_code == exp_err
        assert res.http_status == exp_http
        assert row.status == exp_status
        assert row.last_http_status == exp_http
        if exp_status == "succeeded":
            assert row.token_ciphertext is None
        else:
            assert row.token_ciphertext is not None
            assert (
                cipher.decrypt(
                    row.token_ciphertext,
                    user_id=row.user_id,
                    apple_client_id=client_id,
                )
                == tok
            )
    assert by_client["com.kline.app.0"][1].next_retry_at == (
        datetime(2026, 12, 14, 16, 5, 0, tzinfo=timezone.utc) + timedelta(seconds=3600)
    )
    assert by_client["com.kline.app.1"][1].next_retry_at == (
        datetime(2026, 12, 14, 16, 5, 0, tzinfo=timezone.utc) + timedelta(seconds=45)
    )


def test_jwks_oversized_int_and_deep_nesting_raise_upstream_unavailable(
    tmp_path: Path,
) -> None:
    from app.apple_auth import (
        AppleJwksCache,
        AppleUpstreamUnavailableError,
        SingleOriginHttpsClient,
    )

    tls = _build_local_tls(tmp_path)
    client = SingleOriginHttpsClient(
        allowed_origin="https://apple.local:8443",
        timeout_seconds=1.0,
        max_inflight=1,
        ssl_context=tls.client_ssl_context,
    )
    cache = AppleJwksCache(
        client=client,
        jwks_url="https://apple.local:8443/auth/keys",
        cache_ttl_seconds=60,
    )
    oversized_int_json = b'{"keys":[],"extra":' + (b"9" * 4500) + b"}"
    deep_nest_json = (b"[" * 2000) + (b"]" * 2000)
    with pytest.raises(AppleUpstreamUnavailableError):
        cache._parse_jwks_payload(oversized_int_json)
    with pytest.raises(AppleUpstreamUnavailableError):
        cache._parse_jwks_payload(deep_nest_json)
