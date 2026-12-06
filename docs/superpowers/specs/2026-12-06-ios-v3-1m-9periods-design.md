# C1.5 · `v3-iOS` 9 周期全周期引擎升级与双端 Contract 1.19 对齐 Design Spec

- **Track / Task**: Track C · C1.5（基于已合入 `origin/main` `dad26c7e` 的 PR #261 `C1` 后端 v3 9 周期规范）
- **Branch / Worktree**: `feat/ios-v3-1m-9periods`（独立 Linked Worktree，禁止直接提交 `main`）
- **Workflow / Governance**: `Workflow Routing V1.0.0` **W3**、`Review Routing V1.7.1`、`engineering-quality`、`Superpowers`、`docs/governance/m01-schema-versioning-contract.md`
- **Authority Input**:
  - `docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md`（§2 完整 v3 数据契约）
  - `tests/contract-fixtures/training-set/README.md`、`backend/tests/_trainingset_contract_fixture.py`、`tests/contract-fixtures/training-set/999003.SZ_1774972800.zip`（v3 9 周期静态契约夹具：32 根 `1m` 原子线 `0...31`、`meta.start_datetime = 1774972800`、`coordinator startTick = 24`）
  - `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`（v2 6 周期历史契约夹具，须继续保留并保持兼容）

---

## 1. 已冻结的产品与架构决策

1. **决策 1A（下载验收与本地读取双路 `v2 / v3` 兼容）**：
   - `TRAINING_SET_SCHEMA_VERSION = 3`，新增 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]`。
   - **下载验收路径（`DownloadAcceptanceRunner`）**：校验服务端租约 `meta.schemaVersion ∈ SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS`（否则拒绝 `.trainingSet(.versionMismatch)`），并将精确 `expectedSchemaVersion: meta.schemaVersion` 传入 `dbFactory.openAndVerify`，确保租约声明版本与 ZIP 内 SQLite `PRAGMA user_version` 严格相等；同时对 `reader.schemaVersion == meta.schemaVersion` 做纵深防御核对。
   - **本地缓存与对局打开路径（`TrainingSessionCoordinator` / `CacheManagementService`）**：通过 `supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 接受 `PRAGMA user_version ∈ {2, 3}`（拒绝 `1`、`>= 4` 或其他任何版本），不破坏用户本机既有 `v2` 缓存及历史 `v2` 测试。
   - **按版本 fail-closed 语义校验**：`user_version == 2` 强制 6 周期非空齐备且原子序列为 `.m3`（拒绝 `.m1/.m5/.m30`）；`user_version == 3` 强制 9 周期非空齐备且原子序列为 `.m1`（其余 8 周期含 `.m3` 的 `globalIndex` 必须为 `nil`）。

2. **决策 2A（开局默认周期与 `periodCombos` 保持不变）**：
   - `TrainingEngine.initialUpperPeriod` 维持 `.m60`、`initialLowerPeriod` 维持 `.daily`，`v2` 与 `v3` 训练包均按此默认开局。
   - 暂不改动 `TrainingEngine.periodCombos` 5 组预设与单双屏选配 UI（留给后续 Track D `D1` 一次交付）。
   - 仅保证 `.m1 / .m5 / .m30` 在 `Codable` / SQLite 画线锚点、交易记录、待续局恢复与复盘存档路径上的无损编解码及引擎原子时钟兼容。

3. **决策 3（双端 `CONTRACT_VERSION = "1.19"` 同步收敛 + AppDB `0012` 时钟溯源迁移）**：
   - `CONTRACT_VERSION` 从 `"1.18"` 升级至 `"1.19"`（Swift `Models.swift` + Python `backend/qmt_pilot_db.py` + `m01` + `kline_trainer_modules_v1.4.md` + `backend/publish_manifest.py` + 双端版本守卫测试）。Python 侧 `CONTRACT_VERSION = "1.19"` 同时自动收紧 `publish_manifest.py:199-205`（manifest 准入）与 `publish_export.py:74, 140-154`（导出 `pilot_report.json` 门禁）的 `contract_version` 校验。
   - `TRAINING_SET_SCHEMA_VERSION` 从 `2` 升至 `3`；`Swift 模型版本（M0.3）` 从 `1.5` 升至 `1.6`（`Codable` 枚举 `Period` 新增 `.m1/.m5/.m30`，且 `TrainingRecord` / `PendingTraining` / `PendingReplay` / `ReplaySlotInfo` 携带 `trainingSetSchemaVersion`）。
   - **`app.sqlite GRDB migration` 新增 `0012_v1.19_trainingset_clock`（`PRAGMA user_version: 9 -> 10`）**（经用户于本轮规格对齐阶段明确批准）：为 `training_records`、`pending_training`、`pending_replay` 三表新增 `training_set_schema_version INTEGER NOT NULL DEFAULT 2` 列；旧库升级历史数据确定性回填为 `2`（`3m` 原子时钟），确保续训、看回放、复盘、坏包清槽与长期交易诊断均锁定原训练包代数，不因同名新包覆盖或 LRU 缓存淘汰而错用时钟。
   - 清除 `m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`、`backend/publish_manifest.py` 及 `backend/tests/test_frozen_contract_texts.py` 中的 `C1` 过渡期说明，恢复严格对称同步守卫。

---

## 2. 范围边界与并行隔离禁区（硬约束）

### 2.1 本期交付范围（In Scope）
1. `Period` 枚举扩展至 9 周期并补全全部 iOS `switch` 语义、UI 文案、时间尺度、格式化、收盘标注语义、`Asia/Shanghai` 固定时区统一，以及 `kline_trainer_modules_v1.4.md` 契约文档。
2. `DefaultZipExtractor`（完整目录与本地头/CRC 验证）、`DownloadAcceptanceRunner`、`TrainingSetDBFactory` / `DefaultTrainingSetDBFactory`、`TrainingSetReader` / `DefaultTrainingSetReader`、`DefaultTrainingSetDataVerifier`、`PreviewTrainingSetDBFactory` / `PreviewTrainingSetReader`、`TrainingSessionCoordinator`、`CacheManagementService` 与 DebugSeed 夹具升级支持 `v2 / v3` 双版本、已实现版本白名单、共享读取边界完备性校验与租约版本绑定。
3. AppDB `0012_v1.19_trainingset_clock`（`user_version = 10`）、`DefaultFileSystemCacheManager` 代际限定缓存路径（`v2` 保历史无前缀、`v3+` 显式代际键）、`(filename, schemaVersion)` 精确恢复/清理与 `AnalyticsTradeDiagnostics` 按局时钟归一化。
4. `TrainingSetPeriodSemantics`、`PartialAggregateCandle`、`TrainingEngine`、`PendingSlotCleaner`、`RenderStateBuilder`、`MarkersLayout`、`PanLinkage` 原子时钟泛化：存在 `.m1` 时以 `.m1` 为原子时钟（v3），仅有 `.m3` 时保持 `.m3` 为原子时钟（v2）。
5. 跨端静态夹具集成测试同时通过 `999002.SZ`（v2）与 `999003.SZ`（v3），同步更新 `tests/contract-fixtures/training-set/README.md:7,17`（明确双版本静态夹具永久保留政策、不动任何压缩包字节），外加独立具备准入门槛与实测规模代表性的 v3 包 `DownloadAcceptanceRunner` 端到端测试，以及 `1m` tick 逐根推进全 8 聚合周期半根禁前窥测试。
6. 双端 `CONTRACT_VERSION = "1.19"` / `M0.3 = "1.6"` / `TRAINING_SET_SCHEMA_VERSION = 3` / `AppDB = v10 (0012)` 治理文档与守卫测试收敛。

