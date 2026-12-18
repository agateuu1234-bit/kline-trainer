# WP-A10-ImmutableCache Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 iOS/Catalyst 训练组缓存建立真实 SQLite 字节 SHA-256 物理对象身份、`app.sqlite` 持久发布清单与单一 `cacheQueue` 串行边界，实现不可变存储、选读一体租约、遗留缓存溯源收编与队列内安全删除/防呆。

**Architecture:** 在 `app.sqlite` 新增 additive migration `0013_v1.25_immutable_cache_manifest`（`cache_objects`、`cache_bindings` 与 `download_acceptance_journal` 3 个可选列），由 `DefaultAppDB` 单队列实现 `CacheManifestDAO`。`DefaultFileSystemCacheManager.queue` 作为唯一局部缓存协调边界（严格锁序 `cacheQueue -> DefaultAppDB.dbQueue`，绝不 DB 回调 cache 或持锁跨 `await`/网络），锁外完成解压/校验/`openAndVerify`/流式 `CryptoKit.SHA256` 暂存，队列内以单写事务完成发布、选读租约（`LeasedTrainingSetReader`）、`PendingSlotCleaner` 二次重验清理、单删/全清/LRU 及旧档收编。

**Tech Stack:** Swift 6.0（`KlineTrainerContracts`、`KlineTrainerPersistence`、`KlineTrainer`）、`CryptoKit`（流式 `SHA256`）、`GRDB.swift` `6.29.3`、`ZIPFoundation` `0.9.20`、Swift Testing + XCTest、Python 3.11 + `pytest`。

**Spec:** [docs/superpowers/specs/2026-12-18-wp-a10-immutable-cache-design.md](../specs/2026-12-18-wp-a10-immutable-cache-design.md)

---

## Global Constraints

- **基准与目标范围**：基于 `main`（#302，3153 Catalyst Swift + 128 XCTest，291 UIKit）推进本地持久化与缓存架构收敛；iOS 17.6 / Mac Catalyst，生产代码 `Sources/` **零编译警告**（由 `.github/scripts/catalyst-gate.sh` 强制）。`.swiftlint.yml`（Observation-only v0.65.1）中的 `500` 行文件、`60` 行函数体与 `10` 圈复杂度为**观察性 warning 筛查阈值**而非新增强制硬门禁；实施时按 `engineering-quality` 与 `scripts/quality-check.sh --incremental --enforce-mode observe` 评估变更范围 findings，修复真实可维护性/复杂度回归并对保留项给出充分理由。
- **验证与跳过纪律**：不新增“0 skipped”对既有/无环境依赖测试的硬性约束；本地运行若发生 skip 须如实记录原因（且本次要求验证的核心用例与 M0.1 守卫不得跳过）；CI 侧保持既有 `.github/workflows/backend-tests.yml` 规则不变。若本地 Python 依赖不齐，优先复用仓库既有本地 Python 环境与 CI，只做实际可运行项并完成必要 M0.1 守卫，严禁新装收费依赖或访问生产。
- **版本与契约边界**：
  - M0.1 A 类 bump：`CONTRACT_VERSION` `"1.24"` → `"1.25"`（`Models.swift`、`backend/qmt_pilot_db.py`、`docs/governance/m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`）；`app.sqlite` GRDB migration → `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version = 11`）。
  - 冻结不动项：`ios/sql/app_schema_v1.sql` 与 `AppDBMigrations.v1_4_baselineDDL` 不改（`scripts/check_app_schema_drift.sh` 必过）；训练组 SQLite `PRAGMA user_version = 3`、`SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]`、`P2JournalState`（`v2` 8 态）与 `retryPendingConfirmations` 扫描集（`.stored` + `.confirmPending`）、PostgreSQL schema（`0011_sync_state_stream`）、Swift Codable 模型版本（`M0.3 = 1.6`）、REST/OpenAPI（`1.9`）均不改。
  - 守卫兼容：`DownloadAcceptanceRunner` 必须保留 `openAndVerifyForLease(sqliteURL:meta:)`、`TRAINING_SET_SCHEMA_VERSION = 3`、`SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS`；`TrainingSessionCoordinator` 与 `CacheManagementService` 必须保留 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 引用（`backend/tests/test_frozen_contract_texts.py` 硬守卫）。
  - 治理与依赖：保留 `.github/CODEOWNERS`（`@agateuu1234-bit`）与 `.claude/` 规则不改；零新第三方依赖（沿用已锁定 `GRDB.swift` `6.29.3`、`ZIPFoundation` `0.9.20` 与系统 `CryptoKit`）；离线 Xcode 构建仅使用既有的受控本地 `SourcePackages` 缓存目录，不在公共文档写入个人本机路径。
- **不变量红线**：
  - 保持零现金、v2/v3 双版本共存、`maxCachedSets = 20`（按 `is_installed == 1` 逻辑绑定计数，去 `512` 行表上限）、盲测防剧透（`HomeContent.anonymousResumeSubtitle` 与 `DisplayTextSanitizer`）。
  - 禁止弱化或删减既有健康 v2/v3 与隐私/源码守卫测试；测试夹具全部使用纯合成数据或既有用例，不引入任何敏感数据或真实环境路径。
  - 实施时**每完成一个任务即运行对应测试并单独 commit**；严禁为了分片留下运行不安全的中间功能入口，禁止提前发起 PR。

---

## Review Focus

以下 5 类高风险边界与故障场景在规格中容易遗漏，已在对应任务中绑定专项验证测试：

1. **头文件与 SHA 完好但 `klines` 为空（或重验前已自愈/换绑）的 `PendingSlotCleaner` 二次校验边界** → **Task 4**（`PendingSlotCleaner` 进入 `cacheQueue.sync` 后必须完整重跑 `openAndVerify + loadMeta + loadAllCandles + SHA-256`：确认真坏才清槽退护；已健康或 `bound_sha256` 换绑则保槽并抛可恢复/可重试错，绝不走 fresh path）。
2. **同 SHA 被已删别名（曾有 `.confirmed` journal）与存活/待续别名共享时的误删、幽灵重现与物理去重** → **Task 2+3 & Task 5**（删 `B1` 置 tombstone `bound + bound_sha256 != nil + is_installed = 0, has_local_owner = 0` 并计 `freedBytes == 0`，`B2` 保持可读；后续重启收编明确识别 tombstone 绝不复活 `B1`，且直接 Replay/Review `B1` 必拒开，仅新合法 publish 可重新激活；同时多旧路径同 SHA 收编在提交后同队列 `unlink` 非 canonical 冗余路径，遗留 `unlink` 失败重启仅按真实 hash + 无引用安全 GC）。
3. **`PendingTraining`-only 规范命名含交易所后缀（`000001.SZ_1756656000.sqlite`）与近似伪造命名（如 `600519_202001.sqlite` 或错 `stockCode`/错 `startDatetime`）的边界判定** → **Task 2+3**（严格按最右 `_` 拆分并拒绝 `YYYYMM` 非完整 epoch；不匹配或非规范名严禁凭候选 `meta` 认证绑定，必须保持 `'legacy_unbound'` 且不命中 `isCorruptTrainingSet`，保留给可信 lease 重下恢复）。
4. **同 SHA 已登记 `cache_objects` 物理文件外部缺失/损坏时，并发 `activeReaderCounts[sha] > 0` 与 `.confirmPending` 409/404 单事务撤回冲突** → **Task 2+3**（`activeReaderCounts[sha] > 0` 时必须 fail-closed 拒写；`CachePublicationPort` 路径 409/404 严禁先写 `.rejected` 再撤回，须由 `retractRejectedLease` 在单写事务内原子写 `.rejected` + 撤回绑定/对象）。
5. **`LeasedTrainingSetReader` 未显式 `close()` 触发 `deinit` 异步减计数，与同 SHA 先删后立即重发布交错** → **Task 4**（`deinit` 仅通过 `queue.async` 释放计数，且释放减至 0 时必须重新核查 DB 中是否已无 `cache_objects(sha)` 归属，防止 `unlink` 误删刚重发布的同路径新对象）。

---

## File Structure & Dependency Map

| 阶段 / 任务 | 职责边界 | 核心新建 / 修改文件 |
|---|---|---|
| **Task 1** | M0.1 `1.25`、`0013` Schema、Contracts 公共协议/DTO 与 `CacheManifestDAO` 纯事务 | `Models.swift`、`AppSettings.swift`、`CacheManagementContent.swift`、`AcceptanceJournalDAO.swift`、`CacheManifestDAO.swift`(新)、`AppDBMigrations.swift`、`AppDBMigrations+0013.swift`(新)、`CacheManifestDAOImpl.swift`(新)、`DefaultAppDB+CacheManifest.swift`(新)、`AcceptanceJournalDAOImpl.swift`、`InMemoryFakes.swift`、`M01` 矩阵与守卫 |
| **Task 2+3（耦合检查点）** | 不可变物理存储、单一 `cacheQueue` 发布、旧 `CacheManager` 5 方法接 manifest、单事务 `.rejected` 撤回、5 崩溃点 + 遗留收编/兼容性守卫 + **全量现有 `DefaultFileSystemCacheManager` 调用方与 `CacheFixture` 同步迁移** | `DefaultFileSystemCacheManager.swift`、`+Publish.swift`(新)、`+Compatibility.swift`(新)、`+Adoption.swift`(新)、`CacheSHA256.swift`(新)、`DownloadAcceptanceRunner.swift`、`AppContainer.swift`、`AppContainer+DebugSeed.swift`、`CacheFixture.swift`、6 个存量 Persistence 测试、`InMemoryFakes.swift` |
| **Task 4** | 选读一体租约（保留调用方 `dbFactory`）、`CachePendingSlotOwner` 门禁与共享 live `InMemoryCacheManager` owner verifier（迁移全量 Contracts/Persistence 夹具）、`PendingSlotCleaner` 与超容退护收敛 | `LeasedTrainingSetReader.swift`(新)、`DefaultFileSystemCacheManager.swift`、`PendingSlotCleaner.swift`、`TrainingSessionCoordinator*.swift`、`CacheManagementService.swift`、`InMemoryFakes.swift`、全量受影响 Contracts/Persistence 夹具 |
| **Task 5** | 队列内逻辑单删/全清/tombstone/共享别名 `freedBytes` 精确记账、`AppRouter` 收敛与 legacy `unlink` 失败 GC | `DefaultFileSystemCacheManager+Delete.swift`(新)、`DefaultFileSystemCacheManager+Adoption.swift`、`AppRouter.swift`、`AppRouter+Epochs.swift`、`InMemoryFakes.swift` |
| **Task 6** | 新增端到端组合根/重置收敛集成用例（`AppContainerDebugSeedTests`、`AppRouterSQLiteIntegrationTests`）、全量 Host/Catalyst 门禁与基线更新、iOS App 构建及 UI 验收 | `AppContainerDebugSeedTests.swift`、`AppRouterSQLiteIntegrationTests.swift`、`.github/scripts/catalyst-*-baseline.txt` |

---

## Spec Acceptance Matrix & Invariant Traceability

