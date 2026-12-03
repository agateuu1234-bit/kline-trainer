# Migration 0006 · `training_sets.file_path` 统一为规范单层相对 `.zip` 文件名

> ⛔ **NAS 上线与已有卷迁移总控唯一入口**：完整 NAS `rsync`、`diff -q` 逐字节核对、`.env` 保留与零口令回显认证、`P6` 迁移序列、`P6b` 门控、`P8` 脱敏绑定校验及 `P12`/`P15`/`P16` 门控，请统一遵循 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md)。本文件聚焦本 migration 契约、只读五态分诊语义、回滚顺序与本地 Docker 演练。

## 变更内容

| # | 对象 | 从 | 到 |
|---|---|---|---|
| 1 | `training_sets` 约束 | 无 `file_path` 格式约束 | `CONSTRAINT ck_training_sets_file_path_relative CHECK (file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$' AND position('..' in file_path) = 0 AND char_length(file_path) <= 255)` |
| 2 | `training_sets.file_path` 注释 | 无 | `'相对训练组根目录的规范单层 .zip 文件名（如 000001.SZ_1756656000.zip）；禁止绝对路径、目录分隔符与 ..。'` |

## 为什么要改

`training_sets.file_path` 此前存放容器路径 `/data/training-sets/<code>_<start>.zip`，使数据库元数据耦合容器内部挂载路径，且无 DB 层约束拦截路径穿越、目录分隔符、非 ASCII 字符或超长文件名。

本 migration 在数据库层 fail-closed 钉死单层规范相对 `.zip` 文件名：
- 仅允许以 ASCII 字母/数字开头、仅含 `[A-Za-z0-9._-]` 且以小写 `.zip` 结尾；
- 禁止 `..`、`\`、`/`、空白或控制字符；
- 总长度不超过 `255` 字符。

## 存量数据前置与五态断点恢复协议

因 `0005/forward.sql`（若目标库仍带 `DEFAULT 1`）、[`docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql`](../../../../docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql)（存量 3 行迁移，简称 `p11c`）与 `0006/forward.sql`（DDL）分事务提交：
- 若未完成 `p11c` 直接对存量绝对路径表执行 `0006/forward.sql`，`ADD CONSTRAINT` 会触发 SQLSTATE `23514`（`ck_training_sets_file_path_relative`）并整体回滚；
- 若在 `p11c` 提交后、`0006/forward.sql` 提交前发生断连或中断，无条件重跑 `p11c` 会被身份闸拒绝。

所有已有数据卷必须先**只读执行唯一权威分诊产物 [`triage.sql`](./triage.sql)**（内联文本如下，由 `test_migration_0006_readme_triage_sql_matches_canonical_file` 校验与 `triage.sql` 逐字节相等，且由 `rehearse.sh` 与 NAS 部署手册直接执行同一文件）：

```sql
-- 0006 唯一权威只读五态分诊 SQL（S-PRE0005 / S0 / S1 / S2 / S-UNKNOWN）
-- 禁止在 BEGIN READ ONLY 事务中使用 CREATE TEMP TABLE（PG15 会拒绝），全程仅用 CTE。
-- 判定优先级：S-UNKNOWN 严厉兜底优先，只有全部条件正相匹配才进入合法状态。

BEGIN READ ONLY;

WITH p11c_old_expected (
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
) AS (
    VALUES
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1756656000::bigint, 1777996799::bigint,
         2::integer, '/data/training-sets/000001.SZ_1756656000.zip'::text, 'd05c7a27'::char(8)),
        ('600519.SH'::varchar(10), '600519.SH'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '/data/training-sets/600519.SH_1762099200.zip'::text, '3ed63584'::char(8)),
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '/data/training-sets/000001.SZ_1762099200.zip'::text, '3b487658'::char(8))
),
p11c_new_expected (
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
) AS (
    VALUES
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1756656000::bigint, 1777996799::bigint,
         2::integer, '000001.SZ_1756656000.zip'::text, 'd05c7a27'::char(8)),
        ('600519.SH'::varchar(10), '600519.SH'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '600519.SH_1762099200.zip'::text, '3ed63584'::char(8)),
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '000001.SZ_1762099200.zip'::text, '3b487658'::char(8))
),
stats AS (
    SELECT
        (SELECT count(*) FROM public.training_sets) AS n_total,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_old_expected
        ) AS x) AS old_extra,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_old_expected
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
        ) AS x) AS old_missing,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_new_expected
        ) AS x) AS new_extra,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_new_expected
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
        ) AS x) AS new_missing
),
con_meta AS (
    SELECT count(*) AS con_any,
           count(*) FILTER (
               WHERE con.contype = 'c' AND con.convalidated = true
           ) AS con_valid
      FROM pg_constraint con
      JOIN pg_class c     ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'training_sets'
       AND con.conname = 'ck_training_sets_file_path_relative'
),
sv_meta AS (
    SELECT count(*) AS sv_col_count,
           max(pg_get_expr(d.adbin, d.adrelid)) AS sv_default
      FROM pg_attribute a
      JOIN pg_class c     ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef d
             ON d.adrelid = a.attrelid
            AND d.adnum   = a.attnum
     WHERE n.nspname = 'public'
       AND c.relname = 'training_sets'
       AND c.relkind = 'r'
       AND c.relpersistence = 'p'
       AND a.attname = 'schema_version'
       AND NOT a.attisdropped
)
SELECT s.n_total,
       s.old_extra,
       s.old_missing,
       s.new_extra,
       s.new_missing,
       cm.con_any,
       cm.con_valid,
       sm.sv_default,
       CASE
           WHEN s.n_total = 3
            AND s.old_extra = 0 AND s.old_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default = '1'
               THEN 'S-PRE0005'
           WHEN s.n_total = 3
            AND s.old_extra = 0 AND s.old_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S0'
           WHEN s.n_total = 3
            AND s.new_extra = 0 AND s.new_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S1'
           WHEN s.n_total = 3
            AND s.new_extra = 0 AND s.new_missing = 0
            AND cm.con_any = 1 AND cm.con_valid = 1 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S2'
           ELSE 'S-UNKNOWN'
       END AS state
  FROM stats s
  CROSS JOIN con_meta cm
  CROSS JOIN sv_meta sm;

