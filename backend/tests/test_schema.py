"""Validate backend/sql/schema.sql: PostgreSQL 15 syntax + expected AST objects.

Uses pglast (libpg_query bindings) so no Docker or daemon is required.
Production deployment validation (on NAS PostgreSQL) is Wave 1 B3 owner scope.
"""
from __future__ import annotations

import re
from pathlib import Path

import pglast
from pglast.ast import (
    Constraint,
    CreateStmt,
    IndexStmt,
)

SCHEMA_PATH = Path(__file__).parent.parent / "sql" / "schema.sql"


def _parse_schema() -> list:
    sql = SCHEMA_PATH.read_text(encoding="utf-8")
    return pglast.parse_sql(sql)


def test_schema_is_valid_postgres_syntax():
    """Schema must parse without error via libpg_query (same parser real Postgres uses)."""
    stmts = _parse_schema()
    assert len(stmts) > 0, "empty parse result"


def test_ten_tables_created():
    """Expect CREATE TABLE for 17 application tables including WP-B3 settled and WP-B4 state sync streams."""
    stmts = _parse_schema()
    table_names = {
        s.stmt.relation.relname
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
    }
    assert table_names == {
        "stocks",
        "klines",
        "training_sets",
        "stock_coverage",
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
    }, f"unexpected table set: {table_names}"


def test_training_sets_content_hash_char8_not_null():
    """training_sets.content_hash must be CHAR(8) NOT NULL."""
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    col = next(
        e for e in training_sets.tableElts
        if hasattr(e, "colname") and e.colname == "content_hash"
    )
    type_names = [n.sval for n in col.typeName.names]
    # pglast expresses CHAR(N) as pg_catalog.bpchar with typmods=[N]
    assert type_names[-1] in ("bpchar", "char"), f"content_hash type: {type_names}"
    typmods = col.typeName.typmods or ()
    assert len(typmods) == 1
    assert typmods[0].val.ival == 8, f"content_hash length: {typmods[0].val.ival}"
    not_null = any(
        getattr(c, "contype", None) is not None
        and c.contype == pglast.enums.ConstrType.CONSTR_NOTNULL
        for c in (col.constraints or ())
    )
    assert not_null, "content_hash must be NOT NULL"


def test_training_sets_has_uq_stock_start():
    """Table-level UNIQUE(stock_code, start_datetime) must be named uq_stock_start."""
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    table_constraints = [
        e for e in training_sets.tableElts if isinstance(e, Constraint)
    ]
    names = [c.conname for c in table_constraints if c.conname]
    assert "uq_stock_start" in names, f"constraints: {names}"


def test_training_sets_has_lease_columns():
    """Expect lease_id UUID / lease_expires_at TIMESTAMPTZ / reserved_at TIMESTAMPTZ."""
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    cols = {
        e.colname: [n.sval for n in e.typeName.names]
        for e in training_sets.tableElts
        if hasattr(e, "colname")
    }
    assert cols.get("lease_id", [])[-1:] == ["uuid"], f"lease_id: {cols.get('lease_id')}"
    assert cols.get("lease_expires_at", [])[-1:] == ["timestamptz"], cols.get("lease_expires_at")
    assert cols.get("reserved_at", [])[-1:] == ["timestamptz"], cols.get("reserved_at")


def test_training_sets_partial_indexes_exist():
    """idx_training_sets_lease (partial WHERE lease_id IS NOT NULL) + idx_training_sets_lease_expire."""
    stmts = _parse_schema()
    indexes = {
        s.stmt.idxname: s.stmt
        for s in stmts
        if isinstance(s.stmt, IndexStmt)
    }
    assert "idx_training_sets_lease" in indexes
    assert "idx_training_sets_lease_expire" in indexes
    assert "idx_klines_lookup" in indexes
    assert indexes["idx_training_sets_lease"].whereClause is not None, \
        "idx_training_sets_lease must be partial (WHERE lease_id IS NOT NULL)"
    assert indexes["idx_training_sets_lease_expire"].whereClause is not None, \
        "idx_training_sets_lease_expire must be partial (WHERE status='reserved')"


def test_klines_unique_stock_period_datetime():
    """klines needs UNIQUE(stock_code, period, datetime) (inline table constraint)."""
    stmts = _parse_schema()
    klines = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt) and s.stmt.relation.relname == "klines"
    )
    uniques = [
        c for c in klines.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_UNIQUE
    ]
    found = False
    for c in uniques:
        keys = [k.sval for k in (c.keys or ())]
        if set(keys) == {"stock_code", "period", "datetime"}:
            found = True
            break
    assert found, "klines UNIQUE(stock_code, period, datetime) missing"


def test_training_sets_has_required_check_constraints():
    """v1.4 M0.1 runtime invariants (codex round 8): three CHECK constraints by name."""
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    checks = [
        c for c in training_sets.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK
    ]
    names = {c.conname for c in checks if c.conname}
    required = {
        "ck_content_hash_crc32_lowercase",
        "ck_status_enum",
        "ck_training_sets_file_path_relative",
        "ck_lease_state_invariant",
    }
    missing = required - names
    assert not missing, f"missing CHECK constraints: {missing}; got {names}"