| 规格 / 治理要求 | 对应任务与核验测试 |
|---|---|
| `0013_v1.25_immutable_cache_manifest` + `user_version = 11` + 无 512 上限 + 回滚/升级保留历史 | Task 1 (`Migration0013Tests`, `CacheManifestDAOTests`, `UserVersionAssertionGuardTests`) |
| M0.1 `1.24 -> 1.25` 三方一致 + `test_frozen_contract_texts.py` + `test_prod_ops_hardening.py` | Task 1 (`M01MatrixSyncGuardTests`, `test_frozen_contract_texts.py`, `backend pytest`) |
| 流式 `CryptoKit.SHA256` + `objects/<sha>.sqlite` + 复用已有 `storage_rel_path` + orphan 采用/清理 + 旧 `CacheManager` 五方法接 manifest + 全调用方/v2-v3 夹具与 `AppContainer` 组合根回归同步验证 | Task 2+3 (`CachePublicationAndCrashTests`, `DefaultFileSystemCacheManagerTests`, `CrossEndContractFixtureIntegrationTests`, `CoordinatorDiskEvictionRedlineTests`, `DebugFixtureDataTests`, `AppContainerDebugSeedTests`, `AppRouterSQLiteIntegrationTests`, `EpochLedgerIntegrationTests`, `AppContainerTests`, 完整 `swift test --package-path ios/Contracts`) |
| 20 逻辑组容量 + 全受保护拒超容 + 409/404 单事务 `.rejected` 撤回（禁止预先分拆 upsert） | Task 2+3 (`CachePublicationAndCrashTests`, `DownloadAcceptanceRunnerIntegrationTests`) |
| 5 个崩溃注入点（staging 前、落盘后事务前、`.stored` 后 confirm 前、`.confirmPending` 后/409 撤回失败、`unlink` 前） | Task 2+3 (`CachePublicationAndCrashTests`) |
| 旧档溯源收编（`.stored/.confirmPending/.confirmed`、`rejected-only`、pre-`.stored` 孤儿、真 `direct/legacy`、deletion tombstone 禁复活、同 SHA 多旧路径物理去重至 1 份文件、冲突 `'conflicted'`、损坏留盘、>20 组收敛、幂等） | Task 2+3 (`CacheLegacyAdoptionTests`, `DefaultFileSystemCacheManagerTests`) |
| 全引用兼容性守卫（`TrainingRecord`、`PendingTraining`/`PendingReplay`、`PendingTraining`-only 严格规范名含 `.SZ`/`.SH` vs 非规范名、可信 `LeaseResponse` 重下恢复、known digest rebinding fail-closed、ref-less v2/v3） | Task 2+3 (`CacheLegacyAdoptionTests`) |
| `CacheLeaseProviding`（公开 DTO + `any TrainingSetReader` + 注入 `dbFactory`）+ 类型化 `CacheReadPurpose`（`freshNormal`/`freshReplay`/`review` 同等 fresh ownership 禁 `rejected-only`；`pendingResume`/`checkpointValidation` 经共享 live `CachePendingSlotOwnerVerifying` 核验）+ 退护非重启容量收敛 | Task 4 (`CacheReadLeaseConcurrencyTests`, `CacheTouchOnUseTests`, `HomeViewTests` / `DisplayTextSanitizerTests`, 完整 `KlineTrainerContractsTests`) |
| `PendingSlotCleaner` 带 `expectedSha256` 入 `cacheQueue` 二次实盘重验（真坏才清；健康或换绑保旧槽不回退 fresh） | Task 4 (`CacheReadLeaseConcurrencyTests`, `CoordinatorDiskEvictionRedlineTests`) |
| 并发交错与 TSan（`select->new bytes/open`、`acquire->evict`、`release->republish`、`same digest GC race`） | Task 4 (`CacheReadLeaseConcurrencyTests` under `-sanitize=thread`) |
| 逻辑单删 / 全清 / tombstone（删 `B1` 后 `B2` 存续、重启/直接 Replay/Review 禁开 `B1`、重发布再激活、legacy `unlink` 失败隐身及重启 GC 实际文件数核验、受保护准确拦截、`unknown` fail-closed） | Task 5 (`CacheDeletionAndSharedAliasTests`, `AppRouterCacheManagementTests`, 完整 `KlineTrainerContractsTests`) |
| `AppContainer` 端到端启动收编 vs `DebugSeed` 幂等、重置非重启收敛端到端集成 + Catalyst/Sim/Quality gates/UI 体验 | Task 6 (`AppContainerDebugSeedTests`, `AppRouterSQLiteIntegrationTests`, Catalyst/Sim/Quality gates) |

---

### Task 1: Schema `0013`、契约端口、DAO 纯事务与 M0.1 `1.25` 跨端对齐

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift:8-27`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementContent.swift:17-41`（将 `CacheProtectedTarget` 与 `CacheTargetProtectionState` 提升为 `public` 并补齐 `public init(filename:schemaVersion:)` 及 `public` 成员，供跨模块 `CacheLeaseProviding` 使用）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/AcceptanceJournalDAO.swift:22-46`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/CacheManifestDAO.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift:300-305`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations+0013.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AcceptanceJournalDAOImpl.swift:165-178`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/CacheManifestDAOImpl.swift`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+CacheManifest.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:568-681`
- Modify (M0.1 矩阵与后端契约同步):
  - `docs/governance/m01-schema-versioning-contract.md:27-35,94+`
  - `kline_trainer_modules_v1.4.md:142-150,2239`
  - `backend/qmt_pilot_db.py:25`
  - `backend/DEPLOY_CLOUD.md`（新增 WP-A10 `"1.25"` 兼容说明注释行，保持 `PG 0011 / OpenAPI 1.9 / P6b 332` 不变，满足 `test_prod_ops_hardening.py:344`）
  - `docs/runbooks/2026-08-24-qmt-nas-deployment.md`（新增 WP-A10 `"1.25"` 兼容说明注释行，保持 `PG 0011 / OpenAPI 1.9 / P6b 332` 不变）
  - `backend/tests/test_frozen_contract_texts.py`
  - `backend/tests/test_qmt_pilot_db.py:147,658-661`
  - `backend/tests/test_publish_bundle.py:277,283,315`
  - `backend/tests/test_sync_state_models.py:167`
  - `backend/tests/fixtures/sync_settled_v1.json:2`
  - `backend/tests/fixtures/sync_state_v1.json:2`
- Modify (既有终态版本断言同步):
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/UserVersionAssertionGuardTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDBMigrationsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0012Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0005MigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0011EpochMigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0009Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0010Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/PendingReplayPersistenceTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/ReviewArchiveMigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingResetPortTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0013Tests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheManifestDAOTests.swift`

**Interfaces:**
- Produces:
  - `public let CONTRACT_VERSION = "1.25"`
  - `public struct TrainingSetFile`（追加 `public let contentSha256: String?`，`init(..., contentSha256: String? = nil)`）
  - `public struct AcceptanceJournalRow`（追加 `contentSha256: String?`、`logicalFilename: String?`、`schemaVersion: Int?`，均有默认 `nil`）
  - `public enum CacheBindingState: String, Codable, Equatable, Sendable { case bound, legacyUnbound = "legacy_unbound", conflicted }`
  - `public enum CachePendingSlotOwner: Hashable, Sendable { case normal(sessionKey: String); case replay(recordId: Int64, startedAt: Int64) }`
  - `public enum CacheReadPurpose: Hashable, Sendable { case freshNormal, freshReplay, review, pendingResume(CachePendingSlotOwner), checkpointValidation(sessionKey: String), metadataInspection }`
  - `public protocol CachePendingSlotOwnerVerifying: Sendable`（`func verifyPendingSlotOwner(_ owner: CachePendingSlotOwner, logicalFilename: String, schemaVersion: Int, boundSha256: String?) throws -> Bool`；供 Task 4 `InMemoryCacheManager` 通过同一注入 `pendingTrainingRepo` / `pendingReplayRepo` 读取实时已落盘槽位而无需独立人工 owner 注册表；未传入 verifier 默认 fail-closed 拒读）
  - `public struct CacheProtectedTarget: Hashable, Sendable`（`CacheManagementContent.swift:17-20` 提升为 `public`，新增 `public let filename: String`、`public let schemaVersion: Int`、`public init(filename: String, schemaVersion: Int)`）
  - `public enum CacheTargetProtectionState: Equatable, Sendable`（`CacheManagementContent.swift:22-41` 提升为 `public`，成员 `isProtected(filename:schemaVersion:)` 与 `filenameState` 同步提升为 `public`）
  - `public struct CacheObjectRecord: Equatable, Sendable`、`public struct CacheBindingRecord: Equatable, Sendable`（删除 tombstone 不变量：`bindingState == .bound && boundSha256 != nil && !isInstalled` 且 `!hasLocalOwner`）、`public struct CacheBindingReferences: Sendable`、`public enum CacheInstallSource: Sendable`、`public struct CachePublishCandidate: Sendable`、`public struct CachePublishCommitResult: Equatable, Sendable`、`public struct CacheDeleteBindingResult: Equatable, Sendable`
  - `public protocol CacheManifestDAO: Sendable`（纯 DB 读/写事务原语，含 `verifyPendingSlotOwner(_ owner: CachePendingSlotOwner, logicalFilename: String, schemaVersion: Int) throws -> Bool`，绝不回调 `CacheManager`）
  - `public protocol CachePublicationPort: Sendable`：
    - `func publishDownload(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String, contentSha256: String) throws -> TrainingSetFile`
    - `func retractRejectedLease(trainingSetId: Int, leaseId: String, logicalFilename: String, schemaVersion: Int, expectedSha256: String?, lastError: String) throws`（在单次 DB 写事务内同步把 `download_acceptance_journal` 置 `.rejected` 并撤回绑定归属/对象）
  - `public protocol CacheLeaseProviding: Sendable`（定义在 `KlineTrainerContracts`，统一返回 `any TrainingSetReader`，**绝不暴露** `KlineTrainerPersistence` 具体类 `LeasedTrainingSetReader`，并接受调用方注入的 `dbFactory: any TrainingSetDBFactory`；Task 4 完整实现）：
    - `func acquirePublishedReader(filename: String, expectedSchemaVersion: Int, purpose: CacheReadPurpose, dbFactory: any TrainingSetDBFactory) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)`
    - `func acquireRandomPublishedReader(dbFactory: any TrainingSetDBFactory) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)`
    - `func acquireMetadataReader(for file: TrainingSetFile, dbFactory: any TrainingSetDBFactory) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)`
    - `func evictCorruptBoundSlot(filename: String, schemaVersion: Int, expectedSha256: String?, dbFactory: any TrainingSetDBFactory) throws -> Bool`
    - `func convergeInstalledCapacityIfNeeded() throws`
  - `public protocol CacheDeletionPort: Sendable`（定义在 `KlineTrainerContracts`，仅引用 `public` DTO；Task 5 完整实现）：
    - `func inspectInventoryWithProtection(protectionFallback: CacheTargetProtectionState) throws -> (items: [TrainingSetFile], protection: CacheTargetProtectionState)`
    - `func deleteCachedBinding(logicalFilename: String, schemaVersion: Int, expectedSha256: String?, protectionFallback: CacheTargetProtectionState) throws -> CacheDeleteOutcome`
    - `func clearDeletableCachedBindings(protectionFallback: CacheTargetProtectionState) throws -> CacheClearOutcome`
  - `DefaultAppDB: CacheManifestDAO`

> **重要兼容性说明（供实施者与评审核对）**：`backend/tests/test_prod_ops_hardening.py:344` 在每次 `backend-tests.yml` 全量 pytest 中强制断言 `qmt_pilot_db.CONTRACT_VERSION` 出现在 `backend/DEPLOY_CLOUD.md` 与 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 中。因此 bump `CONTRACT_VERSION` 至 `"1.25"` 时，必须在该两份文档补充一条 WP-A10 兼容性注释（声明 `PG 0011 / OpenAPI 1.9 / P6b 332` 均不变），否则 CI `backend pytest` 会因版本字面量断言失败。若不希望改动运维文档，须在实施前请示调整 `test_prod_ops_hardening.py` 语义；按当前最小不破坏规则，推荐追加 WP-A10 `"1.25"` 兼容注记而不修改任何 PG/NAS 运维指令。

- [ ] **Step 1: 编写失败测试（`Migration0013Tests.swift`、`CacheManifestDAOTests.swift` 及 M0.1/终态版本断言更新）**

在 `Migration0013Tests.swift` 与 `CacheManifestDAOTests.swift` 中定义精确契约测试（同时暂存测试中期望 `"1.25"` 与 `user_version == 11`）：
```swift
// Migration0013Tests.swift
@Test("0013 升级路径：保留历史 records/pending/replay/journal，建 cache_objects & cache_bindings 并按 legacy_unbound 回填且 user_version == 11")
func upgradeFromV10_createsManifestTablesBackfillsLegacyUnboundAndPreservesJournal() throws
// 断言：
// 1. 停在 upTo: "0012_v1.19_trainingset_clock" 时 user_version == 10，无 cache_objects / cache_bindings
// 2. 插入 training_records(same_v2, v2), pending_training(p_v3, v3), pending_replay(r_v2, v2), download_acceptance_journal(state='stored')
// 3. 跑完整 migrator 后 user_version == 11
// 4. cache_bindings 含 3 条 'legacy_unbound'（bound_sha256 == nil, is_installed == 0, has_local_owner == 0）
// 5. download_acceptance_journal 保留原行且新列 content_sha256/logical_filename/schema_version 存在且为 nil
// 6. app_schema_v1.sql 与 v1_4_baselineDDL 未被改动（由 check_app_schema_drift.sh 验证）

@Test("0013 约束与无 512 上限：CHECK 拦截非法 sha256/schemaVersion/state，插入 >512 条绑定全部保留")
func schemaConstraintsAndNo512Cap() throws
```

