# 战绩统计与复盘分析页（Performance Analytics — 方案 C 硬核进阶版）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the offline Performance Analytics module for K-Line Trainer with a read-only batch `trade_operations` loader, a Foundation-only FIFO holding-duration & fee-drag diagnostic engine, `AppRouter` async state orchestration, a multi-level `NavigationStack(path:)` integration, and 5 modular cross-platform SwiftUI cards.

**Architecture:** Extend `RecordRepository` with a default-throwing `loadTradeOperations(recordIds:)` port and implement 500-ID chunked read-only SQLite queries (`RecordRepositoryImpl` + `DefaultAppDB`) and fake mirroring (`InMemoryRecordRepository`). Aggregate session KPIs, 5-bucket return distribution, discipline metrics, FIFO lot-matched holding durations, commission+stampDuty fee drag, and top/bottom extremes in pure Foundation structs (`AnalyticsTradeDiagnostics` and `AnalyticsContent`), driven asynchronously by `AppRouter+Analytics` and rendered via native `HomeSurfaceTheme` SwiftUI subviews pushed from `HomeAssetCardView`.

**Tech Stack:** Swift 6.0 (strict concurrency), Foundation, GRDB 6.29+, SwiftUI (iOS 17+ / macOS 14+ / Mac Catalyst), Swift Testing, XCTest.

**Spec:** [docs/superpowers/specs/2026-12-04-performance-analytics-design.md](../specs/2026-12-04-performance-analytics-design.md)

## Global Constraints

- **Zero DB schema migration / Zero `CONTRACT_VERSION` change**: `CONTRACT_VERSION` remains `"1.17"`; `AppDBMigrations` and `app_schema_v1.sql` stay untouched.
- **Parallel-isolation forbidden files (NEVER modify)**: `SettingsPanel.swift`, `SettingsPanelContent.swift`, `SettingsRoute.swift`, `SettingsStore.swift`, `SettingsDAOImpl.swift`, `APIClient.swift`, `DefaultAPIClient.swift`, `AppConfig.swift`, `AppContainer.swift`, `KlineTrainerApp.swift`, `AppSettings` in `AppState.swift`, `Models.swift`, `SettlementView.swift`, `SettlementContent.swift`, `ios/**/Drawing/**`, `ios/**/Render/**`, `TrainingView.swift`, `backend/**`, `docs/runbooks/**`.
- **Unsigned amounts & percentages**: Zero `+` or `-` signs in any formatted profit, return rate, drawdown, or fee text (including `-0.0`); express direction strictly via `ProfitSign` colors and trend arrows (`↗` / `↘`).
- **Blind-test anti-spoiler**: Only read finalized `training_records`, `trade_operations`, and `review_archives` markers. Never read or surface `pending_training` or `pending_replay`.
- **Fee & capital semantics**: Real fees = `max(0, commission) + max(0, stampDuty)` (never `TradeOperation.totalCost`); settled session capital = `max(0, record.totalCapital + record.profit)`; `maxDrawdown` uses `abs(record.maxDrawdown)`.
- **Code & platform gates**: `AnalyticsTradeDiagnostics.swift` & `AnalyticsContent.swift` MUST strictly `import Foundation` only; SwiftLint limits (`file_length < 500`, `type_body_length < 350`, `function_body_length < 60`, `cyclomatic_complexity < 10`, `nesting type_level <= 2 / function_level <= 3`, `function_parameter_count <= 6`, zero `!` force unwraps); native cross-platform SwiftUI with zero third-party chart libs.

## Review Focus