def test_training_sets_file_path_relative_check_ast():
    """schema.sql ck_training_sets_file_path_relative AST: case-sensitive ~ + .. + len <= 255."""
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    check = next(
        c for c in training_sets.tableElts
        if isinstance(c, Constraint)
        and c.contype == pglast.enums.ConstrType.CONSTR_CHECK
        and c.conname == "ck_training_sets_file_path_relative"
    )
    expr = check.raw_expr
    assert isinstance(expr, pglast.ast.BoolExpr)
    assert expr.boolop == pglast.enums.BoolExprType.AND_EXPR
    assert len(expr.args) == 3

    def _is_file_path_col(node) -> bool:
        fields = list(getattr(node, "fields", None) or ())
        return (
            node.__class__.__name__ == "ColumnRef"
            and len(fields) == 1
            and hasattr(fields[0], "sval")
            and fields[0].sval == "file_path"
        )

    def _str_const(node) -> str | None:
        if (
            node.__class__.__name__ == "A_Const"
            and not getattr(node, "isnull", False)
            and node.val.__class__.__name__ == "String"
        ):
            return str(node.val.sval)
        return None

    def _int_const(node) -> int | None:
        if (
            node.__class__.__name__ == "A_Const"
            and not getattr(node, "isnull", False)
            and node.val.__class__.__name__ == "Integer"
        ):
            return int(node.val.ival)
        return None

    regex_matches: list[tuple[str, str]] = []
    position_matches: list[tuple[str, int]] = []
    char_len_matches: list[tuple[str, int]] = []

    expected_regex = r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$"
    for arg in expr.args:
        assert arg.__class__.__name__ == "A_Expr", f"unexpected conjunct AST node: {arg!r}"
        assert arg.kind == pglast.enums.A_Expr_Kind.AEXPR_OP, (
            f"unexpected A_Expr.kind for conjunct: {arg.kind!r}"
        )
        raw_ops = list(arg.name or ())
        assert len(raw_ops) == 1 and hasattr(raw_ops[0], "sval"), (
            f"unexpected operator list: {raw_ops!r}"
        )
        op = raw_ops[0].sval
        lexpr = arg.lexpr
        rexpr = arg.rexpr
        if _is_file_path_col(lexpr) and "~" in op:
            sval = _str_const(rexpr)
            assert sval is not None
            regex_matches.append((op, sval))
        elif lexpr.__class__.__name__ == "FuncCall":
            raw_fname = list(lexpr.funcname or ())
            assert raw_fname and all(hasattr(n, "sval") for n in raw_fname), (
                f"unexpected funcname nodes: {raw_fname!r}"
            )
            fname_parts = [n.sval for n in raw_fname]
            assert not getattr(lexpr, "agg_distinct", False)
            assert not getattr(lexpr, "agg_star", False)
            assert not getattr(lexpr, "func_variadic", False)
            assert getattr(lexpr, "over", None) is None
            assert getattr(lexpr, "agg_filter", None) is None
            assert not getattr(lexpr, "agg_within_group", False)
            assert not getattr(lexpr, "agg_order", None)
            fargs = list(lexpr.args or ())
            if (
                op == "="
                and fname_parts == ["pg_catalog", "position"]
                and len(fargs) == 2
                and _is_file_path_col(fargs[0])
                and _str_const(fargs[1]) == ".."
                and _int_const(rexpr) == 0
            ):
                position_matches.append((op, 0))
            elif (
                op == "<="
                and fname_parts in (["char_length"], ["pg_catalog", "char_length"])
                and len(fargs) == 1
                and _is_file_path_col(fargs[0])
                and _int_const(rexpr) == 255
            ):
                char_len_matches.append((op, 255))

    assert regex_matches == [("~", expected_regex)], (
        f"ck_training_sets_file_path_relative regex AST mismatch: {regex_matches!r}"
    )
    assert position_matches == [("=", 0)], (
        f"ck_training_sets_file_path_relative position AST mismatch: {position_matches!r}"
    )
    assert char_len_matches == [("<=", 255)], (
        f"ck_training_sets_file_path_relative char_length AST mismatch: {char_len_matches!r}"
    )


# ---- Plan 2a：D1 DDL（OHLC DOUBLE / file_path TEXT / stock_coverage）----

def _column_type_names(table: str) -> dict:
    """表名 → {列名: 小写类型名}（pglast AST，TypeName.names 末段即类型名）。"""
    stmts = _parse_schema()
    create = next(
        s.stmt for s in stmts
        if isinstance(s.stmt, CreateStmt) and s.stmt.relation.relname == table
    )
    out = {}
    for elt in create.tableElts:
        colname = getattr(elt, "colname", None)
        typename = getattr(elt, "typeName", None)
        if colname and typename is not None:
            out[colname] = typename.names[-1].sval.lower()
    return out