```swift
// CacheManifestDAOTests.swift
func test_commitPublication_atomicBindingAndStoredJournal_and_20CapEvictsOldestUnprotected() throws
func test_commitPublication_rejectsWhenAll20BindingsProtected() throws
func test_commitPublication_reusedExistingObjectPath_neverCreatesSecondObject() throws
func test_retractRejectedLease_withOtherOwnerKeepsObject_unownedDeletesObjectAndReturnsRelPath() throws
func test_deleteAndCorruptEvict_clearOnlyUnreferencedObjectsAndPreserveBoundSha256() throws
```

- [ ] **Step 2: 运行测试确认失败（Red）**

Run（从仓库根目录执行）:
```bash
swift test --package-path ios/Contracts --filter "Migration0013Tests|CacheManifestDAOTests"
(cd backend && python3 -m pytest tests/test_frozen_contract_texts.py -q)
```
Expected: FAIL（Swift 编译失败：缺少 `CacheManifestDAO` / `0013`；Python `test_frozen_contract_texts.py` 若尚未更新则待 Step 4 验证红→绿）。

- [ ] **Step 3: 实现 Contracts 模型/协议与 `0013` Migration + `CacheManifestDAOImpl`**

1. 在 `Models.swift` 更新 `public let CONTRACT_VERSION = "1.25"`；在 `AppSettings.swift` 为 `TrainingSetFile` 追加 `public let contentSha256: String?`（默认 `nil`）；在 `CacheManagementContent.swift` 将 `CacheProtectedTarget`（含 `public init(filename: String, schemaVersion: Int)` 与 `public` 存储属性）及 `CacheTargetProtectionState` 提升为 `public`；在 `AcceptanceJournalDAO.swift` 为 `AcceptanceJournalRow` 追加 `contentSha256: String? = nil`、`logicalFilename: String? = nil`、`schemaVersion: Int? = nil`。
2. 创建 `CacheManifestDAO.swift` 定义上述枚举、结构体（含 `CachePendingSlotOwner` 与类型化 `CacheReadPurpose`）及 `CacheManifestDAO`、`CachePublicationPort`、`CacheLeaseProviding`、`CacheDeletionPort` 公共协议（接口签名完全仅依赖 `KlineTrainerContracts` 公共类型，返回 `any TrainingSetReader` 并接收调用方 `dbFactory: any TrainingSetDBFactory`；读租约与删除能力分立，保障 Task 4 与 Task 5 每步独立可编译）。
3. 创建 `AppDBMigrations+0013.swift` 并在 `AppDBMigrations.swift` 末尾注册 `0013_v1.25_immutable_cache_manifest`：
   - 建 `cache_objects`（`content_sha256 TEXT PRIMARY KEY CHECK(length(content_sha256) = 64)`、`storage_rel_path TEXT NOT NULL UNIQUE`、`schema_version INTEGER NOT NULL CHECK(schema_version >= 2)`、`byte_size INTEGER NOT NULL CHECK(byte_size > 0)`、`stock_code`、`stock_name`、`start_datetime`、`end_datetime`、`last_accessed_at_ns`、`created_at`）。
   - 建 `cache_bindings`（`PRIMARY KEY (logical_filename, schema_version)`、`bound_sha256 TEXT`、`training_set_id INTEGER`、`binding_state TEXT NOT NULL CHECK(binding_state IN ('bound', 'legacy_unbound', 'conflicted'))`、`is_installed INTEGER NOT NULL DEFAULT 0 CHECK(is_installed IN (0, 1))`、`has_local_owner INTEGER NOT NULL DEFAULT 0 CHECK(has_local_owner IN (0, 1))`）与索引 `idx_cache_bindings_sha_installed`。
   - `ALTER TABLE download_acceptance_journal` 追加 `content_sha256 TEXT`、`logical_filename TEXT`、`schema_version INTEGER`。
   - 用 `INSERT OR IGNORE` 从 `training_records`、`pending_training`、`pending_replay`（`WHERE length(training_set_filename) > 0 AND training_set_schema_version >= 2`）回填 `'legacy_unbound'`（`bound_sha256 = NULL, is_installed = 0, has_local_owner = 0`）。
   - `PRAGMA user_version = 11`。
4. 实现 `CacheManifestDAOImpl.swift` 与 `DefaultAppDB+CacheManifest.swift`（单 `dbQueue` 事务实现：所有出版物提交、`.stored` 记账、20 组驱逐判定、全受保护拒写、`.rejected` 撤回、`startupGC`、`corruptSlotEviction` 均用 GRDB 原生写事务执行，绝不在事务外分拆或回调 cache）。同步更新 `AcceptanceJournalDAOImpl.journalRowFromRow` 与 `InMemoryAcceptanceJournalDAO`。

- [ ] **Step 4: 同步 M0.1 矩阵、`1.25` 契约与全量版本守卫**

1. 更新 `docs/governance/m01-schema-versioning-contract.md` 矩阵行（`"1.25"` 与 `0013_v1.25_immutable_cache_manifest`）并新增 `1.25` bump 记录（保持严格 7 个 `## ` 标题与表格锚点）；同步更新 `kline_trainer_modules_v1.4.md:144,147,2239`。
2. 更新 `backend/qmt_pilot_db.py`（`CONTRACT_VERSION = "1.25"`）、`backend/DEPLOY_CLOUD.md` 与 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 的 WP-A10 `"1.25"` 兼容注记。
3. 更新 `backend/tests/test_frozen_contract_texts.py`（`EXPECTED_CONTRACT_VERSION = "1.25"` 与 `app.sqlite GRDB migration` 期待 `0013_v1.25_immutable_cache_manifest`）、`test_qmt_pilot_db.py`、`test_publish_bundle.py`、`test_sync_state_models.py`、`sync_settled_v1.json`、`sync_state_v1.json`。
4. 更新 Swift M0.1 断言与 `UserVersionAssertionGuardTests`（终态下限 `10 -> 11`，已有 `0012` 测试对 `10` 断言改用 `upTo: "0012_v1.19_trainingset_clock"` 或对应终态 `11`）。

- [ ] **Step 5: 运行验证全部通过（Green）并提交**

Run（从仓库根目录执行）:
```bash
bash scripts/check_app_schema_drift.sh
swift test --package-path ios/Contracts
(cd backend && python3 -m pytest tests/test_frozen_contract_texts.py tests/test_qmt_pilot_db.py tests/test_publish_bundle.py tests/test_sync_state_models.py tests/test_prod_ops_hardening.py -q)
```
Expected:
- `check_app_schema_drift.sh` 输出 `OK`
- `swift test --package-path ios/Contracts` 全部通过（含 `Migration0013Tests`、`CacheManifestDAOTests`、`M01MatrixSyncGuardTests`、`UserVersionAssertionGuardTests`）
- 上述 M0.1 与后端契约守卫 `pytest` 全部通过（若因局部环境缺非相关可选包导致其它测试 skip 须如实记录原因；上述守卫本身不得被跳过）

Commit（仅暂存本任务精确路径）:
```bash
git add ios/Contracts/Sources/ ios/Contracts/Tests/ docs/governance/m01-schema-versioning-contract.md kline_trainer_modules_v1.4.md backend/qmt_pilot_db.py backend/DEPLOY_CLOUD.md docs/runbooks/2026-08-24-qmt-nas-deployment.md backend/tests/
git commit -m "feat(persistence): add 0013 immutable cache manifest schema, DAO transactions, and M0.1 1.25 sync"
```

---

### Task 2+3（耦合执行检查点）：不可变发布/崩溃恢复 + 遗留收编/兼容性守卫 + 全量构造器与旧夹具同步迁移

> **耦合原因与执行纪律（无旁路）：** 取消无 `manifestStore` 兼容构造器后，`AppContainer.swift` 与全仓 6 个 Persistence 测试文件（含 `DefaultFileSystemCacheManagerTests.swift` 内真实盘面 `.SQLITE` / 旧档收编用例）必须随新构造器及合法 v2/v3 `CacheFixture` 同步迁移，否则 `swift test --package-path ios/Contracts` 无法编译或因缺失 Adoption 失败。本检查点保留 **Slice 2A（发布/崩溃/构造器与夹具迁移）** 与 **Slice 2B（Adoption/兼容性）** 两个内部 TDD Red→Green 切片，在全部新增及受影响既有 cache/runner/Persistence 测试通过且零警告后统一单次提交。

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/CacheSHA256.swift`（流式 64 KiB `CryptoKit.SHA256` + POSIX `unlink`/原子路径校验 helper）
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager.swift`（新增唯一必须构造器 `init(cacheRoot:manifestStore:dbFactory:)` 并在结尾 `cacheQueue.sync` 执行 `adoptLegacyCachesAndRunGC()`，**移除旧 `init(cacheRoot:)`**；持有唯一 `queue` 与 `activeReaderCounts: [String: Int]`；将 `listAvailable`/`pickRandom`/`touch`/`store`/manifest-backed `delete` 全接至 `cacheQueue` + `manifestStore`）
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Publish.swift`（`CachePublicationPort`、`store` 核心发布流程与 `'legacy_unbound'` 兼容性晋升）
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Compatibility.swift`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Adoption.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift`（当 `cache` 遵守 `CachePublicationPort` 时走单一原子发布与单事务 `.rejected` 撤回；保留 `openAndVerifyForLease`、`SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 及纯 mock `CacheManager` 兼容分支）
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift:23-34`（先建 `DefaultAppDB`，再建 `DefaultFileSystemCacheManager(cacheRoot: config.cacheRootDir, manifestStore: db, dbFactory: dbFactory)`，早于 `seedDebugFixtures`）
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift`（确认 `seedDebugFixtures` 经 `DefaultFileSystemCacheManager.store` 写入并在已有/已收编缓存时保持 `listAvailable().isEmpty` 幂等跳过）
- Modify (`rg` 核实全仓 `DefaultFileSystemCacheManager(cacheRoot:)` 与 `CacheFixture` 受影响测试与夹具):
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheFixture.swift`（`makeValidSqlite(schemaVersion:)` 升级为通过 `TrainingSetSQLiteFixture` 生成含合法 `meta` + `klines` 的真实 v2/v3 SQLite，默认 `schemaVersion: 2`）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultFileSystemCacheManagerTests.swift`（全用例接入真实 `DefaultAppDB`；迁移 `schemaVersion: 1` 与旧可变路径 `42__stock_42.sqlite` / `/generations/v3/` 为 `[2, 3]` 与不可变 `objects/<sha256>.sqlite`，保留全部既有回滚、文件名拒收、外部隔离、残余 `.staging-*`、v2/v3、`.SQLITE` 收编与 20 组 LRU 断言）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift:70-72,164-179,327-335`（接入 `appDB` 并更新不可变对象路径断言）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift:43-50,87-94,191-196,258-262,322-326,359-366,400-406`（`DefaultFileSystemCacheManager` 与 `DownloadAcceptanceRunner` 共享同一个 `DefaultAppDB`）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift:97-102,134-139,175-180,209-214,305-310,652-656,700-704,931-935,1119-1123`（传入 `appDB`）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift:238`（传入 `db`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`（`InMemoryCacheManager` 用 `NSLock` 镜像 SHA 身份、`bound_sha256` 不可改绑、20 组容量与全受保护拒写）
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CachePublicationAndCrashTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheLegacyAdoptionTests.swift`