ROLLBACK;
```

### 权威五态判定与恢复动作表（`S-UNKNOWN` 严厉兜底优先）

| 状态 | 精确判定条件 | 允许执行动作 | 禁止动作 |
|---|---|---|---|
| **S-PRE0005（未脱 `DEFAULT 1`）** | `n_total=3` 且 `old_extra=0` 且 `old_missing=0` 且 `con_any=0` 且 `sv_default = '1'` | **仅执行** `0005/forward.sql`（去掉 `DEFAULT 1`）→ 复跑 `triage.sql` 确认进入 `S0` | ⛔ **严禁对中间 62 项库跑新版 63 项 P6b**；禁止跳过 `p11c` |
| **S0（`0005` 基线，迁移前）** | `n_total=3` 且 `old_extra=0` 且 `old_missing=0` 且 `con_any=0` 且 `sv_default IS NULL` | 执行 `p11c` → 复跑 `triage.sql` 确认进入 `S1` → 执行 `0006/forward.sql` → 复跑 `triage.sql` 确认进入 `S2` → 同步并跑新版 P6b（63/63 PASS） | 跳过 `p11c` 直接跑 `0006/forward.sql` |
| **S1（半迁移：`p11c` 已提交、DDL 未落地）** | `n_total=3` 且 `new_extra=0` 且 `new_missing=0` 且 `con_any=0` 且 `sv_default IS NULL` | **跳过 `p11c`**，直接续跑 `0006/forward.sql` → 复跑 `triage.sql` 确认进入 `S2` → 同步并跑新版 P6b（63/63 PASS）（若需回退旧镜像，先跑 `p11c-rollback` 再按 `b9ceb359` 62 项 P6b 核验） | **严禁重跑 `p11c`** |
| **S2（已完成）** | `n_total=3` 且 `new_extra=0` 且 `new_missing=0` 且 `con_any=1` 且 `con_valid=1` 且 `sv_default IS NULL` | **跳过 `p11c` 与 `0006/forward.sql`**，同步并直接执行新版 P6b 硬门（`38 列 + 16 约束 + 9 索引 = 63 项` PASS） | **严禁重跑 `p11c` 或盲目 `P6-RESET`** |
| **S-UNKNOWN（异常现场）** | 除上述四个确定态外的**一切**情况（含 `DEFAULT 1` 却行漂移/已是相对路径/`con_any > 0`、`con_any > 0` 且 `con_valid = 0` 即 `NOT VALID` 或同名非 CHECK、`con_any > 1`、行数 ≠ 3、7 元组任一列不符） | **立即停机**，只读导出 `training_sets`、`pg_constraint` 与 `schema_version` 默认值现场供人工排查 | **严禁任何写库或 `P6-RESET` 销毁操作** |

> 每一步提交后必须复跑 `triage.sql` 确认状态推进，严禁跳过复诊或凭印象跳转。

## 回滚顺序（连带回退旧版 API 镜像时）

`0006/rollback.sql` 仅删除 `ck_training_sets_file_path_relative` 约束并清空 `file_path` 列注释，无数据损失，故同 `0005` 刻意不设 `kline.rollback_confirm` 破坏性守卫。

若需回退到仍读取 `/data/training-sets/...` 容器绝对路径的旧版 API 镜像，**必须严格按顺序执行**（先改回旧数据却未删约束会触发 `23514`）：
1. 停止所有写者与对外入口；
2. 执行 `0006/rollback.sql`（移除 `ck_training_sets_file_path_relative`）；
3. 执行 [`docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql`](../../../../docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql)（`p11c-rollback` 内置前置 `pg_constraint` 校验，未删约束时自动拒跑），回到 `S0`；
4. 复跑 `triage.sql` 确认回到 `S0` 且 3 行均恢复容器路径、生命周期 4 列完好，并用历史基线提交 `b9ceb359` 的 `2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 验证 **62/62 PASS** 后，方可启回旧版镜像。

## 本地 Docker 演练（`rehearse.sh`）

```bash
# Stage 1（schema.sql / p6b 尚在 0005 基线阶段使用）
./rehearse.sh --stage1

# Stage 2（全量模式：含新版 schema.sql / p6b 63/63 / p11 / p15 / 三方指纹校验）
./rehearse.sh

# Stage 2（辅助生成新版 business_catalog_fingerprint.txt 与完整 pg_catalog P6b 快照定义）
./rehearse.sh --generate-snapshot
```
