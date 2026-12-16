"""Live PostgreSQL 15.12 integration suite for WP-B3 Cross-Device Sync A-Path.

Intentionally named without `test_*.py` prefix so unit CI without live PG does not
collect it; executed explicitly in isolated PostgreSQL 15.12 verification.
"""
from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import time
from typing import Any, Optional
from urllib.parse import urlparse
from uuid import UUID, uuid4

import asyncpg
import httpx
import pytest
import uvicorn

REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app import auth_routes, main, routes, sync_settled_routes  # noqa: E402
from app.auth import mint_access_token  # noqa: E402
from app.auth_repo import AsyncpgAuthRepository  # noqa: E402
from app.config import AppSettings  # noqa: E402
from app.lease_repo import AsyncpgLeaseRepository  # noqa: E402
from app.rate_limit import BoundedSlidingWindowRateLimiter  # noqa: E402
from app.sync_settled_models import (  # noqa: E402
    SyncError,
    parse_push_request,
)
from app.sync_settled_repo import AsyncpgSyncSettledRepository  # noqa: E402
from qmt_pilot_db import (  # noqa: E402
    CANONICAL_BUSINESS_CATALOG_SHA256,
    PILOT_META_EXPECTED,
    assert_pilot_db,
    assert_pilot_role_restricted,
    reset_pilot_db_conn,
    verify_business_catalog_fingerprint,
)

PR292_MERGE_SHA = "649d7efc89defc43f0b10eea3e38976e5955e3d7"
FIXTURE_PATH = BACKEND_DIR / "tests" / "fixtures" / "sync_settled_v1.json"
_SAFE_TEST_DB_RE = re.compile(r"\A(?:kt_auth_int(?:_[a-z0-9_]+)?|test_wp_b[1234]_[a-z0-9_]+|sync_pg_test_[a-z0-9_]+)\Z")
_JWT_SECRET = "pg-sync-test-jwt-secret-key-at-least-32-bytes!"


def _load_fixture() -> dict[str, Any]:
    return json.loads(FIXTURE_PATH.read_text(encoding="utf-8"))


def _make_settings(**overrides: Any) -> AppSettings:
    kwargs: dict[str, Any] = {"auth_jwt_secret": _JWT_SECRET}
    kwargs.update(overrides)
    return AppSettings(**kwargs)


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
            f"Refusing to run destructive sync PG integration suite against non-test database {db_name!r}"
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
                public.sync_pending_states,
                public.sync_review_archives,
                public.sync_user_settings,
                public.sync_deleted_identities,
                public.sync_trade_operations,
                public.sync_training_records,
                public.sync_training_epochs,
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
        await conn.execute("ALTER SEQUENCE public.sync_settled_seq RESTART WITH 1")
        await conn.execute("ALTER SEQUENCE public.sync_state_seq RESTART WITH 1")


async def _create_pg_user(auth_repo: AsyncpgAuthRepository, email: str) -> str:
    user, _, _, _ = await auth_repo.create_user_with_refresh_session(
        email=email,
        password_hash="scrypt$n=16384$r=8$p=1$abcd$efgh",
        display_name="SyncTester",
        now=datetime.now(timezone.utc),
        refresh_ttl_seconds=3600,
    )
    return user.user_id


def _make_simple_record(
    *,
    record_id: str,
    epoch_id: str,
    epoch_revision: int = 1,
    total_capital: float = 100000.0,
    created_at: int = 1730000100000,
    final_tick: int = 10,
) -> dict[str, Any]:
    return {
        "record_id": record_id,
        "epoch_id": epoch_id,
        "epoch_revision": epoch_revision,
        "record": {
            "trainingSetFilename": "600519.SH_1756656000.zip",
            "trainingSetSchemaVersion": 3,
            "createdAt": created_at,
            "stockCode": "600519.SH",
            "stockName": "贵州茅台",
            "startYear": 2024,
            "startMonth": 7,
            "totalCapital": total_capital,
            "profit": 0.0,
            "returnRate": 0.0,
            "maxDrawdown": -0.0,
            "buyCount": 0,
            "sellCount": 0,
            "feeSnapshot": {"commissionRate": 0.00025, "minCommissionEnabled": True},
            "finalTick": final_tick,
            "epochId": epoch_id,
            "epochRevision": epoch_revision,
        },
        "trade_operations": [],
    }


def _seed_record_fold(opening_capital: float, *, trades: list[dict[str, Any]], commission_rate: float = 0.00025) -> tuple[float, float, float, int, int]:
    """Build exact folded settlement figures in Python binary64 matching ReviewLedger."""
    cash = float(opening_capital)
    holdings = 0
    avg_cost = 0.0
    buys = 0
    sells = 0
    for tr in trades:
        p = tr["payload"]
        direction = p["direction"]
        price = float(p["price"])
        shares = int(p["shares"])
        comm = float(p["commission"])
        duty = float(p["stampDuty"])
        if direction == "buy":
            buys += 1
            cost = price * shares + comm
            new_h = holdings + shares
            if new_h > 0:
                avg_cost = (avg_cost * holdings + price * shares + comm) / new_h
            holdings = new_h
            cash -= cost
        else:
            sells += 1
            net_rev = price * shares - comm - duty
            holdings -= shares
            if holdings == 0:
                avg_cost = 0.0
            cash += net_rev
    total_cap = cash + holdings * 0.0
    profit = total_cap - opening_capital
    ret = profit / opening_capital
    return total_cap, profit, ret, buys, sells