**Interfaces:**
- Consumes: `CacheManifestDAO`、`CachePublicationPort`、`TrainingSetDBFactory`、`AcceptanceJournalDAO`、`TrainingSetPeriodSemantics`
- Produces:
  - `DefaultFileSystemCacheManager.init(cacheRoot: URL, manifestStore: any CacheManifestDAO, dbFactory: any TrainingSetDBFactory = DefaultTrainingSetDBFactory()) throws`
  - `DefaultFileSystemCacheManager: CacheManager, CachePublicationPort`（`listAvailable()`/`pickRandom()`/`touch(_:)`/`store(...)`/manifest `delete(_:)` 同步接入 `cacheQueue` + `manifestStore`）
  - `func publishDownload(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String, contentSha256: String) throws -> TrainingSetFile`
  - `func retractRejectedLease(trainingSetId: Int, leaseId: String, logicalFilename: String, schemaVersion: Int, expectedSha256: String?, lastError: String) throws`
  - `CacheCompatibilityValidator.validate(fileMeta:allCandles:maxTick:logicalFilename:schemaVersion:trustedLeaseMeta:references:) throws -> CompatibilityOutcome`
  - `DefaultFileSystemCacheManager.parseCanonicalBackendFilename(_ filename: String) -> (stockCode: String, startDatetime: Int64)?`（严格契约：`backend/generate_training_sets.py:560-562` `"{stock_code}_{start_datetime}"`，去 `.sqlite`/`.zip` 后按最右 `_` 拆分，非空 `stockCode` 含 `.SZ`/`.SH` 等 + 合法完整 Unix epoch 秒 `startDatetime`，明确拒绝 `YYYYMM` 短日期）
  - `DefaultFileSystemCacheManager.adoptLegacyCachesAndRunGC() throws`
  - 内部测试注入钩子（`#if DEBUG` 或 `internal`）：`CrashPoint` 注入点（5 处崩溃边界，供确定性单测复现重启恢复）

#### 内部 Slice 2A：不可变发布、`DownloadAcceptanceRunner` 单事务撤回、5 崩溃点与全构造器/夹具同步迁移

- [ ] **Step 1: 编写失败测试（`CachePublicationAndCrashTests.swift`）并同步更新 6 处 Persistence 夹具期望**

覆盖发布、同 SHA 复用、孤儿处理、20 组全受保护拒写、`.rejected` 撤回、全部 5 个崩溃注入点，并同步将 `CacheFixture` 与 5 个受影响 Persistence 测试改为新构造器与 v2/v3 不可变路径断言：
```swift
// CachePublicationAndCrashTests.swift
@Test("publishDownload: 落盘 objects/<sha256>.sqlite，单事务写 cache_objects + cache_bindings(has_local_owner=0) + .stored journal")
func publishDownload_writesCanonicalObjectAndSingleTransactionJournal() async throws

@Test("同 SHA 复用真实 storage_rel_path：已收编旧路径再次发布相同 bytes 时绝不建第二份文件或覆写原路径")
func publish_sameShaWithExistingLegacyRelPath_reusesExistingPathWithoutDuplication() throws

@Test("已知 bound digest 禁止不匹配替换：同 (filename, schemaVersion) 不同 SHA 失败闭合且原绑定/文件不动")
func publish_boundBindingDifferentSha_failsClosedPreservingExisting() throws

@Test("已登记 cache_objects 文件外部缺失/损坏：activeReaderCounts > 0 时 fail-closed；无 reader 与保护时 retire 并转 canonical 路径")
func publish_missingOrCorruptExistingObject_respectsActiveReadersAndProtection() throws

@Test("20 组全受保护时拒绝超容写入，未受保护时按 (last_accessed_at_ns, content_sha256) 驱逐并安全处理共享物理文件")
func publish_20Cap_rejectsWhenAllProtected_evictsOldestUnprotected() throws

@Test("409/404 .rejected 撤回：有其它 fresh 归属者保活；rejected-only 无保护立即删 object 与文件；有 pending/activeReader 保护则留盘供续局但禁 fresh；confirmPending->409 撤回事务回滚不留半态")
func retractRejectedLease_respectsRemainingOwnersPendingProtectionAndSingleTxRollback() async throws

@Test("5 崩溃注入点恢复：1.staging 后 2.objects 落盘事务前 3..stored 提交 confirm 前 4..confirmPending 后/409 撤回前 5.DB 删除后 unlink 前")
func crashInjection_allFiveBoundaries_recoverDeterministicallyOnRestart() async throws
```

- [ ] **Step 2: 运行测试确认失败（Red）**

Run（从仓库根目录执行）:
`swift test --package-path ios/Contracts --filter "CachePublicationAndCrashTests"`
Expected: FAIL（`DefaultFileSystemCacheManager` 尚无 `manifestStore` 构造器与 `CachePublicationPort`，且 `AppContainer`/受影响测试同步报构造器/路径编译错误）。

- [ ] **Step 3: 实现 Slice 2A（`CacheSHA256`、`+Publish`、5 方法接 manifest、`DownloadAcceptanceRunner`、`AppContainer` 与 6 处 Persistence 夹具同步落地）**

实现要点：
1. **锁外准备（绝不持 `cacheQueue`）**：
   - 验证文件名安全性并规范化 `.zip -> .sqlite`（保留大小写敏感度与现有 `.SQLITE` 规则）。
   - 使用 `dbFactory.openAndVerify(file: sqliteURL, supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)` 校验合法性（若来自 `publishDownload` 则校验 `reader.schemaVersion == meta.schemaVersion`），读取 `TrainingSetMeta` 与流式 `CryptoKit.SHA256`（64-hex 小写）及 `byteSize`。
   - 拷入 `.staging-<uuid>.sqlite` 并在失败时 `defer` 清理。
2. **队列内发布与旧 `CacheManager` 五方法全接 manifest（`cacheQueue.sync`）**：
   - 清理 `cacheRoot`、`objects/` 与 `generations/v*/` 中前次崩溃残留 `.staging-*`。
   - 查 `manifestStore.fetchObject(sha256: sha)`：
     - 存在 `existingObject`：在盘核验 `existingObject.storageRelPath` 存在、通过 `openAndVerify` 且流式 SHA-256 == `sha` → 直接复用 `existingObject.storageRelPath`，删除 staging；若缺失或损坏：若 `activeReaderCounts[sha, default: 0] > 0` 则 fail-closed 抛错（不覆写、不删新内容）；否则若无 `pending_*`/在途租约保护，调用 `retireCorruptOrMissingObject` 后再走 canonical `objects/<sha>.sqlite` 落位（否则 fail-closed）。
     - 不存在 `existingObject`：若孤儿 `objects/<sha>.sqlite` 已存在，实盘 `openAndVerify` + SHA-256 一致则直接采用并删 staging；不一致则安全回收该孤儿（确认无归属后 `unlink`）再用 `moveItem` 将 staging 原子落位至 `objects/<sha>.sqlite`。
   - 调用 `manifestStore.commitPublication(...)` 在单次 DB 写事务内完成：
     - 若目标 `cache_bindings` 为 `'bound'` 且 `bound_sha256 != sha` → 抛错 fail-closed；
     - 若为 `'legacy_unbound'` → 预留校验入口（Slice 2B 补全完整逻辑，当前有记录引用时 fail-closed 拒绝盲升，无引用直接升 `'bound'`）；
     - 若为 `'conflicted'` → 拒绝盲替（保持安全，须显式恢复）；
     - 校验安装数 `<= maxCachedSets (20)`，驱逐未受保护最旧 `(last_accessed_at_ns, content_sha256)`，全受保护时抛错拒写；
     - 置 `is_installed = 1`，按 `CacheInstallSource` 设 `has_local_owner`（`download` 不覆盖已有的 `has_local_owner = 1`；并在同事务写 `.stored` journal，填入 `content_sha256`/`logical_filename`/`schema_version`）。
   - DB 事务外、`cacheQueue` 内仅对 `unreferencedRelPaths` 且 `activeReaderCounts[sha] == 0` 的物理文件 `unlink`。
   - 同步将 `DefaultFileSystemCacheManager` 的 `listAvailable()`（读 `is_installed == 1 && binding_state == 'bound'` 按 `last_accessed_at_ns DESC`）、`pickRandom()`（读 `is_installed == 1 && binding_state == 'bound' && (has_local_owner == 1 || liveJournal)` 并在盘验证）、`touch(_:)`（更新 `cache_objects.last_accessed_at_ns`）、`store(downloadedZip:meta:)`（计算真实字节 SHA，忽略如 `DebugSeed` 的 `"00000000"` 占位 hash，置 `has_local_owner = 1`）与 manifest-backed `delete(_:)` 全部经 `cacheQueue` + `manifestStore` 实现，彻底废除 `objects/<sha>.sqlite` 无法识别的裸盘目录扫描与 `mtime` 猜身份。
3. **`DownloadAcceptanceRunner.swift`**：
   - 在 `run` 与 `runDetailed` 中继续调用 `openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)`；Step 6 若 `cache` 遵守 `CachePublicationPort`，先计算验证过的 `contentSha256` 再调 `publishDownload(...)`，否则仅对纯 mock `CacheManager` 测试替身保留原有 `cacheOwnershipLock` 分支。
   - **单一原子 `.rejected` 撤回（消除双事务分裂）**：在 `attemptConfirm(...)`（现 line 278-298）中，当 `cache is any CachePublicationPort` 时，遇 `.network(.leaseExpired)` / `.network(.leaseNotFound)`（409/404）**禁止预先调用 `journal.upsert(..., state: .rejected)`**，必须保持 `.confirmPending` 直接返回 `.rejected(e)`，交由所有调用方（`run`、`runDetailed`、`retryPendingConfirmations`）统一进入 `cache.retractRejectedLease(..., lastError: e.userMessage)` 在 `cacheQueue.sync` 单一 DB 写事务内原子将 journal 置为 `.rejected` 并撤回绑定/对象；仅纯 mock `CacheManager`（非 `CachePublicationPort`）分支保留原有 `journal.upsert(.rejected)`。
   - 专项验证：在 `CachePublicationAndCrashTests` / `DownloadAcceptanceRunnerIntegrationTests` 注入 `confirmPending` -> 网络 409/404 -> `retractRejectedLease` 事务异常回滚（模拟写前崩溃）→ 验证重启前 journal 仍停留 `.confirmPending` 且缓存文件/绑定无撕裂 → 重启调 `retryPendingConfirmations()` 后原子落盘 `.rejected` 与撤回。
4. **`AppContainer.swift`、`AppContainer+DebugSeed.swift` 与 6 处 Persistence 夹具同步迁移**：
   - 更新 `AppContainer.swift`：先建 `let db = try DefaultAppDB(dbPath: config.dbPath)`，随后 `let cache = try DefaultFileSystemCacheManager(cacheRoot: config.cacheRootDir, manifestStore: db, dbFactory: dbFactory)`，再执行 `#if DEBUG if debugSeedFixtures { try Self.seedDebugFixtures(db: db, cache: cache) } #endif`。
   - 升级 `CacheFixture.makeValidSqlite(schemaVersion:)` 使用 `TrainingSetSQLiteFixture` 生成真实 `meta` + `klines`（默认 v2），并完成 `DefaultFileSystemCacheManagerTests`、`CrossEndContractFixtureIntegrationTests`、`DownloadAcceptanceRunnerIntegrationTests`、`CoordinatorDiskEvictionRedlineTests`、`DebugFixtureDataTests` 与 `DefaultAppDB` 的构造/路径对齐（真实 Runner 与 Cache 共享同一 `DefaultAppDB`，不减少任何故障注入或回滚覆盖）。
5. **`InMemoryFakes.swift`**：同步补齐 `InMemoryCacheManager` 的 `bound_sha256`（由文件 URL/内容确定性派生）与不可变重绑拒绝、受保护全满拒写镜像。

Run（Slice 2A 发布/Runner 切片核验，含非 Adoption 的已迁移 Runner/集成测试）:
`swift test --package-path ios/Contracts --filter "CachePublicationAndCrashTests|DownloadAcceptanceRunnerIntegrationTests|CrossEndContractFixtureIntegrationTests|CoordinatorDiskEvictionRedlineTests|DebugFixtureDataTests|DownloadAcceptanceRunnerTests|InMemoryCacheManagerTests"`
Expected: PASS（上述非旧档收编的测试与全包编译零警告通过，准备进入 Slice 2B 补齐 Adoption 后统一收口 `DefaultFileSystemCacheManagerTests` 与 `CacheLegacyAdoptionTests`）。

#### 内部 Slice 2B：遗留缓存溯源收编与全引用兼容性守卫

- [ ] **Step 4: 编写并运行 `CacheLegacyAdoptionTests.swift` 确认失败（Red）**

