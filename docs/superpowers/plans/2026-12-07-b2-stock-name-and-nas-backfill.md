# B2 `stock_name` 中文名修复与飞牛 NAS 存量 4,219 包回填实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (or superpowers:subagent-driven-development) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复 `backend/generate_training_sets.py` 中 B2 `_stock_name_of` 写死股票代码的问题（改为 fail-closed 读取 `public.stocks.name`），并通过纯标准库离线原子回填工具将飞牛 NAS 上存量 4,219 个 v3 训练包（`.zip` 内 SQLite `meta.stock_name` 与 PostgreSQL `training_sets.stock_name` / `content_hash`）回填为权威 QMT 中文名并完成全量门禁验收。

**Architecture:**
1. **后端代码修复（Part 1）**：在 `backend/generate_training_sets.py` 新增 `async def _fetch_stock_name(conn, stock_code: str) -> str`（在按股锁 `IMPORT_GEN_LOCK_KEY` 持锁期间、且在 `load_gating_inputs` 早退检查通过之后查询 `SELECT name FROM public.stocks WHERE code = $1`），缺失或空白/异常名称按 `GenerateSkipException` fail-closed 拒绝；更新受影响 test fake（`_FakeConn` / `_MultiStockFakeConn` / `_RealDataPilotConn`）并补齐中文名透传与 fail-closed 回归单测。
2. **NAS 4,219 存量回填（Part 2）**：编写无外部依赖的 Python 3.11+ 标准库单运维离线维护工具 `backend/scripts/backfill_stock_names.py`（先本地单测通过，再上 NAS 执行；全程仅限单名运维在停掉 `api` 后串行操作，去掉并发锁/密封/无人值守状态机）。采用「停 `api` 静默并核验 NAS 宿主机 `/usr/bin/psql`（15.8）直连 `127.0.0.1:5433`（`kline-trainer-db-1`, PG 15.12，绝不经 `docker exec`）→ 原子 `pg_dump -Fc`、`fsync` 并通过一次性临时库实测 `pg_restore` 验证 4,219 行可恢复性 → 采集全 13 列基线，独立输入目录 `.backfill-tmp/inputs-<run_id>/` 与独占 `run-<run_id>/` 分离 → `prepare` 绑定实盘 `target_dir` 规范路径及 `st_dev/st_ino` 写入 manifest、`ensure_durable_dir` 无条件逐级 `fsync` 祖先目录、完成 4,219 硬链接备份与隔离区 4 进程重打包（`os.chmod(..., 0o644)` 保证 API 可读）→ `apply` 在修改实盘前逐一核验目标目录绑定（realpath/`st_dev`/`st_ino`）、manifest/CSV SHA-256、实盘零 `*.tmp`、全量 staged/backup `.zip` CRC32 与 PG `all_old` 只读态（任一失败零实盘改动），随后原子替换 `.zip` + `fsync_dir(target_dir)`（保持 `training-sets/` `inode=55220` 不变）再单事务 `\copy` + 8 字段乐观锁 `UPDATE public.training_sets`（若 `psql` 报错或中断则保持 `api` 离线，**绝不盲目自动回滚**，先以 `check-pg-state` 对全部 4,219 ID 的 `(stock_name, content_hash)` 做精确逐行分类后再决定幂等 `restore-backup --confirm-pg-is-old`、`verify-disk` 或已验 `pg_dump` 兜底）→ 停服态全量 4,219 核验（含全量文件权限可读性）与 P6b → 启服后三市场回环只读烟测（失败立即停 `api`）→ Gates 1–4 全过后人工删除临时运行目录并保留 `backups/`」策略。

**Tech Stack:** Python 3.11+ (`sqlite3`, `zipfile`, `zlib`, `hashlib`, `csv`, `json`, `os`, `concurrent.futures`, `asyncpg`, `pytest`), PostgreSQL 15.12 (`psql` / `pg_dump` / `pg_restore`), Docker Compose (`kline-trainer`).

**Spec / Source of Truth:** 用户确认的需求与只读盘点结论（基线 `origin/main @ 1bd3ade1`；QMT SMB `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj/stock_universe_with_name.csv` 与 `export_log.csv` 100% 一致覆盖 NAS 4,219 股；已拍板决策 `1A / 2A / 3A / 4A`）。

---

## Global Constraints

1. **禁止改动 `ios/**`**：全程 `git diff --name-only origin/main -- ios/` 必须为空。
2. **禁止改动 `backend/import_csv.py`（决策 2A）**：本 PR 仅修复 B2 与存量回填；B1 从文件名取名导致 `*ST` 变 `星ST` 与去空格的 122 股差异仅在验收报告中如实披露，另单处理。
3. **权威中文名口径（决策 1A）**：原样保留 QMT `stock_universe_with_name.csv` / `export_log.csv` 官方简称（含 51 股全角 `Ａ`/`Ｂ`、33 股内部半角空格如 `五 粮 液`、89 股 `*ST` 如 `*ST美丽`），不做 NFKC 或去空格改写。
4. **Fail-Closed 策略（决策 3A）**：`public.stocks` 缺行、或 `name` 非字符串 / `strip()` 后为空 / 含 Unicode 控制字符（`unicodedata.category(ch) == "Cc"`，覆盖 ASCII C0/DEL 及 C1 如 `U+009B`）/ `len(name) > 50` 时，必须抛 `GenerateSkipException`，绝不静默退回 `stock_code`；同时保留旧 `_stock_name_of` 仅供历史 P4 `backend/rebuild_training_sets.py` 兼容，不破坏 `test_rebuild_training_sets.py` 七元组契约。
5. **全量存量范围与双备份（决策 4A）**：回填全部 4,219 行（含过期 `reserved=20` 与已确认 `sent=10`），严禁修改 `status`、`lease_id`、`reserved_at`、`lease_expires_at`、`start_datetime`、`end_datetime`、`schema_version`、`file_path`、`created_at`。先停 `api` 消除所有写者后再采集全 13 列基线并完成 `pg_dump -Fc` 与 `cp -al` / `os.link` 4,219 个旧 `.zip` 备份，待用户验收后再决定清理。
6. **契约与 Schema 冻结约束**：保持 `CONTRACT_VERSION = "1.19"`、`SCHEMA_VERSION = 3`、`PRAGMA user_version = 3`、`ZipInfo(date_time=(1980,1,1,0,0,0), compress_type=ZIP_DEFLATED, external_attr=(S_IFREG|0o644)<<16)`；`public.training_sets` 保持 13 列（**无 `file_size` 列**），仅更新 `stock_name` 与 `content_hash` 两列，并满足 P6b 63 项硬门。
7. **安全与运维红线**：严禁打印/提交 `.env` 或凭据；严禁启动 `scheduler`；严禁未授权开启 `tailscale serve`；严禁改变 NAS `training-sets/` 目录 `inode=55220`（`uid=1000, gid=1001`）。
8. **单运维离线维护窗口约定（方案 A，用户拍板）**：回填全程必须在 `kline-trainer-api-1` 停止的离线维护窗口内由**单一运维人员串行执行**各 CLI 步骤，已有 `pg_dump -Fc` 与全量硬链接静态备份作为兜底；刻意取消多操作者并发文件锁、只读权限密封与无人值守自动清理状态机以保持工具简单可靠。若 `apply` 中 `psql` 失败或中断，**绝不盲目自动回滚磁盘**，必须保持 `api` 停止并输出人工核查指引，先确认被中断的宿主机 `psql` 进程已退出且 `pg_stat_activity` 中**任意状态**（含 `idle in transaction` 等全部状态）均零 `kline_backfill_apply` 后台连接、PG 状态明确后再决定执行 `restore-backup --confirm-pg-is-old` 或 `verify-disk`。

---

## Review Focus

以下 5 类高风险边界条件必须在对应 Task 的测试中明确覆盖，不允许仅靠肉眼推断：

