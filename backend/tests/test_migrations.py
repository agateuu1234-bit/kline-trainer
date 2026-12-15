"""Validate backend/sql/migrations/*/{forward,rollback}.sql.

用 pglast（libpg_query 绑定）静态解析，不需要 Docker 或 PG daemon——与
test_schema.py 同约定；真库前向迁移验证属 B3/NAS owner scope。
"""
from __future__ import annotations

import os
import re
from pathlib import Path

import pglast
from pglast.ast import AlterTableStmt, CommentStmt, Constraint, CreateStmt, DropStmt, IndexStmt, InsertStmt, LockStmt, UpdateStmt
from pglast.enums import AlterTableType, ConstrType, LockClauseStrength, ObjectType, TransactionStmtKind
from pglast.visitors import Visitor

MIGRATIONS_DIR = Path(__file__).parent.parent / "sql" / "migrations"
MIG_0004 = MIGRATIONS_DIR / "0004_qmt_price_double_and_coverage"
MIG_0005 = MIGRATIONS_DIR / "0005_schema_version_fail_closed"
MIG_0006 = MIGRATIONS_DIR / "0006_training_sets_relative_file_path"
MIG_0007 = MIGRATIONS_DIR / "0007_multi_tenant_user_training_sets"
MIG_0008 = MIGRATIONS_DIR / "0008_auth_core"
MIG_0009 = MIGRATIONS_DIR / "0009_apple_auth_and_outbox"


def _sql_normalized(path: Path) -> str:
    """去 `--` 行注释 + 压平空白 + 转小写，供子串断言用。

    codex PF2-R3-F2：直接对原文做子串断言必挂——(a) 本仓 SQL 用多空格对齐
    （`ALTER COLUMN open  TYPE ...`），单空格 pattern 匹配不上；(b) 注释里出现的
    `ticket_index` 会让「不得含该词」的断言误判。正是
    feedback_acceptance_grep_anchoring 记的「注释子串误判」坑。
    （本仓 migration SQL 不含带 `--` 的字符串字面量，去注释安全。）"""
    text = re.sub(r"--[^\n]*", " ", path.read_text(encoding="utf-8"))
    return re.sub(r"\s+", " ", text).strip().lower()


def test_migration_0004_has_forward_and_rollback():
    """m01 §Migration Rollback：每个 migration 必须是 forward+rollback 成对。"""
    assert (MIG_0004 / "forward.sql").is_file(), "缺 forward.sql"
    assert (MIG_0004 / "rollback.sql").is_file(), "缺 rollback.sql"


def test_migration_0004_forward_is_valid_postgres():
    sql = (MIG_0004 / "forward.sql").read_text(encoding="utf-8")
    assert len(pglast.parse_sql(sql)) > 0


def test_migration_0004_rollback_is_valid_postgres():
    sql = (MIG_0004 / "rollback.sql").read_text(encoding="utf-8")
    assert len(pglast.parse_sql(sql)) > 0


def test_migration_0004_forward_converts_ohlc_to_double():
    """D1：四个价格列都必须被转成 double precision（少一列 = 静默截断残留）。"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    for col in ("open", "high", "low", "close"):
        assert f"alter column {col} type double precision" in sql, f"{col} 未转 DOUBLE"


def test_migration_0004_forward_creates_stock_coverage():
    """D11：B2 读 dense_dates 的权威 artifact 表。"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    assert "create table" in sql and "stock_coverage" in sql


def test_migration_0004_stock_coverage_is_not_if_not_exists():
    """codex PF2-R7-F1：版本化 migration 里 `CREATE TABLE IF NOT EXISTS` 会让
    "已存在一张旧形状表"静默通过，库低于所声明契约，故障挪到 B4 运行期才炸。
    （schema.sql 那份 fresh baseline 用 IF NOT EXISTS 是对的，migration 不行。）"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    assert "create table stock_coverage" in sql
    assert "create table if not exists stock_coverage" not in sql


def test_migration_0004_stock_coverage_carries_integrity_checks():
    """codex PF2-R2-F1：migration 建的表必须与 schema.sql 一样带约束，
    否则已部署库前向迁移后仍是无约束的坏行温床。"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    assert "jsonb" in sql
    assert "jsonb_typeof(dropped_1m_dates) = 'array'" in sql
    assert "dense_1m_start_date <= dense_1m_end_date" in sql


