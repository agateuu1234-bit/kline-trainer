# backend/tests/pilot_pg_integration.py
"""真实 Docker Pilot PostgreSQL 15.12 集成测试（需本地 127.0.0.1:5434 容器与 asyncpg）。

说明：GitHub Actions `backend pytest (full suite)` 以无 Docker/无 asyncpg 环境运行且启用
0-skip 门禁，故本文件刻意不以 `test_*.py` 命名，改由 `.github/workflows/schema-smoke.yml`
(`pilot-pg-integration` job) 在独立临时容器中执行；本地亦可通过
`pytest backend/tests/pilot_pg_integration.py -q -rs` 显式执行真实容器生命周期验证。
"""
from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from pathlib import Path
import socket
import sys
import uuid

import asyncpg
import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

from qmt_pilot_db import (  # noqa: E402
    CANONICAL_BUSINESS_CATALOG_SHA256,
    PILOT_META_EXPECTED,
    PilotDbBoundaryError,
    assert_pilot_db,
    assert_pilot_role_restricted,
    check_pilot_db,
    pilot_session_lock,
    reset_pilot_db,
    reset_pilot_db_conn,
    verify_business_catalog_fingerprint,
)

DEFAULT_PILOT_DSN = "postgresql://kline_pilot_app:pilot_local_app@127.0.0.1:5434/kline_pilot"
DEFAULT_PILOT_ADMIN_DSN = (
    "postgresql://kline_pilot_admin:pilot_local_admin@127.0.0.1:5434/kline_pilot"
)
DEFAULT_POSTGRES_ADMIN_DSN = (
    "postgresql://kline_pilot_admin:pilot_local_admin@127.0.0.1:5434/postgres"
)


def _db_dsn(
    db_name: str,
    *,
    user: str = "kline_pilot_admin",
    password: str = "pilot_local_admin",
) -> str:
    return f"postgresql://{user}:{password}@127.0.0.1:5434/{db_name}"


def _require_pilot_pg_reachable() -> None:
    try:
        with socket.create_connection(("127.0.0.1", 5434), timeout=1.0):
            return
    except OSError as exc:
        pytest.fail(
            "Pilot PG 15.12 容器未在 127.0.0.1:5434 监听"
            f"（请先运行 docker compose -f backend/docker-compose.pilot.yml up -d）：{exc}"
        )


@asynccontextmanager
async def _open_pg(dsn: str):
    conn = await asyncpg.connect(dsn)
    try:
        yield conn
    finally:
        await conn.close()


@asynccontextmanager
async def _disposable_pilot_db():
    """在本地 127.0.0.1:5434 上创建唯一命名的隔离测试库与受限角色，仅清理本轮自建资源。"""
    suffix = uuid.uuid4().hex[:10]
    db_name = f"pilot_pytest_{suffix}"
    app_role = f"pilot_pytest_app_{suffix}"
    app_pass = "pilot_pytest_pw"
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
        schema_sql = (REPO_ROOT / "backend/sql/schema.sql").read_text(encoding="utf-8")
        pilot_sql = (REPO_ROOT / "backend/sql/pilot_schema.sql").read_text(encoding="utf-8")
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
                "public.training_sets, public.user_training_sets, "
                f"public.pilot_stock_source TO {app_role}",
                "GRANT USAGE, SELECT ON SEQUENCE "
                f"public.klines_id_seq, public.training_sets_id_seq TO {app_role}",
                f"GRANT SELECT ON TABLE public.pilot_meta TO {app_role}",
            ):
                await adm.execute(stmt)
        yield db_name, app_role, app_dsn, admin_dsn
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


def test_real_pilot_container_role_sentinel_and_fingerprint() -> None:
    _require_pilot_pg_reachable()

    async def _scenario() -> None:
        meta = await check_pilot_db(pilot_dsn=DEFAULT_PILOT_DSN)
        assert meta == PILOT_META_EXPECTED

        async with _open_pg(DEFAULT_PILOT_DSN) as app_conn:
            assert await assert_pilot_db(app_conn) == PILOT_META_EXPECTED
            await assert_pilot_role_restricted(app_conn)
            sha = await verify_business_catalog_fingerprint(app_conn)
            assert sha == CANONICAL_BUSINESS_CATALOG_SHA256

            for bad_sql in (
                "CREATE TABLE public.unauthorized_tbl (id int)",
                "CREATE TEMP TABLE unauthorized_tmp (id int)",
                "INSERT INTO public.pilot_meta (key, value) VALUES ('evil', '1')",
                "UPDATE public.pilot_meta SET value = 'prod' WHERE key = 'role'",
                "DELETE FROM public.pilot_meta WHERE key = 'role'",
                "TRUNCATE public.pilot_meta",
                "TRUNCATE public.stocks",
                "TRUNCATE public.user_training_sets",
            ):
                tx = app_conn.transaction()
                await tx.start()
                try:
                    with pytest.raises(asyncpg.InsufficientPrivilegeError):
                        await app_conn.execute(bad_sql)
                finally:
                    await tx.rollback()

        with pytest.raises(PilotDbBoundaryError) as err_overpriv:
            await check_pilot_db(pilot_dsn=DEFAULT_PILOT_ADMIN_DSN)
        assert err_overpriv.value.code == "pilot_role_overprivileged"

    asyncio.run(_scenario())


def test_real_pilot_container_rejects_missing_or_tampered_sentinel() -> None:
    _require_pilot_pg_reachable()

    async def _scenario() -> None:
        suffix = uuid.uuid4().hex[:10]
        probe_db = f"pilot_probe_{suffix}"
        other_role = f"pilot_other_{suffix}"
        created_db = False
        created_role = False
        try:
            async with _open_pg(DEFAULT_POSTGRES_ADMIN_DSN) as sys_conn:
                with pytest.raises(PilotDbBoundaryError) as err_sys:
                    await assert_pilot_db(sys_conn)
                assert err_sys.value.code == "pilot_meta_missing"

                await sys_conn.execute(f"CREATE DATABASE {probe_db}")
                created_db = True
                await sys_conn.execute(f"CREATE ROLE {other_role} LOGIN PASSWORD 'pw'")
                created_role = True

            probe_dsn = _db_dsn(probe_db)
            async with _open_pg(probe_dsn) as probe_conn:
                with pytest.raises(PilotDbBoundaryError) as err_empty_reset:
                    await reset_pilot_db_conn(probe_conn)
                assert err_empty_reset.value.code == "pilot_meta_missing"

                await probe_conn.execute(
                    "CREATE VIEW public.pilot_meta AS "
                    "SELECT 'role'::text AS key, 'pilot'::text AS value"
                )
                with pytest.raises(PilotDbBoundaryError) as err_view:
                    await reset_pilot_db_conn(probe_conn)
                assert err_view.value.code == "pilot_meta_missing"

                await probe_conn.execute("DROP VIEW public.pilot_meta")
                await probe_conn.execute(
                    "CREATE TABLE public.pilot_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)"
                )
                await probe_conn.execute("REVOKE ALL ON TABLE public.pilot_meta FROM PUBLIC")
                await probe_conn.execute(
                    "INSERT INTO public.pilot_meta (key, value) VALUES ('role', 'prod')"
                )
                with pytest.raises(PilotDbBoundaryError) as err_bad_val:
                    await reset_pilot_db_conn(probe_conn)
                assert err_bad_val.value.code == "pilot_sentinel_invalid"

                await probe_conn.execute(
                    "UPDATE public.pilot_meta SET value = 'pilot' WHERE key = 'role'"
                )
                await probe_conn.execute(
                    "INSERT INTO public.pilot_meta (key, value) VALUES ('tool', 'qmt_pilot_db')"
                )
                await probe_conn.execute(
                    f"ALTER TABLE public.pilot_meta OWNER TO {other_role}"
                )
                with pytest.raises(PilotDbBoundaryError) as err_owner:
                    await reset_pilot_db_conn(probe_conn)
                assert err_owner.value.code == "pilot_sentinel_untrusted"
        finally:
            if created_db or created_role:
                async with _open_pg(DEFAULT_POSTGRES_ADMIN_DSN) as sys_conn:
                    if created_db:
                        await sys_conn.execute(
                            "SELECT pg_terminate_backend(pid) "
                            "FROM pg_stat_activity WHERE datname = $1",
                            probe_db,
                        )
                        await sys_conn.execute(f"DROP DATABASE IF EXISTS {probe_db}")
                    if created_role:
                        await sys_conn.execute(f"DROP ROLE IF EXISTS {other_role}")

    asyncio.run(_scenario())


