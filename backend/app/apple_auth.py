# backend/app/apple_auth.py
# Spec: docs/superpowers/specs/2026-12-14-wp-b2-apple-auth-and-outbox-design.md §3.2–3.4
"""Sign in with Apple 信封加密、单 Origin HTTPS 客户端、JWKS RS256 验签与 ES256 交换/吊销服务。"""
from __future__ import annotations

import asyncio
import base64
import binascii
from dataclasses import dataclass
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import hmac
import http.client
import ipaddress
import json
import re
import secrets
import socket
import ssl
import threading
import time
from typing import Any, Callable, Mapping, Optional, Sequence
from urllib.parse import urlencode, urljoin, urlsplit

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
import jwt

from app.config import AppSettings

APPLE_KID_PATTERN = re.compile(r"\A[A-Za-z0-9._-]{1,64}\Z")
APPLE_ENVELOPE_PATTERN = re.compile(
    r"\Av1:([A-Za-z0-9._-]{1,64}):([A-Za-z0-9_-]{16}):([A-Za-z0-9_-]+)\Z"
)
_MIN_ENVELOPE_LEN = 44
_MAX_ENVELOPE_LEN = 8192
_MAX_REDIRECT_HOPS = 3
_JWKS_MAX_BODY_BYTES = 256 * 1024
_TOKEN_REVOKE_MAX_BODY_BYTES = 64 * 1024
_FORCE_JWKS_COOLDOWN_SECONDS = 30.0
_DEFAULT_LEEWAY_SECONDS = 30
_MAX_RETRY_AFTER_SECONDS = 3600
_MAX_CHUNK_LINE_BYTES = 8192
_MAX_TRAILER_LINES = 64
_MAX_HEADER_LINE_BYTES = 8192
_MAX_HEADER_COUNT = 100
_MAX_HEADER_TOTAL_BYTES = 64 * 1024
_MAX_INTERIM_RESPONSES = 4
_HTTP_HEADER_NAME_RE = re.compile(rb"\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\Z")
_HTTP_STATUS_LINE_RE = re.compile(r"\AHTTP/1\.([01]) ([0-9]{3})(?: ([^\r\n]*))?\Z")
_HTTP_HEXDIG_BYTES = frozenset(b"0123456789abcdefABCDEF")
_HTTP_TCHAR_BYTES = frozenset(
    b"!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
)


class AppleAuthError(Exception):
    """Sign in with Apple 基础异常。"""


class AppleTokenDecryptionError(AppleAuthError):
    """Token 密文信封格式非法、密钥未知或 AAD/GCM 校验失败。"""


class AppleTransportError(AppleAuthError):
    """单 Origin HTTPS 传输失败。"""


class AppleTransportCapacityError(AppleTransportError):
    """HTTP 或 DNS 有界并发槽已满（fail-fast）。"""


class AppleTransportTimeoutError(AppleTransportError):
    """请求端到端超时。"""


class AppleTransportRedirectError(AppleTransportError):
    """非法跳转（跨 Origin、明文 HTTP 或 POST 降级）。"""


class AppleTokenInvalidError(AppleAuthError):
    """Apple identity_token 签名、声明或 nonce 校验失败（401）。"""


class AppleTokenExchangeAuthError(AppleAuthError):
    """Apple authorization_code 交换失败或 subject/audience 不匹配（401）。"""


class AppleUpstreamUnavailableError(AppleAuthError):
    """Apple JWKS / /auth/token 暂时不可用（503）。"""


@dataclass(frozen=True)
class AppleVerifiedIdentity:
    subject: str
    audience: str
    nonce: str
    email: Optional[str]


@dataclass(frozen=True)
class AppleCodeExchangeResult:
    refresh_token: str
    subject: str
    audience: str
    email: Optional[str]


@dataclass(frozen=True)
class RevokeSucceeded:
    http_status: int


@dataclass(frozen=True)
class RevokeRetryableFailure:
    error_code: str
    http_status: Optional[int] = None
    retry_after_seconds: Optional[int] = None


@dataclass(frozen=True)
class RevokeTerminalFailure:
    error_code: str
    http_status: Optional[int] = None


RevokeOutcome = RevokeSucceeded | RevokeRetryableFailure | RevokeTerminalFailure


@dataclass(frozen=True)
class HttpResponse:
    status: int
    headers: Mapping[str, str]
    body: bytes


def _b64url_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _b64url_decode(raw: str) -> bytes:
    padding = "=" * (-len(raw) % 4)
    return base64.urlsafe_b64decode((raw + padding).encode("ascii"))


class AppleTokenCipher:
    """HKDF-SHA256 + AES-256-GCM Apple refresh_token 信封加解密器（支持密钥轮换）。"""

    def __init__(self, *, keyring: Mapping[str, bytes], active_key_id: str) -> None:
        if not keyring:
            raise ValueError("keyring must not be empty")
        normalized: dict[str, bytes] = {}
        for kid, key_bytes in keyring.items():
            if not isinstance(kid, str) or not APPLE_KID_PATTERN.fullmatch(kid):
                raise ValueError(f"Invalid key id: {kid!r}")
            raw = bytes(key_bytes)
            if len(raw) < 32:
                raise ValueError(f"Key {kid!r} must be at least 32 bytes")
            normalized[kid] = raw
        if active_key_id not in normalized:
            raise ValueError(f"active_key_id {active_key_id!r} absent from keyring")
        self._keyring = normalized
        self._active_key_id = active_key_id

    @property
    def active_key_id(self) -> str:
        return self._active_key_id

    @staticmethod
    def _derive_aead_key(master_key: bytes, *, kid: str, nonce: bytes) -> bytes:
        hkdf = HKDF(
            algorithm=hashes.SHA256(),
            length=32,
            salt=nonce,
            info=b"kline-trainer:apple-token:v1:" + kid.encode("ascii"),
        )
        return hkdf.derive(master_key)

    @staticmethod
    def _aad(*, kid: str, user_id: str, apple_client_id: str) -> bytes:
        return f"v1|{kid}|apple_refresh_token|{user_id}|{apple_client_id}".encode("utf-8")

    def encrypt(self, plaintext: str, *, user_id: str, apple_client_id: str) -> str:
        if not plaintext:
            raise ValueError("plaintext must be non-empty")
        kid = self._active_key_id
        master_key = self._keyring[kid]
        nonce = secrets.token_bytes(12)
        aead_key = self._derive_aead_key(master_key, kid=kid, nonce=nonce)
        ct = AESGCM(aead_key).encrypt(
            nonce,
            plaintext.encode("utf-8"),
            self._aad(kid=kid, user_id=user_id, apple_client_id=apple_client_id),
        )
        envelope = f"v1:{kid}:{_b64url_encode(nonce)}:{_b64url_encode(ct)}"
        if not (_MIN_ENVELOPE_LEN <= len(envelope) <= _MAX_ENVELOPE_LEN):
            raise ValueError(
                f"Encrypted envelope length {len(envelope)} outside allowed bounds"
            )
        return envelope

    def decrypt(self, envelope: str, *, user_id: str, apple_client_id: str) -> str:
        if not isinstance(envelope, str) or not (
            _MIN_ENVELOPE_LEN <= len(envelope) <= _MAX_ENVELOPE_LEN
        ):
            raise AppleTokenDecryptionError("Malformed envelope length")
        match = APPLE_ENVELOPE_PATTERN.fullmatch(envelope)
        if match is None:
            raise AppleTokenDecryptionError("Malformed envelope syntax")
        kid, nonce_b64, ct_b64 = match.groups()
        master_key = self._keyring.get(kid)
        if master_key is None:
            raise AppleTokenDecryptionError(f"Unknown key id {kid!r}")
        try:
            nonce = _b64url_decode(nonce_b64)
            ct = _b64url_decode(ct_b64)
        except (ValueError, binascii.Error) as exc:
            raise AppleTokenDecryptionError("Invalid base64url envelope payload") from exc
        if len(nonce) != 12:
            raise AppleTokenDecryptionError("Invalid nonce length")
        aead_key = self._derive_aead_key(master_key, kid=kid, nonce=nonce)
        try:
            raw_pt = AESGCM(aead_key).decrypt(
                nonce,
                ct,
                self._aad(kid=kid, user_id=user_id, apple_client_id=apple_client_id),
            )
        except InvalidTag as exc:
            raise AppleTokenDecryptionError("GCM authentication failed") from exc
        try:
            return raw_pt.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise AppleTokenDecryptionError("Decrypted payload is not valid UTF-8") from exc