逐项覆盖 Specs §3 与验收矩阵的全部场景：
```swift
// CacheLegacyAdoptionTests.swift
@Test("按 journal 溯源收编：live .stored/.confirmPending/.confirmed 设 has_local_owner=0 并补齐 journal SHA；真 direct/无 journal 设 has_local_owner=1")
func adoption_reconcilesLiveJournalVsLocalOwner_andBackfillsJournalSha() throws

@Test("已知仅 .rejected 旧路径：补齐 .rejected SHA，严禁 has_local_owner=1 且禁 fresh；有 pending 留 object 供续局，无保护即清；pre-.stored 孤儿安全回收")
func adoption_rejectedOnly_neverPromotesLocalOwnerOrFresh_andReclaimsPreStoredOrphan() throws

@Test("同 bytes 多旧路径 alias 物理去重：保留唯一 canonical storage_rel_path，多别名共享 cache_objects(S) 且事务后 unlink 非 canonical 冗余旧文件（实盘仅剩 1 份）；同键多不同 bytes/ID 置 conflicted 且留盘")
func adoption_sameBytesMultiAliasSharesObjectAndDedupsPhysicalFiles_differentBytesMarksConflicted() throws

@Test("deletion tombstone 与 legacy unlink 失败重启 GC：bound+boundSha+is_installed=0 不因同 SHA 他别名或旧 .confirmed 复活；遗留同名同 SHA 文件确认无引用后安全 unlink，未知/错 hash 保留不误删")
func adoption_respectsDeletionTombstone_andGCsStaleFailedUnlinkLegacyFileSafely() throws

@Test("损坏旧档留盘不入 cache_objects；未知/模糊归属 fail-safe 不虚构 lease；重启二次收编完全幂等")
func adoption_corruptFileKeptOnDisk_ambiguousFailSafe_andRestartIdempotent() throws

@Test("PendingTraining-only 规范旧名（含 .SZ 后缀，无 TrainingRecord）：错 stockCode 或错 startDatetime 且 maxTick 充足时拒 bind 且不清槽、不命中 isCorruptTrainingSet；正确文件锁定真实 digest")
func compatibility_canonicalPendingOnly_rejectsMismatchKeepingSlot_acceptsValidMatch() throws

@Test("PendingTraining-only 非规范旧名（含 DEBUG 命名或 YYYYMM）：严禁凭候选 meta 自述认证，保持 legacy_unbound；经可信 LeaseResponse/TrainingSetMetaItem 重下校验后合法晋升锁定 digest")
func compatibility_nonCanonicalPendingOnly_requiresTrustedLeaseRedownloadToPromote() throws

@Test("TrainingRecord / PendingReplay 全引用校验：错 stockCode/stockName/startYearMonth/不够 maxTick/缺 replay 周期均拒 bind 且不删槽；ref-less 健康 v2/v3 正常收编")
func compatibility_fullReferenceChecks_preserveSlotOnMismatch_adoptReflessV2V3() throws

@Test("现盘超 20 组旧档收编时不静默丢失，待退护后随 LRU 收敛至 <= 20；已归档记录不永久 pin 文件")
func adoption_over20LegacyFiles_preservesAllThenConvergesViaLRU() throws
```
Run: `swift test --package-path ios/Contracts --filter "CacheLegacyAdoptionTests"`
Expected: FAIL（`adoptLegacyCachesAndRunGC` 尚未实现）。

- [ ] **Step 5: 实现 `DefaultFileSystemCacheManager+Compatibility.swift` 与 `+Adoption.swift`**

实现要点：
1. **`DefaultFileSystemCacheManager+Compatibility.swift`**：
   - `parseCanonicalBackendFilename`：去 `.sqlite`/`.zip`（大小写不敏感）→ 找最右 `_` → 前缀非空（允许 `.SZ`/`.SH`/`.BJ`）→ 后缀全数字且代表完整 Unix epoch 秒（`>= 1_000_000_000`，明确拒绝 6 位 `YYYYMM` 或负数/0）。
   - `validate` 使用**同一个**已打开的 `reader` 获取 `meta` 与 `allCandles` 算 `maxTick`：
     - 校验全部 `references.records`：`meta.stockCode == r.stockCode`、`meta.stockName == r.stockName`、`TrainingSetPeriodSemantics.startYearMonth(from: meta.startDatetime) == (r.startYear, r.startMonth)`、`0 <= r.finalTick && r.finalTick <= maxTick`。
     - 校验 `references.pendingTraining`：`0 <= p.globalTickIndex <= maxTick`、全部 `op.globalTick ∈ 0...maxTick`、`JSONDecoder().decode(PositionManager.self, from: p.positionData)` 成功。
     - 校验 `references.pendingReplay`：同上 tick/ops/position 校验，且 `!(allCandles[rp.upperPeriod] ?? []).isEmpty && !(allCandles[rp.lowerPeriod] ?? []).isEmpty`。
     - 无 `TrainingRecord` 兜底且存在 `pendingTraining` 时：若存在 `trustedLeaseMeta`（重下恢复路径），校验 `meta.stockCode == trustedLeaseMeta.stockCode` 与规范名/版本一致；否则（Adoption 路径）仅对 `parseCanonicalBackendFilename` 成功者校验 `meta.stockCode == parsed.stockCode && meta.startDatetime == parsed.startDatetime`，不满足生成契约则返 `.keepLegacyUnbound`。
     - 不兼容处置：任何不匹配仅返回 `.keepLegacyUnbound` / `.markConflicted`，**绝不抛 `isCorruptTrainingSet` 命中错误、绝不清 pending 槽、绝不删文件**。
2. **`DefaultFileSystemCacheManager+Adoption.swift`**：
   - 在 `init` 中进入 `queue.sync` 扫描 `cacheRoot`（`<id>__<filename>`）与 `generations/v<N>/<id>__v<N>__<filename>`（含大小写混合 `.SQLITE`）。
   - 按规范 `(logicalFilename, schemaVersion)` 分组扫描结果；若同一键出现多个不同 `content_sha256`（或不同 ID 冲突字节），原子标记 `'conflicted'` 并留盘。
   - **Deletion tombstone 明确分流（先于兼容晋升执行）**：若 manifest 中目标 `(logicalFilename, schemaVersion)` 已处于 deletion tombstone（`binding_state == 'bound' && bound_sha256 != nil && is_installed == 0`），**绝不**置回 `is_installed = 1` 或 `has_local_owner = 1`，即使盘上存在原旧路径、历史 `.confirmed` journal 或同 SHA 他别名存活的 `cache_objects(S)` 亦禁止复活（仅新的合法 `publishDownload`/`store` 可重新激活）；对于遗留在该 tombstone 旧路径的物理文件 `P`，若 `cache_objects(bound_sha256)?.storageRelPath != P` 且实盘验证 SHA == `bound_sha256`、`activeReaderCounts[bound_sha256] == 0` 且无 `pending_*`/在途租约保护，则安全 `unlink(P)`；若 SHA 不符/未知/损坏则 fail-safe 留盘（存在冲突时标 `'conflicted'`），不删未知用户数据。
   - 按 `download_acceptance_journal` 精确匹配 `(normalized sqlite_local_path, training_set_id, schema_version)` 分流：live 租约（`.stored`/`.confirmPending`/`.confirmed`）vs `.rejected`-only vs pre-`.stored` 未发布孤儿 vs 无 journal 本地持有（`has_local_owner = 1`）。
   - **同 SHA 多旧路径 alias 物理去重**：若同字节 SHA 存在多个兼容旧路径（`P1, P2, ...`），`cache_objects(S)` 只保留唯一 canonical `storage_rel_path`（已有 `cache_objects(S)` 则延续其 `storage_rel_path`，否则取首个 canonical/兼容旧路径），各合法别名写入独立 `cache_bindings` 行指向同一 `S`。**DB 事务提交后，在同一次 `cacheQueue.sync` 内**遍历所有非 canonical 冗余同 SHA 旧路径 `P_dup != cache_objects(S).storage_rel_path`，逐一复核：(a) `P_dup` 实盘 SHA 仍等于 `S`，(b) `P_dup` 非任何 `cache_objects.storage_rel_path`，(c) `activeReaderCounts[S] == 0` 且无 `pending_*`/在途租约依赖该特定路径，全部满足才 `unlink(P_dup)`；若某 `unlink` 失败仅记录日志且绝不纳入可用清单，待后续启动 GC 依 manifest canonical 路径与 SHA 复核后安全回收。
   - 最后执行启动 GC（覆盖 `objects/` 物理孤儿、无 `cache_objects` 归属的遗留 `unlink` 失败旧路径——须经 manifest tombstone/SHA 匹配与零引用确认——及无引用非 `'bound'` 绑定，对未知坏档保持留盘不删）。
3. 将 `Compatibility` 接回 `DefaultFileSystemCacheManager+Publish.swift` 处理 `'legacy_unbound'` 重下晋升。

- [ ] **Step 6: 运行 Task 2+3 统一检查点完整 Host Swift 回归门禁（Green）并提交**

Run（从仓库根目录执行，沿用既有锁定包依赖 / 受控本地 offline 依赖；必须先过全包 Host Swift 回归——覆盖 `AppContainerDebugSeedTests`、`AppRouterSQLiteIntegrationTests`、`EpochLedgerIntegrationTests`、`AppContainerTests` 四组现有组合根/集成套件及全部新增/迁移缓存、Runner、Adoption 套件——再提交；如实记录实际测试结果，不额外附加非原有约束的“0 skipped”条件）:
```bash
swift test --package-path ios/Contracts
```
Expected: PASS（0 编译警告；完整 `KlineTrainerContractsTests` + `KlineTrainerPersistenceTests`——明确含 `AppContainerDebugSeedTests`、`AppRouterSQLiteIntegrationTests`、`EpochLedgerIntegrationTests`、`AppContainerTests` 与 `CachePublicationAndCrashTests`、`CacheLegacyAdoptionTests`、`DefaultFileSystemCacheManagerTests`、`DownloadAcceptanceRunnerIntegrationTests`、`CrossEndContractFixtureIntegrationTests`、`CoordinatorDiskEvictionRedlineTests`、`DebugFixtureDataTests`、`DownloadAcceptanceRunnerTests`、`InMemoryCacheManagerTests`——全部真实通过）

Commit（仅暂存本耦合检查点精确路径）:
```bash
git add ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Publish.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Compatibility.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Adoption.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/Internal/CacheSHA256.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheFixture.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultFileSystemCacheManagerTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CachePublicationAndCrashTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheLegacyAdoptionTests.swift
git commit -m "feat(cache): implement immutable store, legacy adoption, and migrate all cache callers and fixtures"
```

---

