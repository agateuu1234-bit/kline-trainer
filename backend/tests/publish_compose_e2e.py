# backend/tests/publish_compose_e2e.py
"""Opt-in real Docker Pilot PG & full Docker Compose (db + api) E2E tests.

Explicitly named without the ``test_`` prefix so GitHub Actions' 0-skip offline
suite skips Docker/asyncpg-dependent tests; run locally with::

    docker compose -f backend/docker-compose.pilot.yml up -d --wait
    pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs
    docker compose -f backend/docker-compose.pilot.yml down -v
"""
from __future__ import annotations

import asyncio
import base64
from contextlib import asynccontextmanager
import datetime as dt
import hashlib
import json
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from uuid import uuid4
from zoneinfo import ZoneInfo

import asyncpg
import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from generate_training_sets import crc32_hex  # noqa: E402
from publish_export import PublishExportError, export_publish_bundle  # noqa: E402
import publish_import  # noqa: E402
from publish_import import INCOMING_DIR_NAME, import_publish_bundle  # noqa: E402
import qmt_fetch  # noqa: E402
from qmt_fetch import FetchOptions, run_fetch  # noqa: E402
from qmt_fsroot import encode_json  # noqa: E402
from qmt_pilot import PilotOptions, REPORT_FILENAME, run_pilot  # noqa: E402
from qmt_pilot_db import CONTRACT_VERSION, reset_pilot_db  # noqa: E402
import qmt_staging  # noqa: E402
from training_set_validate import (  # noqa: E402
    ExpectedTrainingSetSpec,
    PILOT_COMMIT_FILENAME,
    PILOT_LOCK_FILENAME,
    validate_training_set_bytes,
    validate_training_set_zip,
)

from tests._qmt_fixtures import gen_valid_sources  # noqa: E402

DEFAULT_POSTGRES_ADMIN_DSN = (
    "postgresql://kline_pilot_admin:pilot_local_admin@127.0.0.1:5434/postgres"
)
_DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"
_SH = ZoneInfo("Asia/Shanghai")


def _db_dsn(
    db_name: str,
    *,
    user: str = "kline_pilot_admin",
    password: str = "pilot_local_admin",
) -> str:
    return f"postgresql://{user}:{password}@127.0.0.1:5434/{db_name}"


def _durable_probe(_target: int | str) -> str:
    return _DURABLE_FS


def _require_pilot_pg_reachable() -> None:
    try:
        with socket.create_connection(("127.0.0.1", 5434), timeout=1.0):
            return
    except OSError as exc:
        pytest.fail(
            "Pilot PG 15.12 容器未在 127.0.0.1:5434 监听"
            f"（请先运行 docker compose -f backend/docker-compose.pilot.yml up -d）：{exc}"
        )


def _free_local_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


@asynccontextmanager
async def _open_pg(dsn: str):
    conn = await asyncpg.connect(dsn)
    try:
        yield conn
    finally:
        await conn.close()