class BoundedSlot:
    """线程安全非阻塞有界并发槽（用于隔离 HTTP 在途与 daemon DNS 槽位）。"""

    def __init__(self, limit: int) -> None:
        if limit < 1:
            raise ValueError("limit must be >= 1")
        self._limit = limit
        self._in_use = 0
        self._lock = threading.Lock()

    def acquire_nowait(self) -> bool:
        with self._lock:
            if self._in_use >= self._limit:
                return False
            self._in_use += 1
            return True

    def release(self) -> None:
        with self._lock:
            if self._in_use <= 0:
                raise RuntimeError("BoundedSlot released more times than acquired")
            self._in_use -= 1

    def available(self) -> int:
        with self._lock:
            return max(0, self._limit - self._in_use)


def _parse_https_url(url: str) -> tuple[str, int, str, str]:
    if not isinstance(url, str) or not url.strip():
        raise AppleTransportError("URL must be non-empty")
    stripped = url.strip()
    if any(ord(ch) < 0x21 or ord(ch) > 0x7E for ch in stripped):
        raise AppleTransportError(
            "URL must contain only printable ASCII characters without whitespace"
        )
    try:
        parsed = urlsplit(stripped)
    except ValueError as exc:
        raise AppleTransportError(f"Malformed URL {url!r}") from exc
    if parsed.scheme.lower() != "https":
        raise AppleTransportError(f"Plaintext or unsupported scheme in URL: {url!r}")
    if "@" in parsed.netloc or parsed.username is not None or parsed.password is not None:
        raise AppleTransportError("URL must not contain userinfo")
    if parsed.fragment != "":
        raise AppleTransportError("URL must not contain a fragment")
    try:
        port = parsed.port
    except ValueError as exc:
        raise AppleTransportError(f"Invalid port in URL {url!r}") from exc
    host = parsed.hostname
    if not host:
        raise AppleTransportError(f"URL missing host: {url!r}")
    effective_port = 443 if port is None else port
    path_and_query = parsed.path or "/"
    if parsed.query:
        path_and_query = f"{path_and_query}?{parsed.query}"
    host_header = host if effective_port == 443 else f"{host}:{effective_port}"
    return host, effective_port, path_and_query, host_header


def _default_dns_lookup(host: str, port: int) -> list[str]:
    infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    seen: list[str] = []
    for _family, _socktype, _proto, _canonname, sockaddr in infos:
        ip = sockaddr[0]
        if ip not in seen:
            seen.append(ip)
    return seen


def _is_ip_literal(host: str) -> bool:
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


class _PinnedIpHTTPSConnection(http.client.HTTPSConnection):
    """stdlib HTTPSConnection 绑定到预解析 IP，使用原始 host 执行 SNI/证书校验。"""

    def __init__(
        self,
        host: str,
        *,
        port: int,
        resolved_ips: Sequence[str],
        context: ssl.SSLContext,
        deadline: float,
        abort_event: threading.Event,
        active_sock_ref: list[Optional[socket.socket]],
        sock_lock: threading.Lock,
    ) -> None:
        super().__init__(host=host, port=port, timeout=max(0.001, deadline - time.monotonic()), context=context)
        self._resolved_ips = list(resolved_ips)
        self._deadline = deadline
        self._abort_event = abort_event
        self._active_sock_ref = active_sock_ref
        self._sock_lock = sock_lock

    def _record_sock(self, sock: Optional[socket.socket]) -> None:
        with self._sock_lock:
            self._active_sock_ref[0] = sock

    def connect(self) -> None:
        last_exc: Optional[BaseException] = None
        for resolved_ip in self._resolved_ips:
            if self._abort_event.is_set():
                raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
            remaining = self._deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("Timed out before connecting to Apple HTTPS endpoint")
            raw_sock: Optional[socket.socket] = None
            tls_sock: Optional[ssl.SSLSocket] = None
            try:
                addr_obj = ipaddress.ip_address(resolved_ip)
                family = socket.AF_INET6 if addr_obj.version == 6 else socket.AF_INET
                sockaddr = (
                    (str(addr_obj), self.port, 0, 0)
                    if family == socket.AF_INET6
                    else (str(addr_obj), self.port)
                )
                raw_sock = socket.socket(family, socket.SOCK_STREAM)
                raw_sock.settimeout(remaining)
                with self._sock_lock:
                    if self._abort_event.is_set():
                        raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
                    self._active_sock_ref[0] = raw_sock
                raw_sock.connect(sockaddr)
                if self._abort_event.is_set():
                    raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
                remaining = self._deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("Timed out before TLS handshake")
                raw_sock.settimeout(remaining)
                with self._sock_lock:
                    if self._abort_event.is_set():
                        raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
                    tls_sock = self._context.wrap_socket(
                        raw_sock,
                        server_hostname=self.host,
                        do_handshake_on_connect=False,
                        suppress_ragged_eofs=False,
                    )
                    raw_sock = None
                    self._active_sock_ref[0] = tls_sock
                tls_sock.do_handshake()
                if self._abort_event.is_set():
                    raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
                self.sock = tls_sock
                return
            except BaseException as exc:
                self._record_sock(None)
                for sock_to_close in (tls_sock, raw_sock):
                    if sock_to_close is not None:
                        try:
                            sock_to_close.close()
                        except OSError:
                            pass
                if isinstance(exc, (TimeoutError, ssl.SSLError, AppleTransportError)):
                    raise
                last_exc = exc
        raise AppleTransportError(
            f"Failed to connect to {self.host}:{self.port}: {last_exc}"
        ) from last_exc


