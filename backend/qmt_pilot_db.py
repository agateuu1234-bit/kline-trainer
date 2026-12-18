# backend/qmt_pilot_db.py
"""隔离 Pilot PostgreSQL 15.12 哨兵、最小权限角色与管理员重置边界。

依据 Spec §7.1 与 Plan §3：
  - 普通运行时与 `qmt_pilot` 仅使用受限角色 `kline_pilot_app`
    （通过 `--pilot-dsn` / `PILOT_DATABASE_URL`，绝不回落 `DATABASE_URL`）；
  - 破坏性重置 `reset_pilot_db` 强制走独立管理员连接
    （`--pilot-admin-dsn` / `PILOT_ADMIN_DATABASE_URL`），遵循
    「先只读预检 `assert_pilot_db` -> 取 `PILOT_SESSION_LOCK_KEY` ->
    事务内复验 `assert_pilot_db` -> `TRUNCATE ... RESTART IDENTITY`」；
  - 保留 `CONTRACT_VERSION`、`_BUSINESS_CATALOG_FINGERPRINT_SQL` 与
    `CANONICAL_BUSINESS_CATALOG_SHA256` 供冻结契约守卫与迁移 0005 演练使用。
"""
from __future__ import annotations

import argparse
from collections.abc import AsyncIterator, Sequence
from contextlib import asynccontextmanager
import hashlib
import os
import sys

# 与 ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift 的 CONTRACT_VERSION
# 及 docs/governance/m01-schema-versioning-contract.md 保持三方单源一致。
CONTRACT_VERSION = "1.25"

# 独立会话互斥锁 key（与 SCHEDULER_LOCK_KEY=0x42345CED、
# B2_GENERATION_LOCK_KEY=0x42345CEE、IMPORT_GEN_LOCK_KEY=0x42345CF0 互不冲突）。
PILOT_SESSION_LOCK_KEY = 0x42345CF1

PILOT_META_EXPECTED: dict[str, str] = {
    "role": "pilot",
    "tool": "qmt_pilot_db",
}

PILOT_REQUIRED_TABLES: tuple[str, ...] = (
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
    "pilot_meta",
    "pilot_stock_source",
    "sync_training_epochs",
    "sync_training_records",
    "sync_trade_operations",
    "sync_deleted_identities",
    "sync_user_settings",
    "sync_review_archives",
    "sync_pending_states",
)

PILOT_RESET_TABLES: tuple[str, ...] = (
    "public.users",
    "public.refresh_tokens",
    "public.user_identities",
    "public.apple_auth_challenges",
    "public.apple_revocation_outbox",
    "public.user_training_sets",
    "public.training_sets",
    "public.stocks",
    "public.klines",
    "public.stock_coverage",
    "public.pilot_stock_source",
    "public.sync_deleted_identities",
    "public.sync_trade_operations",
    "public.sync_training_records",
    "public.sync_training_epochs",
    "public.sync_user_settings",
    "public.sync_review_archives",
    "public.sync_pending_states",
)

_PIN_SEARCH_PATH_SQL = "SET search_path = public, pg_temp"

