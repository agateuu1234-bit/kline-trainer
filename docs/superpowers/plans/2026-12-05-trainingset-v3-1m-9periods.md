# 轨道 C · C1：训练包 v3（`1m` 原子底座 + 9 周期）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将训练包最小原子轴从 `3m` 升级至 `1m`（240 根/日）、扩展至 9 周期（`monthly / weekly / daily / 60m / 30m / 15m / 5m / 3m / 1m`）、升级产物版号至 `SCHEMA_VERSION = 3`（`PRAGMA user_version = 3`）并在 `training_set_validate` 与 `publish_*` 全链路严格 fail-closed 落地，同步交付 `999003.SZ` v3 跨端契约 fixture 与 100 股隔离 Pilot 实测报告。

**Architecture:** 复用现有 P1–P3 QMT 原始 241 根/日 `1m` 与 `daily` 清洗/对账底座，统一经 `resample_intraday`（向量化并囊括 `1m=240` 折叠 `09:30→09:31`）生成 6 个日内周期与 3 个日历周期；由 `generate_training_sets.py` 导出公开单源常量供 `qmt_ingest.py` 与 `training_set_validate.py` 共享以保持 6 层 P3 DAG；采用 C1 过渡态治理（保留 `CONTRACT_VERSION = "1.18"`、`ios/**` 零改动与 `999002.SZ` 只读完整）确保双端并行安全。

**Tech Stack:** Python 3.11 (`pandas`, `sqlite3`, `zipfile`, `asyncpg`, `pytest`), PostgreSQL 15.12 (Docker Pilot), Bash (`test_training_set_schema.sh`, `quality-check.sh`).