1. **Corrupt `trade_operations` enum row during batch SQLite load** → `RecordRepositoryImpl.loadTradeOperations` must fail closed via `opFromRow` (`AppError.persistence(.dbCorrupted)`), and `AppRouter` must preserve Cards 1–3/5 while setting non-blocking `analyticsErrorMessage` (pinned in Task 1 & Task 4 tests).
2. **Async race on rapid open/dismiss or range switching** → A stale background `loadTradeOperations` completion after `dismissAnalytics()` or a newer `startAnalyticsLoad()` must be dropped via `analyticsLoadGeneration` + `isAnalyticsPresented`; `selectAnalyticsRange` must not re-query SQLite (pinned in Task 4 tests).
3. **Malformed or edge-case `TradeOperation` sequences in FIFO** → Non-finite/non-positive price or shares ignored safely, oversell capped at matched buy lots, negative tick delta clamped to `0`, unclosed end-of-session lots discarded cleanly, and lots isolated per session (pinned in Task 2 tests).
4. **Zero/negative `grossProfit <= 1e-6`, all-flat sessions, `-0.0`, and `NaN`/`Inf` records** → Non-finite `TrainingRecord` dropped safely without `!`, `-0.0` normalized to `.zero` with no minus sign, `grossProfit <= 1e-6` shows `"—"` + `"毛利为负"` without div-by-zero, and extremes omit flat sessions cleanly (pinned in Task 2 & Task 3 tests).
5. **Multi-level `NavigationStack` training exit invariant & pending-session anti-spoiler** → `.training` destination in `AppRootView` keeps `.navigationBarBackButtonHidden(true)`, `AppNavigationPathReducer` reconciles `[.analytics, .training]` ↔ `[.analytics]` safely, and an active `PendingTraining` never leaks into `AnalyticsContent` (pinned in Task 4 & Task 6 tests).

---

### Task 1: Read-Only Batch `loadTradeOperations` Port, SQLite Impl & Fake

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/RecordRepository.swift:4-11`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift:120-165`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift:80-92`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:63-130`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionCoordinatorTests.swift:33-44`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift:95-106`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/RecordRepositoryBatchOpsTests.swift`

**Interfaces:**
- Consumes: Existing `RecordRepositoryImpl.opFromRow(_:)` (`ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift:176`), `PersistenceErrorMapping.translate(_:)`, `InMemoryRecordRepository.lock` & `ops`.
- Produces:
  - `RecordRepository.loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]]` (+ default `public extension RecordRepository` throwing `AppError.internalError(module: "RecordRepository", detail: "loadTradeOperations(recordIds:) unimplemented")`)
  - `InMemoryRecordRepository.loadTradeOperationsCallCount: Int` and `InMemoryRecordRepository.failNextLoadTradeOperations: AppError?`

- [ ] **Step 1: Write failing persistence & fake tests**

Create `ios/Contracts/Tests/KlineTrainerPersistenceTests/RecordRepositoryBatchOpsTests.swift` (XCTest using `AppDBFixture.makeFreshDB()` / `DefaultAppDB` matching `DefaultRecordRepositoryTests`) and append batch-op tests to `InMemoryDBFakesTests.swift`:
- `test_loadTradeOperations_emptyIds_returnsEmptyDictionary`
- `test_loadTradeOperations_deduplicatesIdsAndOrdersByRecordAndInsertId`
- `test_loadTradeOperations_ignoresDrawingsAndMissingIds`
- `test_loadTradeOperations_chunksOver500RecordIds` (520 records across two 500/20 batches)
- `test_loadTradeOperations_corruptEnumThrowsDbCorrupted` (raw SQL `INSERT` corrupt `direction` → throws `AppError.persistence(.dbCorrupted)`)
- In `InMemoryDBFakesTests.swift`: `test_recordRepo_loadTradeOperations_batchMatchesPersistenceSemanticsAndTracksCalls` (checks deduplication, missing ID omission, `loadTradeOperationsCallCount`, and `failNextLoadTradeOperations` one-shot injection) + default extension unimplemented throw test.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "RecordRepositoryBatchOpsTests|InMemoryDBFakesTests"`
Expected: FAIL compilation error — `Value of type 'DefaultAppDB' / 'InMemoryRecordRepository' has no member 'loadTradeOperations'`.

- [ ] **Step 3: Implement `loadTradeOperations` across protocol, SQLite, `DefaultAppDB`, and `InMemoryRecordRepository`**