1. **缺失/空白/Unicode 控制字符/`>50` 字符 `stocks.name` 的 fail-closed 隔离**：`generate_one_training_set` 在 `public.stocks` 无对应行、或 `name` 为 `""` / `"   "` / `"a\nb"` / `"平安\u009b银行"`（C1 控制符）/ 51 字符时，必须在获取 `B2_GENERATION_LOCK_KEY` 之前抛 `GenerateSkipException`，磁盘产 0 个 `.zip`、PG 产 0 行，且 `generate_batch` 跳过该股继续处理下一只合格股。（Task 1 测试覆盖）
2. **早退不变量与锁序约束**：缺少 `stock_coverage` 行的股票仍必须在 `load_gating_inputs` 早退，不得多出 `SELECT name FROM public.stocks` 往返、也不得触碰 `B2_GENERATION_LOCK_KEY`；存在覆盖行的股票必须在 `IMPORT_GEN_LOCK_KEY` 持锁内、且在 `load_gating_inputs` RR 快照提交之后、获取 `B2_GENERATION_LOCK_KEY` 之前查询 `public.stocks`。（Task 1 测试覆盖）
3. **包身份与 PG 行全字段绑定及确定性重打包**：`prepare` 必须校验全部 PG 行唯一性（`id`、`stock_code`、`file_path` 无重复）、`schema_version == 3`、`file_path == f"{stock_code}_{start_datetime}.zip"`；`repack_one_zip` 必须绑定并校验 `expected_old_crc32`、`expected_old_stock_name`、`expected_start_datetime`、`expected_end_datetime`、`user_version == 3` 与单成员名 `<stock_code>_<start>.db`，并在重打包后通过 `training_set_validate.validate_training_set_zip` 兼容校验且保持 9 周期 `klines` 行数不变。（Task 2 测试覆盖）
4. **输入隔离、目标绑定、无条件全祖先 `fsync`、替换前只读全验、精确 PG 状态分类与幂等恢复**：
   - **独立输入目录、目标目录绑定与无条件全祖先持久屏障**：`export-mapping` 与基线快照放在独立输入目录 `.backfill-tmp/inputs-<run_id>/`；`prepare_backfill` 仅操作全新的 `run_dir = .backfill-tmp/run-<run_id>/` 与 `backup_dir`（均以 `exist_ok=False` 严格拒止覆盖）、要求 `target_dir`/`run_dir`/`staging_dir`/`backup_dir` 规范路径互异、校验 `target_dir`/`run_dir`/`backup_dir` 同 `st_dev`；`ensure_durable_dir(path, existing_ancestor)` 从真实无符号链接的 `existing_ancestor` 起向下逐级建目录并**无论中间目录是否已存在均无条件对每一级父目录及目标目录执行 `fsync_dir`**（即使上次在 `mkdir` 后、`fsync` 前崩溃，重试仍强制补齐全部 `fsync`）；将重打包产物设为 `0o644`（API 可读）并原子写入且 `fsync` `pg_update.csv` 与 `backfill_manifest.json`（绑定记录 `target_dir` 规范 realpath、`target_st_dev`、`target_st_ino` 以及 `csv_sha256`、`expected_count`、`run_id`、`staging_dir`、`backup_dir`）；
   - **替换前全量只读检验（失败零实盘触碰）**：`apply_backfill` 与 `restore_backup` 在改动 `target_dir` 中任何文件前，必须校验 live `target_dir` 的 `realpath`、`st_dev`、`st_ino` 与 manifest 完全一致（防止传错目标目录乃至误覆写备份目录）；`apply_backfill` 还会继续校验：(1) `run_dir` 与 manifest 路径及 `expected_count`、`pg_update.csv` 的 `csv_sha256` 及逐行内容一致；(2) `target_dir` 中**没有任何 `*.tmp` 文件**（不止限定特定前缀）；(3) `staging_dir` 全量新 `.zip` 的 CRC32 与 `backup_dir` 全量旧 `.zip` 的 CRC32 均精确匹配 manifest；(4) `pg_query_state_fn()` 只读确认 `classify_pg_state == "all_old"`。任一不通过立即抛错退出，**实盘目录 0 字节改动**；
   - **磁盘原子替换、`psql` 失败绝不盲目回滚与精确状态门控恢复 (`check-pg-state` / `restore-backup`)**：`apply_backfill` 经同目录临时硬链接 `os.link(staged, tmp) → os.replace(tmp, target)`（`finally` 清理当次 `tmp`）+ `fsync_dir(target_dir)` 完成落盘后再执行 `pg_exec_fn(sql)`；若磁盘替换中途或 `pg_exec_fn` 失败，**绝不自动覆写磁盘**，抛出诊断错误（保持 `api` 离线）；之后运维必须先确认被中断的宿主机 `psql` 进程已退出，再用 `check-pg-state`（核实 `pg_stat_activity` 中**任意状态**均无 `kline_backfill_apply` 后台会话后，按全部 ID 逐条比对 `(id, stock_name, content_hash)`）得到精确 `"all_old"` 结论并显式传 `--confirm-pg-is-old` 时，`restore_backup` 才再次核验 live `target_dir` 绑定、PG 精确 `"all_old"` 与 `backup_dir` 全量 CRC32，清扫 `.apply.*.tmp`/`.restore.*.tmp`、按 inode 检查+临时硬链接+`os.replace` 幂等恢复旧包、`fsync_dir(target_dir)` 并执行 `verify_disk_backfill(expected=old)`。（Task 2 测试覆盖）
5. **特殊字符 `COPY` 导入、全约束乐观锁与真 PostgreSQL 15 事务实测**：`pg_update.csv` 传输 `*ST美丽`、`深振业Ａ`、`五 粮 液` 等含 `*`/全角/空格的名字到临时表并执行带 8 字段精确约束（`id, stock_code, stock_name=old, content_hash=old, start_datetime, end_datetime, schema_version=3, file_path`）的 `UPDATE`，失败或 `ROW_COUNT != expected` 时整事务回滚；除离线单测外，Task 3 在写入 NAS 前用本机一次性 PostgreSQL 15.12 容器实际执行该 `psql` `\copy ... FROM STDIN` 脚本，覆盖「全量成功」与「重置 3 行基线后 2 行命中 + 1 行过期乐观锁触发 `updated row count mismatch: expected 3, updated 2` 回滚并验证 0 行变更」两种场景。（Task 2 + Task 3 + Task 5 覆盖）

---

## File Structure

- Modify: `backend/generate_training_sets.py` — 新增 `_fetch_stock_name(conn, stock_code)`，替换 `generate_one_training_set` 中的 `_stock_name_of(stock_code)` 调用，并标注 `_stock_name_of` 为仅限历史 P4 `rebuild_training_sets.py` 兼容。
- Modify: `backend/tests/test_b2_reconnect_integration.py` — `_FakeConn` 与 `_MultiStockFakeConn` 支持 `SELECT name FROM public.stocks WHERE code=$1`，新增中文名透传、缺失/非法 `stocks.name` fail-closed、早退零额外查询、锁序及 `generate_batch` 跳过续跑测试。
- Modify: `backend/tests/test_qmt_e2e_generation.py` — 更新 `_bundle_conn` 与端到端断言，验证 `training_sets.stock_name` 与 `.zip` 内 `meta.stock_name` 均为 `"平安"`。
- Modify: `backend/tests/test_qmt_pilot.py` — 更新 `_RealDataPilotConn.fetchrow` 支持 `FROM public.stocks` 并断言 `report["items"][0]["stock_name"] == "浦发银行"`。
- Create: `backend/scripts/backfill_stock_names.py` — 纯 Python 3.11+ 标准库单运维离线回填工具（`export-mapping` / `prepare` / `apply` / `check-pg-state` / `restore-backup` / `verify-disk`）。
- Create: `backend/tests/test_backfill_stock_names.py` — 回填工具完整单元测试（覆盖 `repack_one_zip`、`training_set_validate` 联动、同 FS / `inode` 保持、替换前只读全验、`psql` 失败不盲目回滚、显式确认幂等恢复 `restore-backup`、全祖先 `fsync` 重跑与特殊字符 CSV/SQL）。
- Create: `docs/acceptance/2026-12-07-nas-v3-stock-name-backfill-acceptance.md` — 全量回填验收报告。

---

### Task 1: 修复 B2 `generate_training_sets.py` 读取 `public.stocks.name`（TDD）

**Files:**
- Modify: `backend/generate_training_sets.py:740-876`
- Modify: `backend/tests/test_b2_reconnect_integration.py:132-231,657-725` (+ 新增测试在文末)
- Modify: `backend/tests/test_qmt_e2e_generation.py:36-76`
- Modify: `backend/tests/test_qmt_pilot.py:546-595`