def test_klines_ohlc_are_double_precision():
    """D1：前复权 float64 全精度入库；DECIMAL(10,2) 会压塌老 K 线。"""
    cols = _column_type_names("klines")
    for c in ("open", "high", "low", "close"):
        assert cols[c] == "float8", f"klines.{c} 期望 double precision，实为 {cols[c]}"


def test_klines_amount_and_indicators_stay_decimal():
    """D1 明确只改价格列；amount/指标列不变（改了就是超范围 DDL）。"""
    cols = _column_type_names("klines")
    assert cols["amount"] == "numeric"
    for c in ("ma66", "boll_upper", "boll_mid", "boll_lower",
              "macd_diff", "macd_dea", "macd_bar"):
        assert cols[c] == "numeric", f"klines.{c} 不应被改动"


def test_klines_ticket_index_column_retained():
    """D3/R12-F1：ticket_index 只停写、列必须保留（删列 = 不可逆迁移违规）。"""
    cols = _column_type_names("klines")
    assert "ticket_index" in cols, "ticket_index 列被删了——违反 m01 不可逆迁移禁令"


def test_training_sets_file_path_is_text():
    """R16-F2：绝对路径任意长，VARCHAR(255) 会让登记 INSERT 失败留 orphan。"""
    cols = _column_type_names("training_sets")
    assert cols["file_path"] == "text", f"file_path 期望 text，实为 {cols['file_path']}"


def test_stock_coverage_table_columns():
    """D11：B1 写 / B2 读的覆盖契约表五列。"""
    cols = _column_type_names("stock_coverage")
    assert set(cols) == {"stock_code", "dense_1m_start_date", "dense_1m_end_date",
                         "dropped_1m_dates", "dense_day_count"}
    assert cols["dropped_1m_dates"] == "jsonb", "须为 JSONB 以便 DB 层校验数组类型"


def test_stock_coverage_has_integrity_checks():
    """codex PF2-R2-F1：坏覆盖行会让 B2 reader 抛非-Skip 异常、中止整轮 sweep。
    约束必须在 DB 层可执行，不能只靠 reader 兜底。"""
    # 同 PF2-R3-F2：schema.sql 也用多空格对齐（`dense_1m_end_date   DATE NOT NULL`），
    # 必须先压平空白再子串断言，否则本测必挂。需在本文件顶部加 `import re`。
    sql = re.sub(r"\s+", " ", re.sub(r"--[^\n]*", " ",
                 SCHEMA_PATH.read_text(encoding="utf-8"))).lower()
    seg = sql.split("create table if not exists stock_coverage")[1].split(");")[0]
    assert "jsonb_typeof(dropped_1m_dates) = 'array'" in seg, "缺 dropped 数组类型检查"
    assert "dense_1m_start_date <= dense_1m_end_date" in seg, "缺覆盖带非反向检查"
    assert "dense_day_count >= 0" in seg, "缺计数非负检查"
    for col in ("dense_1m_start_date", "dense_1m_end_date", "dense_day_count"):
        assert f"{col} date not null" in seg or f"{col} integer not null" in seg, \
            f"{col} 应为 NOT NULL"


def test_klines_has_price_integrity_checks():
    """codex R3-F1：fresh baseline 与 migration 后的形状必须一致——
    新建库同样要带价格有限性/正数/顺序约束，否则两条路径建出的库形状会漂移。"""
    sql = re.sub(r"\s+", " ", re.sub(r"--[^\n]*", " ",
                 SCHEMA_PATH.read_text(encoding="utf-8"))).lower()
    seg = sql.split("create table if not exists klines")[1].split("create table")[0]
    assert "ck_klines_price_finite_positive" in seg
    assert "ck_klines_price_ordering" in seg
    # 逐列断言，理由同 test_migrations 内同名检查（弱子串断言挡不住漏列）
    for col in ("open", "high", "low", "close"):
        assert f"{col} > 0" in seg, f"{col} 缺正数约束"
        assert f"{col} <> 'nan'::double precision" in seg, f"{col} 缺 NaN 排除"
        assert f"{col} <> 'infinity'::double precision" in seg, f"{col} 缺 Infinity 排除"
    assert "greatest(open, close)" in seg
    assert "least(open, close)" in seg


def test_training_sets_schema_version_has_no_default():
    """TS1-R1 的核心契约：`schema_version` **刻意不设默认值**。

    为什么必须有东西钉死它：有 `DEFAULT 1` 时，漏填该列的 INSERT 会被 PostgreSQL
    静默补成 1 —— 第 2 代产物被标成第 1 代，而写入方毫无察觉。去掉默认值 + 保留
    NOT NULL ⇒ 漏填当场报 `violates not-null constraint`（fail-closed）。
    这条测试防的是「以后有人为了方便又把默认值加回来」。
    """
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    col = next(
        e for e in training_sets.tableElts
        if hasattr(e, "colname") and e.colname == "schema_version"
    )
    defaults = [
        c for c in (col.constraints or ())
        if getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_DEFAULT
    ]
    assert not defaults, (
        "training_sets.schema_version 不得有 DEFAULT —— 漏填必须当场失败，"
        f"不能被静默标成第 1 代；实际解析到 {len(defaults)} 个默认值约束")


