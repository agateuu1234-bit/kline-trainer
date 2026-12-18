# backend/tests/test_qmt_pilot_db.py
"""隔离 Pilot PostgreSQL 15.12 哨兵、最小权限角色与管理员重置边界单元测试。

说明：需要真实 Docker PG 15.12 容器与 asyncpg 的端到端集成测试位于
`backend/tests/pilot_pg_integration.py`（因 CI 套件在无 Docker/无 asyncpg 环境下执行
且启用 0-skip 门禁，此处不直接导入 asyncpg）。
"""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import fnmatch
import hashlib
from pathlib import Path
import sys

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
    main,
    pilot_session_lock,
    reset_pilot_db_conn,
    resolve_pilot_admin_dsn,
    resolve_pilot_dsn,
    verify_business_catalog_fingerprint,
)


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
    role_privs: dict[str, bool] | None = field(
        default_factory=lambda: {
            "rolsuper": False,
            "rolcreatedb": False,
            "rolcreaterole": False,
            "can_create_any_schema": False,
            "can_create_in_db": False,
            "can_temp_db": False,
            "can_write_meta": False,
        }
    )
    truncate_count: int = 0
    fingerprint_text: str | None = field(
        default_factory=lambda: (
            REPO_ROOT / "backend/tests/fixtures/business_catalog_fingerprint.txt"
        ).read_text(encoding="utf-8")
    )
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
        if "FROM pg_catalog.pg_roles" in sql:
            return self.role_privs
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
        if "'TRUNCATE'" in sql:
            return self.truncate_count
        if "pg_get_constraintdef" in sql:
            return self.fingerprint_text
        raise AssertionError(f"Unexpected fetchval SQL: {sql}")

    async def fetch(self, sql: str, *_args):
        if "FROM ONLY public.pilot_meta" in sql:
            return self.meta_rows
        if "c.relname = ANY" in sql:
            return [{"relname": name} for name in self.present_tables]
        raise AssertionError(f"Unexpected fetch SQL: {sql}")


def test_contract_constants_and_lock_keys_match_repo() -> None:
    assert CONTRACT_VERSION == "1.26"
    expected_required = (
        "stocks",
        "klines",
        "stock_coverage",
        "training_sets",
        "user_training_sets",
        "users",
        "refresh_tokens",
        "user_identities",
        "apple_auth_challenges",
        "apple_revocation_outbox",
        "sync_training_epochs",
        "sync_training_records",
        "sync_trade_operations",
        "sync_deleted_identities",
        "sync_user_settings",
        "sync_review_archives",
        "sync_pending_states",
        "pilot_meta",
        "pilot_stock_source",
    )
    assert len(qmt_pilot_db.PILOT_REQUIRED_TABLES) == 19
    for tbl in expected_required:
        assert tbl in qmt_pilot_db.PILOT_REQUIRED_TABLES
    for tbl in (
        "public.users",
        "public.refresh_tokens",
        "public.user_identities",
        "public.apple_auth_challenges",
        "public.apple_revocation_outbox",
        "public.user_training_sets",
        "public.sync_deleted_identities",
        "public.sync_trade_operations",
        "public.sync_training_records",
        "public.sync_training_epochs",
        "public.sync_pending_states",
        "public.sync_review_archives",
        "public.sync_user_settings",
    ):
        assert tbl in qmt_pilot_db.PILOT_RESET_TABLES
    assert (
        qmt_pilot_db.PILOT_RESET_TABLES.index("public.users")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.refresh_tokens")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.user_identities")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.apple_auth_challenges")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.apple_revocation_outbox")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.user_training_sets")
        < qmt_pilot_db.PILOT_RESET_TABLES.index("public.training_sets")
    )
    for tbl in (
        "public.user_training_sets",
        "public.users",
        "public.refresh_tokens",
        "public.user_identities",
        "public.apple_auth_challenges",
        "public.apple_revocation_outbox",
    ):
        assert f"to_regclass('{tbl}')" in qmt_pilot_db._BUSINESS_CATALOG_FINGERPRINT_SQL
    pilot_init_sql = (REPO_ROOT / "backend/sql/pilot_init.sh").read_text(encoding="utf-8")
    for grant_tok in (
        "public.user_identities",
        "public.apple_auth_challenges",
        "public.apple_revocation_outbox",
        "public.user_identities_id_seq",
    ):
        assert grant_tok in pilot_init_sql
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


