# backend/tests/test_minio_s3_e2e.py
"""Offline loopback HTTP E2E tests for S3CompatibleStorageProvider + FastAPI 307 redirect.

Zero Docker or external network dependency (CI 0-skip compliant):
- Uses a pure Python ``ThreadingHTTPServer`` on ``127.0.0.1:0`` as an S3/MinIO double.
- Verifies real ``AppSettings`` + ``S3CompatibleStorageProvider`` + ``POST /training-sets/meta``
  + cross-origin ``307`` redirect preserving ``GET`` and stripping ``Authorization: Bearer ...``
  + CRC32/SHA-256 byte parity + ``mode=json`` + ``POST /confirm`` -> post-``sent`` ``409``
  + ``404 NoSuchKey`` handling + unreachable S3 endpoint alongside ``/readyz`` ``"s3_configured"``.
"""
from __future__ import annotations

import asyncio
import hashlib
import http.server
import io
import logging
import socketserver
import threading
import time
import zipfile
import zlib
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import httpx
import jwt
from fastapi.testclient import TestClient

import app.routes as routes
from app.config import AppSettings
from app.lease_repo import InMemoryLeaseRepository, MetaRow
from app.main import app

_JWT_SECRET = "p0-2-loopback-s3-e2e-jwt-secret-key-32bytes-min"
_S3_ACCESS_KEY = "MINIO_RO_LOOPBACK_AK"
_S3_SECRET_KEY = "MINIO_RO_LOOPBACK_SK_SECRET"
_REQUIRED_SIG_PARAMS = (
    "X-Amz-Algorithm",
    "X-Amz-Credential",
    "X-Amz-Date",
    "X-Amz-Expires",
    "X-Amz-SignedHeaders",
    "X-Amz-Signature",
)


def _build_zip_bytes(
    inner_name: str = "kline_sample.sqlite",
    payload: bytes = b"kline-v3-bytes",
) -> tuple[bytes, str, str]:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(inner_name, payload)
    raw = buf.getvalue()
    crc32 = f"{zlib.crc32(raw) & 0xFFFFFFFF:08x}"
    sha256 = hashlib.sha256(raw).hexdigest()
    return raw, crc32, sha256


def _make_jwt(sub: str = "loopback_user_a", exp_offset: int = 300) -> str:
    return jwt.encode(
        {"sub": sub, "exp": int(time.time()) + exp_offset},
        _JWT_SECRET,
        algorithm="HS256",
    )


class _ThreadingLoopbackServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


class _LoopbackS3Double:
    def __init__(self, server: _ThreadingLoopbackServer, captured: list[dict]) -> None:
        self._server = server
        self.captured_requests = captured
        self.port = server.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}"
        self._closed = False

    def close(self) -> None:
        if not self._closed:
            self._closed = True
            self._server.shutdown()
            self._server.server_close()


def _resolve_loopback_s3_response(
    objects: dict[str, bytes],
    path: str,
    query: dict[str, list[str]],
    headers_lower: dict[str, str],
) -> tuple[int, str, bytes]:
    if "authorization" in headers_lower:
        return 400, "application/xml", b"<Error><Code>InvalidArgument</Code></Error>"
    if not all(query.get(k, [""])[0] for k in _REQUIRED_SIG_PARAMS):
        return 403, "application/xml", b"<Error><Code>AccessDenied</Code></Error>"
    if query["X-Amz-Algorithm"][0] != "AWS4-HMAC-SHA256":
        return 403, "application/xml", b"<Error><Code>AccessDenied</Code></Error>"
    payload = objects.get(path)
    if payload is None:
        return 404, "application/xml", b"<Error><Code>NoSuchKey</Code></Error>"
    return 200, "application/zip", payload


def _make_loopback_handler(
    objects: dict[str, bytes],
    captured: list[dict],
    lock: threading.Lock,
) -> type[http.server.BaseHTTPRequestHandler]:
    class _Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A002
            del format, args

        def _handle(self, send_body: bool) -> None:
            parsed = urlsplit(self.path)
            query = parse_qs(parsed.query, keep_blank_values=True)
            headers_lower = {k.lower(): v for k, v in self.headers.items()}
            with lock:
                captured.append(
                    {
                        "method": self.command,
                        "path": parsed.path,
                        "query": query,
                        "headers": headers_lower,
                    }
                )
            status, content_type, body = _resolve_loopback_s3_response(
                objects, parsed.path, query, headers_lower
            )
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if send_body:
                self.wfile.write(body)

        def do_GET(self) -> None:
            self._handle(send_body=True)

        def do_HEAD(self) -> None:
            self._handle(send_body=False)

    return _Handler


@contextmanager
def _start_loopback_s3(objects: dict[str, bytes]) -> Iterator[_LoopbackS3Double]:
    captured: list[dict] = []
    lock = threading.Lock()
    handler_cls = _make_loopback_handler(objects, captured, lock)
    server = _ThreadingLoopbackServer(("127.0.0.1", 0), handler_cls)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    double = _LoopbackS3Double(server, captured)
    try:
        yield double
    finally:
        double.close()
        thread.join(timeout=2.0)