async def _seed_pilot_rows(app_conn: asyncpg.Connection) -> None:
    await app_conn.execute(
        "INSERT INTO public.stocks (code, name) VALUES ('000001.SZ', '平安银行')"
    )
    await app_conn.execute(
        "INSERT INTO public.klines "
        "(stock_code, period, datetime, open, high, low, close, volume) "
        "VALUES ('000001.SZ', '1m', 1756656000, 10.0, 11.0, 9.5, 10.5, 1000)"
    )
    await app_conn.execute(
        "INSERT INTO public.stock_coverage "
        "(stock_code, dense_1m_start_date, dense_1m_end_date, dropped_1m_dates, dense_day_count) "
        "VALUES ('000001.SZ', '2025-09-01', '2025-09-01', '[]'::jsonb, 1)"
    )
    ts_id = await app_conn.fetchval(
        "INSERT INTO public.training_sets "
        "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
        "file_path, content_hash) "
        "VALUES ('000001.SZ', '平安银行', 1756656000, 1756659600, 3, "
        "'000001.SZ_1756656000.zip', 'deadbeef') RETURNING id"
    )
    await app_conn.execute(
        "INSERT INTO public.user_training_sets "
        "(user_id, training_set_id, status, lease_id, leased_at, lease_expires_at) "
        "VALUES ('anonymous_default', $1, 'reserved', "
        "'11111111-1111-4111-8111-111111111111'::uuid, NOW(), NOW() + interval '10 minutes')",
        ts_id,
    )
    await app_conn.execute(
        "INSERT INTO public.pilot_stock_source (stock_code, sha_1m, sha_daily) "
        "VALUES ('000001.SZ', 'aaa', 'bbb')"
    )


async def _assert_inheritance_and_drift_rejected(
    db_name: str, app_role: str, app_dsn: str, admin_dsn: str
) -> None:
    async with _open_pg(admin_dsn) as adm:
        await adm.execute("CREATE TABLE public.pilot_meta_child () INHERITS (public.pilot_meta)")
        try:
            with pytest.raises(PilotDbBoundaryError) as err_meta_inh:
                await reset_pilot_db_conn(adm)
            assert err_meta_inh.value.code == "pilot_sentinel_untrusted"
        finally:
            await adm.execute("DROP TABLE public.pilot_meta_child")

        await adm.execute("CREATE TABLE public.stocks_child () INHERITS (public.stocks)")
        try:
            with pytest.raises(PilotDbBoundaryError) as err_tbl_inh:
                await reset_pilot_db_conn(adm)
            assert err_tbl_inh.value.code == "pilot_schema_incomplete"
        finally:
            await adm.execute("DROP TABLE public.stocks_child")

        await adm.execute(f"GRANT UPDATE (value) ON public.pilot_meta TO {app_role}")
    with pytest.raises(PilotDbBoundaryError) as err_col_drift:
        await check_pilot_db(pilot_dsn=app_dsn)
    assert err_col_drift.value.code == "pilot_sentinel_untrusted"
    async with _open_pg(app_dsn) as app_conn:
        with pytest.raises(PilotDbBoundaryError) as err_role_col:
            await assert_pilot_role_restricted(app_conn)
        assert err_role_col.value.code == "pilot_role_overprivileged"

    async with _open_pg(admin_dsn) as adm:
        await adm.execute(f"REVOKE UPDATE (value) ON public.pilot_meta FROM {app_role}")
    for schema_name in ("drift_extra", "pgxtempydata"):
        async with _open_pg(admin_dsn) as adm:
            await adm.execute(f"CREATE SCHEMA {schema_name}")
            await adm.execute(f"GRANT CREATE ON SCHEMA {schema_name} TO {app_role}")
        with pytest.raises(PilotDbBoundaryError) as err_schema_create:
            await check_pilot_db(pilot_dsn=app_dsn)
        assert err_schema_create.value.code == "pilot_role_overprivileged"
        async with _open_pg(admin_dsn) as adm:
            await adm.execute(f"REVOKE CREATE ON SCHEMA {schema_name} FROM {app_role}")
            await adm.execute(f"DROP SCHEMA {schema_name}")

    async with _open_pg(admin_dsn) as adm:
        await adm.execute(f"GRANT CREATE ON DATABASE {db_name} TO {app_role}")
    with pytest.raises(PilotDbBoundaryError) as err_db_create:
        await check_pilot_db(pilot_dsn=app_dsn)
    assert err_db_create.value.code == "pilot_role_overprivileged"


def test_real_pilot_container_dml_lock_drift_and_admin_reset() -> None:
    _require_pilot_pg_reachable()

    async def _scenario() -> None:
        async with _disposable_pilot_db() as (db_name, app_role, app_dsn, admin_dsn):
            assert await check_pilot_db(pilot_dsn=app_dsn) == PILOT_META_EXPECTED
            async with _open_pg(app_dsn) as app_conn:
                with pytest.raises(asyncpg.InsufficientPrivilegeError):
                    await reset_pilot_db_conn(app_conn)
                await _seed_pilot_rows(app_conn)
                assert await app_conn.fetchval("SELECT count(*) FROM public.klines") == 1

            async with (
                _open_pg(admin_dsn) as lock_holder,
                pilot_session_lock(lock_holder),
            ):
                with pytest.raises(PilotDbBoundaryError) as err_busy:
                    await reset_pilot_db(pilot_admin_dsn=admin_dsn)
                assert err_busy.value.code == "pilot_lock_busy"

            await reset_pilot_db(pilot_admin_dsn=admin_dsn)
            async with _open_pg(app_dsn) as app_conn:
                for tbl in (
                    "stocks",
                    "klines",
                    "stock_coverage",
                    "user_training_sets",
                    "training_sets",
                    "pilot_stock_source",
                ):
                    assert await app_conn.fetchval(f"SELECT count(*) FROM public.{tbl}") == 0
                rows = await app_conn.fetch("SELECT key, value FROM public.pilot_meta")
                assert {r["key"]: r["value"] for r in rows} == PILOT_META_EXPECTED
                await _seed_pilot_rows(app_conn)
                assert await app_conn.fetchval("SELECT id FROM public.klines") == 1
                assert await app_conn.fetchval("SELECT id FROM public.training_sets") == 1
                assert await app_conn.fetchval("SELECT count(*) FROM public.user_training_sets") == 1

            await _assert_inheritance_and_drift_rejected(db_name, app_role, app_dsn, admin_dsn)

    asyncio.run(_scenario())