# 供 migration 0007（9c6069c9 锚定）/ 0008（a145a51e 锚定）/ 0009（HEAD）演练与本模块共用。
_BUSINESS_CATALOG_FINGERPRINT_SQL = """
WITH t(oid) AS (
  SELECT o FROM unnest(ARRAY[to_regclass('public.stocks'),
                             to_regclass('public.klines'),
                             to_regclass('public.stock_coverage'),
                             to_regclass('public.training_sets'),
                             to_regclass('public.user_training_sets'),
                             to_regclass('public.users'),
                             to_regclass('public.refresh_tokens'),
                             to_regclass('public.user_identities'),
                             to_regclass('public.apple_auth_challenges'),
                             to_regclass('public.apple_revocation_outbox'),
                             to_regclass('public.sync_training_epochs'),
                             to_regclass('public.sync_training_records'),
                             to_regclass('public.sync_trade_operations'),
                             to_regclass('public.sync_deleted_identities'),
                             to_regclass('public.sync_user_settings'),
                             to_regclass('public.sync_review_archives'),
                             to_regclass('public.sync_pending_states')]) o
   WHERE o IS NOT NULL
)
SELECT
  coalesce((SELECT string_agg(c.relname || '@' ||
                    c.relkind::text || ':' || c.relpersistence::text || ':' ||
                    coalesce(am.amname, '-') || ':' ||
                    coalesce(nullif(c.reltablespace, 0)::text, 'default') || ':' ||
                    coalesce(array_to_string(c.reloptions, ','), '-') || ':' ||
                    c.relispartition::text || ':' ||
                    c.relrowsecurity::text || ':' || c.relforcerowsecurity::text || ':' ||
                    c.relhassubclass::text || ':' || c.relhasrules::text || ':' ||
                    c.relhastriggers::text || ':' || c.relhasindex::text || ':' ||
                    c.relchecks::text || ':' || c.relnatts::text,
                    E'\n' ORDER BY c.relname)
              FROM pg_class c JOIN t ON t.oid = c.oid
              LEFT JOIN pg_am am ON am.oid = c.relam), '')
    || E'\n--columns--\n'
    || coalesce((SELECT string_agg(c.relname || '.' || a.attname || ':' ||
                        format_type(a.atttypid, a.atttypmod) || ':' || a.attnotnull::text,
                        E'\n' ORDER BY c.relname, a.attnum)
                   FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
                   JOIN t ON t.oid = c.oid
                  WHERE a.attnum > 0 AND NOT a.attisdropped), '')
    || E'\n--constraints--\n'
    || coalesce((SELECT string_agg(c.relname || '|' || k.conname || '|' ||
                        pg_get_constraintdef(k.oid), E'\n' ORDER BY c.relname, k.conname)
                   FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid
                   JOIN t ON t.oid = c.oid), '')
    || E'\n--defaults--\n'
    || coalesce((SELECT string_agg(c.relname || '.' || a.attname || '=' ||
                        pg_get_expr(d.adbin, d.adrelid), E'\n' ORDER BY c.relname, a.attname)
                   FROM pg_attrdef d JOIN pg_class c ON c.oid = d.adrelid
                   JOIN pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
                   JOIN t ON t.oid = c.oid), '')
    || E'\n--sequences--\n'
    || coalesce((SELECT string_agg(s.sequencename || ':' || s.data_type || ':' ||
                        s.start_value || ':' || s.min_value || ':' || s.max_value || ':' ||
                        s.increment_by || ':' || s.cycle::text || ':' || s.cache_size || ':' ||
                        sc.relpersistence::text, E'\n' ORDER BY s.sequencename)
                   FROM pg_sequences s
                   JOIN pg_class sc ON sc.relname = s.sequencename AND sc.relkind = 'S'
                   JOIN pg_namespace sn ON sn.oid = sc.relnamespace
                                       AND sn.nspname = s.schemaname
                  WHERE s.schemaname = 'public'
                    AND (
                        sc.oid = to_regclass('public.sync_settled_seq')
                        OR sc.oid = to_regclass('public.sync_state_seq')
                        OR EXISTS (SELECT 1 FROM pg_depend d
                                    JOIN pg_class sc ON sc.oid = d.objid
                                    JOIN t ON t.oid = d.refobjid
                                   WHERE sc.relname = s.sequencename
                                     AND sc.relkind = 'S' AND d.deptype = 'a')
                    )), '')
    || E'\n--indexes--\n'
    || coalesce((SELECT string_agg(pg_get_indexdef(i.indexrelid), E'\n'
                        ORDER BY pg_get_indexdef(i.indexrelid))
                   FROM pg_index i JOIN t ON t.oid = i.indrelid), '')
"""

CANONICAL_BUSINESS_CATALOG_SHA256 = (
    "0a2239030d7d55dccd2240bd576e688b33cb337059d4f06df0e2df48ab7492c5"
)

_CHECK_PILOT_META_TRUST_SQL = """
SELECT
    c.relkind::text AS relkind,
    (c.relowner = d.datdba) AS owner_is_db_owner,
    EXISTS (
        SELECT 1
          FROM pg_catalog.aclexplode(
              coalesce(c.relacl, pg_catalog.acldefault('r', c.relowner))
          ) a
         WHERE a.grantee <> c.relowner
           AND a.privilege_type IN (
               'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'
           )
    ) AS meta_has_non_owner_write_acl,
    EXISTS (
        SELECT 1
          FROM pg_catalog.pg_attribute att
          CROSS JOIN LATERAL pg_catalog.aclexplode(att.attacl) a
         WHERE att.attrelid = c.oid
           AND att.attnum > 0
           AND NOT att.attisdropped
           AND att.attacl IS NOT NULL
           AND a.grantee <> c.relowner
           AND a.privilege_type IN ('INSERT', 'UPDATE', 'REFERENCES')
    ) AS meta_has_col_write_acl,
    EXISTS (
        SELECT 1
          FROM pg_catalog.aclexplode(
              coalesce(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
          ) a
         WHERE a.grantee = 0
           AND a.privilege_type = 'CREATE'
    ) AS public_can_create_schema,
    EXISTS (
        SELECT 1
          FROM pg_catalog.pg_inherits i
         WHERE i.inhrelid = c.oid OR i.inhparent = c.oid
    ) AS meta_has_inheritance
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_catalog.pg_database d ON d.datname = pg_catalog.current_database()
 WHERE n.nspname = 'public'
   AND c.relname = 'pilot_meta'
"""

