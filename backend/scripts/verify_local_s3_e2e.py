#!/usr/bin/env python3
"""Live Docker E2E runner for P0-2 S3/MinIO (`local-s3`) + PostgreSQL 15.12 + API + B4 reclaim_only.

Exercises without mutating checked-in ``backend/docker-compose.prod.yml``:
1. Isolated temp compose override + ``--profile local-s3`` (PG 15.12 + MinIO + API + B4).
2. MinIO IAM separation via ``mc``: private bucket (anonymous GET -> 403) + prefix-scoped
   ``s3:GetObject``-only API user (PutObject / DeleteObject -> 403 AccessDenied).
3. Object-First -> Catalog-Second upload & DB registration.
4. Authenticated JWT flow: ``POST /training-sets/meta`` -> ``307`` redirect download (Bearer
   stripping, CRC32 & SHA-256 parity) -> ``mode=json`` -> retry TTL check -> simulated expiry
   -> ``409 lease_expired`` -> second lease ``POST /confirm`` -> post-``sent`` ``409``.
5. Missing-object (``NoSuchKey``) DB row: API signs ``307`` without hot-path ``HeadObject``,
   MinIO returns ``404 NoSuchKey``, client skips ``/confirm``, B4 ``reclaim_only`` reclaims lease.
6. Stopping MinIO container: ``/readyz`` honestly reports ``"storage": "s3_configured"`` (200)
   while signed URL download fails cleanly.
7. Guaranteed ``try ... finally`` teardown (``down -v --rmi local --remove-orphans``).
"""
from __future__ import annotations

import asyncio
import hashlib
import io
import math
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import zipfile
import zlib
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from uuid import uuid4

import asyncpg
import boto3
import httpx
import jwt
from botocore.config import Config
from botocore.exceptions import ClientError

REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
PROD_COMPOSE_PATH = BACKEND_DIR / "docker-compose.prod.yml"
SCHEMA_SQL_PATH = BACKEND_DIR / "sql" / "schema.sql"
DEPLOY_CLOUD_PATH = BACKEND_DIR / "DEPLOY_CLOUD.md"

_JWT_SECRET = "p0-2-live-minio-e2e-jwt-secret-key-32bytes-minimum"
_MINIO_ADMIN_USER = "minioadmin"
_MINIO_ADMIN_PASS = "minioadmin_e2e_secret"
_RO_API_USER = "kline_api_ro_user"
_RO_API_PASS = "kline_api_ro_secret_12345"
_BUCKET = "kline-e2e-private"
_KEY_PREFIX = "prod/v3/"


@dataclass(frozen=True)
class _SeededCatalog:
    id1: int
    id2: int
    id3_missing: int
    key1: str
    zip1_bytes: bytes
    zip1_crc32: str
    zip1_sha256: str


@dataclass(frozen=True)
class _E2EContext:
    api_base_url: str
    minio_endpoint: str
    host_db_dsn: str
    user_id: str
    auth_headers: dict[str, str]
    seeded: _SeededCatalog


def _log(msg: str) -> None:
    print(f"[local-s3-e2e] {msg}", flush=True)


def _free_local_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _make_zip_bytes(inner_name: str, payload: bytes) -> tuple[bytes, str, str]:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(inner_name, payload)
    raw = buf.getvalue()
    crc32 = f"{zlib.crc32(raw) & 0xFFFFFFFF:08x}"
    sha256 = hashlib.sha256(raw).hexdigest()
    return raw, crc32, sha256


def _make_jwt(sub: str, exp_offset: int = 600) -> str:
    return jwt.encode(
        {"sub": sub, "exp": int(time.time()) + exp_offset},
        _JWT_SECRET,
        algorithm="HS256",
    )


def _build_s3_client(endpoint_url: str, access_key: str, secret_key: str):
    return boto3.client(
        "s3",
        endpoint_url=endpoint_url,
        region_name="us-east-1",
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        config=Config(
            signature_version="s3v4",
            s3={"addressing_style": "path"},
            request_checksum_calculation="when_required",
            response_checksum_validation="when_required",
        ),
    )


def _wait_for_http_ready(base_url: str, *, timeout_sec: float = 60.0) -> dict:
    deadline = time.monotonic() + timeout_sec
    last_err = "timeout"
    while time.monotonic() < deadline:
        try:
            resp = httpx.get(f"{base_url}/readyz", timeout=3.0)
            if resp.status_code == 200:
                data = resp.json()
                if data.get("status") == "ok" and data.get("storage") == "s3_configured":
                    return data
                last_err = f"unexpected /readyz payload: {data}"
            else:
                last_err = f"status={resp.status_code} body={resp.text}"
        except Exception as exc:  # noqa: BLE001
            last_err = repr(exc)
        time.sleep(0.5)
    raise AssertionError(f"API /readyz did not become ready within {timeout_sec}s: {last_err}")


async def _wait_and_apply_schema(
    host_db_dsn: str,
    schema_sql: str,
    *,
    timeout_sec: float = 45.0,
) -> None:
    deadline = time.monotonic() + timeout_sec
    last_exc: Exception | None = None
    while time.monotonic() < deadline:
        try:
            conn = await asyncpg.connect(host_db_dsn)
            try:
                await conn.execute(schema_sql)
                return
            finally:
                await conn.close()
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            await asyncio.sleep(0.5)
    raise AssertionError(f"PostgreSQL schema setup timed out: {last_exc}")


async def _insert_catalog_row(
    host_db_dsn: str,
    *,
    stock_code: str,
    stock_name: str,
    start_dt: int,
    file_path: str,
    content_hash: str,
) -> int:
    conn = await asyncpg.connect(host_db_dsn)
    try:
        row_id = await conn.fetchval(
            """
            INSERT INTO public.training_sets (
                stock_code, stock_name, start_datetime, end_datetime,
                schema_version, file_path, content_hash
            )
            VALUES ($1, $2, $3, $4, 3, $5, $6)
            RETURNING id
            """,
            stock_code,
            stock_name,
            start_dt,
            start_dt + 3600,
            file_path,
            content_hash,
        )
        return int(row_id)
    finally:
        await conn.close()


async def _fetch_lease_row(host_db_dsn: str, user_id: str, ts_id: int) -> dict | None:
    conn = await asyncpg.connect(host_db_dsn)
    try:
        row = await conn.fetchrow(
            """
            SELECT status, lease_id, leased_at, lease_expires_at
            FROM public.user_training_sets
            WHERE user_id = $1 AND training_set_id = $2
            """,
            user_id,
            ts_id,
        )
        return None if row is None else dict(row)
    finally:
        await conn.close()


async def _clamp_lease_remaining_45s_in_db(host_db_dsn: str, user_id: str, ts_id: int) -> None:
    conn = await asyncpg.connect(host_db_dsn)
    try:
        updated = await conn.execute(
            """
            UPDATE public.user_training_sets
               SET leased_at = NOW() - INTERVAL '555 seconds',
                   lease_expires_at = NOW() + INTERVAL '45 seconds'
             WHERE user_id = $1 AND training_set_id = $2 AND status = 'reserved'
            """,
            user_id,
            ts_id,
        )
        assert updated == "UPDATE 1", f"Expected UPDATE 1, got {updated}"
    finally:
        await conn.close()


async def _expire_lease_in_db(host_db_dsn: str, user_id: str, ts_id: int) -> None:
    conn = await asyncpg.connect(host_db_dsn)
    try:
        updated = await conn.execute(
            """
            UPDATE public.user_training_sets
               SET leased_at = NOW() - INTERVAL '11 minutes',
                   lease_expires_at = NOW() - INTERVAL '5 seconds'
             WHERE user_id = $1 AND training_set_id = $2 AND status = 'reserved'
            """,
            user_id,
            ts_id,
        )
        assert updated == "UPDATE 1", f"Expected UPDATE 1, got {updated}"
    finally:
        await conn.close()


