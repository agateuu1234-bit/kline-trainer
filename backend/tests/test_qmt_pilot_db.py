# backend/tests/test_qmt_pilot_db.py
"""隔离 Pilot PostgreSQL 15.12 容器、最小权限角色与重置边界测试。"""
from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
import hashlib
from pathlib import Path
import socket
import sys
import uuid

import asyncpg
import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import generate_training_sets  # noqa: E402
import qmt_pilot_db  # noqa: E402
from app import scheduler_main  # noqa: E402
from qmt_pilot_db import (  # noqa: E402
    CANONICAL_BUSINESS_CATALOG_SHA256,
    CONTRACT_VERSION,
    PILOT_META_EXPECTED,
    PILOT_SESSION_LOCK_KEY,
    PilotDbBoundaryError,
    assert_pilot_db,
    assert_pilot_role_restricted,
    check_pilot_db,
    main,
    pilot_session_lock,
    reset_pilot_db,
    reset_pilot_db_conn,
    resolve_pilot_admin_dsn,
    resolve_pilot_dsn,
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
        pytest.skip(f"Pilot PG 15.12 容器未在 127.0.0.1:5434 监听：{exc}")


@asynccontextmanager
async def _open_pg(dsn: str):
    conn = await asyncpg.connect(dsn)
    try:
        yield conn
    finally:
        await conn.close()


class _FakeTx:
    def __init__(self, conn: _FakeConn, *, readonly: bool) -> None:
        self._conn = conn
        self._readonly = readonly

    async def __aenter__(self) -> _FakeTx:
        self._conn.events.append(("tx_enter", self._readonly))
        return self

    async def __aexit__(self, exc_type, _exc, _tb) -> bool:
        self._conn.events.append(("tx_exit", exc_type is None))
        return False


@dataclass
class _FakeConn:
    relkind: str | None = "r"
    owner_is_db_owner: bool = True
    meta_has_non_owner_write_acl: bool = False
    meta_has_col_write_acl: bool = False
    public_can_create_schema: bool = False
    meta_has_inheritance: bool = False
    meta_rows: list[dict[str, str]] = field(
        default_factory=lambda: [
            {"key": "role", "value": "pilot"},
            {"key": "tool", "value": "qmt_pilot_db"},
        ]
    )
    present_tables: list[str] = field(
        default_factory=lambda: list(qmt_pilot_db.PILOT_REQUIRED_TABLES)
    )
    lock_acquired: bool = True
    unlock_result: bool = True
    unlock_raises: Exception | None = None
    fail_second_assert: bool = False
    assert_calls: int = 0
    events: list[tuple] = field(default_factory=list)

    def transaction(self, *, readonly: bool = False) -> _FakeTx:
        return _FakeTx(self, readonly=readonly)

    async def execute(self, sql: str, *_args) -> None:
        self.events.append(("execute", sql.split()[0]))

    async def fetchrow(self, sql: str, *_args):
        if "relname = 'pilot_meta'" in sql:
            self.assert_calls += 1
            if self.fail_second_assert and self.assert_calls >= 2:
                return None
            if self.relkind is None:
                return None
            return {
                "relkind": self.relkind,
                "owner_is_db_owner": self.owner_is_db_owner,
                "meta_has_non_owner_write_acl": self.meta_has_non_owner_write_acl,
                "meta_has_col_write_acl": self.meta_has_col_write_acl,
                "public_can_create_schema": self.public_can_create_schema,
                "meta_has_inheritance": self.meta_has_inheritance,
            }
        raise AssertionError(f"Unexpected fetchrow SQL: {sql}")

    async def fetchval(self, sql: str, *_args):
        if "pg_try_advisory_lock" in sql:
            self.events.append(("try_lock",))
            return self.lock_acquired
        if "pg_advisory_unlock" in sql:
            self.events.append(("unlock",))
            if self.unlock_raises is not None:
                raise self.unlock_raises
            return self.unlock_result
        raise AssertionError(f"Unexpected fetchval SQL: {sql}")

    async def fetch(self, sql: str, *_args):
        if "FROM ONLY public.pilot_meta" in sql:
            return self.meta_rows
        if "c.relname = ANY" in sql:
            return [{"relname": name} for name in self.present_tables]
        raise AssertionError(f"Unexpected fetch SQL: {sql}")


def test_contract_constants_and_lock_keys_match_repo() -> None:
    assert CONTRACT_VERSION == "1.17"
    fixture_path = REPO_ROOT / "backend/tests/fixtures/business_catalog_fingerprint.txt"
    fixture_sha = hashlib.sha256(fixture_path.read_bytes()).hexdigest()
    assert fixture_sha == CANONICAL_BUSINESS_CATALOG_SHA256

    lock_keys = {
        PILOT_SESSION_LOCK_KEY,
        scheduler_main.SCHEDULER_LOCK_KEY,
        generate_training_sets.B2_GENERATION_LOCK_KEY,
        generate_training_sets.IMPORT_GEN_LOCK_KEY,
    }
    assert len(lock_keys) == 4


def test_dsn_resolution_never_falls_back_to_database_url(monkeypatch) -> None:
    monkeypatch.setenv("DATABASE_URL", "postgresql://prod:secret@db:5432/prod")
    monkeypatch.delenv("PILOT_DATABASE_URL", raising=False)
    monkeypatch.delenv("PILOT_ADMIN_DATABASE_URL", raising=False)

    with pytest.raises(PilotDbBoundaryError) as pilot_err:
        resolve_pilot_dsn()
    assert pilot_err.value.code == "pilot_dsn_missing"

    with pytest.raises(PilotDbBoundaryError) as admin_err:
        resolve_pilot_admin_dsn()
    assert admin_err.value.code == "pilot_admin_dsn_missing"

    monkeypatch.setenv("PILOT_DATABASE_URL", "   ")
    with pytest.raises(PilotDbBoundaryError):
        resolve_pilot_dsn()

    monkeypatch.setenv("PILOT_DATABASE_URL", "postgresql://app@127.0.0.1:5434/kline_pilot")
    assert resolve_pilot_dsn() == "postgresql://app@127.0.0.1:5434/kline_pilot"
    assert resolve_pilot_dsn("postgresql://explicit") == "postgresql://explicit"

    with pytest.raises(PilotDbBoundaryError):
        resolve_pilot_admin_dsn()
    monkeypatch.setenv("PILOT_ADMIN_DATABASE_URL", "postgresql://adm@127.0.0.1:5434/kline_pilot")
    assert resolve_pilot_admin_dsn() == "postgresql://adm@127.0.0.1:5434/kline_pilot"


def test_docker_compose_pilot_yml_isolation_invariants() -> None:
    compose_path = REPO_ROOT / "backend/docker-compose.pilot.yml"
    data = yaml.safe_load(compose_path.read_text(encoding="utf-8"))
    assert data["name"] == "kline-trainer-pilot"
    assert "version" not in data

    svc = data["services"]["pilot-db"]
    assert svc["image"] == (
        "postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c"
    )
    assert "env_file" not in svc
    assert svc["ports"] == ["127.0.0.1:5434:5432"]
    assert "pilot_pgdata" in data["volumes"]

    mounts = svc["volumes"]
    assert "pilot_pgdata:/var/lib/postgresql/data" in mounts
    ro_targets = {m["target"]: m["read_only"] for m in mounts if isinstance(m, dict)}
    assert ro_targets == {
        "/pilot-sql/schema.sql": True,
        "/pilot-sql/pilot_schema.sql": True,
        "/docker-entrypoint-initdb.d/10-pilot-init.sh": True,
    }
    hc = " ".join(svc["healthcheck"]["test"])
    assert "pg_isready" in hc and "-h 127.0.0.1" in hc


def test_reset_pilot_db_conn_fake_guards_and_lock_unlock_notes() -> None:
    no_meta = _FakeConn(relkind=None)
    with pytest.raises(PilotDbBoundaryError) as err_meta:
        asyncio.run(reset_pilot_db_conn(no_meta))
    assert err_meta.value.code == "pilot_meta_missing"
    assert ("try_lock",) not in no_meta.events

    for flag in (
        {"owner_is_db_owner": False},
        {"meta_has_non_owner_write_acl": True},
        {"meta_has_col_write_acl": True},
        {"public_can_create_schema": True},
        {"meta_has_inheritance": True},
    ):
        untrusted = _FakeConn(**flag)
        with pytest.raises(PilotDbBoundaryError) as err_untrusted:
            asyncio.run(reset_pilot_db_conn(untrusted))
        assert err_untrusted.value.code == "pilot_sentinel_untrusted"
        assert ("try_lock",) not in untrusted.events

    busy = _FakeConn(lock_acquired=False)
    with pytest.raises(PilotDbBoundaryError) as err_busy:
        asyncio.run(reset_pilot_db_conn(busy))
    assert err_busy.value.code == "pilot_lock_busy"
    assert ("execute", "TRUNCATE") not in busy.events

    drift_in_lock = _FakeConn(fail_second_assert=True)
    with pytest.raises(PilotDbBoundaryError) as err_drift:
        asyncio.run(reset_pilot_db_conn(drift_in_lock))
    assert err_drift.value.code == "pilot_meta_missing"
    assert ("execute", "TRUNCATE") not in drift_in_lock.events
    assert ("unlock",) in drift_in_lock.events

    unlock_boom = _FakeConn(unlock_raises=RuntimeError("unlock failed"))

    async def _run_unlock_with_primary() -> None:
        async with pilot_session_lock(unlock_boom):
            raise ValueError("primary error")

    with pytest.raises(ValueError, match="primary error") as exc_primary:
        asyncio.run(_run_unlock_with_primary())
    assert any("PILOT_SESSION_LOCK_KEY" in n for n in getattr(exc_primary.value, "__notes__", []))

    unlock_false = _FakeConn(unlock_result=False)

    async def _run_unlock_false() -> None:
        async with pilot_session_lock(unlock_false):
            return

    with pytest.raises(PilotDbBoundaryError) as err_unlock:
        asyncio.run(_run_unlock_false())
    assert err_unlock.value.code == "pilot_lock_release_failed"


def test_cli_main_reports_boundary_errors_and_dispatches(monkeypatch, capsys) -> None:
    async def _fake_check(*, pilot_dsn=None):
        assert pilot_dsn == "postgresql://p"
        return dict(PILOT_META_EXPECTED)

    async def _fake_reset(*, pilot_admin_dsn=None):
        assert pilot_admin_dsn == "postgresql://a"
        raise PilotDbBoundaryError("pilot_lock_busy", "busy now")

    monkeypatch.setattr(qmt_pilot_db, "check_pilot_db", _fake_check)
    monkeypatch.setattr(qmt_pilot_db, "reset_pilot_db", _fake_reset)

    assert main(["check", "--pilot-dsn", "postgresql://p"]) == 0
    assert main(["reset", "--pilot-admin-dsn", "postgresql://a"]) == 1
    assert "ERROR [pilot_lock_busy]" in capsys.readouterr().err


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
                f"public.training_sets, public.pilot_stock_source TO {app_role}",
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
        "VALUES ('000001.SZ', '3m', 1756656000, 10.0, 11.0, 9.5, 10.5, 1000)"
    )
    await app_conn.execute(
        "INSERT INTO public.stock_coverage "
        "(stock_code, dense_1m_start_date, dense_1m_end_date, dropped_1m_dates, dense_day_count) "
        "VALUES ('000001.SZ', '2025-09-01', '2025-09-01', '[]'::jsonb, 1)"
    )
    await app_conn.execute(
        "INSERT INTO public.training_sets "
        "(stock_code, stock_name, start_datetime, end_datetime, schema_version, "
        "file_path, content_hash) "
        "VALUES ('000001.SZ', '平安银行', 1756656000, 1756659600, 2, "
        "'000001.SZ_1756656000.zip', 'deadbeef')"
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
                    "training_sets",
                    "pilot_stock_source",
                ):
                    assert await app_conn.fetchval(f"SELECT count(*) FROM public.{tbl}") == 0
                rows = await app_conn.fetch("SELECT key, value FROM public.pilot_meta")
                assert {r["key"]: r["value"] for r in rows} == PILOT_META_EXPECTED
                await _seed_pilot_rows(app_conn)
                assert await app_conn.fetchval("SELECT id FROM public.klines") == 1
                assert await app_conn.fetchval("SELECT id FROM public.training_sets") == 1

            await _assert_inheritance_and_drift_rejected(db_name, app_role, app_dsn, admin_dsn)

    asyncio.run(_scenario())
