# 真实 QMT 源首次 100 股 Pilot 执行与本地出货校验验收报告（2026-12-05）

- **分支**：`feat/qmt-reconcile-real-pilot-100`（基于 `7e39d80c`）
- **交付范围**：真实 SMB 只读 QMT 源 100 股 Pilot 执行（`qmt_fetch` -> 校准后的 `reconcile_sources` -> `qmt_pilot --target 100 --floors SH:30,SZ:40,BJ:8 --source ...` -> `publish_export` -> 独立 tarball + 三市场 SQLite 抽检）；**暂不**执行 NAS `publish_import` 上线。

---

## 1. 真实源环境与 Staging 采样

- **真实 SMB 只读挂载**：`//agate@192.168.5.151/QMT_Export` 只读挂载于 `/Users/maziming/qmt_mnt`（`smbfs, read-only`），目录 `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj/` 含 `1分钟K线_前复权/`、`日K线_前复权/`、`export_log.csv`（11,216 行：11,214 `ok`、2 `empty`；1m 5,608、1d 5,608；SZSE 5,868、SSE 4,700、BSE 648）、`stock_universe_with_name.csv`。
- **Prefiltered 运行宇宙**：`SH=2,202`、`SZ=2,740`、`BJ=197`。
- **`qmt_fetch` 阶段采样**（`--seed pilot-real-20261205 --quota SH=60,SZ=80,BJ=40 --max-bytes 4294967296 --confirm-no-export-window`）：
  - `status=completed`，`source_verified=1`，`committed=180`，`failed=0`（落盘 `/Users/maziming/qmt_pilot_real_20261205/staging`）。

---

## 2. 校准前实测失败诊断与 Option A + A2 校准

### 2.1 校准前 `qmt_pilot` 实测结果
- 执行 `qmt_pilot.py`（未校准 `reconcile_sources`：`volume` 精确整数相等、`amount rel_tol=1e-6`、首根 `09:30` `volume==0` 不切片）结果：
  - `verdict=FAIL_FLOOR_UNREACHABLE`，`ship_eligible=False`，`exit_code=1`（`市场 SH 仅达 20/30，候选池已耗尽`）。
  - 对 180 只 staging 股票逐股跑 `build_stock_import` / `reconcile_sources` 诊断：
    - `SH`：20 / 60 通过（33.3%）
    - `SZ`：25 / 80 通过（31.3%）
    - `BJ`：0 / 40 通过（0.0%）

### 2.2 根因分解与最小精准校准（Option A + A2）
实测识别出三类真实导出特征：
1. **首分钟 `09:30` `volume==0` 昨收平填**：QMT 对缺失开盘集合竞价的 `09:30` bar 以昨收价平填，导致 36/40 BJ 股（522 股日，最大相对偏差 `2.07%`）与 15/60 SH 股 `open/low/high` 失配；若整日删除所有 `volume==0` bar 会误伤 `200026.SZ` 等 16 个尾盘 `15:00` `volume==0` 承载收盘价的交易日；仅从首个 `volume > 0` bar 起切片可保留尾盘收盘 bar 并使 SH OHLC 失配 `15 -> 0`、BJ `522 -> 5`。
2. **北交所整元 `amount` 截断及 `2025-07..09` 微小手数差**：8,380/9,624 BJ 股日在 `vol_1m == vol_d` 下 `amount` 仍超 `rel_tol=1e-6`（最大相对差 `3.04e-4`）；`2025-07..09` 期间 2,123/9,624 BJ 股日存在小手数差（最大 264 手 / `1.11%`，`2025-09-30` 后为 `0`）。
3. **`2025-08-21` 单日量额异常**：30/60 SH 与 45/80 SZ 仅因 `2025-08-21` 单日 1m 量/额汇总高于日线约 `0.5%–3.8%` 被拒（OHLC 一致）。