def test_real_pilot_container_5table_fingerprint_tamper_mutations() -> None:
    _require_pilot_pg_reachable()

    tamper_ddls = (
        ("alter_column_type", "ALTER TABLE public.user_training_sets ALTER COLUMN status TYPE VARCHAR(32)"),
        ("drop_check", "ALTER TABLE public.user_training_sets DROP CONSTRAINT ck_user_training_sets_state_invariant"),
        ("drop_pk", "ALTER TABLE public.user_training_sets DROP CONSTRAINT user_training_sets_pkey"),
        ("drop_index", "DROP INDEX public.idx_user_training_sets_lease_expire"),
    )

    async def _scenario() -> None:
        for label, ddl in tamper_ddls:
            async with _disposable_pilot_db() as (_db_name, _app_role, app_dsn, admin_dsn):
                async with _open_pg(app_dsn) as app_conn:
                    assert await verify_business_catalog_fingerprint(app_conn) == CANONICAL_BUSINESS_CATALOG_SHA256

                async with _open_pg(admin_dsn) as adm:
                    await adm.execute(ddl)

                async with _open_pg(app_dsn) as app_conn:
                    with pytest.raises(PilotDbBoundaryError, match="指纹漂移") as err_fp:
                        await verify_business_catalog_fingerprint(app_conn)
                    assert err_fp.value.code == "business_catalog_drift", label

                with pytest.raises(PilotDbBoundaryError) as err_chk:
                    await check_pilot_db(pilot_dsn=app_dsn)
                assert err_chk.value.code == "business_catalog_drift", label

    asyncio.run(_scenario())


async def _seed_catalog_batch(conn: asyncpg.Connection, count: int) -> list[int]:
    ids: list[int] = []
    for i in range(1, count + 1):
        ts_id = await conn.fetchval(
            "INSERT INTO public.training_sets "
            "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
            "file_path, content_hash) "
            "VALUES ('000001.SZ', '平安银行', $1, $2, 3, $3, $4) RETURNING id",
            1756656000 + i * 3600,
            1756659600 + i * 3600,
            f"000001.SZ_{i}.zip",
            f"{i:08x}",
        )
        ids.append(ts_id)
    return ids


def test_real_pg_multi_tenant_lease_isolation_and_count_unsent() -> None:
    _require_pilot_pg_reachable()
    from datetime import datetime, timedelta, timezone

    from app.lease_logic import DEFAULT_TENANT_ID, ConfirmOutcome, DownloadOutcome
    from app.lease_repo import AsyncpgLeaseRepository

    now = datetime(2026, 6, 1, 12, 0, 0, tzinfo=timezone.utc)
    future = now + timedelta(minutes=10)
    past = now - timedelta(minutes=5)
    lease_a1 = uuid.UUID("aaaaaaaa-1111-4111-8111-111111111111")
    lease_b1 = uuid.UUID("bbbbbbbb-1111-4111-8111-111111111111")
    lease_a2 = uuid.UUID("aaaaaaaa-2222-4222-8222-222222222222")

    async def _scenario() -> None:
        async with _disposable_pilot_db() as (_db_name, _app_role, app_dsn, _admin_dsn):
            async with _open_pg(app_dsn) as seed_conn:
                ids = await _seed_catalog_batch(seed_conn, 5)

            pool = await asyncpg.create_pool(app_dsn, min_size=2, max_size=4)
            try:
                repo = AsyncpgLeaseRepository(pool)

                # Case 1: 0 租户 -> remaining = 5
                assert await repo.count_unsent(now) == 5
                assert await repo.count_unsent(now, include_default_tenant=True) == 5

                # 两租户独立抽同一题
                res_a = await repo.reserve_meta(2, lease_a1, future, now, user_id="user_a")
                res_b = await repo.reserve_meta(1, lease_b1, future, now, user_id="user_b")
                assert [r["id"] for r in res_a] == ids[:2]
                assert [r["id"] for r in res_b] == ids[:1]
                assert await repo.count_unsent(now) == 3  # 5 - max(2, 1)

                # 跨租户越权校验
                assert (
                    await repo.confirm(ids[0], lease_a1, now, user_id="user_b")
                    is ConfirmOutcome.LEASE_INVALID
                )
                assert (
                    (await repo.authorize_download(ids[0], lease_id=lease_a1, user_id="user_b", now=now)).outcome
                    is DownloadOutcome.LEASE_INVALID
                )

                # 同租户下载/确认/post-sent 阻止下载/过期幂等
                dl_ok = await repo.authorize_download(ids[0], lease_id=lease_a1, user_id="user_a", now=now)
                assert dl_ok.outcome is DownloadOutcome.AUTHORIZED
                assert dl_ok.content_hash == "00000001"
                assert await repo.confirm(ids[0], lease_a1, now, user_id="user_a") is ConfirmOutcome.COMMIT_SENT
                assert (
                    (await repo.authorize_download(ids[0], lease_id=lease_a1, user_id="user_a", now=now)).outcome
                    is DownloadOutcome.LEASE_INVALID
                )
                assert (
                    await repo.confirm(ids[0], lease_a1, now + timedelta(hours=1), user_id="user_a")
                    is ConfirmOutcome.IDEMPOTENT_OK
                )

                # DEFAULT_TENANT_ID leaseless compat 放行未完成行，拒绝 JWT 用户无 lease 下载
                assert (
                    (
                        await repo.authorize_download(
                            ids[0], lease_id=None, user_id=DEFAULT_TENANT_ID, allow_leaseless=True, now=now
                        )
                    ).outcome
                    is DownloadOutcome.AUTHORIZED
                )
                assert (
                    (
                        await repo.authorize_download(
                            ids[0], lease_id=None, user_id="user_a", allow_leaseless=True, now=now
                        )
                    ).outcome
                    is DownloadOutcome.LEASE_INVALID
                )

                # user_a 抽空全部 5 套 → remaining = 0
                res_a2 = await repo.reserve_meta(5, lease_a2, future, now, user_id="user_a")
                assert [r["id"] for r in res_a2] == ids[2:]
                assert await repo.count_unsent(now) == 0

                # 过期回收跨租户释放并恢复 remaining
                async with pool.acquire() as conn:
                    await conn.execute(
                        "INSERT INTO public.user_training_sets "
                        "(user_id, training_set_id, status, lease_id, leased_at, lease_expires_at) "
                        "VALUES ('user_expired', $1, 'reserved', $2, $3, $4)",
                        ids[0],
                        uuid.uuid4(),
                        past - timedelta(minutes=10),
                        past,
                    )
                rolled = await repo.rollback_expired(now)
                assert rolled == [ids[0]]
                # user_a 的 1 个 sent + 4 个 reserved(future) 仍有效 → remaining 仍 0；
                # 若推进时间到 future + 1s，user_a 的 4 个 reserved 也被回收 → remaining = 4
                rolled_later = await repo.rollback_expired(future + timedelta(seconds=1))
                assert sorted(rolled_later) == sorted(ids[1:] + [ids[0]])
                assert await repo.count_unsent(future + timedelta(seconds=1)) == 4
            finally:
                await pool.close()

    asyncio.run(_scenario())