def test_assert_pilot_db_rejects_bad_sentinel_and_missing_tables() -> None:
    good = _FakeConn()
    assert asyncio.run(assert_pilot_db(good)) == PILOT_META_EXPECTED

    bad_sentinel = _FakeConn(meta_rows=[{"key": "role", "value": "prod"}])
    with pytest.raises(PilotDbBoundaryError) as err_sentinel:
        asyncio.run(assert_pilot_db(bad_sentinel))
    assert err_sentinel.value.code == "pilot_sentinel_invalid"

    missing_tbl = _FakeConn(present_tables=["stocks", "klines"])
    with pytest.raises(PilotDbBoundaryError) as err_missing:
        asyncio.run(assert_pilot_db(missing_tbl))
    assert err_missing.value.code == "pilot_schema_incomplete"


def test_role_restriction_and_catalog_fingerprint_fake_guards() -> None:
    restricted = _FakeConn()
    asyncio.run(assert_pilot_role_restricted(restricted))
    assert (
        asyncio.run(verify_business_catalog_fingerprint(restricted))
        == CANONICAL_BUSINESS_CATALOG_SHA256
    )

    no_role_row = _FakeConn(role_privs=None)
    with pytest.raises(PilotDbBoundaryError) as err_missing_role:
        asyncio.run(assert_pilot_role_restricted(no_role_row))
    assert err_missing_role.value.code == "pilot_role_overprivileged"

    for flag in (
        "rolsuper",
        "rolcreatedb",
        "rolcreaterole",
        "can_create_any_schema",
        "can_create_in_db",
        "can_temp_db",
        "can_write_meta",
    ):
        privs = dict(restricted.role_privs or {})
        privs[flag] = True
        bad_role = _FakeConn(role_privs=privs)
        with pytest.raises(PilotDbBoundaryError) as err_flag:
            asyncio.run(assert_pilot_role_restricted(bad_role))
        assert err_flag.value.code == "pilot_role_overprivileged"

    can_truncate = _FakeConn(truncate_count=1)
    with pytest.raises(PilotDbBoundaryError) as err_trunc:
        asyncio.run(assert_pilot_role_restricted(can_truncate))
    assert err_trunc.value.code == "pilot_role_overprivileged"

    for fp in (None, "", "drifted-catalog"):
        bad_fp = _FakeConn(fingerprint_text=fp)
        with pytest.raises(PilotDbBoundaryError) as err_fp:
            asyncio.run(verify_business_catalog_fingerprint(bad_fp))
        assert err_fp.value.code == "business_catalog_drift"


def _steps_with_run(steps: list[dict], needle: str) -> list[dict]:
    return [s for s in steps if needle in (s.get("run") or "")]


def _assert_unique_compose_step(steps: list[dict], subcmd: str, expected_if: str | None) -> None:
    matched = _steps_with_run(steps, f"docker compose -f backend/docker-compose.pilot.yml {subcmd}")
    assert len(matched) == 1
    assert matched[0].get("if") == expected_if


def _load_schema_smoke_doc() -> dict:
    workflow_path = REPO_ROOT / ".github/workflows/schema-smoke.yml"
    doc = yaml.safe_load(workflow_path.read_text(encoding="utf-8"))
    assert isinstance(doc, dict)
    return doc


def _single_pattern_matches(rel_path: str, pat: str) -> bool:
    if pat.endswith("/**"):
        prefix = pat[:-3]
        return rel_path == prefix or rel_path.startswith(prefix + "/")
    return fnmatch.fnmatchcase(rel_path, pat)