async def _wait_for_b4_reclaim(
    host_db_dsn: str,
    user_id: str,
    ts_id: int,
    *,
    timeout_sec: float = 15.0,
) -> None:
    deadline = time.monotonic() + timeout_sec
    while time.monotonic() < deadline:
        row = await _fetch_lease_row(host_db_dsn, user_id, ts_id)
        if row is None:
            return
        await asyncio.sleep(0.4)
    raise AssertionError(
        f"B4 reclaim_only did not delete expired lease (user={user_id}, id={ts_id})"
        f" within {timeout_sec}s"
    )


def _setup_minio_iam_ro_user(minio_container_id: str) -> None:
    policy_json = (
        '{"Version":"2012-10-17","Statement":[{"Effect":"Allow",'
        '"Action":["s3:GetObject"],'
        f'"Resource":["arn:aws:s3:::{_BUCKET}/{_KEY_PREFIX}*"]'
        "}]}"
    )
    script = (
        "set -e\n"
        f"mc alias set local http://127.0.0.1:9000 {_MINIO_ADMIN_USER} {_MINIO_ADMIN_PASS}\n"
        f"mc mb --ignore-existing local/{_BUCKET}\n"
        f"cat <<'EOF' > /tmp/kline_ro_policy.json\n{policy_json}\nEOF\n"
        "mc admin policy create local kline-ro-policy /tmp/kline_ro_policy.json\n"
        f"mc admin user add local {_RO_API_USER} {_RO_API_PASS}\n"
        f"mc admin policy attach local kline-ro-policy --user {_RO_API_USER}\n"
    )
    subprocess.run(
        ["docker", "exec", minio_container_id, "/bin/sh", "-c", script],
        check=True,
    )


def _assert_iam_boundaries(minio_endpoint: str, uploaded_key: str) -> None:
    anon_resp = httpx.get(f"{minio_endpoint}/{_BUCKET}/{uploaded_key}", timeout=5.0)
    assert anon_resp.status_code == 403, (
        f"Expected 403 for anonymous GET, got {anon_resp.status_code}"
    )
    _log(f"Verified anonymous GET -> {anon_resp.status_code} Forbidden")

    ro_s3 = _build_s3_client(minio_endpoint, _RO_API_USER, _RO_API_PASS)
    for op_name, fn in (
        (
            "PutObject",
            lambda: ro_s3.put_object(
                Bucket=_BUCKET, Key=f"{_KEY_PREFIX}unauthorized_upload.zip", Body=b"denied"
            ),
        ),
        (
            "DeleteObject",
            lambda: ro_s3.delete_object(Bucket=_BUCKET, Key=uploaded_key),
        ),
    ):
        try:
            fn()
            raise AssertionError(f"Expected {op_name} with RO credentials to fail with 403")
        except ClientError as exc:
            status_code = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
            err_code = exc.response.get("Error", {}).get("Code")
            assert status_code == 403, (
                f"{op_name} expected HTTP 403, got {status_code} ({err_code})"
            )
            assert err_code == "AccessDenied", f"{op_name} expected AccessDenied, got {err_code}"
            _log(f"Verified API RO credential {op_name} -> 403 {err_code}")


def _write_isolated_compose_files(
    tmp_dir: Path,
    *,
    db_port: int | None,
    api_port: int | None,
    minio_port: int,
    minio_console_port: int,
    publish_db_and_api: bool = True,
) -> tuple[Path, Path]:
    env_file = tmp_dir / "local-s3.env"
    env_file.write_text(
        "\n".join(
            [
                "POSTGRES_USER=kline_s3_user",
                "POSTGRES_PASSWORD=kline_s3_pg_password",
                "POSTGRES_DB=kline_s3_db",
                "DATABASE_URL=postgresql://kline_s3_user:kline_s3_pg_password@db:5432/kline_s3_db",
                f"AUTH_JWT_SECRET={_JWT_SECRET}",
                f"S3_ENDPOINT_URL=http://127.0.0.1:{minio_port}",
                f"S3_BUCKET={_BUCKET}",
                "S3_REGION=us-east-1",
                f"S3_ACCESS_KEY_ID={_RO_API_USER}",
                f"S3_SECRET_ACCESS_KEY={_RO_API_PASS}",
                "S3_ADDRESSING_STYLE=path",
                f"S3_KEY_PREFIX={_KEY_PREFIX}",
                "S3_PRESIGN_TTL_SECONDS=300",
                f"MINIO_ROOT_USER={_MINIO_ADMIN_USER}",
                f"MINIO_ROOT_PASSWORD={_MINIO_ADMIN_PASS}",
                "LEASE_RECLAIM_INTERVAL_SECONDS=1",
                "RATE_LIMIT_WINDOW_SECONDS=60",
                "RATE_LIMIT_IP_MAX_REQUESTS=30",
                "RATE_LIMIT_USER_MAX_REQUESTS=100",
                "CADDY_SITE_ADDRESS=localhost",
            ]
        )
        + "\n",
        encoding="utf-8",
    )

    override_lines = ["services:"]
    if publish_db_and_api:
        assert db_port is not None and api_port is not None
        override_lines.extend(
            [
                "  db:",
                "    ports: !override",
                f'      - "127.0.0.1:{db_port}:5432"',
                "    networks: !override",
                "      - public",
                "      - internal",
                "  api:",
                "    ports: !override",
                f'      - "127.0.0.1:{api_port}:8000"',
                "    networks: !override",
                "      - public",
                "      - internal",
                "  scheduler:",
                "    networks: !override",
                "      - public",
                "      - internal",
            ]
        )
    override_lines.extend(
        [
            "  minio:",
            "    ports: !override",
            f'      - "127.0.0.1:{minio_port}:9000"',
            f'      - "127.0.0.1:{minio_console_port}:9001"',
        ]
    )

    override_yml = tmp_dir / "override.yml"
    override_yml.write_text("\n".join(override_lines) + "\n", encoding="utf-8")
    return env_file, override_yml


def _seed_object_first_then_catalog(minio_endpoint: str, host_db_dsn: str) -> _SeededCatalog:
    zip1_bytes, zip1_crc32, zip1_sha256 = _make_zip_bytes("item1.sqlite", b"payload-item-1")
    zip2_bytes, zip2_crc32, _ = _make_zip_bytes("item2.sqlite", b"payload-item-2")
    file1 = "600519_1756656000.zip"
    file2 = "600519_1756659600.zip"
    file3_missing = "000001_1756663200.zip"
    key1 = f"{_KEY_PREFIX}{file1}"
    key2 = f"{_KEY_PREFIX}{file2}"

    admin_s3 = _build_s3_client(minio_endpoint, _MINIO_ADMIN_USER, _MINIO_ADMIN_PASS)
    admin_s3.put_object(Bucket=_BUCKET, Key=key1, Body=zip1_bytes, ContentType="application/zip")
    admin_s3.put_object(Bucket=_BUCKET, Key=key2, Body=zip2_bytes, ContentType="application/zip")
    head1 = admin_s3.head_object(Bucket=_BUCKET, Key=key1)
    assert int(head1["ContentLength"]) == len(zip1_bytes)
    _log("Object-First upload & HeadObject verification complete")

    _assert_iam_boundaries(minio_endpoint, key1)

    id1 = asyncio.run(
        _insert_catalog_row(
            host_db_dsn,
            stock_code="600519",
            stock_name="贵州茅台",
            start_dt=1756656000,
            file_path=file1,
            content_hash=zip1_crc32,
        )
    )
    id2 = asyncio.run(
        _insert_catalog_row(
            host_db_dsn,
            stock_code="600519",
            stock_name="贵州茅台",
            start_dt=1756659600,
            file_path=file2,
            content_hash=zip2_crc32,
        )
    )
    id3_missing = asyncio.run(
        _insert_catalog_row(
            host_db_dsn,
            stock_code="000001",
            stock_name="平安银行",
            start_dt=1756663200,
            file_path=file3_missing,
            content_hash="deadbeef",
        )
    )
    _log(f"Catalog-Second rows inserted: id1={id1}, id2={id2}, id3_missing={id3_missing}")
    return _SeededCatalog(
        id1=id1,
        id2=id2,
        id3_missing=id3_missing,
        key1=key1,
        zip1_bytes=zip1_bytes,
        zip1_crc32=zip1_crc32,
        zip1_sha256=zip1_sha256,
    )