class SingleOriginHttpsClient:
    """基于 stdlib http.client.HTTPSConnection 的单 Origin 钉死 HTTPS/1.1 客户端。"""

    def __init__(
        self,
        *,
        allowed_origin: str,
        timeout_seconds: float,
        max_inflight: int,
        ssl_context: Optional[ssl.SSLContext] = None,
        dns_lookup: Optional[Callable[[str, int], Sequence[str]]] = None,
    ) -> None:
        origin_host, origin_port, origin_path, _ = _parse_https_url(allowed_origin)
        parsed_origin = urlsplit(allowed_origin.strip())
        if parsed_origin.path != "" or parsed_origin.query != "":
            raise ValueError("allowed_origin must be a bare origin without path/query")
        self._allowed_origin = ("https", origin_host.lower(), origin_port)
        self._timeout_seconds = float(timeout_seconds)
        self._http_slots = BoundedSlot(max_inflight)
        self._dns_slots = BoundedSlot(max_inflight)
        self._ssl_context = ssl_context
        self._dns_lookup = dns_lookup or _default_dns_lookup

    def _effective_ssl_context(self) -> ssl.SSLContext:
        if self._ssl_context is not None:
            return self._ssl_context
        return ssl.create_default_context()

    def available_http_capacity(self) -> int:
        return self._http_slots.available()

    def _validate_same_origin(self, url: str) -> tuple[str, int, str, str]:
        try:
            host, port, path_and_query, host_header = _parse_https_url(url)
        except AppleTransportError as exc:
            raise AppleTransportRedirectError(str(exc)) from exc
        if ("https", host.lower(), port) != self._allowed_origin:
            raise AppleTransportRedirectError(
                f"Target {host}:{port} violates pinned origin {self._allowed_origin!r}"
            )
        return host, port, path_and_query, host_header

    async def _resolve_ips(self, host: str, port: int) -> list[str]:
        if _is_ip_literal(host):
            return [host]
        if not self._dns_slots.acquire_nowait():
            raise AppleTransportCapacityError("DNS resolver concurrency slots exhausted")

        loop = asyncio.get_running_loop()
        fut: asyncio.Future[list[str]] = loop.create_future()

        def _worker() -> None:
            try:
                ips = [str(ip) for ip in self._dns_lookup(host, port)]
                if not loop.is_closed():
                    loop.call_soon_threadsafe(lambda: None if fut.done() else fut.set_result(ips))
            except Exception as exc:  # noqa: BLE001
                if not loop.is_closed():
                    loop.call_soon_threadsafe(lambda e=exc: None if fut.done() else fut.set_exception(e))
            finally:
                self._dns_slots.release()

        thread = threading.Thread(target=_worker, name="apple-dns-resolve", daemon=True)
        thread.start()
        ips = await fut
        if not ips:
            raise AppleTransportError(f"DNS resolved no addresses for {host!r}")
        return ips

    async def _send_once(
        self,
        *,
        method: str,
        url: str,
        body: Optional[bytes],
        content_type: Optional[str],
        max_bytes: int,
        deadline: float,
        handoff_slot_release: Callable[[], Callable[[], None]],
    ) -> HttpResponse:
        host, port, path_and_query, host_header = self._validate_same_origin(url)
        ips = await self._resolve_ips(host, port)
        ssl_ctx = self._effective_ssl_context()
        abort_event = threading.Event()
        sock_lock = threading.Lock()
        active_sock_ref: list[Optional[socket.socket]] = [None]

        def _send_once_sync() -> HttpResponse:
            conn = _PinnedIpHTTPSConnection(
                host,
                port=port,
                resolved_ips=ips,
                context=ssl_ctx,
                deadline=deadline,
                abort_event=abort_event,
                active_sock_ref=active_sock_ref,
                sock_lock=sock_lock,
            )
            fp: Any = None
            try:
                conn.connect()
                if abort_event.is_set():
                    raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("Timed out before sending Apple HTTP request")
                if conn.sock is not None:
                    conn.sock.settimeout(remaining)

                try:
                    conn.putrequest(
                        method,
                        path_and_query,
                        skip_host=True,
                        skip_accept_encoding=True,
                    )
                    conn.putheader("Host", host_header)
                    conn.putheader("Accept", "application/json")
                    conn.putheader("Connection", "close")
                    if body is not None:
                        if content_type:
                            conn.putheader("Content-Type", content_type)
                        conn.putheader("Content-Length", str(len(body)))
                    conn.endheaders(body)
                except UnicodeEncodeError as exc:
                    raise AppleTransportError(
                        "Non-ASCII HTTP request target or header"
                    ) from exc

                if conn.sock is None:
                    raise AppleTransportError("Apple TLS socket missing after send")
                fp = conn.sock.makefile("rb")
                return _read_http_response_strict(
                    fp,
                    sock=conn.sock,
                    deadline=deadline,
                    abort_event=abort_event,
                    max_bytes=max_bytes,
                )
            finally:
                if fp is not None:
                    try:
                        fp.close()
                    except OSError:
                        pass
                with sock_lock:
                    sock = active_sock_ref[0]
                    active_sock_ref[0] = None
                conn_sock = conn.sock
                # Close raw TLS/TCP socket directly without blocking on TLS close_notify
                try:
                    conn.sock = None
                    conn.close()
                except OSError:
                    pass
                for sock_item in (sock, conn_sock if conn_sock is not sock else None):
                    if sock_item is not None:
                        try:
                            sock_item.close()
                        except OSError:
                            pass

        loop = asyncio.get_running_loop()
        fut: asyncio.Future[HttpResponse] = loop.create_future()
        worker_lock = threading.Lock()
        worker_exited = False
        release_on_exit: Optional[Callable[[], None]] = None

        def _worker() -> None:
            nonlocal worker_exited
            try:
                resp = _send_once_sync()
                if not loop.is_closed():
                    loop.call_soon_threadsafe(lambda: None if fut.done() else fut.set_result(resp))
            except BaseException as exc:  # noqa: BLE001
                if not loop.is_closed():
                    loop.call_soon_threadsafe(lambda e=exc: None if fut.done() else fut.set_exception(e))
            finally:
                with worker_lock:
                    worker_exited = True
                    cb = release_on_exit
                if cb is not None:
                    cb()

        thread = threading.Thread(target=_worker, name="apple-https-io", daemon=True)
        thread.start()
        try:
            return await fut
        except BaseException:
            abort_event.set()
            with sock_lock:
                sock_to_abort = active_sock_ref[0]
                if sock_to_abort is not None:
                    try:
                        sock_to_abort.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
            with worker_lock:
                if not worker_exited:
                    release_on_exit = handoff_slot_release()
            raise

    async def _request(
        self,
        *,
        method: str,
        url: str,
        body: Optional[bytes],
        content_type: Optional[str],
        max_bytes: int,
    ) -> HttpResponse:
        if not self._http_slots.acquire_nowait():
            raise AppleTransportCapacityError("HTTP concurrency slots exhausted")
        slot_handed_off = False

        def _handoff_slot_release() -> Callable[[], None]:
            nonlocal slot_handed_off
            slot_handed_off = True
            return self._http_slots.release

        try:
            try:
                deadline = time.monotonic() + self._timeout_seconds
                async with asyncio.timeout(self._timeout_seconds):
                    current_url = url
                    for hop in range(_MAX_REDIRECT_HOPS + 1):
                        resp = await self._send_once(
                            method=method,
                            url=current_url,
                            body=body,
                            content_type=content_type,
                            max_bytes=max_bytes,
                            deadline=deadline,
                            handoff_slot_release=_handoff_slot_release,
                        )
                        if resp.status not in (301, 302, 303, 307, 308):
                            return resp
                        if hop >= _MAX_REDIRECT_HOPS:
                            raise AppleTransportRedirectError("Exceeded max redirect hops (3)")
                        if method == "POST" and resp.status not in (307, 308):
                            raise AppleTransportRedirectError(
                                f"Refusing HTTP {resp.status} POST redirect"
                            )
                        location = resp.headers.get("location")
                        if not location:
                            raise AppleTransportRedirectError("Redirect response missing Location")
                        if not all(0x21 <= ord(ch) <= 0x7E for ch in location):
                            raise AppleTransportRedirectError(
                                f"Malformed redirect Location: {location!r}"
                            )
                        try:
                            next_url = urljoin(current_url, location)
                        except ValueError as exc:
                            raise AppleTransportRedirectError(
                                f"Malformed redirect Location: {location!r}"
                            ) from exc
                        self._validate_same_origin(next_url)
                        current_url = next_url
            except TimeoutError as exc:
                raise AppleTransportTimeoutError(
                    f"Apple HTTP request timed out after {self._timeout_seconds}s"
                ) from exc
            except AppleTransportError:
                raise
            except (OSError, ssl.SSLError, http.client.HTTPException) as exc:
                raise AppleTransportError(f"Apple HTTPS transport failure: {exc}") from exc
        finally:
            if not slot_handed_off:
                self._http_slots.release()
        raise AppleTransportRedirectError("Redirect loop terminated unexpectedly")

    async def get_bytes(self, url: str, *, max_bytes: int = _JWKS_MAX_BODY_BYTES) -> HttpResponse:
        return await self._request(
            method="GET",
            url=url,
            body=None,
            content_type=None,
            max_bytes=max_bytes,
        )

    async def post_form(
        self,
        url: str,
        form_data: Mapping[str, str],
        *,
        max_bytes: int = _TOKEN_REVOKE_MAX_BODY_BYTES,
    ) -> HttpResponse:
        encoded = urlencode(form_data).encode("utf-8")
        return await self._request(
            method="POST",
            url=url,
            body=encoded,
            content_type="application/x-www-form-urlencoded",
            max_bytes=max_bytes,
        )