_READ_PILOT_META_SQL = """
SELECT key, value
  FROM ONLY public.pilot_meta
 WHERE key = ANY($1::text[])
"""

_CHECK_REQUIRED_TABLES_SQL = """
SELECT c.relname
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_catalog.pg_database d ON d.datname = pg_catalog.current_database()
 WHERE n.nspname = 'public'
   AND c.relkind = 'r'
   AND c.relowner = d.datdba
   AND NOT EXISTS (
       SELECT 1
         FROM pg_catalog.pg_inherits i
        WHERE i.inhrelid = c.oid OR i.inhparent = c.oid
   )
   AND c.relname = ANY($1::text[])
"""

_CHECK_ROLE_PRIVS_SQL = """
SELECT
    r.rolsuper,
    r.rolcreatedb,
    r.rolcreaterole,
    EXISTS (
        SELECT 1
          FROM pg_catalog.pg_namespace n
         WHERE n.nspname !~ '^pg_(toast_)?temp_[0-9]+$'
           AND pg_catalog.has_schema_privilege(current_user, n.oid, 'CREATE')
    ) AS can_create_any_schema,
    pg_catalog.has_database_privilege(
        current_user, current_database(), 'CREATE'
    ) AS can_create_in_db,
    pg_catalog.has_database_privilege(current_user, current_database(), 'TEMP') AS can_temp_db,
    (
        pg_catalog.has_table_privilege(
            current_user, 'public.pilot_meta', 'INSERT, UPDATE, DELETE, TRUNCATE'
        )
        OR pg_catalog.has_any_column_privilege(
            current_user, 'public.pilot_meta', 'INSERT, UPDATE'
        )
    ) AS can_write_meta
  FROM pg_catalog.pg_roles r
 WHERE r.rolname = current_user
"""

_COUNT_TRUNCATE_TABLES_SQL = """
SELECT count(*)
  FROM unnest($1::text[]) AS t(tbl)
 WHERE pg_catalog.has_table_privilege(current_user, t.tbl, 'TRUNCATE')
"""

_RESET_TRUNCATE_SQL = (
    "TRUNCATE "
    + ", ".join(f"ONLY {t}" for t in PILOT_RESET_TABLES)
    + " RESTART IDENTITY"
)


class PilotDbBoundaryError(Exception):
    """Pilot 数据库边界、哨兵或权限校验失败。"""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


def resolve_pilot_dsn(pilot_dsn: str | None = None) -> str:
    """解析受限 Pilot DSN；仅读取显式参数或 `PILOT_DATABASE_URL`，严禁回落 `DATABASE_URL`。"""
    candidate = pilot_dsn if pilot_dsn is not None else os.environ.get("PILOT_DATABASE_URL")
    value = candidate.strip() if isinstance(candidate, str) else ""
    if not value:
        raise PilotDbBoundaryError(
            "pilot_dsn_missing",
            "必须显式提供 --pilot-dsn 或设置 PILOT_DATABASE_URL（严禁回落 DATABASE_URL）。",
        )
    return value


def resolve_pilot_admin_dsn(pilot_admin_dsn: str | None = None) -> str:
    """解析管理员重置 DSN；仅读取显式参数或 `PILOT_ADMIN_DATABASE_URL`。"""
    candidate = (
        pilot_admin_dsn
        if pilot_admin_dsn is not None
        else os.environ.get("PILOT_ADMIN_DATABASE_URL")
    )
    value = candidate.strip() if isinstance(candidate, str) else ""
    if not value:
        raise PilotDbBoundaryError(
            "pilot_admin_dsn_missing",
            "必须显式提供 --pilot-admin-dsn 或设置 PILOT_ADMIN_DATABASE_URL。",
        )
    return value


async def pin_search_path(conn) -> None:
    """将连接 `search_path` 固定为 `public, pg_temp`，防止影子目录遮蔽。"""
    await conn.execute(_PIN_SEARCH_PATH_SQL)