### 2.2 并行隔离禁区（严禁触碰）
- **⛔ Track A（`A1.5`）禁区**：严禁修改 `DrawingGlobalDefaults.swift`、`DrawingSession.swift`、`DrawingEditRouter.swift`、`DrawingSettingsPopover.swift`、`SettingsDrawingDefaultsView.swift`。
- **⛔ Track B（`B2`）禁区**：严禁修改 `Geometry.swift`、`ChartPanelFrames`、指标计算/渲染文件（`KLineView+Candles*` / `KLineView+Volume*` / `KLineView+MACD*`）、`SettingsStore*`、`SettingsPanel*`。
  - **`RenderStateBuilder.swift` 精确白名单边界**：允许修改且**仅限于**（1）原子时钟解析提取与 `atomic:`/`m3:` 参数透传 plumbing（`RenderStateBuilder.swift:31-37, 63-66, 365-370, 449-450, 479-546` 及其调用点 `TrainingEngine.swift:1030-1035, 1127`），以及（2）稀疏原子轴收盘边界零前窥防护（`isInProgressAggregate` at `RenderStateBuilder.swift:38-47, 545-557`），用于确保 v3 在盘中停牌/缺线情形下半根聚合永不泄露未来 OHLC；**严禁触碰**视口几何（`ChartGeometry`）、边距（padding/margin）、价格/成交量/MACD 指标计算与可见范围。
- **⛔ 后端生成与静态夹具禁区**：不修改 `backend/` 训练集生成与重采样逻辑（`generate_training_sets.py`、`qmt_resample.py`、`qmt_ingest.py`、`training_set_validate.py`、`backend/app/*.py`、`backend/sql/schema.sql`），不修改 `999002.SZ` / `999003.SZ` 静态夹具字节，严禁向飞牛 NAS 写入或修改生产数据。
  - **补充清晰白名单（`TrainingEngine.swift`）**：允许调整 `TrainingEngine.swift:815-822`（`propagateLinkage` 读取原子序列）以及 `TrainingEngine.swift:1030-1035, 1127`（传入原子序列至 `RenderStateBuilder`），不动无关手势/账本逻辑。

---

## 3. 详细设计与模块契约

### 3.1 `Period` 9 周期扩展与全部 7 处 `switch` 盘点

#### 3.1.1 `Models.Period`（`ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`）
按粒度由细到粗扩展为 9 个 case，既有 rawValue 保持不变：
```swift
public enum Period: String, Codable, Equatable, Sendable, CaseIterable {
    case m1 = "1m"
    case m3 = "3m"
    case m5 = "5m"
    case m15 = "15m"
    case m30 = "30m"
    case m60 = "60m"
    case daily
    case weekly
    case monthly
}
```
同步更新 `kline_trainer_modules_v1.4.md:401` 处的 `enum Period` 契约定义。`DrawingAnchor` / `DrawingObject` / `TradeOperation` 均以 `Period.RawValue` 编解码，新增 `Codable` 与 SQLite 往返测试验证 `.m1/.m5/.m30` 无损读写及历史 6 周期 JSON 向后兼容。

#### 3.1.2 全仓 7 处 `Period` `switch` 全盘点与统一时区

| 文件 | 成员 / 方法 | `.m1` | `.m5` | `.m30` | 说明 |
|---|---|---|---|---|---|
| `TrainingSetPeriodSemantics.swift` | `closeLabelledPeriods` | 包含 | 包含 | 包含 | 扩展为 `{.m1, .m3, .m5, .m15, .m30, .m60}` |
| `TrainingSetPeriodSemantics.swift` | `periodEnd(period:datetime:calendar:)` | 返回 `datetime` | 返回 `datetime` | 返回 `datetime` | 与 `.m3/.m15/.m60` 共用日内收盘标注分支 |
| `TimeRulerMetrics.swift` | `fallbackDays(candleCount:period:)` | `Double(n) / 240.0 * 1.4` | `Double(n) / 48.0 * 1.4` | `Double(n) / 8.0 * 1.4` | 按 A 股 240 分钟/日与 1.4 自然日系数 |
| `AxisGridLayout.swift` | `formatter(for:)` & `periodLabel(for:)` | `intradayFormatter` / `"1分"` | `intradayFormatter` / `"5分"` | `intradayFormatter` / `"30分"` | 全 9 周期：`1分 / 3分 / 5分 / 15分 / 30分 / 60分 / 日 / 周 / 月` |
| `CrosshairSidebarContent.swift` | `isIntraday(_:)` | `true` | `true` | `true` | 改为穷尽 `switch`，移除 `default:` |
| `TradeActionBar.swift` | `Period.shortLabel` | `"1分"` | `"5分"` | `"30分"` | 全 9 周期：`1分 / 3分 / 5分 / 15分 / 30分 / 60分 / 日线 / 周线 / 月线` |
| `DebugFixtureData.swift:172-178` | 日历周期判断 `switch period` | 保留 `default` | 保留 `default` | 保留 `default` | DebugSeed 为 v2 6 周期包，`default:` 分支已覆盖日内 |

- **显示时区对齐 C1 §2.1 L120（`Asia/Shanghai`）**：将 `AxisGridLayout.swift:37`、`CrosshairLayout.swift:44` 与 `CrosshairSidebarContent.swift:128, 135` 中的固定偏移 `TimeZone(secondsFromGMT: 8 * 3600)` 统一替换为 `TrainingSetPeriodSemantics.shanghaiTimeZone`（`Asia/Shanghai`）。

---

### 3.2 `v2 / v3` 双版本训练包验收、共享读取边界与安全Parity

#### 3.2.1 常量与单一真相源
在 `DownloadAcceptanceRunner.swift`：
```swift
public let TRAINING_SET_SCHEMA_VERSION = 3
public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]
```

在 `TrainingSetPeriodSemantics.swift` 新增版本映射真相源：
- `public static func atomicPeriod(forSchemaVersion schemaVersion: Int) -> Period?`：`2 -> .m3`、`3 -> .m1`、其他 `-> nil`
- `public static func requiredPeriods(forSchemaVersion schemaVersion: Int) -> Set<Period>?`：`2 -> [.m3, .m15, .m60, .daily, .weekly, .monthly]`（6 周期）、`3 -> Set(Period.allCases)`（9 周期）、其他 `-> nil`
- `public static func resolveAtomicPeriod(in data: [Period: [KLineCandle]]) -> Period?`：优先 `!isEmpty` 的 `.m1`，次之 `.m3`，否则 `nil`
- `public static func resolveAtomicCandles(in data: [Period: [KLineCandle]]) -> (period: Period, candles: [KLineCandle])?`
- `public static func minutesPerAtomicTick(forSchemaVersion schemaVersion: Int) -> Double?`：`2 -> 3.0`、`3 -> 1.0`、**其余不支持版本返回 `nil`**（严禁静默回落 `3.0` 造成错解时钟）