class AppleJwksCache:
    """带 TTL 缓存与 30s 强制刷新冷却的 Apple RS256 JWKS 获取器。"""

    def __init__(
        self,
        *,
        client: SingleOriginHttpsClient,
        jwks_url: str,
        cache_ttl_seconds: int,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._client = client
        self._jwks_url = jwks_url
        self._cache_ttl = float(cache_ttl_seconds)
        self._clock = clock
        self._lock = asyncio.Lock()
        self._keys: dict[str, Any] = {}
        self._expires_at: float = 0.0
        self._last_force_refresh_at: Optional[float] = None

    def _parse_jwks_payload(self, body: bytes) -> dict[str, Any]:
        try:
            doc = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError) as exc:
            raise AppleUpstreamUnavailableError("Invalid Apple JWKS JSON payload") from exc
        raw_keys = doc.get("keys") if isinstance(doc, dict) else None
        if not isinstance(raw_keys, list):
            raise AppleUpstreamUnavailableError("Apple JWKS payload missing keys array")
        parsed: dict[str, Any] = {}
        for item in raw_keys:
            if not isinstance(item, dict):
                continue
            if item.get("kty") != "RSA":
                continue
            alg = item.get("alg")
            if alg is not None and alg != "RS256":
                continue
            kid = item.get("kid")
            if not isinstance(kid, str) or not kid.strip():
                continue
            try:
                parsed[kid] = jwt.PyJWK.from_dict(item).key
            except Exception:  # noqa: BLE001 - skip malformed individual JWK entry
                continue
        if not parsed:
            raise AppleUpstreamUnavailableError("Apple JWKS returned no usable RS256 keys")
        return parsed

    async def get_key(self, kid: str) -> Any:
        now = self._clock()
        if self._keys and now < self._expires_at:
            key = self._keys.get(kid)
            if key is not None:
                return key

        async with self._lock:
            now = self._clock()
            if self._keys and now < self._expires_at:
                key = self._keys.get(kid)
                if key is not None:
                    return key
                if (
                    self._last_force_refresh_at is not None
                    and (now - self._last_force_refresh_at) < _FORCE_JWKS_COOLDOWN_SECONDS
                ):
                    return None
                self._last_force_refresh_at = now
                await self._fetch_and_store_locked()
                return self._keys.get(kid)

            await self._fetch_and_store_locked()
            return self._keys.get(kid)

    async def _fetch_and_store_locked(self) -> None:
        try:
            resp = await self._client.get_bytes(
                self._jwks_url, max_bytes=_JWKS_MAX_BODY_BYTES
            )
        except AppleTransportError as exc:
            raise AppleUpstreamUnavailableError(f"Apple JWKS fetch failed: {exc}") from exc
        if resp.status != 200:
            raise AppleUpstreamUnavailableError(
                f"Apple JWKS returned unexpected HTTP {resp.status}"
            )
        self._keys = self._parse_jwks_payload(resp.body)
        self._expires_at = self._clock() + self._cache_ttl


def _parse_strict_nonneg_int(raw: str) -> int:
    if not raw or not raw.isascii() or not raw.isdigit():
        raise ValueError(f"Invalid ASCII non-negative integer: {raw!r}")
    normalized = raw.lstrip("0") or "0"
    if len(normalized) > 18:
        raise ValueError(f"ASCII non-negative integer exceeds digit cap: {len(normalized)}")
    return int(normalized, 10)


def _apply_http_deadline(
    *,
    sock: Any,
    deadline: float,
    abort_event: threading.Event,
    phase: str,
) -> None:
    if abort_event.is_set():
        raise AppleTransportTimeoutError("Apple HTTPS request aborted on deadline")
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError(f"Timed out {phase}")
    if sock is not None:
        sock.settimeout(remaining)