@asynccontextmanager
async def _temp_pg_db(*, setup_mode: str, app_role_name: str = "kline_pilot_app"):
    """Create a disposable PG 15.12 DB & restricted runtime role mirroring pilot_init.sh."""
    base_url = _db_url()
    parsed = urlparse(base_url)
    suffix = uuid4().hex[:8]
    temp_db = f"sync_pg_test_{setup_mode}_{suffix}"
    role_name = f"{app_role_name}_{suffix}"
    role_pw = "sync_role_pw"
    host_port = f"{parsed.hostname or '127.0.0.1'}:{parsed.port or 5432}"
    admin_dsn = parsed._replace(path="/postgres").geturl()
    temp_admin_dsn = parsed._replace(path=f"/{temp_db}").geturl()
    role_dsn = parsed._replace(
        netloc=f"{role_name}:{role_pw}@{host_port}",
        path=f"/{temp_db}",
    ).geturl()

    admin_conn = await asyncpg.connect(admin_dsn)
    temp_admin_conn: Optional[asyncpg.Connection] = None
    try:
        await admin_conn.execute(f"DROP DATABASE IF EXISTS {temp_db} WITH (FORCE)")
        await admin_conn.execute(f"DROP ROLE IF EXISTS {role_name}")
        await admin_conn.execute(
            f"CREATE ROLE {role_name} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE "
            f"NOINHERIT NOREPLICATION PASSWORD '{role_pw}'"
        )
        await admin_conn.execute(f"CREATE DATABASE {temp_db} TEMPLATE template0")

        temp_admin_conn = await asyncpg.connect(temp_admin_dsn)
        if setup_mode == "fresh":
            schema_sql = (REPO_ROOT / "backend/sql/schema.sql").read_text(encoding="utf-8")
            await temp_admin_conn.execute(schema_sql)
            await temp_admin_conn.execute(
                f"""
                REVOKE CREATE ON SCHEMA public FROM PUBLIC, {role_name};
                REVOKE ALL ON DATABASE {temp_db} FROM PUBLIC;
                REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
                REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
                GRANT CONNECT ON DATABASE {temp_db} TO {role_name};
                GRANT USAGE ON SCHEMA public TO {role_name};
                GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
                    public.stocks, public.klines, public.stock_coverage, public.training_sets,
                    public.user_training_sets, public.users, public.refresh_tokens,
                    public.user_identities, public.apple_auth_challenges, public.apple_revocation_outbox,
                    public.sync_training_epochs, public.sync_training_records,
                    public.sync_trade_operations, public.sync_deleted_identities,
                    public.sync_user_settings, public.sync_review_archives,
                    public.sync_pending_states
                TO {role_name};
                GRANT USAGE, SELECT ON SEQUENCE
                    public.klines_id_seq, public.training_sets_id_seq,
                    public.user_identities_id_seq, public.sync_settled_seq,
                    public.sync_state_seq
                TO {role_name};
                """
            )
        elif setup_mode == "migrated":
            pre_0010_sql = subprocess.run(
                ["git", "show", f"{PR292_MERGE_SHA}:backend/sql/schema.sql"],
                cwd=str(REPO_ROOT),
                check=True,
                capture_output=True,
                text=True,
            ).stdout
            await temp_admin_conn.execute(pre_0010_sql)
            await temp_admin_conn.execute(
                f"""
                REVOKE CREATE ON SCHEMA public FROM PUBLIC, {role_name};
                REVOKE ALL ON DATABASE {temp_db} FROM PUBLIC;
                REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
                REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
                GRANT CONNECT ON DATABASE {temp_db} TO {role_name};
                GRANT USAGE ON SCHEMA public TO {role_name};
                GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
                    public.stocks, public.klines, public.stock_coverage, public.training_sets,
                    public.user_training_sets, public.users, public.refresh_tokens,
                    public.user_identities, public.apple_auth_challenges, public.apple_revocation_outbox
                TO {role_name};
                GRANT USAGE, SELECT ON SEQUENCE
                    public.klines_id_seq, public.training_sets_id_seq, public.user_identities_id_seq
                TO {role_name};
                """
            )
            forward_0010_sql = (
                REPO_ROOT / "backend/sql/migrations/0010_sync_settled_stream/forward.sql"
            ).read_text(encoding="utf-8")
            forward_0011_sql = (
                REPO_ROOT / "backend/sql/migrations/0011_sync_state_stream/forward.sql"
            ).read_text(encoding="utf-8")
            await temp_admin_conn.execute(forward_0010_sql)
            await temp_admin_conn.execute(forward_0011_sql)
        else:
            raise ValueError(f"unknown setup_mode={setup_mode}")

        await temp_admin_conn.close()
        temp_admin_conn = None
        yield temp_admin_dsn, role_dsn, role_name
    finally:
        if temp_admin_conn is not None and not temp_admin_conn.is_closed():
            await temp_admin_conn.close()
        await admin_conn.execute(f"DROP DATABASE IF EXISTS {temp_db} WITH (FORCE)")
        await admin_conn.execute(f"DROP ROLE IF EXISTS {role_name}")
        await admin_conn.close()