#### 3.2.2 Protocol、Factory、Reader 共享边界与现有测试桩治理
1. **`TrainingSetDBFactory`（`TrainingSetDBFactory.swift`）**：
   - 保留 `func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader`（供租约严格版本绑定与单版测试使用）。
   - 新增 `func openAndVerify(file: URL, supportedSchemaVersions: Set<Int>) throws -> TrainingSetReader`。
   - **已实现版本白名单 + 显式 legacy-v2 适配器（双向交集校验）**：
     - 协议默认扩展仅作用于未迁移的旧单版 v2 测试桩：**若 `!supportedSchemaVersions.contains(2)`（如空集、`[3]`、`[4]`）直接抛出 `AppError.trainingSet(.versionMismatch(expected: supportedSchemaVersions.sorted().last ?? TRAINING_SET_SCHEMA_VERSION, got: 0))`**（绝不把忽略参数的旧 mock 误充当 v3/v4 解码器）；
     - 当 `supportedSchemaVersions.contains(2)` 时转发 `let reader = try openAndVerify(file: file, expectedSchemaVersion: 2)`，并在返回前二次断言 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(reader.schemaVersion) && supportedSchemaVersions.contains(reader.schemaVersion)`。
   - **`DefaultTrainingSetDBFactory`**：实现 `openAndVerify(file:supportedSchemaVersions:)`：
     - 前置计算有效可接受集 `let allowed = supportedSchemaVersions.intersection(SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)`，若 `allowed.isEmpty`（包括请求 `[4]` 或空集合）**在打开 SQLite 前**直接抛 `.trainingSet(.versionMismatch(expected: TRAINING_SET_SCHEMA_VERSION, got: supportedSchemaVersions.sorted().last ?? 0))`；
     - Phase 1 在接触任何表前读 `PRAGMA user_version`：必须同时满足 **`SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(userVersion)` 且 `supportedSchemaVersions.contains(userVersion)`**，否则抛 `.trainingSet(.versionMismatch(expected: allowed.sorted().last!, got: userVersion))`（杜绝 `expectedSchemaVersion: 4` 放行未知 v4 包）；
     - 校验 `meta`（恰含 1 行、非空字段）与 `klines` schema 后，将真实 `userVersion` 注入 `DefaultTrainingSetReader(queue: ..., schemaVersion: userVersion)`。`openAndVerify(file:expectedSchemaVersion:)` 转发至 `openAndVerify(file:supportedSchemaVersions: [expectedSchemaVersion])`。
   - **版本敏感测试替身迁移**：
     - `PreviewTrainingSetDBFactory`（`InMemoryFakes.swift`）与 `PreviewTrainingSetReader`（`PreviewTrainingSetReader.swift`）绑定**单一共享显式 `schemaVersion: Int`**（默认 `2`，或由构造器显式指定）；`PreviewTrainingSetDBFactory` 在 `openAndVerify(file:supportedSchemaVersions:)` 与 `openAndVerify(file:expectedSchemaVersion:)` 中均检查 `supportedSchemaVersions.contains(schemaVersion)` -> 否则抛 `.trainingSet(.versionMismatch(expected: supportedSchemaVersions.sorted().last ?? schemaVersion, got: schemaVersion))`，且 `PreviewTrainingSetReader.schemaVersion` 返回完全相同的值并严格按该 `schemaVersion`（`requireCompletePeriods: false`）校验其内部蜡烛，**不再从蜡烛数据另行推断与声明不一致的版本**。同步将 `PreviewTrainingSetReaderTests.swift:69-132` 中的 `expectedSchemaVersion: 1` 迁移为匹配的 `2`（另补版本不匹配拒绝用例），保证元数据校验测试不会被前置版本检查吞掉。
     - **`DownloadAcceptanceRunnerIntegrationTests.swift` 既有 v2 测试精确锁定与合法化**：
       - `:28-117`（`run_realPipeline_happyPath_storesAndConfirms` 与 `run_realPipeline_storedSetIsDownstreamConsumable`）：明确 `opts.userVersion = 2`、租约 `meta.schemaVersion = 2`、预期缓存 `file.schemaVersion == 2`、重开 `expectedSchemaVersion: 2`，并为下游消费用例提供完整合法的 6 个 v2 必需周期；
       - `:128-285`（`verifierValidCandles` 与真验证管线测试）：重建 `verifierValidCandles` 使其 6 个周期严格满足全部 C1 桶对齐与连续覆盖语义（补齐 `.m15`/`.m60` 贴合 `2026-03-31` 的 pre-start 尾段、且盘后/各月工作日日期与周线/月线日历桶严丝合缝，无跨月日期或缺 `3/31` 错位），并由同一合法 6 周期基线仅删 1 根合法 `daily` pre-start 构造 `:246-280` 的 29-before 样本，确保精确命中 `DefaultTrainingSetDataVerifier` 的 `.trainingSet(.emptyData)` 门禁；同时固定 `opts.userVersion = 2`、租约 `meta.schemaVersion = 2`、`:215` `file.schemaVersion == 2`、`:219` `expectedSchemaVersion: 2`、`:222` `TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 2)!`；
       - `:286-339`（陈旧公式拒收测试）：以完整合法 6 周期 v2 基线为底板，**仅篡改 `.m15` 行的 `endGlobalIndex`**（置为陈旧开盘索引而非收盘 `derivedEndGlobalIndex`），确保 Reader/Runner 先被公式校验精确拦下（`.persistence(.dbCorrupted)`）而非因缺周期误触发拒绝，且固定 `opts.userVersion = 2`、`meta.schemaVersion = 2`、`:302` `expectedSchemaVersion: 2`；
       - `:341-376`（`run_realPipeline_rejectsV1PackageAsVersionMismatch`）：将 `:369` 租约 `meta.schemaVersion` 固定为 `2`（维持 `:375` `.versionMismatch(expected: 2, got: 1)`）。
     - **其余全仓确定性 v2/v3 测试迁移清单（因 `TRAINING_SET_SCHEMA_VERSION` 升至 `3` 且 `Period.allCases` 扩至 9 周期）**：
       - `DefaultTrainingSetDBFactoryTests.swift`（`:25, 40, 57, 71, 92, 113, 148, 176, 211, 231`）：既有默认 v2 fixture 测试固定传 `expectedSchemaVersion: 2`（含既有 `.versionMismatch` 期望），并新增 v3、`supportedSchemaVersions: [2, 3]`、空集合以及未实现 `user_version == 4`（即便 `expectedSchemaVersion: 4`）拒收测试；
       - `DefaultTrainingSetReaderTests.swift`（26 处 `openAndVerify` 调用及正负面 SQLite 夹具）：既有 v2 reader 用例固定传 `expectedSchemaVersion: 2`，**全部期待命中特定字段/公式校验失败（含 `:607-628` 异常 `ma66` 等负面 SQLite 用例）与期待 `loadAllCandles()` 成功的用例均先基于完整合法 6 周期 / 9 周期基准包构造，再单点注入对应缺陷**（防止缺周期遮蔽回归），另增缺周期拒收（v2 缺 `.weekly` / v3 缺 `.m5` -> `.persistence(.dbCorrupted)`）与完整 v3 reader 正反例；
       - `HappyPathIntegrationTests.swift:14-46`：将该既有 6 周期端到端测试固定为 `opts.userVersion = 2`、`expectedSchemaVersion: 2` 及 `Set(candles.keys) == TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 2)!`，并新增平行 9 周期 v3 happy path（`userVersion = 3`、`Set(candles.keys) == Set(Period.allCases)`）；
       - `DefaultTrainingSetDataVerifierTests.swift:55, 106`：既有 v2 用例遍历 `requiredPeriods(forSchemaVersion: 2)!`，并新增 v3 9 周期 verifier 正反例；
       - `CoordinatorDiskEvictionRedlineTests.swift`（`:19, 38, 223, 243, 315, 337, 462, 465, 544, 565, 801`）：将其 `.m3` 夹具固定 `userVersion = 2` / `schemaVersion = 2`，并为 `makeHealthyTrainingSetFile` 补齐 6 周期；
       - `DownloadAcceptanceRunnerTests.swift`、`DownloadAcceptanceRunnerDetailedTests.swift` 中 mock `makeMeta` 与 `StubReader`/`StubDetailedReader` 同步升级为 `schemaVersion = TRAINING_SET_SCHEMA_VERSION`（`3`），继续验证 `factory.lastExpectedVersion == TRAINING_SET_SCHEMA_VERSION`；`AppRouterCacheManagementTests.swift`（含 `TrackingReader` 与 `InspectTestDBFactory` `:9-64`、`makeTempFile` `:91`）通过 `TrainingSetDBFactory` 默认适配与 `schemaVersion` 默认值保持兼容，或显式实现 `supportedSchemaVersions` 检查与 `schemaVersion = TRAINING_SET_SCHEMA_VERSION`。

2. **`TrainingSetReader` & `DefaultTrainingSetReader`（共享包读取边界强校验）**：
   - `TrainingSetReader` 新增 `var schemaVersion: Int { get }`，默认扩展返回 `2`（仅服务历史未覆写测试桩；真实实现与新版测试桩均显式实现）。
   - `DefaultTrainingSetReader` 新增可注入 `schemaVersion: Int? = nil` 的构造参数（保留 `init(queue:cachedMeta:)` 既有签名，若未传 `schemaVersion` 则从 SQLite 实时读取 `PRAGMA user_version`），对外暴露 `public let schemaVersion: Int`。
   - **解决共享读取边界缺口**：生产中 `TrainingSessionCoordinator`（普通开局/续训/`PendingSlotCleaner`/复盘/重播）均直接调用 `reader.loadAllCandles()`，并不调用 `DefaultTrainingSetDataVerifier`。因此 **`DefaultTrainingSetReader.loadAllCandles()` 本身必须承担完整包契约边界**：
     - 当 `klines` 表全空时仍返回 `[:]`（保持既定空表契约，空表由引擎或 `DefaultTrainingSetDataVerifier` 拒绝）。
     - 当 `klines` 非空时，调用 `TrainingSetPeriodSemantics.validateAllCandles(result, schemaVersion: schemaVersion, requireCompletePeriods: true)`：
       - **强制精确齐备的必需周期集**（`schemaVersion == 2` 必须含全部 6 周期且非空；`schemaVersion == 3` 必须含全部 9 周期且非空），杜绝缺失 `.m5/.m30` 等中间周期的 v3 包绕过下载检查在本地开局。
       - 同步清理测试桩：对于仅构造稀疏 2~3 周期的持久化测试（如 `CoordinatorDiskEvictionRedlineTests.makeHealthyTrainingSetFile`、`DefaultTrainingSetReaderTests` 中的正例、以及 `DownloadAcceptanceRunnerIntegrationTests` 中的 v2 拒绝正负面样本），在测试 helper 中补全合法 6 周期/9 周期；对于刻意验证子集/公式校验语义的纯单元测试，直接测 `TrainingSetPeriodSemantics.validateAllCandles(..., requireCompletePeriods: false)`（保留 sparse 预览如 `PreviewTrainingSetReader` / 内存 `TrainingEngine.preview` 使用单独契约）。
     - 校验失败统一映射为既有 **`AppError.persistence(.dbCorrupted)`**（**绝不新增不存在的错误 case**），确保 `PendingSlotCleaner.swift:27-39` 既有的损坏自动清盘与恢复逻辑 100% 生效。

3. **完整保留 C1 §2.1 & §2.4 全部语义不变量（`TrainingSetPeriodSemantics.validateAllCandles`）**：
   新增签名：
   ```swift
   public static func validateAllCandles(
       _ data: [Period: [KLineCandle]],
       schemaVersion: Int,
       requireCompletePeriods: Bool = false
   ) throws
   ```
   （保留无 `schemaVersion` 旧签名 `validateAllCandles(_ data:) throws`：若含 `.m1/.m5/.m30` 则按 `3` 校验，否则按 `2` 校验，且默认 `requireCompletePeriods = false` 以兼容内存单元调用点。）
   - 根据 `schemaVersion` 取 `atomicPeriod = atomicPeriod(forSchemaVersion:)` 与 `allowedPeriods = requiredPeriods(forSchemaVersion:)`；任一为 `nil`（即不支持版本）**即使 `data.isEmpty` 也立即抛 `AppError.persistence(.dbCorrupted)`**。
   - `data.isEmpty` 分支清晰区分严格/稀疏模式：
     - 当 `requireCompletePeriods == true`（严格读取模式）且 `data.isEmpty`：抛 **`AppError.persistence(.dbCorrupted)`**（在 SQL 边界，`DefaultTrainingSetReader.loadAllCandles()` 仅对 0 行 `klines` 表早退返回 `[:]` 交由引擎/`DefaultTrainingSetDataVerifier` 报 `.emptyData`，不将 `[:]` 传入 `validateAllCandles(..., requireCompletePeriods: true)`）；
     - 当 `requireCompletePeriods == false`（稀疏校验 / `PreviewTrainingSetReader` 预览契约）且 `data.isEmpty`：`schemaVersion` 已通过支持集校验则直接返回 `()`（精确保留 `PreviewTrainingSetReaderTests.swift:290-294` 空包合同）。
   - 若 `requireCompletePeriods == true`：逐一断言 `allowedPeriods` 中每个周期均存在且 `!candles.isEmpty`。
   - 拒绝任何不在 `allowedPeriods` 的 key（即 `schemaVersion == 2` 下严拒 `.m1/.m5/.m30`）。
   - 要求 `atomicPeriod`（v2 `.m3` / v3 `.m1`）存在且非空：逐根检验 `c.period == atomicPeriod`、`c.globalIndex == i`、`c.endGlobalIndex == i`、序列时间戳**严格单调递增**、以及完整 OHLCV 合法性（`open/high/low/close` 有限且 `> 0`，`low <= min(open, close)`，`high >= max(open, close)`，`volume` 有限且 `>= 0`，`amount` 及指标字段如 `ma66/boll*/macd*` 凡非 `nil` 均有限且 `amount >= 0`）。
   - 对其余已出现的非原子周期（**在 `schemaVersion == 3` 下明确包含 `.m3`**）：
     - `c.period == key`、`c.globalIndex == nil`（v3 下 `.m3` 携非 `nil` 的 `globalIndex` 必拒）；
     - 保持既有 C1 全部桶有序与覆盖约束：`datetime` 严格单调递增、`periodEnd(datetime, period)` 严格单调递增（防同一日历桶重复）、`prevEndGlobalIndex <= c.endGlobalIndex`、`0 <= c.endGlobalIndex <= atomicCount - 1`、`coverageLowerBound <= c.endGlobalIndex`（杜绝前导/中间空覆盖桶错配）、且 `c.endGlobalIndex == derivedEndGlobalIndex(datetime: c.datetime, period: key, atomicDatetimes: atomicDts)`；
     - 同样执行完整 OHLCV 检查，**仅要求 `amount`（若非 `nil`）有限且 `>= 0`**，而指标字段（`ma66/boll*/macd*`）凡非 `nil` 均只要求有限（**允许合法负 MACD**，完全对齐 C1 §2.1 & `TrainingSetPeriodSemantics.swift:202-214`）。

4. **`DefaultTrainingSetDataVerifier.swift`**：
   - 读取 `required = TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: reader.schemaVersion)`，若为 `nil` 抛 `AppError.trainingSet(.versionMismatch(expected: TRAINING_SET_SCHEMA_VERSION, got: reader.schemaVersion))`。
   - 保留既有 30 根 `before` 与 8 根 `monthly post-start` 门禁不变，将周期循环从 `Period.allCases` 替换为 `required`，确保 `v2` 与 `v3` 下载包各自满足全 6 / 全 9 周期非空与全部门禁要求。

5. **ZIP 完整归档校验、下载租约一致性与 C1 §2.1 边界说明**：
   - **`ZipExtracting.swift` & `DefaultZipExtractor.swift`**：同步更新 `ZipExtracting.swift:10-15` 协议文档，对齐 C1 §2.1 & `backend/training_set_zip.py:194-200, 215-233, 360-368` 的完整归档完整性验证（同时保留 `.sqlite` 与 `.db` 历史扩展名）：
     1. 检查源 `.zip` 磁盘大小 `0 < fileSize <= 64 * 1024 * 1024`（64 MiB）；
     2. 解析 ZIP 尾部 End of Central Directory (`PK\x05\x06`)，校验 `commentLength` 精确落至文件末尾（`eocdOffset + 22 + commentLength == fileSize`，拒绝尾随垃圾或跨卷/ZIP64），读取 `diskNumber == 0`、`cdStartDisk == 0`、`diskEntries == 1`、`totalEntries == 1`、`cdSize`、`cdOffset`，**严格强制 `cdOffset + cdSize == eocdOffset`**（中央目录到 EOCD 之间零未计数残余字节）；
     3. 解析位于 `cdOffset` 的唯一 Central Directory (`PK\x01\x02`) 记录，验证 **`46 + cdNameLength + cdExtraLength + cdCommentLength == cdSize`**（证明 CD span 恰被这唯一 1 条记录消耗），校验 `cdFlags`（禁止加密 bit 0）、`cdMethod ∈ {0, 8}`、`cdUncompressedSize <= 64 * 1024 * 1024`、非目录/非 symlink 外部属性、raw `cdFilenameBytes` 非空且不含 `\0`/`/`/`\`/`..`、扩展名为 `.db` 或 `.sqlite`；
     4. 解析位于 `cdLocalHeaderOffset` 的 Local File Header (`PK\x03\x04`)，完整对齐 `backend/training_set_zip.py:134-159, 210-211, 249-256`：校验 `cdLocalHeaderOffset >= 0`、`hdrEnd = cdLocalHeaderOffset + 30 <= cdOffset`、`nameEnd = hdrEnd + localNameLen <= cdOffset`、`dataStart = nameEnd + localExtraLen` 且 **`dataStart + cdCompressedSize <= cdOffset`**（本地头、扩展区及压缩数据区不得越界或与中央目录重叠）；校验 **`localFlags == cdFlags`、`localMethod == cdMethod`、`localFilenameBytes == cdFilenameBytes`**；当 `flags & 0x08 == 0` 时严格相等 `localCRC32 == cdCRC32`、`localCompressedSize == cdCompressedSize`、`localUncompressedSize == cdUncompressedSize`；**当 `flags & 0x08 != 0`（data-descriptor 模式）时要求 `localCRC32 ∈ {0, cdCRC32}`、`localCompressedSize ∈ {0, cdCompressedSize}`、`localUncompressedSize ∈ {0, cdUncompressedSize}`，严拒任何非零冲突头字段**；
     5. 通过 `ZIPFoundation.Archive` 遍历 entry 核对精确 1 条普通 `.file` 记录，执行 `let computedCRC = try archive.extract(entry, skipCRC32: false, consumer: { chunk in ... })`：流式累计解压字节数，一旦超 `64 * 1024 * 1024` 或超 `cdUncompressedSize` 立即中止、删临时文件并抛 `AppError.trainingSet(.unzipFailed)`；解压完结后再验证 **`totalBytes == cdUncompressedSize` 且 `computedCRC == cdCRC32`**（不放任 header 篡改或损坏流）。
     6. 补全负面测试：valid `.db` + dir、valid `.db` + symlink、嵌套路径 `sub/a.db`、EOCD 与 CD 间含未计数间隙、`cdSize` 跨度畸形、Local Header 与 CD 不一致（含非零冲突的 bit-3 data-descriptor 篡改、LFH/压缩数据侵入 `cdOffset`）、真实 CRC/size 与 CD 不符、以及解压流超过限额的 ZIP bomb。
   - **`DownloadAcceptanceRunner.swift`**：`run(meta:leaseId:)`（L78-86）与 `verifyDatabaseAndData`（L351-361）均先校验 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion)` -> 否则抛 `.trainingSet(.versionMismatch(expected: TRAINING_SET_SCHEMA_VERSION, got: meta.schemaVersion))` -> 传 `expectedSchemaVersion: meta.schemaVersion` 给 `dbFactory.openAndVerify` -> 再次断言 `reader.schemaVersion == meta.schemaVersion`，彻底堵死「租约声明 v3、实包为 v2（或相反）」的跨版本伪装下载；`TrainingSessionCoordinator.swift:285` 与 `CacheManagementService.swift:28` 改用 `supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS`。
   - **明确仍由生产者/出货侧承担的 Parity 假设与报告切分说明**：
     - ZIP 成员名与 `{zip_stem}.db` 精确相等（如 `999003.SZ_1774972800.db`）：iOS 为兼容既有 `.sqlite` 历史夹具命名仅检验顶级单普通 `.db/.sqlite` 成员及完整 header/CRC 一致性，精确 filename stem 绑定由 `training_set_validate.py` 在入仓前保证；
     - 租约 `meta.stockCode` 与 SQL `TrainingSetMeta.stockCode` 相等：服务端领租约接口（`backend/app/lease_repo.py:119-143`）仅回传数据库登记行而不打开 SQLite，属于「已通过 C1 出货校验并入库训练集」的合规前置假设（iOS 测试桩 `StubReader` 亦依赖占位 `"T"` 而不阻断）；
     - 导出的 **`pilot_report.json`**（`backend/publish_export.py:74, 140-154`）`contract_version == CONTRACT_VERSION` 门禁与发布目录 `manifest.json` 准入（`backend/publish_manifest.py:199-205`）均由后端工具在 `CONTRACT_VERSION = "1.19"` 下收紧；文档同步标注 `1.18 -> 1.19` 报告/清单切换口径，**C1.5 严禁改写本地之外的 NAS 生产数据**（`1.18` 存量清理留待合并后 `C2`）。