### Task 4: 选读一体租约（`LeasedTrainingSetReader`）、共享 live owner verifier、`PendingSlotCleaner` 与并发验证

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/LeasedTrainingSetReader.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager.swift`（实现 `CacheLeaseProviding`：`acquirePublishedReader`、`acquireRandomPublishedReader`、`acquireMetadataReader`、`releaseReaderLease`、`evictCorruptBoundSlot`、`convergeInstalledCapacityIfNeeded`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift`（支持带 `expectedSha256` + `dbFactory` 经 `cacheQueue` 二次实盘重验清理；保留纯 mock `CacheManager` 退路供旧 Contracts 单元测试使用）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`（`loadNextValidNormalTrainingSet`、`resumePending`、`pendingCheckpointStatus`、`inspectCachedItems` 切到 `acquirePublishedReader` 并按 `CacheReadPurpose` 传参；在 `finalize`、`discardSession`、损坏清槽与 `endSession` 事务提交后调用 `convergeInstalledCapacityIfNeeded()`；并在 `#if DEBUG TrainingSessionCoordinator.preview()` 将同一 `pending` 与 `pendingReplayRepo` 接入 `InMemoryCacheManager` 的 shared owner verifier）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`（`replay` 传 `.freshReplay`、`resumePendingReplay` 传 `.pendingResume(.replay(recordId:startedAt:))`，并在 `replaySettlementPayload` / 损坏清槽事务提交后触发 `convergeInstalledCapacityIfNeeded()`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`（`review` 与 `resumePendingReview` 经 `openAndVerifyReviewSession` 统一传 `.review`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`（保持 `makeAndActivateNormalEngine` / `setActiveSessionCore` 在构造成功后释放或移交租约并正确 `close()`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift`（`CacheSetMetadataReader` 优先走 `CacheLeaseProviding.acquireMetadataReader`，加锁读取受租约保护）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`（在 `InMemoryPendingTrainingRepository` / `InMemoryPendingReplayRepository` 补齐无副作用只读 `peekPersistedOwnerSnapshot()`，实现 `RepositoryBackedPendingSlotVerifier: CachePendingSlotOwnerVerifying`，并让 `InMemoryCacheManager` 遵循 `CacheLeaseProviding`、默认未接线 verifier 时 fail-closed 拒读）
- Modify (`rg` 核实全仓使用 `InMemoryCacheManager` 协同 `InMemoryPending*Repository` 跑 resume/checkpoint 的真实测试夹具，显式接入共享同一个 `pending`/`pendingReplay` 实例的 verifier；不设默认放行旁路):
  - `ios/Contracts/Tests/KlineTrainerContractsTests/PersistenceIntegrationFixtures.swift`（`makeCoordinator`、`makeProvenanceCoordinator`，同时自动覆盖 `CacheTouchOnUseTests` 的运行时 `saveProgress -> resumePending` 链路）
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift`、`CoordinatorReplayPersistenceTests.swift`、`AppRouterCacheManagementTests.swift`、`TrainingSessionCoordinatorTests.swift`、`TrainingSessionCoordinatorConstructionTests.swift`
  - 其余直接构造 `TrainingSessionCoordinator(cache: InMemoryCacheManager(), ...)` 测试夹具：`TrainingSessionProvenanceTests.swift`、`TrainingSessionFenceTests.swift`、`TrainingSessionCrossFeatureTests.swift`、`TrainingSessionStartTickIntegrationTests.swift`、`FinalizeAlertSafeExitTests.swift`、`TrainingEngineMultiGridTests.swift`、`ReviewPersistenceTests.swift`、`DrawingSignatureTests.swift`、`DrawingUndoStackTests.swift`、`UI/TrainingSessionLifecycleTests.swift`、`Indicators/CoordinatorIndicatorConfigSeedingTests.swift`、`Models/MultiGridZoomStateTests.swift`、`AppRouterTests.swift`、`AppRouterAnalyticsTests.swift`、`AppRouterEpochsTests.swift`
  - Persistence 包内使用 `InMemoryCacheManager` 的测试：`CoordinatorDiskEvictionRedlineTests.swift`、`CoordinatorCapitalIntegrationTests.swift`、`CoordinatorDefaultStylePersistTests.swift`、`CoordinatorLossyPreserveTests.swift`、`DrawingSessionGlobalDefaultsTests.swift`、`ReviewEmptyClearSQLiteTests.swift`、`SessionPeriodCoordinatorIntegrationTests.swift`
- Test: Create `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheReadLeaseConcurrencyTests.swift`

**Interfaces:**
- Consumes: `CacheManifestDAO`、`CacheLeaseProviding`、`CachePendingSlotOwnerVerifying`、`TrainingSetDBFactory`、`CachePendingSlotOwner`、`CacheReadPurpose`
- Produces:
  - `internal final class LeasedTrainingSetReader: TrainingSetReader, @unchecked Sendable`（仅保留在 `KlineTrainerPersistence` 模块内部实现，`CacheLeaseProviding` 签名对外返回 `any TrainingSetReader`；持 `contentSha256`、`file: TrainingSetFile`、原子 `released` 标志；`close()` 关底层 reader 后同步入 `cacheQueue` 减计数并在无归属且归 0 时 `unlink` + 调 `convergeInstalledCapacityIfNeeded()`；`deinit` 关底层 reader 并用 `queue.async` 安全减计数+条件 `unlink`+容量收敛，绝不在 `cacheQueue` 死锁）
  - `DefaultFileSystemCacheManager.acquirePublishedReader(filename:expectedSchemaVersion:purpose:dbFactory:) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)`（`freshNormal`/`freshReplay`/`review` 同等要求 `isInstalled && freshOwnership`；`pendingResume`/`checkpointValidation` 按 `CachePendingSlotOwner`/`sessionKey` 精确核验当次槽归属；`metadataInspection` 仅设置页只读保留项、禁 tombstone、无新局权限且保持盲测脱敏）
  - `RepositoryBackedPendingSlotVerifier: CachePendingSlotOwnerVerifying`（直接持有调用方/coordinator 同源的 `InMemoryPendingTrainingRepository` & `InMemoryPendingReplayRepository` 读取当时持久化槽位）
  - `PendingSlotCleaner.evictCorruptSlot(file: TrainingSetFile, reasonError: Error) throws -> Bool`（真坏清槽返 `true` 并触发容量收敛；已健康或换绑保旧槽并抛可重试错）

- [ ] **Step 1: 编写失败测试（`CacheReadLeaseConcurrencyTests.swift`）**

```swift
// CacheReadLeaseConcurrencyTests.swift
@Test("fresh 资格同等性：freshNormal、freshReplay 与普通 review 均要求 is_installed == 1 且真实 fresh ownership，均拒绝 rejected-only 保护残留；metadataInspection 仅设置页只读、禁 tombstone、无开局权限且盲测脱敏")
func freshEntrypoints_normalReplayAndReview_requireInstalledAndFreshOwnership_forbiddingRejectedOnlyAndTombstone() async throws

@Test("pending 精确所有者门禁：同文件/同 SHA 下 Normal 与 Replay 持有匹配槽 vs foreign/错 sessionKey/错 (recordId, startedAt) 槽，以及未接 verifier 默认拒绝，真实自身 saveProgress/resume/checkpoint 可读而 foreign 槽与未发布裸盘一律拒读 (.fileNotFound)")
func pendingResumeAndCheckpoint_requireExactSlotOwnerIdentity_rejectingForeignOrUnwiredVerifier() async throws

@Test("LeasedTrainingSetReader 生命周期与原已持 reader：活跃读取期间保护不被删/淘汰；close() 与 async deinit 减至 0 后触发延迟 unlink 与非重启 >20 容量收敛")
func readerLeaseLifecycle_protectsWhileActive_releasesAndConvergesOver20WithoutRestart() async throws

@Test("PendingSlotCleaner 队列内实盘重验：空 klines 或真损坏 + SHA 一致时清槽退护；外部已健康或已换绑时保旧槽并抛错，绝不走 fresh path")
func pendingSlotCleaner_revalidatesDiskInsideCacheQueue_preservesSlotIfHealthyOrRebound() async throws

@Test("并发竞态（TSan）：select->new bytes/open、acquire->evict、release->republish、same digest GC race 全程零数据竞态与零误删")
func concurrencyRaces_selectOpen_acquireEvict_releaseRepublish_sameDigestGC_safeUnderTSan() async throws
```

- [ ] **Step 2: 运行测试确认失败（Red）**

Run（从仓库根目录执行）: `swift test --package-path ios/Contracts --filter "CacheReadLeaseConcurrencyTests"`
Expected: FAIL（`LeasedTrainingSetReader` 与 `acquirePublishedReader` 尚未实现）。

- [ ] **Step 3: 实现 `LeasedTrainingSetReader`、全入口收敛与 `InMemoryCacheManager` 共享 live owner verifier**

1. **实现 `LeasedTrainingSetReader.swift` 与 `DefaultFileSystemCacheManager` 读租约及容量收敛**：
   - **`acquirePublishedReader(filename:expectedSchemaVersion:purpose:dbFactory:)`**：在 `cacheQueue.sync` 内查询 `cache_bindings`（`legacy_unbound` / `conflicted` / 无行直接抛 `.trainingSet(.fileNotFound)` 不清槽）：
     - 若 `purpose ∈ {.freshNormal, .freshReplay, .review}`（**Normal、History Replay 与 Review 严格同等资格**）：**必须要求 `binding_state == .bound && isInstalled == true && (hasLocalOwner == true || liveJournal != nil)`**（仅认 `.stored`/`.confirmPending`/`.confirmed` 真实 fresh 归属）；`rejected`-only（哪怕因 `pending_*` 护盘而磁盘存在 `cache_objects`）与 deletion tombstone（`isInstalled == false`）一律抛 `.trainingSet(.fileNotFound)`，严禁借同 SHA 他别名或 `rejected-only` 残留开启；
     - 若 `purpose == .metadataInspection`：仅用于设置管理页展示保留对象的只读元数据检视（`CacheSetMetadataReader`），要求 `binding_state == .bound && isInstalled == true`（严格禁止 deleted tombstone），**不授予**任何 Normal/Replay/Review 新局权限，且维持 `HomeContent.anonymousResumeSubtitle` 与 `DisplayTextSanitizer` 盲测脱敏隔离；
     - 若 `purpose == .pendingResume(owner)` 或 `purpose == .checkpointValidation(sessionKey)`：要求 `binding_state == .bound`、`boundSha256 != nil`、存在 `cache_objects(boundSha256)`，**且**必须在同一 `cacheQueue` 事务内通过 `manifestStore.verifyPendingSlotOwner(resolvedOwner, logicalFilename: filename, schemaVersion: expectedSchemaVersion)` 严格核验调用方本次捕获的精确槽身份——`.normal(sessionKey)` / `.checkpointValidation(sessionKey)` 匹配 `pending_training(session_key, training_set_filename, training_set_schema_version)`，`.replay(recordId, startedAt)` 匹配 `pending_replay(record_id, started_at, training_set_filename, training_set_schema_version)`（可合法读取受保护的 `.rejected`-only bytes 续局；**严禁**只查“是否存在任一匹配该文件名的 `pending_*`”，防止 foreign `sessionKey` / 错 `recordId`+`startedAt` / 跨模式串槽借同 SHA 伪续局）。
     - 用调用方传入的 `dbFactory.openAndVerify` 验证 `storageRelPath` 与流式 SHA-256 == `bound_sha256`（不符或损坏抛 `.persistence(.dbCorrupted)` 交 `PendingSlotCleaner`）；`activeReaderCounts[sha] += 1`；更新 `last_accessed_at_ns`；返回 `(file, LeasedTrainingSetReader(...) as any TrainingSetReader)`。
   - **`acquireRandomPublishedReader(dbFactory:)`**：仅筛选 `is_installed == 1 && binding_state == 'bound'` 且满足 fresh 资格（`has_local_owner == 1` 或 live 非 `.rejected` journal），逐项实盘校验后用传入 `dbFactory` 返回 `(file, reader)`。
   - **`acquireMetadataReader(for file:dbFactory:)`**：内部转调 `acquirePublishedReader(filename: file.filename, expectedSchemaVersion: file.schemaVersion, purpose: .metadataInspection, dbFactory: dbFactory)`。
   - **`releaseReaderLease(sha256:synchronous:)`**：`synchronous` 走 `queue.sync`（`close()` 调用），否则走 `queue.async`（`deinit` 兜底）；计数减至 0 后检查 `manifestStore.fetchObject(sha256:)` 是否已无归属才 `unlink` 精确路径，并调用 `convergeInstalledCapacityLocked()`（确保未持锁 DB 回调）。
   - **退护超容非重启收敛 `convergeInstalledCapacityIfNeeded()`**：在 `cacheQueue.sync` 内执行单写事务，当 `is_installed == 1` 数 `> maxCachedSets (20)` 时按 `(last_accessed_at_ns, content_sha256)` 逐一淘汰未受 `pending_*`/在途租约/`activeReaderCounts` 保护的最旧安装绑定，并在事务提交后于 `cacheQueue` 内安全 `unlink` 失去全部引用的物理文件（绝不在 DB 事务内回调 cache，也不持锁跨 `await`）；Task 5 落位 `CacheDeletionPort` 后再同步将 `delete(_:)` 收口至 `deleteCachedBinding(..., protectionFallback: .unknown)`。
2. **修改 `PendingSlotCleaner.swift` 与 `TrainingSessionCoordinator*.swift`**：
   - `TrainingSessionCoordinator` 全入口显式传入自身注入的 `dbFactory` 与精确类型化 `CacheReadPurpose`：`loadNextValidNormalTrainingSet`（`acquireRandomPublishedReader`）、`resumePending`（`.pendingResume(.normal(sessionKey: pending.sessionKey))`）、`pendingCheckpointStatus`（`.checkpointValidation(sessionKey: key)`，读取验证后 `defer { reader.close() }`）、`replay`（`.freshReplay`）、`resumePendingReplay`（`.pendingResume(.replay(recordId: pending.recordId, startedAt: pending.startedAt))`）、`review` / `resumePendingReview`（经 `openAndVerifyReviewSession` 传 `.review`）；已有会话持有的 `activeReader` 保持不变直至 `endSession()` 关租约。
   - 在 DB 事务提交返回之后（严格遵循 `cacheQueue -> dbQueue` 单向边界，DB 事务完成后再独立调用 `cacheQueue`），于 `finalize`、`discardSession`、`replaySettlementPayload`、`resumePending`/`resumePendingReplay` 损坏清槽分支与 `endSession` 调 `try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()`。
   - `PendingSlotCleaner` 捕获 `isCorruptTrainingSet` 或 SHA 失配时，若 `cache` 遵守 `CacheLeaseProviding`，带 `(file.filename, file.schemaVersion, expectedSha256: file.contentSha256, dbFactory: dbFactory)` 调用 `evictCorruptBoundSlot`：在 `cacheQueue.sync` 内重核绑定、`expectedSha256` 并重跑 `openAndVerify + loadMeta + loadAllCandles + 流式 SHA-256`：真坏才清槽、移除绑定/`cache_objects` 并在释放保护后触发 `convergeInstalledCapacityIfNeeded()`；健康或换绑保槽并抛可重试错。
3. **修改 `CacheManagementService.swift`、`InMemoryFakes.swift` 与全量测试/Preview 夹具对齐（共享 live owner verifier，禁止独立人工 owner 注册表）**：
   - `CacheSetMetadataReader.read` 保留 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 引用；当注入 `CacheLeaseProviding` 时通过 `acquireMetadataReader(for: file, dbFactory: dbFactory)` 读元数据并 `defer { reader.close() }`。
   - **`InMemoryCacheManager`（`InMemoryFakes.swift`）遵循 `CacheLeaseProviding` 且使用共享 live owner verifier**：
     - 在 `InMemoryPendingTrainingRepository` 与 `InMemoryPendingReplayRepository` 增加内部无副作用只读快照方法 `peekPersistedOwnerSnapshot()`（在各自 `lock` 内读取真实已落盘 `pending`，**绝不**消费一次性故障注入 `_failNextLoadPending` / `_failNextLoadReplay`），并提供 `RepositoryBackedPendingSlotVerifier(pendingTraining:pendingReplay:)`（直接引用同实例 repo，运行中 `saveProgress`/`saveReplay`/`clearPending`/`clearReplay`/`reset` 实时生效，无需每次保存手动同步额外 owner 注册表）；
     - `InMemoryCacheManager` 新增可选构造参数/装配方法（`init(pendingOwnerVerifier: (any CachePendingSlotOwnerVerifying)? = nil)` / `attachPendingRepositories(training:replay:)`）：当 `.pendingResume` 或 `.checkpointValidation` 到来时，若 `pendingOwnerVerifier == nil` **直接 fail-closed 抛 `.trainingSet(.fileNotFound)`**（绝不默认放行未注册/未接线调用）；仅当 verifier 真实读出当下持久化槽位完全匹配 `(sessionKey 或 recordId+startedAt, filename, schemaVersion, boundSha256)` 时方才放行；同时镜像 `hasLocalOwner || liveJournal` 与 `rejectedOnly` 使 `.freshNormal`/`.freshReplay`/`.review` 同等拒绝 `rejectedOnly`；
     - 所有读租约方法直接使用调用方传入的 `dbFactory.openAndVerify(...)` 打开 reader（并在包装 `close`/释放后减 `activeReaderCounts`），完整保留 `PreviewTrainingSetDBFactory` 的自定义 candles、meta、`corruptFilenames` 与 `openErrorAll` 语义；
     - **同一任务完成全量 `InMemoryCacheManager` 夹具迁移**：在 `TrainingSessionCoordinator.preview()`（`TrainingSessionCoordinator.swift:457-472`）、`PersistenceIntegrationFixtures`（`makeCoordinator` / `makeProvenanceCoordinator`，自动覆盖 `CacheTouchOnUseTests`）及上述 Files 所列全部 Contracts / Persistence 测试夹具中，将同一 `pending` 与 `pendingReplay` 实例注入 `InMemoryCacheManager` 的 `RepositoryBackedPendingSlotVerifier`（`SettingsPanel.swift` `#Preview` 无 pending 场景保持 unwired 自然 fail-closed）。