- In `RecordRepository.swift`: add `func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]]` to `RecordRepository`, and add `public extension RecordRepository` throwing `AppError.internalError(module: "RecordRepository", detail: "loadTradeOperations(recordIds:) unimplemented")`.
- Update comment/test title on `TrainingSessionCoordinatorTests.swift:33-43` (`"RecordRepository: Sendable + 4 核心方法 + loadTradeOperations 默认扩展"`), preserving the 4-method `Stub`.
- In `RecordRepositoryImpl.swift`: add `static func loadTradeOperations(_ db: Database, recordIds: [Int64]) throws -> [Int64: [TradeOperation]]` (deduplicate & sort `uniqueIds`, early return `[:]` if empty, loop stride `500`, run `SELECT record_id, global_tick, period, direction, price, shares, position_tier, commission, stamp_duty, total_cost, created_at FROM trade_operations WHERE record_id IN (...) ORDER BY record_id ASC, id ASC`, decode via `opFromRow(_:)`, group non-empty arrays by `row["record_id"]`).
- In `DefaultAppDB.swift`: forward `loadTradeOperations(recordIds:)` inside `dbQueue.read` translating non-`AppError` errors via `PersistenceErrorMapping.translate`.
- In `InMemoryFakes.swift`: implement `loadTradeOperations(recordIds:)` under `lock`, incrementing `_loadTradeOperationsCallCount` and consuming `_failNextLoadTradeOperations` one-shot.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "RecordRepositoryBatchOpsTests|InMemoryDBFakesTests|PersistenceProtocolsShapeTests"`
Expected: PASS (all cases green, 0 failures).

- [ ] **Step 5: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Persistence/RecordRepository.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionCoordinatorTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/RecordRepositoryBatchOpsTests.swift
git commit -m "feat(persistence): add batch read-only loadTradeOperations query"
```

---

### Task 2: Foundation-Only FIFO Holding Duration & Fee Drag Engine

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift` (ONLY `import Foundation`)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/AnalyticsTradeDiagnosticsTests.swift`

**Interfaces:**
- Consumes: `TrainingRecord`, `TradeOperation`, `TradeDirection` (`Models.swift`).
- Produces:
  - `AnalyticsHoldVerdict: Equatable, Sendable` (`.noBilateralSample`, `.takeProfitFastHoldLoss`, `.balanced`, `.cutLossHoldWin`)
  - `AnalyticsTradeDiagnostics: Equatable, Sendable` with static `.empty`, `winAvgTicks: Double?`, `lossAvgTicks: Double?`, `winDurationText: String`, `lossDurationText: String`, `holdRatioText: String`, `winBarRatio: Double`, `lossBarRatio: Double`, `holdVerdict: AnalyticsHoldVerdict`, `hasTradeSamples: Bool`, `totalCommission: Double`, `totalStampDuty: Double`, `totalFees: Double`, `totalFeesText: String`, `avgFeePerSessionText: String`, `commissionShare: Double`, `stampDutyShare: Double`, `commissionPercentText: String`, `stampDutyPercentText: String`, `feeToGrossProfitText: String`, `feeToGrossProfitSubtitle: String`, `blendedFeeBpText: String`, and `public static func build(records: [(id: Int64, record: TrainingRecord)], opsByRecordId: [Int64: [TradeOperation]], totalProfit: Double) -> AnalyticsTradeDiagnostics`

- [ ] **Step 1: Write failing Swift Testing suite `AnalyticsTradeDiagnosticsTests.swift`**

Pin exact behavioral assertions per Spec §4.2.6 & Review Focus #3/#4:
- `singleBuySellFeeMatchedDurationAndRealFees`: single session buy+sell uses `commission + stampDuty` (ignores `totalCost`), checks weighted ticks & `"¥ ..."` 2-decimal fee formatting.
- `fifoMultiBatchAddAndPartialSellWeightedDuration`: buy 100 @ tick 10 + buy 200 @ tick 30, sell 200 @ tick 70 → consumes 100@10 + 100@30, weighted hold = `50` ticks; remaining 100@30 sold @ tick 130 → hold = `100` ticks.
- `forceCloseTier5SellPairsWithPriorBuys`: end-of-session `.sell` `.tier5` force-close operation (spec §五.1) cleanly closes open FIFO lots and contributes to hold ticks & fee totals identically to voluntary sells.
- `crossSessionLotsNeverLeak`: Session 1 unclosed buy @ tick 5; Session 2 sell @ tick 25 does NOT match Session 1's lot.
- `malformedOpsOversellNegativeTickUnclosedLots`: skips non-finite/non-positive price or shares, caps oversell at matched shares, clamps negative tick diff to `0`, handles `1e-6` flat tolerance (`abs(netPnL) <= 1e-6` excluded from win/loss).
- `durationUnitFormattingAndHoldVerdictThresholds`: verifies `80` ticks = `"1.0 天"`, `20..<80` ticks → hours (`"1.5 小时"` for `30` ticks), `< 20` ticks → minutes (`"15 分钟"` for `5` ticks), `"暂无双边样本"`, `"偏赚快亏扛"` (`< 0.75`), `"持仓节奏均衡"` (`0.75...1.25`), `"截断亏损 · 拿得住"` (`> 1.25`), `"—"` when `nil`.
- `feeDragGrossProfitZeroOrNegativeGuardAndBlendedBp`: `grossProfit = totalProfit + totalFees <= 1e-6` yields `feeToGrossProfitText == "—"` & `feeToGrossProfitSubtitle == "毛利为负"`, never `Inf`/`NaN`; positive `grossProfit` yields unsigned `%`; `totalNotional > 1e-6` yields `"万 X.XX"`; zero notional yields `"—"`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter AnalyticsTradeDiagnosticsTests`
Expected: FAIL — `Cannot find 'AnalyticsTradeDiagnostics' in scope`.

- [ ] **Step 3: Implement `AnalyticsTradeDiagnostics.swift`**

Implement pure `Foundation`-only types cleanly decomposed into small helpers (`< 60` lines per function, `< 10` complexity, ZERO `!` force unwraps — use `if let w = winAvgTicks, let l = lossAvgTicks, l > 1e-6 { w / l } else { nil }`). Normalize `totalFeesText` / percentages without `+`/`-`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter AnalyticsTradeDiagnosticsTests`
Expected: PASS.