def test_migration_0004_forward_adds_price_integrity_checks():
    """codex R3-F1：OHLC 放宽到 DOUBLE 后 PG 会接受 NaN/±Infinity，而下游把非有限
    蜡烛当损坏数据。仅靠 import_csv.clean() 只护住 CSV 一条路径 → 不变量必须下沉到
    DB 契约。这两条 CHECK 与 clean() 逐行判据一致。"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    assert "add constraint ck_klines_price_finite_positive" in sql
    assert "add constraint ck_klines_price_ordering" in sql
    # 非有限值必须显式排除（不依赖 PG 的 NaN 排序语义：PG 视 NaN > 一切非-NaN，
    # 故 `> 0` 挡不住 NaN）。
    # **逐列断言**：只查"子串出现过"的写法挡不住"四列里漏一列"——mutation 实测：
    # 删掉 open 的 NaN 排除后，high/low/close 仍带该子串，弱断言照样绿。
    for col in ("open", "high", "low", "close"):
        assert f"{col} > 0" in sql, f"{col} 缺正数约束"
        assert f"{col} <> 'nan'::double precision" in sql, f"{col} 缺 NaN 排除"
        assert f"{col} <> 'infinity'::double precision" in sql, f"{col} 缺 Infinity 排除"
    # 顺序不变量三条齐全
    assert "high >= low" in sql
    assert "greatest(open, close)" in sql
    assert "least(open, close)" in sql


def test_migration_0004_forward_documents_existing_data_path():
    """ADD CONSTRAINT 会全表扫描 + 持 ACCESS EXCLUSIVE 锁，存量库上可能整迁失败。
    forward.sql 必须写明在线路径（NOT VALID → 清洗 → VALIDATE），不得默默假设无存量。"""
    text = (MIG_0004 / "forward.sql").read_text(encoding="utf-8")
    assert "NOT VALID" in text, "未给出 NOT VALID 在线路径"
    assert "VALIDATE CONSTRAINT" in text, "未给出 VALIDATE 步骤"


def test_migration_0004_rollback_drops_price_checks_before_narrowing():
    """回滚必须**先删 CHECK 再收窄列类型**：约束表达式含 'NaN'::double precision
    字面量，列类型变回 numeric 后该表达式不再成立。"""
    sql = _sql_normalized(MIG_0004 / "rollback.sql")
    drop_i = sql.find("drop constraint if exists ck_klines_price_finite_positive")
    narrow_i = sql.find("alter column open  type decimal(10,2)".replace("  ", " "))
    assert drop_i != -1, "rollback 未删价格 CHECK"
    assert narrow_i != -1, "rollback 未收窄 open 列"
    assert drop_i < narrow_i, "必须先删 CHECK 再收窄列类型"


def test_migration_0004_forward_widens_file_path_to_text():
    """R16-F2：绝对路径可任意长，VARCHAR(255) 会让登记 INSERT 失败留 orphan。"""
    sql = _sql_normalized(MIG_0004 / "forward.sql")
    assert "alter column file_path type text" in sql


def test_migration_0004_rollback_reverses_all_three_changes():
    """回滚必须覆盖三项：OHLC 回 DECIMAL、file_path 回 VARCHAR(255)、drop 新表。"""
    sql = _sql_normalized(MIG_0004 / "rollback.sql")
    for col in ("open", "high", "low", "close"):
        assert f"alter column {col} type decimal(10,2)" in sql, f"{col} 未回滚"
    assert "alter column file_path type varchar(255)" in sql
    assert "drop table" in sql and "stock_coverage" in sql


def test_rehearse_script_braces_vars_before_cjk():
    """演练脚本里 `$VAR` 紧跟全角字符（中文括号/逗号等）会让 bash 把多字节字符的字节
    吞进变量名 → `set -u` 报「未绑定的变量」。

    这是**真跑才会暴露**的一类 bug：`bash -n` 与 `shellcheck` 都查不出来（语法完全合法）。
    实测中它让脚本在加载迁移前 schema 那一步直接崩掉。修法是一律写成 `${VAR}`。
    本测试把这个运行期陷阱变成静态可检，防止以后写中文提示时复发。

    ⚠️ TS1-R1 起**遍历所有迁移目录**，不再只钉 0004：原来写死一个目录，
    于是新加的 0005/rehearse.sh 犯同样的错不会有任何东西变红 ——
    「守卫只钉它被写出来时存在的那一个对象」是本仓反复踩的一类假绿。
    """
    import re
    scripts = sorted(MIGRATIONS_DIR.glob("*/rehearse.sh"))
    assert len(scripts) >= 6, (
        f"只找到 {len(scripts)} 个 rehearse.sh —— 本仓至少有 0004、0005、0006、0007、0008 与 0009 六个，"
        "glob 坏了（防空转）")
    names = {p.parent.name for p in scripts}
    assert "0006_training_sets_relative_file_path" in names
    assert "0007_multi_tenant_user_training_sets" in names
    assert "0008_auth_core" in names
    assert "0009_apple_auth_and_outbox" in names
    bad = [
        (path.parent.name, i, line)
        for path in scripts
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
        if re.search(r"\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7F]", line)
    ]
    assert not bad, (
        "以下位置 `$VAR` 紧跟全角字符，bash 会把它当成变量名的一部分，请改用 ${VAR}：\n"
        + "\n".join(f"  {d}/rehearse.sh 第 {i} 行: {line.strip()}" for d, i, line in bad))


def test_migration_0004_rollback_has_destructive_guard():
    """codex R5-F1：rollback 是「出事才跑」的应急路径，而它会 DROP stock_coverage
    并把 OHLC 截断到 2 位小数——两者都不可恢复。只有顶部文字警告不够，
    必须有**可执行**的 fail-closed 守卫：真有东西会丢时拒绝执行，除非操作者显式确认。"""
    sql = _sql_normalized(MIG_0004 / "rollback.sql")
    assert "raise exception" in sql, "缺可执行守卫（仅有注释警告不算）"
    assert "kline.rollback_confirm" in sql, "缺操作者显式确认机制"
    # 两类可丢数据都要检
    assert "from stock_coverage" in sql, "未检查 stock_coverage 是否有数据将被删"
    assert "round(open::numeric, 2)" in sql, "未检查价格精度是否会被截断"
    # 守卫必须早于破坏性语句
    guard_i = sql.find("raise exception")
    drop_i = sql.find("drop table if exists stock_coverage")
    narrow_i = sql.find("alter column open type decimal(10,2)")
    assert guard_i != -1 and drop_i != -1 and narrow_i != -1
    assert guard_i < drop_i, "守卫必须早于 DROP TABLE"
    assert guard_i < narrow_i, "守卫必须早于收窄列类型"


def test_migration_0004_rollback_documents_precision_loss():
    """m01 要求：有损回滚必须在文件里显式标注（人工执行前要看得见）。"""
    text = (MIG_0004 / "rollback.sql").read_text(encoding="utf-8")
    assert "丢精度" in text, "rollback.sql 未标注 OHLC 回滚丢精度"


def test_migration_0004_does_not_touch_ticket_index():
    """D3/R12-F1：ticket_index 保留列、只停写。任何对该列的 DDL 都是不可逆迁移违规。"""
    for name in ("forward.sql", "rollback.sql"):
        # 用**去注释后的正文**断言：forward.sql 的说明注释里合法地提到了 ticket_index
        sql = _sql_normalized(MIG_0004 / name)
        assert "ticket_index" not in sql, f"{name} 正文不得对 ticket_index 做任何 DDL"


def test_migration_0005_has_forward_and_rollback():
    """m01 §Migration Rollback：每个 migration 必须是 forward+rollback 成对。"""
    assert (MIG_0005 / "forward.sql").is_file(), "缺 forward.sql"
    assert (MIG_0005 / "rollback.sql").is_file(), "缺 rollback.sql"


def test_migration_0005_forward_is_valid_postgres():
    sql = (MIG_0005 / "forward.sql").read_text(encoding="utf-8")
    assert len(pglast.parse_sql(sql)) > 0


def test_migration_0005_rollback_is_valid_postgres():
    sql = (MIG_0005 / "rollback.sql").read_text(encoding="utf-8")
    assert len(pglast.parse_sql(sql)) > 0


def test_migration_0005_forward_drops_the_default():
    """本片的全部目的。判据钉到**具体那一列** —— 只判「含 DROP DEFAULT」
    会被「对别的列 DROP DEFAULT」喂饱。"""
    sql = _sql_normalized(MIG_0005 / "forward.sql")
    assert "alter table training_sets alter column schema_version drop default" in sql, \
        "forward.sql 没有对 training_sets.schema_version 执行 DROP DEFAULT"


def test_migration_0005_rollback_restores_the_default():
    """回滚必须真的把默认值装回去（否则回滚后的库与回滚前不是同一个形状，
    而 P6b 闸门只认一种形状 ⇒ 回滚完闸门照样红）。"""
    sql = _sql_normalized(MIG_0005 / "rollback.sql")
    assert "alter table training_sets alter column schema_version set default 1" in sql, \
        "rollback.sql 没有把 DEFAULT 1 装回去"
    assert "comment on column training_sets.schema_version is null" in sql, \
        "rollback.sql 没有把列注释置空 —— 回滚后库里会留下一条说谎的注释"


def test_migration_0005_comment_text_is_byte_identical_to_schema_sql():
    """⚠️ 同一句注释有**两份副本**：`schema.sql`（新建库走这条）与
    `0005/forward.sql`（既有库走这条）。两份不一致时，两种来源的库注释不同，
    而**注释不被任何闸门覆盖**（P6b 查列/约束/索引，不查 comment）⇒ 无人发现。
    本仓记过「同一事实 N 份副本 ⇒ 每轮修复造下一个回声」，所以这里直接钉逐字相等。

    判据取**注释字符串字面量本身**（单引号之间那段），不比对整条语句 ——
    两份文件的换行与缩进排布可以不同，说谎的是文字内容。
    """
    import re
    pat = re.compile(
        r"COMMENT\s+ON\s+COLUMN\s+training_sets\.schema_version\s+IS\s+'([^']*)'",
        re.IGNORECASE)
    schema_text = (MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8")
    fwd_text = (MIG_0005 / "forward.sql").read_text(encoding="utf-8")
    m_schema = pat.search(schema_text)
    m_fwd = pat.search(fwd_text)
    assert m_schema, "schema.sql 里找不到 schema_version 的列注释"
    assert m_fwd, "0005/forward.sql 里找不到 schema_version 的列注释"
    assert m_schema.group(1) == m_fwd.group(1), (
        "两份列注释文字不一致 —— 从 schema.sql 新建的库与跑过迁移的库会带不同注释，"
        "而没有任何闸门查注释。\n"
        f"  schema.sql：{m_schema.group(1)!r}\n"
        f"  forward.sql：{m_fwd.group(1)!r}")


# ---- Migration 0006：training_sets.file_path 相对文件名约束与五态分诊 ----

_EXPECTED_0006_REGEX = r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$"


def _extract_readme_triage_sql_bytes(readme_bytes: bytes) -> bytes:
    """从 0006/README.md 原始字节提取权威五态分诊 SQL 代码块，仅剥离首尾围栏而不做换行归一化。"""
    matches = re.findall(
        rb"^```sql\n(.*?)^```(?:\n|\Z)",
        readme_bytes,
        flags=re.MULTILINE | re.DOTALL,
    )
    assert len(matches) == 1, (
        f"0006/README.md 应恰好包含 1 个 ```sql 五态分诊代码块，实测 {len(matches)} 个"
    )
    return matches[0]


def test_migration_0006_has_five_piece_set():
    """0006 五件套（forward/rollback/triage/README/可执行 rehearse.sh）必须齐全。"""
    for name in ("forward.sql", "rollback.sql", "triage.sql", "README.md", "rehearse.sh"):
        assert (MIG_0006 / name).is_file(), f"0006 缺少 {name}"
    assert os.access(MIG_0006 / "rehearse.sh", os.X_OK), "0006/rehearse.sh 必须具备可执行权限"


def test_migration_0006_forward_rollback_and_triage_are_valid_postgres():
    """forward.sql、rollback.sql 与 triage.sql 均为合法 PG15 SQL，且 triage.sql 包在 BEGIN READ ONLY .. ROLLBACK 中。"""
    for name in ("forward.sql", "rollback.sql"):
        sql = (MIG_0006 / name).read_text(encoding="utf-8")
        assert len(pglast.parse_sql(sql)) > 0, f"{name} 解析为空"

    triage_sql = (MIG_0006 / "triage.sql").read_text(encoding="utf-8")
    triage_stmts = [s.stmt for s in pglast.parse_sql(triage_sql)]
    assert len(triage_stmts) == 3, f"triage.sql 应为 BEGIN READ ONLY + SELECT + ROLLBACK 三条语句，实测 {len(triage_stmts)}"

    begin_stmt, query_stmt, rollback_stmt = triage_stmts
    assert begin_stmt.__class__.__name__ == "TransactionStmt"
    assert begin_stmt.kind == TransactionStmtKind.TRANS_STMT_BEGIN
    read_only_opts = [
        opt for opt in (begin_stmt.options or ())
        if getattr(opt, "defname", None) == "transaction_read_only"
        and getattr(getattr(opt, "arg", None), "val", None) is not None
        and getattr(opt.arg.val, "ival", None) == 1
    ]
    assert read_only_opts, "triage.sql 首条语句必须显式声明 BEGIN READ ONLY"
    assert query_stmt.__class__.__name__ == "SelectStmt", "triage.sql 事务内只能有单条只读 SELECT（禁止 CREATE TEMP TABLE）"
    assert rollback_stmt.__class__.__name__ == "TransactionStmt"
    assert rollback_stmt.kind == TransactionStmtKind.TRANS_STMT_ROLLBACK


def test_migration_0006_readme_triage_sql_matches_canonical_file():
    """0006/README.md 内联展示的 triage SQL 剥离首尾围栏后必须与 triage.sql 原始字节逐字节一致。"""
    readme_bytes = (MIG_0006 / "README.md").read_bytes()
    extracted_bytes = _extract_readme_triage_sql_bytes(readme_bytes)
    canonical_bytes = (MIG_0006 / "triage.sql").read_bytes()
    assert extracted_bytes == canonical_bytes, (
        "0006/README.md 中的分诊 SQL 与 0006/triage.sql 存在字节级漂移"
    )


def test_migration_0006_forward_adds_check_and_comment():
    """校验 0006/forward.sql schema 限定 DDL、CHECK 约束文本、pglast AST 精确大小写正则节点及 NOT VALID 在线注释。"""
    fwd_path = MIG_0006 / "forward.sql"
    sql = _sql_normalized(fwd_path)
    assert "alter table public.training_sets add constraint ck_training_sets_file_path_relative check" in sql
    assert "position('..' in file_path) = 0" in sql
    assert "char_length(file_path) <= 255" in sql
    assert "comment on column public.training_sets.file_path is" in sql

    raw_text = fwd_path.read_text(encoding="utf-8")
    assert "ALTER TABLE public.training_sets ADD CONSTRAINT" in raw_text, "0006/forward.sql 须在在线路径注释中限定 public.training_sets"
    assert "ALTER TABLE public.training_sets VALIDATE CONSTRAINT" in raw_text, "0006/forward.sql 须在 VALIDATE 步骤中限定 public.training_sets"
    assert "NOT VALID" in raw_text, "0006/forward.sql 须记录大表在线 NOT VALID 路径"
    assert "VALIDATE CONSTRAINT" in raw_text, "0006/forward.sql 须记录 VALIDATE CONSTRAINT 步骤"

    stmts = [s.stmt for s in pglast.parse_sql(raw_text)]
    check_constraints: list[Constraint] = []
    comment_targets: list[list[str]] = []
    for stmt in stmts:
        if (
            isinstance(stmt, AlterTableStmt)
            and stmt.relation
            and stmt.relation.schemaname == "public"
            and stmt.relation.relname == "training_sets"
        ):
            for cmd in stmt.cmds or ():
                if (
                    cmd.subtype == AlterTableType.AT_AddConstraint
                    and isinstance(cmd.def_, Constraint)
                    and cmd.def_.contype == ConstrType.CONSTR_CHECK
                    and cmd.def_.conname == "ck_training_sets_file_path_relative"
                ):
                    check_constraints.append(cmd.def_)
        elif isinstance(stmt, CommentStmt) and stmt.objtype == ObjectType.OBJECT_COLUMN:
            comment_targets.append([n.sval for n in (stmt.object or ()) if hasattr(n, "sval")])
    assert len(check_constraints) == 1, f"应恰好对 public.training_sets 添加 1 条 ck_training_sets_file_path_relative，实测 {len(check_constraints)}"
    assert comment_targets == [["public", "training_sets", "file_path"]], (
        f"COMMENT ON COLUMN 必须精确限定为 public.training_sets.file_path，实测 {comment_targets!r}"
    )

    regex_nodes: list[tuple[str, str]] = []

    class _RegexVisitor(Visitor):
        def visit_A_Expr(self, ancestors, node):  # noqa: N802
            ops = [n.sval for n in (node.name or ()) if hasattr(n, "sval")]
            lexpr = node.lexpr
            rexpr = node.rexpr
            if (
                lexpr.__class__.__name__ == "ColumnRef"
                and [f.sval for f in (lexpr.fields or ()) if hasattr(f, "sval")] == ["file_path"]
                and ops
                and any(ch in ops[0] for ch in ("~",))
            ):
                assert rexpr.__class__.__name__ == "A_Const" and not getattr(rexpr, "isnull", False)
                assert rexpr.val.__class__.__name__ == "String"
                regex_nodes.append((ops[0], str(rexpr.val.sval)))

    _RegexVisitor()(check_constraints[0].raw_expr)
    assert regex_nodes == [("~", _EXPECTED_0006_REGEX)], (
        f"CHECK 正则 AST 节点必须精确为 [('~', {_EXPECTED_0006_REGEX!r})]，实测 {regex_nodes!r}"
    )


def test_migration_0006_rollback_drops_constraint_and_clears_comment():
    """0006/rollback.sql 必须以 public.training_sets 显式限定删除约束并清空 file_path 列注释。"""
    rb_path = MIG_0006 / "rollback.sql"
    sql = _sql_normalized(rb_path)
    assert "alter table public.training_sets drop constraint if exists ck_training_sets_file_path_relative" in sql
    assert "comment on column public.training_sets.file_path is null" in sql

    stmts = [s.stmt for s in pglast.parse_sql(rb_path.read_text(encoding="utf-8"))]
    dropped_on_public = [
        cmd.name
        for stmt in stmts
        if isinstance(stmt, AlterTableStmt)
        and stmt.relation
        and stmt.relation.schemaname == "public"
        and stmt.relation.relname == "training_sets"
        for cmd in (stmt.cmds or ())
        if cmd.subtype == AlterTableType.AT_DropConstraint
    ]
    assert dropped_on_public == ["ck_training_sets_file_path_relative"], (
        f"rollback.sql 必须在 public.training_sets 上删除约束，实测 {dropped_on_public!r}"
    )
    comment_targets = [
        [n.sval for n in (stmt.object or ()) if hasattr(n, "sval")]
        for stmt in stmts
        if isinstance(stmt, CommentStmt) and stmt.objtype == ObjectType.OBJECT_COLUMN
    ]
    assert comment_targets == [["public", "training_sets", "file_path"]], (
        f"rollback.sql COMMENT ON COLUMN 必须精确限定为 public.training_sets.file_path，实测 {comment_targets!r}"
    )


def test_migration_0006_comment_text_is_byte_identical_to_schema_sql():
    """schema.sql 与 0006/forward.sql 的 training_sets.file_path 列注释字面量必须逐字节相等。"""
    pat = re.compile(
        r"COMMENT\s+ON\s+COLUMN\s+(?:public\.)?training_sets\.file_path\s+IS\s+'([^']*)'",
        re.IGNORECASE,
    )
    schema_text = (MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8")
    fwd_text = (MIG_0006 / "forward.sql").read_text(encoding="utf-8")
    m_schema = pat.search(schema_text)
    m_fwd = pat.search(fwd_text)
    assert m_schema, "schema.sql 里找不到 training_sets.file_path 的列注释"
    assert m_fwd, "0006/forward.sql 里找不到 training_sets.file_path 的列注释"
    assert m_schema.group(1) == m_fwd.group(1), (
        "schema.sql 与 0006/forward.sql 的 file_path 列注释文字不一致:\n"
        f"  schema.sql：{m_schema.group(1)!r}\n"
        f"  forward.sql：{m_fwd.group(1)!r}"
    )


def test_migration_0006_check_ast_matches_schema_sql():
    """0006/forward.sql 与 schema.sql 的 ck_training_sets_file_path_relative CHECK AST 必须等价。"""
    schema_stmts = [s.stmt for s in pglast.parse_sql((MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8"))]
    schema_ts = next(
        stmt for stmt in schema_stmts
        if stmt.__class__.__name__ == "CreateStmt"
        and stmt.relation
        and stmt.relation.relname == "training_sets"
    )
    schema_check = next(
        e for e in schema_ts.tableElts
        if isinstance(e, Constraint)
        and e.contype == ConstrType.CONSTR_CHECK
        and e.conname == "ck_training_sets_file_path_relative"
    )

    fwd_stmts = [s.stmt for s in pglast.parse_sql((MIG_0006 / "forward.sql").read_text(encoding="utf-8"))]
    fwd_check = next(
        cmd.def_
        for stmt in fwd_stmts
        if isinstance(stmt, AlterTableStmt)
        and stmt.relation
        and stmt.relation.schemaname == "public"
        and stmt.relation.relname == "training_sets"
        for cmd in (stmt.cmds or ())
        if cmd.subtype == AlterTableType.AT_AddConstraint
        and isinstance(cmd.def_, Constraint)
        and cmd.def_.contype == ConstrType.CONSTR_CHECK
        and cmd.def_.conname == "ck_training_sets_file_path_relative"
    )

    schema_expr = pglast.stream.RawStream()(schema_check.raw_expr)
    fwd_expr = pglast.stream.RawStream()(fwd_check.raw_expr)
    assert schema_expr == fwd_expr, (
        f"0006/forward.sql 与 schema.sql CHECK AST 不一致:\n  schema={schema_expr}\n  0006={fwd_expr}"
    )


# ---- Migration 0007：多租户 user_training_sets 稀疏租约表与无损回填/fail-closed 回滚 ----


def test_migration_0007_has_four_piece_set():
    """0007 四件套（forward/rollback/README/可执行 rehearse.sh）必须齐全。"""
    for name in ("forward.sql", "rollback.sql", "README.md", "rehearse.sh"):
        assert (MIG_0007 / name).is_file(), f"0007 缺少 {name}"
    assert os.access(MIG_0007 / "rehearse.sh", os.X_OK), "0007/rehearse.sh 必须具备可执行权限"


def test_migration_0007_forward_and_rollback_are_valid_postgres():
    """forward.sql 与 rollback.sql 均为合法 PostgreSQL 15 SQL 且包在单事务 BEGIN..COMMIT 内。"""
    for name in ("forward.sql", "rollback.sql"):
        sql = (MIG_0007 / name).read_text(encoding="utf-8")
        stmts = [s.stmt for s in pglast.parse_sql(sql)]
        assert len(stmts) >= 3, f"0007/{name} 语句数异常"
        assert stmts[0].__class__.__name__ == "TransactionStmt"
        assert stmts[0].kind == TransactionStmtKind.TRANS_STMT_BEGIN
        assert stmts[-1].__class__.__name__ == "TransactionStmt"
        assert stmts[-1].kind == TransactionStmtKind.TRANS_STMT_COMMIT


def test_migration_0007_forward_creates_user_training_sets_and_backfills():
    """0007/forward.sql 须 fail-closed 建表、校验 kline.legacy_tenant、对齐 schema.sql 并无损回填。"""
    import pglast.stream

    fwd_text = (MIG_0007 / "forward.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(fwd_text)]

    create_idx = next(
        (
            i
            for i, st in enumerate(stmts)
            if isinstance(st, CreateStmt)
            and st.relation
            and st.relation.schemaname == "public"
            and st.relation.relname == "user_training_sets"
        ),
        None,
    )
    assert create_idx is not None, "0007/forward.sql 缺少 CREATE TABLE public.user_training_sets"
    create_stmt = stmts[create_idx]
    assert not create_stmt.if_not_exists, "0007/forward.sql 禁止使用 CREATE TABLE IF NOT EXISTS"

    # 建表前必须先校验 kline.legacy_tenant 格式
    do_indices = [i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt" and i < create_idx]
    assert do_indices, "0007/forward.sql 必须在 CREATE TABLE 之前校验 kline.legacy_tenant"
    pre_do_body = "\n".join(
        a.arg.sval
        for i in do_indices
        for a in (stmts[i].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    assert "current_setting('kline.legacy_tenant', true)" in pre_do_body
    assert "anonymous_default" in pre_do_body
    assert r"^[A-Za-z0-9._:@-]{1,128}$" in pre_do_body
    assert "RAISE EXCEPTION" in pre_do_body

    # 校验约束与索引与 schema.sql 对齐
    schema_stmts = [
        s.stmt
        for s in pglast.parse_sql((MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8"))
    ]
    schema_create = next(
        st
        for st in schema_stmts
        if isinstance(st, CreateStmt) and st.relation and st.relation.relname == "user_training_sets"
    )
    fwd_checks = {
        e.conname: pglast.stream.RawStream()(e.raw_expr)
        for e in create_stmt.tableElts
        if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
    }
    schema_checks = {
        e.conname: pglast.stream.RawStream()(e.raw_expr)
        for e in schema_create.tableElts
        if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
    }
    assert fwd_checks == schema_checks, "0007/forward.sql CHECK 约束与 schema.sql 不一致"

    fwd_indexes = {
        st.idxname: (
            st.relation.schemaname,
            st.relation.relname,
            [p.name for p in st.indexParams],
            pglast.stream.RawStream()(st.whereClause) if st.whereClause else None,
        )
        for st in stmts
        if isinstance(st, IndexStmt)
    }
    assert set(fwd_indexes) == {
        "idx_user_training_sets_lease_expire",
        "idx_user_training_sets_user_status",
        "idx_user_training_sets_training_set_id",
    }
    for idx_name, (sch, rel, _cols, _w) in fwd_indexes.items():
        assert sch == "public" and rel == "user_training_sets", f"{idx_name} 须显式限定 public.user_training_sets"
    assert not any(st.if_not_exists for st in stmts if isinstance(st, IndexStmt)), (
        "0007/forward.sql 索引创建禁止使用 IF NOT EXISTS"
    )

    # 回填 INSERT 语句：从 public.training_sets 仅迁移 reserved/sent，leased_at = COALESCE(reserved_at, NOW())
    backfill_inserts = [
        st
        for st in stmts
        if isinstance(st, InsertStmt)
        and st.relation
        and st.relation.schemaname == "public"
        and st.relation.relname == "user_training_sets"
    ]
    assert len(backfill_inserts) == 1, "0007/forward.sql 应恰好有 1 条回填 INSERT"
    norm_fwd = _sql_normalized(MIG_0007 / "forward.sql")
    assert "coalesce(reserved_at, now())" in norm_fwd
    assert "status in ('reserved', 'sent')" in norm_fwd

    # 表/列注释文字与 schema.sql 逐字一致
    schema_text = (MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8")
    col_pat = re.compile(
        r"COMMENT\s+ON\s+COLUMN\s+(?:public\.)?(user_training_sets\.\w+)\s+IS\s+'([^']*)'",
        re.IGNORECASE,
    )
    schema_comments = dict(col_pat.findall(schema_text))
    fwd_comments = dict(col_pat.findall(fwd_text))
    assert schema_comments and fwd_comments == schema_comments, (
        f"user_training_sets 列注释在 schema.sql 与 0007/forward.sql 间不一致: {fwd_comments!r} != {schema_comments!r}"
    )


def test_migration_0007_rollback_guards_before_writeback_and_drop():
    """0007/rollback.sql 须在任何回写或 DROP TABLE 前校验租户格式、非遗留租户与 completed 终态。"""
    rb_text = (MIG_0007 / "rollback.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(rb_text)]

    do_idx = next((i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt"), None)
    upd_indices = [
        i
        for i, st in enumerate(stmts)
        if isinstance(st, UpdateStmt)
        and st.relation
        and st.relation.schemaname == "public"
        and st.relation.relname == "training_sets"
    ]
    drop_idx = next(
        (
            i
            for i, st in enumerate(stmts)
            if isinstance(st, DropStmt) and st.removeType == ObjectType.OBJECT_TABLE
        ),
        None,
    )
    assert do_idx is not None, "0007/rollback.sql 缺少 DO 守卫块"
    assert len(upd_indices) >= 2, "0007/rollback.sql 须同步回写租约行并重置已收回/未抽取行"
    assert drop_idx is not None, "0007/rollback.sql 缺少 DROP TABLE public.user_training_sets"
    assert do_idx < min(upd_indices) < drop_idx, "守卫 DO 块必须严格早于回写 UPDATE 与 DROP TABLE"

    do_body = "\n".join(
        a.arg.sval
        for a in (stmts[do_idx].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    assert "current_setting('kline.legacy_tenant', true)" in do_body
    assert "anonymous_default" in do_body
    assert r"^[A-Za-z0-9._:@-]{1,128}$" in do_body
    assert "user_id <>" in do_body
    assert "status = 'completed'" in do_body
    assert do_body.count("RAISE EXCEPTION") >= 3

    drop_stmt = stmts[drop_idx]
    assert not drop_stmt.missing_ok, "0007/rollback.sql DROP TABLE 不得使用 IF EXISTS"
    dropped_objs = [
        [n.sval for n in obj if hasattr(n, "sval")]
        for obj in (drop_stmt.objects or ())
    ]
    assert dropped_objs == [["public", "user_training_sets"]], (
        f"DROP TABLE 必须精确为 public.user_training_sets，实测 {dropped_objs!r}"
    )

    norm_rb = _sql_normalized(MIG_0007 / "rollback.sql")
    assert "status = 'unsent'" in norm_rb
    assert "lease_id = null" in norm_rb
    assert "lease_expires_at = null" in norm_rb
    assert "reserved_at = null" in norm_rb


# ---- Migration 0008：纯后端邮箱认证核心（users + refresh_tokens） ----


def test_migration_0008_has_four_piece_set():
    """0008 四件套（forward/rollback/README/可执行 rehearse.sh）必须齐全。"""
    for name in ("forward.sql", "rollback.sql", "README.md", "rehearse.sh"):
        assert (MIG_0008 / name).is_file(), f"0008 缺少 {name}"
    assert os.access(MIG_0008 / "rehearse.sh", os.X_OK), "0008/rehearse.sh 必须具备可执行权限"


def test_migration_0008_forward_and_rollback_are_valid_postgres():
    """forward.sql 与 rollback.sql 均为合法 PG15 SQL 且包在单事务 BEGIN..COMMIT 内。"""
    for name in ("forward.sql", "rollback.sql"):
        sql = (MIG_0008 / name).read_text(encoding="utf-8")
        stmts = [s.stmt for s in pglast.parse_sql(sql)]
        assert len(stmts) >= 4, f"0008/{name} 语句数异常"
        assert stmts[0].__class__.__name__ == "TransactionStmt"
        assert stmts[0].kind == TransactionStmtKind.TRANS_STMT_BEGIN
        assert stmts[-1].__class__.__name__ == "TransactionStmt"
        assert stmts[-1].kind == TransactionStmtKind.TRANS_STMT_COMMIT


def test_migration_0008_forward_preflight_creates_tables_and_indexes():
    """0008/forward.sql 须在建表前 fail-closed 核验 0007 基线与命名空间隔离，建表/索引禁 IF NOT EXISTS。"""
    import pglast.stream

    fwd_text = (MIG_0008 / "forward.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(fwd_text)]

    creates = [
        (i, st)
        for i, st in enumerate(stmts)
        if isinstance(st, CreateStmt) and st.relation and st.relation.schemaname == "public"
    ]
    create_map = {st.relation.relname: (i, st) for i, st in creates}
    assert set(create_map) == {"users", "refresh_tokens"}, f"0008 仅允许建 users/refresh_tokens，实得 {set(create_map)}"
    for relname, (_idx, cst) in create_map.items():
        assert not cst.if_not_exists, f"0008/forward.sql {relname} 禁止使用 CREATE TABLE IF NOT EXISTS"

    first_create_idx = min(idx for idx, _st in create_map.values())
    do_indices = [i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt" and i < first_create_idx]
    assert do_indices, "0008/forward.sql 必须在 CREATE TABLE 之前执行前置基线与命名空间 DO 校验"
    pre_do_body = "\n".join(
        a.arg.sval
        for i in do_indices
        for a in (stmts[i].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    for token in (
        "public.users",
        "public.refresh_tokens",
        "public.training_sets",
        "public.user_training_sets",
        "ck_user_training_sets_user_id",
        "ck_user_training_sets_status",
        "ck_user_training_sets_time_order",
        "ck_user_training_sets_state_invariant",
        "idx_user_training_sets_lease_expire",
        "idx_user_training_sets_user_status",
        "idx_user_training_sets_training_set_id",
        "^usr_[0-9a-f]{32}$",
        "RAISE EXCEPTION",
    ):
        assert token in pre_do_body, f"0008 preflight DO 缺少 {token!r}"

    # CHECK AST：refresh_tokens 与 HEAD schema.sql 一致；users 保留 0008 历史 NOT NULL 契约（0009 起在 forward.sql 放宽）
    schema_stmts = [
        s.stmt
        for s in pglast.parse_sql((MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8"))
    ]
    rt_schema_create = next(
        st
        for st in schema_stmts
        if isinstance(st, CreateStmt) and st.relation and st.relation.relname == "refresh_tokens"
    )
    _rt_idx, rt_fwd_create = create_map["refresh_tokens"]
    rt_fwd_checks = {
        e.conname: pglast.stream.RawStream()(e.raw_expr)
        for e in rt_fwd_create.tableElts
        if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
    }
    rt_schema_checks = {
        e.conname: pglast.stream.RawStream()(e.raw_expr)
        for e in rt_schema_create.tableElts
        if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
    }
    assert rt_fwd_checks and rt_fwd_checks == rt_schema_checks, (
        "0008/forward.sql refresh_tokens CHECK 约束与 schema.sql 不一致"
    )
    _u_idx, u_fwd_create = create_map["users"]
    u_fwd_checks = {
        e.conname: pglast.stream.RawStream()(e.raw_expr)
        for e in u_fwd_create.tableElts
        if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
    }
    assert set(u_fwd_checks) == {
        "ck_users_user_id",
        "ck_users_email_normalized",
        "ck_users_password_hash_nonempty",
        "ck_users_display_name_len",
        "ck_users_status",
    }
    assert "email IS NULL" not in u_fwd_checks["ck_users_email_normalized"]
    assert "password_hash IS NULL" not in u_fwd_checks["ck_users_password_hash_nonempty"]

    fwd_indexes = {
        st.idxname: (st.relation.schemaname, st.relation.relname, st.unique, st.if_not_exists)
        for st in stmts
        if isinstance(st, IndexStmt)
    }
    assert set(fwd_indexes) == {
        "uq_users_email_lower",
        "idx_refresh_tokens_user_id",
        "idx_refresh_tokens_family_id",
        "idx_refresh_tokens_expires_at",
    }
    for idx_name, (sch, _rel, _uniq, if_ne) in fwd_indexes.items():
        assert sch == "public", f"{idx_name} 须显式限定 public."
        assert not if_ne, f"0008/forward.sql 索引 {idx_name} 禁止使用 IF NOT EXISTS"
    assert fwd_indexes["uq_users_email_lower"][2] is True


def test_migration_0008_rollback_locks_users_first_guards_populated_and_drops_strictly():
    """0008/rollback.sql 须按 users -> refresh_tokens -> user_training_sets 加锁，防误删存量并先清托管租约。"""
    rb_text = (MIG_0008 / "rollback.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(rb_text)]

    locks = [
        (i, [(r.schemaname, r.relname) for r in (st.relations or ())], st.mode)
        for i, st in enumerate(stmts)
        if isinstance(st, LockStmt)
    ]
    assert [(rels, mode) for _i, rels, mode in locks[:3]] == [
        ([("public", "users")], 8),  # AccessExclusiveLock = 8
        ([("public", "refresh_tokens")], 8),
        ([("public", "user_training_sets")], 6),  # ShareRowExclusiveLock = 6
    ], f"0008/rollback.sql 锁顺序或锁模式不符合 Spec §2.2: {locks!r}"

    do_idx = next((i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt"), None)
    drop_indices = [
        i
        for i, st in enumerate(stmts)
        if isinstance(st, DropStmt) and st.removeType == ObjectType.OBJECT_TABLE
    ]
    assert do_idx is not None and locks[2][0] < do_idx < min(drop_indices)
    do_body = "\n".join(
        a.arg.sval
        for a in (stmts[do_idx].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    for token in (
        "kline.rollback_confirm",
        "ALLOW_DROP_POPULATED_AUTH_CORE",
        "public.users",
        "public.refresh_tokens",
        "public.user_training_sets",
        "^usr_[0-9a-f]{32}$",
        "DELETE FROM public.user_training_sets",
        "RAISE EXCEPTION",
    ):
        assert token in do_body, f"0008/rollback.sql DO 守卫缺少 {token!r}"

    dropped_seq = []
    for idx in drop_indices:
        dst = stmts[idx]
        assert not dst.missing_ok, "0008/rollback.sql DROP TABLE 禁止使用 IF EXISTS"
        for obj in (dst.objects or ()):
            dropped_seq.append([n.sval for n in obj if hasattr(n, "sval")])
    assert dropped_seq == [["public", "refresh_tokens"], ["public", "users"]]


def test_migration_0008_readme_documents_cutover_and_downgrade_safeguard():
    """0008/README.md 须写清切流前 issuer 前置条件、停流回滚锁表与降级密钥轮换要求。"""
    text = (MIG_0008 / "README.md").read_text(encoding="utf-8")
    for token in (
        r"\Ausr_[0-9a-f]{32}\Z",
        "ACCESS EXCLUSIVE",
        "SHARE ROW EXCLUSIVE",
        "ALLOW_DROP_POPULATED_AUTH_CORE",
        "AUTH_JWT_SECRET",
        "WP-B5",
    ):
        assert token in text, f"0008/README.md 缺少关键运维契约 {token!r}"


def test_migration_0007_rehearse_pins_post_0007_sha_cohesively():
    """0007/rehearse.sh 须将 post-0007 所有基线与指纹比较同源锚定到 9c6069c9。"""
    text = (MIG_0007 / "rehearse.sh").read_text(encoding="utf-8")
    assert 'POST_0007_SHA="9c6069c9"' in text
    assert text.count("${POST_0007_SHA}:") >= 4
    assert "load_catalog_fp_sql" in text and "load_canonical_catalog_sha" in text


def test_migration_0008_rehearse_pins_post_0008_sha_cohesively():
    """0008/rehearse.sh 须将 post-0008 所有基线、P6b、qmt_pilot_db 与指纹夹具同源锚定到 a145a51e。"""
    text = (MIG_0008 / "rehearse.sh").read_text(encoding="utf-8")
    assert 'POST_0008_SHA="a145a51e"' in text
    assert text.count("${POST_0008_SHA}:") >= 4
    assert "load_catalog_fp_sql" in text and "load_canonical_catalog_sha" in text


# ---- Migration 0009：Sign in with Apple + 持久化加密吊销 Outbox ----


def test_migration_0009_has_four_piece_set():
    """0009 四件套（forward/rollback/README/可执行 rehearse.sh）必须齐全。"""
    for name in ("forward.sql", "rollback.sql", "README.md", "rehearse.sh"):
        assert (MIG_0009 / name).is_file(), f"0009 缺少 {name}"
    assert os.access(MIG_0009 / "rehearse.sh", os.X_OK), "0009/rehearse.sh 必须具备可执行权限"


def test_migration_0009_forward_and_rollback_are_valid_postgres():
    """0009/forward.sql 与 rollback.sql 均为合法 PG15 SQL 且包在单事务 BEGIN..COMMIT 内。"""
    for name in ("forward.sql", "rollback.sql"):
        sql = (MIG_0009 / name).read_text(encoding="utf-8")
        stmts = [s.stmt for s in pglast.parse_sql(sql)]
        assert len(stmts) >= 6, f"0009/{name} 语句数异常"
        assert stmts[0].__class__.__name__ == "TransactionStmt"
        assert stmts[0].kind == TransactionStmtKind.TRANS_STMT_BEGIN
        assert stmts[-1].__class__.__name__ == "TransactionStmt"
        assert stmts[-1].kind == TransactionStmtKind.TRANS_STMT_COMMIT


def test_migration_0009_forward_preflight_creates_tables_function_and_relaxes_users():
    """0009/forward.sql 须先核验 a145a51e 基线与空白目标，放宽 users，并创建严格 3 表 + 1 校验函数。"""
    import pglast.stream

    fwd_text = (MIG_0009 / "forward.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(fwd_text)]

    creates = [
        (i, st)
        for i, st in enumerate(stmts)
        if isinstance(st, CreateStmt) and st.relation and st.relation.schemaname == "public"
    ]
    create_map = {st.relation.relname: (i, st) for i, st in creates}
    assert set(create_map) == {
        "user_identities",
        "apple_auth_challenges",
        "apple_revocation_outbox",
    }, f"0009 仅允许建 3 张新表，实得 {set(create_map)}"
    for relname, (_idx, cst) in create_map.items():
        assert not cst.if_not_exists, f"0009/forward.sql {relname} 禁止使用 CREATE TABLE IF NOT EXISTS"

    first_create_idx = min(idx for idx, _st in create_map.values())
    do_indices = [i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt" and i < first_create_idx]
    assert do_indices, "0009/forward.sql 必须在 CREATE TABLE 之前执行前置 DO 校验"
    pre_do_body = "\n".join(
        a.arg.sval
        for i in do_indices
        for a in (stmts[i].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    for token in (
        "public.users",
        "public.refresh_tokens",
        "public.user_training_sets",
        "public.user_identities",
        "public.apple_auth_challenges",
        "public.apple_revocation_outbox",
        "public.is_valid_apple_revocation_credentials(jsonb)",
        "uq_users_email_lower",
        "RAISE EXCEPTION",
    ):
        assert token in pre_do_body, f"0009 preflight DO 缺少 {token!r}"

    schema_stmts = [
        s.stmt
        for s in pglast.parse_sql((MIGRATIONS_DIR.parent / "schema.sql").read_text(encoding="utf-8"))
    ]
    for tbl_name in ("user_identities", "apple_auth_challenges", "apple_revocation_outbox"):
        schema_create = next(
            st
            for st in schema_stmts
            if isinstance(st, CreateStmt) and st.relation and st.relation.relname == tbl_name
        )
        _idx, fwd_create = create_map[tbl_name]
        fwd_checks = {
            e.conname: pglast.stream.RawStream()(e.raw_expr)
            for e in fwd_create.tableElts
            if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
        }
        schema_checks = {
            e.conname: pglast.stream.RawStream()(e.raw_expr)
            for e in schema_create.tableElts
            if isinstance(e, Constraint) and e.contype == ConstrType.CONSTR_CHECK
        }
        assert fwd_checks and fwd_checks == schema_checks, (
            f"0009/forward.sql {tbl_name} CHECK 约束与 schema.sql 不一致"
        )

    fwd_indexes = {
        st.idxname: (st.relation.schemaname, st.relation.relname, st.unique, st.if_not_exists)
        for st in stmts
        if isinstance(st, IndexStmt)
    }
    assert set(fwd_indexes) == {
        "uq_users_email_lower",
        "idx_user_identities_user_id",
        "idx_apple_auth_challenges_expires_at",
        "idx_apple_auth_challenges_user_id",
        "idx_apple_revocation_outbox_due",
    }
    for idx_name, (sch, _rel, _uniq, if_ne) in fwd_indexes.items():
        assert sch == "public", f"{idx_name} 须显式限定 public."
        assert not if_ne, f"0009/forward.sql 索引 {idx_name} 禁止使用 IF NOT EXISTS"
    assert fwd_indexes["uq_users_email_lower"][2] is True
    assert "is_valid_apple_revocation_credentials" in fwd_text
    assert "CREATE FUNCTION public.is_valid_apple_revocation_credentials" in fwd_text


def test_migration_0009_rollback_locks_users_first_guards_unresolved_and_drops_strictly():
    """0009/rollback.sql 须按 users -> refresh_tokens -> user_identities -> challenges -> outbox -> uts 加锁并分级确认。"""
    rb_text = (MIG_0009 / "rollback.sql").read_text(encoding="utf-8")
    stmts = [s.stmt for s in pglast.parse_sql(rb_text)]

    locks = [
        (i, [(r.schemaname, r.relname) for r in (st.relations or ())], st.mode)
        for i, st in enumerate(stmts)
        if isinstance(st, LockStmt)
    ]
    assert [(rels, mode) for _i, rels, mode in locks[:6]] == [
        ([("public", "users")], 8),
        ([("public", "refresh_tokens")], 8),
        ([("public", "user_identities")], 8),
        ([("public", "apple_auth_challenges")], 8),
        ([("public", "apple_revocation_outbox")], 8),
        ([("public", "user_training_sets")], 6),
    ], f"0009/rollback.sql 锁顺序或锁模式不符合 Spec §2.3: {locks!r}"

    do_idx = next((i for i, st in enumerate(stmts) if st.__class__.__name__ == "DoStmt"), None)
    drop_indices = [
        i
        for i, st in enumerate(stmts)
        if isinstance(st, DropStmt) and st.removeType == ObjectType.OBJECT_TABLE
    ]
    assert do_idx is not None and locks[5][0] < do_idx < min(drop_indices)
    do_body = "\n".join(
        a.arg.sval
        for a in (stmts[do_idx].args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    )
    for token in (
        "kline.rollback_confirm",
        "ALLOW_DROP_POPULATED_APPLE_AUTH",
        "kline.rollback_discard_unresolved_revocations",
        "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS",
        "pending_retry",
        "dead_letter",
        "DELETE FROM public.user_training_sets",
        "DELETE FROM public.users",
        "RAISE EXCEPTION",
    ):
        assert token in do_body, f"0009/rollback.sql DO 守卫缺少 {token!r}"

    dropped_tables = []
    for idx in drop_indices:
        dst = stmts[idx]
        assert not dst.missing_ok, "0009/rollback.sql DROP TABLE 禁止使用 IF EXISTS"
        for obj in (dst.objects or ()):
            dropped_tables.append([n.sval for n in obj if hasattr(n, "sval")])
    assert dropped_tables == [
        ["public", "apple_revocation_outbox"],
        ["public", "apple_auth_challenges"],
        ["public", "user_identities"],
    ]
    fn_drops = [
        st for st in stmts if isinstance(st, DropStmt) and st.removeType == ObjectType.OBJECT_FUNCTION
    ]
    assert len(fn_drops) == 1 and not fn_drops[0].missing_ok


def test_migration_0009_readme_documents_staged_forward_and_rollback_cutover():
    """0009/README.md 须写清两阶段前向切流（含停止 WP-B1 scheduler / 释放 SCHEDULER_LOCK_KEY）与离线回滚。"""
    text = (MIG_0009 / "README.md").read_text(encoding="utf-8")
    for token in (
        "APPLE_AUTH_ENABLED=false",
        "SCHEDULER_LOCK_KEY",
        "scheduler_main",
        "ACCESS EXCLUSIVE",
        "SHARE ROW EXCLUSIVE",
        "ALLOW_DROP_POPULATED_APPLE_AUTH",
        "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS",
        "user_identities",
    ):
        assert token in text, f"0009/README.md 缺少关键运维契约 {token!r}"


# ---- WP-B3: 0010_sync_settled_stream 与 0009 PR#292 SHA 锚定 ----

MIG_0010 = MIG_0009.parent / "0010_sync_settled_stream"
PR292_MERGE_SHA = "649d7efc89defc43f0b10eea3e38976e5955e3d7"


def _schema_rel_name(rel) -> tuple[str, str]:
    return (getattr(rel, "schemaname", None) or "", rel.relname)


def test_migration_0010_forward_sql_contract():
    """0010/forward.sql 须严格仅创建 4 张 sync_* 表 + 1 个独立序列 + users 8 个 A 路列。"""
    from pglast.ast import AlterTableStmt, CreateSeqStmt, CreateStmt, IndexStmt, TransactionStmt

    fwd_path = MIG_0010 / "forward.sql"
    assert fwd_path.is_file(), f"缺失 {fwd_path}"
    sql = fwd_path.read_text(encoding="utf-8")
    assert "IF NOT EXISTS" not in sql.upper(), "0010/forward.sql 禁止 IF NOT EXISTS 幂等掩盖"

    stmts = [raw.stmt for raw in pglast.parse_sql(sql)]
    assert isinstance(stmts[0], TransactionStmt), "0010/forward.sql 首条语句须为 BEGIN"
    assert isinstance(stmts[-1], TransactionStmt), "0010/forward.sql 末条语句须为 COMMIT"

    created_tables = [
        _schema_rel_name(st.relation) for st in stmts if isinstance(st, CreateStmt)
    ]
    assert created_tables == [
        ("public", "sync_training_epochs"),
        ("public", "sync_training_records"),
        ("public", "sync_trade_operations"),
        ("public", "sync_deleted_identities"),
    ], f"0010 必须严格按序仅创建 4 张 A 路表: {created_tables!r}"

    created_seqs = [
        ((st.sequence.schemaname or ""), st.sequence.relname)
        for st in stmts
        if isinstance(st, CreateSeqStmt)
    ]
    assert created_seqs == [("public", "sync_settled_seq")], f"0010 必须仅创建 1 个序列: {created_seqs!r}"

    for st in stmts:
        if isinstance(st, (CreateStmt, CreateSeqStmt, IndexStmt)):
            assert not getattr(st, "if_not_exists", False)

    users_alters = [
        st for st in stmts
        if isinstance(st, AlterTableStmt) and _schema_rel_name(st.relation) == ("public", "users")
    ]
    assert users_alters, "0010/forward.sql 必须向 public.users 追加 A 路计数列"
    added_cols = set()
    added_checks = set()
    for alt in users_alters:
        for cmd in (alt.cmds or ()):
            if cmd.subtype.name == "AT_AddColumn" and getattr(cmd, "def_", None) is not None:
                added_cols.add(cmd.def_.colname)
            elif cmd.subtype.name == "AT_AddConstraint" and getattr(cmd, "def_", None) is not None:
                if getattr(cmd.def_, "conname", None):
                    added_checks.add(cmd.def_.conname)

    expected_cols = {
        "sync_payload_bytes",
        "sync_live_epochs",
        "sync_total_epochs",
        "sync_live_records",
        "sync_deleted_records",
        "sync_live_trade_ops",
        "sync_deleted_trade_ops",
        "settled_seq_watermark",
    }
    assert added_cols == expected_cols, f"public.users 新增列不一致: {added_cols!r}"
    assert added_checks == {
        "ck_users_sync_settled_nonneg",
        "ck_users_sync_epochs_total_ge_live",
    }
    for forbidden in (
        "sync_user_settings",
        "sync_review_archives",
        "sync_pending_states",
        "sync_state_seq",
        "state_seq_watermark",
    ):
        assert forbidden not in sql, f"WP-B3 禁止包含 B 路符号 {forbidden!r}"
    for token in ("convalidated = true", "indisvalid", "indisready"):
        assert token in sql, f"0010/forward.sql 预检须校验约束/索引有效性 {token!r}"


def test_migration_0010_rollback_sql_contract():
    """0010/rollback.sql 须保持锁序、fail-closed 守卫与逆序无 IF EXISTS 删除。"""
    from pglast.ast import DropStmt, LockStmt, TransactionStmt
    from pglast.enums import ObjectType

    rb_path = MIG_0010 / "rollback.sql"
    assert rb_path.is_file(), f"缺失 {rb_path}"
    sql = rb_path.read_text(encoding="utf-8")
    assert "IF EXISTS" not in sql.upper(), "0010/rollback.sql 禁止 IF EXISTS"

    stmts = [raw.stmt for raw in pglast.parse_sql(sql)]
    assert isinstance(stmts[0], TransactionStmt)
    assert isinstance(stmts[-1], TransactionStmt)

    locks = []
    for idx, st in enumerate(stmts):
        if isinstance(st, LockStmt):
            rels = [_schema_rel_name(r) for r in (st.relations or ())]
            locks.append((idx, rels, st.mode))
    assert [r for _, rels, _ in locks for r in rels] == [
        ("public", "users"),
        ("public", "sync_training_epochs"),
        ("public", "sync_training_records"),
        ("public", "sync_trade_operations"),
        ("public", "sync_deleted_identities"),
    ], f"0010/rollback.sql 锁序必须为 users -> root-to-leaf: {locks!r}"

    for token in (
        "kline.rollback_confirm",
        "ALLOW_DROP_POPULATED_SYNC_SETTLED",
        "sync_payload_bytes",
        "settled_seq_watermark",
        "RAISE EXCEPTION",
    ):
        assert token in sql, f"0010/rollback.sql 守卫缺少 {token!r}"

    dropped_tables = []
    dropped_seqs = []
    for st in stmts:
        if isinstance(st, DropStmt):
            assert not st.missing_ok
            for obj in (st.objects or ()):
                parts = [n.sval for n in obj if hasattr(n, "sval")]
                if st.removeType == ObjectType.OBJECT_TABLE:
                    dropped_tables.append(parts)
                elif st.removeType == ObjectType.OBJECT_SEQUENCE:
                    dropped_seqs.append(parts)
    assert dropped_tables == [
        ["public", "sync_deleted_identities"],
        ["public", "sync_trade_operations"],
        ["public", "sync_training_records"],
        ["public", "sync_training_epochs"],
    ]
    assert dropped_seqs == [["public", "sync_settled_seq"]]


def test_migration_0010_readme_and_0009_pr292_sha_pinning():
    """0010/README.md 与 0009/rehearse.sh 五件套均须锚定 PR#292 SHA，不跟随移动 HEAD。"""
    readme_text = (MIG_0010 / "README.md").read_text(encoding="utf-8")
    for token in ("since_seq = 0", "ACCESS EXCLUSIVE", "ALLOW_DROP_POPULATED_SYNC_SETTLED", "14"):
        assert token in readme_text, f"0010/README.md 缺少关键说明 {token!r}"

    assert (MIG_0010 / "rehearse.sh").is_file()

    rehearse_0009 = (MIG_0009 / "rehearse.sh").read_text(encoding="utf-8")
    assert f'POST_0009_SHA="{PR292_MERGE_SHA}"' in rehearse_0009, "0009/rehearse.sh 必须锚定 PR#292 commit SHA"
    for pinned_path in (
        "${POST_0009_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "${POST_0009_SHA}:backend/sql/schema.sql",
        "${POST_0009_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt",
        "${POST_0009_SHA}:backend/qmt_pilot_db.py",
    ):
        assert pinned_path in rehearse_0009, f"0009/rehearse.sh 缺少 pinned 基线 {pinned_path!r}"
    assert "from qmt_pilot_db import" not in rehearse_0009, (
        "0009/rehearse.sh 不得直接导入工作区 HEAD qmt_pilot_db（应从 PR#292 SHA 提取）"
    )


