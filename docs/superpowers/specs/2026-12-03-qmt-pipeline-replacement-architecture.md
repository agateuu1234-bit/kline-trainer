# QMT 数据管道与离线→在线架构替代规格（Option A）

**日期：** 2026-12-03  
**状态：** 设计修订稿 v4（已消解 L3 Round 1–4 全部 Blocker/Concern，待 Round 5 L3 复审）  
**代码基线：** `origin/main` @ `94a36e9c`（含 PR #222 `4c-S1`、PR #224 `CONTRACT_VERSION 1.16`、PR #225 `engineering-quality` 基线、PR #226 `feat/qmt-4b-s5`）；P0 低风险解耦与 FD 清理已提交为独立 PR [#227](https://github.com/agateuu1234-bit/kline-trainer/pull/227)（`refactor/qmt-p0-cleanup` @ `a4381dbf`，等待合并）。

---

## 1. 概述与替代范围

### 1.1 现状评估与结构性问题

在 `origin/main` (`94a36e9c`) 上，`backend/qmt_*.py` 共 **18,836 行**（若计入 `import_csv.py` 872 行与 `generate_training_sets.py` 992 行，合计 20,700 行），其中：

- **核心业务算法仅 870 行（4.6%）**：`qmt_normalize.py`（88 行）、`qmt_resample.py`（184 行）、`qmt_ingest.py`（210 行）、`qmt_pool.py`（388 行）。
- **未上线 Plan 4a / 4b 基础设施占 17,966 行（95.4%）**：`qmt_fetch_run.py`（6,411 行）、`qmt_pilot_db.py`（3,503 行）、`qmt_manifest.py`（2,546 行）、`qmt_source_boundary.py`（1,524 行）、`qmt_fetch.py`（1,522 行）、`qmt_fsroot.py`（1,240 行）、`qmt_fetch_cli.py`（1,220 行）。

这批未上线基础设施将个人/单操作员离线拉取与试点导入，按“互不信任的多租户共享内核/共享数据库集群 + 同进程对象伪造防御”模型实现，引入了自定义 JSON WAL、`inflight` 三层退款恢复、`/proc/self/fdinfo` + `mount_id` 凭据对象、`.staging_owner.json` 三分支锁礼仪、以及共享库两阶段 `CREATE DATABASE` 咨询锁等大量偶然复杂度，同时在 PR #226 中新增了 `qmt_fetch -> qmt_fetch_cli -> qmt_fetch_run -> qmt_fetch` 循环依赖。

### 1.2 公开 App Store 与多云部署需求对 Option A 的影响评估

产品定位由“仅个人本地/NAS 使用”扩展为“**同时支持个人 NAS 自托管 + 公网 App Store 分发（GCP / 阿里云 / 腾讯云 / 常规 Linux VPS，可移植 Docker 部署）**”。该需求变化**强化而非推翻** Option A（先做结构性减重与边界重组，再推进试点验收与上线）：

1. **离线生产面与在线服务面自然物理分离**：不再假定离线 QMT 拉取、试点验证与线上服务共享同一台机器或同一个 PostgreSQL 实例。共享集群内防误删的生产库安全不再依赖复杂的 `qmt_pilot_db.py`（3,503 行）两阶段建库与 12 项 DSN/DNS-rebinding 校验，而由**专用 Docker PostgreSQL 容器 + 独立凭据/存储/端口 + 最小权限运行角色 + 哨兵校验**在基础设施层直接完成。
2. **信任边界更加清晰**：离线采集/重采样/训练集生成保持为**单操作员可信环境**（本地或专用机），因而彻底失去保留宿主本地提权/同 UID 挂载竞争/同进程对象伪造防御的理由；多用户并发、HTTPS、限流、认证授权等公网安全需求集中落在线上后端部署边界，作为独立的未来生产就绪任务（P4）推进，不污染离线 QMT 管道，也不在本次重构中提前膨胀为商业化生产实现。
3. **跨机器交付需要可验证的发布边界**：离线生产机产出的训练集 `.zip` 与元数据需要一套与云厂商无关、可核验且不破坏既有线上契约的发布机制（Publish Bundle）交付到个人 NAS 或任意公网服务器。

### 1.3 显式替代声明（Supersession Matrix）

本规格生效并经后续增量 PR 实施完成后，**显式替代并作废**以下历史规格、切片契约及对应实施计划（原有文档保留在 Git 历史中，标记为已替代）：

| 历史文档（含规格与对应实施计划） | 处置 | 说明 |
| --- | --- | --- |
| `docs/superpowers/specs/2026-07-27-qmt-plan4a-db-guardrails-design.md` 及 `plans/2026-07-29-qmt-plan4a-*`、`2026-08-05-qmt-plan4a-*`、`2026-08-11-qmt-4a2b-*`、`2026-08-12-qmt-4a2b-*`、`2026-08-14-qmt-4a2b-*` | **完全替代** | 共享集群两阶段建库、集群标志表与复杂 DSN 防重绑定模型废止 |
| `docs/superpowers/specs/2026-07-27-qmt-plan4b-fetch-design.md` 及 `plans/2026-08-21-qmt-4b-s1-*`、`2026-08-25-qmt-4b-s2*`、`2026-09-05-qmt-4b-s3-*`、`2026-09-19-qmt-4b-s4a-*`、`2026-10-01-qmt-r1-*`、`2026-12-02-qmt-4b-s4b-plan.md`、`2026-12-02-qmt-4b-s5-plan.md` | **完全替代** | 自定义 JSON WAL + `.inflight.json` + 三层退款恢复、`/proc` 挂载证明与 S1–S5 复杂状态机由 SQLite staging 替代 |
| `docs/superpowers/specs/2026-08-21-qmt-plan4b-slice-map.md`、`2026-09-18-qmt-4b-s4a-contract.md`、`2026-10-01-qmt-r1-committed-bytes-refund-design.md`、`2026-12-01-qmt-4b-s4b-contract.md`、`2026-12-02-qmt-4b-s5-contract.md`（PR #226） | **完全替代** | 同上 |
| `docs/superpowers/specs/2026-07-27-qmt-plan4-spec-split-map.md`、`2026-07-26-qmt-plan4-pilot-shipment-design.md`、`2026-07-27-qmt-plan4c-pilot-shipment-design.md` 与 `plans/2026-12-02-qmt-4c-s1-import-and-atomic-zip.md` | **架构与 4a/4b 耦合部分替代；4c 验收规则见 §7.3 明细表** | 保留 `4c-S1`（PR #222）的 `import_qmt_stock` 与 `output_dir_fd` 原子写盘；4c 其余业务/报告契约在 §7.3 逐条锁定保留或退役 |
| `docs/superpowers/specs/2026-07-06-qmt-data-ingestion-pilot-design.md`、`2026-07-23-qmt-plan3-b1-ingest-coverage-design.md`、`2026-08-14-qmt-nas-deployment-design.md` | **保留（业务真源）** | A 股交易日历/精度/B1-B2 不变量与 NAS 容器约束继续有效 |

---

## 2. 确认的业务需求、运行假设与本质/偶然复杂度划分

### 2.1 核心业务需求与运行假设

- **单操作员可信离线采集**：操作员从 QMT 导出的目录（本地目录或只读 SMB/NAS 挂载目录）分批按确定性分层随机抽样（`seed` + 累计市场配额）复制 1m/日线配对 CSV 到本地持久磁盘 staging，受 `--max-bytes` staging CSV 载荷字节硬上限约束、支持断点续传。
- **既有 B1/B2 与 App 契约零破坏**：`qmt_normalize`、`qmt_resample`、`qmt_ingest`、`qmt_pool`、`kline_transform`（P0 PR #227）、`import_csv`、`generate_training_sets` 核心算法、PostgreSQL 业务表（`backend/sql/schema.sql`、迁移 `0004`/`0005`）、SQLite 训练包契约（`training_set_schema_v1.sql`、`PRAGMA user_version = 2`、`CONTRACT_VERSION = "1.16"`）、在线 FastAPI（`backend/app/*.py`）与 `ios/` 保持不变。
- **可移植部署**：在线后端与离线试点 PostgreSQL 均运行于标准 Docker + Docker Compose + 官方 `postgres:15.12` 镜像之上，不绑定 GCP/阿里云/腾讯云任何专有托管服务。

### 2.2 本质复杂度 vs. 偶然复杂度