**Interfaces:**
- Produces: `async def _fetch_stock_name(conn, stock_code: str) -> str`（在 `backend/generate_training_sets.py`）
- Modifies behavior of: `generate_one_training_set` 与 `generate_batch`（产出 `GeneratedTrainingSet.stock_name`、`.zip` 内 `meta.stock_name`、PG `training_sets.stock_name` 均为 `public.stocks.name` 原文）。

- [ ] **Step 1: 编写失败的测试（在 `test_b2_reconnect_integration.py`、`test_qmt_e2e_generation.py`、`test_qmt_pilot.py`）**

先扩展测试假件并添加覆盖全部中文名行为与 2 个 Review Focus 边界的测试：
1. 在 `backend/tests/test_b2_reconnect_integration.py`：
   - `_FakeConn.__init__` 增加 keyword-only 参数 `stock_name: str | None = "平安银行", has_stock_row: bool = True`；
   - `_FakeConn.fetchrow` 增加 `"FROM public.stocks"` 分支：记录 `self.calls.append("fetch:_fetch_stock_name")`，若 `not self.has_stock_row` 返回 `None`，否则返回 `{"name": self.stock_name}`；
   - `_MultiStockFakeConn.fetchrow` 增加 `"FROM public.stocks"` 分支：读 `st = self.stocks[code]`，若 `not st.get("has_stock_row", True)` 返回 `None`，否则返回 `{"name": st.get("name", code + "测试名")}`；
   - 新增 5 个测试函数并扩展 1 个既有锁序测试：
     - 扩展 `test_gen_takes_stock_lock_before_rr_snapshot`（`backend/tests/test_b2_reconnect_integration.py:1226`）：额外断言 `ops.index("transaction_commit") < ops.index("fetch:_fetch_stock_name") < ops.index("advisory_lock(B2_GEN)")`（确认在 `IMPORT_GEN` 持锁内、RR 事务提交之后、`B2_GEN` 写锁之前读取股名）。
     - `test_generate_one_training_set_propagates_real_stock_name`: 验证 `*ST美丽`、`深振业Ａ`、`五 粮 液` 三种特殊名称原样写入 `gts.stock_name`、`conn.registered[0]["stock_name"]` 以及解压后 SQLite `meta.stock_name`。
     - `test_generate_one_training_set_fails_closed_when_stock_row_missing`: `has_stock_row=False` → `pytest.raises(GenerateSkipException, match="stocks")`；断言 `"advisory_lock(B2_GEN)" not in conn.calls`、`conn.lock_calls == ["lock", "unlock"]`、`conn.registered == []`、`list(tmp_path.iterdir()) == []`。
     - `test_generate_one_training_set_fails_closed_on_invalid_stock_name`: `@pytest.mark.parametrize("bad_name", [None, "", "   ", "\t\n", "平安\n银行", "平安\u009b银行", "x" * 51])`（覆盖 Unicode `Cc` 含 C1 控制符 `\u009b`）→ `pytest.raises(GenerateSkipException)`；断言不触碰 `B2_GENERATION_LOCK_KEY`、不写盘、不登记。
     - `test_early_skip_missing_coverage_does_not_query_stocks_name`: `coverage=None` 早退时断言 `"fetch:_fetch_stock_name" not in conn.calls` 且 `"advisory_lock(B2_GEN)" not in conn.calls`。
     - `test_generate_batch_skips_missing_stock_name_and_continues`: `_MultiStockFakeConn` 含 `000001.SZ`（`has_stock_row=False`）、`000002.SZ`（`name="   "`）、`000003.SZ`（`name="万 科Ａ"`）→ `generate_batch(..., target_count=1)` 成功产出 `000003.SZ` 且 `stock_name == "万 科Ａ"`。
2. 在 `backend/tests/test_qmt_e2e_generation.py`：
   - `_bundle_conn` 改为 `return _FakeConn(_CODE, bars, coverage_row, stock_name="平安")`；
   - `test_real_bundle_drives_real_generate_batch_to_zip` 补充断言 `row["stock_name"] == "平安"` 且 `validated.stock_name == "平安"`。
3. 在 `backend/tests/test_qmt_pilot.py`：
   - `_RealDataPilotConn.fetchrow` 增加 `if "FROM public.stocks" in sql: return {"name": "浦发银行"}`；
   - `test_real_b1_b2_pipeline_roundtrip_under_pilot` 补充断言 `res.report["items"][0]["stock_name"] == "浦发银行"`。

- [ ] **Step 2: 运行新增测试确认按预期失败**

Run:
```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest \
  backend/tests/test_b2_reconnect_integration.py \
  backend/tests/test_qmt_e2e_generation.py \
  backend/tests/test_qmt_pilot.py -q
```
Expected: FAIL（因 `generate_one_training_set` 仍调用 `_stock_name_of(stock_code)` 返回代码且未查询 `public.stocks`）。

- [ ] **Step 3: 在 `backend/generate_training_sets.py` 实现 `_fetch_stock_name` 并接入 `generate_one_training_set`**

1. 保留 `_stock_name_of(stock_code)` 并更新其 docstring 说明仅作历史 P4 `rebuild_training_sets.py` 兼容（不在新 B2 路径使用）。
2. 定义常量 `_MAX_STOCK_NAME_LEN = 50`（对齐 `backend/sql/schema.sql:10` `VARCHAR(50)`）与异步查询函数：
   ```python
   async def _fetch_stock_name(conn, stock_code: str) -> str:
       """从 public.stocks 读取真实中文名；缺失、空白、含控制字符或超长一律 fail-closed 跳过。"""
   ```
   查询 `"SELECT name FROM public.stocks WHERE code = $1", stock_code`：
   - `row is None` → `raise GenerateSkipException(f"{stock_code}: public.stocks 无该股记录，跳过")`
   - `raw_name = row["name"]`；若非 `str` 或 `not raw_name.strip()` → `raise GenerateSkipException(f"{stock_code}: public.stocks.name 为空，跳过")`
   - 若含 Unicode `Cc` 控制字符（`any(unicodedata.category(ch) == "Cc" for ch in raw_name)`，同时拦住 ASCII C0/DEL 与 C1 如 `U+009B`）或 `len(raw_name) > _MAX_STOCK_NAME_LEN` → `raise GenerateSkipException(f"{stock_code}: public.stocks.name 非法（{raw_name!r}），跳过")`
   - 返回原文 `raw_name`（决策 1A）。
3. 在 `generate_one_training_set` 中，于 `gi = await load_gating_inputs(conn, stock_code)` 之后、`exclude = await _fetch_existing_starts(conn, stock_code)` 前后（仍在 `IMPORT_GEN_LOCK_KEY` 持锁内、且在 `B2_GENERATION_LOCK_KEY` 与 `build_training_windows` 之前）调用 `stock_name = await _fetch_stock_name(conn, stock_code)`；并将第 860 行 `stock_name=_stock_name_of(stock_code)` 改为 `stock_name=stock_name`。

- [ ] **Step 4: 运行受影响测试集验证全绿**

Run:
```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest \
  backend/tests/test_generate_training_sets.py \
  backend/tests/test_b2_reconnect_integration.py \
  backend/tests/test_qmt_e2e_generation.py \
  backend/tests/test_qmt_pilot.py \
  backend/tests/test_rebuild_training_sets.py -q
```
Expected: ALL PASS, 0 skipped。

- [ ] **Step 5: Commit Task 1**

```bash
git add backend/generate_training_sets.py backend/tests/test_b2_reconnect_integration.py backend/tests/test_qmt_e2e_generation.py backend/tests/test_qmt_pilot.py
git commit -m "fix(b2): load real stock_name from public.stocks with fail-closed validation"
```

---

### Task 2: 编写并测试 NAS 4,219 存量离线回填工具（TDD）

**Files:**
- Create: `backend/scripts/backfill_stock_names.py`
- Create: `backend/tests/test_backfill_stock_names.py`