6. **DebugSeed 兼容（保持 v2 种子 policy，不重写全量 1m 合成数据）**：
   - `DebugFixtureData.Seed` 新增 `public let schemaVersion: Int`（默认 `2`）；
   - `DebugTrainingSetWriter.write(seed:to:)` 写入 `PRAGMA user_version = \(seed.schemaVersion)`；
   - `AppContainer+DebugSeed.swift:138` 构造 `TrainingSetMetaItem` 传入 `schemaVersion: seed.schemaVersion`；
   - `DebugFixtureDataTests.swift`（`:81, 103, 123, 153, 231, 241`）、`DebugTrainingSetWriterTests.swift`（`:22, 44`）与 `AppContainerDebugSeedTests.swift`（`:29, 223, 226-229`）全部改用 `seed.schemaVersion`（`2`）及 `TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: seed.schemaVersion)!`（即 v2 的 6 周期），而非 `TRAINING_SET_SCHEMA_VERSION` 或 `Period.allCases`。

---

### 3.3 引擎、渲染、清理与联动层的原子时钟泛化

1. **`TrainingSetPeriodSemantics` 参数泛化**：新增 `atomic:` / `atomicDatetimes:` 核心方法，保留原 `m3:` / `m3Datetimes:` 重载作为单行转发 wrapper（不破坏既有 15+ 测试文件）。
2. **`PartialAggregateCandle.swift`**：新增 `synthesize(original:previousCandle:atomic:tick:) -> KLineCandle?`（原 `m3:` 转发）。**契约收紧为永不回退返回未揭示的 `original`（含原子周期自身未来 K 线）**：若 `atomic == nil`、`atomic.isEmpty`、`tick < 0` 或 `original.endGlobalIndex < 0` 一律返回 `nil`；当 `original.period == atomic[0].period` 时（v3 `.m1` / v2 `.m3`），**仅在 `original.endGlobalIndex <= tick && tick < atomic.count` 时返回 sanitized 已揭示原子蜡烛，若 `original.endGlobalIndex > tick`（例如 `tick == 2` 时传入 `index == 5`）或越界一律返回 `nil`**；其余全 8 / 5 个聚合周期在 `sliceStart <= clampedEnd`（`clampedEnd = min(tick, atomic.count - 1)`）时按 `[startIdx...clampedEnd]` 切片实时合成半根，否则返回 `nil` 扣留未成形 K 线（`RenderStateBuilder` 收到 `nil` 时丢弃该条），保留既有 `24-58` 边界与非有限清洗逻辑。
3. **`TrainingEngine.swift`**：
   - `init` 与 `make` 通过 `TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)` 提取 `(atomicPeriod, atomicCandles)`（`private let atomicPeriod: Period`，`private var atomicCandles: [KLineCandle]`），校验非空、连续 0 基刻度（`c.period == atomicPeriod && c.globalIndex == i && c.endGlobalIndex == i`）、单调递增时间戳与 `last.endGlobalIndex >= maxTick`。
   - 替换全部 `.m3` 消费点：`candleDatetime(atTick:)`、`startTick(fromStartDatetime:in:)`、`price(atTick:candles:)`、`performForceClose()`（`:708` 使用 `atomicPeriod`）、`propagateLinkage`（`:815-822`）与 `renderBounds`/`visibleCandleRange`/`markers`（`:1030-1035, 1127`）。
   - `periodCombos`、`initialUpperPeriod (.m60)`、`initialLowerPeriod (.daily)` 及 `#if DEBUG` `previewCandles()` 保持不变。