| 维度 | 本质业务复杂度（必须保留） | 偶然实现复杂度（必须移除） |
| --- | --- | --- |
| **时序与金融精度** | Asia/Shanghai 时区日界判定、1m→3m/15m/60m/daily/weekly/monthly 严格边界、前复权浮点/整型精度与指标计算（MA66/BOLL/MACD） | 无（已集中在 `qmt_normalize`/`qmt_resample`/`kline_transform`/`qmt_ingest`） |
| **抽样与预筛** | `export_log.csv` 解析校验、最小月数门槛（日线≥39 月、1m≥8 月）、累计按市场配额、有限次重试（`RETRY_LIMIT=2`）与确定性分层随机抽样（`qmt_pool`） | 仅因引用 `MARKETS`/`STOCK_CODE_RE`/`ManifestInvalidError` 而强依赖 `qmt_manifest.py` |
| **Staging 与恢复** | staging 严格置于耐久本地磁盘白名单文件系统、永久 `.staging_bootstrap.json` 所有权认证与可重启初始化、单写者互斥锁、1m+日线配对原子可见、批尾源一致性封签、`--max-bytes` 写入前 CSV 载荷字节流式硬上限、恢复保留重试计数、SMB/UNC 全异常链脱敏 | 自研双份 JSON WAL、`rollback_journal`/`.inflight.json`、三层退款单调守卫、`committed_bytes` 与旧字段留存兼容分支、`.staging_owner.json` 三分支锁重建礼仪 |
| **源边界与路径安全** | 防路径穿越（`..`/绝对路径）、拒绝符号链接与源/目标目录重叠、`O_NOFOLLOW` 无跟随打开、`O_NONBLOCK` FIFO 拒绝、文件+祖先/双父目录 `full_fsync` | 解析 `/proc/self/fdinfo` + `/proc/self/mountinfo` 签发 `SourceMountProof` 防同设备嵌套 bind-mount、每步重开文件核对 `(st_dev, st_ino, mount_id)` 防同进程对象伪造 |
| **Pilot DB 隔离** | 独立容器/实例与独立存储/端口/最小权限角色、哨兵校验防误删/误覆写非试点库、保留 `CONTRACT_VERSION` 与 `0005` 目录指纹兼容性 | 在同一 PostgreSQL 集群上通过两阶段 `CREATE DATABASE`、`pilot_create_intent` TTL、集群标记表及 12 步 DNS 重绑定防御共享实例 |

---

## 3. 离线生产面 vs. 在线服务面架构与可移植部署边界

