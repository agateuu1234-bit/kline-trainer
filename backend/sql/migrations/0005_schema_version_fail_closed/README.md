# Migration 0005 · `training_sets.schema_version` 去掉 `DEFAULT 1`

一项变更，同一次 `CONTRACT_VERSION` bump（1.14 → 1.15）覆盖。
（0004 是三项合一，本次只有这一项。）

## 变更内容

| # | 对象 | 从 | 到 |
|---|---|---|---|
| 1 | `training_sets.schema_version` | `INTEGER NOT NULL DEFAULT 1` | `INTEGER NOT NULL`（无默认值） |

附带：给该列加一条说明注释，写明「刻意不设默认值」。
⚠️ 该注释文字与 `backend/sql/schema.sql` 里那条**逐字一致**，由
`test_migration_0005_comment_text_is_byte_identical_to_schema_sql` 钉住。

## 为什么要改

有 `DEFAULT 1` 时，漏填该列的 `INSERT` 会被 PostgreSQL **静默补成 1** ——
第 2 代产物被标成第 1 代，写入方毫无察觉，错误一路流到 App 读取端才显形
（而那时已经无从分辨「这是真的第 1 代」还是「漏填被补的」）。

去掉默认值、**保留** `NOT NULL` ⇒ 漏填当场报
`null value in column "schema_version" ... violates not-null constraint`。

⚠️ 本次**不校验值对不对**：写 `schema_version = 99` 仍会被接受。钉死取值范围需要
`CHECK` 约束，且要先处理存量 1 / 2 两代共存，属另一条判据（见 spec §7）。

## Rollback 风险评估

**本次 rollback 无数据风险。** 理由：

- `DROP DEFAULT` / `SET DEFAULT` 只改列的**元数据**，PostgreSQL 不重写任何已有行；
- 回滚不删表、不改列类型、不收窄长度 ⇒ 没有既有数据会被截断或删除。

⛔ **「声称无风险」比「声称有风险」更需要证明。** 所以这条断言由同目录
`rehearse.sh` 的 **Part 3** 在真 PostgreSQL 上实地跑出来 —— 不是写在这里就算。

因此 `rollback.sql` **刻意不设**破坏性确认守卫（0004 的那一份有
`kline.rollback_confirm = 'I_HAVE_A_BACKUP'` 一道）。那道守卫的存在理由是
「真有东西会丢」；为一个不存在的风险加确认步骤，只会让下一个读者以为这里有风险。

⚠️ 回滚**之后**的副作用（不是数据损失，但要知道）：默认值装回去之后，漏填
`schema_version` 的写入会重新被静默补成 1。回滚只应在「本片引入的 fail-closed
行为本身导致停机」时执行。

## 怎么跑

```bash
# 演练（需要本机 Docker）
./rehearse.sh

# 应用到真库
psql -d <db> -v ON_ERROR_STOP=1 -f forward.sql

# 回滚
psql -d <db> -v ON_ERROR_STOP=1 -f rollback.sql
```

## 怎么在 NAS 上应用（唯一权威入口已收敛至部署手册）

> ⛔ **自 Migration `0006` 合入起，NAS 已有生产卷的迁移与验证统一由 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md) 作为唯一权威规程总控**，不再在本节维护独立的「同步 P6b 并在 `0005` 后立刻跑 P6b」步骤。
>
> **原因（防 62 项中间库误撞 63 项最终 HEAD P6b）**：
> - `0005` 合入并经过 `0006` 收口后，仓库 HEAD 的 P6b 闸门校验的是含 `ck_training_sets_file_path_relative` 在内的 **63 项最终形状**（`38 列 + 16 约束 + 9 索引`）；
> - 对仍带 `DEFAULT 1` 的库（`S-PRE0005`）刚跑完 `0005/forward.sql` 时，数据库处于 **62 项中间状态（`S0`）**，此时**严禁**对它直接执行最终 HEAD 的 63 项 P6b（否则必报 `FAIL-missing`），也严禁在此阶段走破坏性 `P6-RESET`；
> - 正确流程请直接按 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md)（P4 同步全部迁移与 runbook SQL + 卷身份分流 + P6 唯一有序迁移序列）执行：`0006/triage.sql` 只读五态分诊 → `0005/forward.sql`（若处于 `S-PRE0005`）→ 复诊进 `S0` → `p11c` → 复诊进 `S1` → `0006/forward.sql` → 复诊进 `S2` → 再运行最终 HEAD P6b。