def _verify_307_json_and_retry(ctx: _E2EContext, lease1: str) -> None:
    r307 = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
        params={"lease_id": lease1},
        headers=ctx.auth_headers,
        follow_redirects=False,
        timeout=10.0,
    )
    assert r307.status_code == 307
    assert r307.headers["cache-control"] == "no-store"
    assert "authorization" in r307.headers["vary"].lower()
    presigned_loc = r307.headers["location"]
    assert presigned_loc.startswith(f"{ctx.minio_endpoint}/{_BUCKET}/{ctx.seeded.key1}?")

    leak_check = httpx.get(presigned_loc, headers=ctx.auth_headers, timeout=5.0)
    assert leak_check.status_code == 400, (
        f"Expected MinIO to reject Authorization+SigV4 with 400, got {leak_check.status_code}"
    )

    with httpx.Client(follow_redirects=True, timeout=10.0) as client:
        dl1 = client.get(
            f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
            params={"lease_id": lease1},
            headers=ctx.auth_headers,
        )
    assert dl1.status_code == 200, dl1.text
    assert dl1.content == ctx.seeded.zip1_bytes
    assert f"{zlib.crc32(dl1.content) & 0xFFFFFFFF:08x}" == ctx.seeded.zip1_crc32
    assert hashlib.sha256(dl1.content).hexdigest() == ctx.seeded.zip1_sha256
    _log("Verified 307 redirect -> Bearer stripped -> 200 zip CRC32 & SHA-256 match")

    db_lease1 = asyncio.run(_fetch_lease_row(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id1))
    assert db_lease1 is not None
    j1 = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
        params={"lease_id": lease1, "mode": "json"},
        headers=ctx.auth_headers,
        timeout=10.0,
    )
    assert j1.status_code == 200
    assert j1.headers["cache-control"] == "no-store"
    j1_body = j1.json()
    rem_before = (db_lease1["lease_expires_at"] - datetime.now(UTC)).total_seconds()
    assert 1 <= j1_body["expires_in"] <= min(300, math.ceil(rem_before))

    time.sleep(1.2)
    j1_retry = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
        params={"lease_id": lease1, "mode": "json"},
        headers=ctx.auth_headers,
        timeout=10.0,
    )
    assert j1_retry.status_code == 200
    j1_retry_body = j1_retry.json()
    rem_after = (db_lease1["lease_expires_at"] - datetime.now(UTC)).total_seconds()
    assert j1_retry_body["expires_in"] <= j1_body["expires_in"]
    assert j1_retry_body["expires_in"] <= min(300, math.ceil(rem_after))
    db_lease1_after = asyncio.run(
        _fetch_lease_row(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id1)
    )
    assert db_lease1_after is not None
    assert db_lease1_after["lease_expires_at"] == db_lease1["lease_expires_at"]
    _log("Verified mode=json & valid-lease retry TTL bounded without extending lease")

    # Verify < 300s lease remainder clamping against live API + MinIO
    asyncio.run(_clamp_lease_remaining_45s_in_db(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id1))
    j1_clamped = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
        params={"lease_id": lease1, "mode": "json"},
        headers=ctx.auth_headers,
        timeout=10.0,
    )
    assert j1_clamped.status_code == 200
    clamped_ttl = j1_clamped.json()["expires_in"]
    assert 1 <= clamped_ttl <= 45, f"Expected clamped expires_in in 1..45, got {clamped_ttl}"
    _log(f"Verified <300s lease remainder clamping: expires_in={clamped_ttl}s <= 45s")


def _verify_expiry_confirm_and_missing_reclaim(
    ctx: _E2EContext, lease1: str, lease2: str
) -> None:
    asyncio.run(_expire_lease_in_db(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id1))
    r_exp = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id1}/download",
        params={"lease_id": lease1},
        headers=ctx.auth_headers,
        follow_redirects=False,
        timeout=10.0,
    )
    assert r_exp.status_code == 409
    assert r_exp.json() == {"error": "lease_expired"}
    _log("Verified simulated DB lease expiry -> 409 lease_expired")

    cf2 = httpx.post(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id2}/confirm",
        params={"lease_id": lease2},
        headers=ctx.auth_headers,
        timeout=10.0,
    )
    assert cf2.status_code == 200
    assert cf2.json() == {"ok": True}
    dl2_after = httpx.get(
        f"{ctx.api_base_url}/training-set/{ctx.seeded.id2}/download",
        params={"lease_id": lease2},
        headers=ctx.auth_headers,
        follow_redirects=False,
        timeout=10.0,
    )
    assert dl2_after.status_code == 409
    assert dl2_after.json() == {"error": "lease_expired"}
    _log("Verified POST /confirm -> sent -> post-sent download 409 lease_expired")

    m3 = httpx.post(
        f"{ctx.api_base_url}/training-sets/meta",
        params={"count": 3},
        headers=ctx.auth_headers,
        timeout=10.0,
    )
    assert m3.status_code == 200
    m3_ids = [s["id"] for s in m3.json()["sets"]]
    assert ctx.seeded.id3_missing in m3_ids, (
        f"Expected missing item {ctx.seeded.id3_missing} in {m3_ids}"
    )
    lease3 = m3.json()["lease_id"]

    with httpx.Client(follow_redirects=True, timeout=10.0) as client:
        dl_missing = client.get(
            f"{ctx.api_base_url}/training-set/{ctx.seeded.id3_missing}/download",
            params={"lease_id": lease3},
            headers=ctx.auth_headers,
        )
    assert dl_missing.status_code == 404
    assert "NoSuchKey" in dl_missing.text
    _log("Verified missing S3 object -> API signs 307 without HeadObject -> MinIO 404 NoSuchKey")

    asyncio.run(_expire_lease_in_db(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id3_missing))
    asyncio.run(_wait_for_b4_reclaim(ctx.host_db_dsn, ctx.user_id, ctx.seeded.id3_missing))
    _log("Verified B4 scheduler (reclaim_only) physically reclaimed expired NoSuchKey lease")