4. **`PendingSlotCleaner.swift`**：`maxTick(from:)` 通过 `resolveAtomicCandles(in: allCandles)` 获取末根 `endGlobalIndex`。
5. **`RenderStateBuilder.swift`、`MarkersLayout.swift`、`PanLinkage.swift`**：新增 `atomic:` 参数（保留 `m3:` 转发），`RenderStateBuilder.make` 与 `offsetBounds` 改用 `resolveAtomicCandles(in: engine.allCandles)`；严守 §2.2 Track B 白名单边界（除原子时钟参数 plumbing 外，仅在 `isInProgressAggregate` 增加稀疏原子轴收盘边界零前窥防护，含日内收盘标注及日/周/月 `15:00` 盘后收盘边界），不改视口几何/边距/范围/指标计算。

---

### 3.4 跨端静态契约夹具与受控真机规模集成测试

将跨端测试拆分为职责清晰的四类验证，不削弱生产门禁：
1. **既有 `v2` 静态夹具回归（`999002.SZ_1774972800.zip`）**：保留完整验证——`DefaultZipExtractor` -> `DefaultTrainingSetDBFactory`（`supportedSchemaVersions: [2, 3]`）-> `DefaultTrainingSetReader`（`schemaVersion == 2`、6 周期齐备非空、严格 v2 语义）-> `TrainingSessionCoordinator` / `TrainingEngine` 可推进可交易。同步更新 `tests/contract-fixtures/training-set/README.md:7,17`，移除“迁移后退役 v2 夹具”措辞，改为明确双版本静态夹具永久保留、不改动任何压缩包字节。
2. **`v3` 静态契约夹具集成（`999003.SZ_1774972800.zip`）**：
   - 验证路径：`DefaultZipExtractor` -> `DefaultTrainingSetDBFactory`（`supportedSchemaVersions: [2, 3]`）-> `DefaultTrainingSetReader`（`schemaVersion == 3`，`.m1` 32 根 `globalIndex == endGlobalIndex == 0...31`，其余 8 周期含 `.m3` 的 `globalIndex == nil` 且全 9 周期非空，各周期 `endGlobalIndex` 与 `backend/tests/test_trainingset_contract_fixture.py` 手写期望完全一致）。
   - 协调器/引擎奇偶校验：`meta.startDatetime = 1774972800`，通过 `TrainingEngine.startTick` 与 `TrainingSessionCoordinator` 精确落在 tick `24`（`2026-04-01 09:31` 上海时间），并**显式断言起点当日不存在覆盖该刻度的周线桶**（特征③），且可正常构造并推进对局（不强制调用要求 ≥30 pre-start + ≥8 post-start monthly 的 `DefaultTrainingSetDataVerifier`，因为静态缩微夹具故意只有 99 行）。