- [ ] **Step 5: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/AnalyticsTradeDiagnosticsTests.swift
git commit -m "feat(analytics): add Foundation-only FIFO duration and fee drag engine"
```

---

### Task 3: Foundation-Only `AnalyticsContent` Aggregation Engine

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift` (ONLY `import Foundation`)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/AnalyticsContentTests.swift`

**Interfaces:**
- Consumes: `ProfitSign` (`HomeContent.swift`), `AnalyticsTradeDiagnostics` (Task 2), `TrainingRecord`, `TradeOperation`, `ReviewMarker`.
- Produces:
  - `AnalyticsRange: String, Equatable, Sendable, CaseIterable` (`.all`, `.last10`, `.last30`, `.label`)
  - `AnalyticsEquityPoint: Identifiable, Equatable, Sendable`
  - `AnalyticsDistributionBucket: Identifiable, Equatable, Sendable`
  - `AnalyticsExtremeSessionRow: Identifiable, Equatable, Sendable`
  - `AnalyticsDisciplineMetrics: Equatable, Sendable`
  - `AnalyticsContent: Equatable, Sendable` exposing `diagnostics: AnalyticsTradeDiagnostics`, `.empty`, 5-param `init(...)` (with nested grouped value structs such as `AnalyticsOverviewSummary` & `AnalyticsDiagnosticsSnapshot` so all public `init` params remain `<= 6`), and `public static func build(records: [TrainingRecord], opsByRecordId: [Int64: [TradeOperation]], range: AnalyticsRange, reviewMarkers: [Int64: ReviewMarker] = [:]) -> AnalyticsContent`

- [ ] **Step 1: Write failing Swift Testing suite `AnalyticsContentTests.swift`**

Pin assertions per Spec §4.2.1–4.2.8 & Review Focus #4:
- `emptyRecordsYieldsEmptyState` (`isEmpty == true`, `sessionCount == 0`, empty equity/extremes)
- `singleSessionDegradesGracefullyWithoutConnectingLines` (`equityPoints.count == 1`, `x == 0.5`)
- `rangeFilteringPreservesFullHistorySequenceNumbers` (15 records → `.last10` has sequences `6...15`, `.all` has `1...15`)
- `returnBucketsCoverExactBoundaries` (`-0.06` → `大亏>5%`, `-0.05` → `小亏`, `-0.0` & `0` → `持平`, `0.05` → `小赚`, `0.06` → `大赚>5%`)
- `profitFactorDegradesWhenAllWinOrAllLossAndStreaksBreakOnFlat`
- `disciplineMetricsTrackAbsMaxDrawdownFlatSessionsAndSavedOnlyReviews` (non-positive `maxDrawdown` becomes positive unsigned `%`; trade rhythm `avgBuy / avgSell` formatted `%.1f`; `.inProgress` review excluded from covered ratio; `buy == 0 && sell == 0` counted as flat)
- `extremesAreDisjointAndAllFlatProducesEmptyLists` (Top 2 wins + Top 2 losses never overlap)
- `nonFiniteRecordsDroppedSafelyAndZeroSignedStringsAnywhere` (`NaN`/`Inf`/`-0.0` handled without `!` or `+`/`-` anywhere in formatted outputs)
- `diagnosticsScopedToSelectedRange` (15 sessions with ops; `.last10` delegates only sliced `(id, record)` pairs, `opsByRecordId`, and sliced `totalProfit` to `AnalyticsTradeDiagnostics.build`, excluding ops from the 5 oldest sessions)

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter AnalyticsContentTests`
Expected: FAIL — `Cannot find 'AnalyticsContent' in scope`.