**Interfaces:**
- Pure stdlib functions/dataclasses in `backend/scripts/backfill_stock_names.py`:
  - `validate_stock_name(stock_code: str, name: str) -> str`（统一检查非空、Unicode `Cc` 控制字符与 `len <= 50`）
  - `load_authoritative_mapping(universe_csv: Path, export_log_csv: Path, expected_codes: set[str] | None = None) -> dict[str, str]`
  - `repack_one_zip(src_zip: Path, dst_zip: Path, *, stock_code: str, new_stock_name: str, expected_old_crc32: str, expected_old_stock_name: str, expected_start_datetime: int, expected_end_datetime: int) -> RepackItem`
  - `prepare_backfill(*, existing_ancestor: Path, target_dir: Path, run_dir: Path, backup_dir: Path, pg_rows: list[PgRow], mapping: dict[str, str], workers: int = 4) -> dict`（强制 `target_dir`/`run_dir`/`staging_dir`/`backup_dir` 互异、写入 `target_dir` realpath + `st_dev` + `st_ino` 绑定、强制 `run_dir` 与 `backup_dir` `exist_ok=False` 创建、通过 `ensure_durable_dir(..., existing_ancestor)` 无条件 `fsync` 全祖先链、硬链接备份 + 4 进程隔离区重打包并 `os.chmod(..., 0o644)`，最后 `fsync` `pg_update.csv` 与 `backfill_manifest.json`）
  - `ensure_durable_dir(path: Path, existing_ancestor: Path) -> None`（校验 `existing_ancestor` 为真实目录、无符号链接且 `path` 位于其下；从 `existing_ancestor` 起向下逐级建目录并**无论是否已存在均无条件对其父目录及自身调用 `fsync_dir`**）
  - `classify_pg_state(pg_rows: list[dict], manifest: dict) -> Literal["all_old", "all_new", "mixed"]`（按全部 ID 集合与逐行 `(stock_name, content_hash)` 对照 manifest 新旧两态精确分类，任何多行/缺行/哈希失配一律返回 `"mixed"`）
  - `run_psql_apply(*, psql_bin: Path, pg_host: str, pg_port: int, pg_user: str, pg_db: str, sql: str, timeout_s: int = 120, extra_env: dict[str, str] | None = None) -> None`（显式拒绝 `docker`/`docker-compose`/`ssh` 包装二进制，仅在 NAS 宿主机直接调用 `/usr/bin/psql` 直连 `127.0.0.1:5433` 执行单事务 SQL）
  - `apply_backfill(*, target_dir: Path, run_dir: Path, pg_query_state_fn: Callable[[], list[dict]], pg_exec_fn: Callable[[str], None]) -> str`（修改实盘前逐一核验 live `target_dir` realpath/`st_dev`/`st_ino` 与 manifest 绑定一致 / manifest 与 `csv_sha256`、CSV 逐行一致 / `target_dir` **零 `*.tmp` 文件** / `staging_dir` 与 `backup_dir` 全量 `.zip` CRC32 / `classify_pg_state == "all_old"`；随后原子替换 `.zip` + `fsync_dir(target_dir)` 并调 `pg_exec_fn`；若 `pg_exec_fn` 失败则**不自动改盘**，抛 `BackfillApplyFailedError` 附带明确人工排查诊断）
  - `restore_backup(*, target_dir: Path, run_dir: Path, confirm_pg_is_old: bool, pg_query_state_fn: Callable[[], list[dict]]) -> dict`（必须显式传 `confirm_pg_is_old=True`、核验 live `target_dir` realpath/`st_dev`/`st_ino` 一致、且通过 `pg_query_state_fn()` 验证 `classify_pg_state == "all_old"` 才允许执行；先全验 `backup_dir` CRC32，清扫 `.apply.*.tmp` / `.restore.*.tmp`，检查 `st_ino` 后通过临时硬链接 + `os.replace` 幂等恢复旧包、`fsync_dir(target_dir)` 并运行 `verify_disk_backfill(expected=old)`）
  - `verify_disk_backfill(*, target_dir: Path, expected_rows: list[dict], workers: int = 4) -> dict`（核验精确文件集合、零 `.tmp`、每个 `.zip` 权限满足 `(st_mode & 0o444) == 0o444`（API 可读）、CRC32 == `content_hash`、`PRAGMA user_version == 3`、`meta` 与 9 周期行数）
  - CLI subcommands: `export-mapping`, `prepare`, `apply`, `check-pg-state`, `restore-backup`, `verify-disk`（全部只用 Python 3.11+ 标准库，可在 NAS 宿主机由单运维人员顺序直接执行；其中 `check-pg-state` 只读检查 `pg_stat_activity` 中**任意状态**均零 `kline_backfill_apply` 后台会话（`WHERE application_name = 'kline_backfill_apply' AND pid <> pg_backend_pid()`，不按 `state='active'` 过滤）并返回精确 `all_old` / `all_new` / `mixed`）。

- [ ] **Step 1: 编写失败的测试 `backend/tests/test_backfill_stock_names.py`**

覆盖全部 Review Focus 中属于回填工具的边界：
1. `test_repack_one_zip_updates_meta_preserves_zip_and_passes_contract_validator`: 用 `backend/tests/p3_test_helpers.py:build_valid_training_set_zip` 构造初始 `stock_name = stock_code` 的 v3 zip（以及另加 `*ST美丽`、`深振业Ａ`、`五 粮 液`），运行 `repack_one_zip` 后验证：
   - `ZipInfo.date_time == (1980, 1, 1, 0, 0, 0)`、`compress_type == ZIP_DEFLATED`、`external_attr == (stat.S_IFREG | 0o644) << 16`，且宿主文件权限 `stat.S_IMODE(dst_zip.stat().st_mode) == 0o644`；
   - `new_crc32 != old_crc32` 且与新 zip 字节实际 `crc32` 一致；
   - 9 个周期 `klines` 行数与修改前逐周期完全一致；
   - 调用生产校验器 `training_set_validate.validate_training_set_zip(dst_zip, expected=ExpectedTrainingSetSpec(stock_code=..., stock_name=new_name, start_datetime=..., end_datetime=..., crc32=new_crc32, size_bytes=new_size))` 通过！
2. `test_repack_one_zip_rejects_corrupt_or_mismatched_inputs`: 测试旧 CRC32 不匹配、损坏 zip、错误成员名、`PRAGMA user_version != 3`、缺/多 `meta` 行、`meta.stock_name != expected_old_stock_name`、`meta.end_datetime != expected_end_datetime`、以及非法中文名（含 `\u009b` C1 控制字符），均抛出 `BackfillError` 且不遗留 `dst_zip`。
3. `test_prepare_rejects_invalid_pg_rows_and_existing_run_or_backup_dir`: 测试 `pg_rows` 中重复 `id` / 重复 `file_path` / `file_path != f"{code}_{start}.zip"` / `schema_version != 3` 时 fail-closed 拒止；输入来自独立 `inputs_dir` 时 `prepare_backfill` 成功并在 `backfill_manifest.json` 写入 `target_dir` realpath/`st_dev`/`st_ino`，且对已存在的 `run_dir` 或 `backup_dir`（或将 `target_dir` 传与 `backup_dir` 同目录）再次运行 `prepare_backfill` 必须拒止而不改动已有结果。
4. `test_prepare_apply_verify_preserves_target_dir_inode_and_permissions`: 在 `tmp_path` 构造 3 只股（含 `*ST美丽`、`深振业Ａ`、`五 粮 液`），记录 `target_dir.stat().st_ino`，跑通 `prepare_backfill` → `apply_backfill`（mock `pg_query_state_fn` 与 `pg_exec_fn`）→ `verify_disk_backfill`，断言 `target_dir.stat().st_ino` 未变、旧备份目录保留原旧字节、新 `target_dir` 为新中文名字节、文件权限均为可读且全量 CRC32 一致；再将某个 `.zip` `chmod 0o600` 后运行 `verify_disk_backfill` 必须 fail-closed 拒止。
5. `test_apply_pre_mutation_checks_leave_target_dir_untouched`: 分别测试以下 7 种替换前/恢复前错误（错误 `target_dir` 如指向 `backup_dir` 或同 FS 兄弟目录分别传给 `apply_backfill` 与 `restore_backup`、损坏 `staging_dir` 某 `.zip`、损坏 `backup_dir` 某 `.zip`、篡改 `pg_update.csv` 使 `csv_sha256` 失配、`target_dir` 存在任意残余 `stray.tmp`、`pg_query_state_fn` 返回 `all_new` 或 `mixed`）→ 断言全部 fail-closed 拒止，且 `target_dir` 与误传入目录中每个文件的字节、`st_ino` 与文件集合 **100% 未被改动（零实盘触碰）**。
6. `test_partial_swap_and_pg_failure_do_not_auto_rollback_and_restore_backup_recovers`:
   - (a) **半途磁盘替换中断实测**：用 monkeypatch 让第 2 次 `os.replace` 抛 `OSError("simulated disk swap failure")`（此时第 1 个 `.zip` 已被替换进 `target_dir`、第 2/3 个仍为旧包，且当次异常由 `finally` 清理掉本次临时链接而零 `.tmp` 残留）→ 断言 `pg_exec_fn` **从未被调用**、未发生盲目自动回滚、半途状态被 `verify_disk_backfill` 拒绝；随后 `restore_backup(..., confirm_pg_is_old=True, pg_query_state_fn=old_fn)` 完整恢复全量旧字节、保持 `target_dir.stat().st_ino` 不变且通过 `verify_disk_backfill(expected=old)`；
   - (b) **`psql` 失败不盲目回滚 + `classify_pg_state` / 任意状态会话检查与孤儿 `.tmp` 幂等清理**：让 `pg_exec_fn` 在全盘替换后抛异常 → 断言 `apply_backfill` 抛 `BackfillApplyFailedError`（提示保持 `api` 停机并确认宿主机 `psql` 已退出且 `pg_stat_activity` 任意状态零 `kline_backfill_apply` 会话后再跑精确检查）、**不盲目自动改回旧包**；验证 `classify_pg_state` 正确区分 `all_old` / `all_new` / `mixed`（单行 hash 失配或缺行/多行均判 `mixed`）且 SQL 查询模板检查 `pg_stat_activity` 任意状态（不含 `state = 'active'` 过滤）；验证 `restore_backup` 在 `confirm_pg_is_old=False`、或 `pg_query_state_fn` 返回 `all_new` / `mixed` / 抛错时一律零改盘拒止；在 `target_dir` 额外种植孤儿 `.apply.*.tmp` 与 `.restore.*.tmp` 后连续两次幂等调用 `restore_backup(..., confirm_pg_is_old=True, pg_query_state_fn=old_fn)` → 断言 `target_dir` 精确文件列表零 `.tmp` 残渣、全量字节恢复、`st_ino` 不变、`verify_disk_backfill(expected=old)` 通过且 `backup_dir` 完好无损。