按 **Option A + A2** 在 [`backend/qmt_resample.py`](file:///Users/maziming/orca/workspaces/Prj_Kline trainer/轨道C/backend/qmt_resample.py) 仅校准 `reconcile_sources`（完全不改动 `resample_intraday` 首桶合约）：
- 日内按 `datetime` 升序排序后调用 `_slice_from_first_trade`（从首个 `volume > 0` 起切片聚合 OHLC；全零成交日保留不变），价格维持严格 `price_rtol=1e-6`。
- `volume`/`amount` 保留全天汇总求和，增加零与非零定性一致门控（`(vol_1m == 0) == (vol_d == 0)` 及 `(amt_1m == 0.0) == (amt_d == 0.0)`），校准容差为 `volume_rtol=0.01, volume_atol=10`、`amount_rtol=0.01, amount_atol=500.0`。
- 新增 `_validate_reconcile_tolerances` 对全部五项容差参数做有限、非布尔、非负 `ValueError` 校验。

---

## 3. 校准后 100 股洁净 Pilot 执行与三方核验结果

在重置隔离 Pilot PostgreSQL 15.12（`kline-trainer-pilot-pilot-db-1`, `127.0.0.1:5434`）与输出目录后单次干净运行：

```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" backend/qmt_pilot.py \
  --staging-dir /Users/maziming/qmt_pilot_real_20261205/staging \
  --out-dir /Users/maziming/qmt_pilot_real_20261205/pilot_out \
  --pilot-dsn postgresql://kline_pilot_app:pilot_local_app@127.0.0.1:5434/kline_pilot \
  --source /Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj \
  --target 100 --floors SH:30,SZ:40,BJ:8 \
  --seed pilot-real-20261205 --run-id pilot-real-20261205
```

- **终端退出与裁决**：`verdict=SUCCESS ship_eligible=True exit_code=0`
- **`pilot_report.json` 核心字段**：
  - `contract_version`: `"1.17"`
  - `run_id`: `"pilot-real-20261205"`
  - `started_at`: `"2026-12-05T01:11:56Z"`，`finished_at`: `"2026-12-05T01:26:58Z"`
  - `threshold_override`: `false`
  - `source_verification`: `"full"`（三方核验完整通过）
  - `counts`: `total=100`, `reused=0`, `generated=100`, `skipped=19`
  - `markets`: `SH=38`（>=30）、`SZ=47`（>=40）、`BJ=15`（>=8）
- **淘汰明细（`skipped=19`）**：全部为 `import_rejected: ohlcv_mismatch`（SH 7 只：`601965.SH, 600560.SH, 688277.SH, 600497.SH, 600977.SH, 603151.SH, 600556.SH`；SZ 10 只：`002347.SZ, 000917.SZ, 300610.SZ, 300869.SZ, 300240.SZ, 200429.SZ, 002342.SZ, 002442.SZ, 003039.SZ, 300907.SZ`；BJ 2 只：`920508.BJ, 920260.BJ`），证明 fail-closed 门控对超容差异常股票仍有效拦截。
- **落盘校验标记（`.pilot_commit.json`）**：`report_sha256` 与 `pilot_report.json` 实际 SHA-256 完全一致（`ee3ab2d043df517079894c8225066d7bec5f4a7487d199c5d98af1461f1b14cc`）。
- **Pilot PostgreSQL 状态**（查验后已停止容器并保留卷）：`training_sets = 100` 行，`stock_coverage = 100` 行（`sum(dense_day_count) = 24055`）。

---

## 4. 本地 Publish Bundle 导出与三市场 SQLite 抽检

- **导出产物**：`/Users/maziming/qmt_pilot_real_20261205/publish_bundle_pilot100.tar.gz`（`bundle_id=bundle-pilot-real-20261205`，`137,456,426` bytes）。
- **独立 Tarball 与清单全量核验**：
  - 总成员数 `101`（100 个 `.zip` + 末尾 `publish_manifest.json`）。
  - Manifest 头：`format_version=1`、`contract_version="1.17"`、`schema_version=2`、`created_at="2026-12-05T01:27:40Z"`、`len(items)=100`。
  - 逐一重算全部 `100` 个 ZIP 的 `bytes`、`sha256`、`content_hash`（CRC32），`100 / 100` 匹配。
- **三市场代表 ZIP 内置 SQLite 抽检**（`PRAGMA user_version = 2`、`bad_ohlc = 0`、`non_finite = 0`）：
  - **SH (`600000.SH_1762099200.zip`)**：`meta=('600000.SH', '600000.SH', 1762099200, 1782835199)`；周期行数 `{3m: 12870, 15m: 2694, 60m: 786, daily: 309, weekly: 153, monthly: 319}`。
  - **SZ (`000006.SZ_1753977600.zip`)**：`meta=('000006.SZ', '000006.SZ', 1753977600, 1774972799)`；周期行数 `{3m: 12870, 15m: 2694, 60m: 712, daily: 309, weekly: 152, monthly: 403}`。
  - **BJ (`920075.BJ_1756656000.zip`)**：`meta=('920075.BJ', '920075.BJ', 1756656000, 1777996799)`；周期行数 `{3m: 12870, 15m: 2694, 60m: 786, daily: 309, weekly: 154, monthly: 41}`。

---

## 5. 代码测试、质量门与独立审阅记录

- **单元测试（`backend/tests/test_qmt_resample.py`, `test_qmt_ingest.py`）**：
  - **TDD RED（修改 `backend/qmt_resample.py` 前全量单测基线，`test_qmt_resample.py` 共 68 项 = 33 非参数化 + 35 参数化）**：`35 failed, 33 passed in 0.48s`：
    - `35 failed` = **3 个非参数化新测**（`test_reconcile_passes_leading_zero_vol_flat_fill_bars`、`test_reconcile_leading_zero_vol_sorts_by_datetime_before_slicing`、`test_reconcile_calibrated_volume_and_amount_tolerance_boundaries`）+ **32 个无效容差参数化子项**（`bool`/`nan`/`inf` 覆盖全 5 参 + 负值覆盖新增 4 项 volume/amount 参数）；
    - `33 passed` = `30` 个既有测试与回归守卫测试 + `3` 个负 `price_rtol` 参数化子项（`-1`、`-1e-6`、`-inf`，在修复前已由 `math.isclose(..., rel_tol=...)` 原生抛出 `ValueError`）。
  - **TDD GREEN**：`pytest backend/tests/test_qmt_resample.py backend/tests/test_qmt_ingest.py -q` -> `92 passed in 13.98s`。
- **后端全量测试、增量质量门与规范一致性检查**：
  - `pytest backend/tests/ -q` -> `1019 passed, 29 skipped`（跳过的 29 项为未开启真实 PG/Docker fixture 的既有条件跳过用例）。
  - `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" bash scripts/quality-check.sh --python --incremental --base 7e39d80c`（分支基准 commit `7e39d80c`；远端 `origin/main` 其间推进至 `498d1bea`）-> exit `0`（`blocking=0 advisory=22 pre_existing=35 fp_filtered=0`）。
  - `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" tools/check_spec_consistency.py` -> exit `0`。
- **独立审阅（`review-routing` §5）**：
  - **L2 Plan Review (`opencode-go/glm-5.3`, effort `high`, read-only)**：Round 1 `CHANGES_REQUIRED`（4 项修正）-> Round 2 `PASS`。
  - **L2 Pre-PR Review (`opencode-go/glm-5.3`, effort `high`, read-only)**：Round 1 `CHANGES_REQUIRED`（commit `2ef5ade0`；要求明确 RED 35/33 细目与 `--base 7e39d80c` 记录）；本文档与计划文档修订后将执行 Round 2 复核。

---

## 6. 遗留项与明确非声明（Non-Claims）

1. **既有 `+inf` 价格上游依赖未改（residual）**：`reconcile_sources` 对价格沿用 `math.isclose`（两端同时为 `+inf` 的退化输入仍依赖上游 `clean` / `_assert_values_ok` 预处理过滤，本次校准未新增逐 bar 无限值过滤，语义保持一致）。
2. **NAS `publish_import` 暂未执行**：按用户明确决策，本次仅在本地生成并校验 `publish_bundle_pilot100.tar.gz`，未将这 100 组导入生产 NAS（`192.168.5.229`），也未执行这 100 组在 NAS -> iOS App 端的在线分发验证。
3. **`PR11-R1` 严格保持 `OPEN`**：Release 构建 `backendBaseURL` 仍为 placeholder `http://kline-trainer.local`（仅 `#if DEBUG` 下支持 debug-only 配置），本次不构成 `PR11-R1` 关闭证据。