def test_training_sets_schema_version_is_still_not_null():
    """⚠️ 与上一条是**一对**，缺一不可。

    去掉 DEFAULT 的 fail-closed 效果**完全依赖** NOT NULL 还在：
    只去默认值、同时把 NOT NULL 也去掉，漏填会安静地写成 NULL —— 那比写成 1 更糟
    （下游 reader 拿到 NULL 不是「错的代号」而是「没有代号」）。
    这条测试把「两个条件同时成立」钉住，而不是只钉一半。
    """
    stmts = _parse_schema()
    training_sets = next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt)
        and s.stmt.relation.relname == "training_sets"
    )
    col = next(
        e for e in training_sets.tableElts
        if hasattr(e, "colname") and e.colname == "schema_version"
    )
    not_null = any(
        getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_NOTNULL
        for c in (col.constraints or ())
    )
    assert not_null, "schema_version 必须保留 NOT NULL，否则漏填会写成 NULL"


def test_p6b_snapshot_records_the_actual_schema_md5():
    """P6b 硬门文件头注释里记着 `schema.sql md5 = …`，本测试钉它与实际 md5 相等。

    ⚠️ 这条漏是 TS1-R1 查出来的：在本片之前，那个 md5 **只活在注释里，没有任何
    测试钉它**（`git grep` 该 md5 只命中注释本身一处）⇒ 谁改了 schema.sql 却忘记
    重新生成 P6b 快照，**不会有任何东西变红**，而症状要等到 NAS 部署跑 P6b
    那一刻才出现（而且长得像「部署坏了」而不是「快照过期」）。
    本片恰好要改 schema.sql，是封这条漏的自然时机。
    """
    import hashlib
    actual = hashlib.md5(SCHEMA_PATH.read_bytes()).hexdigest()
    gate = (Path(__file__).parent.parent.parent / "docs" / "runbooks"
            / "2026-08-24-qmt-nas-p6b-schema-shape-check.sql")
    text = gate.read_text(encoding="utf-8")
    # ⚠️ 判据先算成一个布尔量再断言。直接写 `assert f"…" in text, …` 时，
    #    pytest 的断言改写会把 `text` 整个打进失败信息 —— 实测那是**整份闸门文件**
    #    （数百行 SQL），真正有用的那两行 md5 被埋在里面看不见。
    recorded = f"schema.sql md5 = {actual}" in text
    assert recorded, (
        f"P6b 快照文件头注释里记的 md5 与 schema.sql 实际 md5 不符。\n"
        f"  实际 md5：{actual}\n"
        f"  改了 schema.sql 就必须重新生成 {gate.name} 并同步这一行。")


# ---- P0-2：public.user_training_sets 多租户租约表 AST 守卫 ----

def _get_create_stmt(table: str) -> CreateStmt:
    stmts = _parse_schema()
    return next(
        s.stmt
        for s in stmts
        if isinstance(s.stmt, CreateStmt) and s.stmt.relation.relname == table
    )


def test_user_training_sets_columns_types_and_nullability():
    """user_training_sets 须具备 8 列、准确类型与 NOT NULL / DEFAULT 约束。"""
    tbl = _get_create_stmt("user_training_sets")
    cols = {
        e.colname: e
        for e in tbl.tableElts
        if hasattr(e, "colname")
    }
    assert set(cols) == {
        "user_id",
        "training_set_id",
        "status",
        "lease_id",
        "leased_at",
        "lease_expires_at",
        "completed_at",
        "updated_at",
    }

    expected_types = {
        "user_id": "text",
        "training_set_id": "int4",
        "status": "varchar",
        "lease_id": "uuid",
        "leased_at": "timestamptz",
        "lease_expires_at": "timestamptz",
        "completed_at": "timestamptz",
        "updated_at": "timestamptz",
    }
    for colname, want_type in expected_types.items():
        actual_type = cols[colname].typeName.names[-1].sval.lower()
        assert actual_type == want_type, f"user_training_sets.{colname}: {actual_type} != {want_type}"

    status_mods = cols["status"].typeName.typmods or ()
    assert len(status_mods) == 1 and status_mods[0].val.ival == 16, "status 须为 VARCHAR(16)"

    for colname in (
        "user_id",
        "training_set_id",
        "status",
        "lease_id",
        "leased_at",
        "lease_expires_at",
        "updated_at",
    ):
        has_not_null = any(
            getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_NOTNULL
            for c in (cols[colname].constraints or ())
        )
        assert has_not_null, f"user_training_sets.{colname} 须为 NOT NULL"

    completed_not_null = any(
        getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_NOTNULL
        for c in (cols["completed_at"].constraints or ())
    )
    assert not completed_not_null, "user_training_sets.completed_at 须允许为 NULL"

    updated_defaults = [
        c
        for c in (cols["updated_at"].constraints or ())
        if getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_DEFAULT
    ]
    assert len(updated_defaults) == 1, "user_training_sets.updated_at 须有 DEFAULT NOW()"
    assert updated_defaults[0].raw_expr.__class__.__name__ == "FuncCall"
    assert [n.sval.lower() for n in updated_defaults[0].raw_expr.funcname][-1] == "now"