def _assert_schema_smoke_triggers(doc: dict, required_files: tuple[str, ...]) -> dict:
    assert doc.get("permissions") == {"contents": "read"}
    on_section = doc.get("on", doc.get(True))
    assert isinstance(on_section, dict)
    assert (on_section.get("push") or {}).get("branches") == ["main"]
    pr_paths = set((on_section.get("pull_request") or {}).get("paths") or [])
    missing = [
        path
        for path in required_files
        if not any(_single_pattern_matches(path, p) for p in pr_paths)
    ]
    assert not missing, f"missing trigger coverage: {missing}"
    jobs = doc.get("jobs") or {}
    assert {
        "postgres-runtime-smoke",
        "sqlite-runtime-smoke",
        "pilot-pg-integration",
        "publish-compose-e2e",
        "linux-bind-mount-integration",
    } <= set(jobs)
    return jobs


def _assert_standard_python_job_setup(steps: list[dict]) -> None:
    uses_list = [s.get("uses") for s in steps if s.get("uses")]
    assert "actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683" in uses_list
    setup_py = [
        s
        for s in steps
        if s.get("uses") == "actions/setup-python@0b93645e9fea7318ecaed2b359559ac225c90a2b"
    ]
    assert len(setup_py) == 1
    assert (setup_py[0].get("with") or {}).get("python-version") == "3.11"


def _assert_deps_installed(steps: list[dict], needles: tuple[str, ...]) -> None:
    dep_steps = _steps_with_run(steps, "python -m pip install")
    assert len(dep_steps) == 1
    script = dep_steps[0]["run"]
    assert "set -euo pipefail" in script
    for needle in needles:
        assert needle in script


def _assert_junit_zero_skip_step(steps: list[dict], target_test: str) -> str:
    run_steps = _steps_with_run(steps, target_test)
    assert len(run_steps) == 1
    run_script = run_steps[0]["run"]
    for token in ("--junitxml", "exit $rc", "skipped", "failures", "errors", "tests"):
        assert token in run_script
    return run_script


def test_schema_smoke_wires_pilot_pg_integration() -> None:
    """回归守卫：schema-smoke.yml 必须将 pilot_pg_integration.py 接到隔离 PG 15.12 job。"""
    doc = _load_schema_smoke_doc()
    jobs = _assert_schema_smoke_triggers(
        doc,
        (
            "backend/sql/schema.sql",
            "backend/sql/pilot_schema.sql",
            "backend/docker-compose.pilot.yml",
            "backend/qmt_pilot_db.py",
            "backend/requirements.txt",
            "backend/requirements-test.txt",
            "backend/tests/pilot_pg_integration.py",
            ".github/workflows/schema-smoke.yml",
        ),
    )
    steps = jobs["pilot-pg-integration"].get("steps") or []
    _assert_standard_python_job_setup(steps)
    _assert_deps_installed(steps, ("pytest==", "asyncpg=="))
    _assert_unique_compose_step(steps, "up -d --wait", None)
    _assert_unique_compose_step(steps, "logs", "failure()")
    _assert_unique_compose_step(steps, "down -v", "always()")
    _assert_junit_zero_skip_step(steps, "backend/tests/pilot_pg_integration.py")


