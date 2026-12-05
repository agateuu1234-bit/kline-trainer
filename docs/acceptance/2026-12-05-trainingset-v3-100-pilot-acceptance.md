# TrainingSet v3（`1m` 原子轴 / 9 周期）100 股隔离试点与全量验证验收报告

> **任务**：轨道 C · C1（`feat/trainingset-v3-1m-9periods`）  
> **日期**：2026-12-05  
> **Spec 基准**：`docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md`  
> **治理契约态**：C1 过渡期——训练包格式升级至 `SCHEMA_VERSION = 3`（`PRAGMA user_version = 3`）、`MIN_PERIOD = "1m"`、9 周期；`CONTRACT_VERSION` 保持 `"1.18"` 不变，待后续 `A3 (v3-iOS)` 同步升级后统一切为 `"1.19"`。

---

## 1. 100 股隔离 Pilot 执行结论

| 指标 | 实测值 | 说明 |
| --- | --- | --- |
| `run_id` | `pilot-v3-20261205` | 隔离本地 Pilot 目录 `/Users/maziming/qmt_pilot_v3_20261205/pilot_out` |
| Pilot PG 实例 | `127.0.0.1:5434/kline_pilot` | Docker Compose `backend/docker-compose.pilot.yml`（验收完成后已 `down`） |
| `contract_version` | `"1.18"` | 双端守卫未单方面更改 |
| `source_verification` | `"full"` | 与原始 QMT Staging（`/Users/maziming/qmt_pilot_real_20261205/staging` + `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj`）全量比对 |
| `verdict` / `ship_eligible` | `SUCCESS` / `True` | `exit_code = 0`，`threshold_override = false` |
| Pilot 总耗时 | `16m32s` | `2026-12-05T14:24:39Z` → `2026-12-05T14:41:11Z` |
| 生成股数与市场分布 | `100` 只（`SH: 38`, `SZ: 47`, `BJ: 15`） | 全部高于下限 `floors: SH=30, SZ=40, BJ=8` |
| 安全拒收跳过股数 | `19` 只（`import_rejected: ohlcv_mismatch`） | SH 7 / SZ 10 / BJ 2 在导入前校验即拦截，未入库未打包 |

---

## 2. 发布导出（`publish_export.py`）与体积裕度分析

### 2.1 `.tar.gz` 发布包导出实测

```bash
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" backend/publish_export.py \
  --pilot-dir /Users/maziming/qmt_pilot_v3_20261205/pilot_out \
  --out /Users/maziming/qmt_pilot_v3_20261205/publish_bundle_pilot100_v3.tar.gz \
  --bundle-id bundle-pilot-v3-20261205
```

- **导出状态**：`exit_code = 0`，`exported bundle_id=bundle-pilot-v3-20261205 format=tar.gz items=100`
- **导出耗时**：`1m10s`（`70s`）
- **Bundle 体积**：`501,210,830` Bytes（`477.99 MiB`）
- **与 `2 GiB`（`2,147,483,648` B / `2048 MiB`）上限裕度**：占用 `23.34%`，安全裕度 **`4.28x`**

### 2.2 全量 100/100 `.zip` 语义校验与单包体积统计

使用生产校验器 `backend/training_set_validate.py::validate_training_set_zip` 对 100 只生成的 `.zip` 逐包执行 P3 全校验：
- **通过率**：`100 / 100` PASS（`failures = []`）
- **ZIP 压缩包体积（对比 `MAX_ZIP_BYTES = 64 MiB = 67,108,864 B`）**：
  - `min`: `4,090,200` B（`3.9007 MiB`）
  - `mean`: `5,054,569.0` B（`4.8204 MiB`）
  - `median`: `5,073,738.0` B（`4.8387 MiB`）
  - `p95`: `5,599,476.2` B（`5.3401 MiB`）
  - `max`: `5,988,292` B（`5.7109 MiB`）——仅占 `64 MiB` 上限的 `8.92%`，安全裕度 **`11.21x`**
