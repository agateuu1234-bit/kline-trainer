# M0.1 Schema Versioning Contract（contract，frozen by Plan 1f）

> **Status**：frozen 2026-04-22（Plan 1f PR）。
>
> **权威来源**（spec `kline_trainer_modules_v1.4.md`）：
> - 主体条款：L133-157（v1.3 新增 / v1.4 拆分 bump 策略）
> - Bump 策略二分：L137-138 + L287-293（DAO reader 未知 state 处理）
> - 历史决议：L2407（R4-codex modify，缩小"journal state 增删均 bump 顶层"的适用范围）
> - Wave 0 交付验收项：L2097
> - CI assert 要求（未实施 / 登记未来强制点）：L2232
>
> 任何修改本文档需走 spec 更新 → 本文档同步 → codex:adversarial-review → CODEOWNERS approve（`.claude/workflow-rules.json` `trust_boundary_globs` + `codeowners_required_globs`）。

## 用途

本文件是 M0.1 schema 版本管理规则在 repo 内的**权威落地锚点**。

- spec `kline_trainer_modules_v1.4.md` §M0.1 是规范文本来源
- 本文件是 **Plan 2 B3**（PostgreSQL migration 实施者）/ **Plan 3 P4**（app.sqlite GRDB migration 实施者）/ **Plan 3 P3a**（训练组 SQLite reader 工厂）的强制引用对象
- 任何涉及 DDL 变更 / migration 文件新增 / CONTRACT_VERSION bump 的 PR 必须在描述里点名引用本文件相应章节
- 与 `docs/governance/m04-apperror-translation-gate.md`（M0.4 错误翻译 stub）形成 governance doc 体系：m04 管错误传播边界，m01 管 schema 版本边界

## CONTRACT_VERSION 矩阵

三套存储 + Swift 模型 + P2 journal states 共 5 个子版本维度，顶层 `CONTRACT_VERSION` 作总标识：

| 维度 | 当前版本 | 变更触发 bump 的条件 |
|---|---|---|
| `CONTRACT_VERSION`（顶层标识） | `"1.26"` | 跨系统或破坏性持久化变更 bump 联动；P2 本地 journal state 的**兼容新增**不联动 |
| PostgreSQL schema（`schema.sql` migration id） | `0011_sync_state_stream` | 任何 PostgreSQL DDL 变更（含加列）；联动顶层 |
| 训练组 SQLite `PRAGMA user_version` | `3` | 训练组 schema **结构变更，或字段语义变更导致新旧产物互不可读**；联动顶层 |
| app.sqlite GRDB migration | `0014_v1.26_versioned_ledger` | app.sqlite DDL / 新表 / **DML 数据清理 migration**（v1.4 新增：删除 v1.3 残留 `state='leased'` journal 行）；联动顶层 |
| Swift 模型版本（`M0.3`） | `1.7` | Codable 字段 / 枚举 case 变更；联动顶层 |
| `P2 journal states` enum | `v2` | 删除 / 改 raw value / 改既有语义 / 改恢复扫描集 → bump 顶层；仅追加本地中间态 → 只 bump 本子版本，reader 须显式处理未知 state |

> **bump 记录（2026-05-25，Wave 1 顺位 8 E2）**：顶层 `CONTRACT_VERSION` `"1.4"` → `"1.5"`。触发 = E2 PositionManager typed throwing `init(from:)` 把 `position_data` 列从"任何字节"收紧为"合法否则拒收"，命中 §Bump 策略 **A 类"改既有语义"**。**无 DDL 变更**（`position_data` 仍 `TEXT NOT NULL`，收紧属 reader 侧语义），故仅 bump 顶层标识，三套存储 sub-version（PostgreSQL/训练组/app.sqlite）不变、不新增 migration 文件。详见 `kline_trainer_plan_v1.5.md` §4.2.7。

> **bump 记录（2026-06-22，RFC-A 顺位 3）**：顶层 `CONTRACT_VERSION` `"1.6"` → `"1.7"`。触发 = A 类「改既有语义」：`settings.total_capital` 语义从「配置起始本金」改为「权威滚动当前资金」+ reset 改为保留记录 + migration `0005`（app.sqlite DML 数据 migration，user_version 2→3）。无表结构变更（settings KV 键已存在）。同 E2 1.4→1.5「reader 侧改既有语义」先例。注：`"1.5"` → `"1.6"` 的 bump 由前序 RFC-A Task 8（TradeEngine 股数化语义变更）落地，矩阵 cell 此前 stale 为 `"1.5"`，本次同步校正至 `"1.7"`。详见 `docs/superpowers/specs/2026-06-22-trade-position-capital-design.md` §11。