- [ ] **Step 3: Implement `AnalyticsContent.swift`**

Follow Spec §4.2.1–4.2.7:
- Use `compactMap` with `guard let id = record.id` + `.isFinite` validation to produce `[(seq: Int, id: Int64, record: TrainingRecord)]` (zero `!`).
- Slice the normalized `(id, record)` pairs by `range`, then construct `diagnostics = AnalyticsTradeDiagnostics.build(records: slicedPairs, opsByRecordId: opsByRecordId, totalProfit: totalProfit)` (§4.2.6) and expose it as `content.diagnostics: AnalyticsTradeDiagnostics`.
- Split section builders (`buildOverview`, `buildEquityPoints`, `buildDistribution`, `buildDiscipline`, `buildExtremes`) cleanly so file `< 450` lines, every function `< 60` lines, and all public constructors `<= 6` params.
- Self-contained POSIX formatting helpers returning unsigned strings (no `+`/`-`).

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter AnalyticsContentTests`
Expected: PASS.

- [ ] **Step 5: Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/AnalyticsContentTests.swift
git commit -m "feat(analytics): add Foundation-only AnalyticsContent metrics engine"
```

---

### Task 4: `AppNavigationPathReducer` & `AppRouter+Analytics` Async State Machine

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift:40-47`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift:27-120`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterAnalyticsTests.swift`

**Interfaces:**
- Consumes: `RecordRepository.loadTradeOperations`, `AnalyticsContent.build`, `AppRouter.loadHome()` & `AppRouter.selectRecord(id:)`.
- Produces:
  - `AppNavigationDestination: Hashable, Sendable` (`.analytics`, `.training`)
  - `AppNavigationPathReducer.desiredPath(isAnalyticsPresented: Bool, isTrainingActive: Bool) -> [AppNavigationDestination]`
  - `AppRouter` observable properties: `isAnalyticsPresented`, `analyticsRange`, `analyticsContent`, `isLoadingAnalytics`, `analyticsErrorMessage`
  - Test/concurrency await seam on `AppRouter`: `internal var analyticsLoadTask: Task<Void, Never>?` (replaces any prior in-flight `analyticsLoadTask` when `startAnalyticsLoad()` spawns the MainActor outer task awaiting `Task.detached(priority: .userInitiated)` and applying `applyLoadedAnalyticsOps`, letting tests await `await router.analyticsLoadTask?.value` deterministically without `Task.sleep` polling)
  - `AppRouter+Analytics` methods: `openAnalytics()`, `dismissAnalytics()`, `selectAnalyticsRange(_:)`, `refreshAnalyticsIfNeeded()`, `startAnalyticsLoad()`, `applyLoadedAnalyticsOps(_:generation:)`

- [ ] **Step 1: Write failing tests `AppRouterAnalyticsTests.swift`**

Pin Review Focus #1, #2, #5 & Spec §4.3.2–4.3.3:
- `navigationPathReducerCoversAllFlows` (`(false,false)->[]`, `(true,false)->[.analytics]`, `(true,true)->[.analytics,.training]`, `(false,true)->[.training]`)
- `openAnalyticsWithZeroRecordsSkipsTradeOperationsQuery` (`repo.loadTradeOperationsCallCount == 0` when zero records exist, `isLoadingAnalytics == false`)
- `openAnalyticsBuildsOptimisticSnapshotThenLoadsOpsAndUpdatesDiagnostics` (awaits `router.analyticsLoadTask?.value` and asserts `analyticsContent.diagnostics.hasTradeSamples == true` and real fees/hold updated)
- `selectAnalyticsRangeRecomputesInMemoryWithZeroAdditionalDBCalls` (`repo.loadTradeOperationsCallCount` does NOT increment on `.last10` / `.last30`)
- `dismissAnalyticsCancelsStaleInFlightGenerationWriteback` (uses a blocking test `RecordRepository` double synchronized with `DispatchSemaphore` or `AsyncStream`, calls `dismissAnalytics()` before releasing completion, awaits `previousTask?.value`, and verifies stale writeback does not mutate state or re-open)
- `loadTradeOperationsFailurePreservesExistingOverviewAndSetsErrorMessage` (via `failNextLoadTradeOperations = .persistence(.dbCorrupted)`)
- `loadHomeRefreshesOpenAnalyticsAndSelectRecordOpensHistoryModal`
- `blindTestAntiSpoilerPendingTrainingNeverAppearsInAnalytics` (active `PendingTraining` with distinct stock code/name does not appear in `analyticsContent`)

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter AppRouterAnalyticsTests`
Expected: FAIL — missing `AppNavigationDestination` / `openAnalytics`.