async def assert_pilot_db(conn) -> dict[str, str]:
    """核验目标库为受可信引导、带只读哨兵的隔离 Pilot 库，返回 `pilot_meta` 键值。"""
    await pin_search_path(conn)
    trust = await conn.fetchrow(_CHECK_PILOT_META_TRUST_SQL)
    if trust is None or trust["relkind"] != "r":
        raise PilotDbBoundaryError(
            "pilot_meta_missing",
            "目标库缺少普通表 public.pilot_meta，拒绝将其当作 Pilot 数据库。",
        )
    if (
        not bool(trust["owner_is_db_owner"])
        or bool(trust["meta_has_non_owner_write_acl"])
        or bool(trust["meta_has_col_write_acl"])
        or bool(trust["public_can_create_schema"])
        or bool(trust["meta_has_inheritance"])
    ):
        raise PilotDbBoundaryError(
            "pilot_sentinel_untrusted",
            "public.pilot_meta 属主、写权限、继承关系或建表权限未收口，拒绝作为可信 Pilot 库。",
        )

    rows = await conn.fetch(_READ_PILOT_META_SQL, list(PILOT_META_EXPECTED))
    meta = {str(row["key"]): str(row["value"]) for row in rows}
    if meta != PILOT_META_EXPECTED:
        raise PilotDbBoundaryError(
            "pilot_sentinel_invalid",
            f"public.pilot_meta 哨兵不匹配：期望 {PILOT_META_EXPECTED!r}，实得 {meta!r}。",
        )

    present_rows = await conn.fetch(_CHECK_REQUIRED_TABLES_SQL, list(PILOT_REQUIRED_TABLES))
    present = {str(row["relname"]) for row in present_rows}
    missing = [name for name in PILOT_REQUIRED_TABLES if name not in present]
    if missing:
        raise PilotDbBoundaryError(
            "pilot_schema_incomplete",
            f"Pilot 数据库缺少同属主必需表：{missing}。",
        )
    return meta


async def assert_pilot_role_restricted(conn) -> None:
    """核验当前连接角色遵循最小权限原则，不能创建表、临时表或改写哨兵。"""
    await pin_search_path(conn)
    row = await conn.fetchrow(_CHECK_ROLE_PRIVS_SQL)
    if row is None:
        raise PilotDbBoundaryError(
            "pilot_role_overprivileged",
            "无法读取当前角色权限信息，拒绝继续。",
        )

    bad_flags = [
        name
        for name in (
            "rolsuper",
            "rolcreatedb",
            "rolcreaterole",
            "can_create_any_schema",
            "can_create_in_db",
            "can_temp_db",
            "can_write_meta",
        )
        if bool(row[name])
    ]
    truncate_count = await conn.fetchval(_COUNT_TRUNCATE_TABLES_SQL, list(PILOT_RESET_TABLES))
    if bad_flags or (truncate_count and int(truncate_count) > 0):
        raise PilotDbBoundaryError(
            "pilot_role_overprivileged",
            f"Pilot 运行角色权限过高（flags={bad_flags}, truncate_tables={truncate_count}）。",
        )


async def verify_business_catalog_fingerprint(conn) -> str:
    """核验活库 10 张业务表的目录指纹是否与 `CANONICAL_BUSINESS_CATALOG_SHA256` 一致。"""
    await pin_search_path(conn)
    live = await conn.fetchval(_BUSINESS_CATALOG_FINGERPRINT_SQL)
    if not isinstance(live, str) or not live:
        raise PilotDbBoundaryError(
            "business_catalog_drift",
            "无法读取业务表目录指纹（结果为空）。",
        )
    live_sha = hashlib.sha256(live.encode("utf-8")).hexdigest()
    if live_sha != CANONICAL_BUSINESS_CATALOG_SHA256:
        raise PilotDbBoundaryError(
            "business_catalog_drift",
            f"业务表目录指纹漂移：期望 {CANONICAL_BUSINESS_CATALOG_SHA256}，实得 {live_sha}。",
        )
    return live_sha


async def try_acquire_pilot_lock(conn) -> bool:
    """尝试获取 `PILOT_SESSION_LOCK_KEY` 会话咨询锁。"""
    return bool(
        await conn.fetchval("SELECT pg_catalog.pg_try_advisory_lock($1)", PILOT_SESSION_LOCK_KEY)
    )