> **bump 记录（2026-07-18，QMT 数据接入 Plan 2a）**：顶层 `CONTRACT_VERSION` `"1.11"` → `"1.12"`。触发 = A 类「影响 DDL / 改类型」：PostgreSQL migration `0004_qmt_price_double_and_coverage` —— (1) `klines.open/high/low/close` `DECIMAL(10,2)` → `DOUBLE PRECISION`（QMT 前复权为 float64，2 位截断会压塌老 K 线并丢复权精度）；(2) `training_sets.file_path` `VARCHAR(255)` → `TEXT`（绝对路径任意长）；(3) 新增 `stock_coverage` 表（D11 B1→B2 覆盖契约）。PG schema sub-version 同步 `0003_v1.3` → `0004_qmt_price_double_and_coverage`。**iOS reader 逻辑零改动**（`KLineCandle` 本就 `Double`、训练组 SQLite 本就 `REAL`，端到端浮点），仅版本常量 + 其测试随顶层 bump 改。`ticket_index` 列**保留、仅停止写入**（非删列——m01 禁 Wave 1+ 不可逆迁移）。详见 `docs/superpowers/specs/2026-07-06-qmt-data-ingestion-pilot-design.md` §4.3。
>
> **矩阵 stale 校正（同次）**：顶层 cell 此前 stale 为 `"1.7"`，实际代码已在本次之前被**三个** PR 连续 bump 至 `"1.11"` 而未同步本矩阵——#136 replay 续局 + 复盘可步进重演（`1.7`→`1.8`，commit `be737d0`）、#139 复盘完整重设计（`1.8`→`1.10`，**同一 squash PR 内两步**，commit `b016bac`）、#140 划线工具 P1a 契约地基（`1.10`→`1.11`，commit `96d2ac4`）。本次一并校正到 `"1.12"`（含本次 bump）。同 2026-06-22 记录里「cell 此前 stale 为 `1.5`」的先例处理方式。
>
> 注：#132 RFC-A（`1.6`→`1.7`，commit `8b7a6c2`）**不属于**本段 catch-up 区间——它即上一条 2026-06-22 记录所记的那次 bump，此处不重复计入。

> **bump 记录（2026-08-13，划线本局默认样式持久化）**：顶层 `CONTRACT_VERSION` `"1.12"` → `"1.13"`。触发 = A 类「影响 DDL」：app.sqlite migration `0010_v1.13_drawing_default_style` —— `pending_training` / `pending_replay` 两张表各新增一个可空 TEXT 列 `drawing_default_style`（JSON 编码的画线本局默认样式），`user_version` 7 → 8。同时命中「Codable 字段变更；联动顶层」：`PendingTraining` / `PendingReplay` 各新增一个 Codable 存储属性，Swift 模型版本 `1.3` → `1.4`。PostgreSQL schema / 训练组 SQLite 均未变（本片是纯 app.sqlite 本地持久化，无跨系统字段）。详见 `docs/superpowers/specs/2026-08-13-drawing-session-default-persistence-design.md` §3.4（D97）。

> **bump 记录（2026-09-07，训练组时间戳语义订正 · 切片一 P3c）**：顶层 `CONTRACT_VERSION` `"1.13"` → `"1.14"`。触发 = A 类**两条同时命中**：「改既有语义」（`end_global_index` 由「一律按下一根开盘反算」改为「按每周期 `datetime` 标注语义分流后反算」，非 `3m` 周期**允许重复**）+「跨系统契约字段调整」（该列是后端产物与 App 读取端共享的字段）。**无结构性 DDL 变更**（表 / 列 / 类型 / 约束逐列相同；`training_set_schema_v1.sql` 仅 `PRAGMA user_version` 一行由 `1` 改 `2`），先例 = 2026-05-25 E2「无 DDL 的读取端语义收紧照样 bump 顶层」（`"1.4"` → `"1.5"`）。⚠️ **与 E2 的不同**：E2 是「无 DDL ⇒ 三套 sub-version 全不动」，本次是「无结构性 DDL，**但**训练组 sub-version 必须动」—— 因为本次的判据是**新旧产物能否互读**，不是**列有没有变**。三套 sub-version 里**只有训练组 SQLite 同步 `1` → `2`**；PostgreSQL schema、app.sqlite GRDB migration、Swift 模型版本、P2 journal states **均不变**。
>
> ⚠️ **`1.14` 是一个有意的过渡态**：产物已是第 2 代，而 **App 读取端仍钉在第 1 代**（`DownloadAcceptanceRunner.swift` 的 `TRAINING_SET_SCHEMA_VERSION = 1`、`TrainingSessionCoordinator.swift` 写死的 `expectedSchemaVersion: 1` —— 本片一行未改）。⇒ **切片二必须再 bump 一次顶层**（⚠️ **不得与 `1.14` 共号**。⛔ **`1.15` 已被 TS1-R1 用掉**（2026-10-07，`schema_version` 去默认值，见下方 bump 记录）—— 原文这里写的「若期间没有别的 PR 动过顶层号，那就是 `"1.15"`」**已不再成立**，正是它自己警告过的「这个数不是无条件的」那种情形。切片二的号以**它落地时的实际顶层号**为准，⛔ 不要在这里再写一个具体数字）：`1.14` = 「产物已升第 2 代、App 尚不支持」。若切片二不再 bump，「读不了库存的中间态 App」与「能读的完成态 App」会共用 `1.14`，跨语言一致性守卫在两种状态下都绿，这个标识就失去兼容性与回滚审计的意义。
>
> ⚠️ **连带后果**：`backend/qmt_pilot_db.py` 的闸 1 逐字比对 `pilot_meta` 里的 `contract_version`，bump 后**任何带 `"1.13"` 的既有 QMT pilot 库都会被拒**（抛 `schema_fingerprint_mismatch`，提示用 `--reset` 重建）。当前 4b 的 `qmt_fetch.py` 仍零实现、pilot 出货链未投产，风险低。详见 `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md` §3.3。