- [ ] **Step 3: Implement `HistoryDialogPresentation.swift`, `AppRouter.swift`, and `AppRouter+Analytics.swift`**

- In `HistoryDialogPresentation.swift`: add `AppNavigationDestination` and `AppNavigationPathReducer` (`Foundation`-only).
- In `AppRouter.swift`: widen `recordRepo` and `records` from `private` to `internal`; add analytics state properties; cache `analyticsReviewMarkers` inside `buildHomeSnapshot` (or `loadHome()`) and call `refreshAnalyticsIfNeeded()` at the end of `loadHome()`.
- In `AppRouter+Analytics.swift`: implement Spec §4.3.2 cleanly: `startAnalyticsLoad()` cancels any previous `analyticsLoadTask`, sets `analyticsLoadTask = Task { ... }` on `@MainActor`, awaits `Task.detached(priority: .userInitiated)` capturing only `Sendable` `repo = recordRepo` and `recordIds` (never capturing `self` inside the detached block), then invokes `applyLoadedAnalyticsOps(_:generation:)` back on `@MainActor`, honoring `m05-concurrency-contract.md`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "AppRouterAnalyticsTests|AppRouterTests|HistoryDialogPresentationTests"`
Expected: PASS.

- [ ] **Step 5: Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift \
  ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift \
  ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterAnalyticsTests.swift
git commit -m "feat(router): add AppRouter+Analytics async loading and navigation path reducer"
```

---

### Task 5: Modular Cross-Platform Analytics SwiftUI Views

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsDistributionCardView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsDisciplineCardView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnosticsCardView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsExtremesCardView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsView.swift`

**Interfaces:**
- Consumes: `AnalyticsContent`, `AnalyticsTradeDiagnostics`, `AnalyticsRange`, `HomeSurfaceTheme`.
- Produces:
  - `AnalyticsViewActions` (`onSelectRange: (AnalyticsRange) -> Void`, `onSelectRecord: (Int64) -> Void`, `onDismiss: () -> Void`)
  - `AnalyticsView(content: AnalyticsContent, isLoading: Bool, errorMessage: String?, actions: AnalyticsViewActions)` (4 params `<= 6`)

- [ ] **Step 1: Implement Card 1–3 subviews (`AnalyticsEquityCardView`, `AnalyticsDistributionCardView`, `AnalyticsDisciplineCardView`)**

Ensure pure `import SwiftUI`, `.monospacedDigit()`, `HomeSurfaceTheme` light/OLED dark tokens, `Canvas` equity curve with tap/drag callout + 1-point center dot + 0-point baseline, 5-bucket vertical bar histogram, and 2×2 discipline metrics grid. Keep each file `< 300` lines and every property/helper `< 60` lines.

- [ ] **Step 2: Implement Card 4–5 & `AnalyticsView` (`AnalyticsTradeDiagnosticsCardView`, `AnalyticsExtremesCardView`, `AnalyticsView`)**

- `AnalyticsTradeDiagnosticsCardView`: permanently expanded Plan C diagnostics (A. winning hold vs losing hold horizontal bars + verdict capsule + `"80 根 3m = 1 交易日"` subtitle; B. total fees, avg/session, commission vs stamp duty stacked split bar, `"占毛盈利比"` primary + `"综合费率"` 万分比 secondary).
- `AnalyticsExtremesCardView`: Top 2 best + Top 2 worst clickable rows with `"已复盘"` badge, drawdown, unsigned P&L, and flat-session fallback copy.
- `AnalyticsView`: `.navigationBarBackButtonHidden(true)`, custom header (`‹ 首页`, `"战绩统计与分析"`, session count pill), `全部 / 近 10 局 / 近 30 局` selector, non-blocking loading/error banners, empty state card with return-home CTA, and 5 cards vertical stack.

- [ ] **Step 3: Compile check & existing test suite verification**

Run: `swift build --package-path ios/Contracts && swift test --package-path ios/Contracts`
Expected: 0 build errors/warnings on macOS host, all existing + new tests pass.

- [ ] **Step 4: Commit Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/Analytics*.swift
git commit -m "feat(ui): add modular Plan C performance analytics SwiftUI cards"
```