def test_real_pg_concurrent_same_user_reserve_meta_serialized() -> None:
    _require_pilot_pg_reachable()
    from datetime import datetime, timedelta, timezone

    from app.lease_repo import AsyncpgLeaseRepository

    now = datetime(2026, 6, 1, 13, 0, 0, tzinfo=timezone.utc)
    future = now + timedelta(minutes=10)

    async def _scenario() -> None:
        async with _disposable_pilot_db() as (_db_name, _app_role, app_dsn, _admin_dsn):
            async with _open_pg(app_dsn) as seed_conn:
                ids = await _seed_catalog_batch(seed_conn, 4)

            pool = await asyncpg.create_pool(app_dsn, min_size=4, max_size=8)
            try:
                repo = AsyncpgLeaseRepository(pool)

                # 1) 显式证明 pg_advisory_xact_lock 阻塞同用户并发而不阻塞其他用户
                async with pool.acquire() as holder_conn:
                    tx = holder_conn.transaction()
                    await tx.start()
                    await holder_conn.execute(
                        "SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))",
                        "user_lock_test",
                    )
                    waiter = asyncio.create_task(
                        repo.reserve_meta(2, uuid.uuid4(), future, now, user_id="user_lock_test")
                    )
                    await asyncio.sleep(0.15)
                    assert not waiter.done(), "同用户 reserve_meta 必须阻塞等待 pg_advisory_xact_lock"

                    # 另一用户不受阻塞
                    other_res = await repo.reserve_meta(2, uuid.uuid4(), future, now, user_id="user_independent")
                    assert [r["id"] for r in other_res] == ids[:2]

                    # 持锁方先占用前 2 题再提交 → 等待方解封后只能拿到后 2 题，零重叠、零超发
                    await holder_conn.execute(
                        "INSERT INTO public.user_training_sets "
                        "(user_id, training_set_id, status, lease_id, leased_at, lease_expires_at) "
                        "VALUES ('user_lock_test', $1, 'reserved', $3, $4, $5), "
                        "       ('user_lock_test', $2, 'reserved', $3, $4, $5)",
                        ids[0],
                        ids[1],
                        uuid.uuid4(),
                        now,
                        future,
                    )
                    await tx.commit()

                    waited_res = await waiter
                    assert [r["id"] for r in waited_res] == ids[2:]

                # 2) 高并发 gather 同用户抢 4 题（4×count=2=8 > 4）：不重复、不超发
                batches = await asyncio.gather(
                    *(
                        repo.reserve_meta(2, uuid.uuid4(), future, now, user_id="user_storm")
                        for _ in range(4)
                    )
                )
                issued_ids = [item["id"] for batch in batches for item in batch]
                assert len(issued_ids) == 4
                assert sorted(issued_ids) == sorted(ids)
                assert sorted(len(b) for b in batches) == [0, 0, 2, 2]
            finally:
                await pool.close()

    asyncio.run(_scenario())


def test_real_pg_concurrent_expiry_overwrite_vs_rollback_and_sent_preservation() -> None:
    _require_pilot_pg_reachable()
    from datetime import datetime, timedelta, timezone

    from app.lease_repo import AsyncpgLeaseRepository

    now = datetime(2026, 6, 1, 14, 0, 0, tzinfo=timezone.utc)
    past = now - timedelta(minutes=5)
    future = now + timedelta(minutes=10)

    async def _scenario() -> None:
        async with _disposable_pilot_db() as (_db_name, _app_role, app_dsn, _admin_dsn):
            async with _open_pg(app_dsn) as seed_conn:
                ids = await _seed_catalog_batch(seed_conn, 2)

            pool = await asyncpg.create_pool(app_dsn, min_size=4, max_size=6)
            try:
                repo = AsyncpgLeaseRepository(pool)
                old_lease_1 = uuid.UUID("11111111-1111-4111-8111-111111111111")
                new_lease_1 = uuid.UUID("22222222-2222-4222-8222-222222222222")
                old_lease_2 = uuid.UUID("33333333-3333-4333-8333-333333333333")
                new_lease_2 = uuid.UUID("44444444-4444-4444-8444-444444444444")

                async with pool.acquire() as conn:
                    await conn.execute(
                        "INSERT INTO public.user_training_sets "
                        "(user_id, training_set_id, status, lease_id, leased_at, lease_expires_at) "
                        "VALUES ('user_a', $1, 'reserved', $3, $4, $5), "
                        "       ('user_b', $2, 'reserved', $6, $4, $7)",
                        ids[0],
                        ids[1],
                        old_lease_1,
                        past - timedelta(minutes=10),
                        past,  # id[0] 已过期
                        old_lease_2,
                        now,   # id[1] 处于 == now 边界：confirm 有效，meta 也视作可重选
                    )

                # Case A: rollback_expired 删除锁行 vs reserve_meta 插入竞争（不丢失新租约）
                async with pool.acquire() as rb_conn:
                    rb_tx = rb_conn.transaction()
                    await rb_tx.start()
                    deleted = await rb_conn.fetch(
                        "DELETE FROM public.user_training_sets "
                        "WHERE status = 'reserved' AND lease_expires_at < $1 RETURNING training_set_id",
                        now,
                    )
                    assert [r["training_set_id"] for r in deleted] == [ids[0]]

                    reserve_task = asyncio.create_task(
                        repo.reserve_meta(1, new_lease_1, future, now, user_id="user_a")
                    )
                    await asyncio.sleep(0.15)
                    assert not reserve_task.done(), "reserve_meta 必须等待并发 DELETE 行锁释放"
                    await rb_tx.commit()

                    reserved_a = await reserve_task
                    assert [r["id"] for r in reserved_a] == [ids[0]]

                async with pool.acquire() as check_conn:
                    row_a = await check_conn.fetchrow(
                        "SELECT status, lease_id, lease_expires_at FROM public.user_training_sets "
                        "WHERE user_id = 'user_a' AND training_set_id = $1",
                        ids[0],
                    )
                    assert row_a["status"] == "reserved" and row_a["lease_id"] == new_lease_1

                # Case B: confirm(FOR UPDATE -> sent) 与并发 reserve_meta 过期覆写竞争，必须保住 sent
                async with pool.acquire() as cf_conn:
                    cf_tx = cf_conn.transaction()
                    await cf_tx.start()
                    locked_row = await cf_conn.fetchrow(
                        "SELECT status, lease_id, lease_expires_at FROM public.user_training_sets "
                        "WHERE user_id = 'user_b' AND training_set_id = $1 FOR UPDATE",
                        ids[1],
                    )
                    assert locked_row["status"] == "reserved"

                    # 锁定状态下 reserve_meta 尝试覆写 ids[1] 会等待行锁，先让 ids[0] 标记 sent 避免干扰
                    await cf_conn.execute(
                        "INSERT INTO public.user_training_sets "
                        "(user_id, training_set_id, status, lease_id, leased_at, lease_expires_at) "
                        "VALUES ('user_b', $1, 'sent', $2, $3, $4)",
                        ids[0],
                        old_lease_2,
                        now,
                        future,
                    )
                    overwrite_task = asyncio.create_task(
                        repo.reserve_meta(1, new_lease_2, future, now, user_id="user_b")
                    )
                    await asyncio.sleep(0.15)
                    assert not overwrite_task.done(), "reserve_meta ON CONFLICT 必须等待 FOR UPDATE 行锁"

                    await cf_conn.execute(
                        "UPDATE public.user_training_sets SET status = 'sent', updated_at = $3 "
                        "WHERE user_id = 'user_b' AND training_set_id = $1 AND lease_id = $2",
                        ids[1],
                        old_lease_2,
                        now,
                    )
                    await cf_tx.commit()

                    overwrite_res = await overwrite_task
                    assert overwrite_res == []

                # 再跑一次未来的 rollback_expired，sent 绝对不能被删
                await repo.rollback_expired(future + timedelta(hours=1))
                async with pool.acquire() as check_conn:
                    row_b = await check_conn.fetchrow(
                        "SELECT status, lease_id FROM public.user_training_sets "
                        "WHERE user_id = 'user_b' AND training_set_id = $1",
                        ids[1],
                    )
                    assert row_b["status"] == "sent" and row_b["lease_id"] == old_lease_2
            finally:
                await pool.close()

    asyncio.run(_scenario())