> **bump 记录（2026-10-07，TS1-R1 `schema_version` 去默认值）**：顶层 `CONTRACT_VERSION` `"1.14"` → `"1.15"`。触发 = A 类「影响 DDL / 改既有语义」：PostgreSQL migration `0005_schema_version_fail_closed` —— `training_sets.schema_version` 去掉 `DEFAULT 1`、**保留** `NOT NULL`，并加一条列注释说明「刻意不设默认值」。语义变更在**写入端**：此前漏填该列的 `INSERT` 被 PostgreSQL 静默补成 1（第 2 代产物被标成第 1 代，写入方毫无察觉），此后当场报 `violates not-null constraint`（fail-closed）。PG schema sub-version 同步 `0004_qmt_price_double_and_coverage` → `0005_schema_version_fail_closed`。
>
> 三套 sub-version 里**只有 PostgreSQL schema 动**；训练组 SQLite `PRAGMA user_version`、app.sqlite GRDB migration、Swift 模型版本、P2 journal states **均不变**。**iOS reader 逻辑零改动**（本片不动 `TrainingSessionCoordinator.swift` 的 `expectedSchemaVersion: 1` 与 `DownloadAcceptanceRunner.swift` 的 `TRAINING_SET_SCHEMA_VERSION = 1` —— 那是设计好的过渡态，属切片二），仅版本常量 + 其测试随顶层 bump 改（Swift 侧 4 处：`Models.swift:7` 常量、`ModelsTests.swift:8` 与 `RenderStateBuilderTests.swift:1260` 两条断言、同文件 `:1238` 的**测试名**）。
>
> ⚠️ **本次把 `1.15` 用掉了**。上一条记录（2026-09-07）写「切片二若期间没有别的 PR 动过顶层号，那就是 `"1.15"`」—— 本片就是那个「别的 PR」，故该句已订正。切片二的号以它落地时的实际顶层号为准。
>
> ⚠️ **连带后果**：`backend/qmt_pilot_db.py` 的闸 1 逐字比对 `pilot_meta` 里的 `contract_version`，bump 后**任何带 `"1.14"` 的既有 QMT pilot 库都会被拒**（抛 `schema_fingerprint_mismatch`，提示用 `--reset` 重建）。当前 4b 的 `qmt_fetch.py` 仍零实现、pilot 出货链未投产，风险低。
>
> ⚠️ **另两处快照随 `schema.sql` 的字节一起重算**（不是版本号，但同一次改动的连带项）：P6b 硬门文件 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 的头注释 md5（`2e4b074d…` → `b573b453…`）与 `training_sets.schema_version` 默认值格；模块常量 `CANONICAL_SCHEMA_SHA256`（`schema.sql` 字节 sha256，`02c47d43…` → `b3ad4284…`，`create_pilot_database` 在任何副作用之前硬比对它）与 `CANONICAL_BUSINESS_CATALOG_SHA256`（活目录指纹，`e5a87293…` → `0e3f46f4…`，由 `0005/rehearse.sh` 的 Part 4 在真 PostgreSQL 15.12 上重新生成并三方对齐）。
>
> ⚠️ **本片不碰 NAS 部署手册**（范围缩减，见计划文档）：「怎么在 NAS 上应用这个迁移」整套写在 `backend/sql/migrations/0005_schema_version_fail_closed/README.md` 里。
>
> 详见 `docs/superpowers/specs/2026-10-06-ts1r1-schema-version-fail-closed-design.md`。

> **bump 记录（2026-12-02，训练组 ↔ App 契约对齐 · 切片二）**：顶层 `CONTRACT_VERSION` `"1.15"` → `"1.16"`。触发 = A 类「改既有语义 / 跨系统收敛」：App 读取侧 `TRAINING_SET_SCHEMA_VERSION` 由 `1` 升至 `2`（`DownloadAcceptanceRunner.swift` / `TrainingSessionCoordinator.swift`），`DefaultZipExtractor` 放宽至 `.sqlite`/`.db`，双读取器仅 `.m3` 保留 `endGlobalIndex` 严格递增、其它周期改为上界精确反算 + 下界校验并允许重复，`PartialAggregateCandle` / `RenderStateBuilder` / `MarkersLayout` / `PanLinkage` 全链路按 §2.1/§2.2 覆盖语义收敛；去除切片一过渡态标注。无 DDL 变更，三套存储 sub-version（PG `0005`、训练组 `2`、app.sqlite `0010`）与 Swift 模型 `1.4` 均不变。
>
> ⚠️ **连带后果**：`backend/qmt_pilot_db.py` 已同步 `CONTRACT_VERSION = "1.16"`；任何带 `"1.15"` 的既有 QMT pilot 库在闸 1 比对中将被拒（4b `qmt_fetch.py` 未投产）。详见 `docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md`。