7. `test_ensure_durable_dir_fsyncs_all_ancestors_on_retry_and_mapping_validation`:
   - 预创建中间目录 `existing_ancestor / ".backfill-tmp"`（模拟上次 `mkdir` 后、`fsync_dir` 前崩溃），再调 `ensure_durable_dir(existing_ancestor / ".backfill-tmp" / "run-001" / "repacked", existing_ancestor)`，断言对 **`existing_ancestor`、`.backfill-tmp`、`run-001` 与 `repacked` 全部每一级都调用了 `fsync_dir`**（绝不因已存在而跳过）；
   - 测试 `run_psql_apply` 拒绝 `docker`/`docker-compose`/`ssh` 包装二进制，测试 `load_authoritative_mapping` 在 QMT CSV 缺失股票或两表不一致时 fail-closed 抛 `BackfillError`。

- [ ] **Step 2: 运行 `test_backfill_stock_names.py` 确认按预期失败**

Run:
```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest backend/tests/test_backfill_stock_names.py -q
```
Expected: FAIL with `ModuleNotFoundError: No module named 'scripts.backfill_stock_names'` / import error。

- [ ] **Step 3: 实现 `backend/scripts/backfill_stock_names.py`**

关键实现细节（严格纯标准库，代码清晰拆分小函数）：
1. **前置身份绑定、原子写与 `dir_fd` 纪律**：
   - `validate_stock_name` 与 B2 同口径：拒绝非 `str`、`strip()` 为空、Unicode `Cc` 控制字符（`unicodedata.category(ch) == "Cc"`）、`len > 50`；
   - `prepare_backfill` 对每条 `PgRow` 校验：`id` / `stock_code` / `file_path` 全局唯一、`schema_version == 3`、`file_path == f"{stock_code}_{start_datetime}.zip"`、`end_datetime >= start_datetime > 0`；
   - `open_dir_fd(path)` 使用 `os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW`；`fsync_dir(fd)` 调用 `os.fsync(fd)`；
   - `prepare_backfill` 创建一次性不可复用目录 `run_dir = .backfill-tmp/run-<run_id>/`、`staging_dir = run_dir / "repacked"`、`backup_dir = backups/training-sets-before-stock-name-backfill-<run_id>/`（均以 `exist_ok=False` 严格拒止覆盖）；输入文件（`mapping.json`、`pg_baseline.json`）存放在独立的 `inputs-<run_id>/` 目录中；
   - `prepare_backfill` 强制要求 `target_dir`、`run_dir`、`staging_dir`、`backup_dir` 规范路径互异，并将 `"target_dir": os.path.realpath(target_dir)`、`"target_st_dev": target_st.st_dev`、`"target_st_ino": target_st.st_ino` 写入 `backfill_manifest.json`；同时断言 `target_dir.stat().st_dev == run_dir.stat().st_dev == backup_dir.stat().st_dev`（同文件系统保证硬链接与原子 `os.replace`）；
   - 硬链接备份：逐文件 `os.link(target_file, backup_file)`（零额外磁盘数据块，保留旧 inode 与旧字节）；
   - **无条件全祖先持久 `fsync` 屏障 (`ensure_durable_dir`)**：
     - 要求 `existing_ancestor`（如 NAS 上既有部署根目录 `/vol1/1000/agate1234/kline-trainer`）已存在且无符号链接；`prepare_backfill` 对 `backup_dir` 与 `staging_dir`（及其全部中间目录 `.backfill-tmp/`、`run_dir`、`backups/`）均调用 `ensure_durable_dir(path, existing_ancestor)`——从 `existing_ancestor` 起向下逐级遍历并**无论中间目录是否已存在均无条件对每一级父目录及目标目录执行 `fsync_dir`**（确保在 `mkdir` 后、`fsync` 前崩溃重试后仍强制补齐持久化屏障）；
     - 创建全量备份硬链接后执行 `fsync_dir(backup_fd)`；全部重打包文件就绪后执行 `fsync_dir(staging_fd)`；随后以原子临时文件写入 + `os.fsync(file_fd)` + `os.replace` 写出 `run_dir / "pg_update.csv"` 与 `run_dir / "backfill_manifest.json"`（内含 `run_id`, `target_dir`, `target_st_dev`, `target_st_ino`, `backup_dir`, `staging_dir`, `csv_sha256`, `expected_count`），最后执行 `fsync_dir(run_dir)`、`fsync_dir(run_dir.parent)`、`fsync_dir(backup_dir.parent)` 与 `fsync_dir(existing_ancestor)`；
   - **替换前只读全验、原子磁盘替换、失败不盲目回滚与精确状态恢复 (`check-pg-state` + `restore-backup`)**：
     - `apply_backfill` 在对 `target_dir` 做任何修改前，必须校验：live `target_dir` 的 `os.path.realpath`、`st_dev`、`st_ino` 与 manifest 完全绑定、`run_dir` 与 manifest 路径及 `expected_count` 一致、`pg_update.csv` 的 `csv_sha256` 与逐行内容匹配 manifest、`target_dir` **无任何 `*.tmp` 文件**、`staging_dir` 全量 `.zip` CRC32 == `new_content_hash`、`backup_dir` 全量 `.zip` CRC32 == `old_content_hash`、且 `classify_pg_state(pg_query_state_fn(), manifest) == "all_old"`；任一失败直接退出且**零实盘修改**；
     - 通过同目录唯一临时硬链接 `tmp = f".apply.{filename}.{pid}.{rand}.tmp"` + `os.replace(tmp, filename, ...)`（`finally` 清理当次 `tmp`）原子替换全部 `.zip`，并执行 `fsync_dir(target_fd)` 落盘后再调用 `pg_exec_fn(sql)`；
     - 若磁盘替换或 `pg_exec_fn` 失败，`apply_backfill` **绝不自动修改磁盘**，抛出 `BackfillApplyFailedError` 给出明确诊断（保持 `api` 离线，先确认宿主机 `psql` 进程已退出，运行 `check-pg-state` 核实 `pg_stat_activity` **任意状态**（包括 `idle in transaction`）均零 `kline_backfill_apply` 后台会话并对全量 ID 的 `(stock_name, content_hash)` 精确分类，再决定走 `restore-backup --confirm-pg-is-old`、补验 `verify-disk` 或用已验 `pg_dump -Fc` + `backup_dir` 兜底）；
     - `restore_backup` 强制要求：live `target_dir` realpath/`st_dev`/`st_ino` 与 manifest 一致、`confirm_pg_is_old=True`（CLI `--confirm-pg-is-old`）且 `classify_pg_state(pg_query_state_fn(), manifest) == "all_old"`，再全验 `backup_dir` CRC32，然后清扫 `.apply.*.tmp`/`.restore.*.tmp` 并检查 `st_ino`（因 POSIX 同 inode `rename` 为 no-op 且不删源链接），必要时创建 `.restore.<filename>.<pid>.<rand>.tmp` + `os.replace`（`finally` 清理）幂等恢复旧包、`fsync_dir(target_fd)` 并运行 `verify_disk_backfill(expected=old)`。