def _wait_for_caddy_ready(
    caddy_cid: str,
    ca_cert_path: Path,
    caddy_https_port: int,
    *,
    timeout_sec: float = 30.0,
) -> None:
    deadline = time.monotonic() + timeout_sec
    last_err = "waiting for Caddy internal CA & HTTPS"
    while time.monotonic() < deadline:
        if not ca_cert_path.exists():
            res = subprocess.run(
                [
                    "docker",
                    "exec",
                    caddy_cid,
                    "cat",
                    "/data/caddy/pki/authorities/local/root.crt",
                ],
                capture_output=True,
                text=True,
            )
            if res.returncode == 0 and "BEGIN CERTIFICATE" in res.stdout:
                ca_cert_path.write_text(res.stdout, encoding="utf-8")
        if ca_cert_path.exists():
            try:
                resp = httpx.get(
                    f"https://127.0.0.1:{caddy_https_port}/healthz",
                    verify=str(ca_cert_path),
                    timeout=3.0,
                )
                if resp.status_code == 200:
                    return
                last_err = f"status={resp.status_code}"
            except Exception as exc:  # noqa: BLE001
                last_err = repr(exc)
        time.sleep(0.4)
    raise AssertionError(f"Caddy HTTPS did not become ready within {timeout_sec}s: {last_err}")


def _verify_caddy_https_redirect_and_xff(
    *,
    tmp_dir: Path,
    proj_name: str,
    compose_cmd: list[str],
    minio_endpoint: str,
    seeded: _SeededCatalog,
) -> None:
    import json

    api_cid = subprocess.check_output([*compose_cmd, "ps", "-q", "api"], text=True).strip()
    assert api_cid, "API container ID not found"
    internal_net = f"{proj_name}_internal"
    networks_raw = subprocess.check_output(
        ["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", api_cid],
        text=True,
    )
    api_internal_ip = (json.loads(networks_raw).get(internal_net) or {}).get("IPAddress", "").strip()
    assert api_internal_ip, f"Could not resolve api IP on {internal_net}: {networks_raw}"

    caddy_http_port = _free_local_port()
    caddy_https_port = _free_local_port()
    caddyfile_path = tmp_dir / "Caddyfile.e2e"
    caddyfile_path.write_text(
        (
            "{\n"
            "\tservers {\n"
            "\t\ttrusted_proxies static\n"
            "\t}\n"
            "\tdefault_sni 127.0.0.1\n"
            "\thttp_port 80\n"
            "\thttps_port 443\n"
            "}\n\n"
            "https://localhost, https://127.0.0.1 {\n"
            "\ttls internal\n"
            f"\treverse_proxy {api_internal_ip}:8000 {{\n"
            "\t\theader_up X-Forwarded-For {remote_host}\n"
            "\t\theader_up -X-Real-IP\n"
            "\t}\n"
            "}\n"
        ),
        encoding="utf-8",
    )

    caddy_image = (
        "caddy:2.9.1-alpine@"
        "sha256:b4e3952384eb9524a887633ce65c752dd7c71314d2c2acf98cd5c715aaa534f0"
    )
    caddy_name = f"{proj_name}-caddy"
    ca_cert_path = tmp_dir / "caddy-root.crt"
    caddy_cid: str | None = None
    try:
        caddy_cid = subprocess.check_output(
            [
                "docker",
                "run",
                "-d",
                "--name",
                caddy_name,
                "-p",
                f"127.0.0.1:{caddy_http_port}:80",
                "-p",
                f"127.0.0.1:{caddy_https_port}:443",
                "-v",
                f"{caddyfile_path}:/etc/caddy/Caddyfile:ro",
                caddy_image,
            ],
            text=True,
        ).strip()
        subprocess.run(["docker", "network", "connect", internal_net, caddy_cid], check=True)
        _wait_for_caddy_ready(caddy_cid, ca_cert_path, caddy_https_port)
        _log(
            f"Caddy HTTPS proxy ready (http={caddy_http_port}, https={caddy_https_port}, "
            f"upstream={api_internal_ip}:8000)"
        )

        # 1. HTTP listener must only emit 308 redirect to https://..., never proxy directly
        for path in ("/healthz", "/training-sets/meta"):
            r_http = httpx.get(
                f"http://127.0.0.1:{caddy_http_port}{path}",
                follow_redirects=False,
                timeout=5.0,
            )
            assert r_http.status_code == 308, (
                f"Expected HTTP->HTTPS 308 on {path}, got {r_http.status_code}"
            )
            assert r_http.headers.get("location", "").startswith("https://"), (
                f"Expected https:// redirect Location, got {r_http.headers.get('location')!r}"
            )
        _log("Verified Caddy HTTP listener returns 308 redirect-only to https://")

        # 2. HTTPS reverse proxy serves /healthz, /readyz, and authenticated API routes
        https_base = f"https://127.0.0.1:{caddy_https_port}"
        with httpx.Client(verify=str(ca_cert_path), timeout=10.0) as client:
            hz = client.get(f"{https_base}/healthz")
            assert hz.status_code == 200 and hz.json() == {"status": "ok"}

            rz = client.get(f"{https_base}/readyz")
            assert rz.status_code == 200 and rz.json() == {
                "status": "ok",
                "database": "asyncpg_ok",
                "storage": "s3_configured",
            }

            unauth = client.post(f"{https_base}/training-sets/meta", params={"count": 1})
            assert unauth.status_code == 401

            caddy_headers = {"Authorization": f"Bearer {_make_jwt('caddy_https_e2e_user')}"}
            meta = client.post(
                f"{https_base}/training-sets/meta",
                params={"count": 1},
                headers=caddy_headers,
            )
            assert meta.status_code == 200, meta.text
            assert [s["id"] for s in meta.json()["sets"]] == [seeded.id1]
            caddy_lease = meta.json()["lease_id"]

            dl_json = client.get(
                f"{https_base}/training-set/{seeded.id1}/download",
                params={"lease_id": caddy_lease, "mode": "json"},
                headers=caddy_headers,
            )
            assert dl_json.status_code == 200
            assert dl_json.json()["download_url"].startswith(
                f"{minio_endpoint}/{_BUCKET}/{seeded.key1}?"
            )

            dl_307 = client.get(
                f"{https_base}/training-set/{seeded.id1}/download",
                params={"lease_id": caddy_lease},
                headers=caddy_headers,
                follow_redirects=False,
            )
            assert dl_307.status_code == 307
            dl_zip = client.get(dl_307.headers["location"])
            assert dl_zip.status_code == 200
            assert dl_zip.content == seeded.zip1_bytes
            assert f"{zlib.crc32(dl_zip.content) & 0xFFFFFFFF:08x}" == seeded.zip1_crc32
        _log("Verified Caddy HTTPS reverse proxy serves /healthz, /readyz & authenticated API routes")

        # 3. Spoofed X-Forwarded-For & X-Real-IP overwritten by Caddy -> 429 by real client IP
        hit_429 = False
        with httpx.Client(verify=str(ca_cert_path), timeout=10.0) as client:
            for i in range(1, 41):
                spoof_headers = {
                    "Authorization": f"Bearer {_make_jwt(f'caddy_xff_user_{i}')}",
                    "X-Forwarded-For": f"198.51.100.{i}, 10.0.0.{i}",
                    "X-Real-IP": f"203.0.113.{i}",
                }
                resp = client.post(
                    f"{https_base}/training-sets/meta",
                    params={"count": 1},
                    headers=spoof_headers,
                )
                if resp.status_code == 429:
                    assert resp.json() == {"error": "rate_limited"}
                    assert int(resp.headers["retry-after"]) >= 1
                    hit_429 = True
                    break
                assert resp.status_code == 200, (
                    f"Unexpected status {resp.status_code} before IP 429: {resp.text}"
                )
            assert hit_429, "Expected spoofed-XFF requests through Caddy to trigger IP 429"

            probe_429 = client.post(
                f"{https_base}/training-sets/meta",
                params={"count": 1},
                headers={
                    "Authorization": f"Bearer {_make_jwt('caddy_xff_user_probe')}",
                    "X-Forwarded-For": "203.0.113.254",
                    "X-Real-IP": "203.0.113.254",
                },
            )
            assert probe_429.status_code == 429 and probe_429.json() == {"error": "rate_limited"}

            hz_while_limited = client.get(f"{https_base}/healthz")
            assert hz_while_limited.status_code == 200
        _log("Verified Caddy overwrites spoofed XFF/X-Real-IP -> Uvicorn enforces 429 by real client IP")
    finally:
        if caddy_cid:
            subprocess.run(["docker", "rm", "-f", caddy_cid], check=False, capture_output=True)
        for p in (caddyfile_path, ca_cert_path):
            if p.exists():
                p.unlink()