- [ ] **Step 4: 运行目标及全量 Contracts + Persistence 测试验证通过（Green，含 TSan）**

Run（从仓库根目录执行；`swift test --help` 已核实支持 `--sanitize thread`，完成 `InMemoryCacheManager` 共享 verifier 与夹具迁移后必须立即跑完整个 `swift test --package-path ios/Contracts` 验证无任何旧 resume/checkpoint 测试退化）:
```bash
swift test --package-path ios/Contracts --filter "CacheReadLeaseConcurrencyTests|CacheTouchOnUseTests|CoordinatorReplayPersistenceTests|TrainingSessionPersistenceTests|AppRouterCacheManagementTests"
swift test --package-path ios/Contracts
swift test --package-path ios/Contracts --sanitize=thread --filter "CacheReadLeaseConcurrencyTests"
```
Expected: PASS（`Sources/` 0 编译警告，全量 Contracts & Persistence 测试全绿，TSan 0 data races；若宿主工具链/沙箱下 `--sanitize=thread` 无法执行，须明确记录实际限制并由 `CacheReadLeaseConcurrencyTests` 确定性并发/屏障/高频竞态压测全量覆盖）。

Commit（仅暂存本任务精确路径）:
```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/LeasedTrainingSetReader.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
  ios/Contracts/Tests/
git commit -m "feat(coordinator): unify leased readers, shared live pending owner verifier, and post-commit capacity convergence"
```

---

### Task 5: 队列内逻辑单删/全清/tombstone/共享别名、`AppRouter` 收敛与启动 GC

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Delete.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Adoption.swift`（联调核对 deletion tombstone + legacy `unlink` 失败遗留文件的启动安全 GC）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift:330-445`（`deleteCachedSet`、`clearDeletableCachedSets`、`loadCacheInventory` 收敛至 `CacheDeletionPort` 队列原子原语，传入 `coordinator.inspectCacheTargetProtection()` 作 fallback，配合 `CacheSetMetadataReader` 受租约保护读取元数据）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift:104-228`（`deleteArchivedEpoch`、`resetAllProgressAndReload`、`updateInitialCapitalAndResetAndReload`、`forceResetSettingsAndReload` 在账本重置/epoch 清理 DB 提交成功后调用 `convergeInstalledCapacityIfNeeded()` 再 `performLoadHome()`，使首页计数即时收敛 `<= 20` 无需重启）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`（`InMemoryCacheManager` 完整实现 `CacheDeletionPort` 共享别名、`expectedSha256` 校验与精确 `freedBytes` 镜像）
- Test: Create `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheDeletionAndSharedAliasTests.swift`

**Interfaces:**
- Consumes: `CacheManifestDAO`、`CacheLeaseProviding`、`CacheDeletionPort`、`TrainingSessionCoordinator`、`CacheProtectedTarget`、`CacheTargetProtectionState`
- Produces:
  - `DefaultFileSystemCacheManager: CacheDeletionPort`
  - `DefaultFileSystemCacheManager.deleteCachedBinding(logicalFilename: String, schemaVersion: Int, expectedSha256: String?, protectionFallback: CacheTargetProtectionState) throws -> CacheDeleteOutcome`
  - `DefaultFileSystemCacheManager.clearDeletableCachedBindings(protectionFallback: CacheTargetProtectionState) throws -> CacheClearOutcome`
  - `DefaultFileSystemCacheManager.inspectInventoryWithProtection(protectionFallback: CacheTargetProtectionState) throws -> (items: [TrainingSetFile], protection: CacheTargetProtectionState)`

- [ ] **Step 1: 编写失败测试（`CacheDeletionAndSharedAliasTests.swift`）**

```swift
// CacheDeletionAndSharedAliasTests.swift
@Test("共享 SHA 别名删除与 tombstone 禁开：删 B1 逻辑计数 +1 且 freedBytes == 0，B2 仍可读；重启收编及直接 Replay/Review B1 均被拒且 retryPendingConfirmations 不复活，仅新合法 publish 后重激活")
func deleteSharedAlias_marksTombstone_blocksReplayReviewAndResurrection_untilLegitimateRepublish() async throws

@Test("受保护别名禁删与最后归属物理释放：有 pending/activeReader 阻断 .blockedByPending；退护后再删最后归属 B2 时实盘文件数归零且 freedBytes == 实际字节")
func deleteProtectedAlias_blockedByPendingOrReader_thenUnlinksLastPhysicalFile() async throws

@Test("AppRouter 锁外快照非授权：UI 快照后并发产生 pending 或 activeReader，deleteCachedSet 队列内重核并返回 .blockedByPending 且不误改 DB/磁盘")
func appRouterDelete_staleSnapshotBlockedInsideCacheQueueWhenPendingOrReaderAppears() async throws

@Test("legacy 路径 unlink 失败与重启 GC：原地 legacy 文件删后 unlink 失败即时从 listAvailable/Replay/Review 隐身；重启仅对非共享 canonical 且同 SHA 无引用的遗留文件安全 unlink，实盘文件数与共享 B2 均完整验证")
func clearAll_legacyUnlinkFailureHidesTombstone_andStartupGCGathersOrphanWithoutTouchingSharedCanonical() async throws
```

- [ ] **Step 2: 运行测试确认失败（Red）**

Run（从仓库根目录执行）: `swift test --package-path ios/Contracts --filter "CacheDeletionAndSharedAliasTests"`
Expected: FAIL（`deleteCachedBinding` / `clearDeletableCachedBindings` 尚未实现）。

- [ ] **Step 3: 实现 `DefaultFileSystemCacheManager+Delete.swift`、`AppRouter*.swift` 与 `InMemoryFakes.swift` 完整镜像**

1. **`DefaultFileSystemCacheManager+Delete.swift`**：
   - `deleteCachedBinding(logicalFilename:schemaVersion:expectedSha256:protectionFallback:)` 在 `queue.sync` 内跑单写事务（`DefaultFileSystemCacheManager` 忽略 `protectionFallback`，直接在同事务读取权威 `pending_training`/`pending_replay`）：
     - 核对 `is_installed == 1`、`bound_sha256 == expectedSha256`（若提供）；
     - 核对无 `pending_training` / `pending_replay`（按文件名+版本或 `bound_sha256` 保护当前绑定）、无在途 `.stored`/`.confirmPending` 租约、且 `activeReaderCounts[sha, default: 0] == 0`；
     - 任何 `pending_*` 读取损坏返回 `.blockedByProtectionUnknown`；受保护返回 `.blockedByPending`；
     - 允许删除则置目标绑定 `is_installed = 0, has_local_owner = 0`（保留 `bound_sha256`，形成 deletion tombstone）；仅当再无其它 `is_installed == 1` 绑定引用该 `sha`、无 `pending_*`/在途租约/活跃 reader 时，删除 `cache_objects(sha)` 并在事务外按精确 `storage_rel_path` `unlink`；`freedBytes` 仅在实际 `unlink` 成功时计入物理文件字节数（未 `unlink` 或 `unlink` 失败计 `0`）。
   - `clearDeletableCachedBindings(protectionFallback:)` 在单次 `queue.sync` 内枚举已安装绑定并逐项按同一规则提交，精确累计 `deletedCount`（逻辑组）、`skippedProtectedCount`、`failedCount` 与 `freedBytes`（每个被实际 `unlink` 的物理文件只计一次）。
   - 若某 legacy 绑定直接以原旧路径作为 `storage_rel_path` 删除时 `unlink` 失败（如瞬时权限/文件占用），目标已通过 manifest 置 `is_installed = 0` 即刻从 `listAvailable`/`pickRandom`/Replay/Review 彻底隐身；下一次启动 `adoptLegacyCachesAndRunGC()` 识别该旧路径对应的 tombstone（`bound && bound_sha256 != nil && is_installed == 0`），仅在实盘 SHA == `bound_sha256`、非任何 `cache_objects.storage_rel_path` 且零 `activeReaderCounts`/保护时安全 `unlink`，遇未知错误/不匹配字节保留不删。
