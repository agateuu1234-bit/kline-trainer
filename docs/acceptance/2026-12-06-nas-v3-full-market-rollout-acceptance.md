# 飞牛 NAS 全市场 v3 训练包批量生产、原子灌库与终态验收报告（`CONTRACT_VERSION = "1.19"` / `4,219` 股）

> **验收日期**：2026-12-06 ~ 2026-12-07（UTC+8；批处理执行窗口 `2026-12-06T11:20:48Z` – `2026-12-06T17:48:51Z`）  
> **PR 分支基线**：`ops/nas-v3-full-market-batch-rollout`（切自 `origin/main @ 889dafbf`，零 `backend/**` 与 `ios/**` 生产代码改动）  
> **判据与前置规范**：[`docs/acceptance/2026-12-06-nas-v3-100-device-acceptance.md`](2026-12-06-nas-v3-100-device-acceptance.md)、[`docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`](2026-12-05-trainingset-v3-100-pilot-acceptance.md)、[`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md)（P6b 等硬门）

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 可宣称结论

- **全市场 `5,608` 股 QMT 原始数据已完成全量初筛排查，通过全部门禁的 `4,119` 股新增 v3 产物已分 `17` 批原子灌库，原 `100` 股基线完整保留**：
  - 原始 QMT 只读 SMB 源（`/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj`，挂载自 `//agate@192.168.5.151/QMT_Export`）共 **`5,608`** 支股票（`export_log.csv` 共 `11,216` 行、`2,399,554` bytes，SHA-256 `edae58afb83c7d366de5fdd24153b22857a4ddc20ff0ab015a0a066ad523ba96`）。
  - 经生产 [`backend/qmt_pool.py`](../../backend/qmt_pool.py) `prefilter` 对 `5,608` 股全量初筛，通过 **`5,139`** 支（拒绝 `469` 支），扣除 NAS 上阶段一已上线的 **`100`** 股 v3 基线（`SH=38 / SZ=47 / BJ=15`，均 100% 落于 `5,139` 内），增量候选池共 **`5,039`** 支，确定性切分 `17` 批（`b01–b17`，种子 `full-v3-20261206`）。
  - `17` 批中经本机清洗与 `P3` 全量 ZIP/SQLite 语义校验通过（`B1` 按门禁拒绝 `920` 股，`B2` 跳过 `0` 股，`csv_stage` 错误 `0` 股），最终产出的 **`4,119`** 股标准 `CONTRACT_VERSION = "1.19"` / `SCHEMA_VERSION = 3`（`1m` 原子轴 / 9 周期：`1m / 3m / 5m / 15m / 30m / 60m / daily / weekly / monthly`）训练包，按 **`17` 个独立事务发布包**经飞牛 NAS 未修改的 `origin/main @ 889dafbf` [`backend/publish_import.py`](../../backend/publish_import.py) 逐批首次即成功原子导入（`SH=1,767 / SZ=2,179 / BJ=173`，`replayed=0`，`orphans_adopted=0`）。注：每次 `publish_import.py` 以单个发布包为独立事务提交，若后续批次失败不会回滚此前已提交的批次。
- **飞牛 NAS 全市场终态盘面一致性与门禁全部通过**：
  - `public.training_sets` 总计 **`4,219`** 行（`id = 106..4324`，保留原基线 `100` + 新增 `4,119`），`non_v3 = 0`（100% `schema_version = 3`）、`bad_path = 0`、`dup_stocks = 0`；
  - 经备份与现库按原 `100` 个主键（`id = 106..205`）逐行全字段比对，阶段一保留的 `100` 股在全市场灌库前后零篡改、零覆盖（`EXACT_100_ROWS_UNCHANGED_OK`）；
  - 市场精确分布：**`SH = 1,805`**、**`SZ = 2,226`**、**`BJ = 188`**；
  - 租约状态分布：**`unsent = 4,189`**（入场基线 `70` + 新增 `4,119`）、**`reserved = 20`**（均为历史已过期租约，`reserved_unexpired = 0`）、**`sent = 10`**（历史已确认消费）；
  - 宿主机 `training-sets/` 目录：**`4,219`** 个 `.zip` 文件（不仅数量 `4,219` 相等，而且 `set(PG file_path)` 与 `set(training-sets/*.zip)` 对称差为空，`EXACT_4219_SET_MATCH_OK`）、总占用 **`20G`**、无残留 `.incoming/`；`b01–b17` 全部 `17` 批台账及终态实测宿主机目录 `inode = 55220`（`uid=1000, gid=1001`）始终未变；`/vol1` 剩余可用空间 **`3.0T`**（总 `3.7T`，使用率 `18%`）；
  - 终态 **P6b 63 项形状硬门**返回 `(0 rows)` 与 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`；
  - 终态 **三市场回环只读下载烟测**（`id=4086` `000010.SZ`、`id=4214` `600026.SH`、`id=4316` `920039.BJ`）均返回 `HTTP 200 / application/zip`，字节数、`CRC32`、`Content-MD5`、SQLite `PRAGMA user_version = 3` 与全部 9 周期行数校验吻合；全库 `4,219` 行**运行手册原版 8 列**（含 `content_hash`）快照前后 SHA-256 一致（`3f32e11254e911a89d9a1a8120fb48c80826acff981b10fc2fe3ba67e9ec9608`，**`RUNBOOK_SMOKE_8COL_INVARIANT_OK`**），且含 `schema_version` 的**v3 适配 8 列**快照前后 SHA-256 亦一致（`8df015e32c2999831ffd160cba8a13e76d6155625d47caefb1bdfa723af36186`）。
- **服务与暴露安全收敛确认**：
  - 仅 `kline-trainer-api-1`（仅绑定 `127.0.0.1:8010->8000/tcp`，`/data/training-sets:ro` 只读挂载实测不可写）与 `kline-trainer-db-1`（`healthy`）运行，`scheduler` 未启动；
  - `tailscale serve` 保持关闭（`No serve config`、`WATCHDOG_ABSENT`、`BOOT_GUARD_INSTALLED`）；本地 Docker Pilot DB 与 NAS `.rollout-tmp/` 临时中转目录已全部清理，阶段前 PG 逻辑备份及本机 3 个历史试点留档目录完好保留。

### 1.2 诚实披露与不宣称边界

- **淘汰与拒绝标的完整披露（零静默跳过）**：
  - 全市场原始 `5,608` 股中，`prefilter` 拒绝 `469` 股（`rejected_daily_span = 468`、`rejected_status = 1`、`rejected_incomplete = 0`、`rejected_1m_span = 0`）；
  - `17` 批共 `5,039` 候选股中，`csv_stage` 阶段错误 `0` 股（`staged = 5,039`），`B1` 数据一致性导入门禁共拒绝 **`920`** 股（其中 **`ohlcv_mismatch = 918`**、**`daily_clean_dropped_rows = 2`**，分别见 `b02` 与 `b14` 各 1 例），`B2` 跳过 `0` 股；增量候选通过率为 `4,119 / 5,039 = 81.74%`。上述拒绝均由生产既定数据质量门禁触发并完整记录于每批摘要台账。
- **选项 A 外置调度与未走 Pilot CLI 门禁的如实区分（产物有效 vs. 源审计链路）**：
  - 因 [`backend/qmt_pilot_report.py`](../../backend/qmt_pilot_report.py) 硬编码了 `DEFAULT_TARGET = 100` 与 `DEFAULT_FLOORS`（例如 `BJ >= 8`；且覆盖阈值会触发 `threshold_override = True` 并阻断 [`backend/publish_export.py`](../../backend/publish_export.py)），本轮经所有者批准采用仓库外独立编排脚本（`/Users/maziming/qmt_full_rollout/rollout_runner.py` 与 `pipeline_runner.py`），直接调用仓库内**零修改**的 `origin/main @ 889dafbf` 生产函数（`import_qmt_stock`、`generate_one_training_set`、`validate_training_set_zip`、`build_manifest`、`parse_manifest_dict`、`_export_to_targz`）与 NAS 侧零修改的 [`backend/publish_import.py`](../../backend/publish_import.py)。
  - **未执行的试点/导出 CLI 外壳门禁**：本轮未通过 `qmt_pilot.py`、`qmt_pilot_report.py`（100 股/分市场下限及 `ship_eligible=True`）、`qmt_pilot_audit.py`（`.pilot_commit.json` 密封与 `source_verification="full"` 审计报告流）及 `publish_export.py` CLI 入口执行。
  - **实际执行的等价/替代核验**：① 每批启动与结束前对源端 `export_log.csv` 执行字节数与 SHA-256 漂移校验，且 `b02–b17` 每批对拷贝至本地的完整 `export_log.csv` 运行 1 次全量 `parse_export_log`；② 每批全量候选股的源 CSV（`1m` + `daily`）均通过 `_copy_and_verify_file(src, dst)` 校验：顺序读取 `src` 写出 `dst` 时流式计算 `src` 字节数与 SHA-256，`fsync` 后重读本地 `dst` 重算字节数与 SHA-256 并比对一致（证明副本完整无损，因 `export_log.csv` 本身不含文件哈希故未与外部摘要比对）；③ `b02–b17` 基于已校验 `export_log.csv` 用与 `qmt_ingest` 一致的股票列识别与代码归一化规则按股写入 `[header] + 2 行` 切片供 `import_qmt_stock` 读取，并在每批首股（`staged_ok[0]`）执行 `parse_export_log` 运行时等价断言（同批其余股依赖同一确定性切片逻辑）；④ 全部 `4,119/4,119` 产出均通过 `P3` `validate_training_set_zip` 全量 ZIP/SQLite/9 周期语义复验，且打包阶段均经 `build_manifest`、`parse_manifest_dict` 与 `MAX_BUNDLE_TOTAL_BYTES = 2 GiB` payload 硬上限守卫；⑤ 自 `b02` 起采用 Mac 本地生产 `b(k+1)` 与 NAS 导入核验 `b(k)` 流水线并行（严格单并发 NAS 导入、前一批全部门禁通过后才上传下一批）、本地 B1/P3 8 并发及 4 线程 SMB 拷贝（作为对照，`b01` 串行耗时为本机 `19m02s` + `scp` `11s` + NAS `6m54s` = **`26m07s`**，不含传输约 `25m56s`）。上述检查证明了全量产出满足 v3 契约及 `export_log` 一致性，但不宣称触发了 `qmt_pilot_audit` 的独立 `.pilot_commit.json` 源审计流程。
- **基线 100 股保存与 8 列烟测口径说明**：
  - 全市场启动前只读复核发现，阶段一基线 100 股当前状态为 `sent = 10`（含阶段一 G2 的 5 条及随后确认的 5 条）、`reserved = 20`（全部已过期，`reserved_unexpired = 0`）、`unsent = 70`。本轮启动前先对 NAS 运行了 `expose.sh close`（确认 `No serve config`、`WATCHDOG_ABSENT`、`BOOT_GUARD_INSTALLED`）并保存逻辑备份 `pg_backup_before_full_rollout_20261206_191745.sql`（`25K`）。
  - 批间（`b01–b17`）与终态首次回环烟测使用的是**v3 适配 8 列快照**（将运行手册 8 列中的 `content_hash` 替换为 `schema_version`，用以监测 `b01–b17` 是否混入非 v3 行；该快照只证明烟测窗口内这 8 列稳定，本身不直接证明全表 `content_hash` 与基线 100 行整行不变）。为此已在全市场入库收口后补充了**两项终态实测证据**：① 基于 `pg_backup_before_full_rollout_20261206_191745.sql` 按原 `100` 个主键（`id = 106..205`）与现库 `public.training_sets` 逐行比对全部业务与租约字段，100/100 完全一致（`EXACT_100_ROWS_UNCHANGED_OK`）；② 按运行手册原版 8 列（`id, stock_code, status, content_hash, lease_id, reserved_at, lease_expires_at, file_path`）重跑三市场终态回环只读下载烟测，全库 4,219 行前后 SHA-256 严格一致（`3f32e11254e911a89d9a1a8120fb48c80826acff981b10fc2fe3ba67e9ec9608`，`RUNBOOK_SMOKE_8COL_INVARIANT_OK`）。
- **既有未变更范围声明**：
  - ❌ **`PR11-R1` 仍为 `OPEN`**：`store-ready` 保持 `NO`。
  - ❌ **Wave 3 `formal-closure` 状态未变**；C1.5 UI 仍保持 5 组预设（未暴露 `1m / 5m / 30m` UI 选配）。
  - ❌ **公网与真机复测边界**：本轮仅执行服务端回环只读下载烟测，未开放 `tailscale serve` 公网端点，亦未重复执行 iPhone 真机全量下载测试。

---

## 二、前置盘点、基线加固与分批规划

| 维度 | 实测基线与校验结果 |
|---|---|
| **QMT 原始数据源** | `/Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj`（`smbfs, read-only`），共 `26.452 GiB`（`1m` CSV `5,607` 个 / `24.891 GiB`，`daily` CSV `5,607` 个 / `1.561 GiB`），`export_log.csv` `11,216` 行（`5,608` 股：`SH=2,350 / SZ=2,934 / BJ=324`） |
| **`prefilter` 盘点与去重** | `passed = 5,139`（`SH=2,202 / SZ=2,740 / BJ=197`），`rejected = 469`（`rejected_daily_span = 468, rejected_status = 1`）；NAS 现有 `100` 股全部落于 `passed` 内，待增补候选 **`5,039`** 股（`SH=2,164 / SZ=2,693 / BJ=182`） |
| **分批切分策略** | `17` 批（`b01–b05` 每批 `298` 股、`b06–b07` 每批 `297` 股、`b08–b12` 每批 `296` 股、`b13–b17` 每批 `295` 股），跨三市场均衡交错；单 Bundle Manifest Payload 硬上限 `MAX_BUNDLE_TOTAL_BYTES = 2 GiB`（安全自动分包线 `1.85 GiB`；实测全部 `17` 批 `payload_bytes` 为 `1,153,919,186–1,270,902,855` bytes = `1.075–1.184 GiB`、合计 `20,682,827,242` bytes，压缩传输包 `.tar.gz` 为 `1,143,349,885–1,259,264,721` bytes = `1.065–1.173 GiB`，均远低于上限，无需二次拆分） |
| **NAS 前置加固与工具基线** | 关闭本地 `tailscale serve`（`CLOSE_OK`）；`pg_dump` 基线备份至 `backups/pg_backup_before_full_rollout_20261206_191745.sql`（`25K`，100 条基线记录）；由 `git archive` 提取 `origin/main @ 889dafbf` `backend/`（`backend-889dafbf.tar.gz` SHA-256 `776a3bb77a3b61a3a75a541ca053100f1c8502447f70b362cbac8ceb486a5cb1`）至 NAS `.rollout-tmp/backend/`，并通过清华镜像安装 `pandas==2.2.3` 至 `.rollout-tmp/pydeps/`（未修改生产镜像） |

---

## 三、`b01–b17` 全量分批生产、导入与核验台账

> 注：全部 `17` 批均实现 `stage_error = 0`、`skipped_b2 = 0`、`replayed = 0`、`orphans_adopted = 0`。台账记录每批导入后均独立验证 `P6b 63 项`、宿主机 `inode = 55220`、`zip_count == post_count` 及三市场回环只读下载烟测（批间 8 列快照监测含 `schema_version` 的适配 8 列；全量收口后另补齐运行手册原版含 `content_hash` 8 列快照与 `PG file_path` / 磁盘 `*.zip` 文件名集合全量比对）。

### 3.1 逐批明细（`b01–b17`）

| 批次 | 候选数 | 入库数（通过率） | B1 拒绝明细 | 三市场增量 | Bundle ID | `tar.gz` 字节数（GiB） | `tar.gz` SHA-256（前 12 位） | 本机耗时 | NAS 耗时 | NAS 累计行数 |
|---|---:|---:|---|---|---|---|---|---:|---:|---|
| `b01` | 298 | 248 (83.2%) | 50 (`ohlcv_mismatch`:50) | SH=111/SZ=127/BJ=10 | `bundle-full-v3-20261206-b01` | 1,229,526,656 (1.145) | `7001b0c96098…` | 1142.0s | 414s(串行) | 100 → **348** |
| `b02` | 298 | 250 (83.9%) | 48 (`ohlcv_mismatch`:47, `daily_clean_dropped_rows`:1) | SH=111/SZ=129/BJ=10 | `bundle-full-v3-20261206-b02` | 1,233,696,927 (1.149) | `b8a41b02dbc9…` | 846.5s | 450.7s | 348 → **598** |
| `b03` | 298 | 250 (83.9%) | 48 (`ohlcv_mismatch`:48) | SH=108/SZ=131/BJ=11 | `bundle-full-v3-20261206-b03` | 1,259,264,721 (1.173) | `06bb776b6d1d…` | 845.0s | 445.6s | 598 → **848** |
| `b04` | 298 | 246 (82.6%) | 52 (`ohlcv_mismatch`:52) | SH=102/SZ=135/BJ=9 | `bundle-full-v3-20261206-b04` | 1,221,523,181 (1.138) | `45c9132f7870…` | 851.5s | 429.5s | 848 → **1,094** |
| `b05` | 298 | 243 (81.5%) | 55 (`ohlcv_mismatch`:55) | SH=105/SZ=127/BJ=11 | `bundle-full-v3-20261206-b05` | 1,211,484,806 (1.128) | `396fcbaa749b…` | 970.5s | 433.6s | 1,094 → **1,337** |
| `b06` | 297 | 241 (81.1%) | 56 (`ohlcv_mismatch`:56) | SH=102/SZ=129/BJ=10 | `bundle-full-v3-20261206-b06` | 1,211,153,695 (1.128) | `4bb58198da1c…` | 910.5s | 419.0s | 1,337 → **1,578** |
| `b07` | 297 | 232 (78.1%) | 65 (`ohlcv_mismatch`:65) | SH=99/SZ=123/BJ=10 | `bundle-full-v3-20261206-b07` | 1,155,612,654 (1.076) | `91c3bc707047…` | 801.1s | 409.7s | 1,578 → **1,810** |
| `b08` | 296 | 242 (81.8%) | 54 (`ohlcv_mismatch`:54) | SH=101/SZ=130/BJ=11 | `bundle-full-v3-20261206-b08` | 1,203,116,408 (1.120) | `db41099c4f68…` | 789.8s | 421.1s | 1,810 → **2,052** |
| `b09` | 296 | 242 (81.8%) | 54 (`ohlcv_mismatch`:54) | SH=103/SZ=128/BJ=11 | `bundle-full-v3-20261206-b09` | 1,204,781,261 (1.122) | `c6f8dd43ccc1…` | 984.6s | 423.6s | 2,052 → **2,294** |
| `b10` | 296 | 238 (80.4%) | 58 (`ohlcv_mismatch`:58) | SH=100/SZ=127/BJ=11 | `bundle-full-v3-20261206-b10` | 1,175,401,746 (1.095) | `4c0dadcfd190…` | 924.2s | 426.8s | 2,294 → **2,532** |
| `b11` | 296 | 248 (83.8%) | 48 (`ohlcv_mismatch`:48) | SH=109/SZ=128/BJ=11 | `bundle-full-v3-20261206-b11` | 1,222,149,707 (1.138) | `b95313a3bdbf…` | 903.6s | 428.2s | 2,532 → **2,780** |
| `b12` | 296 | 230 (77.7%) | 66 (`ohlcv_mismatch`:66) | SH=102/SZ=117/BJ=11 | `bundle-full-v3-20261206-b12` | 1,143,349,885 (1.065) | `bad4f6dd172f…` | 836.1s | 411.1s | 2,780 → **3,010** |
| `b13` | 295 | 248 (84.1%) | 47 (`ohlcv_mismatch`:47) | SH=107/SZ=131/BJ=10 | `bundle-full-v3-20261206-b13` | 1,230,734,703 (1.146) | `5a2a053e64cb…` | 892.2s | 436.6s | 3,010 → **3,258** |
| `b14` | 295 | 238 (80.7%) | 57 (`ohlcv_mismatch`:56, `daily_clean_dropped_rows`:1) | SH=102/SZ=127/BJ=9 | `bundle-full-v3-20261206-b14` | 1,189,950,623 (1.108) | `a7b220ad250e…` | 776.5s | 427.5s | 3,258 → **3,496** |
| `b15` | 295 | 238 (80.7%) | 57 (`ohlcv_mismatch`:57) | SH=101/SZ=128/BJ=9 | `bundle-full-v3-20261206-b15` | 1,187,316,356 (1.106) | `fbb07b244ed5…` | 773.6s | 418.3s | 3,496 → **3,734** |
| `b16` | 295 | 246 (83.4%) | 49 (`ohlcv_mismatch`:49) | SH=102/SZ=134/BJ=10 | `bundle-full-v3-20261206-b16` | 1,218,213,385 (1.135) | `f17efb8255b7…` | 795.7s | 430.0s | 3,734 → **3,980** |
| `b17` | 295 | 239 (81.0%) | 56 (`ohlcv_mismatch`:56) | SH=102/SZ=128/BJ=9 | `bundle-full-v3-20261206-b17` | 1,193,325,958 (1.111) | `0010d4a91471…` | 773.6s | 415.9s | 3,980 → **4,219** |
| **合计** | **5,039** | **4,119 (81.74%)** | **920** (`ohlcv_mismatch`:918, `daily_clean_dropped_rows`:2) | **SH=1,767 / SZ=2,179 / BJ=173** | **17 个标准发布包** | **20,490,602,672 (19.083 GiB)** | 双端 SHA-256 17/17 吻合 | — | — | **终态 4,219** |

<details>
<summary>全部 17 批发布包完整 64 位 SHA-256 摘要</summary>

- `b01`: `7001b0c96098560d6e58ac449e8483ce339b682647bf4edb434295b4aede51db`
- `b02`: `b8a41b02dbc9991776f80c7dc99fabffcf4eb399dc31b4957b4850dcdc474ed2`
- `b03`: `06bb776b6d1d40601d83b430abf6d6ff6212d5a18d317b24886cc397ba1c14ca`
- `b04`: `45c9132f7870c37a1534bf331503cd70616b9d0fffb8160019af9b3c5148454d`
- `b05`: `396fcbaa749b30b856bfafc92ee628700b0b8b76aa421e45e402b23d5c391e89`
- `b06`: `4bb58198da1ce778f9ce4fdc92e4aefb00740d497e5336b3ace68950508d1950`
- `b07`: `91c3bc707047395efe373a4b473b9afac11810dfc771c7de753db52be9466377`
- `b08`: `db41099c4f686525c3edc0185cdb2033938b34eff9f9d6f9614a0d58f09273c9`
- `b09`: `c6f8dd43ccc1c67cbd3c4514b428049241ffb6912905c007525477401921f500`
- `b10`: `4c0dadcfd19002ca5e59afa83946c9c4e7f332558627642cb4fe0d3a1bf8ec6e`
- `b11`: `b95313a3bdbf98727ebc1c7a15ed8ea824f669250ed0ca0481ac152e7d705f89`
- `b12`: `bad4f6dd172f42c3cb6930445cf4e5905bb436b83bb63f65f4712dce89ef3e58`
- `b13`: `5a2a053e64cb4eb1c88fd08cc5c7eea23627f509b56d63ec5ec6143fa37288bc`
- `b14`: `a7b220ad250e787032d14b89dd12af994685bfeaf15683da18cb6db1dee64a6f`
- `b15`: `fbb07b244ed5d01cb1717dc8e81751d16dc7a60cef4254748b1a997c382989b4`
- `b16`: `f17efb8255b77335291b1a64de9a88da95da24f145b0d87ed85694818e1cab50`
- `b17`: `0010d4a914710bfae19f345c09143463242fb12485f80a41605e32323e94d762`

</details>

### 3.2 分轮流水线实测耗时

- `b01`（串行金丝雀验证）：本机 `1141.97s`（`19m02s`）+ `scp` `11s` + NAS 导入 `414s`（`6m54s`）= **`26m07s`**（不含传输约 `25m56s`）；
- `b02–b05`（4 批流水线）：总墙钟 **`1h05m49s`**（`13:28:47Z` – `14:34:36Z`）；
- `b06–b09`（4 批流水线）：总墙钟 **`1h05m11s`**（`14:35:54Z` – `15:41:05Z`）；
- `b10–b13`（4 批流水线）：起止窗口 **`1h06m34s`**（`15:42:01Z` – `16:48:35Z`，子进程任务统计四舍五入为 `1h6m35s`）；
- `b14–b17`（4 批流水线）：起止窗口 **`58m57s`**（`16:49:54Z` – `17:48:51Z`）；
- `b02–b17` 16 批合计：各轮有效执行窗口之和为 **`4h16m31s`**（不含 4 轮之间的本机磁盘与台账巡检间隔 `3m33s`），自 `b02` 启动至 `b17` 验收清理完毕总墙钟跨度为 **`4h20m04s`**（`13:28:47Z` – `17:48:51Z`，较全串行估算 ~7 小时压缩约 38%）。

---

## 四、全市场终态验收与系统卫生核验

### 4.1 临时资源清理

- **NAS 端**：删除 `/vol1/1000/agate1234/kline-trainer/.rollout-tmp/` 并确认不存在（`TMP_CLEANED_OK`）；基线备份 `/vol1/1000/agate1234/kline-trainer/backups/pg_backup_before_full_rollout_20261206_191745.sql`（`25K`）完整保留。
- **Mac 本机端**：`docker compose -f backend/docker-compose.pilot.yml down` 已停止并移除 `kline-trainer-pilot-pilot-db-1` 及临时网络；`/Users/maziming/qmt_full_rollout/work/` 已全量清空（`work_dirs: []`，可用空间恢复至 `57.16 GiB`）；3 个历史留档目录 `/Users/maziming/qmt_pilot_real_20261205`、`qmt_pilot_v3_20261205`、`qmt_pilot_v3_20261206_c119` 均原样保留未动。

### 4.2 数据库、目录与 P6b 终态门禁

- **PostgreSQL `public.training_sets`**：
  - `{"total": 4219, "non_v3": 0, "bad_path": 0, "dup_stocks": 0, "unsent": 4189, "reserved": 20, "reserved_unexpired": 0, "sent": 10, "SH": 1805, "SZ": 2226, "BJ": 188, "min_id": 106, "max_id": 4324}`
  - **基线 100 股逐行核验**：对比全市场前逻辑备份 `pg_backup_before_full_rollout_20261206_191745.sql` 与现库 `id <= 205`（`id=106..205` 共 `100` 行）全部字段（`stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash, status, lease_id, reserved_at, lease_expires_at`），**`EXACT_100_ROWS_UNCHANGED_OK`**。
- **宿主机 `training-sets/` 与磁盘**：
  - `stat -c '%i %u %g'` = **`55220 1000 1001`**（全 `17` 批台账一致为 `55220`）
  - `.zip` 数量 = **`4,219`**，且 `set(PG file_path) ^ set(training-sets/*.zip) == ∅`（**`EXACT_4219_SET_MATCH_OK`**），目录大小 **`20G`**，`NO_INCOMING_OK`
  - `/vol1`：`3.7T` 总量 / `669G` 已用 / **`3.0T` 可用**（`18%`）
- **P6b 63 项形状门禁**：输出 `(0 rows)` 与 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`

### 4.3 终态三市场回环只读下载烟测（`SMOKE_8COL_INVARIANT_OK`）

通过 `http://127.0.0.1:8010/training-set/{id}/download` 抽取三市场终态代表行进行只读下载与 SQLite 解包核验：

| `id` | `stock_code` | `file_path` | HTTP 与类型 | 实测字节数 | `CRC32`（库内比对） | `Content-MD5` | SQLite `user_version` / 周期数 / `1m` 与 `daily` 行数 |
|---:|---|---|---|---:|---|---|---|
| `4086` | `000010.SZ` | `000010.SZ_1759939200.zip` | `200` / `application/zip` | `4,464,075` | `77c6b10f`（吻合） | `iUZen6u6CN6/XYZTdneZgg==`（吻合） | `3` / `9` 周期 / `1m=37,110`, `daily=304` |
| `4214` | `600026.SH` | `600026.SH_1756656000.zip` | `200` / `application/zip` | `5,178,935` | `cbb41bbc`（吻合） | `8D4ZrFJzoyBwFRwug/pHzA==`（吻合） | `3` / `9` 周期 / `1m=38,310`, `daily=309` |
| `4316` | `920039.BJ` | `920039.BJ_1756656000.zip` | `200` / `application/zip` | `4,990,934` | `044d26a6`（吻合） | `xldPYG0JVFvefmQBfq8O+Q==`（吻合） | `3` / `9` 周期 / `1m=38,310`, `daily=309` |

- **运行手册原版 8 列全库快照不变量**：全库 `4,219` 行（`id, stock_code, status, content_hash, lease_id, reserved_at, lease_expires_at, file_path`）烟测前后 SHA-256 完全一致：**`3f32e11254e911a89d9a1a8120fb48c80826acff981b10fc2fe3ba67e9ec9608`**（**`RUNBOOK_SMOKE_8COL_INVARIANT_OK`**）。
- **v3 适配 8 列全库快照不变量**：全库 `4,219` 行（将 `content_hash` 替换为 `schema_version`）烟测前后 SHA-256 完全一致：**`8df015e32c2999831ffd160cba8a13e76d6155625d47caefb1bdfa723af36186`**（**`SMOKE_8COL_INVARIANT_OK`**）。

### 4.4 容器服务与网络暴露卫生核验

- `docker compose ps -a`：仅 `kline-trainer-api-1`（`Up 11 hours`，`127.0.0.1:8010->8000/tcp`）与 `kline-trainer-db-1`（`healthy`，`127.0.0.1:5433->5432/tcp`）；无 `scheduler` 容器；
- `http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`；
- `kline-trainer-api-1` 内 `/data/training-sets` 列出 `4,219` 个文件，写入探测报错 `Read-only file system`；
- `2026-08-24-qmt-nas-expose.sh status` 确认 `No serve config`、`WATCHDOG_ABSENT`、`BOOT_GUARD_INSTALLED (/etc/cron.d/kline-trainer-boot-guard)`。