> **bump 记录（2026-12-03，`training_sets.file_path` 相对文件名统一）**：顶层 `CONTRACT_VERSION` `"1.16"` → `"1.17"`。触发 = A 类「改既有语义 / 影响 DDL」：PostgreSQL migration `0006_training_sets_relative_file_path` 为 `training_sets` 新增 `ck_training_sets_file_path_relative` CHECK 约束与列注释，并将 `training_sets.file_path` 写入与消费语义统一为相对训练组根目录的单层规范 `.zip` 文件名（例如 `000001.SZ_1756656000.zip`）。三套存储 sub-version 中**仅 PostgreSQL schema** 同步 `0005_schema_version_fail_closed` → `0006_training_sets_relative_file_path`；训练组 SQLite `PRAGMA user_version`（`2`）、app.sqlite GRDB migration（`0010_v1.13_drawing_default_style`）、Swift 模型版本（`1.4`）与 `P2 journal states`（`v2`）均不变。
>
> ⚠️ **QMT Pilot 数据库兼容性影响**：因同步更新了 `backend/qmt_pilot_db.py` 中的 `CONTRACT_VERSION`（`"1.16"` → `"1.17"`）、`CANONICAL_SCHEMA_SHA256`（`b3ad4284…` → `050b9f72…`）及 `CANONICAL_BUSINESS_CATALOG_SHA256`（`0e3f46f4…` → `c0918b47…`），以及 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`（头注释 md5 `b573b453…` → `e2a64237…`，校验总计 63 项），此前版本创建的既有 QMT pilot 数据库会在 `backend/qmt_pilot_db.py:2271-2277` 闸 1 因 schema SHA 与 `contract_version` 均不匹配而 fail-closed 拒绝复用（`schema_fingerprint_mismatch`）；恢复须另行经人工授权执行 `--reset` 重建，本 PR 严禁擅自重置任何 pilot 库状态。详见 `docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md`。

> **bump 记录（2026-12-05，资金轮次与战绩存档 Training Epoch / Capital Ledger Archive）**：顶层 `CONTRACT_VERSION` `"1.17"` → `"1.18"`。触发 = A 类「影响 DDL / 改既有语义 / Codable 变更」：app.sqlite migration `0011_v1.18_training_epochs`（`user_version` 8 → 9）新增 `training_epochs` 与 `training_epoch_sequence`，为 `training_records` / `pending_training` 增列 `epoch_id` / `epoch_revision`，按 `1e-6` 链校与 3 分支算法平滑归档既有记录并保护首次开局前 `settings.total_capital` 缺失判据；Swift 模型版本 `1.4` → `1.5`（`TrainingEpoch*` Codable 模型，及 `TrainingRecord` / `PendingTraining` 兼容新增可选 Codable 字段 `epochId` / `epochRevision`）。PostgreSQL schema（`0006`）、训练组 SQLite `PRAGMA user_version`（`2`）及 `P2 journal states`（`v2`）均不变。
>
> ⚠️ **连带后果**：`backend/qmt_pilot_db.py` 已同步 `CONTRACT_VERSION = "1.18"`，`backend/publish_export.py` 与 `backend/publish_manifest.py` 采取显式 fail-closed 切换策略，拒绝 `"1.17"` 及更早版本的 pilot report 与 publish bundle；升级运维按「先升后端脚本 → 重出并发布 `"1.18"` bundle → 再发布 `"1.18"` App」顺序执行。详见 `docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md`。

> **过渡记录（2026-12-05，轨道 C · C1 训练包 v3 `1m` 原子底座 & 9 周期升级）**：
> ⚠️ 2026-12 轨道 C C1 起：产物已第 3 代（1m 原子轴 / 9 周期），按并行隔离协议暂不触发矩阵中「联动顶层 CONTRACT_VERSION」规则 —— **App 侧仍为 2 且 `CONTRACT_VERSION` 保持 `"1.18"`**，直到轨道 A `A3（v3-iOS）` 落地后统一收敛为 `3` 与 `"1.19"`。
> 触发 = `generate_training_sets.py` / `qmt_resample.py` / `qmt_ingest.py` / `training_set_validate.py` 将训练组最小原子周期从 `3m` 扩展至 `1m` 并扩展为 9 周期（`monthly / weekly / daily / 60m / 30m / 15m / 5m / 3m / 1m`），`backend/sql/training_set_schema_v1.sql` 与 `SCHEMA_VERSION` 升为 `3`（`PRAGMA user_version = 3`），新增 v3 跨端契约样例 `tests/contract-fixtures/training-set/999003.SZ_1774972800.zip` 并只读保留历史 v2 `999002.SZ_1774972800.zip`；`ios/**`、`backend/app/*.py` 与 `backend/sql/schema.sql` 均保持零改动。详见 `docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md`。

> **bump 记录（2026-12-06，轨道 C · C1.5 `v3-iOS` 9 周期全周期引擎与双端 Contract 1.19 收敛）**：顶层 `CONTRACT_VERSION` `"1.18"` → `"1.19"`。触发 = A 类「跨系统契约字段与语义升级 / 影响 DDL / 枚举与模型变更」：App 读取侧首选版本 `TRAINING_SET_SCHEMA_VERSION` 由 `2` 升至 `3` 并通过 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]` 保持对历史 v2 缓存双版本兼容；`Period` 扩展至 9 周期（`.m1`/`.m5`/`.m30`）；引擎原子时钟泛化为优先 `.m1`（v3）、兼容 `.m3`（v2）；app.sqlite GRDB migration 新增 `0012_v1.19_trainingset_clock`（`user_version` 9 → 10，为 `training_records` / `pending_training` / `pending_replay` 添加 `training_set_schema_version NOT NULL DEFAULT 2` 实现代际隔离与精确时钟归一化）；Swift 模型版本 `M0.3` `1.5` → `1.6`；后端 `backend/qmt_pilot_db.py`、`publish_manifest.py`、`publish_export.py` 同步收敛至 `"1.19"`（`999002.SZ` 与 `999003.SZ` 双夹具跨端闭环通过）。PostgreSQL schema（`0006`）与训练组 SQLite（`3`）及 `P2 journal states`（`v2`）均不变。详见 `docs/superpowers/specs/2026-12-06-ios-v3-1m-9periods-design.md`。

> **bump 记录（2026-12-13，P0-2 后端云就绪基建：多租户 `user_training_sets` 与 OpenAPI 1.5）**：顶层 `CONTRACT_VERSION` `"1.19"` → `"1.20"`。触发 = A 类「影响 DDL / 改 OpenAPI」：PostgreSQL migration `0007_multi_tenant_user_training_sets` 新增稀疏多租户租约表 `public.user_training_sets`（`PK (user_id, training_set_id)`、`FK ON DELETE RESTRICT`、4 条 `CHECK` 约束与 3 条索引；按 Wave 1+ 禁删列约束保留 `public.training_sets` 历史租约列结构并将运行时租约状态单点切换至 `user_training_sets`），并同步将 `backend/openapi.yaml` 演进至 `1.5`（`POST /training-sets/meta` 主入口、`lease_id` 归属校验、Bearer/compat 边界与 `/healthz` + `/readyz` 探针）。三套存储子版本中**仅 PostgreSQL schema** 同步 `0006_training_sets_relative_file_path` → `0007_multi_tenant_user_training_sets`；训练组 SQLite `PRAGMA user_version`（`3`）、app.sqlite GRDB migration（`0012_v1.19_trainingset_clock`）、Swift 模型版本（`1.6`）与 `P2 journal states`（`v2`）均不变。按 M0.1 方案 B 受控同步全部 `CONTRACT_VERSION` 常量与直接测试守卫，不改动 iOS UI、业务逻辑、网络行为或 Catalyst 基线；现网已安装 `"1.19"` iOS App 在内网 `AUTH_MODE=legacy_compat` 下零改动持续前向兼容，QMT Pilot 5 表目录指纹 `CANONICAL_BUSINESS_CATALOG_SHA256`（`d46b2757…`）与 P6b 81 项门禁（`schema.sql` md5 `73c6757b…`）同步更新并 fail-closed 切代。详见 `docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md`。

> **bump 记录（2026-12-14，WP-B1 纯后端基础账号核心与 OpenAPI 1.6）**：顶层 `CONTRACT_VERSION` `"1.20"` → `"1.21"`。触发 = A 类「影响 DDL / 改 OpenAPI」：PostgreSQL migration `0008_auth_core` 新增 `public.users` 与 `public.refresh_tokens` 两表（0 新序列），配套有界 stdlib `scrypt` 准入池、HS256 Access / Refresh 族轮换与复用吊销、原子 `DELETE /auth/account` 及 `backend/openapi.yaml` `1.6`。三套存储子版本中**仅 PostgreSQL schema** 同步 `0007_multi_tenant_user_training_sets` → `0008_auth_core`；训练组 SQLite `PRAGMA user_version`（`3`）、app.sqlite GRDB migration（`0012_v1.19_trainingset_clock`）、Swift 模型版本（`1.6`）与 `P2 journal states`（`v2`）均不变。按 M0.1 方案 B 受控同步全部 `CONTRACT_VERSION` 常量与 7 个允许列表内的 iOS 契约测试文件，不改动 iOS UI、渲染、画线、引擎、Catalyst 基线或 `project.pbxproj`；QMT Pilot 7 表目录指纹 `CANONICAL_BUSINESS_CATALOG_SHA256`（`e8ebb6f3…`）与 P6b 116 项门禁（`schema.sql` md5 `9e69ff48…`）同步更新。**注**：Cloud / NAS 部署与运维手册改造（`WP-B5`）尚未交付，现网发布参考源仍固定为合并提交 `9c6069c9`。详见 `docs/superpowers/specs/2026-12-14-wp-b1-auth-core-design.md`。

> **bump 记录（2026-12-14，WP-B2 纯后端 Sign in with Apple 与加密吊销 Outbox 与 OpenAPI 1.7）**：顶层 `CONTRACT_VERSION` `"1.21"` → `"1.22"`。触发 = A 类「影响 DDL / 改 OpenAPI」：PostgreSQL migration `0009_apple_auth_and_outbox` 放宽 `public.users.email` / `password_hash` 可空性、新增 `public.is_valid_apple_revocation_credentials(jsonb)`、`public.user_identities`（含 1 个属主序列 `public.user_identities_id_seq`）、`public.apple_auth_challenges` 与 `public.apple_revocation_outbox` 三表，配套 RS256 JWKS 验签、单 Origin HTTPS 客户端、密码验证绑定与持久化 AES-256-GCM 吊销 Outbox 及 `backend/openapi.yaml` `1.7`。三套存储子版本中**仅 PostgreSQL schema** 同步 `0008_auth_core` → `0009_apple_auth_and_outbox`；训练组 SQLite `PRAGMA user_version`（`3`）、app.sqlite GRDB migration（`0012_v1.19_trainingset_clock`）、Swift 模型版本（`1.6`）与 `P2 journal states`（`v2`）均不变。按 M0.1 方案 B 受控同步全部 `CONTRACT_VERSION` 常量与 7 个允许列表内的 iOS 契约测试文件，不改动 iOS UI、渲染、画线、引擎、Catalyst 基线或 `project.pbxproj`；QMT Pilot 10 表目录指纹 `CANONICAL_BUSINESS_CATALOG_SHA256`（`e63e128f…`）与 P6b 179 项门禁（`schema.sql` md5 `8245613b…`）同步更新。详见 `docs/superpowers/specs/2026-12-14-wp-b2-apple-auth-and-outbox-design.md`。
>
> **bump 记录（2026-12-15，WP-B3 跨设备同步 A 路已结算不可变增量流与 OpenAPI 1.8）**：顶层 `CONTRACT_VERSION` `"1.22"` → `"1.23"`。触发 = A 类「影响 DDL / 改 OpenAPI」：PostgreSQL migration `0010_sync_settled_stream` 为 `public.users` 新增 8 个 A 路 O(1) 配额与水位列及 2 条约束（`ck_users_sync_settled_nonneg`、`ck_users_sync_epochs_total_ge_live`）、新增 1 个独立序列 `public.sync_settled_seq` 与 4 张业务表（`public.sync_training_epochs`、`public.sync_training_records`、`public.sync_trade_operations`、`public.sync_deleted_identities`），配套 `POST /sync/settled/push`、`GET /sync/settled/pull`、2 MiB ASGI 请求体保护、删号级联清理与 `backend/openapi.yaml` `1.8`。三套存储子版本中**仅 PostgreSQL schema** 同步 `0009_apple_auth_and_outbox` → `0010_sync_settled_stream`；训练组 SQLite `PRAGMA user_version`（`3`）、app.sqlite GRDB migration（`0012_v1.19_trainingset_clock`）、Swift 模型版本（`1.6`）与 `P2 journal states`（`v2`）均不变。按 M0.1 方案 B 受控同步全部 `CONTRACT_VERSION` 常量与 7 个允许列表内的 iOS 契约测试文件，不改动 iOS UI、渲染、画线、引擎、Catalyst 基线或 `project.pbxproj`；QMT Pilot 14 表+4 序列目录指纹 `CANONICAL_BUSINESS_CATALOG_SHA256`（`bfb467b3…`）与 P6b 277 项门禁（`schema.sql` md5 `5fb8fe1e…`）同步更新。详见 `docs/superpowers/specs/2026-12-15-wp-b3-sync-settled-stream-design.md`。
>
> **bump 记录（2026-12-15，WP-B4 跨设备同步 B 路可变状态流与 OpenAPI 1.9）**：顶层 `CONTRACT_VERSION` `"1.23"` → `"1.24"`。触发 = A 类「影响 DDL / 改 OpenAPI」：PostgreSQL migration `0011_sync_state_stream` 为 `public.users` 新增 3 个 B 路列（`sync_live_review_archives`、`sync_total_review_archives`、`state_seq_watermark`）及 2 条约束（`ck_users_sync_state_nonneg`、`ck_users_sync_archives_total_ge_live`）、新增 1 个独立序列 `public.sync_state_seq` 与 3 张业务表（`public.sync_user_settings`、`public.sync_review_archives`、`public.sync_pending_states`），配套 `GET /sync/state` 与 `PUT /sync/state/{settings,review-archives/{archive_id},pending/{slot}}`、`LossyDrawingArray`/`ReviewArchiveWrapper` 保真载体、乐观锁 `409` 最新快照、A 路级联删 B 路状态、A/B 跨流一致切面水位与 `backend/openapi.yaml` `1.9`。三套存储子版本中**仅 PostgreSQL schema** 同步 `0010_sync_settled_stream` → `0011_sync_state_stream`；训练组 SQLite `PRAGMA user_version`（`3`）、app.sqlite GRDB migration（`0012_v1.19_trainingset_clock`）、Swift 模型版本（`1.6`）与 `P2 journal states`（`v2`）均不变。按 M0.1 方案 B 受控同步全部 `CONTRACT_VERSION` 常量与 7 个允许列表内的 iOS 契约测试文件，不改动 iOS UI、渲染、画线、引擎、Catalyst 基线或 `project.pbxproj`；QMT Pilot 17 表+5 序列目录指纹 `CANONICAL_BUSINESS_CATALOG_SHA256`（`0a223903…`）与 P6b 332 项门禁（`schema.sql` md5 `cf73b3d7…`）同步更新。详见 `docs/superpowers/specs/2026-12-15-wp-b4-sync-state-stream-design.md`。
>
> **bump 记录（2026-12-18，WP-A10 不可变训练组缓存与持久发布清单）**：顶层 `CONTRACT_VERSION` `"1.24"` → `"1.25"`。触发 = A 类「影响 DDL」：app.sqlite GRDB additive migration `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version` `10` → `11`）新增 `cache_objects`（64 位字节 SHA-256 物理对象身份）与 `cache_bindings`（逻辑绑定与 `legacy_unbound` 回填，去 512 行表上限），并为 `download_acceptance_journal` 追加 3 个可空列（`content_sha256`、`logical_filename`、`schema_version`）。三套存储子版本中**仅 app.sqlite GRDB migration** 同步 `0012_v1.19_trainingset_clock` → `0013_v1.25_immutable_cache_manifest`；PostgreSQL schema（`0011_sync_state_stream`）、训练组 SQLite `PRAGMA user_version`（`3`）、Swift Codable 模型版本（`M0.3 = 1.6`）、`P2 journal states`（`v2`）及 REST/OpenAPI（`1.9`）均不变。详见 `docs/superpowers/specs/2026-12-18-wp-a10-immutable-cache-design.md`。

> **bump 记录（2026-12-18，WP-A10-VersionedLedger 精确版本化结算账本）**：顶层 `CONTRACT_VERSION` `"1.25"` → `"1.26"`。触发 = A 类「影响 DDL / 改既有语义 / Codable 字段变更 / 跨系统契约扩展」：app.sqlite GRDB additive migration `0014_v1.26_versioned_ledger`（`PRAGMA user_version` `11` → `12`）为 `training_records` 新增 `closing_cash` / `writer_version` / `epoch_revision` / `settlement_request_digest`、为 `pending_training` 新增 `writer_version`、为 `pending_replay` 新增 `writer_version` / `replay_session_key` 并附严格成对与身份触发器（零历史回填）；Swift Codable 模型版本 `M0.3` `1.6` → `1.7`（`TrainingRecord`、`PendingTraining`、`PendingReplay` 兼容新增可选字段）；REST/OpenAPI 演进至 `1.10`（B3/B4 选择性省略旧行 `None` 新字段）。PostgreSQL schema（`0011_sync_state_stream`）、训练组 SQLite `PRAGMA user_version`（`3`）及 `P2 journal states`（`v2`）均不变。详见 `docs/superpowers/specs/2026-12-18-wp-a10-versioned-ledger-design.md`。

**存储表位 速查**（spec L129-131）：

| 存储 | 位置 | Schema 文件 |
|---|---|---|
| PostgreSQL | NAS（`backend/sql/schema.sql`） | `backend/sql/schema.sql` |
| 训练组 SQLite | 各 `.zip` 内部 | `backend/sql/training_set_schema_v1.sql` |
| app.sqlite | iOS 沙盒（GRDB 管理） | `ios/sql/app_schema_v1.sql` |

## Bump 策略（破坏性 vs 本地兼容）

Bump 策略**分两类**（spec v1.4 修订，L137-138）：

### A. 必须 bump 顶层 `CONTRACT_VERSION`（破坏性 / 跨系统变更）

触发条件（满足任一即必须联动 bump）：
- 删 state / 改 raw value / 改既有语义
- 改恢复扫描集（`retryPendingConfirmations` 扫的 state 集合变更）
- 影响 DDL（新增 / 删除列、改类型、改约束等任何 PostgreSQL / app.sqlite / 训练组 SQLite schema 变更）
- 改 OpenAPI（REST API 契约变更）
- 任何跨系统契约字段调整

### B. 只 bump 子版本，不联动顶层（本地兼容新增）

触发条件（**全部**满足才适用）：
- 仅追加本地中间态（P2 journal 等）
- raw value 追加
- 既有 state 语义不变
- DDL 不变
- 不改恢复扫描集
- 不跨 REST 传输

**前提条件**（否则不适用本条例外）：
- DAO / reader 对未知 state 显式处理（fail-closed 或忽略策略文档化）

### DAO reader 对未知 state 的处理（与 B 类 bump 策略配套，spec L287-293）

- `AcceptanceJournalDAO.listByState(_:)` / `listScanTargets()` 读取时若遇到**当前 enum 未定义**的 raw value（跨版本向前读 / 回滚后读新版本写入的行等），采用"**fail-safe 忽略**"策略：
  - 记 warning 日志（状态名、training_set_id、lease_id）
  - 该行**不进入任何恢复扫描集**（不重试 confirm、不清理本地文件）
  - 留待用户手动运维或下次版本 migration 处理
- Swift 实现提示：`P2JournalState.init(rawValue:)` 返回 `nil` 时 DAO 将该行映射为内部 `UnknownJournalRow` 类型（不对外暴露到 `AcceptanceJournalRow.state`），`listBy*` API 过滤掉该类行

## Migration Rollback 规则

三套存储的 rollback owner + 规则（spec L151-157）：

| 范围 | 规则 | Owner |
|---|---|---|
| PostgreSQL `schema.sql` | 每个 migration 提供 `forward.sql` + `rollback.sql` 或显式标注"不可逆（列/表删除）"——不可逆项不允许放进 Wave 1+ 的 migration | **B3** |
| app.sqlite GRDB migration | 每个 migration 写在 `DatabaseMigrator` 中；rollback 通过新增反向 migration 实现（GRDB 不原生支持 down）；删列 / 删表需新 migration id | **P4** |
| 训练组 SQLite | **不 rollback**；增字段就 bump `PRAGMA user_version`，旧 version reader 直接拒收（抛 `AppError.trainingSet(.versionMismatch)`） | **M0.1 策略 / P3a Factory 执行**（runtime 拒收） |

## 应用范围（哪个模块 PR 必须引用本文件）

| Plan | 模块 | 引用本文件 | 备注 |
|---|---|---|---|
| Plan 2 | B1 import_csv | 否 | 不新增 DDL / 不改 schema |
| Plan 2 | B2 generate_training_sets | 否 | 只读 schema；但若需改 `training_sets` 写入字段语义，触发 A 类 bump 必须引用 |
| Plan 2 | **B3 FastAPI 服务 + migration owner** | ✅ **强制** | 所有 `backend/sql/migrations/` 下 migration 文件对（forward/rollback）必须符合本契约 A/B 类 bump 规则 |
| Plan 2 | B4 调度器 | 否 | 不改 schema |
| Plan 3 | F1 Models | 否 | Swift 模型 Codable 字段由 M0.3 契约管（见 `ios/Contracts/`），但若改模型字段触发 A 类 bump 必须引用本文件 |
| Plan 3 | P2 DownloadAcceptanceRunner | ✅（间接） | P2 journal states enum 的 bump 策略由本文件规定；journal DAO 未知 state 处理规则由本文件规定 |
| Plan 3 | **P3a TrainingSetDBFactory** | ✅ **强制** | 训练组 SQLite reader 工厂：打开 `.zip` 后 `PRAGMA user_version` 校验 + 版本不匹配抛 `AppError.trainingSet(.versionMismatch)` |
| Plan 3 | P3b TrainingSetReader | 否 | 只读，版本检查由 P3a Factory 在打开时完成 |
| Plan 3 | **P4 AppDB** | ✅ **强制** | GRDB `DatabaseMigrator` 注册所有 migration；`0003_v1.4_purge_leased` 按本文件要求在启动时强制执行；含 `AcceptanceJournalDAO`（见 m04 gate stub + 未来 Plan 1g M0.5 Sendable 要求） |
| Plan 3 | P5 CacheManager | 否 | 无 schema |
| Plan 3 | P6 SettingsStore | 否 | 无 schema |

## 未来强制点（Plan 1f 不实施，登记 backlog）

以下增量在 Plan 1f scope **之外**，但作为 spec 长期 governance 目标登记：

- [ ] **CI assert：`CONTRACT_VERSION` 常量与本文件矩阵同步**（spec L2232，v1.3 要求）：需先等 Plan 2 B3 在 Python 侧定义 `CONTRACT_VERSION` 常量（值同本矩阵顶层，当前 `"1.5"`；或 `kline_trainer/version.py`）且 Plan 3 F1 / P4 在 Swift 侧定义对应常量，随后开一个轻量 CI workflow grep 本文件当前顶层 `CONTRACT_VERSION` 字串 vs 两侧常量。**落地形态待 Plan 2 B3 + Plan 3 F1 完成后另议**。
- [ ] **具体 migration SQL 文件落地**：spec L161-231 描述的 `content_hash` 两阶段 migration（`0003_v1.3_part1/forward.sql` + `.../rollback.sql` + `part2/forward.sql` + `.../rollback.sql`）由 Plan 2 B3 首次 migration PR 落地；本文件作为 migration 文件命名规范 / rollback 格式的**引用对象**。
- [ ] **`download_acceptance_journal` 表 migration**：spec L233-263 描述的 `0002_v1.3_journal/forward.sql` + `.../rollback.sql` 同上，由 Plan 2 B3 落地。
- [ ] **`0003_v1.4_purge_leased` app.sqlite GRDB migration 注册**（spec L268-281）由 Plan 3 P4 落地。
- [ ] **跨语言 `CONTRACT_VERSION` 常量同步 lint**：当 Plan 2 Python 常量 + Plan 3 Swift 常量都存在时，可在 PR CI 中加 string-equality lint；本 backlog 项延后到两侧都落地。
- [ ] **Plan 1f acceptance 脚本 R7-hardening（accepted residual 2026-04-22，codex R7 finding）**：当前 `scripts/acceptance/plan_1f_m0_1_schema_versioning.sh` 的 CONTRACT_VERSION 矩阵 6 行断言已覆盖 dim + version cell（cell-boundary exact），但**未验证第 3 列的 bump-trigger 规则文本**；且 §Bump 策略 的 A/B 触发条件（DDL / OpenAPI / 跨系统 / 删 state / 改 raw value / 改恢复扫描集）以段落级断言覆盖，未逐 bullet 独立断言。codex R7 round 给出建议加强；评估后按 ε 方案接受为 residual（Plan 1f 已 7 轮 codex budget，继续 R8+ 边际收益递减）。**触发升级时机**：Plan 2 B3 首次真 migration PR 时借道扩 acceptance 断言至"行内 3 列全配" + "A/B bullet 独立断言"，同时可以利用真 migration 的具体字段做为断言 exemplar。

## 交叉引用

- **spec 源**：`kline_trainer_modules_v1.4.md` §M0.1 数据库 Schema 契约（L125-293，其中 L133-157 / L287-293 / L2097 / L2232 为本文件冻结主体）
- **姊妹 governance doc**：`docs/governance/m04-apperror-translation-gate.md`（M0.4 错误翻译 stub，由 Plan 3 P1 闭合）
- **Plan 1e aborted 教训**：`kline_trainer_modules_v1.4.md` §M0.5 相关 concurrency 合并冻结归独立 Plan 1g
- **治理 PR 工作流**：`.claude/workflow-rules.json`（`trust_boundary_globs` + `codeowners_required_globs`）