def test_pg_01_fresh_vs_migrated_catalog_parity_restricted_role_and_pilot_reset() -> None:
    """Verify fresh vs 0009->0010 parity, restricted role grants on BOTH, and reset_pilot_db_conn."""

    async def scenario() -> None:
        settings = _make_settings()
        fix = _load_fixture()
        e1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

        for mode in ("fresh", "migrated"):
            async with _temp_pg_db(setup_mode=mode) as (admin_dsn, role_dsn, role_name):
                adm_conn = await asyncpg.connect(admin_dsn)
                role_pool = await asyncpg.create_pool(role_dsn, min_size=1, max_size=4)
                try:
                    # 1. Canonical 14-table + 2-sequence catalog fingerprint parity
                    sha = await verify_business_catalog_fingerprint(adm_conn)
                    assert sha == CANONICAL_BUSINESS_CATALOG_SHA256

                    # 2. Seed pilot_schema.sql (pilot_meta + pilot_stock_source) & verify assert_pilot_db + restricted role check
                    await adm_conn.execute((REPO_ROOT / "backend/sql/pilot_schema.sql").read_text(encoding="utf-8"))
                    await adm_conn.execute(
                        f"""
                        REVOKE ALL ON TABLE public.pilot_meta, public.pilot_stock_source FROM PUBLIC;
                        GRANT SELECT ON TABLE public.pilot_meta TO {role_name};
                        GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.pilot_stock_source TO {role_name};
                        """
                    )
                    for k, v in PILOT_META_EXPECTED.items():
                        await adm_conn.execute(
                            "INSERT INTO public.pilot_meta (key, value) VALUES ($1, $2)", k, v
                        )

                    async with role_pool.acquire() as role_conn:
                        assert await assert_pilot_db(role_conn) == PILOT_META_EXPECTED
                        await assert_pilot_role_restricted(role_conn)

                    # 3. Exercise full A-path DML + sequence + account cascade strictly as restricted role
                    auth_repo = AsyncpgAuthRepository(role_pool)
                    sync_repo = AsyncpgSyncSettledRepository(role_pool)
                    uid = await _create_pg_user(auth_repo, f"restricted-{mode}@example.com")
                    await sync_repo.push_ops(
                        uid,
                        parse_push_request(
                            {
                                "ops": [
                                    {
                                        "kind": "epoch_create",
                                        "payloadVersion": 1,
                                        "epoch_id": e1,
                                        "payload": dict(fix["validActiveEpoch"]),
                                    },
                                    {
                                        "kind": "record_create",
                                        "payloadVersion": 1,
                                        **json.loads(json.dumps(fix["negativeDrawdownRecord"])),
                                    },
                                ]
                            },
                            max_ops_per_push=settings.sync_max_ops_per_push,
                        ),
                        settings=settings,
                    )
                    pulled = await sync_repo.pull_since(uid, since_seq=0, limit=10, settings=settings)
                    assert len(pulled.epochs) == 1
                    assert len(pulled.records) == 1
                    assert len(pulled.trade_operations) == 2

                    # 4. Populated reset_pilot_db_conn must preserve pilot_meta, wipe A-path, and reset sync_settled_seq=1
                    seq_before = await adm_conn.fetchrow("SELECT last_value, is_called FROM public.sync_settled_seq")
                    assert int(seq_before["last_value"]) >= 2 and bool(seq_before["is_called"]) is True
                    await reset_pilot_db_conn(adm_conn)

                    assert await adm_conn.fetchval("SELECT count(*) FROM public.users") == 0
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.sync_training_epochs") == 0
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.sync_training_records") == 0
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.sync_trade_operations") == 0
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.sync_deleted_identities") == 0
                    seq_after = await adm_conn.fetchrow("SELECT last_value, is_called FROM public.sync_settled_seq")
                    assert int(seq_after["last_value"]) == 1 and bool(seq_after["is_called"]) is False
                    assert await assert_pilot_db(adm_conn) == PILOT_META_EXPECTED

                    # 5. Re-push & verify DELETE /auth/account cascade under restricted role
                    uid2 = await _create_pg_user(auth_repo, f"cascade-{mode}@example.com")
                    await sync_repo.push_ops(
                        uid2,
                        parse_push_request(
                            {
                                "ops": [
                                    {
                                        "kind": "epoch_create",
                                        "payloadVersion": 1,
                                        "epoch_id": e1,
                                        "payload": dict(fix["validActiveEpoch"]),
                                    }
                                ]
                            },
                            max_ops_per_push=settings.sync_max_ops_per_push,
                        ),
                        settings=settings,
                    )
                    await auth_repo.delete_user_account_and_enqueue_apple_revocations(
                        uid2, now=datetime.now(timezone.utc)
                    )
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.sync_training_epochs") == 0
                    assert await adm_conn.fetchval("SELECT count(*) FROM public.users") == 0
                finally:
                    await role_pool.close()
                    await adm_conn.close()

    asyncio.run(scenario())