@asynccontextmanager
async def _disposable_pilot_db():
    """Create a per-test isolated database & restricted role inside Pilot PG 15.12."""
    suffix = uuid4().hex[:10]
    db_name = f"pilot_e2e_{suffix}"
    app_role = f"pilot_e2e_app_{suffix}"
    app_pass = "pilot_e2e_pw"
    created_db = False
    created_role = False
    try:
        async with _open_pg(DEFAULT_POSTGRES_ADMIN_DSN) as sys_conn:
            await sys_conn.execute(f"CREATE DATABASE {db_name}")
            created_db = True
            await sys_conn.execute(
                f"CREATE ROLE {app_role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE "
                f"NOINHERIT NOREPLICATION PASSWORD '{app_pass}'"
            )
            created_role = True

        admin_dsn = _db_dsn(db_name)
        app_dsn = _db_dsn(db_name, user=app_role, password=app_pass)
        schema_sql = (BACKEND_DIR / "sql" / "schema.sql").read_text(encoding="utf-8")
        pilot_sql = (BACKEND_DIR / "sql" / "pilot_schema.sql").read_text(encoding="utf-8")
        async with _open_pg(admin_dsn) as adm:
            await adm.execute(schema_sql)
            await adm.execute(pilot_sql)
            await adm.execute(
                "INSERT INTO public.pilot_meta (key, value) "
                "VALUES ('role', 'pilot'), ('tool', 'qmt_pilot_db')"
            )
            for stmt in (
                "REVOKE CREATE ON SCHEMA public FROM PUBLIC",
                f"REVOKE CREATE, TEMPORARY ON DATABASE {db_name} FROM PUBLIC",
                f"REVOKE CREATE ON SCHEMA public FROM {app_role}",
                f"REVOKE CREATE, TEMPORARY ON DATABASE {db_name} FROM {app_role}",
                "REVOKE ALL ON TABLE public.pilot_meta FROM PUBLIC",
                f"REVOKE ALL ON TABLE public.pilot_meta FROM {app_role}",
                f"GRANT CONNECT ON DATABASE {db_name} TO {app_role}",
                f"GRANT USAGE ON SCHEMA public TO {app_role}",
                "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE "
                "public.stocks, public.klines, public.stock_coverage, "
                f"public.training_sets, public.pilot_stock_source TO {app_role}",
                "GRANT USAGE, SELECT ON SEQUENCE "
                f"public.klines_id_seq, public.training_sets_id_seq TO {app_role}",
                f"GRANT SELECT ON TABLE public.pilot_meta TO {app_role}",
            ):
                await adm.execute(stmt)
        yield app_dsn, admin_dsn
    finally:
        if created_db or created_role:
            async with _open_pg(DEFAULT_POSTGRES_ADMIN_DSN) as sys_conn:
                if created_db:
                    await sys_conn.execute(
                        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = $1",
                        db_name,
                    )
                    await sys_conn.execute(f"DROP DATABASE IF EXISTS {db_name}")
                if created_role:
                    await sys_conn.execute(f"DROP ROLE IF EXISTS {app_role}")


def _df_to_qmt_csv(df, *, is_1m: bool) -> tuple[str, str, str]:
    fmt = "%Y%m%d%H%M%S" if is_1m else "%Y%m%d"
    lines = ["time,open,high,low,close,volume,amount"]
    first_t = ""
    last_t = ""
    for idx, row in enumerate(df.itertuples(index=False)):
        t_str = dt.datetime.fromtimestamp(int(row.datetime), tz=_SH).strftime(fmt)
        if idx == 0:
            first_t = t_str
        last_t = t_str
        lines.append(
            f"{t_str},{row.open},{row.high},{row.low},{row.close},"
            f"{int(row.volume)},{row.amount}"
        )
    return "\n".join(lines) + "\n", first_t, last_t


def _seed_real_qmt_source_and_stage(
    root: Path, *, stock_code: str = "600000.SH", stock_name: str = "浦发银行"
) -> tuple[Path, Path]:
    base = root.resolve()
    src = base / "qmt_source"
    stg = base / "qmt_staging"
    dir_1m, dir_daily = qmt_fetch.PERIOD_DIRS
    (src / dir_1m).mkdir(parents=True, exist_ok=True)
    (src / dir_daily).mkdir(parents=True, exist_ok=True)

    s1, sd, _, _ = gen_valid_sources(stock_code, n_years_daily=4, n_days_1m=250)
    csv_1m, f1_t, l1_t = _df_to_qmt_csv(s1.df, is_1m=True)
    csv_d, fd_t, ld_t = _df_to_qmt_csv(sd.df, is_1m=False)

    (src / dir_1m / f"{stock_code}_{stock_name}_1分钟K线_前复权.csv").write_text(
        csv_1m, encoding="utf-8"
    )
    (src / dir_daily / f"{stock_code}_{stock_name}_日K线_前复权.csv").write_text(
        csv_d, encoding="utf-8"
    )
    log_text = "\n".join(
        [
            "stock,period,status,rows,first_time,last_time",
            f"{stock_code},1分钟K线,ok,{len(s1.df)},{f1_t},{l1_t}",
            f"{stock_code},1d,ok,{len(sd.df)},{fd_t},{ld_t}",
        ]
    ) + "\n"
    (src / qmt_staging.EXPORT_LOG_NAME).write_text(log_text, encoding="utf-8")

    fetch_res = run_fetch(
        FetchOptions(
            source=str(src),
            staging_root=str(stg),
            seed="seed-publish-e2e",
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            confirm_no_export_window=True,
            allow_ephemeral_fs_for_test=True,
            fs_type_probe=_durable_probe,
        )
    )
    assert fetch_res.exit_code == 0, fetch_res.message
    assert fetch_res.source_verified == 1
    assert fetch_res.committed_count == 1
    return src, stg