2. **SQLite 更新安全与文件可读性 (`0o644`)**：
   - 解压 `.db` 至独立临时目录（禁止 WAL/SHM 残留）；
   - `PRAGMA integrity_check`、`PRAGMA user_version == 3`、`SELECT stock_code, stock_name, start_datetime, end_datetime FROM meta` 必须恰 1 行且匹配 `stock_code`、`expected_old_stock_name`、`expected_start_datetime`、`expected_end_datetime`；
   - 读取修改前 9 个周期 `SELECT period, COUNT(*) FROM klines GROUP BY period`；
   - 切 `PRAGMA journal_mode = DELETE`，执行 `UPDATE meta SET stock_name = ? WHERE stock_code = ?` 断言 `cursor.rowcount == 1`，`COMMIT` 后关闭并重开只读验证 `integrity_check`、`user_version == 3`、`meta` 与 9 周期计数完全不变；
   - 确认临时目录中无 `-wal` / `-shm` / `-journal` 残渣后，以确定性 `ZipInfo((1980,1,1,0,0,0), ZIP_DEFLATED, (S_IFREG|0o644)<<16)` 写入 `repacked/.tmp.<name>`、`flush()`、**先执行 `os.fchmod(fd, 0o644)` 保证 API 可读权限、再调用 `os.fsync(fd)` 使文件数据与权限元数据一并落入持久化屏障**、同一 fd `seek(0)` 计算 `new_crc32` & `new_size`、`os.replace` 落至 `repacked/<name>`，并再次打开 `repacked/<name>` 复验单成员与 `meta.stock_name`。
3. **PG 单事务 `\copy` + 8 字段乐观锁 + NAS 宿主机直连 `psql` (`apply`)**：
   - **NAS 宿主机直连 `psql` 路径（禁止 `docker exec`）**：NAS 宿主机运行 `/usr/bin/python3`（3.11.2），由 `run_psql_apply` **直接调用宿主机 `/usr/bin/psql`（PostgreSQL 15.8）直连 `127.0.0.1:5433`（`kline-trainer-db-1`, PG 15.12, `-U kline -d kline_trainer`）**；凭据仅在内存中读取 `/vol1/1000/agate1234/kline-trainer/.env` `POSTGRES_PASSWORD` 写入子进程 `env["PGPASSWORD"]`（严禁打印/入日志/放命令行参数）。`run_psql_apply` 明确拒绝 `docker`/`docker-compose`/`ssh` 包装器；
   - `pg_update.csv` 含表头 `id,stock_code,start_datetime,end_datetime,schema_version,file_path,old_stock_name,old_content_hash,new_stock_name,new_content_hash`（UTF-8 CSV 严格转义）；
   - `psql` 连接设置环境变量 `PGAPPNAME=kline_backfill_apply`，单事务脚本（经 stdin 执行，`ON_ERROR_STOP=1`）：
     ```sql
     BEGIN;
     CREATE TEMP TABLE _backfill_stage (
         id INTEGER NOT NULL,
         stock_code VARCHAR(10) NOT NULL,
         start_datetime BIGINT NOT NULL,
         end_datetime BIGINT NOT NULL,
         schema_version INTEGER NOT NULL,
         file_path TEXT NOT NULL,
         old_stock_name VARCHAR(50) NOT NULL,
         old_content_hash CHAR(8) NOT NULL,
         new_stock_name VARCHAR(50) NOT NULL,
         new_content_hash CHAR(8) NOT NULL
     ) ON COMMIT DROP;
     \copy _backfill_stage FROM STDIN WITH (FORMAT csv, HEADER true)
     <CSV lines>
     \.
     DO $$
     DECLARE
         v_expected INTEGER;
         v_updated INTEGER;
     BEGIN
         SELECT count(*) INTO v_expected FROM _backfill_stage;
         IF v_expected <> <EXPECTED_COUNT> THEN
             RAISE EXCEPTION 'stage count mismatch: expected <EXPECTED_COUNT>, got %', v_expected;
         END IF;
         UPDATE public.training_sets AS ts
            SET stock_name = s.new_stock_name,
                content_hash = s.new_content_hash
           FROM _backfill_stage AS s
          WHERE ts.id = s.id
            AND ts.stock_code = s.stock_code
            AND ts.start_datetime = s.start_datetime
            AND ts.end_datetime = s.end_datetime
            AND ts.schema_version = s.schema_version
            AND ts.file_path = s.file_path
            AND ts.stock_name = s.old_stock_name
            AND ts.content_hash = s.old_content_hash;
         GET DIAGNOSTICS v_updated = ROW_COUNT;
         IF v_updated <> v_expected THEN
             RAISE EXCEPTION 'updated row count mismatch: expected %, updated %', v_expected, v_updated;
         END IF;
     END $$;
     COMMIT;
     ```

- [ ] **Step 4: 运行 `test_backfill_stock_names.py` 验证全绿**

Run:
```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest backend/tests/test_backfill_stock_names.py -v
```
Expected: ALL PASS, 0 skipped。

- [ ] **Step 5: Commit Task 2**

```bash
git add backend/scripts/backfill_stock_names.py backend/tests/test_backfill_stock_names.py
git commit -m "feat(ops): add offline atomic stock_name backfill tool and tests"
```

---

### Task 3: 本地全量 Backend 测试与工程质量门禁（执行 NAS 写操作前的必过门）

- [ ] **Step 1: 在仓库根目录运行 `backend/tests/` 全量测试套件（零跳过）**

Run (from repo root):
```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest backend/tests/ -q -rs
```
Expected: 0 failed, 0 skipped。

- [ ] **Step 2: 用一次性本地 PostgreSQL 15.12 容器实测 `psql` `\copy ... FROM STDIN` SQL 事务语义（NAS 写前必过门）**

说明：macOS 开发机本地无独立 `psql` 客户端二进制，因此此处用一次性 `postgres:15.12` 容器内 `psql`（`docker exec -i <tmp_pg> psql -v ON_ERROR_STOP=1`，跑完即销毁，绝不触碰 NAS）实测 `backfill_stock_names.py` 生成的完整 `\copy ... FROM STDIN` + 8 字段乐观锁 SQL 语义；而 NAS 宿主机 `/usr/bin/psql 15.8 -> 127.0.0.1:5433` 直连能力已在盘点确认并将于 Task 4 Step 1 再次只读复验：
向临时库写入 3 条含 `*ST美丽`、`深振业Ａ`、`五 粮 液` 的基线行及既定租约字段：
1. 验证正常批次：`ON_ERROR_STOP=1` 成功提交、特殊字符逐字写入无损坏、未涉及列（`status`, `lease_id`, `reserved_at`, `lease_expires_at`）零变更；
2. 验证**真实部分更新回滚**：在正常批次后**重新初始化 3 行干净基线**（2 行与 8 字段乐观锁完全匹配、第 3 行故意设成过期 `old_content_hash`），使 `UPDATE` 先实际改写 2 行后再因 `ROW_COUNT = 2 <> 3` 抛出异常；断言 `psql` 返回非零且 stderr 精确包含 `updated row count mismatch: expected 3, updated 2`，整事务回滚后**全部 3 行（含前 2 行）均保持基线原值、0 行被更新**。

- [ ] **Step 3: 运行工程质量增量检查**

Run:
```bash
bash scripts/quality-check.sh --python --incremental --base origin/main --enforce-mode observe
```
检查并消除所有由本次修改引入的复杂度、死代码或 lint 问题。

- [ ] **Step 4: 确认 `ios/**` 与 `backend/import_csv.py` 零改动**

Run:
```bash
git diff --name-only origin/main -- ios/ backend/import_csv.py
```
Expected: 空输出。

---

### Task 4: 飞牛 NAS 存量 4,219 包执行回填（⚠️ 仅在获得用户确认并完成 Task 1–3 后执行）