---

### Task 6: Home Entry Capsule, Multi-Level `NavigationStack(path:)` & Source Guards

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift:10-25, 88-100`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift:8-24, 101-125`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift:6-90`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeViewSourceCompatTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDAnalyticsSourceGuardTests.swift`

**Interfaces:**
- Consumes: `AnalyticsView`, `AnalyticsViewActions`, `AppNavigationDestination`, `AppNavigationPathReducer`, `AppRouter+Analytics`.
- Produces:
  - `HomePrimaryActions.init(..., onOpenAnalytics: @escaping () -> Void = {})` (4 params `<= 6`)
  - `HomeAssetCardView.init(..., onOpenAnalytics: @escaping () -> Void = {})` (4 params `<= 6`)

- [ ] **Step 1: Write failing source-guard & compat tests (`TrackDAnalyticsSourceGuardTests.swift` + `HomeViewSourceCompatTests.swift`)**

- In `HomeViewSourceCompatTests.swift`: add test exercising 4-param `HomePrimaryActions` with `onOpenAnalytics`, while keeping existing 3-param & 5-param legacy tests untouched.
- In `TrackDAnalyticsSourceGuardTests.swift`:
  - `AnalyticsContent.swift` & `AnalyticsTradeDiagnostics.swift`: assert `import Foundation`, `!contains("import SwiftUI")`, `!contains("import UIKit")`, `!contains("pending_training")`, `!contains("pending_replay")`.
  - `AppRouter+Analytics.swift`: assert `!contains("pending_training")`, `!contains("pending_replay")`, `loadTradeOperations(`.
  - `AppRootView.swift`: assert `NavigationStack(path:`, `AppNavigationDestination`, `.training` keeps `.navigationBarBackButtonHidden(true)`, preserves `.navigationBarBackButtonHidden`, preserves `onDismiss:`, preserves `shouldReloadHomeOnSheetDismiss`, and `!contains(".popover(")`.
  - `HomeAssetCardView.swift`: assert `"战绩分析"` capsule present cleanly inside card.
  - All 6 new SwiftUI views (`AnalyticsView.swift` & `Analytics*CardView.swift`): assert `import SwiftUI` only, zero third-party chart libraries (`!contains("import Charts")`, `!contains("import UIKit")`), `HomeSurfaceTheme` token usage, `.monospacedDigit()`, `.navigationBarBackButtonHidden(true)` on `AnalyticsView.swift`, and zero `!` force-unwraps across all new Analytics Swift files.

- [ ] **Step 2: Run guard tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "TrackDAnalyticsSourceGuardTests|HomeViewSourceCompatTests"`
Expected: FAIL — `AppRootView.swift` / `HomeAssetCardView.swift` / `HomeView.swift` not updated yet.

- [ ] **Step 3: Wire `HomeAssetCardView`, `HomeView`, and `AppRootView`**

- `HomeAssetCardView.swift`: accept `onOpenAnalytics: () -> Void = {}`, render compact `"战绩分析"` + chevron + `chart.bar.xaxis` capsule right-aligned on the `较初始资金` sub-row (always clickable even when `isPrivacyHidden == true`), using `HomeSurfaceTheme.accentSoftBackground` / `accentColor`.
- `HomeView.swift`: add `public let onOpenAnalytics: () -> Void` (defaulted `{}`) to `HomePrimaryActions` and pass `actions.primary.onOpenAnalytics` into `HomeAssetCardView`.
- `AppRootView.swift`:
  - Add `@State private var navPath: [AppNavigationDestination] = []`.
  - Use `NavigationStack(path: $navPath)` with `.navigationDestination(for: AppNavigationDestination.self)` switching `.analytics` (`AnalyticsView(...)`) and `.training` (`TrainingView(...).navigationBarBackButtonHidden(true)`).
  - Add helper `reconcileNavPath()` calling `AppNavigationPathReducer.desiredPath(isAnalyticsPresented: router.isAnalyticsPresented, isTrainingActive: router.activeTraining != nil)` on `.onChange(of: router.isAnalyticsPresented)` and `.onChange(of: router.activeTraining != nil)`, and sync back on `.onChange(of: navPath)` (`dismissAnalytics()` / defensive `exitTraining()`).
  - Wire `onOpenAnalytics: { router.openAnalytics() }` in `HomePrimaryActions`.

- [ ] **Step 4: Run guard & full host tests to verify pass**

Run: `swift test --package-path ios/Contracts`
Expected: PASS (100% green, including all `TrackDUIViewSourceGuardTests` and `TrackDAnalyticsSourceGuardTests`).

- [ ] **Step 5: Commit Task 6**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift \
  ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeViewSourceCompatTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDAnalyticsSourceGuardTests.swift
git commit -m "feat(navigation): wire Home entry capsule and multi-level NavigationStack"
```