**Spec:** [`docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md)

## Global Constraints

- **Zero `ios/**` edits**: 严禁修改任何 `ios/**` 文件（留给并行轨道 A/B）。
- **`CONTRACT_VERSION` stays `"1.18"`**: `backend/qmt_pilot_db.py`、`ios/.../Models.swift`、`m01` 三方维持 `"1.18"`（向 `"1.19"` 的统一切换由下游 `A3` 在本 PR 合入后完成）。
- **`999002.SZ` preserved untouched**: `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` 保持逐字节不动（仅供 iOS CI 消费），新建 `999003.SZ_1774972800.zip` 作为 v3 跨端契约产物。
- **Zero production NAS writes**: 严禁向飞牛 NAS 生产 PostgreSQL 或生产训练组目录写入；100 股 v3 试点仅运行于隔离本地 Docker Pilot Postgres（`127.0.0.1:5434`）与本地输出目录 `/Users/maziming/qmt_pilot_v3_20261205/`，读取 `/Users/maziming/qmt_pilot_real_20261205/staging`。
- **Zero `backend/app/*.py` or `backend/sql/schema.sql` edits**: 保持在线 PG schema 与 API 路由零改动，`CANONICAL_BUSINESS_CATALOG_SHA256` 不变。
- **Exact v3 contracts**: `SCHEMA_VERSION = 3`、`PRAGMA user_version = 3`、`MIN_PERIOD = "1m"`、`PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")`、`CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})`、`INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}`、`PERIOD_BEFORE_CAP` 对新周期为 `150`；校验与 Publish 全链路 fail-closed 拒收 `user_version != 3`（含 v1/v2）。
- **Architecture & Governance invariants**: 严格维持 `test_training_set_validate.py` 的 6 层 P3 DAG 与零跨模块私有导入；`training_set_schema_v1.sql` 与 `_TRAINING_SET_DDL` 无任何引号/方括号字符（`test_training_set_ddl_no_drift.py`）；`docs/governance/m01-schema-versioning-contract.md` 精确保持 7 个顶级 `## ` 章节且不改 `CONTRACT_VERSION` / `app.sqlite` / `Swift 模型版本` 三行。

## Review Focus

1. **乱序输入与全盘外空输入下的向量化 `resample_intraday(df, 1)`**：打乱原始 `df_1m` 行序后必须正确将 `09:30` 设为 `09:31` 桶的 `open`、`09:31` 设为 `close`、`volume/amount` 相加，且全盘外输入返回带 `_OHLCV_COLS` 的空 DataFrame（Task 1 补单测钉死）。
2. **`1m` `before_cap = 150 < 240` 下的 D9 边界日 `d0` 破坏**：即使 `1m` 在窗口内的 `d0` 永远只有 `150` 根，当 `full_bars["1m"]` 在 `d0` 仅 `239` 根（或 `5m`/`30m` 边界日缺失）时，`per_day_intraday_complete` 必须返回 `False`（Task 2 补单测钉死）。
3. **v3 校验器全维度 fail-closed 负向拒绝**：`validate_training_set_zip` 必须拒绝已提交的 v2 `999002.SZ_1774972800.zip`（`user_version=2`），以及缺 `1m`、缺 `5m`/`30m`、未知 period `"2m"`、`3m.global_index` 非空、`1m.global_index` 为 NULL 或跳号、错误 `end_global_index`、`coverage_lower_bound > end_global_index`（Tasks 4 & 6 补单测钉死）。
4. **Publish 链路拒收 v2 清单与包但保持 `contract_version = "1.18"`**：`parse_manifest_dict` 与 `import_publish_bundle` 拒绝 `schema_version = 2`（含 manifest 头与 item 及偷换 v2 ZIP），同时 `build_manifest` 写入 `"contract_version": "1.18"` 与 `"schema_version": 3`（Task 4 补单测钉死）。
5. **跨端与治理回归隔离**：`m01` 仍保持精确 7 个 `^## ` 章节、iOS 三行矩阵值不变、`git diff --name-only origin/main...HEAD -- ios/` 为空（Tasks 7 & 8 验证钉死）。

---

### Task 1: 日内重采样扩展至 6 周期（含 `1m = 240/日`）与向量化

**Files:**
- Modify: `backend/qmt_resample.py:41-56,131-144`
- Test: `backend/tests/test_qmt_resample.py`

**Interfaces:**
- Consumes: `qmt_normalize.trading_date`, `_bucket_label_minute`, `compute_dense_coverage`
- Produces: 保持签名不变：`resample_intraday(df_1m: pd.DataFrame, minutes: int) -> pd.DataFrame`；`build_intraday(df_1m: pd.DataFrame) -> tuple[dict[str, pd.DataFrame], DenseCoverage]` 返回精确 6 个键 `("1m", "3m", "5m", "15m", "30m", "60m")`

- [ ] **Step 1: Write the failing tests (TDD RED)**

In `backend/tests/test_qmt_resample.py`, add tests pinning:
- `test_intraday_full_day_totals_includes_1m_5m_30m`: asserts `len(resample_intraday(df, 1)) == 240`, `len(resample_intraday(df, 5)) == 48`, `len(resample_intraday(df, 30)) == 8` alongside existing `80 / 16 / 4`.
- `test_intraday_1m_folds_0930_into_0931_and_handles_unsorted_input`: shuffles rows of `_full_day_1m()`, runs `resample_intraday(shuffled, 1)`, asserts `len == 240`, first bar has `datetime == _ep(931)`, `open == 0.0` (09:30 open), `high == 1.5`, `low == -0.5`, `close == 1.0` (09:31 close), `volume == 2`, `amount == 2.0`, morning ends at `11:30` (120 bars), afternoon starts at `13:01` (120 bars).
- `test_intraday_out_of_session_only_returns_empty_no_crash`: extend/keep check for `minutes=1` returning empty with `_OHLCV_COLS`.
- Update `test_build_intraday_drops_partial_day_from_all_periods`: verify `set(windows.keys()) == {"1m", "3m", "5m", "15m", "30m", "60m"}` and corrupted day `2026-07-02` has 0 bars in all 6 periods.
- `test_intraday_higher_period_ohlcv_matches_1m_reaggregation`: on a full day with varying highs/lows/volumes, verify aggregating the `1m` (240 bars) output per `5m` / `30m` bucket yields bit-identical OHLCV to `resample_intraday(raw_241, 5/30)`.

- [ ] **Step 2: Run tests to verify failure (RED)**

Run: `pytest backend/tests/test_qmt_resample.py -v`
Expected: FAIL (`build_intraday` missing `"1m"`, `"5m"`, `"30m"` keys).

- [ ] **Step 3: Implement vectorized `resample_intraday` & 6-period `build_intraday` in `backend/qmt_resample.py`**

1. In `resample_intraday(df_1m: pd.DataFrame, minutes: int) -> pd.DataFrame`:
   - If `df_1m.empty`: return `df_1m.copy()`.
   - Copy, compute `_date = df["datetime"].map(trading_date)`, `_cm = df["datetime"].map(_mins_of_day)`, `_label_min = df["_cm"].map(lambda c: _bucket_label_minute(c, minutes))`, filter `df["_label_min"].notna()`.
   - If filtered frame is empty: return `pd.DataFrame([], columns=_OHLCV_COLS)`.
   - Compute `label_epoch` once per unique `(_date, _label_min)` pair via `int(_dt.datetime(d.year, d.month, d.day, lm // 60, lm % 60, 0, tzinfo=_SH).timestamp())` (preserving tzdb handling without naive epoch arithmetic) and map back onto `df["_label_epoch"]`, sort once by `datetime` (`kind="mergesort"`), then aggregate via `df.groupby("_label_epoch", sort=True).agg(open=("open", "first"), high=("high", "max"), low=("low", "min"), close=("close", "last"), volume=("volume", "sum"), amount=("amount", "sum")).reset_index().rename(columns={"_label_epoch": "datetime"})`. Cast `volume` to `int`, `open/high/low/close/amount` to `float`, select `_OHLCV_COLS`, and `sort_values("datetime").reset_index(drop=True)`.
   - Verify with `test_qmt_resample.py` that OHLCV & empty schema are identical to the original `_agg` implementation.
2. In `build_intraday(df_1m: pd.DataFrame)`:
   - Change period list from `(("3m", 3), ("15m", 15), ("60m", 60))` to `(("1m", 1), ("3m", 3), ("5m", 5), ("15m", 15), ("30m", 30), ("60m", 60))`.
   - Keep `cov = compute_dense_coverage(df_1m)` unchanged (raw 241 epochs/day).

- [ ] **Step 4: Run tests to verify pass (GREEN)**

Run: `pytest backend/tests/test_qmt_resample.py -v`
Expected: PASS (0 failed, 0 skipped).

- [ ] **Step 5: Commit**

```bash
git add backend/qmt_resample.py backend/tests/test_qmt_resample.py
git commit -m "feat(qmt): vectorize resample_intraday and extend build_intraday to 6 periods with 1m=240/day"
```

---

### Task 2: 生成器 v3 核心升级（9 周期、`1m` 原子轴、`user_version = 3` 与 DDL 同步）

**Files:**
- Modify: `backend/generate_training_sets.py:61-125,238-275,277-405`
- Modify: `backend/sql/training_set_schema_v1.sql:1-25`
- Modify: `backend/sql/tests/test_training_set_schema.sh:10-38`
- Modify: `scripts/acceptance/plan_b2_generate_training_sets.sh:19-42`
- Test: `backend/tests/test_generate_training_sets.py`, `backend/tests/test_training_set_ddl_no_drift.py`

**Interfaces:**
- Consumes: Task 1's 6 intraday periods in PG/window dicts
- Produces (`backend/generate_training_sets.py`):
  - `SCHEMA_VERSION = 3`
  - `MIN_PERIOD = "1m"`
  - `PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")`
  - `PERIOD_BEFORE_CAP = {"monthly": None, "weekly": 120, "daily": 150, "60m": 150, "30m": 150, "15m": 150, "5m": 150, "3m": 150, "1m": 150}`
  - `CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})` (plus `_CLOSE_LABELLED = CLOSE_LABELLED_PERIODS`)
  - `INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}` (plus `_INTRADAY_EXPECTED = INTRADAY_EXPECTED`)
  - `assign_global_indices(windows: dict[str, pd.DataFrame]) -> dict[str, pd.DataFrame]` (assigns `global_index` ONLY to `"1m"`, aligns `end_global_index` of all 9 periods against `m1_dts`)

- [ ] **Step 1: Write the failing tests (TDD RED)**

In `backend/tests/test_generate_training_sets.py`:
- Update `_STEP` to include `"5m": 300`, `"30m": 1_800`, `"1m": 60`, and update `_index_windows()` to a realistic 9-period `1m`-axis fixture (with `"1m": _df("1m", [0, 10, 20, 30, 40, 50])`, `"3m": _df("3m", [10, 30, 50])`, `"5m": _df("5m", [20, 50])`, `"15m": _df("15m", [0, 30, 60])`, `"30m": _df("30m", [30, 60])`, `"60m": _df("60m", [-100, -90, 40])`, `"daily": _df("daily", [0, 50])`, `"weekly": _df("weekly", [50])`, `"monthly": _df("monthly", [-100, 20])`).
- Update/add assertions:
  - `SCHEMA_VERSION == 3`, `MIN_PERIOD == "1m"`, `PERIODS == ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")`, `CLOSE_LABELLED_PERIODS == frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})`, `INTRADAY_EXPECTED == {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}`.
  - `test_assign_1m_global_index_and_end_equal` (replace 3m test): asserts `1m` has `global_index == end_global_index == [0, 1, 2, 3, 4, 5]` while **all other 8 periods including `3m`, `5m`, `30m`** have `global_index.isna().all()`.
  - `test_assign_end_global_index_5m_non_3m_aligned`: asserts `"5m"`/`"30m"`/`"3m"` align strictly to `1m` axis (even when `5m` close does not fall on a `3m` close).
  - Update all 4 existing `per_day_intraday_complete` tests (`test_generate_training_sets.py:318-365`: `test_per_day_intraday_complete_all_periods_hardgate`, `test_per_day_intraday_complete_catches_short_60m_before_context`, `test_per_day_intraday_complete_catches_missing_tail_day`, `test_per_day_intraday_complete_catches_dropped_day_in_before_context`) so their `_win`/window dict builders populate all 6 intraday periods `("1m", "3m", "5m", "15m", "30m", "60m")` matching `INTRADAY_EXPECTED`.
  - Update `test_period_end_close_labelled_returns_input_unchanged` (`test_generate_training_sets.py:831-836`) to iterate all 6 `CLOSE_LABELLED_PERIODS` (`"1m", "3m", "5m", "15m", "30m", "60m"`).
  - `test_per_day_intraday_complete_v3_and_d0_boundary_cap_150`: verifies default 6 periods `{1m:240, 3m:80, 5m:48, 15m:16, 30m:8, 60m:4}`; also constructs a window where `before_cap=150` gives `1m` boundary day `d0` 150 bars, `5m` `d0` 6 bars, `30m` `d0` 6 bars while `full_bars` has full 240/48/8 → returns `True`; mutating `full_bars["1m"]` on `d0` from `240` down to `239` (or `5m` from `48` to `47`, `30m` from `8` to `7`) → returns `False`.
  - Assert `conn.execute("PRAGMA user_version").fetchone()[0] == 3` literally in `test_build_sqlite_user_version_meta_and_rowcount`.

- [ ] **Step 2: Run tests to verify failure (RED)**

Run: `pytest backend/tests/test_generate_training_sets.py backend/tests/test_training_set_ddl_no_drift.py -v`
Expected: FAIL on `SCHEMA_VERSION == 3`, `MIN_PERIOD == "1m"`, missing `CLOSE_LABELLED_PERIODS`/`INTRADAY_EXPECTED`, `user_version == 2`.

- [ ] **Step 3: Implement v3 constants, `1m` axis, DDL, and scripts**

1. Update `backend/generate_training_sets.py`:
   - Set `SCHEMA_VERSION = 3`, `MIN_PERIOD = "1m"`, `PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")`.
   - Update `PERIOD_BEFORE_CAP = {"monthly": None, "weekly": 120, "daily": 150, "60m": 150, "30m": 150, "15m": 150, "5m": 150, "3m": 150, "1m": 150}`.
   - Define `CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})` and `_CLOSE_LABELLED = CLOSE_LABELLED_PERIODS`.
   - Define `INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}` and `_INTRADAY_EXPECTED = INTRADAY_EXPECTED`.
   - In `build_training_windows`: replace `("3m", "15m", "60m")` with `CLOSE_LABELLED_PERIODS`.
   - In `assign_global_indices`: rename `three`/`three_dts`/`n3` to `m1`/`m1_dts`/`n1` (`m1 = windows[MIN_PERIOD].sort_values("datetime").reset_index(drop=True)`), error message `"1m 窗口为空，无法建 global_index"`, compute `bisect_right(m1_dts, upper) - 1`, `global_index` assigned iff `period == MIN_PERIOD`.
   - In `_TRAINING_SET_DDL`: set literal `PRAGMA user_version = 3;` (NO quotes or `[` anywhere in DDL!). Update comment pointing to `scripts/acceptance/plan_b2_generate_training_sets.sh:30`.
2. Update `backend/sql/training_set_schema_v1.sql`:
   - Change `PRAGMA user_version = 2;` → `PRAGMA user_version = 3;` and update header SQL `--` comments (remember: ZERO `'`, `"`, `` ` ``, `[` characters inside the `.sql` file!).
3. Update `backend/sql/tests/test_training_set_schema.sh`: check `UV == "3"` and update message to `user_version=3`.
4. Update `scripts/acceptance/plan_b2_generate_training_sets.sh`: update G4 anchors (`MIN_PERIOD = "1m"`, `bisect_right(m1_dts, upper) - 1`), G6 anchor (`PRAGMA user_version = 3`), and narrow G8 SQL check to `backend/sql/schema.sql backend/sql/migrations/` with C1 comment.

- [ ] **Step 4: Run tests & schema scripts to verify pass (GREEN)**

Run:
```bash
pytest backend/tests/test_generate_training_sets.py backend/tests/test_training_set_ddl_no_drift.py -v
./backend/sql/tests/test_training_set_schema.sh
```
Expected: ALL PASS, script exits 0 (`PASS: training_set_schema_v1.sql deploys with user_version=3`).
> **阶段性跨任务说明：** 从 Task 2 完成到 Task 4 完成期间，尚未升级至 v3 的下游校验器测试（`test_training_set_validate.py`、`test_publish_bundle.py`、`test_qmt_pilot.py`）会按预期处于 RED 状态，将在 Task 4 统一转 GREEN。

- [ ] **Step 5: Commit**

```bash
git add backend/generate_training_sets.py backend/sql/training_set_schema_v1.sql backend/sql/tests/test_training_set_schema.sh scripts/acceptance/plan_b2_generate_training_sets.sh backend/tests/test_generate_training_sets.py
git commit -m "feat(trainingset-v3): upgrade generator, DDL, and 1m atomic axis to 9 periods and user_version=3"
```

---

### Task 3: B1 Ingest、CSV 导入与 PG E2E 链路升级至 9 周期

**Files:**
- Modify: `backend/qmt_ingest.py:146,180-192`
- Modify: `backend/import_csv.py:215,238-246,306,369,717`
- Modify: `backend/generate_training_sets.py:684-775` (docstrings/comments only: `"六周期"` → `"九周期"`)
- Modify: `backend/scripts/verify_qmt_pg_chain.py:170-195`
- Modify: `backend/scripts/verify_repeatable_read_snapshot.py:6` (comment `"六周期"` → `"九周期"`)
- Verify (read & check): `backend/tests/_qmt_fixtures.py`
- Modify & Test: `backend/tests/test_qmt_ingest.py`, `backend/tests/test_import_csv.py`, `backend/tests/test_qmt_e2e_generation.py`, `backend/tests/test_b2_reconnect_integration.py:318-334,1225`

**Interfaces:**
- Consumes: `generate_training_sets.CLOSE_LABELLED_PERIODS`, `generate_training_sets.PERIODS`, `qmt_resample.build_intraday` (6 intraday periods)
- Produces: `ImportBundle.records` keyed by all 9 `PERIODS`; `import_csv._QMT_PERIODS == PERIODS`; `import_csv.KNOWN_PERIODS` covering all 9 periods

- [ ] **Step 1: Write/update failing tests (TDD RED)**

1. `backend/tests/test_qmt_ingest.py`:
   - In `test_valid_returns_bundle`: assert `set(b.records.keys()) == {"monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m"}`.
   - Add check that each intraday period's bar count on dense days matches `{1m:240, 3m:80, 5m:48, 15m:16, 30m:8, 60m:4}` per dense day.
2. `backend/tests/test_import_csv.py`:
   - Update `_QMT_PERIODS` helpers/tests (lines ~507–550, 828, 839, 1082, 1098, 1432, 1621):
     - `test_bundle_missing_period_rejects`: delete `"1m"` (or `"5m"`).
     - `test_bundle_extra_period_rejects`: set `recs["2m"] = recs["1m"]` (extra key outside 9 periods).
     - `test_bundle_period_mismatch_rejects`: set `valid_bundle.records["1m"][0]["period"] = "5m"`.
     - Stub dicts in lines 828/839/1082/1098/1432 include `"5m"`, `"30m"`, `"1m"` (all 9 periods), and line 1621 uses `SCHEMA_VERSION` (`3`).
   - Add test confirming `set(KNOWN_PERIODS) == set(PERIODS)` and `KNOWN_PERIODS` contains `"5m"` and `"30m"`.
3. `backend/tests/test_qmt_e2e_generation.py`:
   - Assert generated `.zip` opens SQLite with `PRAGMA user_version == 3`, all 9 periods present in `klines`, and `global_index` non-null ONLY for `'1m'` (calling `validate_training_set_zip` on `zips[0]` is added in Task 4 once the validator itself supports v3).
4. `backend/tests/test_b2_reconnect_integration.py:318-334`:
   - Update `test_training_set_sqlite_has_all_six_periods` → rename to `test_training_set_sqlite_has_all_nine_periods`, assert `periods == {"monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m"}`, query `SELECT COUNT(*) FROM klines WHERE period='1m' AND global_index IS NOT NULL` (`n_gi > 0`), and verify `period='3m'` has `global_index IS NULL`.

- [ ] **Step 2: Run tests to verify failure (RED)**

Run: `pytest backend/tests/test_qmt_ingest.py backend/tests/test_import_csv.py backend/tests/test_qmt_e2e_generation.py backend/tests/test_b2_reconnect_integration.py -k "not real_pg" -v`
Expected: FAIL (`build_stock_import` missing `"1m"`, `"5m"`, `"30m"` keys; `_QMT_PERIODS` only 6 periods; `test_b2_reconnect_integration` fails on `period='3m' AND global_index IS NOT NULL`).

- [ ] **Step 3: Implement 9-period assembly in `backend/qmt_ingest.py`, `backend/import_csv.py`, and `backend/scripts/verify_qmt_pg_chain.py`**

1. In `backend/qmt_ingest.py`:
   - Import `CLOSE_LABELLED_PERIODS` from `generate_training_sets`.
   - Build `period_dfs = {"monthly": monthly, "weekly": weekly, "daily": cln_daily, **{p: intraday[p] for p in ("60m", "30m", "15m", "5m", "3m", "1m")}}`.
   - In the empty-check loop over `PERIODS`: `_reject("no_intraday_after_dense_filter" if p in CLOSE_LABELLED_PERIODS else "empty_period")`.
2. In `backend/import_csv.py`:
   - `generate_training_sets` does not import `import_csv`, so import `PERIODS` from `generate_training_sets` at module top and set `_QMT_PERIODS = PERIODS` alongside `KNOWN_PERIODS = ("1m", "3m", "5m", "15m", "30m", "60m", "daily", "weekly", "monthly")`.
   - Update stale `"六周期"` docstrings/error text/help text (`generate_training_sets.py:684-775`, `qmt_ingest.py:146`, `import_csv.py:239,243,306,717`, `verify_repeatable_read_snapshot.py:6`, and test docstrings `test_import_csv.py:517,524`, `test_generate_training_sets.py:669`, `test_b2_reconnect_integration.py:319,1225` → `"九周期"`; no test pins `"period 集合 ≠ 六周期"` via `match=`).
3. In `backend/scripts/verify_qmt_pg_chain.py`:
   - Update lines 173–193 from `'3m'` to `'1m'` (`MIN_PERIOD`) so the chain replacement check verifies the `1m` atomic axis (`SELECT COUNT(*) FROM klines WHERE stock_code=$1 AND period='1m' AND datetime=$2`).
4. Check `backend/tests/_qmt_fixtures.py` with real `build_stock_import` → `generate_batch` to confirm `gen_valid_sources` (`n_years_daily=4, n_days_1m=250`) satisfies 8-month windows + `1m` `150` before-cap cleanly.

- [ ] **Step 4: Run tests to verify pass (GREEN)**

Run: `pytest backend/tests/test_qmt_ingest.py backend/tests/test_import_csv.py backend/tests/test_qmt_e2e_generation.py backend/tests/test_b2_reconnect_integration.py -v`
Expected: PASS (0 failed, 0 skipped).

- [ ] **Step 5: Commit**

```bash
git add backend/qmt_ingest.py backend/import_csv.py backend/generate_training_sets.py backend/scripts/verify_qmt_pg_chain.py backend/scripts/verify_repeatable_read_snapshot.py backend/tests/test_qmt_ingest.py backend/tests/test_import_csv.py backend/tests/test_generate_training_sets.py backend/tests/test_qmt_e2e_generation.py backend/tests/test_b2_reconnect_integration.py
git commit -m "feat(ingest): support 9 periods across qmt_ingest, import_csv, and e2e generation"
```

---

### Task 4: v3 严格 Fail-Closed 校验器、Manifest 与 Publish/P3 测试夹具升级

**Files:**
- Modify: `backend/training_set_validate.py:18-35,260-355`
- Modify: `backend/publish_manifest.py:1-19,89-117`
- Modify: `backend/tests/p3_test_helpers.py:48-75`
- Test: `backend/tests/test_training_set_validate.py`, `backend/tests/test_publish_bundle.py`, `backend/tests/test_qmt_pilot.py`, `backend/tests/test_qmt_e2e_generation.py` (add `validate_training_set_zip` check)

**Interfaces:**
- Consumes (`training_set_validate.py` from `generate_training_sets`): public `CLOSE_LABELLED_PERIODS`, `MIN_PERIOD`, `PERIODS`, `SCHEMA_VERSION`, `crc32_hex`, `period_end` (NO underscore-prefixed cross-module imports — guarded by `test_p3_module_graph_acyclic_and_no_private_coupling`).
- Produces: unchanged public API facades in `training_set_validate`, `publish_manifest`, `publish_export`, `publish_import`, `qmt_pilot` (verified by `test_p3_public_facade_api_parity`); `build_valid_training_set_zip` yielding valid v3 9-period ZIPs.

- [ ] **Step 1: Write the failing tests & v3 `p3_test_helpers` fixture (TDD RED)**

1. Update `backend/tests/p3_test_helpers.py::_populate_valid_kline_rows` (note line `49` currently has `base_dt = 1756689000` with inaccurate `# 09:30` comment — actual `09:10` CST):
   - Use `2025-09-01` Monday: `1m` has 60 bars from `09:31` (`1756690260`) to `10:30` (`1756690260 + 59 * 60 = 1756693800`) with `global_index = end_global_index = idx` (`0..59`);
   - `3m`: 20 bars (`09:33, 09:36, ..., 10:30`) → `end_global_index = [2, 5, ..., 59]` (`global_index=None`);
   - `5m`: 12 bars (`09:35, 09:40, ..., 10:30`) → `end_global_index = [4, 9, ..., 59]` (`global_index=None`);
   - `15m`: 4 bars (`09:45=1756691100, 10:00=1756692000, 10:15=1756692900, 10:30=1756693800`) → `end_global_index = [14, 29, 44, 59]`;
   - `30m`: 2 bars (`10:00, 10:30`) → `end_global_index = [29, 59]`;
   - `60m`: 1 bar (`10:30`) → `end_global_index = [59]`;
   - `daily`, `weekly`, `monthly`: `1756656000` (`2025-09-01 00:00:00 Asia/Shanghai`), `end_global_index = 59`, `global_index = None`.
   - Every single close-labelled non-`1m` interval covers `>= 1` `1m` bar and `lower <= end_global_index` holds!
2. In `backend/tests/test_training_set_validate.py`:
   - In `test_validate_rejects_corrupt_sqlite_schema_and_meta`:
     - Replace `("PRAGMA user_version = 1", "user_version")` with BOTH `("PRAGMA user_version = 1", "user_version")` AND `("PRAGMA user_version = 2", "user_version")` (explicit v2 rejection!).
     - Replace unknown period `"5m"` case with `"2m"` (unknown period).
     - Test deleting `"1m"`, deleting `"3m"`, deleting `"5m"`, deleting `"30m"` (`"缺少周期"`).
     - Test setting `3m` `global_index = 0` (`"global_index 存储类型应为 null"`).
     - Test setting `1m` `global_index = NULL` (`"global_index 存储类型应为 integer"`) or `global_index = 99` (`"1m index 在位置 0 不连续"`).
     - Keep/update OHLC & price-col-type tests targeting `period='1m'`.
   - In `test_validate_rejects_bad_end_global_index_and_coverage_lower_bounds`: adjust mutated indices for the 60-bar `1m` axis:
     - `60m` set `end_global_index = 58` → `"end_global_index 失配"`;
     - `15m` bar at `10:00` (`end_global_index=29`) mutated with `UPDATE klines SET datetime = 1756691101, end_global_index = 14 WHERE period='15m' AND end_global_index=29` (prev `15m` bar at `09:45` is `1756691100`, so `period_end = 1756691101 > 1756691100`, `expected_end = bisect_right(m1_dts, 1756691101) - 1 = 14 == end_global_index`, and `lower = bisect_right(m1_dts, 1756691100) = 15 > 14` → raises `"覆盖下界越界"`).
3. In `backend/tests/test_publish_bundle.py`:
   - Explicitly add test verifying `build_manifest` / `export_publish_bundle` / `import_publish_bundle` emit `"contract_version": "1.18"` with `"schema_version": 3`, and `parse_manifest_dict` + `import_publish_bundle` reject `schema_version = 2` (both manifest field `schema_version: 2` and a swapped v2 `user_version = 2` ZIP payload).
4. In `backend/tests/test_qmt_e2e_generation.py`:
   - Import `validate_training_set_zip` from `training_set_validate` and assert `validate_training_set_zip(zips[0])` succeeds on the E2E-generated v3 ZIP.

- [ ] **Step 2: Run tests to verify failure (RED)**

Run: `pytest backend/tests/test_training_set_validate.py backend/tests/test_publish_bundle.py backend/tests/test_qmt_pilot.py backend/tests/test_qmt_e2e_generation.py -v`
Expected: FAIL (`_ALLOWED_PERIODS` / `_CLOSE_LABELLED_PERIODS` / `_validate_m3_series` still expect `3m` and 6 periods).

- [ ] **Step 3: Implement v3 `training_set_validate.py` & `publish_manifest.py` transition docs**

1. In `backend/training_set_validate.py`:
   - Change line 18 import to:
     `from generate_training_sets import CLOSE_LABELLED_PERIODS, MIN_PERIOD, PERIODS, SCHEMA_VERSION, crc32_hex, period_end`
   - Remove `_CLOSE_LABELLED_PERIODS = frozenset({"3m", "15m", "60m"})` (line 30).
   - In `_validate_row_storage_and_values`: `expected_gi_type = "integer" if period == MIN_PERIOD else "null"`.
   - Rename `_validate_m3_series` → `_validate_m1_series(m1_rows)` (checking `1m datetime` strictly increasing, `global_index == idx`, `end_global_index == idx`, returning `m1_dts`).
   - Update `_coverage_lower_bound(..., m1_dts)` and `_validate_non_m1_series(period, rows, m1_dts)` using `CLOSE_LABELLED_PERIODS`, `bisect_right(m1_dts, pe) - 1`, `clamp(0, m1_max)`.
   - In `_validate_period_semantics`: `m1_dts = _validate_m1_series(by_period[MIN_PERIOD])` and iterate `for period in PERIODS: if period != MIN_PERIOD: _validate_non_m1_series(period, by_period[period], m1_dts)`.
2. In `backend/publish_manifest.py`:
   - Update module docstring / `build_manifest` comment noting C1 transition: `schema_version=3` pairs temporarily with `contract_version="1.18"` until Track A `A3 (v3-iOS)` unifies both ends at `"1.19"`.
   - Preserve exact DAG tier, zero private imports, and all public facade names.

- [ ] **Step 4: Run tests to verify pass (GREEN)**

Run: `pytest backend/tests/test_training_set_validate.py backend/tests/test_publish_bundle.py backend/tests/test_qmt_pilot.py backend/tests/test_qmt_e2e_generation.py -v`
Expected: PASS (0 failed, including `test_p3_module_graph_acyclic_and_no_private_coupling`, `test_p3_public_facade_api_parity`, and E2E `validate_training_set_zip(zips[0])`).

- [ ] **Step 5: Commit**

```bash
git add backend/training_set_validate.py backend/publish_manifest.py backend/tests/p3_test_helpers.py backend/tests/test_training_set_validate.py backend/tests/test_publish_bundle.py backend/tests/test_qmt_e2e_generation.py
git commit -m "feat(validate,publish): enforce v3 fail-closed 9-period/1m semantics and add negative fixtures"
```

---

### Task 5: 重建流水线（`SCHEMA_VERSION = 3`）与历史 P4-3 / P11c 闭包守卫兼容

**Files:**
- Modify: `backend/generate_rebuild_sql.py:29-36,175-220,441-516,720-742,1195-1225,1295-1325,1405-1435,1580-1620,1825-1865,2045-2075`
- Test & Closure Guard Fixtures: `backend/tests/test_generate_rebuild_sql.py`, `backend/tests/test_rebuild_closure_guards.py:386,566,572,617-637,953,959`, `backend/tests/test_rebuild_training_sets.py`

**Interfaces:**
- Produces (`generate_rebuild_sql.py`):
  - `HISTORICAL_V2_SCHEMA_VERSION = 2`
  - Render path: `_prepare_v2_rows(..., expect_schema_version: int = SCHEMA_VERSION)`, `_render_single_expected_sql(..., expect_schema_version: int = SCHEMA_VERSION)`, `render_p11_sql(..., expect_schema_version: int = SCHEMA_VERSION)`, `render_p15_sql(..., expect_schema_version: int = SCHEMA_VERSION)`, `render_p11b_sql(..., expect_schema_version: int = SCHEMA_VERSION)`
  - Verify path: `verify_generated_sql(..., expect_new_schema_version: int = SCHEMA_VERSION)`, `load_rebuild_manifest(..., expect_new_schema_version: int = SCHEMA_VERSION)`
  - P11c audit path: `verify_p11c_sql(..., expect_schema_version: int = HISTORICAL_V2_SCHEMA_VERSION)`, `verify_p11c_rollback_sql(..., expect_schema_version: int = HISTORICAL_V2_SCHEMA_VERSION)`

- [ ] **Step 1: Write/check failing tests (TDD RED)**

Run existing rebuild tests right now against `SCHEMA_VERSION = 3` to observe exact RED failures:
Run: `pytest backend/tests/test_rebuild_training_sets.py backend/tests/test_generate_rebuild_sql.py backend/tests/test_rebuild_closure_guards.py -v`
Expected:
- Historical P4-3 / P11c closure tests fail because `p4_3_v2_manifest_tuples.json["new"]`, `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql`, and `2026-12-02-qmt-nas-p11c-*.sql` hold committed v2 (`schema_version=2`) rows, whereas `SCHEMA_VERSION` is now `3`.
- Synthetic v2 tree builder `_render_candidate_sql` / `_build_v2_candidate_tree` in `backend/tests/test_rebuild_closure_guards.py:617-637` also raises `RebuildMismatch` (via `_prepare_v2_rows` hardcoding `expect_schema_version=SCHEMA_VERSION`), breaking ~12 downstream synthetic closure-guard tests (`:679..889`).
- Also add an explicit test in `backend/tests/test_generate_rebuild_sql.py` proving both default `render_p11b_sql(...)` and `verify_generated_sql(..., kind="p11b")` reject `schema_version = 2` and enforce `SCHEMA_VERSION == 3`, while historical audit/render callers explicitly opt into `HISTORICAL_V2_SCHEMA_VERSION`.

- [ ] **Step 2: Implement `HISTORICAL_V2_SCHEMA_VERSION` parameterization in `generate_rebuild_sql.py` & update historical test calls**

1. In `backend/generate_rebuild_sql.py`:
   - Add `HISTORICAL_V2_SCHEMA_VERSION = 2`.
   - Render path: add `expect_schema_version: int = SCHEMA_VERSION` to `_prepare_v2_rows` (`:441-457` → `assert_seven_tuple_shape(..., expect_schema_version=expect_schema_version)`), `_render_single_expected_sql` (`:460-483`), `render_p11_sql` (`:486-499`), `render_p15_sql` (`:502-515`), and `render_p11b_sql` (`:720-741` → `_prepare_v2_rows(..., expect_schema_version=expect_schema_version)`).
   - Verify path: add `expect_new_schema_version: int = SCHEMA_VERSION` to `verify_generated_sql` and pass it into:
     - `load_rebuild_manifest(..., expect_new_schema_version=expect_new_schema_version)` (`:203`);
     - `_verify_p11_body` (`:1210`), `_verify_p15_body` (`:1310`), `_verify_p11b_body` (`:1423`) → `_verify_expected_temp_table(..., expect_schema_version=expect_new_schema_version)`.
   - P11c path: add `expect_schema_version: int = HISTORICAL_V2_SCHEMA_VERSION` to `_assert_p11c_expected_pair`, `_verify_p11c_common`, `verify_p11c_sql`, `verify_p11c_rollback_sql` (forwarding `expect_schema_version` instead of hardcoded `SCHEMA_VERSION` at `:1841/1847` and `:2053,2061`).
2. In `backend/tests/test_rebuild_closure_guards.py`:
   - Import `HISTORICAL_V2_SCHEMA_VERSION` from `generate_rebuild_sql`:
     - Pass `expect_schema_version=HISTORICAL_V2_SCHEMA_VERSION` to `render_p11_sql`, `render_p15_sql`, `render_p11b_sql` inside `_render_candidate_sql` (`:617-627`) so `_build_v2_candidate_tree` (`:630-637`) and its ~12 downstream closure tests (`:679..889`) render and verify synthetic v2 candidate trees consistently;
     - Pass `HISTORICAL_V2_SCHEMA_VERSION` for `fixture_data["new"]` / `norm_v2_container` / `active_new_rows` around lines `386, 566, 572, 953, 959` (and `expect_new_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION` inside `_build_v2_candidate_tree` verifiers where needed), while preserving `expect_schema_version=r.LEGACY_SCHEMA_VERSION` (`1`) for `"old"`.
3. In `backend/tests/test_generate_rebuild_sql.py`:
   - In `test_container_mode_verifies_historical_p11b_and_fixture` (lines 1266–1280) and historical `p11b` fixture comparisons against `p4_3_v2_manifest_tuples.json`: pass `expect_new_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION`, while live `_make_rows(g.SCHEMA_VERSION, ...)` tests continue asserting `g.SCHEMA_VERSION` (`3`).
   - Also check `backend/tests/test_rebuild_training_sets.py`: verify all tests pass with `g.SCHEMA_VERSION == 3` (any hardcoded `", 2,"` replacement in `_write_synthetic_v1_p11` still reads committed v2 P11 SQL → keep `2` matching `_P11`).

- [ ] **Step 3: Run tests to verify pass (GREEN)**

Run: `pytest backend/tests/test_rebuild_training_sets.py backend/tests/test_generate_rebuild_sql.py backend/tests/test_rebuild_closure_guards.py -v`
Expected: PASS (0 failed).

- [ ] **Step 4: Commit**

```bash
git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py backend/tests/test_rebuild_closure_guards.py backend/tests/test_rebuild_training_sets.py
git commit -m "fix(rebuild): parameterize historical v2 closure guards while enforcing SCHEMA_VERSION=3 on live rebuilds"
```

---

### Task 6: 新增 v3 跨端契约 Fixture（`999003.SZ`）并只读保留 v2 `999002.SZ`

**Files:**
- Preserve untouched: `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`
- Create: `tests/contract-fixtures/training-set/999003.SZ_1774972800.zip`
- Modify: `backend/tests/_trainingset_contract_fixture.py`
- Modify: `backend/tests/test_trainingset_contract_fixture.py`
- Modify: `backend/scripts/regen_trainingset_contract_fixture.py` (confirm docstrings/imports align with `999003.SZ` + add optional `--check` or clean printout)
- Modify: `tests/contract-fixtures/training-set/README.md`

**Interfaces:**
- Produces (`backend/tests/_trainingset_contract_fixture.py`): `STOCK_CODE = "999003.SZ"`, `STOCK_NAME = "跨端契约样例v3"`, `START_DATETIME = 1774972800`, `END_DATETIME = 1775059199`, `FIXTURE_ZIP_NAME = "999003.SZ_1774972800.zip"`, `LEGACY_V2_FIXTURE_ZIP` pointing to `999002.SZ_1774972800.zip`, `RAW_DATETIMES` for all 9 periods, `build_windows()`, `build_fixture(output_dir)`.

- [ ] **Step 1: Update `_trainingset_contract_fixture.py` & `test_trainingset_contract_fixture.py` first (TDD RED)**

1. Update `backend/tests/test_trainingset_contract_fixture.py`:
   - Pin identity constants: `STOCK_CODE == "999003.SZ"`, `START_DATETIME == 1774972800`, `END_DATETIME == 1775059199`, `FIXTURE_ZIP_NAME == "999003.SZ_1774972800.zip"`, `FIXTURE_DB_NAME == "999003.SZ_1774972800.db"`.
   - Pin all 9 hand-derived `EXPECTED_END_GLOBAL_INDEX` vectors (per Spec §4.1.2):
     - `"1m"`: `list(range(32))`
     - `"3m"`: `[1, 3, 4, 6, 7, 9, 11, 12, 14, 15, 17, 19, 20, 22, 23, 25, 27, 28, 30, 31]`
     - `"5m"`: `[2, 4, 5, 7, 10, 12, 13, 15, 18, 20, 21, 23, 26, 28, 29, 31]`
     - `"15m"`: `[4, 7, 12, 15, 20, 23, 28, 31]`
     - `"30m"`: `[4, 7, 12, 15, 20, 23, 28, 31]`
     - `"60m"`: `[7, 15, 23, 31]`
     - `"daily"`: `[0, 7, 15, 23, 31]`
     - `"weekly"`: `[0, 7]`
     - `"monthly"`: `[0, 0, 23, 31]`
   - Assert literal `user_version == 3`, `global_index` non-null ONLY for `'1m'` (`== EXPECTED_END_GLOBAL_INDEX['1m']`), total `klines` == `99` (`test_fixture_matches_hand_written_expectations` & `test_drift_gate_compares_row_content_not_just_the_member_list`), and `validate_training_set_zip(zip_path)` succeeds for both `fresh` and `committed`.
   - Add `test_legacy_v2_fixture_999002_preserved_and_rejected_by_v3_validator()`: verifies `LEGACY_V2_FIXTURE_ZIP.is_file()`, member DB has `PRAGMA user_version == 2`, and `validate_training_set_zip(LEGACY_V2_FIXTURE_ZIP)` raises `TrainingSetValidationError(match="user_version")`!
2. Update `backend/tests/_trainingset_contract_fixture.py`:
   - Configure `STOCK_CODE = "999003.SZ"`, `STOCK_NAME = "跨端契约样例v3"`, `LEGACY_V2_FIXTURE_ZIP = REPO_ROOT / "tests" / "contract-fixtures" / "training-set" / "999002.SZ_1774972800.zip"`, 4 trading days `_DAYS`, `_INTRADAY_1M = ((9, 31), (9, 33), (9, 35), (11, 27), (11, 30), (14, 55), (14, 57), (15, 0))`, and 9-period `RAW_DATETIMES` matching Spec §4.1.2.

- [ ] **Step 2: Run test to verify failure before generating `999003.SZ` (RED)**

Run: `pytest backend/tests/test_trainingset_contract_fixture.py -v`
Expected: FAIL on missing `tests/contract-fixtures/training-set/999003.SZ_1774972800.zip` (`test_committed_fixture_file_exists` fails cleanly, no skips; `fresh` path assertions must already PASS proving hand-derived math matches generator!).

- [ ] **Step 3: Generate `999003.SZ_1774972800.zip` and update `README.md` & regen script**

1. Update `backend/scripts/regen_trainingset_contract_fixture.py` docstrings/messages referencing `999003.SZ` and C1 / `A3` handoff.
2. Run: `python3 backend/scripts/regen_trainingset_contract_fixture.py` to generate `tests/contract-fixtures/training-set/999003.SZ_1774972800.zip`.
3. Verify `git diff -- tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` is empty (`999002.SZ` completely untouched).
4. Update `tests/contract-fixtures/training-set/README.md` documenting `999003.SZ_1774972800.zip` (v3, `user_version=3`, 99 rows, 9 periods, `1m` axis, three features) and noting `999002.SZ_1774972800.zip` is temporarily retained read-only for iOS CI until `A3` migrates Swift tests.

- [ ] **Step 4: Run tests to verify pass (GREEN)**

Run: `pytest backend/tests/test_trainingset_contract_fixture.py -v`
Expected: ALL PASS (`fresh` & `committed` parity + hand-written vectors + v3 validator + `999002.SZ` v2 preserved & rejected).

- [ ] **Step 5: Commit**

```bash
git add tests/contract-fixtures/training-set/999003.SZ_1774972800.zip tests/contract-fixtures/training-set/README.md backend/tests/_trainingset_contract_fixture.py backend/tests/test_trainingset_contract_fixture.py backend/scripts/regen_trainingset_contract_fixture.py
git commit -m "test(contract-fixture): add v3 999003.SZ cross-end fixture and preserve v2 999002.SZ read-only"
```

---

### Task 7: 治理文档过渡态、文本守卫与 PG/Compose E2E 对齐

**Files:**
- Modify: `docs/governance/m01-schema-versioning-contract.md` (matrix cell `2 → 3` + C1 transition note + changelog entry; preserve **exact 7 `^## ` H2 sections** and keep `CONTRACT_VERSION` = `"1.18"`, `app.sqlite` = `0011_v1.18_training_epochs`, `Swift 模型版本` = `1.5` untouched!)
- Modify: `kline_trainer_modules_v1.4.md` (lines ~146, 720–760, 1882, 2239, 2302 — keep exact 1 R03 line matching `global_index` + `其它周期` + `允许重复`)
- Modify: `kline_trainer_plan_v1.5.md` (line ~1285 — keep exact 1 Index line matching `global_index` + `其它周期` + `允许重复`)
- Modify: `backend/tests/test_frozen_contract_texts.py`
- Modify: `backend/tests/publish_compose_e2e.py:352`
- Modify: `backend/tests/pilot_pg_integration.py:254,265` (update seeded synthetic `klines` period `'3m'→'1m'` and `training_sets` `schema_version` `2→3` for v3 consistency)

- [ ] **Step 1: Verify current Guard RED failures & plan exact transition state checks**

Run: `pytest backend/tests/test_frozen_contract_texts.py -v`
Expected: Guard ② (`test_tri_party_schema_version_converged_to_two`) FAILS because DDL & `generate_training_sets.py` are now at `3` while `ios/**` stays at `2`.

- [ ] **Step 2: Update governance docs (`m01`, `modules`, `plan_v1.5`) & `test_frozen_contract_texts.py`**

1. **`docs/governance/m01-schema-versioning-contract.md`**:
   - Update ``| 训练组 SQLite `PRAGMA user_version` | `3` | ... |`` with C1 transition note (`⚠️ 2026-12 轨道 C C1 起：产物已第 3 代（1m 原子轴 / 9 周期），按并行隔离协议暂不触发矩阵中「联动顶层 CONTRACT_VERSION」规则 —— **App 侧仍为 2 且 `CONTRACT_VERSION` 保持 `"1.18"`**，直到轨道 A `A3（v3-iOS）` 落地后统一收敛为 `3` 与 `"1.19"`。`) and add concise C1 transition bump-log blockquote without changing the 3 frozen iOS matrix cells or adding any `## ` H2 header.
2. **`kline_trainer_modules_v1.4.md` & `kline_trainer_plan_v1.5.md`**:
   - Update `PRAGMA user_version` table row (`2 → 3`) with the exact C1 transition constant `_C1_TRANSITION_NOTE` (so Guard ② checks presence cleanly);
   - Keep `TRAINING_SET_SCHEMA_VERSION = 2` annotations explicitly marked as C1 App-side pending `A3`;
   - Update `modules` B1/B2 period descriptions to 9 periods (`monthly / weekly / daily / 60m / 30m / 15m / 5m / 3m / 1m`) and update the single R03/Index line in both `modules` and `plan_v1.5` to `1m` (`global_index` + `其它周期` + `允许重复`) without violating Guard ①.
3. **`backend/tests/test_frozen_contract_texts.py`**:
   - Guard ①: extend `_M3_SCOPE_RE` to `_ATOMIC_SCOPE_RE = re.compile(r"(?<![A-Za-z0-9_])\.?(?:1m|m1|3m|m3)(?![A-Za-z0-9_])")` and extend `_NON_M3_PERIOD_RE` with `5m|30m|m5|m30|5分钟|30分钟`; add `1m` positive & negative self-test cases (`("1m_only.py", ["// 仅 1m 轴要求 global_index 严格递增"])`, `("mixed_5m.md", ["5m end_global_index 严格递增"])`).
   - Guard ② (`test_c1_transition_schema_version_state`): assert backend DDL & `generate_training_sets.py` are strictly `3` (and reject residual `PRAGMA user_version = 2;` / `1;`), App Swift constants (`DownloadAcceptanceRunner.swift` + `TrainingSessionCoordinator.swift`) remain cleanly at `2` (zero premature iOS drift in C1!), and `m01` + `modules` carry version `3` + `_C1_TRANSITION_NOTE`; update `test_tri_party_guard_self_test` mutations accordingly.
   - Guard ③ (`test_cross_language_contract_version_converged`): unchanged, strictly asserts `EXPECTED_CONTRACT_VERSION == "1.18"`.
4. **`backend/tests/publish_compose_e2e.py` & `backend/tests/pilot_pg_integration.py`**:
   - Line 352 of `publish_compose_e2e.py`: `assert int(ts_row["schema_version"]) == 3`.
   - Lines 254, 265 of `pilot_pg_integration.py`: update sample seed row from `'3m'` / `2` to `'1m'` / `3`.

- [ ] **Step 3: Run governance scripts & tests to verify pass (GREEN)**

Run:
```bash
pytest backend/tests/test_frozen_contract_texts.py -v
./scripts/acceptance/plan_1f_m0_1_schema_versioning.sh
./scripts/acceptance/plan_b2_generate_training_sets.sh
```
Expected: ALL PASS, both acceptance scripts exit 0.

- [ ] **Step 4: Commit**

```bash
git add docs/governance/m01-schema-versioning-contract.md kline_trainer_modules_v1.4.md kline_trainer_plan_v1.5.md backend/tests/test_frozen_contract_texts.py backend/tests/publish_compose_e2e.py backend/tests/pilot_pg_integration.py
git commit -m "docs,test(governance): record C1 v3 transition state (CONTRACT_VERSION=1.18) and align E2E assertions"
```

---

### Task 8: 全量单测、真实 Docker Pilot/Compose E2E、100 股隔离 Pilot 实测与 Pre-PR 评审

**Files:**
- Create: `docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`

- [ ] **Step 1: Full offline backend test suite + spec consistency check**

Run:
```bash
pytest backend/tests -q -rs
python3 tools/check_spec_consistency.py
```
Expected: ALL offline tests PASS (`0 failed`; note any skipped integration tests must be explicitly executed in Step 2 with Docker PG!). `check_spec_consistency.py` exits 0.

- [ ] **Step 2: Real Docker Pilot PG + Compose E2E**

Start isolated local Docker Pilot stack (`backend/docker-compose.pilot.yml`, `127.0.0.1:5434`) and run:
```bash
docker compose -f backend/docker-compose.pilot.yml up -d --wait
pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs
```
Expected: ALL tests PASS with `0 skipped`.

- [ ] **Step 3: 100-Stock Isolated Real-Staging v3 Pilot Re-Run & Volume/Latency Measurement**

⚠️ **隔离保护**：绝不写入 NAS！本地运行统一使用包含 `pandas/asyncpg` 的后端 Python 解释器 `PYTHON_BIN="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python"`（CI 环境等价 `python3`）。重置本地隔离 Pilot PostgreSQL（`127.0.0.1:5434/kline_pilot`）并使用全新本地目录 `/Users/maziming/qmt_pilot_v3_20261205/pilot_out`，从已封存 staging `/Users/maziming/qmt_pilot_real_20261205/staging` 与 `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj`（若 SMB 源不可挂载则在 staging-only 模式下运行并如实记录 `source_verification`）重跑 100 股 Pilot v3 生成与 `publish_export` 打包：
```bash
"$PYTHON_BIN" backend/qmt_pilot.py \
  --staging-dir /Users/maziming/qmt_pilot_real_20261205/staging \
  --out-dir /Users/maziming/qmt_pilot_v3_20261205/pilot_out \
  --pilot-dsn postgresql://kline_pilot_app:pilot_local_app@127.0.0.1:5434/kline_pilot \
  --target 100 --floors SH:30,SZ:40,BJ:8 \
  --seed pilot-v3-20261205 --run-id pilot-v3-20261205 \
  [--source /Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj]

"$PYTHON_BIN" backend/publish_export.py \
  --pilot-dir /Users/maziming/qmt_pilot_v3_20261205/pilot_out \
  --out /Users/maziming/qmt_pilot_v3_20261205/publish_bundle_pilot100_v3.tar.gz \
  --bundle-id bundle-pilot-v3-20261205
```
- 100 / 100 `.zip` 通过 `validate_training_set_zip`；
- 统计单包 `.zip` 字节数与解压后 `.db` 字节数（min / mean / median / p95 / max，核验相对 `64 MiB` 默认上限的裕度倍数）；
- 统计 tar.gz bundle 总体积（对比 `2 GiB` 上限）、`qmt_pilot` 生成耗时、`publish_export` 耗时；
- SH / SZ / BJ 三市场各抽检 1 只股验证 `PRAGMA user_version == 3`、9 周期行数与 `global_index` 唯一仅 `1m` 非空。
将完整实测数据写入 [`docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md)，然后停止本地 Pilot Docker 容器。

- [ ] **Step 4: Quality Gate & Parallel Isolation Audit**

Run:
```bash
git diff --name-only origin/main...HEAD -- ios/ backend/app/ backend/sql/schema.sql
./scripts/quality-check.sh --python --shell
./scripts/quality-check.sh --python --shell --incremental --base 94bcc643
python3 tools/check_spec_consistency.py
```
Expected: first command prints ZERO lines (`ios/**`, `backend/app/*.py`, `backend/sql/schema.sql` zero diff); quality checks exit 0 with `blocking=0`; spec consistency exits 0.

- [ ] **Step 5: Independent L2 Pre-PR Review**

Invoke `omp_review` (Tier L2, `opencode-go/glm-5.3`, effort `high`, read-only) on full branch diff (`git diff 94bcc643...HEAD`) + quality & 100-stock Pilot acceptance evidence per `review-routing` V1.7.1. Resolve any Critical/Major findings until `PASS`, record the Pre-PR Review Record in `docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`, commit, and present PR readiness summary on branch `feat/trainingset-v3-1m-9periods` (never push/merge to `main`).

---

## 独立评审记录（Review Record）

- **Stage**: L2 Plan Review（`review-routing` V1.7.1，Tier L2 独立只读外审，`omp` + `--tools read,grep,glob`）
- **Requested / Observed Execution Config**:
  - `requested`: `go_glm53` (`opencode-go/glm-5.3`, thinking `high`, read-only)
  - **Round 1**: `observed provider=opencode-go`, `model=glm-5.3`, `api=openai-completions`, `stopReason=stop`, `errorMessage=None`, `tool_calls=92 (glob, grep, read)` -> **Verdict: `CHANGES_REQUIRED`**（4 Major: `test_b2_reconnect_integration.py` `3m` 断言、`test_generate_training_sets.py:318-365` 四项测试、`generate_rebuild_sql.py` 校验器行号/函数路径、`test_qmt_e2e_generation.py` 显式集成校验；7 Minor；1 Suggestion → 全部修订修复）。
  - **Round 2**: `observed provider=opencode-go`, `model=glm-5.3`, `api=openai-completions`, `stopReason=stop`, `errorMessage=None`, `tool_calls=51 (glob, grep, read)` -> **Verdict: `CHANGES_REQUIRED`**（Round 1 全部项 `RESOLVED`；新发现 1 Major `F-1`：Task 5 需同步参数化 `generate_rebuild_sql.py` 渲染路径及 `test_rebuild_closure_guards.py` `_render_candidate_sql`；1 Minor `F-2`：Task 2 测试名精确校正；1 Suggestion `F-3` → 全部修订修复）。
  - **Round 3**: `observed provider=opencode-go`, `model=glm-5.3`, `api=openai-completions`, `stopReason=stop`, `errorMessage=None`, `tool_calls=36 (grep, read)` -> **Verdict: `PASS`**（`F-1` / `F-2` / `F-3` 均已逐行核验解决，Tasks 1–8 无任何 Critical/Major 阻塞项）。