3. **准入门槛 + 实测规模代表性 `v3` 下载验收端到端测试**：构造同时满足 ≥30 根 `before` 与 ≥8 根 `monthly post-start` 准入门槛、且达到实测 pilot 量级（≥ **35,000 根 `1m` 原子线** + 全 9 周期完整桶对齐，对齐 `docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md:64-69` 实测 `35,910–38,310` 行/包规模）的完整 `v3` `.zip`（`schemaVersion = 3`），完整跑通 `DownloadAcceptanceRunner.run(meta:leaseId:)` -> `DefaultZipExtractor` -> `DefaultTrainingSetDataVerifier.verifyNonEmpty` -> `cache.store` -> 协调器开局；同时覆测：
   - 租约 `meta.schemaVersion = 3` 配实际 `user_version = 2`（以及 `2` 配 `3`）必须拒绝为 `.trainingSet(.versionMismatch(expected:got:))`；
   - 租约 `meta.schemaVersion = 3`（即 `TRAINING_SET_SCHEMA_VERSION`）配 `user_version = 1` 历史包必须拒绝为 `.trainingSet(.versionMismatch(expected: 3, got: 1))`；
   - 本地打开缺 `.m5` 的损坏 `v3` 包必须返回 `.persistence(.dbCorrupted)`。
4. **受控 `1m` 逐 tick 全 8 聚合周期半根禁前窥测试**：针对 `.m3 / .m5 / .m15 / .m30 / .m60 / .daily / .weekly / .monthly` 逐一构造受控 v3 引擎 `TrainingEngine.make(..., allCandles: v3Candles, ..., initialUpperPeriod: .m1, initialLowerPeriod: aggPeriod)`，通过生产推进 API **`engine.holdOrObserve(panel: .upper)`** 每次精确推进 1 根 `1m` tick，并调用 **`RenderStateBuilder.make(engine: engine, panel: .lower, ...)`** 校验渲染输出中的当前半根聚合 K 线（验证全 8 个聚合周期均实时跳动且未收盘桶绝不泄露任何未来 `1m` tick 的高/低/收盘价）。

---

### 3.5 双端版本收敛与 frozen-text / 矩阵守卫同步