---

### Task 7: Full Verification Gate, Parallel Isolation Audit & Independent L2 Pre-PR Review

**Files:**
- Read/Verify entire diff (`origin/main..HEAD`), update `.github/scripts/catalyst-total-baseline.txt` ONLY if Mac Catalyst total test count changed cleanly per repo gate script.

- [ ] **Step 1: Run Host `swift test`**

Run: `swift test --package-path ios/Contracts`
Expected: All tests pass, exit 0.

- [ ] **Step 2: Run Mac Catalyst `xcodebuild test` + Catalyst Gate**

Run:
1. `xcodebuild test -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'platform=macOS,variant=Mac Catalyst'`
2. `bash .github/scripts/catalyst-gate.sh`
3. `bash .github/scripts/catalyst-gate.test.sh`
If `catalyst-gate.sh` reports updated total test count from new unit tests, inspect `uikit-expected-tests.py` / `.github/scripts/catalyst-total-baseline.txt`, sync the baseline, commit the baseline file separately (`chore(ci): update catalyst test count baseline`), and re-run both gate scripts to green.

- [ ] **Step 3: Run iOS Simulator build verification**

Run: `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`, 0 errors.

- [ ] **Step 4: Run Swift engineering quality check & parallel isolation audit**

Run:
1. `./scripts/quality-check.sh --swift` (resolve any SwiftLint/Lizard warning in touched/new files and re-run)
2. `git diff --name-only origin/main..HEAD` (verify zero forbidden files modified, `CONTRACT_VERSION` == `"1.17"`, zero SQLite migrations)

- [ ] **Step 5: Run Independent L2 Pre-PR Review (`Review Routing V1.7.1`)**

Run OMP (`opencode-go/glm-5.3`, `thinking: high`, `repository_read_only`, `read,grep,glob`) covering `git diff origin/main..HEAD` tied to current HEAD SHA + actual verification outputs. Fix any valid blockers, re-verify affected checks, re-review until **`PASS`** (within 3-round soft limit), clean up temporary raw OMP scratch files, and present the final report + Review Record to the user.

---

## Plan Review Record (`Review Routing V1.7.1`)

- **Review**: `Plan Review` (W3 阶段正式实施计划独立评审)
- **Tier**: `L2`
- **Reviewer requested**: `opencode-go/glm-5.3` (`thinking: high`, `repository_read_only`, `read, grep, glob`)
- **Runtime observed**:
  - Round 1: `glm-5.3` (exit 0, 7436 JSONL events, 39 read-only tool calls: `read: 24, glob: 4, grep: 11`, `stopReason: stop`, 0 errors) -> `CHANGES_REQUIRED`
  - Round 2: `glm-5.3` (exit 0, 1430 JSONL events, 8 read-only tool calls: `read: 5, glob: 1, grep: 2`, `stopReason: stop`, 0 errors) -> **`PASS`**
- **Outcome**: `PASS` (Round 2 verified closure of 2 Majors (`AnalyticsContent.diagnostics` data path + `AppRouter.analyticsLoadTask` deterministic await seam), 3 Minors, and 1 Suggestion; 0 remaining blockers)
- **Rounds**: `2`
- **Failed invocations**: `0`
- **Fallback / escalation**: `none`
- **Budget extensions**: `none`
- **Unresolved blockers**: `none`