async def release_pilot_lock(conn) -> bool:
    """释放 `PILOT_SESSION_LOCK_KEY` 会话咨询锁。"""
    return bool(
        await conn.fetchval("SELECT pg_catalog.pg_advisory_unlock($1)", PILOT_SESSION_LOCK_KEY)
    )


@asynccontextmanager
async def pilot_session_lock(conn) -> AsyncIterator[None]:
    """持有 `PILOT_SESSION_LOCK_KEY` 并在退出时释放，不掩盖已有异常。"""
    if not await try_acquire_pilot_lock(conn):
        raise PilotDbBoundaryError(
            "pilot_lock_busy",
            "另一个 Pilot 会话或重置操作正在持有 PILOT_SESSION_LOCK_KEY。",
        )
    pending: BaseException | None = None
    try:
        yield
    except BaseException as exc:
        pending = exc
        raise
    finally:
        await _unlock_or_note(conn, pending)


async def _unlock_or_note(conn, pending: BaseException | None) -> None:
    try:
        released = await release_pilot_lock(conn)
    except Exception as exc:
        if pending is None:
            raise PilotDbBoundaryError(
                "pilot_lock_release_failed",
                f"释放 PILOT_SESSION_LOCK_KEY 失败：{exc}",
            ) from exc
        pending.add_note(f"释放 PILOT_SESSION_LOCK_KEY 失败：{type(exc).__name__}: {exc}")
        return
    if not released and pending is None:
        raise PilotDbBoundaryError(
            "pilot_lock_release_failed",
            "释放 PILOT_SESSION_LOCK_KEY 返回 False。",
        )


async def reset_pilot_db_conn(admin_conn) -> None:
    """在已打开管理员连接上执行安全重置：先只读预检 -> 取锁 -> 事务复验 -> TRUNCATE。"""
    async with admin_conn.transaction(readonly=True):
        await assert_pilot_db(admin_conn)
    async with pilot_session_lock(admin_conn), admin_conn.transaction():
        await assert_pilot_db(admin_conn)
        await admin_conn.execute(_RESET_TRUNCATE_SQL)
        await admin_conn.execute("ALTER SEQUENCE public.sync_settled_seq RESTART WITH 1;")
        await admin_conn.execute("ALTER SEQUENCE public.sync_state_seq RESTART WITH 1;")


async def _close_conn_preserving(conn, pending: BaseException | None) -> None:
    try:
        await conn.close()
    except Exception as exc:
        if pending is None:
            raise
        pending.add_note(f"关闭数据库连接失败：{type(exc).__name__}: {exc}")


async def check_pilot_db(*, pilot_dsn: str | None = None) -> dict[str, str]:
    """连接受限 Pilot DSN，验证哨兵、受限角色与业务目录指纹。"""
    import asyncpg

    dsn = resolve_pilot_dsn(pilot_dsn)
    conn = await asyncpg.connect(dsn)
    pending: BaseException | None = None
    try:
        meta = await assert_pilot_db(conn)
        await assert_pilot_role_restricted(conn)
        await verify_business_catalog_fingerprint(conn)
        return meta
    except BaseException as exc:
        pending = exc
        raise
    finally:
        await _close_conn_preserving(conn, pending)


async def reset_pilot_db(*, pilot_admin_dsn: str | None = None) -> None:
    """连接管理员 DSN 并执行受哨兵与会话锁保护的 Pilot 库重置。"""
    import asyncpg

    dsn = resolve_pilot_admin_dsn(pilot_admin_dsn)
    conn = await asyncpg.connect(dsn)
    pending: BaseException | None = None
    try:
        await reset_pilot_db_conn(conn)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        await _close_conn_preserving(conn, pending)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Pilot PG 边界校验与重置工具")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_check = sub.add_parser("check", help="校验 Pilot 库哨兵、最小权限角色与业务表指纹")
    p_check.add_argument("--pilot-dsn", default=None)
    p_reset = sub.add_parser("reset", help="使用管理员连接重置 Pilot 业务表与 pilot_stock_source")
    p_reset.add_argument("--pilot-admin-dsn", default=None)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI 入口。"""
    import asyncio

    args = _build_parser().parse_args(list(argv) if argv is not None else None)
    try:
        if args.cmd == "check":
            asyncio.run(check_pilot_db(pilot_dsn=args.pilot_dsn))
            return 0
        asyncio.run(reset_pilot_db(pilot_admin_dsn=args.pilot_admin_dsn))
        return 0
    except PilotDbBoundaryError as exc:
        print(f"ERROR [{exc.code}]: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