def _parse_http_header_line(raw_line: bytes) -> tuple[str, str]:
    body = raw_line[:-2]
    if b"\r" in body or b"\n" in body:
        raise AppleTransportError("Bare CR/LF inside HTTP header line")
    if body.startswith((b" ", b"\t")):
        raise AppleTransportError("Unsupported obsolete HTTP header folding")
    colon_idx = body.find(b":")
    if colon_idx <= 0:
        raise AppleTransportError("Malformed HTTP header line")
    name_bytes = body[:colon_idx]
    val_bytes = body[colon_idx + 1 :]
    if not _HTTP_HEADER_NAME_RE.match(name_bytes):
        raise AppleTransportError("Invalid HTTP header name")
    for b in val_bytes:
        if (b < 0x20 and b != 0x09) or b == 0x7F:
            raise AppleTransportError("Invalid control character in HTTP header value")
    return name_bytes.decode("ascii").lower(), val_bytes.decode("latin-1").strip(" \t")


def _read_http_response_strict(
    fp: Any,
    *,
    sock: Any,
    deadline: float,
    abort_event: threading.Event,
    max_bytes: int,
) -> HttpResponse:
    """Strictly parse HTTP/1.x informational blocks, status line, CRLF headers, and body framing."""
    total_header_bytes = 0
    http_minor = "1"
    status = 0
    headers: dict[str, str] = {}
    final_received = False

    for _ in range(_MAX_INTERIM_RESPONSES + 1):
        _apply_http_deadline(
            sock=sock,
            deadline=deadline,
            abort_event=abort_event,
            phase="waiting for Apple HTTP status line",
        )
        status_line = fp.readline(_MAX_HEADER_LINE_BYTES + 1)
        if (
            not status_line
            or len(status_line) > _MAX_HEADER_LINE_BYTES
            or not status_line.endswith(b"\r\n")
        ):
            raise AppleTransportError("Incomplete or malformed HTTP status line")
        status_text = status_line[:-2].decode("latin-1")
        match = _HTTP_STATUS_LINE_RE.match(status_text)
        if match is None:
            raise AppleTransportError(f"Malformed HTTP status line: {status_text!r}")
        http_minor = match.group(1)
        status = int(match.group(2), 10)
        reason = match.group(3)
        if reason is not None:
            for b in reason.encode("latin-1"):
                if (b < 0x20 and b != 0x09) or b == 0x7F:
                    raise AppleTransportError("Invalid control character in HTTP status reason phrase")
        if not (100 <= status <= 599):
            raise AppleTransportError(f"Unsupported HTTP status code: {status}")
        if status == 101:
            raise AppleTransportError("Unsupported HTTP 101 Switching Protocols")

        headers = {}
        terminated = False
        for _ in range(_MAX_HEADER_COUNT + 1):
            _apply_http_deadline(
                sock=sock,
                deadline=deadline,
                abort_event=abort_event,
                phase="waiting for Apple HTTP headers",
            )
            line = fp.readline(_MAX_HEADER_LINE_BYTES + 1)
            if not line or len(line) > _MAX_HEADER_LINE_BYTES or not line.endswith(b"\r\n"):
                raise AppleTransportError("Incomplete or malformed HTTP response headers")
            total_header_bytes += len(line)
            if total_header_bytes > _MAX_HEADER_TOTAL_BYTES:
                raise AppleTransportError("HTTP response headers exceeded size cap")
            if line == b"\r\n":
                terminated = True
                break
            key, val = _parse_http_header_line(line)
            if key in headers:
                headers[key] = f"{headers[key]}, {val}"
            else:
                headers[key] = val
        if not terminated:
            raise AppleTransportError("Too many HTTP response headers")
        if 100 <= status < 200:
            if http_minor == "0":
                raise AppleTransportError(f"Unsupported HTTP {status} response on HTTP/1.0")
            if "transfer-encoding" in headers or "content-length" in headers:
                raise AppleTransportError(f"Prohibited framing header on HTTP {status}")
            continue
        final_received = True
        break

    if not final_received:
        raise AppleTransportError("Too many 1xx informational HTTP responses")

    if status in (204, 304):
        if "transfer-encoding" in headers:
            raise AppleTransportError(f"Invalid Transfer-Encoding on HTTP {status}")
        if "content-length" in headers:
            try:
                content_len = _parse_strict_nonneg_int(headers["content-length"])
            except ValueError as exc:
                raise AppleTransportError("Invalid Content-Length header") from exc
            if status == 204 and content_len != 0:
                raise AppleTransportError(
                    f"Invalid non-zero Content-Length {content_len} on HTTP 204"
                )
        return HttpResponse(status=status, headers=headers, body=b"")

    if "transfer-encoding" in headers:
        if http_minor == "0":
            raise AppleTransportError("Prohibited Transfer-Encoding header on HTTP/1.0 response")
        if "content-length" in headers:
            raise AppleTransportError(
                "Ambiguous Transfer-Encoding and Content-Length headers"
            )
        transfer_encoding = headers["transfer-encoding"].lower()
        if transfer_encoding != "chunked":
            raise AppleTransportError(
                f"Unsupported Transfer-Encoding header: {transfer_encoding}"
            )
        chunked_body = _read_chunked_body_strict(
            fp,
            sock=sock,
            deadline=deadline,
            abort_event=abort_event,
            max_bytes=max_bytes,
        )
        return HttpResponse(status=status, headers=headers, body=chunked_body)

    if "content-length" in headers:
        try:
            content_len = _parse_strict_nonneg_int(headers["content-length"])
        except ValueError as exc:
            raise AppleTransportError("Invalid Content-Length header") from exc
        if content_len > max_bytes:
            raise AppleTransportError(
                f"Content-Length {content_len} exceeds {max_bytes} byte cap"
            )
        body_buf = bytearray()
        while len(body_buf) < content_len:
            _apply_http_deadline(
                sock=sock,
                deadline=deadline,
                abort_event=abort_event,
                phase="reading Apple HTTP body",
            )
            piece = fp.read(min(16384, content_len - len(body_buf)))
            if not piece:
                raise AppleTransportError(
                    f"Truncated Apple HTTP response: expected {content_len} bytes, got {len(body_buf)}"
                )
            body_buf.extend(piece)
        return HttpResponse(status=status, headers=headers, body=bytes(body_buf))

    body_buf = bytearray()
    while True:
        _apply_http_deadline(
            sock=sock,
            deadline=deadline,
            abort_event=abort_event,
            phase="reading Apple HTTP body",
        )
        chunk_cap = min(16384, max_bytes - len(body_buf) + 1)
        piece = fp.read(chunk_cap)
        if not piece:
            break
        body_buf.extend(piece)
        if len(body_buf) > max_bytes:
            raise AppleTransportError(f"Response body exceeded {max_bytes} byte cap")
    return HttpResponse(status=status, headers=headers, body=bytes(body_buf))