def test_real_pg_routes_custom_default_tenant_cutover_nas_legacy_01(tmp_path: Path) -> None:
    """真 PG + FastAPI routes 自定义 DEFAULT_TENANT_ID='nas_legacy_01' 平滑切换演练。"""
    _require_pilot_pg_reachable()
    import io
    import time
    import zipfile
    from datetime import datetime, timedelta, timezone

    import httpx
    import jwt

    import app.routes as routes
    from app.config import AppSettings
    from app.lease_repo import AsyncpgLeaseRepository
    from app.main import app

    custom_tenant = "nas_legacy_01"
    jwt_secret = "pilot-custom-tenant-cutover-secret-32bytes"
    rollback_0007_sql = (
        REPO_ROOT / "backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql"
    ).read_text(encoding="utf-8")
    forward_0007_sql = (
        REPO_ROOT / "backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql"
    ).read_text(encoding="utf-8")

    zip_dir = tmp_path / "training-sets"
    zip_dir.mkdir()
    payloads: dict[str, bytes] = {}
    for fname in ("600519.SH_1.zip", "600519.SH_2.zip", "600519.SH_3.zip"):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("kline.db", f"payload-{fname}".encode("utf-8"))
        raw = buf.getvalue()
        (zip_dir / fname).write_bytes(raw)
        payloads[fname] = raw

    now = datetime.now(timezone.utc)
    past = now - timedelta(minutes=2)
    future = now + timedelta(minutes=10)
    sent_lease = uuid.UUID("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
    reserved_lease = uuid.UUID("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")

    async def _scenario() -> None:
        async with _disposable_pilot_db() as (_db_name, app_role, app_dsn, admin_dsn):
            async with _open_pg(admin_dsn) as adm:
                # 1. 回退至 pre-0007 态，写入历史 sent / reserved / unsent 三类目录行
                await adm.execute(rollback_0007_sql)
                id_sent = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('600519.SH', '贵州茅台', 1756656000, 1756659600, 3, "
                    "'600519.SH_1.zip', '11111111', 'sent', $1, $2, $3) RETURNING id",
                    sent_lease,
                    future,
                    past,
                )
                id_reserved = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('600519.SH', '贵州茅台', 1756659600, 1756663200, 3, "
                    "'600519.SH_2.zip', '22222222', 'reserved', $1, $2, $3) RETURNING id",
                    reserved_lease,
                    future,
                    past,
                )
                id_unsent = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('600519.SH', '贵州茅台', 1756663200, 1756666800, 3, "
                    "'600519.SH_3.zip', '33333333', 'unsent', NULL, NULL, NULL) RETURNING id",
                )

                # 2. 按相同 kline.legacy_tenant='nas_legacy_01' 执行真实 0007/forward.sql 并授权 app_role
                async with adm.transaction():
                    await adm.execute(
                        "SELECT set_config('kline.legacy_tenant', $1, true)", custom_tenant
                    )
                    await adm.execute(forward_0007_sql)
                await adm.execute(
                    f"GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_training_sets TO {app_role}"
                )

            pool = await asyncpg.create_pool(app_dsn, min_size=2, max_size=4)
            repo = AsyncpgLeaseRepository(pool)
            settings = AppSettings(
                auth_mode="legacy_compat",
                legacy_compat_acknowledged=True,
                allow_legacy_get_meta=True,
                allow_legacy_leaseless_download=True,
                default_tenant_id=custom_tenant,
                auth_jwt_secret=jwt_secret,
                storage_backend="local",
                training_sets_dir=str(zip_dir),
                rate_limit_enabled=False,
            )

            app.dependency_overrides[routes.get_repository] = lambda: repo
            app.dependency_overrides[routes.get_settings] = lambda: settings
            app.dependency_overrides[routes.get_training_sets_dir] = lambda: str(zip_dir)
            app.dependency_overrides[routes.get_rate_limiter] = lambda: None
            try:
                transport = httpx.ASGITransport(app=app)
                async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                    # A. 兼容匿名抽题仅选中历史 unsent 行，不重复发历史 sent / reserved
                    meta_resp = await client.post("/training-sets/meta", params={"count": 5})
                    assert meta_resp.status_code == 200, meta_resp.text
                    meta_body = meta_resp.json()
                    assert [s["id"] for s in meta_body["sets"]] == [id_unsent]
                    new_lease = meta_body["lease_id"]

                    # B. 历史 sent 行无 lease_id 兼容下载仍成功，新 lease_id 对已 sent 仍 409
                    dl_hist_sent = await client.get(f"/training-set/{id_sent}/download")
                    assert dl_hist_sent.status_code == 200
                    assert dl_hist_sent.content == payloads["600519.SH_1.zip"]

                    # C. 历史 reserved 行持原 lease_id 可下载并确认转 sent
                    dl_hist_res = await client.get(
                        f"/training-set/{id_reserved}/download",
                        params={"lease_id": str(reserved_lease)},
                    )
                    assert dl_hist_res.status_code == 200
                    assert dl_hist_res.content == payloads["600519.SH_2.zip"]
                    cf_hist_res = await client.post(
                        f"/training-set/{id_reserved}/confirm",
                        params={"lease_id": str(reserved_lease)},
                    )
                    assert cf_hist_res.status_code == 200 and cf_hist_res.json() == {"ok": True}

                    # D. 新抽到的历史 unsent 行归属 nas_legacy_01，下载+确认均成功
                    dl_new = await client.get(
                        f"/training-set/{id_unsent}/download",
                        params={"lease_id": new_lease},
                    )
                    assert dl_new.status_code == 200
                    assert dl_new.content == payloads["600519.SH_3.zip"]
                    cf_new = await client.post(
                        f"/training-set/{id_unsent}/confirm",
                        params={"lease_id": new_lease},
                    )
                    assert cf_new.status_code == 200 and cf_new.json() == {"ok": True}

                    # E. 再次兼容抽题返回空，且数据库零 anonymous_default 幽灵行
                    meta_empty = await client.get("/training-sets/meta", params={"count": 5})
                    assert meta_empty.status_code == 200
                    assert meta_empty.json()["sets"] == []

                    # F. 认证 JWT 用户仍独立拥有全部 3 套，且禁止冒用保留名 nas_legacy_01
                    reserved_sub_tok = jwt.encode(
                        {"sub": custom_tenant, "exp": int(time.time()) + 300},
                        jwt_secret,
                        algorithm="HS256",
                    )
                    rej_resp = await client.post(
                        "/training-sets/meta",
                        params={"count": 1},
                        headers={"Authorization": f"Bearer {reserved_sub_tok}"},
                    )
                    assert rej_resp.status_code == 401

                    jwt_tok = jwt.encode(
                        {"sub": "cloud_user_01", "exp": int(time.time()) + 300},
                        jwt_secret,
                        algorithm="HS256",
                    )
                    jwt_meta = await client.post(
                        "/training-sets/meta",
                        params={"count": 5},
                        headers={"Authorization": f"Bearer {jwt_tok}"},
                    )
                    assert jwt_meta.status_code == 200
                    assert sorted(s["id"] for s in jwt_meta.json()["sets"]) == sorted(
                        [id_sent, id_reserved, id_unsent]
                    )

                async with pool.acquire() as chk:
                    rows = await chk.fetch(
                        "SELECT user_id, training_set_id, status FROM public.user_training_sets"
                    )
                    by_user = {}
                    for r in rows:
                        by_user.setdefault(r["user_id"], {})[r["training_set_id"]] = r["status"]
                    assert "anonymous_default" not in by_user
                    assert by_user[custom_tenant] == {
                        id_sent: "sent",
                        id_reserved: "sent",
                        id_unsent: "sent",
                    }
                    assert len(by_user["cloud_user_01"]) == 3
            finally:
                app.dependency_overrides.clear()
                await pool.close()

    asyncio.run(_scenario())


def _run_pilot_psql(
    db_name: str,
    *,
    sql_file: Path | None = None,
    sql_cmd: str | None = None,
    legacy_tenant: str | None = None,
    tuples_only: bool = False,
):
    import os
    import shutil
    import subprocess

    docker_bin = shutil.which("docker")
    assert docker_bin, "需要 docker CLI 执行 pilot-db psql"
    compose_file = REPO_ROOT / "backend" / "docker-compose.pilot.yml"
    pgoptions = "-c search_path=public"
    if legacy_tenant is not None:
        pgoptions += f" -c kline.legacy_tenant={legacy_tenant}"

    cmd = [
        docker_bin,
        "compose",
        "-f",
        str(compose_file),
        "exec",
        "-T",
        "-e",
        "PGPASSWORD=pilot_local_admin",
        "-e",
        f"PGOPTIONS={pgoptions}",
        "pilot-db",
        "psql",
        "-U",
        "kline_pilot_admin",
        "-d",
        db_name,
        "-v",
        "ON_ERROR_STOP=1",
    ]
    if tuples_only:
        cmd.extend(["-AtF", "|"])
    stdin_text: str | None = None
    if sql_file is not None:
        cmd.extend(["-f", "-"])
        stdin_text = sql_file.read_text(encoding="utf-8")
    elif sql_cmd is not None:
        cmd.extend(["-c", sql_cmd])
    else:
        raise ValueError("sql_file or sql_cmd required")

    env = dict(os.environ)
    env.pop("PGOPTIONS", None)
    return subprocess.run(cmd, input=stdin_text, capture_output=True, text=True, env=env)


def _extract_runbook_p12_and_p14_sql() -> tuple[str, str]:
    import re
    import shlex

    text = (REPO_ROOT / "docs/runbooks/2026-08-24-qmt-nas-deployment.md").read_text(
        encoding="utf-8"
    )
    p12_m = re.search(r"## P12 ·[\s\S]*?(?=\n## P12b )", text)
    p14_m = re.search(r"## P14 ·[\s\S]*?(?=\n## P15 )", text)
    assert p12_m and p14_m

    def _extract_psql_c(sec_text: str) -> str:
        for block in re.findall(r"```\n(.*?)\n```", sec_text, re.DOTALL):
            if "psql" not in block or "public.user_training_sets" not in block:
                continue
            tokens = shlex.split(block)
            for tok in tokens:
                if "psql" not in tok:
                    continue
                inner_tokens = shlex.split(tok)
                for idx, itok in enumerate(inner_tokens):
                    if itok == "-c" and idx + 1 < len(inner_tokens):
                        return inner_tokens[idx + 1]
        raise AssertionError("未能从 runbook 章节提取受控 psql -c SQL")

    return _extract_psql_c(p12_m.group(0)), _extract_psql_c(p14_m.group(0))


def _extract_runbook_p8_snapshot_sqls() -> tuple[str, str]:
    import re
    import shlex

    text = (REPO_ROOT / "docs/runbooks/2026-08-24-qmt-nas-deployment.md").read_text(
        encoding="utf-8"
    )
    p8_m = re.search(r"## P8 ·[\s\S]*?(?=\n## P9 ·)", text)
    assert p8_m
    p8_text = p8_m.group(0)

    def _extract_from_block(marker_a: str, marker_b: str) -> tuple[str, str]:
        for block in re.findall(r"```\n(.*?)\n```", p8_text, re.DOTALL):
            if marker_a not in block or marker_b not in block:
                continue
            ts_sql: str | None = None
            uts_sql: str | None = None
            for tok in shlex.split(block):
                if "psql" not in tok or "docker compose" not in tok:
                    continue
                inner_tokens = shlex.split(tok)
                for idx, itok in enumerate(inner_tokens):
                    if itok == "-c" and idx + 1 < len(inner_tokens):
                        sql = inner_tokens[idx + 1]
                        if "FROM public.training_sets" in sql:
                            ts_sql = sql
                        elif "FROM public.user_training_sets" in sql:
                            uts_sql = sql
            if ts_sql and uts_sql:
                return ts_sql, uts_sql
        raise AssertionError(f"未能从 P8 代码块提取 {marker_a}/{marker_b} 的受控双表快照 SQL")

    pre_sqls = _extract_from_block("SMOKE_BEFORE_3_OK", "SMOKE_UTS_BEFORE_OK")
    post_sqls = _extract_from_block("SMOKE_8COL_INVARIANT_OK", "SMOKE_UTS_INVARIANT_OK")
    assert pre_sqls == post_sqls, "P8 烟测前/后两张表的快照 SQL 必须严格一致"
    return pre_sqls


def _build_zip_with_crc32(entry_name: str, payload: bytes, target_crc_hex: str) -> bytes:
    import io
    import zipfile
    import zlib

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(entry_name, payload)
        zf.comment = b"\x00\x00\x00\x00"
    prefix = buf.getvalue()[:-4]
    target_crc = int(target_crc_hex, 16)

    tbl = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = (c >> 1) ^ 0xEDB88320 if (c & 1) else (c >> 1)
        tbl.append(c)
    inv_top = {tbl[i] >> 24: i for i in range(256)}

    cur = target_crc ^ 0xFFFFFFFF
    idxs: list[int] = []
    for _ in range(4):
        idx = inv_top[cur >> 24]
        idxs.append(idx)
        cur = ((cur ^ tbl[idx]) << 8) & 0xFFFFFFFF

    patch = bytearray()
    c = zlib.crc32(prefix) ^ 0xFFFFFFFF
    for idx in reversed(idxs):
        b = (c & 0xFF) ^ idx
        patch.append(b)
        c = (c >> 8) ^ tbl[idx]
    out = prefix + bytes(patch)
    assert f"{zlib.crc32(out) & 0xffffffff:08x}" == target_crc_hex
    return out


def test_real_pg_nas_0007_fresh_and_existing_volume_acceptance_paths(tmp_path: Path) -> None:
    """Live PG 演练 NAS 0007 两条验收路径（定制 DEFAULT_TENANT_ID='nas_legacy_01'）：
    1. 新卷路径：P9(GET meta + POST confirm) -> P10(清父子表) -> P11 -> P8 3行只读下载烟测(双表快照不变) -> P12(3,3) -> 抽确认3行 -> P14 G3(3 sent) & P12(3,0) -> P15 -> P12(3,3)
    2. 已有卷路径：0006 -> 0007/forward.sql -> P8 3行只读下载烟测(双表快照不变) -> P12 & P14 真实跟踪 user_training_sets（与冻结 training_sets.status 分叉）-> P15 -> P12(3,3)
    """
    _require_pilot_pg_reachable()
    import base64
    import hashlib
    import zlib
    from datetime import datetime, timedelta, timezone

    import httpx

    import app.routes as routes
    from app.config import AppSettings
    from app.lease_repo import AsyncpgLeaseRepository
    from app.main import app

    custom_tenant = "nas_legacy_01"
    p8_ts_sql, p8_uts_sql = _extract_runbook_p8_snapshot_sqls()
    p12_sql, p14_g3_sql = _extract_runbook_p12_and_p14_sql()
    p10_path = REPO_ROOT / "docs/runbooks/2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql"
    p11_path = REPO_ROOT / "docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql"
    p15_path = REPO_ROOT / "docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql"
    forward_0007_sql = (
        REPO_ROOT / "backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql"
    ).read_text(encoding="utf-8")
    rollback_0007_sql = (
        REPO_ROOT / "backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql"
    ).read_text(encoding="utf-8")

    zip_dir = tmp_path / "training-sets"
    zip_dir.mkdir()
    for fname, crc_hex in (
        ("000001.SZ_1756656000.zip", "d05c7a27"),
        ("600519.SH_1762099200.zip", "3ed63584"),
        ("000001.SZ_1762099200.zip", "3b487658"),
    ):
        (zip_dir / fname).write_bytes(
            _build_zip_with_crc32("kline.db", f"payload-{fname}".encode("utf-8"), crc_hex)
        )

    def _p8_snapshot(db_name: str, sql_cmd: str) -> str:
        res = _run_pilot_psql(db_name, sql_cmd=sql_cmd, tuples_only=True)
        assert res.returncode == 0, res.stderr
        return res.stdout

    async def _verify_p8_readonly_download_smoke(
        db_name: str, client: httpx.AsyncClient, *, expect_uts_nonempty: bool
    ) -> None:
        ts_before = _p8_snapshot(db_name, p8_ts_sql)
        uts_before = _p8_snapshot(db_name, p8_uts_sql)
        ts_lines = ts_before.splitlines()
        assert len(ts_lines) == 3, ts_before
        if expect_uts_nonempty:
            assert len(uts_before.splitlines()) >= 1
        else:
            assert uts_before == ""

        for line in ts_lines:
            parts = line.split("|")
            tid, want_crc = int(parts[0]), parts[3]
            dl = await client.get(f"/training-set/{tid}/download")
            assert dl.status_code == 200, f"P8 download failed id={tid}: {dl.text}"
            assert dl.headers.get("content-type", "").startswith("application/zip")
            got_crc = f"{zlib.crc32(dl.content) & 0xffffffff:08x}"
            assert got_crc == want_crc, f"CRC mismatch id={tid}: {got_crc} != {want_crc}"
            want_md5 = base64.b64encode(hashlib.md5(dl.content).digest()).decode("ascii")
            assert dl.headers.get("content-md5") == want_md5

        ts_after = _p8_snapshot(db_name, p8_ts_sql)
        uts_after = _p8_snapshot(db_name, p8_uts_sql)
        assert ts_after == ts_before
        assert uts_after == uts_before

    def _p12_counts(db_name: str) -> tuple[int, int]:
        res = _run_pilot_psql(
            db_name, sql_cmd=p12_sql, legacy_tenant=custom_tenant, tuples_only=True
        )
        assert res.returncode == 0, res.stderr
        parts = res.stdout.strip().split("|")
        assert len(parts) == 2, res.stdout
        return int(parts[0]), int(parts[1])

    def _p14_g3_rows(db_name: str) -> list[tuple[int, str, str]]:
        res = _run_pilot_psql(
            db_name, sql_cmd=p14_g3_sql, legacy_tenant=custom_tenant, tuples_only=True
        )
        assert res.returncode == 0, res.stderr
        out = []
        for line in res.stdout.strip().splitlines():
            tid, code, st = line.split("|")
            out.append((int(tid), code, st))
        return out

    async def _scenario() -> None:
        # ── Path 1: Fresh-volume path ──────────────────────────────────────────
        async with _disposable_pilot_db() as (db_name, _app_role, app_dsn, admin_dsn):
            async with _open_pg(admin_dsn) as adm:
                id_a = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash) "
                    "VALUES ('SMOKE-A', 'SMOKE-A', 0, 0, 1, 'none-a.zip', 'deadbeef') RETURNING id"
                )
                id_b = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash) "
                    "VALUES ('SMOKE-B', 'SMOKE-B', 0, 0, 1, 'none-b.zip', 'deadbeef') RETURNING id"
                )

            pool = await asyncpg.create_pool(app_dsn, min_size=2, max_size=4)
            repo = AsyncpgLeaseRepository(pool)
            settings = AppSettings(
                auth_mode="legacy_compat",
                legacy_compat_acknowledged=True,
                allow_legacy_get_meta=True,
                allow_legacy_leaseless_download=True,
                default_tenant_id=custom_tenant,
                storage_backend="local",
                training_sets_dir=str(zip_dir),
                rate_limit_enabled=False,
            )
            app.dependency_overrides[routes.get_repository] = lambda: repo
            app.dependency_overrides[routes.get_settings] = lambda: settings
            app.dependency_overrides[routes.get_training_sets_dir] = lambda: str(zip_dir)
            app.dependency_overrides[routes.get_rate_limiter] = lambda: None
            try:
                transport = httpx.ASGITransport(app=app)
                async with httpx.AsyncClient(
                    transport=transport, base_url="http://testserver"
                ) as client:
                    # P9: reserve SMOKE-A (stays reserved), reserve & confirm SMOKE-B (becomes sent)
                    r_a = await client.get("/training-sets/meta", params={"count": 1})
                    assert r_a.status_code == 200 and [s["id"] for s in r_a.json()["sets"]] == [id_a]

                    r_b = await client.get("/training-sets/meta", params={"count": 1})
                    assert r_b.status_code == 200 and [s["id"] for s in r_b.json()["sets"]] == [id_b]
                    lease_b = r_b.json()["lease_id"]

                    cf_b = await client.post(
                        f"/training-set/{id_b}/confirm", params={"lease_id": lease_b}
                    )
                    assert cf_b.status_code == 200 and cf_b.json() == {"ok": True}

                    async with pool.acquire() as chk:
                        uts_states = await chk.fetch(
                            "SELECT user_id, training_set_id, status FROM public.user_training_sets ORDER BY training_set_id"
                        )
                        assert [(r["user_id"], r["training_set_id"], r["status"]) for r in uts_states] == [
                            (custom_tenant, id_a, "reserved"),
                            (custom_tenant, id_b, "sent"),
                        ]

                    # Real P10 clears both public.user_training_sets and public.training_sets
                    p10_res = _run_pilot_psql(db_name, sql_file=p10_path)
                    assert p10_res.returncode == 0, p10_res.stderr
                    assert "P10 GATE PASS" in (p10_res.stdout + p10_res.stderr)
                    async with pool.acquire() as chk:
                        assert await chk.fetchval("SELECT count(*) FROM public.training_sets") == 0
                        assert await chk.fetchval("SELECT count(*) FROM public.user_training_sets") == 0

                    # Insert 3 canonical rows via P11 -> P8 3-row read-only smoke -> P12 reports (3, 3)
                    p11_res = _run_pilot_psql(db_name, sql_file=p11_path)
                    assert p11_res.returncode == 0, p11_res.stderr
                    assert "P11 GATE PASS" in (p11_res.stdout + p11_res.stderr)
                    await _verify_p8_readonly_download_smoke(
                        db_name, client, expect_uts_nonempty=False
                    )
                    assert _p12_counts(db_name) == (3, 3)

                    # API leases & confirms all 3
                    r_all = await client.get("/training-sets/meta", params={"count": 3})
                    assert r_all.status_code == 200 and len(r_all.json()["sets"]) == 3
                    lease_all = r_all.json()["lease_id"]
                    for item in r_all.json()["sets"]:
                        cf = await client.post(
                            f"/training-set/{item['id']}/confirm",
                            params={"lease_id": lease_all},
                        )
                        assert cf.status_code == 200 and cf.json() == {"ok": True}

                    # P14 G3 reports 3 'sent' rows & P12 reports (3, 0)
                    g3_sent = _p14_g3_rows(db_name)
                    assert len(g3_sent) == 3 and all(st == "sent" for _, _, st in g3_sent), g3_sent
                    assert _p12_counts(db_name) == (3, 0)

                    # Real P15 with kline.legacy_tenant='nas_legacy_01' resets cleanly -> P12 reports (3, 3)
                    p15_res = _run_pilot_psql(
                        db_name, sql_file=p15_path, legacy_tenant=custom_tenant
                    )
                    assert p15_res.returncode == 0, p15_res.stderr
                    assert "P15 GATE PASS" in (p15_res.stdout + p15_res.stderr)
                    assert _p12_counts(db_name) == (3, 3)
                    async with pool.acquire() as chk:
                        assert await chk.fetchval("SELECT count(*) FROM public.user_training_sets") == 0
            finally:
                app.dependency_overrides.clear()
                await pool.close()

        # ── Path 2: Existing-volume path (0006 -> 0007/forward.sql) ───────────
        now = datetime.now(timezone.utc)
        past = now - timedelta(minutes=2)
        future = now + timedelta(minutes=10)
        sent_lease = uuid.UUID("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        reserved_lease = uuid.UUID("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")

        async with _disposable_pilot_db() as (db_name, app_role, app_dsn, admin_dsn):
            async with _open_pg(admin_dsn) as adm:
                await adm.execute(rollback_0007_sql)
                await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2, "
                    "'000001.SZ_1756656000.zip', 'd05c7a27', 'sent', $1, $2, $3) RETURNING id",
                    sent_lease, future, past,
                )
                id_res = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('600519.SH', '600519.SH', 1762099200, 1782835199, 2, "
                    "'600519.SH_1762099200.zip', '3ed63584', 'reserved', $1, $2, $3) RETURNING id",
                    reserved_lease, future, past,
                )
                id_uns = await adm.fetchval(
                    "INSERT INTO public.training_sets "
                    "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
                    "file_path, content_hash, status, lease_id, lease_expires_at, reserved_at) "
                    "VALUES ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2, "
                    "'000001.SZ_1762099200.zip', '3b487658', 'unsent', NULL, NULL, NULL) RETURNING id",
                )

                async with adm.transaction():
                    await adm.execute(
                        "SELECT set_config('kline.legacy_tenant', $1, true)", custom_tenant
                    )
                    await adm.execute(forward_0007_sql)
                await adm.execute(
                    f"GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_training_sets TO {app_role}"
                )

            assert _p12_counts(db_name) == (3, 1)
            assert [st for _, _, st in _p14_g3_rows(db_name)] == ["sent", "reserved", "unsent"]

            pool = await asyncpg.create_pool(app_dsn, min_size=2, max_size=4)
            repo = AsyncpgLeaseRepository(pool)
            settings = AppSettings(
                auth_mode="legacy_compat",
                legacy_compat_acknowledged=True,
                allow_legacy_get_meta=True,
                allow_legacy_leaseless_download=True,
                default_tenant_id=custom_tenant,
                storage_backend="local",
                training_sets_dir=str(zip_dir),
                rate_limit_enabled=False,
            )
            app.dependency_overrides[routes.get_repository] = lambda: repo
            app.dependency_overrides[routes.get_settings] = lambda: settings
            app.dependency_overrides[routes.get_training_sets_dir] = lambda: str(zip_dir)
            app.dependency_overrides[routes.get_rate_limiter] = lambda: None
            try:
                transport = httpx.ASGITransport(app=app)
                async with httpx.AsyncClient(
                    transport=transport, base_url="http://testserver"
                ) as client:
                    # P8 3-row read-only smoke right after 0007/forward.sql: both tables unchanged
                    await _verify_p8_readonly_download_smoke(
                        db_name, client, expect_uts_nonempty=True
                    )

                    # Confirm row 2 (frozen training_sets.status stays 'reserved') & lease row 3 (frozen stays 'unsent')
                    cf_2 = await client.post(
                        f"/training-set/{id_res}/confirm",
                        params={"lease_id": str(reserved_lease)},
                    )
                    assert cf_2.status_code == 200 and cf_2.json() == {"ok": True}

                    r_3 = await client.get("/training-sets/meta", params={"count": 1})
                    assert r_3.status_code == 200 and [s["id"] for s in r_3.json()["sets"]] == [id_uns]
                    lease_3 = r_3.json()["lease_id"]

                    # P12 & P14 G3 track user_training_sets (3, 0) & [sent, sent, reserved], NOT frozen training_sets [sent, reserved, unsent]
                    assert _p12_counts(db_name) == (3, 0)
                    assert [st for _, _, st in _p14_g3_rows(db_name)] == ["sent", "sent", "reserved"]

                    # Confirm row 3 -> [sent, sent, sent] even though frozen training_sets still has [sent, reserved, unsent]
                    cf_3 = await client.post(
                        f"/training-set/{id_uns}/confirm",
                        params={"lease_id": lease_3},
                    )
                    assert cf_3.status_code == 200 and cf_3.json() == {"ok": True}
                    assert _p12_counts(db_name) == (3, 0)
                    assert [st for _, _, st in _p14_g3_rows(db_name)] == ["sent", "sent", "sent"]

                    # Wrong legacy_tenant (default anonymous_default) must fail closed on P15
                    p15_wrong = _run_pilot_psql(db_name, sql_file=p15_path)
                    assert p15_wrong.returncode != 0
                    assert "P15 GATE FAIL" in (p15_wrong.stdout + p15_wrong.stderr)
                    assert _p12_counts(db_name) == (3, 0)

                    # Real P15 with matching kline.legacy_tenant='nas_legacy_01' resets both tables cleanly
                    p15_ok = _run_pilot_psql(
                        db_name, sql_file=p15_path, legacy_tenant=custom_tenant
                    )
                    assert p15_ok.returncode == 0, p15_ok.stderr
                    assert "P15 GATE PASS" in (p15_ok.stdout + p15_ok.stderr)
                    assert _p12_counts(db_name) == (3, 3)
                    assert [st for _, _, st in _p14_g3_rows(db_name)] == ["unsent", "unsent", "unsent"]
            finally:
                app.dependency_overrides.clear()
                await pool.close()

    asyncio.run(_scenario())