def test_schema_smoke_wires_publish_compose_e2e() -> None:
    """回归守卫：schema-smoke.yml 必须将 publish_compose_e2e.py 接到完整 Compose E2E job。"""
    doc = _load_schema_smoke_doc()
    jobs = _assert_schema_smoke_triggers(
        doc,
        (
            "backend/docker-compose.yml",
            "backend/docker-compose.pilot.yml",
            "backend/Dockerfile",
            "backend/requirements.txt",
            "backend/requirements-api.txt",
            "backend/requirements-test.txt",
            "backend/app/routes.py",
            "backend/qmt_pilot.py",
            "backend/publish_export.py",
            "backend/publish_import.py",
            "backend/tests/publish_compose_e2e.py",
            "backend/tests/_qmt_fixtures.py",
            ".github/workflows/schema-smoke.yml",
        ),
    )
    job = jobs["publish-compose-e2e"]
    assert job.get("name") == "Publish Compose E2E"
    steps = job.get("steps") or []
    _assert_standard_python_job_setup(steps)
    _assert_deps_installed(steps, ("pytest==", "pandas==", "numpy==", "asyncpg=="))
    _assert_unique_compose_step(steps, "up -d --wait", None)
    _assert_unique_compose_step(steps, "logs", "failure()")
    _assert_unique_compose_step(steps, "down -v", "always()")
    _assert_junit_zero_skip_step(steps, "backend/tests/publish_compose_e2e.py")


def test_schema_smoke_wires_linux_bind_mount_integration() -> None:
    """回归守卫：schema-smoke.yml 必须在隔离 mount namespace 下执行真实 Linux bind-mount 测试。"""
    doc = _load_schema_smoke_doc()
    jobs = _assert_schema_smoke_triggers(
        doc,
        (
            "backend/qmt_staging.py",
            "backend/qmt_staging_fs.py",
            "backend/qmt_staging_recovery.py",
            "backend/qmt_fsroot.py",
            "backend/requirements-test.txt",
            "backend/tests/linux_bind_mount_integration.py",
            ".github/workflows/schema-smoke.yml",
        ),
    )
    job = jobs["linux-bind-mount-integration"]
    assert job.get("name") == "Linux bind-mount fence integration"
    steps = job.get("steps") or []
    _assert_standard_python_job_setup(steps)
    _assert_deps_installed(steps, ("pytest==", "pandas==", "numpy=="))
    run_script = _assert_junit_zero_skip_step(
        steps, "backend/tests/linux_bind_mount_integration.py"
    )
    for token in (
        "sudo unshare --mount --propagation private",
        " -B ",
        "-p no:cacheprovider",
    ):
        assert token in run_script