def _sanitize_error_code(raw: str, *, fallback: str) -> str:
    def _valid_ascii_code(val: str) -> Optional[str]:
        cleaned = val.strip()[:128]
        if cleaned and all(0x20 <= ord(ch) <= 0x7E for ch in cleaned):
            return cleaned
        return None

    return _valid_ascii_code(raw) or _valid_ascii_code(fallback) or "unknown_error"


def _parse_chunk_size_line(raw_line: bytes) -> int:
    """Strictly parse RFC 9112 §7.1.1 chunk-size and chunk-ext syntax."""
    body = raw_line[:-2]
    if b"\r" in body or b"\n" in body:
        raise AppleTransportError("Bare CR/LF inside chunk size line")
    if body.endswith((b" ", b"\t")):
        raise AppleTransportError("Invalid trailing whitespace in chunk size line")
    n = len(body)
    i = 0
    while i < n and body[i] in _HTTP_HEXDIG_BYTES:
        i += 1
    if i == 0:
        raise AppleTransportError("Invalid chunk size syntax")
    size_bytes = body[:i]
    while i < n:
        while i < n and body[i] in (0x20, 0x09):
            i += 1
        if i >= n:
            raise AppleTransportError("Invalid trailing whitespace in chunk size line")
        if body[i] != 0x3B:  # ';'
            raise AppleTransportError("Invalid chunk extension syntax")
        i += 1
        while i < n and body[i] in (0x20, 0x09):
            i += 1
        name_start = i
        while i < n and body[i] in _HTTP_TCHAR_BYTES:
            i += 1
        if i == name_start:
            raise AppleTransportError("Invalid chunk extension name")
        name_end = i
        while i < n and body[i] in (0x20, 0x09):
            i += 1
        if i >= n and i != name_end:
            raise AppleTransportError("Invalid trailing whitespace in chunk extension")
        if i < n and body[i] == 0x3D:  # '='
            i += 1
            while i < n and body[i] in (0x20, 0x09):
                i += 1
            if i >= n:
                raise AppleTransportError("Missing chunk extension value")
            if body[i] == 0x22:  # '"'
                i += 1
                closed = False
                while i < n:
                    b = body[i]
                    if b == 0x22:
                        i += 1
                        closed = True
                        break
                    if b == 0x5C:  # '\\'
                        i += 1
                        if i >= n:
                            raise AppleTransportError("Unterminated escape in chunk extension")
                        esc = body[i]
                        if not (esc in (0x09, 0x20) or 0x21 <= esc <= 0x7E or esc >= 0x80):
                            raise AppleTransportError("Invalid quoted-pair in chunk extension")
                        i += 1
                        continue
                    if (
                        b == 0x09
                        or b == 0x20
                        or b == 0x21
                        or (0x23 <= b <= 0x5B)
                        or (0x5D <= b <= 0x7E)
                        or b >= 0x80
                    ):
                        i += 1
                        continue
                    raise AppleTransportError("Invalid character in quoted chunk extension value")
                if not closed:
                    raise AppleTransportError("Unterminated quoted chunk extension value")
            else:
                val_start = i
                while i < n and body[i] in _HTTP_TCHAR_BYTES:
                    i += 1
                if i == val_start:
                    raise AppleTransportError("Invalid chunk extension value")
    norm_hex = size_bytes.lstrip(b"0") or b"0"
    if len(norm_hex) > 16:
        raise AppleTransportError("Oversized chunk size")
    return int(norm_hex, 16)


def _read_chunked_body_strict(
    fp: Any,
    *,
    sock: Any,
    deadline: float,
    abort_event: threading.Event,
    max_bytes: int,
) -> bytes:
    """Strictly parse HTTP/1.1 chunked framing including complete RFC 9110 chunk trailers."""
    body_buf = bytearray()
    while True:
        _apply_http_deadline(
            sock=sock,
            deadline=deadline,
            abort_event=abort_event,
            phase="reading Apple chunked HTTP body",
        )
        line = fp.readline(_MAX_CHUNK_LINE_BYTES + 1)
        if not line or len(line) > _MAX_CHUNK_LINE_BYTES or not line.endswith(b"\r\n"):
            raise AppleTransportError("Incomplete or oversized chunk size line")
        chunk_size = _parse_chunk_size_line(line)
        if chunk_size == 0:
            trailer_bytes = 0
            for _ in range(_MAX_TRAILER_LINES + 1):
                _apply_http_deadline(
                    sock=sock,
                    deadline=deadline,
                    abort_event=abort_event,
                    phase="reading Apple chunked HTTP body",
                )
                tline = fp.readline(_MAX_CHUNK_LINE_BYTES + 1)
                if not tline or len(tline) > _MAX_CHUNK_LINE_BYTES or not tline.endswith(b"\r\n"):
                    raise AppleTransportError("Incomplete or oversized chunked trailer section")
                trailer_bytes += len(tline)
                if trailer_bytes > _MAX_HEADER_TOTAL_BYTES:
                    raise AppleTransportError("Chunked HTTP trailers exceeded size cap")
                if tline == b"\r\n":
                    return bytes(body_buf)
                tkey, _ = _parse_http_header_line(tline)
                if tkey in ("transfer-encoding", "content-length"):
                    raise AppleTransportError(
                        f"Prohibited framing header in chunked trailer: {tkey}"
                    )
            raise AppleTransportError("Too many chunked trailer lines")
        if len(body_buf) + chunk_size > max_bytes:
            raise AppleTransportError(f"Response body exceeded {max_bytes} byte cap")
        rem = chunk_size
        while rem > 0:
            _apply_http_deadline(
                sock=sock,
                deadline=deadline,
                abort_event=abort_event,
                phase="reading Apple chunked HTTP body",
            )
            piece = fp.read(min(16384, rem))
            if not piece:
                raise AppleTransportError("Truncated chunked HTTP data")
            body_buf.extend(piece)
            rem -= len(piece)
        crlf = bytearray()
        while len(crlf) < 2:
            _apply_http_deadline(
                sock=sock,
                deadline=deadline,
                abort_event=abort_event,
                phase="reading Apple chunked HTTP body",
            )
            part = fp.read(2 - len(crlf))
            if not part:
                raise AppleTransportError("Missing CRLF terminator after chunk data")
            crlf.extend(part)
        if bytes(crlf) != b"\r\n":
            raise AppleTransportError("Invalid CRLF terminator after chunk data")


def _normalize_optional_email(raw: Any) -> Optional[str]:
    if not isinstance(raw, str):
        return None
    cleaned = raw.strip().lower()
    if len(cleaned) < 3 or len(cleaned) > 254 or "@" not in cleaned:
        return None
    return cleaned