def _verify_minio_stopped_readyz_and_download_failure(
    compose_cmd: list[str],
    api_base_url: str,
) -> None:
    subprocess.run([*compose_cmd, "stop", "minio"], check=True)
    ready_down = httpx.get(f"{api_base_url}/readyz", timeout=5.0)
    assert ready_down.status_code == 200
    assert ready_down.json() == {
        "status": "ok",
        "database": "asyncpg_ok",
        "storage": "s3_configured",
    }
    _log("Verified /readyz honestly returns 200 s3_configured even when MinIO is stopped")

    user2_headers = {"Authorization": f"Bearer {_make_jwt('live_e2e_user_2')}"}
    m_down = httpx.post(
        f"{api_base_url}/training-sets/meta",
        params={"count": 1},
        headers=user2_headers,
        timeout=10.0,
    )
    assert m_down.status_code == 200
    down_id = m_down.json()["sets"][0]["id"]
    down_lease = m_down.json()["lease_id"]
    r_down_307 = httpx.get(
        f"{api_base_url}/training-set/{down_id}/download",
        params={"lease_id": down_lease},
        headers=user2_headers,
        follow_redirects=False,
        timeout=10.0,
    )
    assert r_down_307.status_code == 307
    try:
        httpx.get(r_down_307.headers["location"], timeout=3.0)
        raise AssertionError("Expected download against stopped MinIO to fail cleanly")
    except httpx.TransportError as exc:
        _log(f"Verified download fails cleanly when MinIO is stopped: {type(exc).__name__}")


def _extract_deploy_cloud_sec32_audit_script() -> str:
    text = DEPLOY_CLOUD_PATH.read_text(encoding="utf-8")
    sec32 = re.search(r"### 3\.2 [\s\S]*?(?=\n---|\n## 4\.)", text)
    assert sec32 is not None, "DEPLOY_CLOUD.md missing §3.2 section"
    snippet_m = re.search(r"python3 -c '\n(.*?)\n[ \t]*'", sec32.group(0), re.DOTALL)
    assert snippet_m is not None, "DEPLOY_CLOUD.md §3.2 missing inline python3 audit script"
    audit_src = textwrap.dedent(snippet_m.group(1))
    assert "asyncpg" not in audit_src, "§3.2 host audit script must not import asyncpg"
    assert "DATABASE_URL" not in audit_src, "§3.2 host audit script must not reference DATABASE_URL"
    return audit_src


def _extract_deploy_cloud_sec32_export_and_audit_bash() -> tuple[str, str]:
    text = DEPLOY_CLOUD_PATH.read_text(encoding="utf-8")
    sec32 = re.search(r"### 3\.2 [\s\S]*?(?=\n---|\n## 4\.)", text)
    assert sec32 is not None, "DEPLOY_CLOUD.md missing §3.2 section"
    s32_text = sec32.group(0)

    bash_blocks = [
        textwrap.dedent(blk).strip()
        for blk in re.findall(
            r"(?m)^[ \t]*(?:>[ \t]*)?```bash[ \t]*\n(.*?)\n[ \t]*(?:>[ \t]*)?```[ \t]*$",
            s32_text,
            re.DOTALL,
        )
    ]
    export_blocks = [
        blk for blk in bash_blocks if "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" in blk
    ]
    assert len(export_blocks) == 1, (
        f"Expected 1 export bash block in §3.2, found {len(export_blocks)}"
    )
    step1_export_bash = export_blocks[0]
    assert "unset CATALOG_DIR CATALOG_FILE" in step1_export_bash
    assert 'CATALOG_DIR="$(mktemp -d)"' in step1_export_bash
    assert "docker compose -f backend/docker-compose.prod.yml" in step1_export_bash
    assert 'CATALOG_FILE="$CATALOG_DIR/catalog.tsv"' in step1_export_bash

    step2_blocks = [blk for blk in bash_blocks if "python3 -c '" in blk]
    assert len(step2_blocks) == 1, (
        f"Expected 1 audit bash block in §3.2, found {len(step2_blocks)}"
    )
    step2_audit_bash = step2_blocks[0]
    assert (
        'CATALOG_FILE="${CATALOG_FILE:?CATALOG_FILE unset: run Step 1 catalog export successfully first}"'
        in step2_audit_bash
    )
    assert "asyncpg" not in step2_audit_bash, "§3.2 host audit script must not import asyncpg"
    assert "DATABASE_URL" not in step2_audit_bash, "§3.2 host audit script must not reference DATABASE_URL"
    return step1_export_bash, step2_audit_bash