def _http_get_json(url: str) -> tuple[int, dict]:
    with urllib.request.urlopen(url, timeout=10) as resp:
        body = resp.read().decode("utf-8")
        return resp.status, json.loads(body)


def _http_get_bytes(url: str) -> tuple[int, dict[str, str], bytes]:
    with urllib.request.urlopen(url, timeout=15) as resp:
        headers = {k.lower(): v for k, v in resp.headers.items()}
        return resp.status, headers, resp.read()


def _http_post_json(url: str) -> tuple[int, dict]:
    req = urllib.request.Request(url, method="POST", data=b"")
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = resp.read().decode("utf-8")
        return resp.status, json.loads(body)


def _wait_for_http_health(base_url: str, *, timeout_sec: float = 45.0) -> dict:
    deadline = time.monotonic() + timeout_sec
    last_exc: Exception | None = None
    while time.monotonic() < deadline:
        try:
            status, payload = _http_get_json(f"{base_url}/health")
            if status == 200 and payload.get("repository") == "asyncpg":
                return payload
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
        time.sleep(0.5)
    raise AssertionError(f"Compose API /health timeout: {last_exc}")


async def _wait_and_apply_schema(dsn: str, schema_sql: str, *, timeout_sec: float = 45.0) -> None:
    deadline = time.monotonic() + timeout_sec
    last_exc: Exception | None = None
    while time.monotonic() < deadline:
        try:
            conn = await asyncpg.connect(dsn)
            try:
                await conn.execute(schema_sql)
                return
            finally:
                await conn.close()
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            await asyncio.sleep(0.5)
    raise AssertionError(f"Compose DB schema setup timeout: {last_exc}")


async def _run_pilot_pg_e2e_scenario(tmp_path: Path) -> None:
    base = tmp_path.resolve()
    src, stg = _seed_real_qmt_source_and_stage(base, stock_code="600000.SH", stock_name="浦发银行")
    out_dir = base / "pilot_out"

    async with _disposable_pilot_db() as (app_dsn, admin_dsn):
        await reset_pilot_db(pilot_admin_dsn=admin_dsn)

        res1 = await run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(out_dir),
                pilot_dsn=app_dsn,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-pilot-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
        assert res1.verdict == "SUCCESS_NON_SHIPPING", res1.report
        assert res1.exit_code == 3
        assert res1.ship_eligible is False
        assert res1.report is not None
        assert res1.report["source_verification"] == "full"
        assert res1.report["counts"]["generated"] == 1
        assert res1.report["counts"]["reused"] == 0

        item = res1.report["items"][0]
        zip_path = out_dir / item["relative_path"]
        validated = validate_training_set_zip(
            zip_path,
            expected=ExpectedTrainingSetSpec(
                relative_path=item["relative_path"],
                stock_code=item["stock_code"],
                stock_name=item["stock_name"],
                start_datetime=item["start_datetime"],
                end_datetime=item["end_datetime"],
                size_bytes=item["size_bytes"],
                sha256=item["sha256"],
                crc32=item["crc32"],
            ),
        )
        assert validated.stock_code == "600000.SH"

        async with _open_pg(app_dsn) as conn:
            prov = await conn.fetchrow(
                "SELECT stock_code, sha_1m, sha_daily FROM public.pilot_stock_source WHERE stock_code = $1",
                "600000.SH",
            )
            assert prov is not None
            ts_row = await conn.fetchrow(
                "SELECT stock_code, schema_version, file_path, content_hash "
                "FROM public.training_sets WHERE stock_code = $1",
                "600000.SH",
            )
            assert ts_row is not None
            assert int(ts_row["schema_version"]) == 2
            assert str(ts_row["file_path"]) == item["relative_path"]
            assert str(ts_row["content_hash"]) == item["crc32"]

        with pytest.raises(PublishExportError):
            export_publish_bundle(out_dir, base / "blocked_bundle.tar.gz")

        res2 = await run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(out_dir),
                pilot_dsn=app_dsn,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-pilot-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
        assert res2.verdict == "SUCCESS_NON_SHIPPING", res2.report
        assert res2.report is not None
        assert res2.report["counts"]["reused"] == 1
        assert res2.report["counts"]["generated"] == 0