def _parse_retry_after(header_value: Optional[str]) -> Optional[int]:
    if not header_value:
        return None
    trimmed = header_value.strip(" \t")
    if trimmed and trimmed.isascii() and trimmed.isdigit():
        normalized = trimmed.lstrip("0") or "0"
        if len(normalized) > 10:
            return _MAX_RETRY_AFTER_SECONDS
        return max(1, min(int(normalized, 10), _MAX_RETRY_AFTER_SECONDS))
    try:
        dt = parsedate_to_datetime(trimmed)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        delta = int((dt - datetime.now(timezone.utc)).total_seconds())
        return max(1, min(delta, _MAX_RETRY_AFTER_SECONDS))
    except Exception:  # noqa: BLE001
        return None


def _extract_apple_error_code(body: bytes, *, fallback: str) -> str:
    try:
        parsed = json.loads(body.decode("utf-8"))
    except Exception:  # noqa: BLE001
        return _sanitize_error_code("", fallback=fallback)
    if isinstance(parsed, dict) and isinstance(parsed.get("error"), str):
        return _sanitize_error_code(parsed["error"], fallback=fallback)
    return _sanitize_error_code("", fallback=fallback)


class AppleAuthService:
    """Sign in with Apple RS256 验签、ES256 code 换取与持久化 Token 吊销服务。"""

    def __init__(
        self,
        *,
        issuer: str,
        allowed_audiences: Sequence[str],
        team_id: str,
        key_id: str,
        private_key_pem: str,
        cipher: AppleTokenCipher,
        allowed_origin: str,
        jwks_url: str,
        token_url: str,
        revoke_url: str,
        jwks_cache_ttl_seconds: int = 300,
        http_timeout_seconds: float = 10.0,
        http_max_inflight: int = 8,
        ssl_context: Optional[ssl.SSLContext] = None,
        dns_lookup: Optional[Callable[[str, int], Sequence[str]]] = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._issuer = issuer
        self._allowed_audiences = tuple(allowed_audiences)
        if not self._allowed_audiences:
            raise ValueError("allowed_audiences must not be empty")
        self._team_id = team_id
        self._key_id = key_id
        self._private_key = serialization.load_pem_private_key(
            private_key_pem.replace("\\n", "\n").encode("utf-8"),
            password=None,
        )
        if not isinstance(self._private_key, ec.EllipticCurvePrivateKey) or not isinstance(
            self._private_key.curve, ec.SECP256R1
        ):
            raise ValueError("private_key_pem must be an EC P-256 key")
        self._cipher = cipher
        self._token_url = token_url
        self._revoke_url = revoke_url
        self._http_client = SingleOriginHttpsClient(
            allowed_origin=allowed_origin,
            timeout_seconds=http_timeout_seconds,
            max_inflight=http_max_inflight,
            ssl_context=ssl_context,
            dns_lookup=dns_lookup,
        )
        self._jwks = AppleJwksCache(
            client=self._http_client,
            jwks_url=jwks_url,
            cache_ttl_seconds=jwks_cache_ttl_seconds,
            clock=clock,
        )

    @classmethod
    def from_settings(
        cls,
        settings: AppSettings,
        *,
        ssl_context: Optional[ssl.SSLContext] = None,
        dns_lookup: Optional[Callable[[str, int], Sequence[str]]] = None,
    ) -> "AppleAuthService":
        if not settings.apple_auth_enabled:
            raise ValueError("APPLE_AUTH_ENABLED must be true to construct AppleAuthService")
        assert settings.apple_team_id is not None
        assert settings.apple_key_id is not None
        assert settings.apple_private_key_pem is not None
        assert settings.apple_token_encryption_active_key_id is not None
        cipher = AppleTokenCipher(
            keyring=settings.apple_token_encryption_keys,
            active_key_id=settings.apple_token_encryption_active_key_id,
        )
        return cls(
            issuer=settings.apple_issuer,
            allowed_audiences=settings.apple_allowed_audiences,
            team_id=settings.apple_team_id,
            key_id=settings.apple_key_id,
            private_key_pem=settings.apple_private_key_pem,
            cipher=cipher,
            allowed_origin=settings.apple_allowed_origin,
            jwks_url=settings.apple_jwks_url,
            token_url=settings.apple_token_url,
            revoke_url=settings.apple_revoke_url,
            jwks_cache_ttl_seconds=settings.apple_jwks_cache_ttl_seconds,
            http_timeout_seconds=settings.apple_http_timeout_seconds,
            http_max_inflight=settings.apple_http_max_inflight,
            ssl_context=ssl_context,
            dns_lookup=dns_lookup,
        )

    @property
    def cipher(self) -> AppleTokenCipher:
        return self._cipher

    @property
    def allowed_audiences(self) -> tuple[str, ...]:
        return self._allowed_audiences

    def available_http_capacity(self) -> int:
        return self._http_client.available_http_capacity()

    def mint_client_secret(self, *, client_id: str, now: Optional[int] = None) -> str:
        issued_at = int(time.time()) if now is None else int(now)
        payload = {
            "iss": self._team_id,
            "iat": issued_at,
            "exp": issued_at + 300,
            "aud": self._issuer,
            "sub": client_id,
        }
        return jwt.encode(
            payload,
            self._private_key,
            algorithm="ES256",
            headers={"kid": self._key_id},
        )

    async def _verify_apple_rs256_jwt(
        self,
        token: str,
        *,
        allowed_audiences: Sequence[str],
        require_nonce: bool,
    ) -> dict[str, Any]:
        try:
            header = jwt.get_unverified_header(token)
        except (jwt.PyJWTError, ValueError, RecursionError, TypeError) as exc:
            raise AppleTokenInvalidError("Malformed Apple JWT header") from exc
        if not isinstance(header, dict):
            raise AppleTokenInvalidError("Malformed Apple JWT header")

        if header.get("alg") != "RS256":
            raise AppleTokenInvalidError("Apple token alg must be RS256")
        kid = header.get("kid")
        if not isinstance(kid, str) or not kid.strip():
            raise AppleTokenInvalidError("Apple token header missing kid")

        public_key = await self._jwks.get_key(kid)
        if public_key is None:
            raise AppleTokenInvalidError(f"Unknown Apple signing key kid {kid!r}")

        required_claims = ["iss", "sub", "aud", "exp", "iat"]
        if require_nonce:
            required_claims.append("nonce")

        try:
            claims = jwt.decode(
                token,
                key=public_key,
                algorithms=["RS256"],
                audience=list(allowed_audiences),
                issuer=self._issuer,
                leeway=_DEFAULT_LEEWAY_SECONDS,
                options={"require": required_claims},
            )
        except (jwt.PyJWTError, ValueError, RecursionError, TypeError) as exc:
            raise AppleTokenInvalidError(f"Apple identity token rejected: {exc}") from exc
        if not isinstance(claims, dict):
            raise AppleTokenInvalidError("Malformed Apple JWT claims")

        # Explicitly reject list/array aud even when PyJWT matches one of its elements
        raw_aud = claims.get("aud")
        if not isinstance(raw_aud, str) or raw_aud not in allowed_audiences:
            raise AppleTokenInvalidError("Apple token aud must be a scalar allowed string")

        sub = claims.get("sub")
        if not isinstance(sub, str) or not sub.strip() or sub != sub.strip() or len(sub) > 255:
            raise AppleTokenInvalidError("Invalid Apple subject claim")

        return claims

    async def verify_identity_token(
        self,
        identity_token: str,
        *,
        expected_nonce: Optional[str] = None,
    ) -> AppleVerifiedIdentity:
        claims = await self._verify_apple_rs256_jwt(
            identity_token,
            allowed_audiences=self._allowed_audiences,
            require_nonce=True,
        )
        token_nonce = claims.get("nonce")
        if not isinstance(token_nonce, str) or not token_nonce.strip():
            raise AppleTokenInvalidError("Apple identity token missing nonce")
        if expected_nonce is not None and not hmac.compare_digest(
            token_nonce, expected_nonce
        ):
            raise AppleTokenInvalidError("Apple identity token nonce mismatch")
        return AppleVerifiedIdentity(
            subject=claims["sub"],
            audience=claims["aud"],
            nonce=token_nonce,
            email=_normalize_optional_email(claims.get("email")),
        )

    async def exchange_authorization_code(
        self,
        authorization_code: str,
        *,
        client_id: str,
        expected_subject: str,
        expected_nonce: Optional[str] = None,
    ) -> AppleCodeExchangeResult:
        if client_id not in self._allowed_audiences:
            raise ValueError(f"Unexpected client_id {client_id!r}")
        client_secret = self.mint_client_secret(client_id=client_id)
        try:
            resp = await self._http_client.post_form(
                self._token_url,
                {
                    "client_id": client_id,
                    "client_secret": client_secret,
                    "code": authorization_code,
                    "grant_type": "authorization_code",
                },
                max_bytes=_TOKEN_REVOKE_MAX_BODY_BYTES,
            )
        except AppleTransportError as exc:
            raise AppleUpstreamUnavailableError(f"Apple /auth/token transport error: {exc}") from exc

        if resp.status >= 500 or resp.status in (408, 425, 429):
            raise AppleUpstreamUnavailableError(f"Apple /auth/token HTTP {resp.status}")
        if 400 <= resp.status < 500:
            raise AppleTokenExchangeAuthError(
                f"Apple /auth/token rejected authorization_code (HTTP {resp.status})"
            )
        if resp.status != 200:
            raise AppleUpstreamUnavailableError(
                f"Apple /auth/token unexpected HTTP {resp.status}"
            )

        try:
            doc = json.loads(resp.body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError) as exc:
            raise AppleUpstreamUnavailableError("Invalid JSON from Apple /auth/token") from exc
        if not isinstance(doc, dict):
            raise AppleUpstreamUnavailableError("Unexpected /auth/token response shape")

        refresh_token = doc.get("refresh_token")
        exchanged_id_token = doc.get("id_token")
        if not isinstance(refresh_token, str) or not refresh_token:
            raise AppleTokenExchangeAuthError("Apple /auth/token missing refresh_token")
        if not isinstance(exchanged_id_token, str) or not exchanged_id_token:
            raise AppleTokenExchangeAuthError("Apple /auth/token missing id_token")

        try:
            exchanged_claims = await self._verify_apple_rs256_jwt(
                exchanged_id_token,
                allowed_audiences=(client_id,),
                require_nonce=False,
            )
        except AppleTokenInvalidError as exc:
            raise AppleTokenExchangeAuthError(str(exc)) from exc

        if expected_nonce is not None and "nonce" in exchanged_claims:
            ex_nonce = exchanged_claims.get("nonce")
            if not isinstance(ex_nonce, str) or not hmac.compare_digest(ex_nonce, expected_nonce):
                raise AppleTokenExchangeAuthError("Exchanged id_token nonce mismatch")

        if not hmac.compare_digest(exchanged_claims["sub"], expected_subject):
            raise AppleTokenExchangeAuthError(
                "Exchanged id_token subject does not match identity_token subject"
            )

        return AppleCodeExchangeResult(
            refresh_token=refresh_token,
            subject=exchanged_claims["sub"],
            audience=exchanged_claims["aud"],
            email=_normalize_optional_email(exchanged_claims.get("email")),
        )

    async def revoke_refresh_token(
        self,
        refresh_token: str,
        *,
        client_id: str,
    ) -> RevokeOutcome:
        if client_id not in self._allowed_audiences:
            return RevokeTerminalFailure(error_code="invalid_client_config")
        try:
            client_secret = self.mint_client_secret(client_id=client_id)
        except Exception:  # noqa: BLE001
            return RevokeTerminalFailure(error_code="client_secret_signing_failed")

        try:
            resp = await self._http_client.post_form(
                self._revoke_url,
                {
                    "client_id": client_id,
                    "client_secret": client_secret,
                    "token": refresh_token,
                    "token_type_hint": "refresh_token",
                },
                max_bytes=_TOKEN_REVOKE_MAX_BODY_BYTES,
            )
        except AppleTransportTimeoutError:
            return RevokeRetryableFailure(error_code="upstream_timeout")
        except AppleTransportCapacityError:
            return RevokeRetryableFailure(error_code="upstream_capacity")
        except AppleTransportRedirectError:
            return RevokeTerminalFailure(error_code="unsafe_redirect")
        except AppleTransportError:
            return RevokeRetryableFailure(error_code="upstream_transport_error")

        if not (100 <= resp.status <= 599):
            return RevokeRetryableFailure(error_code="upstream_transport_error")
        if resp.status in (200, 202, 204):
            return RevokeSucceeded(http_status=resp.status)
        if resp.status in (201, 203):
            return RevokeRetryableFailure(
                error_code=f"unexpected_http_{resp.status}",
                http_status=resp.status,
            )
        if resp.status in (408, 425, 429) or 500 <= resp.status <= 599:
            return RevokeRetryableFailure(
                error_code=_extract_apple_error_code(
                    resp.body, fallback=f"http_{resp.status}"
                ),
                http_status=resp.status,
                retry_after_seconds=_parse_retry_after(resp.headers.get("retry-after")),
            )
        if 400 <= resp.status < 500:
            return RevokeTerminalFailure(
                error_code=_extract_apple_error_code(
                    resp.body, fallback=f"http_{resp.status}"
                ),
                http_status=resp.status,
            )
        if 300 <= resp.status < 400:
            return RevokeTerminalFailure(
                error_code=f"http_{resp.status}",
                http_status=resp.status,
            )
        return RevokeRetryableFailure(
            error_code=f"unexpected_http_{resp.status}",
            http_status=resp.status,
        )