def _isolate_aws_env(monkeypatch, tmp_path: Path) -> None:
    for var in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_PROFILE"):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv("AWS_SHARED_CREDENTIALS_FILE", str(tmp_path / "nonexistent-aws-creds"))


def _s3_settings(endpoint_url: str, *, key_prefix: str = "e2e/v3/") -> AppSettings:
    return AppSettings(
        auth_mode="strict",
        auth_jwt_secret=_JWT_SECRET,
        storage_backend="s3",
        s3_endpoint_url=endpoint_url,
        s3_bucket="kline-private-e2e",
        s3_region="us-east-1",
        s3_access_key_id=_S3_ACCESS_KEY,
        s3_secret_access_key=_S3_SECRET_KEY,
        s3_addressing_style="path",
        s3_key_prefix=key_prefix,
        s3_presign_ttl_seconds=300,
        s3_allow_insecure_http=False,
        scheduler_mode="reclaim_only",
        rate_limit_enabled=False,
    )


async def _asgi_get_follow_redirects(url: str, *, params: dict, headers: dict) -> httpx.Response:
    async with httpx.AsyncClient(
        mounts={"http://testserver": httpx.ASGITransport(app=app)},
        follow_redirects=True,
        timeout=5.0,
    ) as async_client:
        return await async_client.get(url, params=params, headers=headers)


@dataclass(frozen=True)
class _ZipArtifact:
    ts_id: int
    lease_id: str
    object_path: str
    zip_bytes: bytes
    crc32: str
    sha256: str


def _assert_307_and_cross_origin_download(
    client: TestClient,
    s3_srv: _LoopbackS3Double,
    artifact: _ZipArtifact,
    auth_headers: dict[str, str],
) -> None:
    r_307 = client.get(
        f"/training-set/{artifact.ts_id}/download",
        params={"lease_id": artifact.lease_id},
        headers=auth_headers,
        follow_redirects=False,
    )
    assert r_307.status_code == 307
    assert r_307.headers["cache-control"] == "no-store"
    assert "authorization" in r_307.headers["vary"].lower()
    loc = r_307.headers["location"]
    assert loc.startswith(f"{s3_srv.base_url}{artifact.object_path}?")
    assert "X-Amz-Signature=" in loc

    before_redirect_count = len(s3_srv.captured_requests)
    dl_resp = asyncio.run(
        _asgi_get_follow_redirects(
            f"http://testserver/training-set/{artifact.ts_id}/download",
            params={"lease_id": artifact.lease_id},
            headers=auth_headers,
        )
    )
    assert dl_resp.status_code == 200
    assert dl_resp.content == artifact.zip_bytes
    assert f"{zlib.crc32(dl_resp.content) & 0xFFFFFFFF:08x}" == artifact.crc32
    assert hashlib.sha256(dl_resp.content).hexdigest() == artifact.sha256

    s3_get_reqs = [
        r
        for r in s3_srv.captured_requests[before_redirect_count:]
        if r["path"] == artifact.object_path
    ]
    assert len(s3_get_reqs) == 1
    assert s3_get_reqs[0]["method"] == "GET"
    assert "authorization" not in s3_get_reqs[0]["headers"]


def teardown_function() -> None:
    app.dependency_overrides.clear()