2. **`AppRouter.swift` 与 `AppRouter+Epochs.swift`**：
   - `deleteCachedSet(_:)` 与 `clearDeletableCachedSets()` 在 `@MainActor` 检查 `guard activeTraining == nil` 后，传入 `coordinator.inspectCacheTargetProtection()` 作为 `protectionFallback` 调用 `(cache as? any CacheDeletionPort)` 队列原子原语（保持 `AppRouterCacheManagementTests` 中 `failNextLoadPending` 测试契约，而生产 `DefaultFileSystemCacheManager` 完全在 `cacheQueue` 单写事务实核 DB）；`loadCacheInventory()` 优先通过 `inspectInventoryWithProtection(protectionFallback:)` 获取队列一致列表并交由 `CacheSetMetadataReader`（带 `CacheLeaseProviding` 租约）读取展示元数据。
   - `AppRouter+Epochs.swift` 中 `resetAllProgressAndReload`、`updateInitialCapitalAndResetAndReload`、`forceResetSettingsAndReload`、`deleteArchivedEpoch` 在账本/pending 重置 DB 事务提交返回后、`performLoadHome()` 之前，调用 `convergeInstalledCapacityIfNeeded()` 保证超 20 旧档退护即刻收敛（无重启、无 DB->cache 锁反转）。

- [ ] **Step 4: 运行当前与完整 Contracts 测试验证通过（Green）并提交**

Run（从仓库根目录执行；完成 `InMemoryCacheManager` 全协议实现后必须立即执行完整 `swift test --package-path ios/Contracts` 验证旧有 Contracts 覆盖率与 Persistence 集成无回归）:
```bash
swift test --package-path ios/Contracts --filter "CacheDeletionAndSharedAliasTests|AppRouterCacheManagementTests"
swift test --package-path ios/Contracts
```
Expected: PASS（新增测试与全部既有 Contracts & Persistence 测试全绿）

Commit（仅暂存本任务精确路径）:
```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Delete.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Adoption.swift \
  ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift \
  ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheDeletionAndSharedAliasTests.swift
git commit -m "feat(router): move cache single/batch deletion and shared-alias byte accounting into atomic cacheQueue"
```

---

### Task 6: 新增端到端组合根/重置集成用例、Catalyst 基线与全门禁验收

**Files:**
- Create / Update (仅新增端到端验收场景，构造器与既有 6 个 Persistence 夹具已于 Task 2+3 完成):
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift`（新增重启收编早于 `seedDebugFixtures` 与空白库首次 `DebugSeed` 幂等验证）
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppRouterSQLiteIntegrationTests.swift`（补充真实 `DefaultAppDB + DefaultFileSystemCacheManager` 超 20 组受保护重置/删 epoch/清 pending 非重启收敛与删除字节提示端到端测试；保持 `AppRouterCacheManagementTests.swift` 纯 `InMemoryCacheManager` 镜像覆盖）
- Modify (仅在实测 Catalyst 结果与 `xcresult` 核对后按实际格式更新):
  - `.github/scripts/catalyst-total-baseline.txt`（单行整数：实际执行的 `swift-testing` 总用例数）
  - `.github/scripts/catalyst-uikit-baseline.txt`（**逐行 UIKit 测试名清单**，对齐 `uikit-expected-tests.py` 输出格式，非数字；若无新增 UIKit-gated `@Test` 则保持 291 行不变）
  - `.github/scripts/catalyst-gate.test.sh` 及裁剪真实 fixture（`.github/scripts/fixtures/pass-main-current.log`、`all-passed.tests.json`，仅当实际总用例数离开当前 `3153 ± 30` 或 UIKit 测试清单变化导致活基线用例漂移时，用真实本次 Catalyst 构建日志重裁并同步）

**Interfaces:**
- Consumes: Task 1–5 全部产物与 `AppContainer` 组合根
- Produces: 新增端到端验收用例、全量 Host `swift test`、Mac Catalyst 门禁、iOS Simulator App 构建、后端 `pytest`、质量扫描与运行态 UI 体验验证

- [ ] **Step 1: 编写新增端到端集成验收用例并确认红→绿（`AppContainerDebugSeedTests`、`AppRouterSQLiteIntegrationTests`）**

在 `AppContainerDebugSeedTests.swift` 与 `AppRouterSQLiteIntegrationTests.swift` 中补充真实重启/收编、账本重置非重启超容收敛与缓存管理端到端场景（确认新增验证逻辑先于实现校验或真实断言通过）：
```swift
@Test("AppContainer 重启收编早于 seedDebugFixtures：已有 legacy 缓存重启后直接可用且不触发重复 seed；首次空白 DebugSeed 幂等写入并准确计入首页计数")
func appContainerInit_adoptsLegacyBeforeDebugSeed_andFreshDebugSeedIsIdempotent() async throws

@Test("超 20 受保护旧档重置退护：resetAllProgress/deleteArchivedEpoch/清 pending 后无需重启即收敛至 <= 20 并刷新首页 availableCacheCount")
func appRouter_over20ProtectedSets_convergesWithoutRestartAfterResetOrPendingClear() async throws
```

- [ ] **Step 2: 运行全量 Host Swift（含 Persistence）与后端守卫检查**

Run（从仓库根目录以子 shell/显式包路径执行，避免工作目录嵌套）:
```bash
bash scripts/check_app_schema_drift.sh
swift test --package-path ios/Contracts
swift test --package-path ios/Contracts --sanitize=thread --filter "CacheReadLeaseConcurrencyTests|CachePublicationAndCrashTests|CacheDeletionAndSharedAliasTests"
(cd backend && python3 -m pytest tests/test_frozen_contract_texts.py tests/test_qmt_pilot_db.py tests/test_publish_bundle.py tests/test_sync_state_models.py tests/test_prod_ops_hardening.py -q)
```
（若本地 Python 环境具备全量依赖则加跑 `(cd backend && python3 -m pytest tests/ -q -rs)`；若缺失非相关可选依赖，优先复用仓库既有环境/CI，如实记录实际 skip 原因且不得跳过 M0.1 守卫，严禁新装收费依赖或访问生产；若 `--sanitize=thread` 在宿主环境受限，须明确记录并由确定性并发测试验证。）
Expected: Host `swift test`（覆盖 `KlineTrainerContractsTests` + `KlineTrainerPersistenceTests`）全部通过、`Sources/` 0 编译警告、M0.1 后端守卫通过。

- [ ] **Step 3: 运行 Mac Catalyst 门禁、iOS Simulator App 构建与基线同步**

说明：对齐现有 CI（`.github/workflows/catalyst-build.yml`），Catalyst 门禁通过 `-only-testing:KlineTrainerContractsTests` 执行（编译两个 test target 并运行 `KlineTrainerContractsTests`，而 `KlineTrainerPersistenceTests` 运行时由 Step 2 Host `swift test` 承担）。每次运行使用唯一 `RUN_ID` 对应独立的 `derived` / `log` / `xcresult` 路径，且调用 `catalyst-gate.sh` 时必须注入 `CATALYST_RESULT_BUNDLE` 指向本次实际 `.xcresult`（离线环境可传既有的受控本地 `-clonedSourcePackagesDirPath <offline-SourcePackages>`，勿将个人路径写入仓内文件）。

Run（从仓库根目录使用子 shell 执行）:
```bash
RUN_ID="wp-a10-$(date +%Y%m%d-%H%M%S)-$$"
CAT_DERIVED="/tmp/derived-$RUN_ID"
CAT_LOG="/tmp/catalyst-$RUN_ID.log"
CAT_XCRESULT="/tmp/catalyst-$RUN_ID.xcresult"
APP_DERIVED="/tmp/app-derived-$RUN_ID"
APP_LOG="/tmp/app-build-$RUN_ID.log"

(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath "$CAT_DERIVED" \
  -resultBundlePath "$CAT_XCRESULT" 2>&1 | tee "$CAT_LOG")
```
从本次 `$CAT_LOG` 与 `xcrun xcresulttool get test-results tests --path "$CAT_XCRESULT" --format json` 核对实际 `swift-testing` 汇总与 XCTest 计数：
- 仅当实际汇总数离开当前 `3153 ± 30` 或按需精确对齐时，将整数写入 `.github/scripts/catalyst-total-baseline.txt`；
- **注意格式**：`.github/scripts/uikit-expected-tests.py` 输出的是 **UIKit-gated 测试名清单**（用于写入/核对 `.github/scripts/catalyst-uikit-baseline.txt` 的文本行列表，**绝对不能**把测试名列表当数字或将数字写入该名字清单）；
- 若改动了 `catalyst-total-baseline.txt`（超出 `3153 ± 30`）或 `catalyst-uikit-baseline.txt`，须同步按本次真实 Catalyst 日志与结果包重裁 `.github/scripts/fixtures/pass-main-current.log`、`all-passed.tests.json` 及 `.github/scripts/catalyst-gate.test.sh` 活基线断言，再运行门禁：
```bash
bash .github/scripts/catalyst-gate.test.sh
CATALYST_RESULT_BUNDLE="$CAT_XCRESULT" bash .github/scripts/catalyst-gate.sh "$CAT_LOG"
set -o pipefail && xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$APP_DERIVED" \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$APP_LOG"
grep -F "** BUILD SUCCEEDED **" "$APP_LOG"
```
Expected: `GATE PASS`（`Sources/` 0 编译警告）、`catalyst-gate.test.sh` 全绿、App target `** BUILD SUCCEEDED **`。

- [ ] **Step 4: 提交 Task 6 并运行代码质量观察检查（含全部业务与测试变更）**

提交（仅暂存本任务新增验收测试与基线精确路径）后运行 `--head HEAD` 增量质量检查（若在提交前预查，则不传 `--head HEAD` 以包含工作区未提交变更）：
```bash
git add ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/AppRouterSQLiteIntegrationTests.swift \
  .github/scripts/catalyst-total-baseline.txt \
  .github/scripts/catalyst-uikit-baseline.txt \
  .github/scripts/catalyst-gate.test.sh \
  .github/scripts/fixtures/
git commit -m "test(e2e): add container seed and reset convergence integration tests and update Catalyst baseline"
./scripts/quality-check.sh --incremental --swift --python --shell --base origin/main --head HEAD --enforce-mode observe
```
按 `engineering-quality` 审视增量报告（`.swiftlint.yml` 的 `500/60/10` 仅作观察警告筛查阈，不作阻断门禁；修复真实复杂度/可读性退化，对合理保留项记录说明）。

- [ ] **Step 5: 运行态 UI 与产品体验验证（iPhone / iPad Simulator 代表路径）**

在 iPhone / iPad Simulator 启动 `KlineTrainer`（使用 `KLINE_SEED_FIXTURE=1` 与预置旧版缓存样本），执行非程序员中文验收清单并留存截图：
- 缓存列表展示（名称、代码、日期范围、占用大小、`对局占用`徽标准确，无剧透泄露）；
- 单删 / 全清保护拦截与实际释放字节提示准确（有 `pending` 或活跃对局时拦删，空闲组成功清理并刷新首页可用计数）；
- 开始新训练、重练/复盘与旧档恢复路径（含规范/非规范 `legacy_unbound` 触发友好缺档重下提示）均流畅无崩溃。
- 若无真实 iPhone/iPad 真机接入，在最终验收记录中明确标注「真机物理设备体验待接真机后补充验收」，严禁冒充真机已验；完成后再进入独立 L3 Plan / Pre-PR / UI Product Experience Review（全门禁通过前禁止提前发起 PR）。

---

## Plan Self-Review Notes

1. **文件行数与复杂度控制**：`DefaultFileSystemCacheManager` 按职责拆分为核心、`.Publish`、`.Adoption`、`.Compatibility`、`.Delete` 及 `LeasedTrainingSetReader`、`CacheSHA256`（`.swiftlint.yml` `500/60/10` 仅作观察警告筛查，同时坚守 `Sources/` 零编译警告）。
2. **锁序与事务纪律**：所有 `CacheManifestDAO` 方法仅运行在 `DefaultAppDB.dbQueue` 内；所有跨文件与 DB 的操作全部在 `DefaultFileSystemCacheManager.queue` 串行执行，严禁 DB 回调 cache 或持锁跨越 `await`/网络。
3. **交付边界**：严格按 `Task 1 -> Task 2+3（耦合检查点）-> Task 4 -> Task 5 -> Task 6` 顺序在当前工作分支实施与提交；全部门禁与独立 L3 Plan/Pre-PR/UI Product Experience Review 通过前，禁止提前发起 PR。