def test_user_training_sets_primary_key_and_restrict_fk():
    """PK (user_id, training_set_id) 与 REFERENCES public.training_sets(id) ON DELETE RESTRICT。"""
    tbl = _get_create_stmt("user_training_sets")
    pks = [
        c
        for c in tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_PRIMARY
    ]
    assert len(pks) == 1, f"expected 1 PK on user_training_sets, got {len(pks)}"
    assert [k.sval for k in (pks[0].keys or ())] == ["user_id", "training_set_id"]

    fks = [
        c
        for c in tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_FOREIGN
    ]
    for elt in tbl.tableElts:
        if hasattr(elt, "colname") and elt.colname == "training_set_id":
            for c in (elt.constraints or ()):
                if getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_FOREIGN:
                    fks.append(c)

    assert len(fks) == 1, f"expected 1 FK on user_training_sets.training_set_id, got {len(fks)}"
    fk = fks[0]
    assert fk.pktable is not None and fk.pktable.relname == "training_sets"
    assert [a.sval for a in (fk.pk_attrs or ())] == ["id"]
    assert fk.fk_del_action == "r", f"FK must use ON DELETE RESTRICT ('r'), got {fk.fk_del_action!r}"


def test_user_training_sets_check_constraints_ast():
    """user_training_sets 须具备 4 条命名 CHECK 约束与准确表达式 AST。"""
    import pglast.stream

    tbl = _get_create_stmt("user_training_sets")
    checks = {
        c.conname: c
        for c in tbl.tableElts
        if isinstance(c, Constraint)
        and c.contype == pglast.enums.ConstrType.CONSTR_CHECK
        and c.conname
    }
    expected_names = {
        "ck_user_training_sets_user_id",
        "ck_user_training_sets_status",
        "ck_user_training_sets_time_order",
        "ck_user_training_sets_state_invariant",
    }
    assert expected_names <= set(checks), f"missing CHECKs: {expected_names - set(checks)}"

    # 1) ck_user_training_sets_user_id: user_id ~ '^[A-Za-z0-9._:@-]{1,128}$'
    uid_expr = checks["ck_user_training_sets_user_id"].raw_expr
    assert uid_expr.__class__.__name__ == "A_Expr"
    assert [n.sval for n in (uid_expr.name or ())] == ["~"]
    assert [f.sval for f in uid_expr.lexpr.fields] == ["user_id"]
    assert uid_expr.rexpr.val.sval == r"^[A-Za-z0-9._:@-]{1,128}$"

    # 2) ck_user_training_sets_status
    status_sql = pglast.stream.RawStream()(checks["ck_user_training_sets_status"].raw_expr).lower()
    assert "status in ('reserved', 'sent', 'completed')" in status_sql

    # 3) ck_user_training_sets_time_order
    time_sql = pglast.stream.RawStream()(checks["ck_user_training_sets_time_order"].raw_expr).lower()
    assert time_sql == "lease_expires_at >= leased_at"

    # 4) ck_user_training_sets_state_invariant
    inv_sql = re.sub(
        r"\s+",
        " ",
        pglast.stream.RawStream()(checks["ck_user_training_sets_state_invariant"].raw_expr).lower(),
    )
    assert "status in ('reserved', 'sent')" in inv_sql
    assert "completed_at is null" in inv_sql
    assert "status = 'completed'" in inv_sql
    assert "completed_at is not null" in inv_sql


def test_user_training_sets_indexes():
    """user_training_sets 须具备 lease_expire 部分索引与 user_status / training_set_id 索引。"""
    import pglast.stream

    stmts = _parse_schema()
    indexes = {
        s.stmt.idxname: s.stmt
        for s in stmts
        if isinstance(s.stmt, IndexStmt)
    }
    for name in (
        "idx_user_training_sets_lease_expire",
        "idx_user_training_sets_user_status",
        "idx_user_training_sets_training_set_id",
    ):
        assert name in indexes, f"missing index {name}"
        assert indexes[name].relation.relname == "user_training_sets"

    expire_idx = indexes["idx_user_training_sets_lease_expire"]
    assert [p.name for p in expire_idx.indexParams] == ["lease_expires_at"]
    assert expire_idx.whereClause is not None
    assert "status = 'reserved'" in pglast.stream.RawStream()(expire_idx.whereClause).lower()

    user_status_idx = indexes["idx_user_training_sets_user_status"]
    assert [p.name for p in user_status_idx.indexParams] == [
        "user_id",
        "status",
        "lease_expires_at",
    ]
    assert user_status_idx.whereClause is None

    ts_id_idx = indexes["idx_user_training_sets_training_set_id"]
    assert [p.name for p in ts_id_idx.indexParams] == ["training_set_id"]
    assert ts_id_idx.whereClause is None