def _verify_deploy_cloud_audit_without_published_db() -> None:
    """Verify DEPLOY_CLOUD.md §3.2 export + checksum audit against bundled db with ZERO published ports."""
    minio_port = _free_local_port()
    minio_console_port = _free_local_port()
    proj_name = f"kline-s3-noport-audit-{uuid4().hex[:8]}"
    minio_endpoint = f"http://127.0.0.1:{minio_port}"
    audit_src = _extract_deploy_cloud_sec32_audit_script()

    with tempfile.TemporaryDirectory(prefix="kline-noport-audit-") as tmp_str:
        tmp_dir = Path(tmp_str)
        env_file, override_yml = _write_isolated_compose_files(
            tmp_dir,
            db_port=None,
            api_port=None,
            minio_port=minio_port,
            minio_console_port=minio_console_port,
            publish_db_and_api=False,
        )
        compose_cmd = [
            "docker", "compose", "-p", proj_name, "--env-file", str(env_file),
            "-f", str(PROD_COMPOSE_PATH), "-f", str(override_yml), "--profile", "local-s3",
        ]

        try:
            _log(
                f"Starting unpublished-db + MinIO audit stack (project={proj_name}, minio={minio_endpoint})"
            )
            subprocess.run([*compose_cmd, "up", "-d", "--wait", "db", "minio"], check=True)

            db_cid = subprocess.check_output([*compose_cmd, "ps", "-q", "db"], text=True).strip()
            assert db_cid, "Bundled db container ID not found"
            db_ports = subprocess.check_output(["docker", "port", db_cid], text=True).strip()
            assert db_ports == "", (
                f"Expected bundled db to publish zero host ports, got: {db_ports!r}"
            )
            _log(f"Verified bundled db container {db_cid[:12]} exposes zero host ports")

            subprocess.run(
                [
                    *compose_cmd,
                    "exec",
                    "-T",
                    "db",
                    "psql",
                    "-U",
                    "kline_s3_user",
                    "-d",
                    "kline_s3_db",
                    "-v",
                    "ON_ERROR_STOP=1",
                ],
                input=SCHEMA_SQL_PATH.read_text(encoding="utf-8"),
                text=True,
                check=True,
                stdout=subprocess.DEVNULL,
            )

            minio_cid = subprocess.check_output(
                [*compose_cmd, "ps", "-q", "minio"], text=True
            ).strip()
            assert minio_cid, "MinIO container ID not found"
            _setup_minio_iam_ro_user(minio_cid)

            source_zip_dir = tmp_dir / "source-zips"
            source_zip_dir.mkdir()
            file1 = "600519_1756656000.zip"
            file2 = "000001_1756659600.zip"
            zip1_bytes, zip1_crc32, _ = _make_zip_bytes("audit1.sqlite", b"noport-audit-payload-1")
            zip2_bytes, zip2_crc32, _ = _make_zip_bytes("audit2.sqlite", b"noport-audit-payload-2")
            corrupt_bytes, _, _ = _make_zip_bytes("audit2.sqlite", b"noport-audit-CORRUPTED-2")
            (source_zip_dir / file1).write_bytes(zip1_bytes)
            (source_zip_dir / file2).write_bytes(zip2_bytes)
            key1 = f"{_KEY_PREFIX}{file1}"
            key2 = f"{_KEY_PREFIX}{file2}"

            admin_s3 = _build_s3_client(minio_endpoint, _MINIO_ADMIN_USER, _MINIO_ADMIN_PASS)
            admin_s3.put_object(Bucket=_BUCKET, Key=key1, Body=zip1_bytes, ContentType="application/zip")
            admin_s3.put_object(Bucket=_BUCKET, Key=key2, Body=zip2_bytes, ContentType="application/zip")

            seed_sql = (
                "INSERT INTO public.training_sets "
                "(stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash) "
                "VALUES "
                f"('600519', '贵州茅台', 1756656000, 1756659600, 3, '{file1}', '{zip1_crc32}'), "
                f"('000001', '平安银行', 1756659600, 1756663200, 3, '{file2}', '{zip2_crc32}');\n"
            )
            subprocess.run(
                [
                    *compose_cmd,
                    "exec",
                    "-T",
                    "-e",
                    "PGOPTIONS=-c search_path=public",
                    "db",
                    "psql",
                    "-U",
                    "kline_s3_user",
                    "-d",
                    "kline_s3_db",
                    "-v",
                    "ON_ERROR_STOP=1",
                ],
                input=seed_sql,
                text=True,
                check=True,
                stdout=subprocess.DEVNULL,
            )

            step1_export_bash, step2_audit_bash = _extract_deploy_cloud_sec32_export_and_audit_bash()
            live_step1_bash = step1_export_bash.replace(
                "docker compose -f backend/docker-compose.prod.yml",
                shlex.join(compose_cmd),
                1,
            )
            assert live_step1_bash != step1_export_bash
            bash_bin = shutil.which("bash") or "/bin/bash"
            venv_bin = str(Path(sys.executable).parent)

            base_bash_env = {
                k: v
                for k, v in os.environ.items()
                if k not in ("DATABASE_URL", "CATALOG_DIR", "CATALOG_FILE")
            }
            base_bash_env.update(
                {
                    "POSTGRES_USER": "kline_s3_user",
                    "POSTGRES_DB": "kline_s3_db",
                    "S3_ENDPOINT_URL": minio_endpoint,
                    "S3_REGION": "us-east-1",
                    "ADMIN_S3_ACCESS_KEY_ID": _MINIO_ADMIN_USER,
                    "ADMIN_S3_SECRET_ACCESS_KEY": _MINIO_ADMIN_PASS,
                    "S3_ADDRESSING_STYLE": "path",
                    "S3_KEY_PREFIX": _KEY_PREFIX,
                    "S3_BUCKET": _BUCKET,
                    "AUDIT_MODE": "checksum",
                    "SOURCE_ZIP_DIR": str(source_zip_dir),
                }
            )

            # 1. Exact §3.2 Step 1 private-dir mktemp -d export + Step 2 ${CATALOG_FILE:?...} gate in bash (NO -e)
            pass_cwd = tmp_dir / "pass-cwd"
            pass_cwd.mkdir()
            pass_sentinel_body = "999|stale.zip|deadbeef\nEND_OF_CATALOG|1\n"
            pass_sentinel = pass_cwd / "catalog.tsv"
            pass_sentinel.write_text(pass_sentinel_body, encoding="utf-8")
            catalog_file = tmp_dir / "catalog.tsv"
            pass_script = (
                'case "$-" in *e*) echo "ERR_SET_E_ACTIVE";; *) echo "BASH_NO_E";; esac\n'
                f"{live_step1_bash}\n"
                "STEP1_RC=$?\n"
                'echo "STEP1_RC=$STEP1_RC"\n'
                'echo "CATALOG_DIR_STATE=${CATALOG_DIR:-<EMPTY>}"\n'
                'echo "CATALOG_FILE_STATE=${CATALOG_FILE-<UNSET>}"\n'
                f"{step2_audit_bash}\n"
                "STEP2_RC=$?\n"
                'echo "STEP2_RC=$STEP2_RC"\n'
                f'cp -- "$CATALOG_FILE" {shlex.quote(str(catalog_file))}\n'
                'exit "$STEP2_RC"\n'
            )
            pass_env = {
                **base_bash_env,
                "PATH": f"{venv_bin}:{os.pathsep.join(os.get_exec_path())}",
                "CATALOG_FILE": str(pass_sentinel),
            }
            pass_proc = subprocess.run(
                [bash_bin, "-c", pass_script],
                cwd=pass_cwd,
                env=pass_env,
                capture_output=True,
                text=True,
            )
            assert pass_proc.returncode == 0, (
                f"Expected §3.2 Step 1+2 bash pipeline to pass without DATABASE_URL; "
                f"rc={pass_proc.returncode}\nstdout={pass_proc.stdout}\nstderr={pass_proc.stderr}"
            )
            assert "BASH_NO_E" in pass_proc.stdout
            assert "STEP1_RC=0" in pass_proc.stdout
            assert "STEP2_RC=0" in pass_proc.stdout
            assert "AUDITED_ROWS=2" in pass_proc.stdout
            assert "MISSING_OBJECTS: []" in pass_proc.stdout
            assert "CHECKSUM_MISMATCHES: []" in pass_proc.stdout
            pass_dir_m = re.search(r"^CATALOG_DIR_STATE=(.+)$", pass_proc.stdout, re.MULTILINE)
            assert pass_dir_m is not None
            pass_catalog_dir = Path(pass_dir_m.group(1))
            assert pass_catalog_dir.is_absolute()
            assert pass_catalog_dir != pass_cwd and pass_catalog_dir.parent != pass_cwd
            assert f"CATALOG_FILE_STATE={pass_catalog_dir / 'catalog.tsv'}" in pass_proc.stdout
            assert not pass_catalog_dir.exists(), (
                f"Expected EXIT trap to remove private CATALOG_DIR {pass_catalog_dir}"
            )
            assert pass_sentinel.read_text(encoding="utf-8") == pass_sentinel_body
            assert catalog_file.is_file()
            exported_lines = [
                ln for ln in catalog_file.read_text(encoding="utf-8").splitlines() if ln.strip()
            ]
            assert len(exported_lines) == 3 and exported_lines[-1] == "END_OF_CATALOG|2", (
                f"Expected 2 exported catalog rows + END_OF_CATALOG|2 footer, got: {exported_lines!r}"
            )
            _log(
                "Verified §3.2 Step 1 private mktemp -d export + Step 2 bash gate PASSES "
                "(AUDITED_ROWS=2) against unpublished db with DATABASE_URL unset"
            )

            valid_sentinel_body = catalog_file.read_text(encoding="utf-8")

            # 2a. Failing mktemp stub in bash (NO -e): Step 1 fails, CATALOG_FILE unset, Step 2 aborts before reconciliation, CWD sentinel untouched
            mktemp_fail_cwd = tmp_dir / "mktemp-fail-cwd"
            mktemp_fail_cwd.mkdir()
            sentinel_mktemp = mktemp_fail_cwd / "catalog.tsv"
            sentinel_mktemp.write_text(valid_sentinel_body, encoding="utf-8")
            stale_dir = tmp_dir / "mktemp-stale-dir"
            stale_dir.mkdir()
            stub_mktemp = tmp_dir / "stubs-mktemp-fail"
            stub_mktemp.mkdir()
            mktemp_stub_bin = stub_mktemp / "mktemp"
            mktemp_stub_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            mktemp_stub_bin.chmod(0o755)
            py_spy_mktemp = stub_mktemp / "python3"
            py_spy_mktemp.write_text(
                '#!/bin/sh\necho "RECONCILE_STARTED"\nexit 99\n', encoding="utf-8"
            )
            py_spy_mktemp.chmod(0o755)

            mktemp_fail_script = (
                'case "$-" in *e*) echo "ERR_SET_E_ACTIVE";; *) echo "BASH_NO_E";; esac\n'
                f"{live_step1_bash}\n"
                "STEP1_RC=$?\n"
                'echo "STEP1_RC=$STEP1_RC"\n'
                'echo "CATALOG_DIR_STATE=${CATALOG_DIR:-<EMPTY>}"\n'
                'echo "CATALOG_FILE_STATE=${CATALOG_FILE-<UNSET>}"\n'
                f"{step2_audit_bash}\n"
            )
            mktemp_fail_env = {
                **base_bash_env,
                "PATH": f"{stub_mktemp}:{os.pathsep.join(os.get_exec_path())}",
                "CATALOG_DIR": str(stale_dir),
                "CATALOG_FILE": str(sentinel_mktemp),
            }
            mktemp_proc = subprocess.run(
                [bash_bin, "-c", mktemp_fail_script],
                cwd=mktemp_fail_cwd,
                env=mktemp_fail_env,
                capture_output=True,
                text=True,
            )
            assert "BASH_NO_E" in mktemp_proc.stdout
            mktemp_rc_m = re.search(r"^STEP1_RC=(\d+)$", mktemp_proc.stdout, re.MULTILINE)
            assert mktemp_rc_m and int(mktemp_rc_m.group(1)) != 0, mktemp_proc.stdout
            assert "CATALOG_DIR_STATE=<EMPTY>" in mktemp_proc.stdout
            assert "CATALOG_FILE_STATE=<UNSET>" in mktemp_proc.stdout
            assert mktemp_proc.returncode != 0
            assert "RECONCILE_STARTED" not in mktemp_proc.stdout
            assert "AUDITED_ROWS=" not in mktemp_proc.stdout
            assert (
                "CATALOG_FILE unset: run Step 1 catalog export successfully first"
                in mktemp_proc.stderr
            )
            assert sentinel_mktemp.read_text(encoding="utf-8") == valid_sentinel_body
            assert stale_dir.is_dir()
            _log(
                "Verified failing mktemp stub -> Step 1 fails non-zero, CATALOG_FILE unset, "
                "Step 2 gate aborts before reconciliation, CWD sentinel .tsv untouched"
            )

            # 2b. Live psql ON_ERROR_STOP=1 failing mid-stream (SELECT 1/0 after streaming training_sets rows) in bash (NO -e)
            psql_fail_cwd = tmp_dir / "psql-fail-cwd"
            psql_fail_cwd.mkdir()
            sentinel_psql = psql_fail_cwd / "catalog.tsv"
            sentinel_psql.write_text(valid_sentinel_body, encoding="utf-8")
            stub_psql = tmp_dir / "stubs-psql-fail"
            stub_psql.mkdir()
            py_spy_psql = stub_psql / "python3"
            py_spy_psql.write_text(
                '#!/bin/sh\necho "RECONCILE_STARTED"\nexit 99\n', encoding="utf-8"
            )
            py_spy_psql.chmod(0o755)

            target_select = (
                '-c "SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;" \\'
            )
            assert target_select in live_step1_bash
            live_psql_fail_step1_bash = live_step1_bash.replace(
                target_select,
                f'{target_select}\n    -c "SELECT 1/0;" \\',
                1,
            )
            psql_fail_script = (
                'case "$-" in *e*) echo "ERR_SET_E_ACTIVE";; *) echo "BASH_NO_E";; esac\n'
                f"{live_psql_fail_step1_bash}\n"
                "STEP1_RC=$?\n"
                'echo "STEP1_RC=$STEP1_RC"\n'
                'echo "CATALOG_DIR_STATE=${CATALOG_DIR:-<EMPTY>}"\n'
                'echo "CATALOG_FILE_STATE=${CATALOG_FILE-<UNSET>}"\n'
                'if [ -n "${CATALOG_DIR:-}" ] && [ -s "$CATALOG_DIR/catalog.tmp" ]; then echo "CATALOG_TMP_NONEMPTY=1"; else echo "CATALOG_TMP_NONEMPTY=0"; fi\n'
                'if [ -n "${CATALOG_DIR:-}" ] && [ -e "$CATALOG_DIR/catalog.tsv" ]; then echo "CATALOG_TSV_EXISTS=1"; else echo "CATALOG_TSV_EXISTS=0"; fi\n'
                f"{step2_audit_bash}\n"
            )
            psql_fail_env = {
                **base_bash_env,
                "PATH": f"{stub_psql}:{os.pathsep.join(os.get_exec_path())}",
                "CATALOG_FILE": str(sentinel_psql),
            }
            psql_proc = subprocess.run(
                [bash_bin, "-c", psql_fail_script],
                cwd=psql_fail_cwd,
                env=psql_fail_env,
                capture_output=True,
                text=True,
            )
            assert "BASH_NO_E" in psql_proc.stdout
            psql_rc_m = re.search(r"^STEP1_RC=(\d+)$", psql_proc.stdout, re.MULTILINE)
            assert psql_rc_m and int(psql_rc_m.group(1)) != 0, psql_proc.stdout
            assert "division by zero" in psql_proc.stderr, psql_proc.stderr
            psql_dir_m = re.search(r"^CATALOG_DIR_STATE=(.+)$", psql_proc.stdout, re.MULTILINE)
            assert psql_dir_m is not None
            psql_catalog_dir = Path(psql_dir_m.group(1))
            assert psql_catalog_dir.is_absolute()
            assert psql_catalog_dir != psql_fail_cwd and psql_catalog_dir.parent != psql_fail_cwd
            assert "CATALOG_TMP_NONEMPTY=1" in psql_proc.stdout, psql_proc.stdout
            assert "CATALOG_TSV_EXISTS=0" in psql_proc.stdout, psql_proc.stdout
            assert "CATALOG_FILE_STATE=<UNSET>" in psql_proc.stdout, psql_proc.stdout
            assert psql_proc.returncode != 0
            assert "RECONCILE_STARTED" not in psql_proc.stdout
            assert "AUDITED_ROWS=" not in psql_proc.stdout
            assert (
                "CATALOG_FILE unset: run Step 1 catalog export successfully first"
                in psql_proc.stderr
            )
            assert not psql_catalog_dir.exists(), (
                f"Expected EXIT trap to remove private CATALOG_DIR {psql_catalog_dir}"
            )
            assert sentinel_psql.read_text(encoding="utf-8") == valid_sentinel_body
            _log(
                "Verified live psql SELECT 1/0 failure after streaming rows -> catalog.tsv "
                "unpublished, CATALOG_FILE unset, Step 2 gate aborts, EXIT trap removes CATALOG_DIR"
            )

            audit_env = {**base_bash_env, "CATALOG_FILE": str(catalog_file)}

            truncated_catalog = tmp_dir / "catalog.truncated.tsv"
            truncated_catalog.write_text(f"{exported_lines[0]}\n", encoding="utf-8")
            truncated_env = {**audit_env, "CATALOG_FILE": str(truncated_catalog)}
            truncated_proc = subprocess.run(
                [sys.executable, "-c", audit_src],
                env=truncated_env,
                capture_output=True,
                text=True,
            )
            assert truncated_proc.returncode != 0, (
                "Expected §3.2 host audit to fail closed on truncated export without END_OF_CATALOG footer"
            )
            assert "TRUNCATED_CATALOG" in truncated_proc.stderr, (
                f"Expected TRUNCATED_CATALOG error in stderr, got: {truncated_proc.stderr!r}"
            )
            _log(
                "Verified §3.2 host audit FAILS CLOSED (TRUNCATED_CATALOG) on partial export missing END_OF_CATALOG footer"
            )

            admin_s3.put_object(
                Bucket=_BUCKET, Key=key2, Body=corrupt_bytes, ContentType="application/zip"
            )
            corrupt_proc = subprocess.run(
                [sys.executable, "-c", audit_src],
                env=audit_env,
                capture_output=True,
                text=True,
            )
            assert corrupt_proc.returncode != 0, (
                f"Expected §3.2 host audit to fail closed on corrupted ZIP at {key2}, got rc=0:\n"
                f"{corrupt_proc.stdout}"
            )
            assert "AUDITED_ROWS=2" in corrupt_proc.stdout
            assert "MISSING_OBJECTS: []" in corrupt_proc.stdout
            assert key2 in corrupt_proc.stdout and "CHECKSUM_MISMATCHES:" in corrupt_proc.stdout
            assert "AUDIT FAILED" in corrupt_proc.stderr
            _log(f"Verified §3.2 host audit FAILS CLOSED on corrupted ZIP at {key2}")

            admin_s3.delete_object(Bucket=_BUCKET, Key=key2)
            missing_proc = subprocess.run(
                [sys.executable, "-c", audit_src],
                env=audit_env,
                capture_output=True,
                text=True,
            )
            assert missing_proc.returncode != 0, (
                f"Expected §3.2 host audit to fail closed on missing key {key2}, got rc=0:\n"
                f"{missing_proc.stdout}"
            )
            assert "AUDITED_ROWS=2" in missing_proc.stdout
            assert key2 in missing_proc.stdout and "MISSING_OBJECTS:" in missing_proc.stdout
            assert "AUDIT FAILED" in missing_proc.stderr
            _log(f"Verified §3.2 host audit FAILS CLOSED on missing object {key2}")
        finally:
            _log(f"Tearing down unpublished-db audit stack (project={proj_name})")
            subprocess.run(
                [*compose_cmd, "down", "-v", "--rmi", "local", "--remove-orphans"],
                check=False,
            )