- **解压后 `.db` SQLite 体积（对比 `MAX_DB_UNCOMPRESSED_BYTES = 64 MiB = 67,108,864 B`）**：
  - `min`: `9,781,248` B（`9.3281 MiB`）
  - `mean`: `10,419,650.6` B（`9.9370 MiB`）
  - `median`: `10,452,992.0` B（`9.9688 MiB`）
  - `p95`: `10,645,504.0` B（`10.1523 MiB`）
  - `max`: `10,682,368` B（`10.1875 MiB`）——仅占 `64 MiB` 上限的 `15.92%`，安全裕度 **`6.28x`**

> **结论**：虽然最小原子周期从 `3m`（80 根/日）下沉至 `1m`（240 根/日）并新增 `5m`/`30m`，单包实测最大 ZIP 仅 `5.71 MiB`、解压最大 `.db` 仅 `10.19 MiB`，现有 `64 MiB` 默认上限（`MAX_ZIP_BYTES` / `MAX_DB_UNCOMPRESSED_BYTES`）绰绰有余，无需放宽限制。

---

## 3. 100 股 9 周期行数分布与 SH/SZ/BJ 抽检明细

### 3.1 9 周期行数分布（100 只包统计）

| `period` | `min` | `mean` | `max` |
| --- | ---: | ---: | ---: |
| `1m` | 35,910 | 37,976.4 | 38,310 |
| `3m` | 12,070 | 12,758.8 | 12,870 |
| `5m` | 7,302 | 7,715.3 | 7,782 |
| `15m` | 2,534 | 2,671.8 | 2,694 |
| `30m` | 1,342 | 1,410.9 | 1,422 |
| `60m` | 712 | 766.4 | 786 |
| `daily` | 299 | 307.6 | 309 |
| `weekly` | 152 | 153.0 | 154 |
| `monthly` | 38 | 152.2 | 403 |

### 3.2 三市场 `.db` 抽检（`PRAGMA user_version = 3` 与 `global_index` 轴不变式）

| 市场 | 样本包 | `user_version` | `1m` `global_index` 范围 | `1m` 空 `global_index` | 非 `1m` 非空 `global_index` | 全 9 周期 `end_global_index` 非空 |
| --- | --- | ---: | --- | ---: | ---: | --- |
| SH | `600000.SH_1756656000.zip`（ZIP `4,914,094` B / DB `10,629,120` B） | `3` | `[0, 38309]`（共 `38,310` 行） | `0` | `0` | 全部齐备 |
| SZ | `000006.SZ_1753977600.zip`（ZIP `5,010,832` B / DB `10,584,064` B） | `3` | `[0, 38309]`（共 `38,310` 行） | `0` | `0` | 全部齐备 |
| BJ | `920075.BJ_1759939200.zip`（ZIP `5,114,788` B / DB `10,153,984` B） | `3` | `[0, 37349]`（共 `37,350` 行） | `0` | `0` | 全部齐备 |

---

## 4. 隔离边界与关键守护核验

- `git diff --name-only origin/main...HEAD -- ios/ backend/app/ backend/sql/schema.sql tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` 输出为空（零触碰 `ios/**`、`backend/app/*.py`、`backend/sql/schema.sql` 及历史 v2 夹具 `999002.SZ_1774972800.zip`）。
- `qmt_pilot_db.CONTRACT_VERSION`、`m01-schema-versioning-contract.md` 与 Swift 端保持 `"1.18"` 同步，`999003.SZ_1774972800.zip` 跨端 v3 夹具已生成并通过 `test_trainingset_contract_fixture.py`。
- 全量 100 股试点仅运行于本地隔离目录 `/Users/maziming/qmt_pilot_v3_20261205/` 与本地 Docker Pilot PostgreSQL（已 `docker compose -f backend/docker-compose.pilot.yml down` 停机），**未写入飞牛 NAS 生产库或 NAS 目录**。

---

## 5. 全链路验证矩阵

### 5.1 最终代码修订后验证（`backend/qmt_resample.py` 修复两处 `B905` `zip(..., strict=True)` 之后）