- [ ] **Step 1: NAS 前置健康与安全态核查 + 先停 `api` 消除所有写者**

1. 核查 `/vol1/1000/agate1234/kline-trainer/2026-08-24-qmt-nas-expose.sh status`（`No serve config`, `WATCHDOG_ABSENT`）、`docker ps -a` 无 `scheduler`、`stat -c '%i %u %g' training-sets == 55220 1000 1001`、以及 NAS 宿主机 `/usr/bin/psql`（15.8）直连 `127.0.0.1:5433` 只读连通性（不走 `docker exec`，不打印凭据）。
2. **先停止 `kline-trainer-api-1`**（消除任何 `GET /training-sets/meta` 租约写入可能；保持 `kline-trainer-db-1` 运行）：
   `docker compose --project-name kline-trainer -f docker-compose.yml --env-file .env stop api`
3. 导出回填前 PG 逻辑备份、`fsync` 落盘并通过一次性临时库实测可恢复性（`kline` 角色已核实 `rolsuper=t, rolcreatedb=t`，全部操作统一固定在已验证的 NAS `kline-trainer-db-1` 容器 `-U kline` 端点上）：
   - 开启 `set -o pipefail`，执行 `docker exec kline-trainer-db-1 pg_dump -U kline -d kline_trainer -Fc > backups/pg_backup_before_stock_name_backfill_<ts>.dump.tmp`，执行 `python3` `os.fsync` 后 `mv` 落为 `backups/pg_backup_before_stock_name_backfill_<ts>.dump` 并 `fsync` `backups/` 目录；
   - 设置退出清理陷阱 `trap 'docker exec kline-trainer-db-1 psql -U kline -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS _verify_backfill_dump_<ts>;"' EXIT`，依次执行：
     - `docker exec kline-trainer-db-1 psql -U kline -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE _verify_backfill_dump_<ts>;"`；
     - `docker exec -i kline-trainer-db-1 pg_restore --exit-on-error --no-owner -U kline -d _verify_backfill_dump_<ts> < backups/pg_backup_before_stock_name_backfill_<ts>.dump`；
     - 分别对 `docker exec kline-trainer-db-1 psql -U kline -d _verify_backfill_dump_<ts>` 与 `kline_trainer` 查询并核验：`count(*) == 4219`、`distinct stock_code == 4219`、`unsent=4189 / reserved=20 / sent=10` 与全 13 列有序 SHA-256 完全一致；
     - `docker exec kline-trainer-db-1 psql -U kline -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE _verify_backfill_dump_<ts>;"`；
   - 未通过上述恢复校验绝不进入 Steps 2–4。

- [ ] **Step 2: 静默后采集全 13 列 PG 基线并与本机权威 4,219 映射对账**

1. 在 `api` 已停止且无其他写者的静默状态下，导出 `public.training_sets` **全 13 列**（`id, stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash, created_at, status, lease_id, lease_expires_at, reserved_at`）JSON/CSV 快照作为不可变验收基线；
2. 本机从 `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj/stock_universe_with_name.csv` + `export_log.csv` + 上述静默基线运行 `export-mapping`，断言 4,219 / 4,219 全覆盖、零冲突、全 13 列合法且 `file_path == f"{stock_code}_{start_datetime}.zip"`。

- [ ] **Step 3: 执行 `prepare`（独立输入目录与独占 `run-<run_id>/` 分离 + 硬链接备份旧 4,219 包 + 4 进程全量重打包）**

1. 确认既有祖先目录 `/vol1/1000/agate1234/kline-trainer` 已存在；将脚本上传至 `.backfill-tmp/backfill_stock_names.py`，将 `mapping.json` 与 `pg_baseline.json` 上传至**独立输入目录** `/vol1/1000/agate1234/kline-trainer/.backfill-tmp/inputs-<run_id>/`（**不得提前创建 `run-<run_id>/`**）。
2. 在 NAS 执行 `python3 .backfill-tmp/backfill_stock_names.py prepare --existing-ancestor /vol1/1000/agate1234/kline-trainer --target-dir /vol1/1000/agate1234/kline-trainer/training-sets --mapping-json .backfill-tmp/inputs-<run_id>/mapping.json --pg-rows-json .backfill-tmp/inputs-<run_id>/pg_baseline.json --run-dir /vol1/1000/agate1234/kline-trainer/.backfill-tmp/run-<run_id> --backup-dir /vol1/1000/agate1234/kline-trainer/backups/training-sets-before-stock-name-backfill-<run_id> --workers 4`：
   - 以 `exist_ok=False` 独占创建 `run_dir` 与 `backup_dir`，并对 `existing_ancestor` 之下各级祖先与目标目录无条件 `fsync_dir`；
   - 创建硬链接备份 `/vol1/1000/agate1234/kline-trainer/backups/training-sets-before-stock-name-backfill-<run_id>/`（4,219 个文件）；
   - 将 4,219 个新包产出到 `.backfill-tmp/run-<run_id>/repacked/` 并逐一验证旧包身份（含 `end_datetime` 与 `old_stock_name`）、新包 CRC32、SQLite `user_version=3`、`meta.stock_name` 与 9 周期行数，原子落盘且 `fsync` `pg_update.csv` 与 `backfill_manifest.json`（记录 `csv_sha256`）。未满 4,219/4,219 绝不进入下一步。

- [ ] **Step 4: 执行 `apply`（保持 `api` 离线，宿主机直连 `/usr/bin/psql -> 127.0.0.1:5433`；异常保持离线人工核查后再恢复）**

1. 在 NAS 执行 `python3 .backfill-tmp/backfill_stock_names.py apply --target-dir /vol1/1000/agate1234/kline-trainer/training-sets --run-dir /vol1/1000/agate1234/kline-trainer/.backfill-tmp/run-<run_id> --psql-bin /usr/bin/psql --pg-host 127.0.0.1 --pg-port 5433 ...`：
   - 修改 `training-sets/` 前先校验 `target_dir` realpath/`st_dev`/`st_ino` 绑定、manifest、`csv_sha256`、零 `*.tmp`、全量 staged/backup `.zip` CRC32 与 `classify_pg_state == "all_old"`；
   - 通过临时硬链接 + `os.replace` + `fsync_dir(target_dir)` 原子替换 `training-sets/` 中 4,219 个文件；
   - 以宿主机 `/usr/bin/psql -h 127.0.0.1 -p 5433 -v ON_ERROR_STOP=1`（`PGAPPNAME=kline_backfill_apply`，禁用 `docker exec`）单事务执行 `\copy` + 8 字段乐观锁 `UPDATE`；
2. **异常处理分支（若 `apply` 报错或中断）**：
   - 保持 `kline-trainer-api-1` 离线（工具绝不盲目自动回滚）；
   - **先正面证实提交挂起已绝对排除**：
     1. 宿主机 `pgrep -af 'psql.*kline_trainer'` **必须精确返回退出码 `1`**（表示零匹配进程；退出码 `0` 表示仍存活，退出码 `> 1` 为命令异常均不得视作已退出）；
     2. 随后运行只读 `python3 .backfill-tmp/backfill_stock_names.py check-pg-state --run-dir ... --psql-bin /usr/bin/psql --pg-host 127.0.0.1 --pg-port 5433`（或正面查询 PG）得到**确切返回**：确认 `pg_stat_activity` 中**任意状态**（含 `active`、`idle in transaction` 等全部连接状态，不加 `state` 过滤）均正面查得 `0` 个 `kline_backfill_apply` 后台会话；若连接失败、超时或结论不明，**严禁执行 `pg_restore --clean` 或 `restore-backup`**，保持 `api` 停机并先排通 PG 查询直到拿到正面零会话证明；
   - 在满足上述双正面证明后按精确分类分支处理：
     - 仅当返回精确 `"all_old"` 时，执行 `restore-backup --target-dir /vol1/1000/agate1234/kline-trainer/training-sets --run-dir ... --confirm-pg-is-old`（工具内部先复核无残留会话与 PG `"all_old"` 状态，再从备份还原并校验旧态磁盘）；
     - 仅当返回精确 `"all_new"` 时，执行 `verify-disk` 对照新态；
     - 仅当返回精确 `"mixed"` 时，先执行 Task 4 Step 1 已验 `pg_dump` 还原（`docker exec -i kline-trainer-db-1 pg_restore --clean --if-exists --exit-on-error --no-owner -U kline -d kline_trainer < backups/pg_backup_before_stock_name_backfill_<ts>.dump`）与 `restore-backup --target-dir /vol1/1000/agate1234/kline-trainer/training-sets --run-dir ... --confirm-pg-is-old`；