1. **版本矩阵与代码常量**：
   - `Models.swift:7`: `CONTRACT_VERSION = "1.19"`
   - `backend/qmt_pilot_db.py:25`: `CONTRACT_VERSION = "1.19"`
   - `DownloadAcceptanceRunner.swift:14`: `TRAINING_SET_SCHEMA_VERSION = 3`（及 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]`）
   - `docs/governance/m01-schema-versioning-contract.md`：更新版本矩阵（三行同为 `CONTRACT_VERSION = 1.19`、`Swift 模型版本 = 1.6`、`训练集 SQLite schema = v3`、`AppDB SQLite schema = v10 (0012_v1.19_trainingset_clock)`）、移除 C1 过渡期豁免注记、**严格保持 7 个 `## ` 二级标题**（满足 `plan_1f_m0_1_schema_versioning.sh`）。
   - `kline_trainer_modules_v1.4.md`：**必须同步更新权威版本矩阵表第 `:144-148` 全部单元格**（`CONTRACT_VERSION = "1.19"`、`PRAGMA user_version = 3`、`app.sqlite GRDB migration = 0012_v1.19_trainingset_clock`、`Swift 模型版本（M0.3）= 1.6`），以及 `:401`（`enum Period`）、`:1882`、`:2239`（对应段落），同步至 `backend/publish_manifest.py` 并在 `M01MatrixSyncGuardTests.swift` 中增加对 `kline_trainer_modules_v1.4.md:144-148` 与 `M01` 对齐的断言。
   - 同步 Python 与 Swift 版本断言及测试（`test_publish_bundle.py`、`test_qmt_pilot_db.py`、`M01MatrixSyncGuardTests.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`CycleFibTimeRulerIntegrationTests.swift`、`GoldenWavePersistenceRoundtripTests.swift`、`PolylinePersistenceRoundtripTests.swift`）。
2. **`backend/tests/test_frozen_contract_texts.py` 加强**：
   - **Guard ①（`:47-69, 100-116`）**：保留版本化 `v2` 文档描述的既有校验与两大权威文档正面检查（`:220-230`）；修复「裸写 `3m` 也被当成合法原子作用域」的漏洞（**包括附带 `其它周期 + 允许重复` 豁免后缀时也不得放过 v3 上下文宣称 `.m3` 原子递增的表述**），添加专门负向用例确保即使带该后缀也会拦截 v3 `.m3` 回归。
   - **Guard ②（`:233-337`）**：移除 C1 过渡期分支，改写并保留变异自测，强制断言 `Models.swift` / `qmt_pilot_db.py` `CONTRACT_VERSION == "1.19"`、`DownloadAcceptanceRunner.swift` `TRAINING_SET_SCHEMA_VERSION == 3`、`SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]`；变异自测**必须彼此独立**验证 `run(meta:leaseId:)` 与 `verifyDatabaseAndData(...)` 两处路径的租约/reader 版本相等检查及 `TrainingSessionCoordinator` / `CacheManagementService` 双版本接入（防止一处保留掩盖另一处回退）。

---

### 3.6 时钟代际溯源（AppDB `0012`）、代际限定缓存与长期交易诊断

1. **Model、AppDB Migration `0012` 与全仓储读写契约（`PRAGMA user_version: 9 -> 10`）**：
   - **Models**：为 `TrainingRecord`、`PendingTraining`、`PendingReplay`、`ReplaySlotInfo` 新增 `public let trainingSetSchemaVersion: Int`（成员构造默认值 `2`；`Codable` 缺失键解码回落 `2`，持久化/复原路径不走此默认值而由 SQLite 显式列读写）。
   - **Migration `0012_v1.19_trainingset_clock`**：在 `AppDBMigrations` 注册 `0012_v1.19_trainingset_clock`，为 `training_records`、`pending_training`、`pending_replay` 三表执行 `ALTER TABLE ... ADD COLUMN training_set_schema_version INTEGER NOT NULL DEFAULT 2;`，确保既有 `user_version <= 9` 历史数据确定性固化为 `v2`（`3m` 原子时钟）。
   - **端到端 Repository SQL 读写落地（缺一不可）**：
     - `RecordRepositoryImpl.swift`：`insertRecord`（`:29-43`）写入 `training_set_schema_version`；`recordFromRow`（`:195-210`）从 `row["training_set_schema_version"]` 还原 `TrainingRecord.trainingSetSchemaVersion`；
     - `PendingTrainingRepositoryImpl.swift`：`savePending`（`:18-34`）写入 `training_set_schema_version`；`loadPending`（`:37-90`）从 `row["training_set_schema_version"]` 还原 `PendingTraining.trainingSetSchemaVersion`；
     - `PendingReplayRepositoryImpl.swift`：`saveReplay`（`:29-42`）写入 `training_set_schema_version`；`loadReplay`（`:45-93`）从 `row["training_set_schema_version"]` 还原 `PendingReplay.trainingSetSchemaVersion`；`loadReplaySlotInfo`（`:107-111`）查询 `record_id, training_set_filename, training_set_schema_version` 还原 `ReplaySlotInfo.trainingSetSchemaVersion`；
     - `PendingSlotAtomicEvicting`（`PendingTrainingRepository.swift:12`）& `DefaultAppDB.swift:194-205`：实现 `clearPendingSlots(matchingFilename:schemaVersion:)` 按 `(training_set_filename, training_set_schema_version)` 精准清槽。
   - **测试守卫**：更新 `UserVersionAssertionGuardTests` 版本下限（`9 -> 10`）及 `PolylinePersistenceRoundtripTests` 预期版本（`10`），并为三大仓储（含 `loadReplaySlotInfo` 与旧库 `v9 -> v10` 迁移回填）补齐 `v3` 往返落盘验证。

2. **代际限定缓存标识（`DefaultFileSystemCacheManager`）与精确匹配恢复/清理**：
   - **磁盘命名与隔离目录**：`schemaVersion <= 2` 维持 `<cacheRoot>/<id>__<filename>` 既有平面格式（100% 保留用户手机本地存量 `v2` 缓存及历史引用）；`schemaVersion >= 3` 存放于隔离代际子目录 `<cacheRoot>/generations/v<schemaVersion>/<id>__v<schemaVersion>__<filename>`（如 `<cacheRoot>/generations/v3/1__v3__999002.SZ_1774972800.sqlite`），避免与 `<= 2` 平面命名冲突且同 `(id, filename)` 下 `v2` 与 `v3` 并存互不覆盖。
   - **`listAvailableLocked` / `pickRandom` / `touch` / `delete` 与 `pendingCheckpointStatus`**：
     - `listAvailableLocked` 扫描根目录与 `generations/v<N>/`：对于根目录 `<= 2` 条目要求 `PRAGMA user_version <= 2`；对于 `generations/v<N>/` 下的条目，即使磁盘 SQLite 头部损坏或 `PRAGMA user_version != N`，仍保留基于路径派生的 `(id, filename, schemaVersion: N)` 身份供 `PendingSlotCleaner`、`CacheManagementService` 与 LRU 淘汰定位清理，并在内部记录 `isHeaderValid` 标记；
     - `pickRandom()` 仅依据 `isHeaderValid == true` 过滤（排除 SQLite 头部不可读或 `PRAGMA user_version` 与代际目录不一致的文件）；完整的 `klines` 数据可读性与原子时钟完整性则在开局、恢复与安全退出校验时由 `openReader` + `loadAllCandles` + `maxTick` 验证；
     - `TrainingSessionCoordinator.pendingCheckpointStatus(for:)` 在 `cachedFile(filename:expectedSchemaVersion:)` 之后调用 `validateResumableTrainingSet(file:pending:)`，非破坏性地执行与恢复同等的 `openReader(for: file, expectedSchemaVersion: pending.trainingSetSchemaVersion)` + `loadAllCandles()` + `maxTick(from:)` 及 `globalTickIndex` 边界校验（通过 `defer { reader.close() }` 关闭），任一失败返回 `.unreadable` 而不清槽或破坏活跃会话；
     - `touch` 与 `delete` 基于 `(file.id, file.filename, file.schemaVersion)` 及保留原始扩展名大小写的路径精确操作目标文件。
   - **按 `(filename, schemaVersion)` 恢复、回放、复盘与清槽**：
     - `TrainingSessionCoordinator.startNewSession` 锁定 `file.schemaVersion` 写入 `PendingTraining` 并在结算时落盘 `TrainingRecord.trainingSetSchemaVersion`；
     - `resumeSession()`、`startReplay(record:)`、`resumeReplay()`、`openReview(record:)` 与 `PendingSlotCleaner.cachedFile(filename:expectedSchemaVersion:)` **必须同时匹配 `filename` 与 `schemaVersion`** 并传 `expectedSchemaVersion:` 给 `dbFactory.openAndVerify`；原代数不在缓存时显式报错 `.trainingSet(.fileNotFound)`，**严禁**回落另一代数包或重解其 tick；
     - `clearPendingSlots(matchingFilename:schemaVersion:)` 仅清理 `(training_set_filename, training_set_schema_version)` 匹配的槽位（隔离保护同名不同代数待续局），`inspectCachedItems` / `AppRouter` 缓存删除保护亦按 `(filename, schemaVersion)` 判定（同时保留 `CacheProtectionState.known(Set<String>)` 兼容签名单测）；
     - 新增集成测试覆盖：同 `(id, filename)` 下 `v2` 与 `v3` 并存、仅重下同代覆盖、逐一恢复/复盘原代数、目标代数被清后禁止错开另一代数、以及同名坏 `v3` 清槽不误伤 `v2` 待续局。

3. **交易持仓诊断按局时钟归一化（`AnalyticsTradeDiagnostics` & `AnalyticsTradeDiagnosticsCardView`）**：
   - `AnalyticsTradeDiagnostics.build` 在 `processSession` 内按每条 `TrainingRecord` 自带的 `record.trainingSetSchemaVersion`（持久化于 `training_records.training_set_schema_version`，不依赖缓存是否存在）查询 `TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion:)`（`v2 -> 3.0`、`v3 -> 1.0`；**未知版本返回 `nil`**）：
     - 若返回 **`nil`**（不支持或损坏的 `trainingSetSchemaVersion`），**拒绝静默按 `3.0` 分钟解读**：将该局排除出持仓分钟统计（`winMinutes`/`lossMinutes`）并置标记 `hasUnsupportedClockRecords = true`（UI / 测试可观测），绝不污染已支持代际均值；
     - 已支持代际则将每次平仓持仓 `(op.globalTick - lots[0].entryTick)` **先换算为真实分钟**后再聚合成交持仓均长与分布。
   - 对外暴露 `winAvgMinutes: Double?` / `lossAvgMinutes: Double?`、`hasUnsupportedClockRecords: Bool`（同时保留 3m 等价兼容属性 `winAvgTicks = minutes / 3.0`），`formatDuration(minutes:)` 统一按 `>= 240 -> %.1f 天`（`minutes / 240.0`）、`>= 60 -> %.1f 小时`、`否则 -> N 分钟`；`AnalyticsTradeDiagnosticsCardView.swift:30` 文案更新为 `"240 分钟 = 1 交易日 · 单局独立 FIFO 配对"`。
   - 严守 `TrackDAnalyticsSourceGuardTests`（纯 `Foundation`、零 `!` 强解包、源码注释与代码中不出现被禁的槽位表名标识符），补充 `v2`（80 ticks = 240 分钟 = 1.0 天）、`v3`（240 ticks = 240 分钟 = 1.0 天）、缓存淘汰后持久诊断不变性、混合 `v2 + v3` 记录、以及未知 `schemaVersion`（如 `99`）被排除而非误计为 `3m` 的回归测试。

---

## 4. 验证门禁与通过标准

1. **逐 hunk 并行隔离审计**：先审 `git diff --name-only origin/main...HEAD` 排除 Track A、非白名单 Track B、后端生成与静态 `.zip` 夹具、NAS；再**逐 hunk** 审查 `git diff origin/main...HEAD -- ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` 与 `TrainingEngine.swift`，确证零视口几何/边距/指标范围侵入。
2. **全量本地后端测试**：`pytest backend/tests -q -rs` 全绿（含 Guard ①/②、`999002.SZ` & `999003.SZ`、`publish_manifest` / `publish_export`，全部本地运行、不写 NAS）。
3. **Host Swift 测试**：`swift test --package-path ios/Contracts` 全绿。
4. **Mac Catalyst Gate**：按 `.github/workflows/catalyst-build.yml:65-82` 执行 `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`，再跑 `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` 与 `bash .github/scripts/catalyst-gate.test.sh`（若总测试数超出 `.github/scripts/catalyst-total-baseline.txt` 容差，按既定规则同步更新 baseline 并随 PR 提交）。
5. **iOS App Build & 质量脚本**：iOS app `xcodebuild build`、`./scripts/quality-check.sh --python --swift`、`python3 tools/check_spec_consistency.py`、`./scripts/acceptance/plan_1f_m0_1_schema_versioning.sh`。
6. **Review Routing L2/L3**：L3 Spec Review R3（独立模型）、L2 Plan Review、L2 Pre-PR Review 全部给出 **PASS**。

---

## 5. Independent Spec Review Record

- **Round 1–6 (L2 — `codex_sol_medium`, `openai-codex/gpt-6.2-sol`, `--thinking medium`)**: 多轮收紧了边界模型、ZIP/Reader/Verifier/DebugSeed、`RenderStateBuilder` 白名单、`Test` 夹具迁移及双端 `1.19` 守卫细则，并按复杂跨端持久状态变化升级至 L3。
- **L3 Round 1 (`codex_astra_max`, `openai-codex/gpt-6.2-astra`, `--thinking max`)**: **FAIL** — 指出 5 项架构级 Blocking（AppDB 时钟代际溯源与代际限定缓存、交易诊断分钟归一化、ZIP 完整目录+LFH+CRC 校验、`DBFactory` 已实现版本白名单、`validateAllCandles` 严格/稀疏空表边界）及 5 项 Non-blocking（`PartialAggregateCandle` 不回退未揭示 K 线、负向 SQLite 用例补全完整周期与实测 pilot 量级测试、`Asia/Shanghai` 时区、`kline_trainer_modules_v1.4.md:144-148` & `pilot_report.json`、逐 hunk 审计与 `catalyst-gate.sh <log>`）；随后向用户升级决策获 `"同意"`。
- **L3 Round 2 (`kimi_k31_pro_max`, `kimi-code/k3.1-pro`, `--thinking max`, quota-pool fallback after Codex `usage_limit_reached`)**: **FAIL** — 确认 L3 R1 Blocking #4/#5 与 Non-blocking #2/#3/#4/#5 已解决，要求补全 `RecordRepositoryImpl` / `PendingTrainingRepositoryImpl` / `PendingReplayRepositoryImpl` SQL 列落地契约、移除 `minutesPerAtomicTick` 未知版本回落 `3.0`、对齐 bit-3 data-descriptor 与 `cdOffset` 跨度校验、并封堵 `PartialAggregateCandle` 未来原子 bar 泄漏。
- **L3 Round 3 (`kimi_k31_pro_max`, `kimi-code/k3.1-pro`, `--thinking max`)**: **PASS**
  - Observed provider/model: `kimi-code` / `k3.1-pro`（readonly tools: `read`, `grep`, `glob`; zero terminal errors）.
  - Summary: Verified all L3 R2 Blocking #1/#2/#3 and Non-blocking #1 items resolved consistently against repository persistence, diagnostics, backend ZIP validation, and `PartialAggregateCandle` contracts with zero Track A/B isolation regressions.