# ---- WP-B4: 0011_sync_state_stream 与 0010 PR#294 SHA 锚定 ----

MIG_0011 = MIG_0009.parent / "0011_sync_state_stream"
PR294_MERGE_SHA = "025e4fc804bb9b48259893098daf945affd6dc2c"


def test_migration_0011_forward_sql_contract():
    """0011/forward.sql 须严格仅创建 3 张 sync_* 表 + 1 个独立序列 + users 3 个 B 路列。"""
    from pglast.ast import AlterTableStmt, CreateSeqStmt, CreateStmt, IndexStmt, TransactionStmt

    fwd_path = MIG_0011 / "forward.sql"
    assert fwd_path.is_file(), f"缺失 {fwd_path}"
    sql = fwd_path.read_text(encoding="utf-8")
    assert "IF NOT EXISTS" not in sql.upper(), "0011/forward.sql 禁止 IF NOT EXISTS 幂等掩盖"

    stmts = [raw.stmt for raw in pglast.parse_sql(sql)]
    assert isinstance(stmts[0], TransactionStmt), "0011/forward.sql 首条语句须为 BEGIN"
    assert isinstance(stmts[-1], TransactionStmt), "0011/forward.sql 末条语句须为 COMMIT"

    created_tables = [
        _schema_rel_name(st.relation) for st in stmts if isinstance(st, CreateStmt)
    ]
    assert created_tables == [
        ("public", "sync_user_settings"),
        ("public", "sync_review_archives"),
        ("public", "sync_pending_states"),
    ], f"0011 必须严格按序仅创建 3 张 B 路表: {created_tables!r}"

    created_seqs = [
        ((st.sequence.schemaname or ""), st.sequence.relname)
        for st in stmts
        if isinstance(st, CreateSeqStmt)
    ]
    assert created_seqs == [("public", "sync_state_seq")], f"0011 必须仅创建 1 个序列: {created_seqs!r}"

    for st in stmts:
        if isinstance(st, (CreateStmt, CreateSeqStmt, IndexStmt)):
            assert not getattr(st, "if_not_exists", False)

    users_alters = [
        st for st in stmts
        if isinstance(st, AlterTableStmt) and _schema_rel_name(st.relation) == ("public", "users")
    ]
    assert users_alters, "0011/forward.sql 必须向 public.users 追加 B 路计数列"
    added_cols = set()
    added_checks = set()
    for alt in users_alters:
        for cmd in (alt.cmds or ()):
            if cmd.subtype.name == "AT_AddColumn" and getattr(cmd, "def_", None) is not None:
                added_cols.add(cmd.def_.colname)
            elif cmd.subtype.name == "AT_AddConstraint" and getattr(cmd, "def_", None) is not None:
                if getattr(cmd.def_, "conname", None):
                    added_checks.add(cmd.def_.conname)

    expected_cols = {
        "sync_live_review_archives",
        "sync_total_review_archives",
        "state_seq_watermark",
    }
    assert added_cols == expected_cols, f"public.users 新增 B 路列不一致: {added_cols!r}"
    assert added_checks == {
        "ck_users_sync_state_nonneg",
        "ck_users_sync_archives_total_ge_live",
    }
    for token in ("convalidated = true", "indisvalid", "indisready"):
        assert token in sql, f"0011/forward.sql 预检须校验约束/索引有效性 {token!r}"