def test_live_pilot_pg_qmt_pilot_and_export_gate(tmp_path: Path) -> None:
    """Isolated disposable Pilot PG run: B1->B2->PG, export refusal, and idempotent reuse."""
    _require_pilot_pg_reachable()
    asyncio.run(_run_pilot_pg_e2e_scenario(tmp_path))


async def _generate_single_pilot_artifact(tmp_path: Path) -> tuple[Path, Path, dict]:
    base = tmp_path.resolve()
    src, stg = _seed_real_qmt_source_and_stage(base, stock_code="600000.SH", stock_name="浦发银行")
    pilot_out = base / "pilot_gen"

    async with _disposable_pilot_db() as (app_dsn, _admin_dsn):
        pilot_res = await run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(pilot_out),
                pilot_dsn=app_dsn,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-ship-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
        assert pilot_res.verdict == "SUCCESS_NON_SHIPPING", pilot_res.report
        assert pilot_res.report is not None
        return base, pilot_out, pilot_res.report["items"][0]


def test_live_publish_export_import_and_compose_api_roundtrip(tmp_path: Path) -> None:
    """Real Pilot artifact -> Publish Bundle (.tar.gz) -> import -> unmodified Compose db + api."""
    _require_pilot_pg_reachable()
    base, pilot_out, item = asyncio.run(_generate_single_pilot_artifact(tmp_path))

    # Build a shipping-eligible pilot directory wrapping the real Pilot ZIP artifact
    # (real Pilot generated with custom target=1 returns SUCCESS_NON_SHIPPING; default=100 is covered offline)
    shipping_dir = base / "pilot_ship"
    shipping_dir.mkdir()
    shutil.copy2(pilot_out / item["relative_path"], shipping_dir / item["relative_path"])
    ship_report = {
        "contract_version": CONTRACT_VERSION,
        "run_id": f"ship-{uuid4().hex[:8]}",
        "verdict": "SUCCESS",
        "ship_eligible": True,
        "threshold_override": False,
        "source_verification": "full",
        "items": [item],
    }
    report_bytes = json.dumps(ship_report).encode("utf-8")
    (shipping_dir / REPORT_FILENAME).write_bytes(report_bytes)
    (shipping_dir / PILOT_LOCK_FILENAME).write_bytes(b"")
    (shipping_dir / PILOT_COMMIT_FILENAME).write_bytes(
        encode_json(
            {
                "run_id": ship_report["run_id"],
                "report_sha256": hashlib.sha256(report_bytes).hexdigest(),
            }
        )
    )

    bundle_tgz = base / "publish_bundle.tar.gz"
    export_res = export_publish_bundle(shipping_dir, bundle_tgz, bundle_id="e2e-bundle-01")
    assert export_res.item_count == 1

    # Isolated Compose stack using unmodified backend/docker-compose.yml + temp override/env
    target_dir = base / "compose_training_sets"
    target_dir.mkdir()
    db_port = _free_local_port()
    api_port = _free_local_port()
    proj_name = f"kline-e2e-{uuid4().hex[:8]}"

    compose_dir = base / "compose_cfg"
    compose_dir.mkdir()
    env_file = compose_dir / "e2e.env"
    env_file.write_text(
        "\n".join(
            [
                "POSTGRES_USER=kline_user",
                "POSTGRES_PASSWORD=kline_e2e_pw",
                "POSTGRES_DB=kline_trainer",
                "DATABASE_URL=postgresql://kline_user:kline_e2e_pw@db:5432/kline_trainer",
                f"TRAINING_SETS_HOST_DIR={target_dir}",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    override_yml = compose_dir / "override.yml"
    override_yml.write_text(
        "\n".join(
            [
                "services:",
                "  db:",
                "    env_file: !reset []",
                "    ports: !override",
                f'      - "127.0.0.1:{db_port}:5432"',
                "  api:",
                "    ports: !override",
                f'      - "127.0.0.1:{api_port}:8000"',
            ]
        )
        + "\n",
        encoding="utf-8",
    )

    compose_cmd = [
        "docker",
        "compose",
        "-p",
        proj_name,
        "--env-file",
        str(env_file),
        "-f",
        str(BACKEND_DIR / "docker-compose.yml"),
        "-f",
        str(override_yml),
    ]
    host_db_dsn = f"postgresql://kline_user:kline_e2e_pw@127.0.0.1:{db_port}/kline_trainer"
    api_base_url = f"http://127.0.0.1:{api_port}"
    schema_sql = (BACKEND_DIR / "sql" / "schema.sql").read_text(encoding="utf-8")

    try:
        subprocess.run([*compose_cmd, "up", "-d", "--build", "--wait"], check=True)
        asyncio.run(_wait_and_apply_schema(host_db_dsn, schema_sql))
        health = _wait_for_http_health(api_base_url)
        assert health == {"status": "ok", "repository": "asyncpg"}

        imp1 = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, dsn=host_db_dsn))
        assert imp1.inserted == 1
        assert imp1.replayed == 0
        assert not (target_dir / INCOMING_DIR_NAME).exists()

        imp2 = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, dsn=host_db_dsn))
        assert imp2.inserted == 0
        assert imp2.replayed == 1

        meta_status, meta_payload = _http_get_json(f"{api_base_url}/training-sets/meta?count=10")
        assert meta_status == 200
        assert len(meta_payload["sets"]) == 1
        ts_meta = meta_payload["sets"][0]
        set_id = int(ts_meta["id"])
        lease_id = str(meta_payload["lease_id"])

        async def _read_lease_state():
            async with _open_pg(host_db_dsn) as conn:
                row = await conn.fetchrow(
                    "SELECT status, lease_id, reserved_at, lease_expires_at, content_hash "
                    "FROM public.training_sets WHERE id = $1",
                    set_id,
                )
                assert row is not None
                return dict(row)

        reserved_before = asyncio.run(_read_lease_state())
        assert reserved_before["status"] == "reserved"
        assert str(reserved_before["lease_id"]) == lease_id

        # Replaying an already-reserved row must preserve status/lease columns unchanged
        imp_reserved = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, dsn=host_db_dsn))
        assert imp_reserved.inserted == 0
        assert imp_reserved.replayed == 1
        assert asyncio.run(_read_lease_state()) == reserved_before

        dl_status, dl_headers, dl_bytes = _http_get_bytes(
            f"{api_base_url}/training-set/{set_id}/download"
        )
        assert dl_status == 200
        expected_md5 = base64.b64encode(hashlib.md5(dl_bytes).digest()).decode()
        assert dl_headers.get("content-md5") == expected_md5
        assert crc32_hex(dl_bytes) == item["crc32"]

        validate_training_set_bytes(
            dl_bytes,
            filename=item["relative_path"],
            expected=ExpectedTrainingSetSpec(
                relative_path=item["relative_path"],
                stock_code=item["stock_code"],
                stock_name=item["stock_name"],
                start_datetime=item["start_datetime"],
                end_datetime=item["end_datetime"],
                size_bytes=item["size_bytes"],
                sha256=item["sha256"],
                crc32=item["crc32"],
            ),
        )

        conf_status, conf_payload = _http_post_json(
            f"{api_base_url}/training-set/{set_id}/confirm?lease_id={lease_id}"
        )
        assert conf_status == 200
        assert conf_payload == {"ok": True}

        sent_before = asyncio.run(_read_lease_state())
        assert str(sent_before["status"]) == "sent"
        assert str(sent_before["content_hash"]) == item["crc32"]

        # Replaying a sent row must also preserve status and lease columns unchanged
        imp_sent = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, dsn=host_db_dsn))
        assert imp_sent.inserted == 0
        assert imp_sent.replayed == 1
        assert asyncio.run(_read_lease_state()) == sent_before

        async def _verify_pg15_tx_proof() -> None:
            su_conn = await asyncpg.connect(host_db_dsn)
            try:
                await su_conn.execute("DROP ROLE IF EXISTS e2e_nonsuper")
                await su_conn.execute(
                    "CREATE ROLE e2e_nonsuper LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE "
                    "PASSWORD 'e2e_nonsuper_pw'"
                )
                ns_conn = await asyncpg.connect(
                    host_db_dsn,
                    user="e2e_nonsuper",
                    password="e2e_nonsuper_pw",
                )
                try:
                    id_su = await su_conn.fetchval(publish_import._SELECT_DB_IDENTITY_SQL)
                    id_ns = await ns_conn.fetchval(publish_import._SELECT_DB_IDENTITY_SQL)
                    assert id_su and id_su == id_ns

                    for conn in (su_conn, ns_conn):
                        async with conn.transaction():
                            proof = await conn.fetchrow(publish_import._SELECT_TX_PROOF_SQL)
                        assert proof is not None
                        assert proof["in_recovery"] is False
                        assert proof["tx_xid"]
                        tx_lsn = publish_import._parse_pg_lsn(str(proof["tx_lsn"]))
                        assert tx_lsn > (0, 0)

                        auth = await conn.fetchrow(
                            publish_import._SELECT_RECONCILE_AUTHORITY_SQL,
                            str(proof["tx_xid"]),
                        )
                        assert auth is not None
                        assert auth["in_recovery"] is False
                        assert publish_import._parse_pg_lsn(str(auth["current_lsn"])) >= tx_lsn
                        assert auth["xact_status"] == "committed"

                        assert (
                            bool(
                                await conn.fetchval(
                                    publish_import._SELECT_SESSION_LOCK_HELD_SQL,
                                    publish_import.B2_GENERATION_LOCK_KEY,
                                )
                            )
                            is False
                        )
                        assert (
                            bool(
                                await conn.fetchval(
                                    "SELECT pg_catalog.pg_try_advisory_lock($1)",
                                    publish_import.B2_GENERATION_LOCK_KEY,
                                )
                            )
                            is True
                        )
                        try:
                            assert (
                                bool(
                                    await conn.fetchval(
                                        publish_import._SELECT_SESSION_LOCK_HELD_SQL,
                                        publish_import.B2_GENERATION_LOCK_KEY,
                                    )
                                )
                                is True
                            )
                        finally:
                            await conn.fetchval(
                                "SELECT pg_catalog.pg_advisory_unlock($1)",
                                publish_import.B2_GENERATION_LOCK_KEY,
                            )
                        assert (
                            bool(
                                await conn.fetchval(
                                    publish_import._SELECT_SESSION_LOCK_HELD_SQL,
                                    publish_import.B2_GENERATION_LOCK_KEY,
                                )
                            )
                            is False
                        )
                finally:
                    await ns_conn.close()
            finally:
                await su_conn.execute("DROP ROLE IF EXISTS e2e_nonsuper")
                await su_conn.close()

        asyncio.run(_verify_pg15_tx_proof())
    finally:
        subprocess.run(
            [*compose_cmd, "down", "-v", "--rmi", "local", "--remove-orphans"],
            check=False,
        )