### 变量自检（`$WT` 已与部署手册对齐）

先 `cd` 到**你要部署的那份代码**所在目录，然后：

```bash
NAS=agate1234@192.168.5.229
DIR=/vol1/1000/agate1234/kline-trainer
WT="$(git rev-parse --show-toplevel)"
```

**自检 —— 确认 `$WT` 指向仓库根目录且包含本次迁移改动**：

```bash
echo "NAS=$NAS"; echo "DIR=$DIR"; echo "WT=$WT"
ls "$WT" | grep -cE '^(backend|docs)$'
grep -c 'schema_version INTEGER NOT NULL,' "$WT/backend/sql/schema.sql"
grep -c 'schema_version INTEGER NOT NULL DEFAULT 1,' "$WT/backend/sql/schema.sql"
test -f "$WT/backend/sql/migrations/0005_schema_version_fail_closed/forward.sql" && echo FORWARD_EXISTS
echo VARS_OK
```

- ✅ 三行都有值；三个计数依次是 **2 / 1 / 0**；并打印 `FORWARD_EXISTS` 与 `VARS_OK`
- ❌ 第二个计数是 0 而第三个是 1 ⇒ 你站的这份代码**还是旧的**，先切到合并后的仓库目录
- ❌ 变量为空 ⇒ **停止**。空的 `$DIR` 会让后面的 `rsync` 作用到 NAS 的家目录上

> ⚠️ 自检刻意**正反各问一次**（新那行在不在 + 旧那行在不在）：只问「新的在不在」时，
> 一份把两行都写进去的畸形文件也会通过。
> ℹ️ `docs/runbooks/2026-08-24-qmt-nas-deployment.md` P4 中的 `$WT` 定义现已统一修正为**仓库根目录**（与 `$WT/backend/...`、`$WT/docs/...` 及上式 `git rev-parse --show-toplevel` 完全一致）。

### 已有 NAS 生产卷的迁移与验证步骤

请直接转至 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md) 的 **P4（文件同步与逐字节核对）→ P5-pre（卷身份三路分流与零口令回显认证）→ P6（已有生产卷唯一有序迁移规程）→ P6b（仅在到达 `S2` 终态后执行最终 HEAD P6b）**。

> ⚠️ 本仓**没有迁移编排器**（没有「记录哪些迁移已经跑过」的表），`0004` 与 `0006` 均遵循同一形态。
> 对 `0005` / `p11c` / `0006` 的现状判定统一以 [`0006/triage.sql`](../0006_training_sets_relative_file_path/triage.sql) 为唯一只读真源，不得凭记忆跳步，也不得对中间 `S0`/`S1` 态提前执行最终 HEAD 63 项 P6b。
> 若库比 `0005` 落后更多（例如缺 `0004` 的 `stock_coverage` / `DOUBLE PRECISION`），先停机按 `0004/README.md` 人工确认处置，禁止反复盲试。

### 要回滚怎么办

仅回滚 `0005`（在已按 `0006/README.md` 顺序先行回滚 `0006/rollback.sql → p11c-rollback` 回到 `S0` 且需要回退到带 `DEFAULT 1` 的历史形状时）可用 `psql -d <db> -v ON_ERROR_STOP=1 -f rollback.sql` 执行本目录 `rollback.sql`。本次回滚**无数据风险**（只改列的元数据，不重写任何已有行，已由同目录 `rehearse.sh` 的 Part 3 在真数据库上实证）。
⚠️ 回滚之后仓库 HEAD 的 P6b 会报 `FAIL-default-drift` —— 因为闸门快照记的是**新形状**。
回滚是「本片的 fail-closed 行为本身导致停机」时的应急手段，不是常规操作。