def test_migration_0011_rollback_sql_contract_and_0010_pinning():
    """0011/rollback.sql 锁序/fail-closed 守卫与 0010/rehearse.sh 锚定 PR#294 SHA。"""
    from pglast.ast import DropStmt, LockStmt, TransactionStmt
    from pglast.enums import ObjectType

    rb_path = MIG_0011 / "rollback.sql"
    assert rb_path.is_file(), f"缺失 {rb_path}"
    sql = rb_path.read_text(encoding="utf-8")
    assert "IF EXISTS" not in sql.upper(), "0011/rollback.sql 禁止 IF EXISTS"

    stmts = [raw.stmt for raw in pglast.parse_sql(sql)]
    assert isinstance(stmts[0], TransactionStmt)
    assert isinstance(stmts[-1], TransactionStmt)

    locks = []
    for idx, st in enumerate(stmts):
        if isinstance(st, LockStmt):
            rels = [_schema_rel_name(r) for r in (st.relations or ())]
            locks.append((idx, rels, st.mode))
    assert [r for _, rels, _ in locks for r in rels] == [
        ("public", "users"),
        ("public", "sync_user_settings"),
        ("public", "sync_review_archives"),
        ("public", "sync_pending_states"),
    ], f"0011/rollback.sql 锁序必须为 users -> B 表: {locks!r}"

    for token in (
        "kline.rollback_confirm",
        "ALLOW_DROP_POPULATED_SYNC_STATE",
        "sync_live_review_archives",
        "state_seq_watermark",
        "RAISE EXCEPTION",
    ):
        assert token in sql, f"0011/rollback.sql 守卫缺少 {token!r}"

    dropped_tables = []
    dropped_seqs = []
    for st in stmts:
        if isinstance(st, DropStmt):
            assert not st.missing_ok
            for obj in (st.objects or ()):
                parts = [n.sval for n in obj if hasattr(n, "sval")]
                if st.removeType == ObjectType.OBJECT_TABLE:
                    dropped_tables.append(parts)
                elif st.removeType == ObjectType.OBJECT_SEQUENCE:
                    dropped_seqs.append(parts)
    assert dropped_tables == [
        ["public", "sync_pending_states"],
        ["public", "sync_review_archives"],
        ["public", "sync_user_settings"],
    ]
    assert dropped_seqs == [["public", "sync_state_seq"]]

    rehearse_0010 = (MIG_0010 / "rehearse.sh").read_text(encoding="utf-8")
    assert f'POST_0010_SHA="{PR294_MERGE_SHA}"' in rehearse_0010
    for pinned_path in (
        "${POST_0010_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
        "${POST_0010_SHA}:backend/sql/schema.sql",
        "${POST_0010_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt",
        "${POST_0010_SHA}:backend/qmt_pilot_db.py",
    ):
        assert pinned_path in rehearse_0010, f"0010/rehearse.sh 缺少 pinned 基线 {pinned_path!r}"
    assert "from qmt_pilot_db import" not in rehearse_0010