def run_e2e() -> None:
    db_port = _free_local_port()
    api_port = _free_local_port()
    minio_port = _free_local_port()
    minio_console_port = _free_local_port()
    proj_name = f"kline-s3-e2e-{uuid4().hex[:8]}"

    minio_endpoint = f"http://127.0.0.1:{minio_port}"
    api_base_url = f"http://127.0.0.1:{api_port}"
    host_db_dsn = f"postgresql://kline_s3_user:kline_s3_pg_password@127.0.0.1:{db_port}/kline_s3_db"

    with tempfile.TemporaryDirectory(prefix="kline-local-s3-e2e-") as tmp_str:
        env_file, override_yml = _write_isolated_compose_files(
            Path(tmp_str),
            db_port=db_port,
            api_port=api_port,
            minio_port=minio_port,
            minio_console_port=minio_console_port,
        )
        compose_cmd = [
            "docker", "compose", "-p", proj_name, "--env-file", str(env_file),
            "-f", str(PROD_COMPOSE_PATH), "-f", str(override_yml), "--profile", "local-s3",
        ]

        try:
            _log(f"Starting db & minio (project={proj_name}, minio={minio_endpoint})")
            subprocess.run([*compose_cmd, "up", "-d", "--wait", "db", "minio"], check=True)
            asyncio.run(_wait_and_apply_schema(host_db_dsn, SCHEMA_SQL_PATH.read_text("utf-8")))
            _log("Applied schema.sql (0007 multi-tenant ready)")

            minio_cid = subprocess.check_output(
                [*compose_cmd, "ps", "-q", "minio"], text=True
            ).strip()
            assert minio_cid, "MinIO container ID not found"
            _setup_minio_iam_ro_user(minio_cid)
            _log("Provisioned private MinIO bucket & prefix-scoped s3:GetObject-only user")

            seeded = _seed_object_first_then_catalog(minio_endpoint, host_db_dsn)

            _log("Building & starting api + scheduler (reclaim_only)")
            subprocess.run(
                [*compose_cmd, "up", "-d", "--build", "--wait", "api", "scheduler"],
                check=True,
            )
            _log(f"API /readyz -> {_wait_for_http_ready(api_base_url)}")

            health_resp = httpx.get(f"{api_base_url}/health", timeout=5.0)
            assert health_resp.status_code == 200
            assert health_resp.json() == {"status": "ok", "repository": "asyncpg"}

            user_id = "live_e2e_user_1"
            auth_headers = {"Authorization": f"Bearer {_make_jwt(user_id)}"}

            m1 = httpx.post(
                f"{api_base_url}/training-sets/meta",
                params={"count": 1},
                headers=auth_headers,
                timeout=10.0,
            )
            assert m1.status_code == 200, m1.text
            assert [s["id"] for s in m1.json()["sets"]] == [seeded.id1]
            lease1 = m1.json()["lease_id"]
            assert m1.json()["sets"][0]["content_hash"] == seeded.zip1_crc32

            ctx = _E2EContext(
                api_base_url=api_base_url,
                minio_endpoint=minio_endpoint,
                host_db_dsn=host_db_dsn,
                user_id=user_id,
                auth_headers=auth_headers,
                seeded=seeded,
            )
            _verify_307_json_and_retry(ctx, lease1)

            m2 = httpx.post(
                f"{api_base_url}/training-sets/meta",
                params={"count": 1},
                headers=auth_headers,
                timeout=10.0,
            )
            assert m2.status_code == 200
            assert [s["id"] for s in m2.json()["sets"]] == [seeded.id2]
            lease2 = m2.json()["lease_id"]

            _verify_expiry_confirm_and_missing_reclaim(ctx, lease1, lease2)
            _verify_caddy_https_redirect_and_xff(
                tmp_dir=Path(tmp_str),
                proj_name=proj_name,
                compose_cmd=compose_cmd,
                minio_endpoint=minio_endpoint,
                seeded=seeded,
            )
            # Reset in-memory rate limiter state before MinIO-stopped download test
            subprocess.run([*compose_cmd, "restart", "api"], check=True)
            _wait_for_http_ready(api_base_url)
            _verify_minio_stopped_readyz_and_download_failure(compose_cmd, api_base_url)
        finally:
            _log(f"Tearing down compose stack (project={proj_name})")
            subprocess.run(
                [*compose_cmd, "down", "-v", "--rmi", "local", "--remove-orphans"],
                check=False,
            )

    _verify_deploy_cloud_audit_without_published_db()
    _log("ALL LIVE LOCAL-S3 MINIO E2E CHECKS PASSED")


if __name__ == "__main__":
    run_e2e()
