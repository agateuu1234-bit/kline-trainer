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
from publish_import import INCOMING_DIR_NAME, import_publish_bundle  # noqa: E402
import qmt_fetch  # noqa: E402
from qmt_fetch import FetchOptions, run_fetch  # noqa: E402
from qmt_pilot import PilotOptions, REPORT_FILENAME, run_pilot  # noqa: E402
from qmt_pilot_db import CONTRACT_VERSION, reset_pilot_db  # noqa: E402
import qmt_staging  # noqa: E402
from training_set_validate import (  # noqa: E402
    ExpectedTrainingSetSpec,
    validate_training_set_bytes,
    validate_training_set_zip,
)

from tests._qmt_fixtures import gen_valid_sources  # noqa: E402

DEFAULT_PILOT_DSN = "postgresql://kline_pilot_app:pilot_local_app@127.0.0.1:5434/kline_pilot"
DEFAULT_PILOT_ADMIN_DSN = (
    "postgresql://kline_pilot_admin:pilot_local_admin@127.0.0.1:5434/kline_pilot"
)
_DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"
_SH = ZoneInfo("Asia/Shanghai")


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


def test_live_pilot_pg_qmt_pilot_and_export_gate(tmp_path: Path) -> None:
    """Real kline_pilot_app run: B1->B2->PG provenance/sets, export refusal, and idempotent reuse."""
    _require_pilot_pg_reachable()
    asyncio.run(reset_pilot_db(pilot_admin_dsn=DEFAULT_PILOT_ADMIN_DSN))

    base = tmp_path.resolve()
    src, stg = _seed_real_qmt_source_and_stage(base, stock_code="600000.SH", stock_name="浦发银行")
    out_dir = base / "pilot_out"

    res1 = asyncio.run(
        run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(out_dir),
                pilot_dsn=DEFAULT_PILOT_DSN,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-pilot-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
    )
    assert res1.verdict == "SUCCESS_NON_SHIPPING", res1.report
    assert res1.exit_code == 3
    assert res1.ship_eligible is False
    assert res1.report is not None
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

    async def _check_pg() -> None:
        async with _open_pg(DEFAULT_PILOT_DSN) as conn:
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

    asyncio.run(_check_pg())

    # Non-shipping pilot report must be rejected by export_publish_bundle
    with pytest.raises(PublishExportError):
        export_publish_bundle(out_dir, base / "blocked_bundle.tar.gz")

    # Idempotent rerun must reuse without triggering ReimportBlockedError
    res2 = asyncio.run(
        run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(out_dir),
                pilot_dsn=DEFAULT_PILOT_DSN,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-pilot-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
    )
    assert res2.verdict == "SUCCESS_NON_SHIPPING", res2.report
    assert res2.report["counts"]["reused"] == 1
    assert res2.report["counts"]["generated"] == 0


def test_live_publish_export_import_and_compose_api_roundtrip(tmp_path: Path) -> None:
    """Real Pilot artifact -> Publish Bundle (.tar.gz) -> import -> unmodified Compose db + api."""
    _require_pilot_pg_reachable()
    asyncio.run(reset_pilot_db(pilot_admin_dsn=DEFAULT_PILOT_ADMIN_DSN))

    base = tmp_path.resolve()
    src, stg = _seed_real_qmt_source_and_stage(base, stock_code="600000.SH", stock_name="浦发银行")
    pilot_out = base / "pilot_gen"

    pilot_res = asyncio.run(
        run_pilot(
            PilotOptions(
                staging_dir=str(stg),
                out_dir=str(pilot_out),
                pilot_dsn=DEFAULT_PILOT_DSN,
                source_dir=str(src),
                target=1,
                floors={"SH": 1, "SZ": 0, "BJ": 0},
                seed="e2e-ship-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
    )
    assert pilot_res.verdict == "SUCCESS_NON_SHIPPING", pilot_res.report
    assert pilot_res.report is not None

    # Build a shipping-eligible pilot directory wrapping the real Pilot ZIP artifact
    shipping_dir = base / "pilot_ship"
    shipping_dir.mkdir()
    item = pilot_res.report["items"][0]
    shutil.copy2(pilot_out / item["relative_path"], shipping_dir / item["relative_path"])
    ship_report = {
        "contract_version": CONTRACT_VERSION,
        "run_id": f"ship-{uuid4().hex[:8]}",
        "verdict": "SUCCESS",
        "ship_eligible": True,
        "threshold_override": False,
        "source_verification": "verified",
        "items": [item],
    }
    (shipping_dir / REPORT_FILENAME).write_text(json.dumps(ship_report), encoding="utf-8")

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

        async def _verify_sent() -> None:
            async with _open_pg(host_db_dsn) as conn:
                row = await conn.fetchrow(
                    "SELECT status, content_hash FROM public.training_sets WHERE id = $1",
                    set_id,
                )
                assert row is not None
                assert str(row["status"]) == "sent"
                assert str(row["content_hash"]) == item["crc32"]

        asyncio.run(_verify_sent())
    finally:
        subprocess.run(
            [*compose_cmd, "down", "-v", "--rmi", "local", "--remove-orphans"],
            check=False,
        )