# ---- WP-B1：public.users 与 public.refresh_tokens AST 守卫 ----


def test_users_table_columns_constraints_and_indexes():
    """public.users 须具备 18 列、10 条命名 CHECK 约束与部分小写唯一邮箱索引。"""
    import pglast.stream

    tbl = _get_create_stmt("users")
    cols = {e.colname: e for e in tbl.tableElts if hasattr(e, "colname")}
    assert set(cols) == {
        "user_id",
        "email",
        "password_hash",
        "display_name",
        "status",
        "created_at",
        "updated_at",
        "sync_payload_bytes",
        "sync_live_epochs",
        "sync_total_epochs",
        "sync_live_records",
        "sync_deleted_records",
        "sync_live_trade_ops",
        "sync_deleted_trade_ops",
        "settled_seq_watermark",
        "sync_live_review_archives",
        "sync_total_review_archives",
        "state_seq_watermark",
    }
    checks = {
        c.conname: pglast.stream.RawStream()(c.raw_expr)
        for c in tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert set(checks) == {
        "ck_users_user_id",
        "ck_users_email_normalized",
        "ck_users_password_hash_nonempty",
        "ck_users_email_password_pair",
        "ck_users_display_name_len",
        "ck_users_status",
        "ck_users_sync_settled_nonneg",
        "ck_users_sync_epochs_total_ge_live",
        "ck_users_sync_state_nonneg",
        "ck_users_sync_archives_total_ge_live",
    }
    assert "^usr_[0-9a-f]{32}$" in checks["ck_users_user_id"]
    assert "email IS NULL" in checks["ck_users_email_normalized"]
    assert "password_hash IS NULL" in checks["ck_users_password_hash_nonempty"]

    stmts = _parse_schema()
    indexes = {s.stmt.idxname: s.stmt for s in stmts if isinstance(s.stmt, IndexStmt)}
    assert "uq_users_email_lower" in indexes
    uq_idx = indexes["uq_users_email_lower"]
    assert uq_idx.relation.relname == "users"
    assert uq_idx.unique is True
    assert uq_idx.whereClause is not None
    assert "email is not null" in pglast.stream.RawStream()(uq_idx.whereClause).lower()


def test_refresh_tokens_table_columns_constraints_and_indexes():
    """public.refresh_tokens 须具备 9 列、ON DELETE CASCADE 外键、5 CHECK 与 3 二级索引。"""
    import pglast.stream

    tbl = _get_create_stmt("refresh_tokens")
    cols = {e.colname: e for e in tbl.tableElts if hasattr(e, "colname")}
    assert set(cols) == {
        "token_hash",
        "user_id",
        "family_id",
        "device_info",
        "auth_time",
        "expires_at",
        "revoked_at",
        "replaced_by_hash",
        "created_at",
    }
    fks = [
        c
        for elt in tbl.tableElts
        if hasattr(elt, "colname") and elt.colname == "user_id"
        for c in (elt.constraints or ())
        if getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_FOREIGN
    ]
    assert len(fks) == 1
    assert fks[0].pktable is not None and fks[0].pktable.relname == "users"
    assert fks[0].fk_del_action == "c"

    checks = {
        c.conname
        for c in tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert checks == {
        "ck_refresh_tokens_hash_hex",
        "ck_refresh_tokens_device_info_len",
        "ck_refresh_tokens_time_order",
        "ck_refresh_tokens_replaced_hash",
        "ck_refresh_tokens_replaced_implies_revoked",
    }

    stmts = _parse_schema()
    indexes = {s.stmt.idxname: s.stmt for s in stmts if isinstance(s.stmt, IndexStmt)}
    for name in (
        "idx_refresh_tokens_user_id",
        "idx_refresh_tokens_family_id",
        "idx_refresh_tokens_expires_at",
    ):
        assert name in indexes
        assert indexes[name].relation.relname == "refresh_tokens"
    exp_idx = indexes["idx_refresh_tokens_expires_at"]
    assert exp_idx.whereClause is not None
    assert "revoked_at is null" in pglast.stream.RawStream()(exp_idx.whereClause).lower()


def test_apple_auth_and_outbox_tables_columns_constraints_and_indexes():
    """WP-B2 三张新表与 JSONB 校验函数须与 Spec §2.1–2.2 完全匹配。"""
    import pglast.stream

    schema_text = SCHEMA_PATH.read_text(encoding="utf-8")
    assert "CREATE OR REPLACE FUNCTION public.is_valid_apple_revocation_credentials(creds jsonb)" in schema_text

    ui_tbl = _get_create_stmt("user_identities")
    ui_cols = {e.colname for e in ui_tbl.tableElts if hasattr(e, "colname")}
    assert ui_cols == {
        "id",
        "user_id",
        "provider",
        "provider_subject",
        "email",
        "revocation_credentials",
        "created_at",
        "updated_at",
    }
    ui_checks = {
        c.conname
        for c in ui_tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert ui_checks == {
        "ck_user_identities_provider",
        "ck_user_identities_subject_nonempty",
        "ck_user_identities_email_normalized",
        "ck_user_identities_revocation_credentials",
    }
    ui_uniques = {
        c.conname
        for c in ui_tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_UNIQUE and c.conname
    }
    assert ui_uniques == {
        "uq_user_identities_provider_subject",
        "uq_user_identities_user_provider",
    }

    ch_tbl = _get_create_stmt("apple_auth_challenges")
    ch_cols = {e.colname for e in ch_tbl.tableElts if hasattr(e, "colname")}
    assert ch_cols == {"nonce_hash", "purpose", "user_id", "expires_at", "consumed_at", "created_at"}
    ch_checks = {
        c.conname
        for c in ch_tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert ch_checks == {
        "ck_apple_challenges_hash_hex",
        "ck_apple_challenges_purpose",
        "ck_apple_challenges_purpose_user",
        "ck_apple_challenges_time_order",
    }

    ob_tbl = _get_create_stmt("apple_revocation_outbox")
    ob_cols = {e.colname for e in ob_tbl.tableElts if hasattr(e, "colname")}
    assert ob_cols == {
        "id",
        "user_id",
        "provider",
        "apple_client_id",
        "token_ciphertext",
        "status",
        "attempt_count",
        "lease_token",
        "lease_expires_at",
        "next_retry_at",
        "last_http_status",
        "last_error_code",
        "created_at",
        "updated_at",
    }
    ob_fks = [
        c
        for elt in ob_tbl.tableElts
        if hasattr(elt, "colname")
        for c in (elt.constraints or ())
        if getattr(c, "contype", None) == pglast.enums.ConstrType.CONSTR_FOREIGN
    ]
    assert ob_fks == []
    ob_uniques = [
        elt
        for elt in ob_tbl.tableElts
        if isinstance(elt, Constraint) and elt.contype == pglast.enums.ConstrType.CONSTR_UNIQUE
    ]
    assert ob_uniques == []

    stmts = _parse_schema()
    indexes = {s.stmt.idxname: s.stmt for s in stmts if isinstance(s.stmt, IndexStmt)}
    for idx_name in (
        "idx_user_identities_user_id",
        "idx_apple_auth_challenges_expires_at",
        "idx_apple_auth_challenges_user_id",
        "idx_apple_revocation_outbox_due",
    ):
        assert idx_name in indexes
    assert "pending_retry" in pglast.stream.RawStream()(indexes["idx_apple_revocation_outbox_due"].whereClause)


def test_p6b_snapshot_covers_ten_tables():
    """P6b 硬门快照必须同步覆盖 10 张应用表。"""
    gate = (
        Path(__file__).parent.parent.parent
        / "docs"
        / "runbooks"
        / "2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
    )
    text = gate.read_text(encoding="utf-8")
    assert "P6b GATE PASS:" in text
    assert "'user_identities'" in text and "'apple_auth_challenges'" in text and "'apple_revocation_outbox'" in text
    assert "relpersistence <> 'p'" in text


def test_sync_settled_stream_tables_sequence_and_users_columns():
    """WP-B3：schema.sql 须精确定义 A 路 4 张同步表、sync_settled_seq 序列与 users 8 个 A 路列。"""
    from pglast.ast import CreateSeqStmt

    stmts = _parse_schema()
    create_tables = [s.stmt.relation.relname for s in stmts if isinstance(s.stmt, CreateStmt)]
    assert len(create_tables) == 17, f"schema.sql 应用表须恰好 17 张: {create_tables!r}"
    for tbl in (
        "sync_training_epochs",
        "sync_training_records",
        "sync_trade_operations",
        "sync_deleted_identities",
    ):
        assert tbl in create_tables, f"schema.sql 缺少 {tbl}"

    seqs = [s.stmt.sequence.relname for s in stmts if isinstance(s.stmt, CreateSeqStmt)]
    assert "sync_settled_seq" in seqs, f"schema.sql 缺少 sync_settled_seq: {seqs!r}"

    users_tbl = _get_create_stmt("users")
    users_cols = {e.colname for e in users_tbl.tableElts if hasattr(e, "colname")}
    for col in (
        "sync_payload_bytes",
        "sync_live_epochs",
        "sync_total_epochs",
        "sync_live_records",
        "sync_deleted_records",
        "sync_live_trade_ops",
        "sync_deleted_trade_ops",
        "settled_seq_watermark",
    ):
        assert col in users_cols, f"users 缺少 {col}"
    users_checks = {
        c.conname
        for c in users_tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert {
        "ck_users_sync_settled_nonneg",
        "ck_users_sync_epochs_total_ge_live",
    } <= users_checks


def test_sync_state_stream_tables_sequence_and_users_columns():
    """WP-B4：schema.sql 须精确定义 B 路 3 张表、sync_state_seq 序列与 users 3 个 B 路列。"""
    from pglast.ast import CreateSeqStmt

    stmts = _parse_schema()
    create_tables = [s.stmt.relation.relname for s in stmts if isinstance(s.stmt, CreateStmt)]
    assert len(create_tables) == 17, f"schema.sql 应用表须恰好 17 张: {create_tables!r}"
    for tbl in (
        "sync_user_settings",
        "sync_review_archives",
        "sync_pending_states",
    ):
        assert tbl in create_tables, f"schema.sql 缺少 {tbl}"

    seqs = [s.stmt.sequence.relname for s in stmts if isinstance(s.stmt, CreateSeqStmt)]
    assert "sync_state_seq" in seqs, f"schema.sql 缺少 sync_state_seq: {seqs!r}"

    users_tbl = _get_create_stmt("users")
    users_cols = {e.colname for e in users_tbl.tableElts if hasattr(e, "colname")}
    for col in (
        "sync_live_review_archives",
        "sync_total_review_archives",
        "state_seq_watermark",
    ):
        assert col in users_cols, f"users 缺少 {col}"
    users_checks = {
        c.conname
        for c in users_tbl.tableElts
        if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
    }
    assert {
        "ck_users_sync_state_nonneg",
        "ck_users_sync_archives_total_ge_live",
    } <= users_checks

    def _all_checks(tbl: CreateStmt) -> set[str]:
        table_level = {
            c.conname
            for c in tbl.tableElts
            if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
        }
        col_level = {
            c.conname
            for elt in tbl.tableElts
            if hasattr(elt, "colname")
            for c in (elt.constraints or ())
            if isinstance(c, Constraint) and c.contype == pglast.enums.ConstrType.CONSTR_CHECK and c.conname
        }
        return table_level | col_level

    settings_tbl = _get_create_stmt("sync_user_settings")
    settings_cols = {e.colname for e in settings_tbl.tableElts if hasattr(e, "colname")}
    assert settings_cols == {"user_id", "version", "state_seq", "payload", "payload_bytes", "updated_at"}
    assert {
        "ck_sync_user_settings_version",
        "ck_sync_user_settings_state_seq",
        "ck_sync_user_settings_payload_obj",
        "ck_sync_user_settings_payload_bytes",
    } <= _all_checks(settings_tbl)

    archives_tbl = _get_create_stmt("sync_review_archives")
    archives_cols = {e.colname for e in archives_tbl.tableElts if hasattr(e, "colname")}
    assert archives_cols == {
        "user_id", "archive_id", "version", "state_seq", "payload", "payload_bytes",
        "created_at", "updated_at", "deleted_at",
    }
    assert {
        "ck_sync_review_archives_version",
        "ck_sync_review_archives_state_seq",
        "ck_sync_review_archives_payload_bytes",
        "ck_sync_review_archives_tombstone_state",
    } <= _all_checks(archives_tbl)

    pending_tbl = _get_create_stmt("sync_pending_states")
    pending_cols = {e.colname for e in pending_tbl.tableElts if hasattr(e, "colname")}
    assert pending_cols == {
        "user_id", "slot", "version", "state_seq", "payload",
        "training_set_filename", "training_set_schema_version", "payload_bytes", "updated_at",
    }
    assert {
        "ck_sync_pending_states_slot",
        "ck_sync_pending_states_version",
        "ck_sync_pending_states_state_seq",
        "ck_sync_pending_states_payload_bytes",
        "ck_sync_pending_states_triple",
    } <= _all_checks(pending_tbl)

    indexes = {s.stmt.idxname for s in stmts if isinstance(s.stmt, IndexStmt)}
    assert {
        "idx_sync_user_settings_seq",
        "idx_sync_review_archives_user_seq",
        "idx_sync_review_archives_live",
        "idx_sync_pending_states_user_seq",
    } <= indexes


def test_p6b_snapshot_covers_fourteen_tables():
    """P6b 硬门快照在 0010 合入后必须覆盖全部 14 张应用表。"""
    gate = (
        Path(__file__).parent.parent.parent
        / "docs"
        / "runbooks"
        / "2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
    )
    text = gate.read_text(encoding="utf-8")
    for tbl in (
        "'sync_training_epochs'",
        "'sync_training_records'",
        "'sync_trade_operations'",
        "'sync_deleted_identities'",
    ):
        assert tbl in text, f"P6b 快照缺少 {tbl}"


def test_p6b_snapshot_covers_seventeen_tables():
    """P6b 硬门快照在 0011 合入后必须覆盖全部 17 张应用表及 332 校验项。"""
    gate = (
        Path(__file__).parent.parent.parent
        / "docs"
        / "runbooks"
        / "2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
    )
    text = gate.read_text(encoding="utf-8")
    for tbl in (
        "'sync_user_settings'",
        "'sync_review_archives'",
        "'sync_pending_states'",
    ):
        assert tbl in text, f"P6b 快照缺少 {tbl}"
    assert "P6b GATE PASS: 165 列 + 119 约束（含主键/外键）+ 48 索引" in text
    assert "IF n_pass <> 332 THEN" in text