def test_schema_smoke_wires_0008_0009_and_auth_core_pg_integration() -> None:
    """schema-smoke.yml 须衔接 10 表部署、a145a51e 锚定 0008、0009 演练与 PG 集成作业。"""
    doc = _load_schema_smoke_doc()
    jobs = _assert_schema_smoke_triggers(
        doc,
        (
            "backend/sql/schema.sql",
            "backend/sql/migrations/0008_auth_core/forward.sql",
            "backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql",
            "backend/tests/auth_core_pg_integration.py",
            "backend/app/auth_routes.py",
            ".github/workflows/schema-smoke.yml",
        ),
    )
    smoke_job = jobs["postgres-runtime-smoke"]
    smoke_steps = smoke_job.get("steps") or []
    checkout_steps = [
        s for s in smoke_steps
        if s.get("uses") == "actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683"
    ]
    assert len(checkout_steps) == 1
    assert (checkout_steps[0].get("with") or {}).get("fetch-depth") == 0

    fresh_10 = [
        s for s in smoke_steps
        if "Verify fresh schema against P6b shape check" in (s.get("name") or "")
        and "P6b GATE PASS:" in (s.get("run") or "")
    ]
    assert len(fresh_10) == 1
    smoke_all_runs = "".join(s.get("run", "") for s in smoke_steps)
    for tbl in ("'users'", "'refresh_tokens'", "'user_identities'", "'apple_auth_challenges'", "'apple_revocation_outbox'"):
        assert tbl in smoke_all_runs

    mig07_steps = [
        s for s in smoke_steps
        if "0007_multi_tenant_user_training_sets/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig07_steps) == 1
    assert mig07_steps[0]["run"].count("9c6069c9:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql") >= 2

    mig08_steps = [
        s for s in smoke_steps
        if "0008_auth_core/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig08_steps) == 1
    mig08_run = mig08_steps[0]["run"]
    for token in (
        "9c6069c9:backend/sql/schema.sql",
        "0008_auth_core/rollback.sql",
        "ALLOW_DROP_POPULATED_AUTH_CORE",
        "9c6069c9:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "a145a51e:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "P6b GATE PASS: 62 列 + 35 约束",
    ):
        assert token in mig08_run

    mig09_steps = [
        s for s in smoke_steps
        if "0009_apple_auth_and_outbox/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig09_steps) == 1
    mig09_run = mig09_steps[0]["run"]
    for token in (
        "a145a51e:backend/sql/schema.sql",
        "0009_apple_auth_and_outbox/rollback.sql",
        "ALLOW_DROP_POPULATED_APPLE_AUTH",
        "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS",
        "a145a51e:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "P6b GATE PASS:",
    ):
        assert token in mig09_run

    assert "auth-core-pg-integration" in jobs
    auth_steps = jobs["auth-core-pg-integration"].get("steps") or []
    auth_checkouts = [
        s for s in auth_steps
        if s.get("uses") == "actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683"
    ]
    assert len(auth_checkouts) == 1
    assert (auth_checkouts[0].get("with") or {}).get("fetch-depth") == 0
    _assert_standard_python_job_setup(auth_steps)
    _assert_deps_installed(auth_steps, ("pytest==", "uvicorn==", "asyncpg=="))
    _assert_junit_zero_skip_step(auth_steps, "backend/tests/auth_core_pg_integration.py")


def test_qmt_pilot_db_sync_settled_contract_and_reset():
    """WP-A10-VersionedLedger：CONTRACT_VERSION='1.26'、19 REQUIRED、18 RESET 与 sync_settled_seq + sync_state_seq 归零。"""
    import qmt_pilot_db

    assert qmt_pilot_db.CONTRACT_VERSION == "1.26"
    assert len(qmt_pilot_db.PILOT_REQUIRED_TABLES) == 19
    assert {
        "sync_training_epochs",
        "sync_training_records",
        "sync_trade_operations",
        "sync_deleted_identities",
        "sync_user_settings",
        "sync_review_archives",
        "sync_pending_states",
    } <= set(qmt_pilot_db.PILOT_REQUIRED_TABLES)

    assert len(qmt_pilot_db.PILOT_RESET_TABLES) == 18
    assert {
        "public.sync_deleted_identities",
        "public.sync_trade_operations",
        "public.sync_training_records",
        "public.sync_training_epochs",
        "public.sync_user_settings",
        "public.sync_review_archives",
        "public.sync_pending_states",
    } <= set(qmt_pilot_db.PILOT_RESET_TABLES)
    assert "public.pilot_locks" not in qmt_pilot_db.PILOT_RESET_TABLES
    assert "public.pilot_meta" not in qmt_pilot_db.PILOT_RESET_TABLES
    assert "sync_settled_seq" in qmt_pilot_db._BUSINESS_CATALOG_FINGERPRINT_SQL
    assert "sync_state_seq" in qmt_pilot_db._BUSINESS_CATALOG_FINGERPRINT_SQL

    conn = _FakeConn()
    asyncio.run(qmt_pilot_db.reset_pilot_db_conn(conn))
    executed = [ev[1] for ev in conn.events if ev[0] == "execute"]
    assert executed == ["SET", "SET", "TRUNCATE", "ALTER", "ALTER"]
    assert "public.sync_deleted_identities" in qmt_pilot_db._RESET_TRUNCATE_SQL
    assert "public.sync_training_epochs" in qmt_pilot_db._RESET_TRUNCATE_SQL
    assert "public.sync_user_settings" in qmt_pilot_db._RESET_TRUNCATE_SQL
    assert "public.sync_review_archives" in qmt_pilot_db._RESET_TRUNCATE_SQL
    assert "public.sync_pending_states" in qmt_pilot_db._RESET_TRUNCATE_SQL


def test_schema_smoke_wires_0010_and_sync_settled_pg_integration() -> None:
    """schema-smoke.yml 须衔接 17 表部署、025e4fc8 锚定 0010、0011 演练与 sync_state PG 集成作业。"""
    doc = _load_schema_smoke_doc()
    jobs = _assert_schema_smoke_triggers(
        doc,
        (
            "backend/sql/schema.sql",
            "backend/sql/migrations/0010_sync_settled_stream/forward.sql",
            "backend/sql/migrations/0011_sync_state_stream/forward.sql",
            "backend/tests/sync_settled_pg_integration.py",
            "backend/tests/sync_state_pg_integration.py",
            "backend/tests/fixtures/sync_settled_v1.json",
            "backend/tests/fixtures/sync_state_v1.json",
            "backend/app/sync_settled_routes.py",
            "backend/app/sync_state_routes.py",
            ".github/workflows/schema-smoke.yml",
        ),
    )
    smoke_steps = jobs["postgres-runtime-smoke"].get("steps") or []
    fresh_steps = [
        s for s in smoke_steps
        if "Verify fresh schema against P6b shape check" in (s.get("name") or "")
    ]
    assert len(fresh_steps) == 1
    assert "P6b GATE PASS: 165 列 + 119 约束" in (fresh_steps[0].get("run") or "")

    smoke_all_runs = "".join(s.get("run", "") for s in smoke_steps)
    for token in (
        "'sync_training_epochs'",
        "'sync_training_records'",
        "'sync_trade_operations'",
        "'sync_deleted_identities'",
        "'sync_user_settings'",
        "'sync_review_archives'",
        "'sync_pending_states'",
        '"$COUNT" == "17"',
        "sync_settled_seq",
        "sync_state_seq",
    ):
        assert token in smoke_all_runs

    mig09_steps = [
        s for s in smoke_steps
        if "0009_apple_auth_and_outbox/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig09_steps) == 1
    assert mig09_steps[0]["run"].count(
        "649d7efc89defc43f0b10eea3e38976e5955e3d7:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
    ) >= 2

    mig10_steps = [
        s for s in smoke_steps
        if "0010_sync_settled_stream/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig10_steps) == 1
    mig10_run = mig10_steps[0]["run"]
    for token in (
        "649d7efc89defc43f0b10eea3e38976e5955e3d7:backend/sql/schema.sql",
        "0010_sync_settled_stream/rollback.sql",
        "ALLOW_DROP_POPULATED_SYNC_SETTLED",
        "649d7efc89defc43f0b10eea3e38976e5955e3d7:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "025e4fc804bb9b48259893098daf945affd6dc2c:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "P6b GATE PASS: 90 列 + 61 约束",
        "P6b GATE PASS: 138 列 + 98 约束",
    ):
        assert token in mig10_run
    assert mig10_run.count(
        "025e4fc804bb9b48259893098daf945affd6dc2c:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
    ) == 2

    mig11_steps = [
        s for s in smoke_steps
        if "0011_sync_state_stream/forward.sql" in (s.get("run") or "")
    ]
    assert len(mig11_steps) == 1
    mig11_run = mig11_steps[0]["run"]
    for token in (
        "025e4fc804bb9b48259893098daf945affd6dc2c:backend/sql/schema.sql",
        "0011_sync_state_stream/rollback.sql",
        "ALLOW_DROP_POPULATED_SYNC_STATE",
        "025e4fc804bb9b48259893098daf945affd6dc2c:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "P6b GATE PASS: 138 列 + 98 约束",
        "P6b GATE PASS: 165 列 + 119 约束",
    ):
        assert token in mig11_run

    auth_steps = jobs["auth-core-pg-integration"].get("steps") or []
    _assert_junit_zero_skip_step(auth_steps, "backend/tests/sync_settled_pg_integration.py")
    _assert_junit_zero_skip_step(auth_steps, "backend/tests/sync_state_pg_integration.py")