3. ⚠️ **重启 `api` 前置门禁（按路径严格分离）**：
   - **正向回填路径**（正常完成或异常分类精确 `"all_new"`）：保持 `kline-trainer-api-1` 处于停止状态，**直到 Task 5 Gates 1–3（验证新中文名与新 `content_hash`）全部通过**；
   - **任一回滚恢复路径**（`"all_old"` 走 `restore-backup` 或 `"mixed"` 走 `pg_restore --clean` + `restore-backup`）：**绝不套用 Task 5 Gate 1 新名校验**，保持 `api` 停止直至**旧态全量一致性门禁**全部通过才可启动 `api`：(1) `check-pg-state` 返回精确 `"all_old"` 且 PG 全 13 列有序 SHA-256 与 Task 4 Step 2 静默基线完全一致；(2) `verify-disk` 对照 manifest `old_*` 全量 4,219/4,219 通过（CRC32、`meta.stock_name`、`(st_mode & 0o444) == 0o444`、零 `*.tmp`）且 `stat -c '%i %u %g' training-sets == 55220 1000 1001`；(3) `P6b` 63 项检查通过。

---

### Task 5: 飞牛 NAS 全量回填后门禁验收

- [ ] **Step 1: Gate 1 — 在 `api` 保持停止态下执行全量 PG 13 列比对与租约不变性核验**

核验 `public.training_sets`：`total=4219`、`name_eq_code=0`、`non_v3=0`、`unsent=4189`、`reserved=20`（`reserved_unexpired=0`）、`sent=10`；4,219 行 `stock_name` 与权威映射逐行 100% 相等；与 Task 4 Step 2 采集的**全 13 列静默基线**逐 `id` 比对确认除 `stock_name` 与 `content_hash` 外其余 **11 列**（`id, stock_code, start_datetime, end_datetime, schema_version, file_path, created_at, status, lease_id, lease_expires_at, reserved_at`）**0 行漂移**。

- [ ] **Step 2: Gate 2 — 在 `api` 保持停止态下执行宿主机目录 `inode`、文件名集合与 4,219/4,219 磁盘 CRC32 + SQLite 核验**

1. `stat -c '%i %u %g' training-sets` == `55220 1000 1001`。
2. `set(PG file_path) ^ set(training-sets/*.zip) == empty`。
3. 运行 `verify-disk` 全量扫描全部 4,219 个磁盘 `.zip`：在重新启动 `api` 之前逐一核实 `CRC32 == PG.content_hash`、`PRAGMA user_version == 3`、`meta.stock_name == PG.stock_name`、以及每个 `.zip` 宿主文件权限均满足 `(st_mode & 0o444) == 0o444`（确保 API 容器身份可读）。

- [ ] **Step 3: Gate 3 — 在 `api` 保持停止态下执行 P6b 63 项形状硬门**

执行 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`，要求返回 `(0 rows)` 与 `P6b GATE PASS`。

- [ ] **Step 4: Gate 4 — 重启 `api` 并执行沪/深/北三市场 + 特殊字符股回环只读下载烟测与 8 列不变量**

1. 启动 `kline-trainer-api-1`：`docker compose --project-name kline-trainer -f docker-compose.yml --env-file .env up -d --no-deps api`。
2. 检查 `curl -fsS http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`，且容器内 `/data/training-sets` 仍只读不可写。
3. 先记录运行手册原版 8 列全库 4,219 行 SHA-256；通过 `http://127.0.0.1:8010/training-set/{id}/download` 只读下载 `000010.SZ`（`*ST美丽`）、`600026.SH`、`920039.BJ`、`000006.SZ`（`深振业Ａ`）及 1 只空格股（如 `000858.SZ` `五 粮 液`），验证：
   - `HTTP 200 / application/zip`、`Content-Length`、`CRC32 == PG.content_hash`、`Content-MD5`；
   - 解压 SQLite `PRAGMA user_version == 3`、`meta.stock_name == PG.stock_name`、9 周期完整；
   - 烟测后再次比对原版 8 列全库 SHA-256 与烟测前完全一致（`RUNBOOK_SMOKE_8COL_INVARIANT_OK`）。
4. ⚠️ 若 Gate 4 任一步失败，立即执行 `docker compose --project-name kline-trainer -f docker-compose.yml --env-file .env stop api` 重新停机后再排查。

- [ ] **Step 5: Gate 5 — 清理临时目录与安全收尾确认**

**仅在 Gates 1–4 全部通过之后**，手工清理本次临时目录 `rm -rf /vol1/1000/agate1234/kline-trainer/.backfill-tmp/inputs-<run_id> /vol1/1000/agate1234/kline-trainer/.backfill-tmp/run-<run_id> /vol1/1000/agate1234/kline-trainer/.backfill-tmp/backfill_stock_names.py`，**保留 `backups/`（`pg_backup_before_stock_name_backfill_<ts>.dump` 和硬链接旧包备份 `training-sets-before-stock-name-backfill-<run_id>/`）**；复核无 `scheduler`、无 `tailscale serve` 暴露；询问用户是否开启一次短时 `expose.sh open` 做真机 iPhone 拉包验证及何时清理旧包硬链接备份。

---

### Task 6: 验收报告、独立 Pre-PR 评审与提交 PR

**Files:**
- Create: `docs/acceptance/2026-12-07-nas-v3-stock-name-backfill-acceptance.md`

- [ ] **Step 1: 编写完整验收报告**

记录：代码修复细节、NAS 4,219 回填前后对账、全量校验结果、P6b 63 项门禁、回环下载烟测结果、诚实边界披露（手机本地已缓存 `sent=10` 旧包不自动回溯更新，需新拉取才会展示中文名；B1 `import_csv.py` 文件名 `*ST`→`星ST`/空格差异留待后续小单修复）。

- [ ] **Step 2: 跑通本地全量验证**

再次执行全量 `backend/tests/`（0 failed, 0 skipped）与 `scripts/quality-check.sh --python --incremental --base origin/main --enforce-mode observe`。

- [ ] **Step 3: 运行 `review-routing` 独立 Pre-PR 评审（L3）直至 PASS**

对完整分支 diff（`origin/main..HEAD`）及验证/验收证据执行独立 L3 评审直至 `PASS`（保留完整评审记录在 PR 描述中），然后推送分支并提交 PR 到 `main`（禁止直接提交 `main`）。

---

## L3 Independent Plan Review Record

- **Stage:** Plan Review
- **Risk Tier:** L3 (Flagship)
- **Reviewer:** `codex_sol_high` (`omp_review`, requested `openai-codex/gpt-6.2-sol` with `--thinking high`; runtime observed `model=gpt-6.2-sol`, `provider=openai-codex`, effort not independently emitted by `omp --mode json`)
- **Rounds:** `9 / 9 / 9` (soft limit 3; initial hard limit 6; user explicitly approved Option A single-operator simplification and budget extensions through Round 9)
- **Summary & Disposition:**
  - Rounds 1–6 hardened Part 1 (`_fetch_stock_name` fail-closed validation, lock ordering, early-skip zero extra queries) and iteratively surfaced subtle concurrency/sealing edges in the multi-operator lock design; Part 1 received **0 open blockers** across all rounds.
  - Per user decision (**Option A**), Part 2 was simplified to a single-operator offline maintenance tool (`export-mapping` / `prepare` / `apply` / `check-pg-state` / `restore-backup` / `verify-disk`). Rounds 7–9 verified destination binding (`realpath`/`st_dev`/`st_ino`), generic `*.tmp` preflight rejection, exact per-ID PG classification & any-state `pg_stat_activity` check, disposable-DB `pg_restore` rehearsal pinned to `kline-trainer-db-1`, `0o644` permissions before `fsync`, Gate 4 failure auto-stop, and clean separation of forward vs rollback restart gates.
  - Round 9 eliminated all Medium findings and left only 2 small Task 4 Step 4 phrasing clarifications (`pgrep` exit code `1` positive check + separating forward vs rollback restart gates); both fixes were applied verbatim above and the user explicitly authorized proceeding directly to local Tasks 1–3 execution (full Pre-PR L3 independent code & acceptance review remains mandatory before Task 6 PR submission).