```
┌────────────────────────────────────────────────────────────────────────────┐
│ 离线生产面（可信单操作员主机：Mac / Linux / 专用工作站）                    │
│                                                                            │
│  [QMT CSV 源] ─(ro, O_NOFOLLOW)─▶ qmt_fetch + qmt_staging (本地持久盘 SQLite)│
│  (快照或明确无导出窗口)             │ tmp/<stock> ─rename+full_fsync─▶ committed/ │
│                                     │ 批尾复校 source_export_log ─▶ 写入批次封签 │
│                                     ▼                                      │
│        qmt_pilot (verify_pilot -> 持有 PILOT_SESSION_LOCK + LOCK_SH)       │
│          ├─ verify_staging_clean (要求已封签 + 逐股重算 pair SHA-256)        │
│          ├─ import_csv.import_qmt_stock(pilot_conn, ...)                   │
│          ├─ [隔离 Docker Pilot PG :5434] (postgres:15.12, kline_pilot_app) │
│          └─ generate_training_sets.generate_one_training_set(...)          │
│                                     │                                      │
│                                     ▼                                      │
│                 publish_export ──▶ Publish Bundle                          │
│              (<stock_code>_<start_datetime>.zip + publish_manifest.json)   │
└─────────────────────────────────────┬──────────────────────────────────────┘
                                      │ 操作员认证传输（SCP / rsync / 私有 TLS）
                                      ▼
┌────────────────────────────────────────────────────────────────────────────┐
│ 在线服务面（个人 NAS 或 公网云 VPS：Docker Compose + PG 15.12 + FastAPI）  │
│                                                                            │
│  publish_import (target host; 仅限 P1-P3 操作员运行，公网入口受 P4 门控)     │
│    1. 持有 B2_GENERATION_LOCK_KEY 串行化发布与生成                          │
│    2. 有界解包 + 校验 manifest/ZIP/CRC32/全量 iOS 兼容语义 (防 ZIP 炸弹)   │
│    3. 先查 PG 冲突与精确重放 -> 拒绝任何冲突；绝不覆写任何已登记路径          │
│    4. .incoming 内 full_fsync -> 无覆盖置入 --target-dir + 刷盘父/祖先目录   │
│    5. 单事务 INSERT (单层相对 file_path); 未知结果持锁按新键复查再决定清理  │
│                                     │                                      │
│                                     ▼                                      │
│  FastAPI (backend/app, 挂载 :ro /data/training-sets) ◀── P4 HTTPS ──▶ iOS   │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.1 环境解耦与可移植性原则

- **零云厂商绑定**：在线面仅依赖标准容器运行时（Docker + Compose）、标准 `postgres:15.12` 镜像与环境变量配置（`DATABASE_URL`、`TRAINING_SETS_DIR`），在个人 NAS、GCP GCE、阿里云 ECS、腾讯云 CVM 与普通 Linux VPS 之间编排结构完全一致。
- **不共享宿主数据库实例**：离线试点/生成使用独立 Pilot PG 容器（`127.0.0.1:5434`）；在线服务使用独立在线 PG 实例（如 `backend/docker-compose.yml` 绑定 `127.0.0.1:5433`）。两者绝不共享数据卷、网络或凭据。

### 3.2 离线→在线 Publish Bundle 边界设计（P3）

为在不改动线上业务数据库 schema（`backend/sql/schema.sql`）、`backend/app/*.py` 和 `ios/` 的前提下实现跨机器可验证交付，定义如下 Publish Bundle 边界：

1. **Bundle 结构、有界解包与 iOS App 全语义兼容性校验**：
   - 不可变目录或单文件 `.tar.gz`（目标端解包在显式限额内进行：限制成员数、单文件/总展开字节上限、相对路径深度，拒绝任何绝对路径、`..`、符号链接/硬链接及重复条目）。
   - `<stock_code>_<start_datetime>.zip`（单层安全相对文件名 `<relative_path>`，不含子目录），与 `generate_training_sets.py:557-584` 产出格式及 iOS 读取契约完全对齐：
     - zip 文件名精确匹配 `^[0-9]{6}\.(SH|SZ|BJ)_[0-9]+\.zip$`；
     - zip 内**有且仅有 1 个常规文件成员**，命名精确为 `<stock_code>_<start_datetime>.db`（禁止额外成员、路径穿越或 symlink mode）；
     - **有界 ZIP 展开（防 ZIP 炸弹）**：检查 `ZipInfo.file_size <= MAX_UNCOMPRESSED_DB_BYTES`（默认 `64 MiB`），并使用流式字节上限解包，超出立即中止；
     - 在临时目录对解压 `.db` 执行完整兼容性校验（对齐 `backend/sql/training_set_schema_v1.sql:7-38`、`DefaultTrainingSetReader.swift:37-106` 与 `TrainingSetPeriodSemantics.swift:124-200`）：
       1. `PRAGMA integrity_check == [("ok",)]` 且 `PRAGMA user_version == 2`；
       2. `meta` 表返回**精确 1 行**：非空 `stock_code`、非空 `stock_name`、`start_datetime > 0`、`end_datetime >= start_datetime`，且四列与 `publish_manifest.json` 对应项完全一致；
       3. `klines` 表全部 17 个期望列存在且存储类型匹配 `DefaultTrainingSetReader.swift:37-55`，核心 NOT NULL 列零 `NULL`，且**拒绝任何超出 `{"monthly","weekly","daily","60m","15m","3m"}` 的未知 `period`**（对齐 `DefaultTrainingSetReader.swift:84-86`）；
       4. **iOS `TrainingSetPeriodSemantics.validateAllCandles`（`:124-205`）全语义校验**（与 Swift 端逐条同构）：
          - 必须含**非空 `3m` 序列**（`global_index == end_global_index == 0..len(m3)-1` 且 `datetime` 严格递增）；
          - 所有周期正值有限（`open/high/low/close > 0`、`high >= max`、`low <= min`、`volume >= 0`、可选指标有限且 `amount >= 0`）；
          - 非 `3m` 周期必须 `global_index IS NULL`、`periodEnd` 严格递增、`end_global_index == bisect_right(m3_dts, periodEnd) - 1` 钳制在 `[0, len(m3)-1]`，**且严格满足覆盖下界 `lower <= end_global_index`**（对齐 `:195-203`：close-labelled 周期 `15m/60m` 取 `lower = 0 if i == 0 else bisect_right(m3_dts, candles[i-1].datetime)`，opening-side 周期 `daily/weekly/monthly` 取 `lower = bisect_left(m3_dts, candle.datetime)`）。
          - P3 拒绝夹具必须覆盖“有 `meta` 与 `user_version=2` 但缺 `3m`”、“未知 `period`”以及“日线起点晚于最后一根 `3m` 导致 `end_global_index` 钳制相等但 `lower > end_global_index`（覆盖为空）”的样本，确保 API 绝不对 iOS 判为 `.dbCorrupted` 的包返回 200。
   - `publish_manifest.json`（作为发布打包最后一步原子写入）：`format_version: 1`、`contract_version: "1.17"`（与冻结的 `qmt_pilot_db.CONTRACT_VERSION` / `test_frozen_contract_texts.py` 对齐；PR #242 从 1.16 升级至 1.17）、`schema_version: 2`、`bundle_id`、`created_at`、以及有序 `items`（严格按 `(stock_code, start_datetime)` 升序，禁止重复 `(stock_code, start_datetime)` 与重复 `relative_path`），每项含 `stock_code, stock_name, start_datetime, end_datetime, schema_version, content_hash, relative_path, sha256, bytes`。

2. **宿主机可写根（`--target-dir`）与 API 容器只读根（`/data/training-sets`）对齐（PR #242 契约对账）**：
   - 受冻结 `backend/sql/schema.sql:87-91` 约束 `ck_training_sets_file_path_relative`（禁止 `/` 与 `\`）及 `backend/docker-compose.yml:104`（将 `${TRAINING_SETS_HOST_DIR}` 绑定挂载为容器只读 `/data/training-sets`）约束，线上 PG `training_sets.file_path` 固定写入**单层安全相对文件名** `<stock_code>_<start_datetime>.zip`（绝不写宿主或容器目录前缀，故不提供改写 `file_path` 的 `--api-root` 参数）。`publish_import` 将包内 ZIP 写入宿主机 `--target-dir/<relative_path>`，未修改的 `backend/app/routes.py` 通过容器只读根 `/data/training-sets/<relative_path>` 读取提供下载。
   - P3 必含真实 `docker compose` (`db + api`) 验证：执行 `publish_import` 后通过未修改的 `backend/app/routes.py` 下载路由请求该包，验证 HTTP 200 及字节/CRC32/iOS 校验全通。

3. **串行化、全目录/祖先耐久刷盘与“按新增集合对账”协议**：
   - **Step A（互斥锁）**：连接目标 PG 并首先获取 `SELECT pg_try_advisory_lock(B2_GENERATION_LOCK_KEY)`，失败即 fail-closed 退出。
   - **Step B（暂存核验与内容刷盘）**：有界解包并流式写入 `<target-dir>/.incoming/<bundle_id>-<pid>/`，逐包核验字节、`sha256`、`crc32 == content_hash` 及 §3.2 #1 全套 iOS SQLite 兼容性；对每个 `.incoming` ZIP 文件执行 `full_fsync`。任何检查失败则清理 `.incoming/<bundle_id>-<pid>/` 并退出。
   - **Step C（写最终路径前全量库冲突与精确重放判定）**：在改动任何 `<target-dir>/<relative_path>` 前，在事务内查询目标 PG 中所有涉及 `(stock_code, start_datetime)` 和 `file_path` 的已有行，把所有条目显式分为两类：
     - **精确幂等重放集（`replay_items`）**：已有行存在且 `(stock_name, end_datetime, schema_version, content_hash, file_path)` 全字段匹配，**且** `<target-dir>/<relative_path>` 磁盘文件真实存在且 `sha256` + `crc32` 一致 → 跳过，**零写文件、不改动 `status` / `lease_id` / `lease_expires_at` / `reserved_at`（即使处于 `reserved` 或 `sent` 也原样保留）**。
     - **全新待发布集（`new_items`）**：PG 中既无此 `(stock_code, start_datetime)` 也无此 `file_path` 引用。
     - **任何冲突**（元数据不同、重放项磁盘缺失/摘要失配、或另一键占用同一 `file_path`）：**整包拒绝**，不碰任何目标路径，清理 `.incoming/<bundle_id>-<pid>/`。
   - **Step D（无覆盖原子落盘与全目录链耐久刷盘）**：对每一个 `item ∈ new_items` 放置到 `<target-dir>/<relative_path>`：
     - 同步记录落盘来源（`newly_created_files`: 本次通过 `os.link` / `O_EXCL` 新建的最终路径；`adopted_orphans`: 发现已存在未被 PG 任何行引用的孤儿文件且其磁盘 `sha256 + crc32` 精确匹配的复用路径——若摘要不匹配则 fail-closed 拒绝，**绝不覆写任何已被 PG 引用的路径**）。
     - **无论本次是新建文件还是复用（adopt）既有未引用孤儿文件（即使上次崩溃发生在目录刷盘之前且本次未新建目录）**：在提交 DB 之前都**必须对最终文件句柄执行 `full_fsync`，并沿最终文件的直接父目录逐级向上直到并包含持久 `--target-dir` 根目录的完整目录链逐层执行 `full_fsync`**。
   - **Step E（本地锁护航、先验冲突后插入与无删档孤儿保留协议）**：
     - 全程持有 `--target-dir/.publish_import.lock` 独占 `flock`（与 PG `B2_GENERATION_LOCK_KEY` 协同串行化并发 `publish_import`）。在单 PostgreSQL 事务内先完成目标目录覆盖冲突预检并执行未提交 `INSERT INTO training_sets (...) VALUES (...)`（`status = 'unsent'`，确保常规冲突或 DB 插入失败**零新建磁盘文件**），再执行 Step D 置入与全链 `full_fsync`，采集主库事务证明后 `COMMIT`。
     - **明确回滚路径**（置入阶段或之后回滚）：回滚 DB 事务、清理 `.incoming/<bundle_id>-<pid>/`，但**绝不在 `--target-dir` 按路径 `unlink` 已置入并校验通过的 `.zip`**——统一保留为可被后续幂等重放/写入安全吸收（adopt）或由未持有 `.publish_import.lock` 的 §0 B2 `os.replace` 原子覆盖的可复用孤儿，从根源消除 PG 断连或与 B2 并发时的跨锁误删风险。
     - **未知提交结果路径**（`COMMIT` 期间超时/断连）：**绝对禁止立即删文件！** 通过独立重连并核对 DB 实例/timeline/postmaster 身份、主库 `NOT pg_is_in_recovery()`、WAL LSN 前进与 `pg_xact_status` 后，持 `B2_GENERATION_LOCK_KEY` 按 `new_items` 查询核对：
       - 若主库事务 `committed` 且全部 `new_items` 匹配 → 返回成功；
       - 若主库事务 `aborted` 且 0 行匹配 → 清理 `.incoming/<bundle_id>-<pid>/`、保留已置入有效 `.zip` 作为可复用孤儿并抛出原提交异常（绝不按路径 `unlink`）；
       - 若出现状态冲突或重连/权限核对失败 → fail-closed 抛出 `PublishUnknownCommitError` 并保留全部已落地文件。

---

## 4. 分层威胁模型与 P3 信任边界

| 威胁维度 | ① 可信离线数据生产 | ② 个人 NAS 自托管 | ③ 公网 App Store 生产环境 |
| --- | --- | --- | --- |
| **运行主体** | 单一操作员本地执行（macOS / Linux） | 家庭/个人局域网或 VPN 内网服务 | 公网不受信 iOS 客户端并发访问 |
| **核心实际风险** | 误填源/目标目录覆盖源 CSV；staging 放在 SMB 或易失 `tmpfs` 导致损坏/丢数据；引导或复制崩溃遗留半残状态；写穿 `--max-bytes`；导出端并发写源；符号链接越界；错误信息泄露 SMB 凭据 | 发布包传输无认证/被截断；宿主机目录与 `:ro` 挂载路径错位导致 404；PG 与 ZIP 备份不同步；试点脚本误连 NAS 生产库 | 未认证调用（如 `routes.py:72-84` 裸 ID 下载接口）与盗刷流量；明文 HTTP 窃听；高并发 `lease` 争抢与单次 `read_bytes()` 内存暴涨；密钥泄露；缺少备份与监控 |
| **明确非目标（Out-of-Scope）** | 同一 OS UID 下的恶意本地攻击者、运行时内存伪造 Python 对象、恶意内核级挂载竞赛 | 局域网硬件物理篡改 | 由 P1–P3 离线/发布代码直接承担公网鉴权/限流/CDN 职责（明确门控至 P4） |
| **对应防线落位** | `qmt_fsroot` `O_NOFOLLOW`+`O_NONBLOCK` FIFO 防御+路径规范；`qmt_staging` 持久本地 FS 白名单+永久 `.staging_bootstrap.json` 凭据+SQLite `DELETE` 模式+`fullfsync`+批封签+CSV 载荷写入点硬上限+全脱敏 | 操作员认证传输（SCP/rsync/私有 TLS）；`publish_import` 有界解包+iOS 语义校验+零覆盖先查后落+独立 Pilot 容器（`:5434`） | **独立 P4 任务清单**（TLS、AuthN/AuthZ、流式/CDN 分发、限流、连接池、PG+ZIP 联合备份、密钥管理） |

> **P3 信任边界与公网暴露门控（显式声明）**：P1–P3 全套工具仅面向操作员使用；`publish_import` 的 SHA-256 与 CRC32 只证明包内容完整性，**不替代传输身份认证**，跨机交付必须走操作员认证通道（SSH / `scp` / `rsync over SSH` / 私有 TLS）。现网 `backend/app/routes.py:72-84` 仍是无鉴权、全量内存 `read_bytes()` 的裸 ID 下载端点，完成 P4 之前**严禁暴露公网**。

---

## 5. 保留的不变量 vs. 废止的机制与模块清单

### 5.1 必须严格保留的保证与不变模块

- **完全不改的核心模块与契约**：
  - `backend/qmt_normalize.py`、`backend/qmt_resample.py`、`backend/qmt_ingest.py`、`backend/kline_transform.py`（P0 PR #227 `a4381dbf` 拆分，无循环依赖）
  - `backend/qmt_pool.py`（保留全部预筛阈值 `MIN_DAILY_MONTHS=39` / `MIN_1M_MONTHS=8`、累计按市场配额 `fresh_slots`、`RETRY_LIMIT=2`、`plan_batch` 与确定性抽样逻辑；仅在 P1 解除其对 `qmt_manifest.py` 的导入依赖）
  - `backend/import_csv.py`、`backend/generate_training_sets.py`
  - `backend/sql/schema.sql`、`backend/sql/migrations/0004_*`、`0005_*`、`backend/sql/training_set_schema_v1.sql`
  - `backend/scripts/verify_qmt_pg_chain.py`（独立 B1→B2 真库回归脚本；使用回环库名保护而非 Pilot 哨兵，**不作为** Pilot 隔离证明）
  - `backend/app/*.py` 与 `ios/`
- **保留的核心安全与可靠性不变量**：
  - 源只读、目标与源路径不可重叠/不可为符号链接、相对路径防穿越；
  - 对下游暴露的每只股票必须具备完整的 `1m + daily` 配对与未漂移且已批尾封签的 `export_log.csv`；
  - `--max-bytes` 写入前针对 staging CSV 载荷区（`committed/export_log.csv`、`committed/<stock>/` 与在途 `tmp/`）逐字节硬上限保护（含引导期与运行期）；
  - 崩溃后对称恢复（含引导凭据认证的首次引导恢复、失败重试保留、批尾空单补封签），`qmt_pool` 续传完全等价；
  - 异常消息、诊断文本与 `__notes__`/`__cause__` 中绝不回显任何合法或畸形 SMB/UNC 凭据；
  - 试点操作绝不误触无哨兵的外部/生产数据库（保留 `pilot_schema.sql` 既有的 `pilot_meta` 与 `pilot_stock_source` 契约、受限角色 `kline_pilot_app`、运行锁贯穿全批及报告发布）；
  - `CONTRACT_VERSION`（`test_frozen_contract_texts.py`）与 `_BUSINESS_CATALOG_FINGERPRINT_SQL` / `CANONICAL_BUSINESS_CATALOG_SHA256`（`migrations/0005/.../rehearse.sh`）持续保持单源一致。

### 5.2 废止与重构模块清单

| 模块 / 脚本 | 现行行数 (`94a36e9c`) | 目标形态 |
| --- | --- | --- |
| `backend/qmt_manifest.py` | 2,546 | **退役删除**（全形态不回显 SMB 校验与脱敏精简迁入 `qmt_staging.py`；`MARKETS`/`STOCK_CODE_RE` 归 `qmt_pool.py`） |
| `backend/qmt_fetch_run.py` | 6,411 | **退役删除**（状态、有界 cap 与双向对账由 `qmt_staging.py` 承担） |
| `backend/qmt_fetch_cli.py` | 1,220 | **退役删除**（薄 CLI 合并回 `qmt_fetch.py` 入口，彻底消除 `qmt_fetch <-> qmt_fetch_cli <-> qmt_fetch_run` 循环依赖） |
| `backend/qmt_source_boundary.py` | 1,524 | **退役删除**（`/proc/self/fdinfo`、`mount_id` 证明、7 闸挂载表解析废止） |
| `backend/qmt_fetch.py` | 1,522 | **重写减重**为干净拷贝引擎 + 薄 CLI（约 300–450 行） |
| `backend/qmt_fsroot.py` | 1,240 | **减重保留**（约 280–420 行，保留 `import_csv` 与 `generate_training_sets` 活跃依赖 + `full_fsync` + 轻量原语） |
| `backend/qmt_pilot_db.py` | 3,503 | **减重保留**（约 220–350 行，保留 PG15 目录指纹常量与 `CONTRACT_VERSION`，转为容器隔离+受限角色+哨兵校验） |
| `backend/sql/pilot_cluster_schema.sql`、`backend/scripts/verify_pilot_two_phase_create.py`、`verify_pilot_db_lifecycle.py`、`verify_pilot_concurrency.py`、`_pilot_verify_harness.py`、`selfcheck_c1_mutation.sh` | ~4,500+ | **退役删除**（对应在 P2 由面向真实 Docker `postgres:15.12` Pilot 容器的哨兵隔离、受限角色权限与生命周期行为测试替代） |

---

## 6. SQLite Staging、`qmt_pool` 状态机与原子拉取设计（P1）

### 6.1 耐久本地文件系统白名单、全路径检查与跨平台耐久策略

- **生产正向耐久白名单（拒绝网络 FS 与易失 `tmpfs`）**：
  - **Linux 生产白名单**：`{"ext2", "ext3", "ext4", "xfs", "btrfs", "zfs"}`（拒绝 `cifs`/`smb*`/`nfs*`/`sshfs`/`tmpfs`/`ramfs`；仅测试夹具注入或显式 `--allow-ephemeral-fs-for-test` 时在测试上下文放行 `tmpfs`/`overlay`）；
  - **macOS 生产白名单**：`{"apfs", "hfs"}`。
- **子目录逐级核验与耐久原语**：分别校验 `staging_root` 及已打开的 `staging.sqlite3`、`tmp/`、`committed/` 均属白名单；SQLite 采用单写者免 `-wal`/`-shm` 的回滚日志策略：`PRAGMA page_size=4096; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON; PRAGMA temp_store=MEMORY;`，文件/目录改动后显式调 `qmt_fsroot.full_fsync`。

### 6.2 凭据认证、区分“所有权证明”与“布局完成”的可重启首次引导

**绝不以裸文件名猜测所有权**：`.staging_bootstrap.json`（`{"tool": "qmt_staging", "schema_version": 1}`）一经写入即**永久保留**为目录不可变所有权标记。先完成零写入只读预检，再严格区分**“所有权证明”**（加锁与删除 `tmp/` 前确认目录属于 `qmt_staging`）与**“热日志回放/布局补全”**（持排他锁后完成）：
1. **先验只读预检（严格早于分支 B/L 创建任何目录或文件，失败则零磁盘写入）**：拒绝 `source` 与 `staging_root` 相等或互含；对 `staging_root`（或不存在时的最近既有祖先目录）执行 §6.1 持久 FS 白名单校验；若目录含 `fetch_manifest.json`、`.inflight.json` 或 `.staging_owner.json`（`qmt_manifest.py:44-46`）立即 fail-closed；核对 `--max-bytes >= export_log_bytes`（既用于首次引导零写入拦截，也作为续传场景下早于加锁的显式前置快败子集；完整 `--max-bytes >= committed_payload_bytes` 在持锁 `reconcile` 后核验，见 §6.4）。
2. **所有权先验校验（加锁前零删除，闭合分支）**：
   - **情况 A（洁净已初始化，无回滚日志）**：`staging.sqlite3` 存在、无 `staging.sqlite3-journal` 且只读/无跟随打开确认内含 `staging_meta(tool='qmt_staging', schema_version=1)` → 所有权确立。
   - **情况 A-journal（已凭 `.staging_bootstrap.json` 认证且目录存在 `staging.sqlite3-journal`，无论热日志还是冷/空头残留日志）**：只要 `staging.sqlite3` 与 `staging.sqlite3-journal` 共存（不区分日志是否阻止只读打开），即先只读核验 `.staging_bootstrap.json` 为合法常规 JSON（`tool=='qmt_staging'`, `schema_version==1`），且 `staging_root` 顶层仅由 `{".staging.lock", ".staging_bootstrap.json", "staging.sqlite3", "staging.sqlite3-journal", "tmp", "committed"}` 及零个或多个精确匹配 `^\.staging_bootstrap\.json\.[0-9]+\.[0-9a-f]{12}\.tmp$` 的常规无符号链接条目构成（允许 `committed/<stock>/` 与 `tmp/<stock>/` 已存在，且锁前**零删除**）→ 获取 `.staging.lock` (`LOCK_EX | LOCK_NB`) 并复核顶层项集合 → 在校验完成前**先不删任何匹配引导临时文件**，直接以读写方式打开 `staging.sqlite3` 交由 SQLite 回放可能的热回滚日志（注意：**仅** SQLite 自身回放/恢复会触及 `staging.sqlite3-journal`；在校验通过前绝不删除任何载荷、`tmp/` 或 `.tmp` 文件）：
     - 若存在 `staging_meta(tool='qmt_staging', schema_version=1)` → 认证确立：持锁删除残留匹配引导临时文件、执行确定性冷日志清除步骤（若 `staging.sqlite3-journal` 仍因冷/空头残留未由查询自动消失，在锁内执行空写事务 `BEGIN IMMEDIATE; COMMIT;` 并在无热事务挂起时确保移除残留冷日志文件 + `full_fsync(staging_root)`），随后进入 `reconcile`；
     - 若仍无 `staging_meta`（崩溃发生在建表事务提交前），先严格按下方情况 C 校验 `tmp/` 与 `committed/` 仅含允许引导条目；校验**通过后**再清理匹配引导临时文件、按同上步骤确定性清除残留冷 `staging.sqlite3-journal` 并补建表；若情况 C 校验失败，**保留全部载荷/`tmp/`/临时文件零删除并 fail-closed 退出**。**无合法 `.staging_bootstrap.json` 的裸 `staging.sqlite3` + 回滚日志一律归入情况 D 拒绝。**
   - **情况 B（全新或完全空目录）**：在步骤 1 只读预检全部通过后，`staging_root` 不存在或为空 → 建目录 → 取 `.staging.lock` (`LOCK_EX | LOCK_NB`) → **立即原子写盘并 `full_fsync` `.staging_bootstrap.json` 与 `staging_root`**。
   - **情况 L（仅 `.staging.lock` 或标记改名前崩溃重入）**：`staging_root` 内**仅有一个常规 0 字节 `.staging.lock` 与零个或多个精确匹配 `^\.staging_bootstrap\.json\.[0-9]+\.[0-9a-f]{12}\.tmp$` 的常规临时文件（对应 `qmt_fsroot.py:907` 原子写命名，此外没有任何其他文件或目录）** → 获取 `.staging.lock` (`LOCK_EX | LOCK_NB`)，持锁后复核目录项集合并删除上述匹配临时文件（调用 `full_fsync(staging_root)`），随后原子写入并 `full_fsync` `.staging_bootstrap.json` 与 `staging_root`。
   - **情况 C（持 `.staging_bootstrap.json` 的无 SQLite/未提交建表引导中断）**：`staging_meta` 尚未存在或 `staging.sqlite3` 尚未生成，但 `.staging_bootstrap.json` 已存在且为合法常规 JSON（`tool=='qmt_staging'`, `schema_version==1`），**同时** `staging_root` 除 `{".staging.lock", ".staging_bootstrap.json", "staging.sqlite3", "staging.sqlite3-journal", "tmp", "committed"}` 及零个或多个上述匹配引导临时文件外无任何其他条目，且若 `tmp/`/`committed/` 存在，内部**至多**分别只含 `export_log.csv.part` 与 `export_log.csv`（不含陌生文件/目录）→ 所有权确立，取 `.staging.lock`、复核允许目录与 `tmp/`/`committed/` 后再清理残留引导临时文件（若残留冷 `staging.sqlite3-journal` 则在锁内确定性清除）并进入幂等布局补全。
   - **情况 D（任何未认证目录）**：只要既不符合 A/A-journal/B/L/C 中任一种（例如缺 `.staging_bootstrap.json` 的裸 `staging.sqlite3` / 回滚日志、有多余陌生目录、或 `.staging.lock` 目录混有非上述正则匹配的未知文件），立即 fail-closed **零 SQLite 打开写入、零 `tmp/` 删除**。
3. **幂等布局补全（在所有权确立且持有写锁后执行）**：
   - 若崩溃发生在提交 `staging_meta` 之后、创建 `tmp/`/`committed/` 之前（即使命中情况 A / A-journal），由 `ensure_staging_layout` 幂等补建缺失的 `tmp/` 与 `committed/` 并 `full_fsync(staging_root)`；
   - **区分首次引导与已投产运行**：仅当 `runs` 行已存在时才强制要求 `committed/export_log.csv` 存在并校验哈希；若 `runs` 尚未创建，先**复制或接管** `committed/export_log.csv`（若已存在则核对其与当前源 `export_log.csv` 字节+SHA-256，匹配即接管、不等即报错；若不存在则走受 `--max-bytes` 约束的原子流式引导复制），**随后在两条路径汇合后统一于同一 SQLite 单事务内原子写入 `runs` 与 `run_universe`**（确保无论复制还是接管路径，永不出现无 `run_universe` 的孤立 `runs` 行）。
   - P1 必须包含覆盖以下**四组崩溃恢复夹具**的自动化测试：① 仅 `.staging.lock` 崩溃重入；② `.staging.lock` + `.staging_bootstrap.json.<pid>.<hex>.tmp` 原子改名前崩溃重入；③ `staging_meta` 已落盘但缺 `tmp/`/`committed/`/`export_log.csv` 崩溃重入；④ **已填充 `committed/<stock_code>/`（及在途 `tmp/<stock_code>/`）的 staging 目录携带真实热 `staging.sqlite3-journal` 及冷/空头残留 `staging.sqlite3-journal` 的崩溃恢复（并明确断言恢复后 `staging.sqlite3-journal` 已从目录中彻底清除）**（外加降额 `--max-bytes < committed_payload_bytes` 续传拒绝夹具）。

### 6.3 目录布局与 SQLite Schema

目录与 §3 图一致，**永久保留 `.staging_bootstrap.json`**（`0600` 只读小文件，与 `staging_meta` 共同认定目录所有权，并在存在回滚日志的恢复路径发挥关键认证作用）。将不可变全市场列表拆入独立只读表 `run_universe`（首次引导时**与 `runs` 在同一 SQLite 单事务内原子插入一次**，后续游标/状态更新绝不触及大字段）：

```sql
CREATE TABLE IF NOT EXISTS staging_meta (
    id              INTEGER PRIMARY KEY CHECK (id = 1),
    tool            TEXT NOT NULL CHECK (tool = 'qmt_staging'),
    schema_version  INTEGER NOT NULL CHECK (schema_version = 1),
    created_at      TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS run_universe (
    run_id          INTEGER PRIMARY KEY CHECK (run_id = 1),
    universe_json   TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS runs (
    run_id              INTEGER PRIMARY KEY CHECK (run_id = 1),
    seed                TEXT NOT NULL,
    source_path_norm    TEXT NOT NULL,
    export_log_sha256   TEXT NOT NULL,
    export_log_bytes    INTEGER NOT NULL CHECK (export_log_bytes >= 0),
    max_bytes           INTEGER NOT NULL CHECK (max_bytes > 0),
    cursor_sh           INTEGER NOT NULL CHECK (cursor_sh >= 0),
    cursor_sz           INTEGER NOT NULL CHECK (cursor_sz >= 0),
    cursor_bj           INTEGER NOT NULL CHECK (cursor_bj >= 0),
    source_verified     INTEGER NOT NULL DEFAULT 0 CHECK (source_verified IN (0, 1)),
    status              TEXT NOT NULL CHECK (status IN ('running', 'completed', 'stopped_cap', 'failed')),
    updated_at          TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS stocks (
    stock_code          TEXT PRIMARY KEY,
    market              TEXT NOT NULL CHECK (market IN ('SH', 'SZ', 'BJ')),
    universe_idx        INTEGER NOT NULL CHECK (universe_idx >= 0),
    attempts            INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    prior_status        TEXT NOT NULL DEFAULT 'new' CHECK (prior_status IN ('new', 'failed')),
    rel_1m              TEXT NOT NULL,
    rel_daily           TEXT NOT NULL,
    bytes_1m            INTEGER NOT NULL CHECK (bytes_1m >= 0),
    bytes_daily         INTEGER NOT NULL CHECK (bytes_daily >= 0),
    sha256_1m           TEXT NOT NULL,
    sha256_daily        TEXT NOT NULL,
    status              TEXT NOT NULL CHECK (status IN ('copying', 'committed', 'failed')),
    error_reason        TEXT,
    updated_at          TEXT NOT NULL
);
```

### 6.4 写入边界硬上限（方案一：CSV 载荷 `--max-bytes`）与提交/封签协议

- **CSV 载荷 `--max-bytes` 语义边界（明确按方案一简化）**：
  - `--max-bytes` **严格约束 staging 数据载荷区总字节**（`committed/export_log.csv` + 已提交 `committed/<stock_code>/` CSV 对 + 在途 `tmp/` 流式写入量）。SQLite 状态库（`staging.sqlite3`、单事务瞬态回滚日志 `staging.sqlite3-journal`，采用 `PRAGMA page_size = 4096; PRAGMA journal_mode = DELETE; PRAGMA synchronous = FULL; PRAGMA fullfsync = ON; PRAGMA temp_store = MEMORY;`）与控制文件（`.staging.lock`、`.staging_bootstrap.json`）典型占用仅数百 KiB 至数 MiB，**显式不计入 `--max-bytes` 字节预算**（不再维护 SQLite 内部页顶/日志溢出的复杂双层预留机制）。
  - **引导前零写入预算预检与续传调额校验**：
    - **引导/预检与前置快败期**：按 §6.2 步骤 1，在建目录/锁前先行校验 `max_bytes >= export_log_bytes`（不足立即零写入 fail-closed 退出；在续传场景下作为完整 `committed_payload_bytes` 校验前的显式前置快败例外，因 `export_log_bytes` 必 `<= committed_payload_bytes`）。
    - **续传配额变更与超额拒止（`runs` 已存在）**：支持操作员在续传时传入新的 `--max-bytes`（无论上调还是下调）：在执行 `reconcile` 并计算真实 `committed_payload_bytes = committed_export_log_bytes + sum(bytes_1m + bytes_daily for status=='committed')` 之后、**修改 `runs.status = 'running'` / `runs.max_bytes` 或复制任何新股票之前**，校验 `requested_max_bytes >= committed_payload_bytes`。若 `requested_max_bytes < committed_payload_bytes`，立即 fail-closed 非零退出（**不更新 `runs.max_bytes` / `runs.status`，不删除既有已提交文件**）；若 `requested_max_bytes >= committed_payload_bytes`，则原子更新 `runs.max_bytes = requested_max_bytes` 并按新预算继续（若等于 `committed_payload_bytes` 则 `remaining = 0`，直接走空工作单/复校封签路径）。
  - **流式写盘逐字节门控 + 引导与运行期分离的超额处理**：
    - 定义 `committed_payload_bytes = committed_export_log_bytes + sum(bytes_1m + bytes_daily for status=='committed')`。无论复制 `export_log.csv` 还是每只股 CSV 对，**在写盘流循环中以 `remaining = max_bytes - committed_payload_bytes` 作为写入边界逐字节硬上限**，确保任意时刻 `committed_payload_bytes + in_flight_tmp_bytes <= max_bytes`（零超额字节落盘）。
    - **首次引导 `export_log.csv` 抄写超额（此时 `runs` 尚不存在）**：若引导阶段写 `tmp/export_log.csv.part` 撞上 `remaining`（例如未加快照的源在预检后增大），立即删除 `tmp/export_log.csv.part`、`full_fsync(tmp/)`、释放 `.staging.lock` 并**以非零退出码 fail-closed 中止**（绝不尝试更新尚不存在的 `runs` 行）。
    - **运行期个股 CSV 抄写超额（`runs` 已存在）**：立即中止写入（零越界字节落盘）、删除 `tmp/<stock_code>/`（不计 `attempts` 失败）、写 `runs.status = 'stopped_cap'` 并执行批尾封签。
- **源稳定性、批尾封签与空工作单防未封签**：
  - 要求 `--source` 为不可变快照或传 `--confirm-no-export-window`；拷贝前在 `runs` 置 `status='running', source_verified=0`。
  - **单股写入 4 步**：1) `O_NOFOLLOW` + `O_NONBLOCK` 拷贝至 `tmp/<stock_code>/` 并 `full_fsync`（遇可重试 IO 错误记 `stocks(status='failed', prior_status='failed', attempts+1, 脱敏 error_reason)` 并推进游标）；2) **Txn 1** 写 `stocks(status='copying', prior_status=旧状态, attempts+1, bytes, sha256)`；3) 同盘 `os.rename(tmp/<stock>, committed/<stock>)` + 对 **`committed/` 与 `tmp/` 双父目录**执行 `full_fsync`；4) **Txn 2** 写 `stocks(status='committed', prior_status='new')` 并推进 `cursor_<mk> = max(cursor_<mk>, universe_idx + 1)`。
  - **批尾复校封签（含空批分支闭环）**：无论本批工作单非空还是为空（例如上次刚好在最后一股 Txn 2 之后、封签之前崩溃，导致本次相同 `--quota` 重跑得出空工作单！），只要 `runs.source_verified == 0` 或 `runs.status == 'running'`：
    - 若 `runs.status == 'failed'` → fail-closed 返回非零退出码；
    - 否则执行批尾源 `export_log.csv` 字节与 SHA-256 复校：一致则单事务写 `source_verified = 1, status = <'completed' | 'stopped_cap'>` 后返回 `0`；漂移或缺少窗口确认则写 `source_verified = 0, status = 'failed'` 返回非零退出码。绝不允许“空批返回 `rc=0` 却留下未封签的 `running` staging”。

### 6.5 双向崩溃恢复、`qmt_pool` 续传与消费门禁

每次在 `.staging.lock` (`LOCK_EX | LOCK_NB`) 下先执行 `reconcile`：
1. 清空已归属的 `tmp/`；校验 `committed/export_log.csv` 与 `runs`（或首次引导下的源）完全匹配；
2. **前向恢复（`status == 'copying'`）**：`committed/<stock_code>/` 存在且文件字节与 `sha256` 匹配 → `full_fsync` `committed/`、`committed/<stock_code>/`、`tmp/` 后在单事务设 `status='committed', prior_status='new'` 并推进 `cursor_<mk>`；存在但失配 → `StagingIntegrityError`；不存在 → 若 `prior_status == 'failed'` 原子恢复 `status='failed', attempts=max(0, attempts-1)`，否则删 `'copying'` 行。
3. **反向校验**：校验全部 `'committed'` 股存在、尺寸及（`--verify-existing` 时）SHA-256 一致，且 `committed/` 不含未登记条目。
4. **`qmt_pool.plan_batch` 重跑排干**：先处理可重试 `failed` (`attempts < 2`，不占配额)，再拉取新槽位；存在可重试项时同配额重跑依然执行重试。
5. **下游门禁 (`verify_staging_clean`)**：`qmt_pilot` 持有 `.staging.lock` (`LOCK_SH | LOCK_NB`) 验证 `runs.status IN ('completed', 'stopped_cap')`、`runs.source_verified == 1`、`copying == 0`、`export_log.csv` 一致，并在导入每股前强制全量重算 `1m`/`daily` CSV SHA-256。全形态 SMB/UNC 凭据在构建任何异常/诊断前脱敏。

---

## 7. 独立容器 Pilot PostgreSQL、轻量 `qmt_fsroot` 与 4c 契约收口（P2 / P3）

### 7.1 基础设施级 Pilot 数据库隔离、既有一致 Schema 与严格哨兵-锁次序

1. **独立容器编排（`docker-compose.pilot.yml`）**：
   - `name: kline-trainer-pilot`，独立卷 `pilot_pgdata`，仅监听 **`127.0.0.1:5434:5432`**（避开 `backend/docker-compose.yml:31` 的 `5433`）。
   - **镜像精确锁定 `postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c`**（与 `backend/docker-compose.yml:19` 和 `0005/rehearse.sh:60-61` 同大版本，兼容 PG15 目录指纹）。
2. **保持 `backend/sql/pilot_schema.sql` 既有表/列定义并增配受限运行角色**：
   - **不改名现有表与列**（对齐 `backend/sql/pilot_schema.sql:15-26`）：
     - 保留 `public.pilot_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)` 与 `public.pilot_stock_source(stock_code TEXT PRIMARY KEY, sha_1m TEXT NOT NULL, sha_daily TEXT NOT NULL)`（确保不引入多余 DDL 漂移）。
   - **可信 Bootstrap（仅由容器初始化或管理员使用 `POSTGRES_USER` 属主执行一次）**：依次灌入 `backend/sql/schema.sql` 与 `backend/sql/pilot_schema.sql`，向 `public.pilot_meta` 写入 `('role', 'pilot')`（以及 `('tool', 'qmt_pilot_db')`），并创建受限运行时角色 **`kline_pilot_app`**：
     - 授予业务四表及 `public.pilot_stock_source` 的 DML 与序列权限；
     - 对 `public.pilot_meta` **仅授予 `SELECT`**；
     - **`REVOKE CREATE ON SCHEMA public FROM PUBLIC`** 且 **`REVOKE TEMPORARY ON DATABASE <pilot_db> FROM PUBLIC`**（已核实 `import_csv`、`generate_training_sets`、`qmt_ingest` 零使用临时表），无超级用户及持久化对象建表/改表权限（使运行态绝不可能自建哨兵）。
3. **无矛盾的“先查哨兵、再取会话锁、先写溯源再建产物、不误撞重导拦截”流程**：
   - **连接、角色分离与先验闸（零锁前校验）**：
     - 正常运行与 `qmt_pilot` 仅使用受限角色 `kline_pilot_app`（通过 `--pilot-dsn` / `PILOT_DATABASE_URL`，绝不读 `DATABASE_URL`）；
     - **显式管理员重置通道**：由于 `kline_pilot_app` **不具备 `TRUNCATE` 或 DDL 权限**（且严禁为此放宽其权限），破坏性重置 `reset_pilot_db` 仅在使用**独立管理员连接**（`--pilot-admin-dsn` / `PILOT_ADMIN_DATABASE_URL`，绝不回落 `DATABASE_URL`）且显式调用重置入口时启用，并走完全一致的“先预检 `assert_pilot_db` → 取 `PILOT_SESSION_LOCK_KEY` → 同事务重验 `assert_pilot_db` + 执行 `TRUNCATE public.stocks, public.klines, public.stock_coverage, public.training_sets, public.pilot_stock_source RESTART IDENTITY`（保留 `public.pilot_meta`）”协议。
     - `qmt_pilot` 连入后先在只读事务执行 `assert_pilot_db(pilot_conn)`（核对 `public.pilot_meta` 中 `key='role' AND value='pilot'`）：**若失败立即退出 `FAIL_DB_BOUNDARY` (`rc=1`)，不申请目标库任何锁、不写 `pilot_report.json`**。
   - **双锁获取与报告新鲜度屏障（Stale-Success Invalidation）**：哨兵校验通过后立即获取 `PILOT_SESSION_LOCK_KEY`（及 `staging/.staging.lock` `LOCK_SH | LOCK_NB`），重验一次 `assert_pilot_db(pilot_conn)`，**在执行任何库/磁盘变更之前先把已归属的 `pilot_report.json` 原子覆写并 `full_fsync` 为非出货状态 `verdict: "RUNNING", ship_eligible: false`**（防止中途崩溃后磁盘残存上一轮的旧 `SUCCESS` 报告），并**持两把锁直到最终裁决的 `pilot_report.json` 原子落盘后才释放**。
   - **兼容 `asyncpg` 与 `write_qmt_stock` 重导入守卫的逐股处理序列**（解决 §7.1 并发与 `ReimportBlockedError` 问题）：
     1. 查询 Pilot PG 该股的 `training_sets` 行与 `public.pilot_stock_source(sha_1m, sha_daily)`，与 clean staging 中该股实际算出的 `(actual_sha_1m, actual_sha_daily)` 比对：
        - **已有有效产物且溯源匹配**（`training_sets` 存在恰 1 行、`pilot_stock_source` 的 `(sha_1m, sha_daily)` 与 staging 完全一致、且对应 ZIP 通过 CRC32 与 §3.2 #1 全量 iOS 兼容性检查）→ **直接复用跳过**，**绝不调用 `import_qmt_stock`（不触发 `write_qmt_stock` 的 `ReimportBlockedError`）也不重生成**；
        - **已有 `training_sets` 行但溯源缺失/失配或行数 `>1`** → 在最终定论阶段直接落为 `FAIL_STALE_GENERATION` / `FAIL_SET_CARDINALITY`，绝不覆写；
        - **全新无产物股（`training_sets` 0 行）**：
          a) 在 `pilot_conn` 上直接调用 `import_csv.import_qmt_stock(pilot_conn, ...)`（自带顶层事务，写 `stocks`/`klines`/`stock_coverage`；携带明确 `stock_code` 与按股咨询锁）；
          b) **在调用 `generate_one_training_set` 之前**，在独立事务中向 `public.pilot_stock_source` `UPSERT (stock_code, actual_sha_1m, actual_sha_daily)` 并提交持久化；
          c) 再调用 `generate_training_sets.generate_one_training_set(pilot_conn, ...)`（自开 `repeatable_read` 快照读取与注册 `training_sets`；若 B2 崩在建表前，下次重跑见 `training_sets` 仍为 0 行而安全重导）。
   - 保留 `CONTRACT_VERSION`、`_BUSINESS_CATALOG_FINGERPRINT_SQL` 与 `CANONICAL_BUSINESS_CATALOG_SHA256` 在 `qmt_pilot_db.py` 中，保证 `test_frozen_contract_texts.py` 与 `0005/rehearse.sh` 原样通过。

### 7.2 轻量 `qmt_fsroot.py`（约 280–420 行）

保持 `94a36e9c` 与 PR #227 (`a4381dbf`) 后活跃调用方（`import_csv.py` 与 `generate_training_sets.py`）所需的全部 11 个符号（`CloseFd`, `close_fd_or_note`, `open_root`, `open_regular_probe`, `parent_fd_under`, `split_components`, `split_relative_components`, `fsync_dir`, `NotARegularFileError`, `PathDisciplineError`, `PathEscapeError`）与 `BoundaryError`/`_close_or_note`，并完整保留调用方自持 fd、`O_DIRECTORY|O_NOFOLLOW` 遍历、`open_regular_probe` `O_NONBLOCK` FIFO 防挂起、`full_fsync`、`atomic_write_bytes` 与轻量 `acquire_lock`。移除同进程伪造令牌与多余锁仪式。

### 7.3 Plan 4c 业务/报告契约显式保留 vs. 退役表（12 态完全闭合枚举）

| 优先级 | Verdict | 退出码 | 报告写盘规则 | 判定谓词 |
| --- | --- | --- | --- | --- |
| 1 | `FAIL_DB_BOUNDARY` | `1` | **取锁前失败不覆写**旧报告；取锁后异常写报告并放锁 | 缺 `pilot_meta` 哨兵、`kline_pilot_app` 权限异常或无法取得 `PILOT_SESSION_LOCK_KEY` |
| 2 | `FAIL_STAGING_INTEGRITY` | `1` | 拿锁失败不覆写；拿锁后写报告并放锁 | 无法取 `.staging.lock`、`runs.source_verified != 1`、有 `copying`、`export_log.csv` 漂移或待导入股 CSV SHA-256 失配 |
| 3 | `FAIL_SOURCE_VERIFICATION` | `1` | 持有双锁写报告并放锁 | 传入了 `--source` 且实读三方校验 `sha_source == sha_staging == sha_sqlite`（含 `export_log.csv` 与在用个股）失败（绝不降级为未校验） |
| 4 | `FAIL_SET_CARDINALITY` | `1` | 持有双锁写报告并放锁 | 全库任一活跃股占 >1 条 `training_sets` 行，或存在不属于本次 staging 冻结池的 `training_sets` 行 |
| 5 | `FAIL_STALE_GENERATION` | `1` | 持有双锁写报告并放锁 | 库中活跃 `training_sets` 行的 `pilot_stock_source.(sha_1m, sha_daily)` 缺失或与本次 staging 实算不一致 |
| 6 | `FAIL_ARTIFACT_INVALID` | `1` | 持有双锁写报告并放锁 | 任一活跃 `training_sets` 行的输出文件缺失、字节/CRC32 不符或 §3.2 #1 全量 iOS 兼容校验失败 |
| 7 | `FAIL_FLOOR_UNREACHABLE` | `1` | 持有双锁写报告并放锁 | 按 `staging.sqlite3` `(market, universe_idx)` 升序两阶段消费时，某层池穷尽未能达 `floors` |
| 8 | `FAIL_POOL_EXHAUSTED` | `1` | 持有双锁写报告并放锁 | 三层地板已达，但三层全部穷尽仍未凑足 `target` |
| 9 | `FAIL_TARGET_MISMATCH` | `1` | 持有双锁写报告并放锁 | 消费结束时，持久化 `training_sets` 活跃总行数 `!= target` 或 distinct 股数 `!= target` |
| 10 | `SUCCESS_NON_SHIPPING` | `3` | 持有双锁写报告并放锁 | 1–6、9 全过，且使用了非默认 `--target`/`--floors` 门槛；报告明确置 **`ship_eligible: false`**、**`threshold_override`**，并在两条分支中**均显式如实写出 `source_verification`**（传入 `--source` 且三方核验完整通过时写 `'full'`，未传 `--source` 时写 `'partial'`；核验尚未完成时的 `RUNNING`/前置失败写 `'pending'`，`FAIL_SOURCE_VERIFICATION` 写 `'failed'`；优先于 row 11，对齐 4c `:850-864`） |
| 11 | `SUCCESS_UNVERIFIED_SOURCE` | `2` | 持有双锁写报告并放锁 | 门槛为默认（`target=100`, `{SH:30, SZ:40, BJ:8}`）、1–2 & 4–9 全过，且未传入 `--source` 复核原源（仅基于已封签 staging；`ship_eligible: false`） |
| 12 | `SUCCESS` | `0` | 持有双锁写报告并放锁 | 门槛为默认（`target=100`, `{SH:30, SZ:40, BJ:8}`）、1–9 全过且已传入 `--source` 完成全量三方哈希校验（唯一允许 **`ship_eligible: true`** 的终态；所有 `FAIL_*` 与 `RUNNING` 均强制 `ship_eligible: false`） |

- **保留 4c 关键行为**：每股独立 `random.Random(f"{seed}:{stock_code}")`、单股至多 1 组（仅调 `generate_one_training_set`）、不重推 `seed` 而直读 `staging.sqlite3` 冻结池；**退役** `output_path_diverged`、stderr 独占 `--reset-foreign` 一次性令牌礼仪、重复时间戳归档报告与 4a/4b 细粒度异常子码。

---

## 8. 现有消费者、全量迁移清单与持久化状态迁移

### 8.1 现有消费者与测试/工具脚本全量清单（基于代码扫描）

| 文件路径 | 现有耦合点 | 归属阶段与处理方案 |
| --- | --- | --- |
| `backend/kline_transform.py`、`import_csv.py`、`qmt_ingest.py` | 循环依赖解除与 FD 合并（`import_csv` 在 `94a36e9c` 用 8 符号、PR #227 后用 10 符号） | **P0 已完成（PR #227 `a4381dbf`）** |
| `backend/generate_training_sets.py` | `94a36e9c` 用 `qmt_fsroot` 4 符号，PR #227 后用 6 符号（含 `CloseFd`/`close_fd_or_note`） | **零改动**（`qmt_fsroot` 保持全部行为与签名兼容） |
| `backend/qmt_pool.py` & `backend/tests/test_qmt_pool.py` | `qmt_pool.py:17` 从 `qmt_manifest` 导入 `MARKETS`/`STOCK_CODE_RE`/`ManifestInvalidError`；`test_qmt_pool.py:207-217,470` 引用对应错误类 | **P1**：将 `MARKETS`/`STOCK_CODE_RE` 内聚到 `qmt_pool.py`（定义/迁移 `PoolDataError`）并同步更新 `test_qmt_pool.py` |
| `backend/tests/test_frozen_contract_texts.py` | `:34-36, 323-346` 读取 `qmt_pilot_db.py` 顶层 `CONTRACT_VERSION`（`1.17`，PR #242 更新） | **保持兼容**：P2 精简 `qmt_pilot_db.py` 时保留该顶层常量 |
| `backend/sql/migrations/0005_schema_version_fail_closed/rehearse.sh` | `:503, 530` 导入 `qmt_pilot_db` 的 `_BUSINESS_CATALOG_FINGERPRINT_SQL` 与 `CANONICAL_BUSINESS_CATALOG_SHA256` | **保持兼容**：P2 保留上述两常量在 `qmt_pilot_db.py` 且 Pilot 镜像锁定 `postgres:15.12` |
| `backend/tests/test_qmt_pilot_db.py`（含 `:5979` 模块加载期读 `pilot_cluster_schema.sql`）、`verify_pilot_db_lifecycle.py`、`verify_pilot_concurrency.py`、`verify_pilot_two_phase_create.py`、`_pilot_verify_harness.py`、`test_pilot_verify_harness.py`、`selfcheck_c1_mutation.sh` | 绑定 4a 共享集群 DDL、两阶段建库与集群标志表 | **P2**：随 `pilot_cluster_schema.sql` 一并退役清理，替换为面向真实 Docker `postgres:15.12` Pilot 容器的哨兵+角色+生命周期行为测试 |
| `tools/check_spec_consistency.py:258-334` | C12 AST 强校验 `PilotClusterBoundaryError` 类及 C13 `docs/` 日期/4a plan 门禁 | **P2**：移除 C12/C13 过期 4a/4b 静态契约门禁（被替代的历史 4a/4b/4c spec 文档**保留在树中不修改**，以继续兼容 C0/C1–C11） |
| `backend/tests/test_env_example_coverage.py:53-64, 250-260` | 环境变量键精确集合等式守卫（含 `QMT_VERIFY_*` / `DSN`） | **P2**：将 **`PILOT_DATABASE_URL` 与 `PILOT_ADMIN_DATABASE_URL` 明确归入 `OUT_OF_SCOPE_KEYS`**（使离线/破坏性试点凭据绝不进入在线部署 `.env.example`）；仅清理已失活的 `QMT_VERIFY_ALLOW_REMOTE` 与 `QMT_VERIFY_FORCE_CLEANUP`，**保留 `QMT_VERIFY_ALLOW_DESTRUCTIVE` 与 `DSN`** |
| `backend/scripts/verify_qmt_pg_chain.py`、`verify_repeatable_read_snapshot.py`、`verify_advisory_lock_reentrancy.py`、`backend/app/*.py`、`ios/` | 无 4a/4b 依赖（其中三个独立校验脚本继续消费 `QMT_VERIFY_ALLOW_DESTRUCTIVE` / `DSN`） | **零改动** |

### 8.2 持久化状态与零迁移事实依据

- **事实依据**：根据协调者对当前部署状态的确认，结合现网部署与重建记录（`backend/docker-compose.yml:94-95` 说明最初手工插入 3 行的方式，`docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md:305-309` 实测记录了 3 条升级后的 `training_sets` 行），当前个人 NAS 仅存该 3 条非 QMT 批量渠道训练组；PR #226 (`4b-S5`) 刚合入 `origin/main`，Plan 4c (`qmt_pilot`) 尚未开发上线。因此没有任何线上或 NAS 上的持久化 Plan 4a/4b staging 目录或共享集群试点数据库需要迁移。
- **本地防御**：如 §6.2 所述，任何开发机上残留 `fetch_manifest.json` / `.inflight.json` / `.staging_owner.json` 的目录一律 fail-closed 拒绝启动。

---

## 9. 增量实施路线、验证与回滚策略、及 P4 生产就绪规划

### 9.1 增量实施阶段（一阶段一 PR）

- **P0（已完成 — PR [#227](https://github.com/agateuu1234-bit/kline-trainer/pull/227) @ `a4381dbf`）**：拆分 `kline_transform.py` 消除 `import_csv <-> qmt_ingest` 循环依赖，合并 `qmt_fsroot.CloseFd`/`close_fd_or_note`。
- **P1（Fetch 与 SQLite Staging 替代）**：解除 `qmt_pool` 对 `qmt_manifest` 依赖 → 实现 `qmt_staging.py`（含 `DELETE` 模式、永久 `.staging_bootstrap.json`、同事务原子写入 `runs`+`run_universe` 分表）→ 重写精简 `qmt_fetch.py`（消除 PR #226 循环依赖）→ 退役 4b 模块与白盒 WAL 测试 → 以双向崩溃恢复、4 组恢复夹具（`.staging.lock`-only / 临时标记清理 / 布局补齐 / 已填充 staging 热与冷回滚日志崩溃恢复）、重试次数保留、空批补封签、引导前零写入预检 + 引导超额 fail-closed + 降额 `--max-bytes < committed_payload_bytes` 续传拒绝 + 方案一 CSV 载荷 `--max-bytes` 流式硬上限、正向 FS 白名单与 SMB 全脱敏行为测试替代。
- **P2（容器化隔离 Pilot PG 15.12 & 轻量 `qmt_fsroot`）**：新增 `docker-compose.pilot.yml`（`:5434` + `postgres:15.12` + `kline_pilot_app` 受限角色，撤销 `CREATE` 与 `TEMPORARY`）与 `pilot_schema.sql`（沿用 `pilot_meta` / `pilot_stock_source`）→ 减重 `qmt_pilot_db.py`（默认连 `kline_pilot_app`、显式 `--pilot-admin-dsn`/`PILOT_ADMIN_DATABASE_URL` 管理员重置）与 `qmt_fsroot.py` → 退役 4a 集群脚本并同步更新 `tools/check_spec_consistency.py` 与 `test_env_example_coverage.py`（`PILOT_DATABASE_URL` + `PILOT_ADMIN_DATABASE_URL` 归入 `OUT_OF_SCOPE_KEYS`）→ 在真实 Docker PG 验证哨兵、`kline_pilot_app` 权限边界、显式管理员重置与 `test_frozen_contract_texts.py` / `rehearse.sh` 兼容性。
- **P3（薄 `qmt_pilot` 编排器与 Publish Bundle 发布边界）**：实现 `qmt_pilot.py`（遵守 §7.1 锁/溯源写序、`RUNNING` 前置失效屏障与 §7.3 闭合 12 态裁决，含 `SUCCESS_NON_SHIPPING` 优先与 `ship_eligible`/`threshold_override` 契约）及 `publish_export.py` / `publish_import.py`（遵守 §3.2 iOS 全语义校验含 `lower <= end_global_index`、全祖先链 `full_fsync`、零覆盖与按 `new_items` 对账协议）→ 端到端集成测试（含 ZIP bomb/坏 `3m`/错 `end_global_index`/未知 `period` 拒绝夹具及真实 `docker compose` API HTTP 200 闭环）。

### 9.2 验证、集成测试与回滚策略

- **行为与集成测试替代原则**：不降低原有安全/持久性验证等级，用真实 SQLite+FS 崩溃测试、真实 Docker `postgres:15.12` 角色+哨兵测试、以及真实 Compose API 下载闭环替代绑定于旧 JSON WAL 内部实现的测试。
- **质量观察与回滚**：每个 PR 运行全量 `pytest`、AST 零环路检查与 `./scripts/quality-check.sh --python`；各阶段独立 PR 交付，可安全单 PR 回退。

### 9.3 独立的未来公网与 App Store 生产就绪任务清单（P4 — 显式边界之外）

1. **用户身份认证与授权（AuthN / AuthZ）**：Sign in with Apple / JWT 会话、替换现网无鉴权接口与租户配额隔离。
2. **传输加密与反向代理**：Caddy / Nginx TLS 自动化与强制 HTTPS、安全响应头。
3. **API 滥用防护与限流**：按用户/IP 对租约与下载路由限流及并发连接保护。
4. **公网多用户并发与流式优化**：PgBouncer 连接池调优、替换 `routes.py:81` 全量 `Path.read_bytes()` 为 `FileResponse` / 流式传输。
5. **联合备份与可观测性**：PostgreSQL 与 `TRAINING_SETS_DIR` ZIP 文件**一致性联合备份与恢复演练**、结构化日志、告警与磁盘监控。
6. **密钥管理**：生产凭据/签名密钥完全外置与轮换机制。
7. **大规模分发演进**：对象存储（S3/OSS/COS/GCS）预签名 URL + CDN 分发（配合 `file_path` 相对路径化）。
8. **CI/CD 镜像构建与多平台部署手册**：覆盖个人 NAS、GCP、阿里云、腾讯云与标准 Linux VPS 的统一运维文档。

---

## 10. 独立审阅记录（`review-routing` §5）

```text
Review: Replacement Architecture Spec (docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md)
Tier: L3
Reviewer requested: omp_review / openai-codex / gpt-6.2-sol / high (repository_read_only)
Runtime observed: providers=['openai-codex'], models=['gpt-6.2-sol'], tools=['read','grep','glob'], errors=[]
Reason: Core QMT offline/online replacement architecture, SQLite staging recovery, Pilot PG isolation, Publish Bundle boundary
Outcome: BLOCKED (Round 8 verdict: CHANGES_REQUIRED; hard limit 8/8 reached — NOT an independent L3 Spec PASS)
Rounds: 8 / 8 / 8
Failed invocations: 0
Fallback / escalation: none
Budget extensions: R4–R6 automatic per concrete blocker convergence; R7–R8 user-authorized +2 extension (Option 1 payload --max-bytes approved)
Unresolved blockers at Round 8 stop:
  - 2 localized §6.2 blockers (cold-journal cleanup guarantee; deferring marker-temp deletion in Branch A-journal) & 2 §6.2/§6.4 concerns (resume pre-lock vs post-reconcile cap order; common export_log copy/adopt -> runs+run_universe transaction)
User disposition (2026-12-03): Option A approved — apply all 4 Round 8 localized fixes directly into this spec, record the honest L3 BLOCKED ledger here without misreporting L3 PASS, and enforce full verification via L2-reviewed Implementation Plan + P1 real SQLite hot/cold journal crash tests + independent Pre-PR code review.
```

> **Round 8 后局部修补记录（按用户选项 A 授权合入，未再发起第 9 轮 L3 规格审阅）**：已在 §6.2 与 §6.4 中合入全部 4 处第 8 轮定位修补（① `Branch A-journal` 持锁确定性冷日志清理及夹具 #4 断言 `staging.sqlite3-journal` 不存在；② 延后 `.staging_bootstrap.json.*.tmp` 删除至 `staging_meta`/分支 C 校验通过之后并明确仅 SQLite 自身恢复会触及日志；③ 明确 `--max-bytes >= export_log_bytes` 作为续传前置快败子集例外；④ `committed/export_log.csv` 复制或接管双路汇合后统一在单事务插入 `runs` + `run_universe`）。