| 检查项 | 命令 | 实测结果 | 备注 |
| --- | --- | --- | --- |
| 增量质量门禁 | `PATH="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin:$PATH" ./scripts/quality-check.sh --python --shell --incremental --base 94bcc643 --enforce-mode lint` | `exit 0`：`blocking=0 advisory=44 pre_existing=613 fp_filtered=0` | `3.538s` |
| 全仓质量观测 | `PATH="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin:$PATH" ./scripts/quality-check.sh --python --shell` | `exit 0` | Python ruff production findings 由 `227` 降至 `225` |
| 重采样单测 | `pytest backend/tests/test_qmt_resample.py -q -rs` | `70 passed in 0.44s` | 覆盖 `1m`/`3m`/`5m`/`15m`/`30m`/`60m` 与边界 |
| 全量离线单测 | `pytest backend/tests -q -rs` | `1030 passed, 29 skipped in 107.80s` | 29 个 skip 均为 Linux 专属 `test_nas_expose_watchdog_flock.py`（`requires Linux util-linux flock, dash, and /proc`） |
| Plan B2 验收 | `PATH="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin:$PATH" ./scripts/acceptance/plan_b2_generate_training_sets.sh` | `exit 0`（`75 passed in 7.93s`，G1–G8 全过） | 无 DB 纯层与 DDL 验收 |
| 规格一致性 | `python3 tools/check_spec_consistency.py` | `exit 0`（`✅ 一致性检查全过`） | — |

### 5.2 重运行集成 / Pilot 验证记录（于 `qmt_resample.py` `strict=True` 仅 lint 级补充前紧邻执行）

> 注：与 `e47cd4f0` 相比，后续仅在 `backend/qmt_resample.py` 两处同长度 `DataFrame` 列 `zip()` 补齐显式 `strict=True`（语义完全等价且已通过全量 `1030 passed` 单测与 `test_qmt_resample.py`）。以下跨容器与 100 股 Pilot 验证在该版本等价状态下完整跑通：

| 检查项 | 命令 / 场景 | 实测结果 | 备注 |
| --- | --- | --- | --- |
| Docker PG + Compose E2E | `pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs` | `5 passed in 33.55s`（`0 skipped`） | 真实 PostgreSQL 15.12 + Compose |
| Plan 1f Schema 版本验收 | `scripts/acceptance/plan_1f_m0_1_schema_versioning.sh` | `exit 0`（`25 passed, 0 failed`） | 含 Swift Package `swift test`：`2296 tests in 273 suites`（事后已清理 `ios/Contracts/.build`） |
| 100 股隔离 Pilot + 导出校验 | `qmt_pilot.py` + `publish_export.py` + `validate_training_set_zip` | `verdict=SUCCESS ship_eligible=True`（100/100 PASS） | 详见第 1–3 节实测统计 |

---

## 6. Pre-PR Independent Review Record

```text
Review: Pre-PR full-branch review (94bcc643..e8c40d9d)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (read-only: read, grep, glob)
Runtime observed: omp/19.1.1, provider=opencode-go, model=glm-5.3, stopReasons=stop/toolUse (61 read/grep/glob calls, 0 stderr errors)
Reason: Full-branch schema/contract upgrade (MIN_PERIOD 3m->1m, 9 periods, user_version=3, cross-end fixture 999003.SZ, strict fail-closed validation)
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (Critical: 0, Major: 0)
```

- **Non-blocking Notes Recorded from L2 Review（均不阻塞合入）**：
  - `Minor 1`: §5.2 实机容器测试（Docker Compose E2E、`plan_1f`、100 股 Pilot）运行于 `e47cd4f0`，`e8c40d9d` 仅追加 `qmt_resample.py` 两处等价 `zip(..., strict=True)` 并在之后跑通全量 `1030 passed, 29 skipped` 与 `plan_b2`；已知低风险。
  - `Minor 2`: `qmt_ingest.py:193` `"no_intraday_after_dense_filter"` vs `"empty_period"` 拒收原因细分字符串暂无单独单测（门禁行为本身已由 E2E 覆盖）。
  - `Minor 3`: Spec §3.1 对 `publish_export.py` 的措辞提及 Pilot 库 `schema_version == 3` 核验；实际 `publish_export.py` 基于 `pilot_report.json` + 磁盘 ZIP，由逐包 `validate_training_set_zip`（库内 `PRAGMA user_version = 3`）与 `parse_manifest_dict` 强制校验。
  - `Suggestion 1–3`: `import_csv.py:370` `KNOWN_PERIODS` 可考虑由 `PERIODS` 派生、`qmt_resample.py:26-29` `if close_min == start: k = 1` 冗余分支可精简、`test_training_set_validate.py` 可补全其余 5 个单周期缺包负向单测。