def test_pg_02_dual_tenant_same_uuid_concurrent_locks_tombstones_and_binary64() -> None:
    """Verify dual-tenant identical UUID isolation, concurrent FOR UPDATE races, tombstones, -0.0/1e20 & 2^40 binary64."""

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url(), min_size=4, max_size=12)
        await _reset_all(pool)
        auth_repo = AsyncpgAuthRepository(pool)
        sync_repo = AsyncpgSyncSettledRepository(pool)
        settings = _make_settings()
        fix = _load_fixture()
        try:
            uid_a = await _create_pg_user(auth_repo, "pg-a@example.com")
            uid_b = await _create_pg_user(auth_repo, "pg-b@example.com")

            same_e1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
            same_e2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
            same_rec = json.loads(json.dumps(fix["negativeDrawdownRecord"]))

            # Push identical epoch/record/trade UUIDs for BOTH tenants
            req_init = parse_push_request(
                {
                    "ops": [
                        {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": same_e1, "payload": dict(fix["validActiveEpoch"])},
                        {"kind": "record_create", "payloadVersion": 1, **same_rec},
                    ]
                },
                max_ops_per_push=settings.sync_max_ops_per_push,
            )
            await sync_repo.push_ops(uid_a, req_init, settings=settings)
            await sync_repo.push_ops(uid_b, req_init, settings=settings)

            # Tenant A retires & deletes same_e1 -> PG tombstone 409 for A, ZERO impact on B
            await sync_repo.push_ops(
                uid_a,
                parse_push_request(
                    {
                        "ops": [
                            {
                                "kind": "epoch_rollover",
                                "payloadVersion": 1,
                                "retire_epoch_id": same_e1,
                                "base_epoch_version": 1,
                                "ended_at": 1730001000000,
                                "new_epoch_id": same_e2,
                                "new_payload": dict(
                                    fix["validActiveEpoch"],
                                    epochNumber=2,
                                    revision=1,
                                    startedAt=1730001000000,
                                ),
                            },
                            {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": same_e1, "base_epoch_version": 2},
                        ]
                    },
                    max_ops_per_push=settings.sync_max_ops_per_push,
                ),
                settings=settings,
            )

            # Tenant A cannot reuse deleted epoch, record, or trade op UUID
            for kind, payload_obj in (
                (
                    "epoch_create",
                    {
                        "ops": [
                            {
                                "kind": "epoch_create",
                                "payloadVersion": 1,
                                "epoch_id": same_e1,
                                "payload": dict(fix["validActiveEpoch"], epochNumber=3, status="archived", endedAt=1730002000000),
                            }
                        ]
                    },
                ),
                (
                    "record_create",
                    {
                        "ops": [
                            {
                                "kind": "record_create",
                                "payloadVersion": 1,
                                **{
                                    **same_rec,
                                    "epoch_id": same_e2,
                                    "record": {**same_rec["record"], "epochId": same_e2, "totalCapital": 100000.0},
                                    "trade_operations": [],
                                },
                            }
                        ]
                    },
                ),
            ):
                with pytest.raises(SyncError) as exc_tomb:
                    await sync_repo.push_ops(
                        uid_a,
                        parse_push_request(payload_obj, max_ops_per_push=settings.sync_max_ops_per_push),
                        settings=settings,
                    )
                assert exc_tomb.value.status_code == 409 and exc_tomb.value.code == "identity_tombstoned", kind

            # Tenant B still owns all identical UUIDs untouched
            pull_b = await sync_repo.pull_since(uid_b, since_seq=0, limit=50, settings=settings)
            assert [e.epoch_id for e in pull_b.epochs] == [same_e1]
            assert [r.record_id for r in pull_b.records] == [same_rec["record_id"]]
            assert len(pull_b.trade_operations) == 2
            assert pull_b.deleted_identities == []

            # Concurrent same-version updates under PG `users FOR UPDATE`: exactly ONE succeeds, ONE hits 409
            r1, r2 = await asyncio.gather(
                sync_repo.push_ops(
                    uid_b,
                    parse_push_request(
                        {"ops": [{"kind": "epoch_update", "payloadVersion": 1, "epoch_id": same_e1, "base_epoch_version": 1, "custom_name": "Race-A", "note": None}]},
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                ),
                sync_repo.push_ops(
                    uid_b,
                    parse_push_request(
                        {"ops": [{"kind": "epoch_update", "payloadVersion": 1, "epoch_id": same_e1, "base_epoch_version": 1, "custom_name": "Race-B", "note": None}]},
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                ),
                return_exceptions=True,
            )
            statuses = sorted(
                ("ERR:" + res.code if isinstance(res, SyncError) else "OK")
                for res in (r1, r2)
            )
            assert statuses == ["ERR:epoch_version_conflict", "OK"], (r1, r2)

            # Binary64 2^40 -> 1.99951171875 exact fold + follow-up record + PG JSONB -0.0 and 1e20 roundtrip
            uid_c = await _create_pg_user(auth_repo, "pg-bin64@example.com")
            b64 = fix["consecutiveBinary64LargeLoss"]
            e_bin = b64["record1"]["epochId"]
            open_cap = float(b64["openingCapital"])  # 2^40
            next_cap = float(b64["expectedNextCapital"])  # 1.99951171875
            rec2 = {
                "record_id": "e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2",
                "epoch_id": e_bin,
                "epoch_revision": 1,
                "record": {
                    "trainingSetFilename": "600519.SH_1756656000.zip",
                    "trainingSetSchemaVersion": 3,
                    "createdAt": 1730000040000,
                    "stockCode": "600519.SH",
                    "stockName": "贵州茅台",
                    "startYear": 2024,
                    "startMonth": 8,
                    "totalCapital": next_cap,
                    "profit": 0.0,
                    "returnRate": 0.0,
                    "maxDrawdown": -0.0,
                    "buyCount": 0,
                    "sellCount": 0,
                    "feeSnapshot": {"commissionRate": 0.0, "minCommissionEnabled": False},
                    "finalTick": 2,
                    "epochId": e_bin,
                    "epochRevision": 1,
                },
                "trade_operations": [],
            }
            e_1e20 = "e0e0e0e0-e0e0-4e0e-8e0e-e0e0e0e0e0e0"
            await sync_repo.push_ops(
                uid_c,
                parse_push_request(
                    {
                        "ops": [
                            {
                                "kind": "epoch_create",
                                "payloadVersion": 1,
                                "epoch_id": e_bin,
                                "payload": {
                                    "epochNumber": 1,
                                    "customName": "Binary64",
                                    "note": None,
                                    "initialCapital": open_cap,
                                    "startedAt": 1730000010000,
                                    "endedAt": None,
                                    "status": "active",
                                    "revision": 1,
                                },
                            },
                            {
                                "kind": "record_create",
                                "payloadVersion": 1,
                                "record_id": "d3d3d3d3-d3d3-4d3d-8d3d-d3d3d3d3d3d3",
                                "epoch_id": e_bin,
                                "epoch_revision": 1,
                                "record": b64["record1"],
                                "trade_operations": b64["ops1"],
                            },
                            {"kind": "record_create", "payloadVersion": 1, **rec2},
                            {
                                "kind": "epoch_rollover",
                                "payloadVersion": 1,
                                "retire_epoch_id": e_bin,
                                "base_epoch_version": 1,
                                "ended_at": 1730000200000,
                                "new_epoch_id": e_1e20,
                                "new_payload": {
                                    "epochNumber": 2,
                                    "customName": None,
                                    "note": None,
                                    "initialCapital": 1e20,
                                    "startedAt": 1730000200000,
                                    "endedAt": None,
                                    "status": "active",
                                    "revision": 1,
                                },
                            },
                        ]
                    },
                    max_ops_per_push=settings.sync_max_ops_per_push,
                ),
                settings=settings,
            )

            pull_c = await sync_repo.pull_since(uid_c, since_seq=0, limit=50, settings=settings)
            assert [e.payload.initialCapital for e in pull_c.epochs] == [open_cap, 1e20]
            assert pull_c.epochs[0].current_capital == next_cap
            assert pull_c.records[1].payload.totalCapital == next_cap
            assert str(pull_c.records[1].payload.maxDrawdown) == "0.0"
            assert str(pull_c.trade_operations[0].payload.stampDuty) == "0.0"
        finally:
            await pool.close()

    asyncio.run(scenario())


def test_pg_03_quotas_chunked_413_http_and_account_delete() -> None:
    """Verify O(1) PG quotas, idempotent retry at quota, real HTTP+PG 2 MiB chunked 413, and DELETE /auth/account."""

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url(), min_size=2, max_size=8)
        await _reset_all(pool)
        auth_repo = AsyncpgAuthRepository(pool)
        sync_repo = AsyncpgSyncSettledRepository(pool)
        fix = _load_fixture()
        try:
            # 1. PG O(1) live / 10x physical / payload byte quotas + rollback + idempotent retry at quota
            q_settings = _make_settings(
                sync_max_live_epochs=1,
                sync_max_live_records=2,
                sync_max_live_trade_ops=2,
                sync_max_payload_bytes=450,
            )
            uid = await _create_pg_user(auth_repo, "pg-quota@example.com")
            e1 = "10101010-1010-4101-8101-101010101010"
            e2 = "20202020-2020-4202-8202-202020202020"
            await sync_repo.push_ops(
                uid,
                parse_push_request(
                    {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1, "payload": dict(fix["validActiveEpoch"])}]},
                    max_ops_per_push=q_settings.sync_max_ops_per_push,
                ),
                settings=q_settings,
            )
            # Pushing a second live epoch via rollover exceeds live limit (1)
            with pytest.raises(SyncError) as exc_live:
                await sync_repo.push_ops(
                    uid,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_rollover",
                                    "payloadVersion": 1,
                                    "retire_epoch_id": e1,
                                    "base_epoch_version": 1,
                                    "ended_at": 1730001000000,
                                    "new_epoch_id": e2,
                                    "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, startedAt=1730001000000),
                                }
                            ]
                        },
                        max_ops_per_push=q_settings.sync_max_ops_per_push,
                    ),
                    settings=q_settings,
                )
            assert exc_live.value.status_code == 409 and exc_live.value.code == "sync_quota_exceeded"

            # Verify rollback did not corrupt O(1) counters or insert e2
            async with pool.acquire() as conn:
                cnt_row = await conn.fetchrow(
                    "SELECT sync_live_epochs, sync_total_epochs, sync_payload_bytes FROM public.users WHERE user_id = $1",
                    uid,
                )
                assert cnt_row["sync_live_epochs"] == 1
                assert cnt_row["sync_total_epochs"] == 1

            # Idempotent retry while at quota succeeds (0 delta)
            idem = await sync_repo.push_ops(
                uid,
                parse_push_request(
                    {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1, "payload": dict(fix["validActiveEpoch"])}]},
                    max_ops_per_push=q_settings.sync_max_ops_per_push,
                ),
                settings=q_settings,
            )
            assert idem.results[0].status == "idempotent"

            # Explicitly trigger 10x physical row cap (sync_max_live_epochs=2 => total physical cap = 20)
            phys_uid = await _create_pg_user(auth_repo, "pg-10x-phys@example.com")
            phys_settings = _make_settings(
                sync_max_live_epochs=2,
                sync_max_payload_bytes=1024 * 1024,
            )
            cur_eid = str(UUID(int=0x500001))
            await sync_repo.push_ops(
                phys_uid,
                parse_push_request(
                    {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": cur_eid, "payload": dict(fix["validActiveEpoch"])}]},
                    max_ops_per_push=phys_settings.sync_max_ops_per_push,
                ),
                settings=phys_settings,
            )
            for idx in range(2, 21):
                nxt_eid = str(UUID(int=0x500000 + idx))
                await sync_repo.push_ops(
                    phys_uid,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_rollover",
                                    "payloadVersion": 1,
                                    "retire_epoch_id": cur_eid,
                                    "base_epoch_version": 1,
                                    "ended_at": 1730000000000 + idx * 1000,
                                    "new_epoch_id": nxt_eid,
                                    "new_payload": dict(fix["validActiveEpoch"], epochNumber=idx, startedAt=1730000000000 + idx * 1000),
                                },
                                {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": cur_eid, "base_epoch_version": 2},
                            ]
                        },
                        max_ops_per_push=phys_settings.sync_max_ops_per_push,
                    ),
                    settings=phys_settings,
                )
                cur_eid = nxt_eid

            with pytest.raises(SyncError) as exc_phys10:
                await sync_repo.push_ops(
                    phys_uid,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_rollover",
                                    "payloadVersion": 1,
                                    "retire_epoch_id": cur_eid,
                                    "base_epoch_version": 1,
                                    "ended_at": 1730099999000,
                                    "new_epoch_id": str(UUID(int=0x500021)),
                                    "new_payload": dict(fix["validActiveEpoch"], epochNumber=21, startedAt=1730099999000),
                                }
                            ]
                        },
                        max_ops_per_push=phys_settings.sync_max_ops_per_push,
                    ),
                    settings=phys_settings,
                )
            assert exc_phys10.value.status_code == 409 and exc_phys10.value.code == "sync_quota_exceeded"
            assert "physical" in str(exc_phys10.value)

            # Byte limit 409 check on record
            roll = await sync_repo.push_ops(
                uid,
                parse_push_request(
                    {
                        "ops": [
                            {
                                "kind": "epoch_rollover",
                                "payloadVersion": 1,
                                "retire_epoch_id": e1,
                                "base_epoch_version": 1,
                                "ended_at": 1730001000000,
                                "new_epoch_id": e2,
                                "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, startedAt=1730001000000),
                            },
                            {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": e1, "base_epoch_version": 2},
                        ]
                    },
                    max_ops_per_push=_make_settings(sync_max_live_epochs=10).sync_max_ops_per_push,
                ),
                settings=_make_settings(sync_max_live_epochs=10),
            )
            assert roll.results[1].status == "applied"

            with pytest.raises(SyncError) as exc_bytes:
                await sync_repo.push_ops(
                    uid,
                    parse_push_request(
                        {"ops": [{"kind": "record_create", "payloadVersion": 1, **_make_simple_record(record_id="30303030-3030-4303-8303-303030303030", epoch_id=e2)}]},
                        max_ops_per_push=q_settings.sync_max_ops_per_push,
                    ),
                    settings=q_settings,
                )
            assert exc_bytes.value.status_code == 409 and exc_bytes.value.code == "sync_quota_exceeded"
            assert "byte" in str(exc_bytes.value)
        finally:
            await pool.close()

    asyncio.run(scenario())

    # 2. Live HTTP ASGI + uvicorn PG integration: push, pull, 2 MiB chunked 413, DELETE /auth/account
    async def http_scenario() -> None:
        pool = await asyncpg.create_pool(_db_url(), min_size=2, max_size=6)
        await _reset_all(pool)
        auth_repo = AsyncpgAuthRepository(pool)
        lease_repo = AsyncpgLeaseRepository(pool)
        sync_repo = AsyncpgSyncSettledRepository(pool)
        settings = _make_settings()
        limiter = BoundedSlidingWindowRateLimiter(
            enabled=True, window_seconds=60, ip_max_requests=200, user_max_requests=200
        )
        main.app.dependency_overrides[routes.get_settings] = lambda: settings
        main.app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
        main.app.dependency_overrides[routes.get_repo] = lambda: lease_repo
        main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
        main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: sync_repo
        try:
            uid = await _create_pg_user(auth_repo, "http-pg@example.com")
            tok = mint_access_token(settings, user_id=uid, auth_time=int(time.time()))
            hdr = {"Authorization": f"Bearer {tok}"}
            fix = _load_fixture()
            e1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

            transport = httpx.ASGITransport(app=main.app)
            async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                r_push = await client.post(
                    "/sync/settled/push",
                    json={"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1, "payload": fix["validActiveEpoch"]}]},
                    headers=hdr,
                )
                assert r_push.status_code == 200
                r_pull = await client.get("/sync/settled/pull?since_seq=0&limit=10", headers=hdr)
                assert r_pull.status_code == 200 and len(r_pull.json()["epochs"]) == 1

                # Real local TCP uvicorn chunked > 2 MiB -> 413 with PG wired
                import selectors
                import threading

                sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                sock.bind(("127.0.0.1", 0))
                port = sock.getsockname()[1]
                sock.close()
                server = uvicorn.Server(uvicorn.Config(main.app, host="127.0.0.1", port=port, log_level="warning", lifespan="off"))
                th = threading.Thread(target=server.run, daemon=True)
                th.start()
                try:
                    deadline = time.monotonic() + 5.0
                    while not server.started:
                        assert time.monotonic() < deadline
                        time.sleep(0.02)
                    chunk = b"a" * 65536
                    chunk_hex = f"{len(chunk):x}\r\n".encode("ascii")
                    chunked_req = (
                        f"POST /sync/settled/push HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                        f"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n".encode("ascii")
                        + (chunk_hex + chunk + b"\r\n") * 33
                        + b"0\r\n\r\n"
                    )
                    with socket.create_connection(("127.0.0.1", port), timeout=5.0) as tcp_c:
                        tcp_c.setblocking(False)
                        sel = selectors.DefaultSelector()
                        sel.register(tcp_c, selectors.EVENT_READ | selectors.EVENT_WRITE)
                        view = memoryview(chunked_req)
                        sent_off = 0
                        w_done = False
                        resp_chunks: list[bytes] = []
                        dl = time.monotonic() + 5.0
                        try:
                            while time.monotonic() < dl:
                                for _k, m in sel.select(timeout=0.5):
                                    if m & selectors.EVENT_READ:
                                        try:
                                            d = tcp_c.recv(4096)
                                        except (BlockingIOError, InterruptedError):
                                            d = b""
                                        except ConnectionResetError:
                                            d = b""
                                        if d == b"":
                                            dl = 0
                                            break
                                        if d:
                                            resp_chunks.append(d)
                                    if (m & selectors.EVENT_WRITE) and not w_done:
                                        try:
                                            sent_off += tcp_c.send(view[sent_off : sent_off + 65536])
                                            if sent_off >= len(view):
                                                w_done = True
                                                sel.modify(tcp_c, selectors.EVENT_READ)
                                        except (BrokenPipeError, ConnectionResetError):
                                            w_done = True
                                            sel.modify(tcp_c, selectors.EVENT_READ)
                                        except (BlockingIOError, InterruptedError):
                                            pass
                        finally:
                            sel.close()
                    raw_413 = b"".join(resp_chunks).decode("utf-8", errors="replace")
                    assert "413" in raw_413.splitlines()[0] and "payload_too_large" in raw_413
                finally:
                    server.should_exit = True
                    th.join(timeout=5.0)

                # DELETE /auth/account atomically purges A-path + users rows in PG
                r_del = await client.delete(
                    "/auth/account",
                    headers={**hdr, "X-Confirm-Account-Deletion": "DELETE"},
                )
                assert r_del.status_code in (200, 202, 204)
                async with pool.acquire() as conn:
                    assert await conn.fetchval("SELECT count(*) FROM public.users WHERE user_id = $1", uid) == 0
                    assert await conn.fetchval("SELECT count(*) FROM public.sync_training_epochs WHERE user_id = $1", uid) == 0
        finally:
            main.app.dependency_overrides.clear()
            await pool.close()

    asyncio.run(http_scenario())


class _CountingConnProxy:
    """Asyncpg connection proxy capturing exact SQL queries executed during pull_since."""

    def __init__(self, conn: asyncpg.Connection) -> None:
        self._conn = conn
        self.queries: list[tuple[str, tuple[Any, ...]]] = []

    def __getattr__(self, name: str) -> Any:
        return getattr(self._conn, name)

    async def fetch(self, query: str, *args: Any, **kwargs: Any) -> Any:
        self.queries.append((query, args))
        return await self._conn.fetch(query, *args, **kwargs)

    async def fetchrow(self, query: str, *args: Any, **kwargs: Any) -> Any:
        self.queries.append((query, args))
        return await self._conn.fetchrow(query, *args, **kwargs)

    async def fetchval(self, query: str, *args: Any, **kwargs: Any) -> Any:
        self.queries.append((query, args))
        return await self._conn.fetchval(query, *args, **kwargs)


class _CountingPoolProxy:
    def __init__(self, pool: asyncpg.Pool) -> None:
        self._pool = pool
        self.proxies: list[_CountingConnProxy] = []

    @asynccontextmanager
    async def acquire(self):
        async with self._pool.acquire() as conn:
            proxy = _CountingConnProxy(conn)
            self.proxies.append(proxy)
            yield proxy


def test_pg_04_closure_arrival_paths_and_bounded_reads() -> None:
    """Verify distinct active_epoch_id != supersedes_epoch_id closure paths & O(limit) key-only bounded reads at limit=500."""

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url(), min_size=2, max_size=6)
        await _reset_all(pool)
        auth_repo = AsyncpgAuthRepository(pool)
        sync_repo = AsyncpgSyncSettledRepository(pool)
        settings = _make_settings()
        fix = _load_fixture()
        try:
            # 1. Paginated limit=1 with distinct active_epoch_id (e1) != supersedes_epoch_id (e2)
            # BOTH paths: (a) when new_active (e3) arrives in closure_epochs[], (b) when new_active arrives in epochs[]
            uid1 = await _create_pg_user(auth_repo, "closure@example.com")
            e1 = "11111111-1111-4111-8111-111111111111"
            e2 = "22222222-2222-4222-8222-222222222222"
            e3 = "33333333-3333-4333-8333-333333333333"
            r1 = "44444444-4444-4444-8444-444444444444"
            e4 = "55555555-5555-4555-8555-555555555555"
            for single_op in (
                {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1, "payload": dict(fix["validActiveEpoch"], epochNumber=1)},
                {
                    "kind": "epoch_rollover",
                    "payloadVersion": 1,
                    "retire_epoch_id": e1,
                    "base_epoch_version": 1,
                    "ended_at": 1730001000000,
                    "new_epoch_id": e2,
                    "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, startedAt=1730001000000),
                },
                {
                    "kind": "epoch_rollover",
                    "payloadVersion": 1,
                    "retire_epoch_id": e2,
                    "base_epoch_version": 1,
                    "ended_at": 1730002000000,
                    "new_epoch_id": e3,
                    "new_payload": dict(fix["validActiveEpoch"], epochNumber=3, startedAt=1730002000000),
                },
                {"kind": "record_create", "payloadVersion": 1, **_make_simple_record(record_id=r1, epoch_id=e3)},
                {"kind": "epoch_update", "payloadVersion": 1, "epoch_id": e3, "base_epoch_version": 1, "custom_name": "ActiveE3", "note": None},
            ):
                await sync_repo.push_ops(
                    uid1,
                    parse_push_request({"ops": [single_op]}, max_ops_per_push=settings.sync_max_ops_per_push),
                    settings=settings,
                )
            # Case A: r1 at sync_seq=4 brings parent e3 into closure_epochs[] (e3.sync_seq was bumped to 5),
            # triggering retirement closure for active_epoch_id=e1 and e3.supersedes_epoch_id=e2!
            p_case_a = await sync_repo.pull_since(uid1, since_seq=3, limit=1, settings=settings, active_epoch_id=e1)
            assert p_case_a.next_seq == 4
            assert p_case_a.has_more is True
            closure_ids = {e.epoch_id for e in p_case_a.closure_epochs}
            assert e3 in closure_ids
            assert e2 in closure_ids
            assert e1 in closure_ids
            # Case B: rollover e3 -> e4 at sync_seq=6; pull since_seq=5, limit=1 -> e4 arrives directly in epochs[],
            # while active_epoch_id=e1 and supersedes_epoch_id=e3 arrive in closure_epochs!
            await sync_repo.push_ops(
                uid1,
                parse_push_request(
                    {
                        "ops": [
                            {
                                "kind": "epoch_rollover",
                                "payloadVersion": 1,
                                "retire_epoch_id": e3,
                                "base_epoch_version": 2,
                                "ended_at": 1730003000000,
                                "new_epoch_id": e4,
                                "new_payload": dict(fix["validActiveEpoch"], epochNumber=4, startedAt=1730003000000),
                            }
                        ]
                    },
                    max_ops_per_push=settings.sync_max_ops_per_push,
                ),
                settings=settings,
            )
            p_case_b = await sync_repo.pull_since(
                uid1,
                since_seq=5,
                limit=1,
                settings=settings,
                active_epoch_id=e1,
            )
            assert p_case_b.next_seq == 6
            assert {e3, e4} <= {e.epoch_id for e in p_case_b.epochs}
            assert e1 in {e.epoch_id for e in p_case_b.closure_epochs}

            # Mixed archived-row + tombstone closure AND out-of-order [op_index=1, op_index=0] PG retry
            neg = fix["negativeDrawdownRecord"]
            r_mix = dict(
                neg,
                record_id="66666666-6666-4666-8666-666666666666",
                epoch_id=e4,
                record=dict(
                    neg["record"],
                    epochId=e4,
                ),
                trade_operations=[
                    dict(neg["trade_operations"][1], op_id="77777777-7777-4777-8777-777777777777"),
                    dict(neg["trade_operations"][0], op_id="88888888-8888-4888-8888-888888888888"),
                ],
            )
            mix_req = parse_push_request(
                {"ops": [{"kind": "record_create", "payloadVersion": 1, **r_mix}]},
                max_ops_per_push=settings.sync_max_ops_per_push,
            )
            m1 = await sync_repo.push_ops(uid1, mix_req, settings=settings)
            m2 = await sync_repo.push_ops(uid1, mix_req, settings=settings)
            assert m1.results[0].status == "applied"
            assert m2.results[0].status == "idempotent"
            assert m2.results[0].sync_seq == m1.results[0].sync_seq

            # Delete archived e1 (seq=8) -> pull since_seq=6, limit=1, active_epoch_id=e1:
            # cursor advances only to seq=7 (e4/r_mix), archived e3 arrives in closure_epochs,
            # tombstoned ("epoch", e1) arrives in closure_deleted_identities (NOT deleted_identities),
            # and next_seq remains 7!
            await sync_repo.push_ops(
                uid1,
                parse_push_request(
                    {"ops": [{"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": e1, "base_epoch_version": 2}]},
                    max_ops_per_push=settings.sync_max_ops_per_push,
                ),
                settings=settings,
            )
            p_mix = await sync_repo.pull_since(uid1, since_seq=6, limit=1, settings=settings, active_epoch_id=e1)
            assert p_mix.has_more is True
            assert p_mix.next_seq == 7
            assert e4 in {e.epoch_id for e in p_mix.epochs} | {e.epoch_id for e in p_mix.closure_epochs}
            assert e3 in {e.epoch_id for e in p_mix.closure_epochs}
            assert ("epoch", e1) in {(d.entity_type, d.entity_id) for d in p_mix.closure_deleted_identities}
            assert ("epoch", e1) not in {(d.entity_type, d.entity_id) for d in p_mix.deleted_identities}

            # 2. Bounded-read test at limit=500 with >= 515 archived epochs, >= 515 records, AND >= 515 tombstones
            uid2 = await _create_pg_user(auth_repo, "bounded-500@example.com")
            high_settings = _make_settings(
                sync_max_live_epochs=2000,
                sync_max_live_records=2000,
                sync_max_live_trade_ops=5000,
                sync_max_payload_bytes=100 * 1024 * 1024,
                sync_max_ops_per_push=200,
            )
            chain_ids = [str(UUID(int=0x200000 + i)) for i in range(1031)]
            await sync_repo.push_ops(
                uid2,
                parse_push_request(
                    {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": chain_ids[0], "payload": dict(fix["validActiveEpoch"], epochNumber=1)}]},
                    max_ops_per_push=200,
                ),
                settings=high_settings,
            )
            cur_idx = 0
            for chunk_len in (100, 100, 100, 100, 100, 15, 100, 100, 100, 100, 115):
                batch = []
                for _ in range(chunk_len):
                    src = chain_ids[cur_idx]
                    dst = chain_ids[cur_idx + 1]
                    batch.append(
                        {
                            "kind": "epoch_rollover",
                            "payloadVersion": 1,
                            "retire_epoch_id": src,
                            "base_epoch_version": 1,
                            "ended_at": 1730001000000 + cur_idx,
                            "new_epoch_id": dst,
                            "new_payload": dict(
                                fix["validActiveEpoch"],
                                epochNumber=cur_idx + 2,
                                startedAt=1730001000000 + cur_idx,
                            ),
                        }
                    )
                    cur_idx += 1
                await sync_repo.push_ops(uid2, parse_push_request({"ops": batch}, max_ops_per_push=200), settings=high_settings)

            # Delete archived epochs 515..1029 -> 515 root tombstones while preserving 515 surviving archived epochs (0..514) + active 1030
            for start in range(515, 1030, 150):
                batch = [
                    {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": chain_ids[i], "base_epoch_version": 2}
                    for i in range(start, min(1030, start + 150))
                ]
                await sync_repo.push_ops(uid2, parse_push_request({"ops": batch}, max_ops_per_push=200), settings=high_settings)

            # Push 515 records attached to active epoch chain_ids[1030]
            e_live = chain_ids[1030]
            for start in range(0, 515, 150):
                batch = [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        **_make_simple_record(
                            record_id=str(UUID(int=0x100000 + i)),
                            epoch_id=e_live,
                            created_at=1730002000000 + i,
                        ),
                    }
                    for i in range(start, min(515, start + 150))
                ]
                await sync_repo.push_ops(uid2, parse_push_request({"ops": batch}, max_ops_per_push=200), settings=high_settings)

            counting_pool = _CountingPoolProxy(pool)
            counting_repo = AsyncpgSyncSettledRepository(counting_pool)
            res_500 = await counting_repo.pull_since(uid2, since_seq=0, limit=500, settings=high_settings)
            assert res_500.has_more is True
            assert len(res_500.epochs) == 500
            assert len(res_500.records) == 0

            # Verify ONLY key columns queried with LIMIT <= 502 (limit+2) before hydration, exact pre-hydration COUNT(*),
            # and hydration only fetches selected <= 500 IDs leaving lookahead rows' JSONB unhydrated.
            assert len(counting_pool.proxies) == 1
            queries = counting_pool.proxies[0].queries
            key_fetches = [
                (i, q[0], q[1])
                for i, q in enumerate(queries)
                if "LIMIT $3" in q[0] and "FROM public.sync_" in q[0]
            ]
            assert len(key_fetches) == 3, key_fetches
            for _idx, sql_txt, args in key_fetches:
                assert "payload" not in sql_txt.split("FROM")[0], f"key fetch must NOT read JSONB payload: {sql_txt}"
                assert args[-1] <= 502, f"key fetch LIMIT exceeded limit+2: {args}"

            count_queries = [
                (i, q[0], q[1])
                for i, q in enumerate(queries)
                if "COUNT(*)::bigint" in q[0] and "public.sync_trade_operations" in q[0]
            ]
            hydration_queries = [
                (i, q[0], q[1])
                for i, q in enumerate(queries)
                if "payload" in q[0].split("FROM")[0] and "ANY($2::uuid[])" in q[0]
            ]
            assert len(count_queries) == 1 and len(count_queries[0][2][1]) == 502
            assert {str(u) for u in count_queries[0][2][1]} == {
                str(UUID(int=0x100000 + i)) for i in range(502)
            }
            assert hydration_queries
            assert count_queries[0][0] < hydration_queries[0][0]
            assert len(hydration_queries[0][2][1]) == 500
            assert {str(u) for u in hydration_queries[0][2][1]} == {e.epoch_id for e in res_500.epochs}
        finally:
            await pool.close()

    asyncio.run(scenario())