def test_loopback_s3_307_redirect_strips_bearer_verifies_zip_and_confirm_409(
    monkeypatch, tmp_path: Path, caplog
) -> None:
    _isolate_aws_env(monkeypatch, tmp_path)
    zip_bytes, expected_crc32, expected_sha256 = _build_zip_bytes()
    object_path = "/kline-private-e2e/e2e/v3/600519_202501.zip"

    with _start_loopback_s3({object_path: zip_bytes}) as s3_srv:
        assert httpx.get(f"{s3_srv.base_url}{object_path}", timeout=5.0).status_code == 403

        settings = _s3_settings(s3_srv.base_url)
        provider = routes.build_storage_provider(settings)
        repo = InMemoryLeaseRepository(
            rows=[
                MetaRow(
                    id=101,
                    stock_code="600519",
                    stock_name="贵州茅台",
                    filename="600519_202501.zip",
                    schema_version=3,
                    content_hash=expected_crc32,
                    file_path="600519_202501.zip",
                )
            ]
        )
        app.dependency_overrides[routes.get_settings] = lambda: settings
        app.dependency_overrides[routes.get_repository] = lambda: repo
        app.dependency_overrides[routes.get_storage_provider] = lambda: provider
        app.dependency_overrides[routes.get_rate_limiter] = lambda: None

        tok = _make_jwt("tenant_loopback_1")
        auth_headers = {"Authorization": f"Bearer {tok}"}

        with caplog.at_level(logging.DEBUG, logger="app"):
            client = TestClient(app)
            meta_resp = client.post(
                "/training-sets/meta", params={"count": 1}, headers=auth_headers
            )
            assert meta_resp.status_code == 200
            meta_body = meta_resp.json()
            ts_id = meta_body["sets"][0]["id"]
            lease_id = meta_body["lease_id"]
            assert meta_body["sets"][0]["content_hash"] == expected_crc32

            _assert_307_and_cross_origin_download(
                client,
                s3_srv,
                _ZipArtifact(
                    ts_id=ts_id,
                    lease_id=lease_id,
                    object_path=object_path,
                    zip_bytes=zip_bytes,
                    crc32=expected_crc32,
                    sha256=expected_sha256,
                ),
                auth_headers,
            )

            r_json = client.get(
                f"/training-set/{ts_id}/download",
                params={"lease_id": lease_id, "mode": "json"},
                headers=auth_headers,
            )
            assert r_json.status_code == 200
            assert r_json.headers["cache-control"] == "no-store"
            json_body = r_json.json()
            assert 1 <= json_body["expires_in"] <= 300
            assert json_body["content_hash"] == expected_crc32
            json_dl = httpx.get(json_body["download_url"], timeout=5.0)
            assert json_dl.status_code == 200
            assert json_dl.content == zip_bytes

            cf_resp = client.post(
                f"/training-set/{ts_id}/confirm",
                params={"lease_id": lease_id},
                headers=auth_headers,
            )
            assert cf_resp.status_code == 200
            assert cf_resp.json() == {"ok": True}

            before_count = len(s3_srv.captured_requests)
            r_after_confirm = client.get(
                f"/training-set/{ts_id}/download",
                params={"lease_id": lease_id},
                headers=auth_headers,
                follow_redirects=False,
            )
            assert r_after_confirm.status_code == 409
            assert r_after_confirm.json() == {"error": "lease_expired"}
            assert len(s3_srv.captured_requests) == before_count

        app_logs = "\n".join(r.getMessage() for r in caplog.records if r.name.startswith("app"))
        for secret in (tok, _JWT_SECRET, _S3_ACCESS_KEY, _S3_SECRET_KEY, "X-Amz-Signature"):
            assert secret not in app_logs


def test_loopback_s3_missing_object_and_unreachable_endpoint_with_readyz(
    monkeypatch, tmp_path: Path
) -> None:
    _isolate_aws_env(monkeypatch, tmp_path)

    with _start_loopback_s3(objects={}) as s3_srv:
        settings = _s3_settings(s3_srv.base_url)
        provider = routes.build_storage_provider(settings)
        repo = InMemoryLeaseRepository(
            rows=[
                MetaRow(
                    id=202,
                    stock_code="000001",
                    stock_name="平安银行",
                    filename="000001_missing.zip",
                    schema_version=3,
                    content_hash="abcd1234",
                    file_path="000001_missing.zip",
                )
            ]
        )
        app.dependency_overrides[routes.get_settings] = lambda: settings
        app.dependency_overrides[routes.get_repository] = lambda: repo
        app.dependency_overrides[routes.get_storage_provider] = lambda: provider
        app.dependency_overrides[routes.get_rate_limiter] = lambda: None

        tok = _make_jwt("tenant_missing_obj")
        auth_headers = {"Authorization": f"Bearer {tok}"}
        client = TestClient(app)

        ready_resp = client.get("/readyz")
        assert ready_resp.status_code == 200
        assert ready_resp.json() == {
            "status": "ok",
            "database": "inmemory",
            "storage": "s3_configured",
        }

        meta = client.post("/training-sets/meta", params={"count": 1}, headers=auth_headers).json()
        missing_resp = asyncio.run(
            _asgi_get_follow_redirects(
                "http://testserver/training-set/202/download",
                params={"lease_id": meta["lease_id"]},
                headers=auth_headers,
            )
        )
        assert missing_resp.status_code == 404
        assert not any(r["method"] == "HEAD" for r in s3_srv.captured_requests)

        reclaimed = asyncio.run(
            repo.rollback_expired(now=datetime.now(UTC) + timedelta(minutes=15))
        )
        assert reclaimed == [202]
        assert repo.get_user_lease(202, "tenant_missing_obj") is None

        # Stop S3: /readyz still reports s3_configured, signed redirect fetch fails cleanly
        s3_srv.close()
        ready_down = client.get("/readyz")
        assert ready_down.status_code == 200
        assert ready_down.json() == {
            "status": "ok",
            "database": "inmemory",
            "storage": "s3_configured",
        }

        meta2 = client.post("/training-sets/meta", params={"count": 1}, headers=auth_headers).json()
        r_down_307 = client.get(
            "/training-set/202/download",
            params={"lease_id": meta2["lease_id"]},
            headers=auth_headers,
            follow_redirects=False,
        )
        assert r_down_307.status_code == 307
        try:
            httpx.get(r_down_307.headers["location"], timeout=2.0)
            raise AssertionError("Expected unreachable loopback S3 endpoint to raise ConnectError")
        except httpx.ConnectError:
            pass
