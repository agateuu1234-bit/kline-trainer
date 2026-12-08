# B2.6 Implementation Plan: K-Line/Bar Visual Polish + Full-Panel Crosshair + Main/Sub Multi-Select & Sync Cycling + 0~4 Adaptive Sub-Charts

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver B2.6 visual polish (`1.0pt` candle wicks/dojis, unified `candleWidth` sub-chart bars), full-panel crosshair sliding with real-time sub-chart Y readings, main/sub multi-select + drag reordering + synchronized tap-cycling, and adaptive `0~4` sub-chart layout with lossless legacy config migration.

**Architecture:** Extract all layout, geometry, capacity capping, cycling state, crosshair zone/value resolution, and JSON migration rules into platform-independent pure types inside `KlineTrainerContracts`, tested directly via `swift test --package-path ios/Contracts`, while keeping UIKit (`KLineView`, `ChartGestureArbiter`, `ChartContainerView`) and SwiftUI (`SettingsChartIndicators*`, `ChartIndicatorsOverview*`, `TrainingView`) thin, modular (<500 lines per UI file), and verified under Mac Catalyst and iOS builds.

**Tech Stack:** Swift 6.0, CoreGraphics, UIKit (`#if canImport(UIKit)`), SwiftUI, Swift Testing (`Testing`), SwiftPM (`ios/Contracts`), Xcode 16 (`Mac Catalyst` + `iOS`).

**Spec:** [2026-12-08-b26-chart-polish-crosshair-subcharts-cycle-design.md](docs/superpowers/specs/2026-12-08-b26-chart-polish-crosshair-subcharts-cycle-design.md)

**Plan Review (L2):**
```text
Review: Plan docs/superpowers/plans/2026-12-08-b26-chart-polish-crosshair-subcharts-cycle.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go/glm-5.3, stopReason=stop, tools=[read, grep, glob]
Reason: Multi-task implementation plan covering cross-module layout, config migration, state machine, UIKit, and SwiftUI
Outcome: PASS (both Major findings + 4 Minor/2 Suggestion clarifications applied inline)
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

## Global Constraints
- Base branch: `origin/main` at `a6879e5c` (D1.5 merged); branch `feat/b26-chart-polish-crosshair-subcharts-cycle` only.
- Do NOT touch backend code, `CONTRACT_VERSION`, or frozen Wave 0 governance docs (`docs/governance/m01-*`, `m04-*`, `m05-*`).
- Zero compiler warnings in `ios/Contracts/Sources/` (Catalyst gate G4).
- Every indicator UI file in `SettingsChartIndicatorsSourceGuardTests.indicatorUIFilePaths` MUST be `< 500` lines and satisfy the Swift 6.1.2 `Binding(get:set:)` capture guard.
- Keep `PublicGestureSurfaceTests.swift` compiling without `@testable` (preserve public API source compatibility).
- For `.mainChart` hover zone, `CrosshairResolved.cursorReadingText` is defined as `priceLabel.text` (`String(format: "%.2f", price)`), ensuring both main and sub-chart zones populate `cursorReadingText` deterministically.

## Review Focus
1. **Crosshair main-legend safe band vs sub-chart activation**: When `subCharts` are present, long-pressing inside the main legend strip (`frames.mainChart.minY ..< mainPlotFrame.minY`) must still NOT hijack legend taps when `subCharts.isEmpty`, and dragging from main plot into any sub-chart or its legend strip / divider seam must snap cleanly to the nearest `plotFrame` without flickering or disappearing. Test both empty-subchart legend exclusion and multi-subchart gap snapping in `CrosshairLayoutTests`.
2. **Configured slot index vs visual index mismatch**: When slot 0 is empty and slots 2 & 3 hold multi-indicator lists, `SubChartRenderData.slotIndex` must remain `2` and `3` (not `0` and `1`), so tapping visual sub-chart 0 cycles configured slot `2` (`subChartSlots[2]`) and tapping visual sub-chart 1 cycles configured slot `3`. Test this non-contiguous slot mapping in `ChartIndicatorCycleStateTests` and `RenderStateBuilderIndicatorTests`.
3. **Config edit convergence during active cycling**: If the user is viewing `.single(.ema)` or slot index `2`, then edits settings to disable `.ema` or shorten slot `0`'s list to 1 item, `ChartIndicatorCycleState.reconciled(for:)` and `TrainingEngine.chartIndicatorConfig.didSet` must immediately converge without crashing or rendering a disabled indicator. Test in `ChartIndicatorCycleStateTests`.
4. **Legacy JSON migration & `.none` slot handling**: Decoding legacy `{ "main": {...}, "subChart1": "none", "subChart2": "kdj", "subChartParams": {...} }` without `mainOrder` or `subChartSlots` must produce `[empty, [.kdj], empty, empty]` with default 13-item `mainOrder` and preserve custom parameters/per-line styles. Test in `ChartIndicatorConfigTests` and `SettingsDAOIndicatorConfigTests`.
5. **Dual-pane red border (`activePanel`) & gesture conflict isolation**: Tapping any panel's chart body cycles indicators synchronously across both panels and MUST NOT change `engine.activePanel`; tapping during drawing mode or crosshair mode or on the fused top bar / `+N` legend badge MUST NOT cycle indicators. Test in `B26ChartInteractionUIKitTests` and `FusedTopBarUIKitTests`.

---

### Task 1: Candle Wick/Doji `1.0pt`, Crosshair Line Clarity & Unified Sub-Chart Bar Width

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/MainChartLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData+SubChartsExtra.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/MainChartLayoutTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartVisualPolishTests.swift`

**Interfaces:**
- Produces:
  - `MainChartLayout.wickLineWidthPt: CGFloat` (`1.0`)
  - `MainChartLayout.minDojiBodyHeightPt: CGFloat` (`1.0`)
  - `CrosshairLayout.lineWidthPt: CGFloat` (`0.75`)
  - `CrosshairLayout.lineAlpha: CGFloat` (`0.85`)
  - `IndicatorRenderDataBuilder.subChartMinBarHeightPt: CGFloat` (`1.0`)

- [ ] **Step 1: Write failing tests**
  - Update `MainChartLayoutTests.dojiMinBody` to expect `s.bodyRect.height == 1.0`.
  - Create `ChartVisualPolishTests.swift`:
    - `wickAndDojiAreOnePoint`: asserts `MainChartLayout.wickLineWidthPt == 1.0`, `MainChartLayout.minDojiBodyHeightPt == 1.0`, and doji height `== 1.0` at both `displayScale = 2` and `3`.
    - `crosshairConstantsAreSharper`: asserts `CrosshairLayout.lineWidthPt == 0.75` and `CrosshairLayout.lineAlpha == 0.85`.
    - `volAndMacdBarsShareCandleWidthAndOnePointMinHeight`: builds `VOL` and `MACD` `SubChartRenderData` via `IndicatorRenderDataBuilder.buildSubCharts`, asserts `volBar.rect.width == geometry.candleWidth`, `macdBar.rect.width == geometry.candleWidth`, and zero-value MACD bar has `height == 1.0` (`>= 1.0`) at `displayScale = 3`.
- [ ] **Step 2: Run targeted tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter "MainChartLayoutCandleTests|ChartVisualPolishTests"`
  - Expected: FAIL (`0.5 != 1.0`, missing constants, `macdBar.rect.width != candleWidth`).
- [ ] **Step 3: Implement Task 1 constants and rendering updates**
  - In `MainChartLayout.swift`: add `wickLineWidthPt = 1.0`, `minDojiBodyHeightPt = 1.0`, set `minBody = minDojiBodyHeightPt` in `candleShapes`, update stale `L6` comment.
  - In `KLineView+Candles.swift`: use `MainChartLayout.wickLineWidthPt` in `drawCandles`.
  - In `CrosshairLayout.swift`: add `lineWidthPt = 0.75`, `lineAlpha = 0.85`.
  - In `KLineView+Crosshair.swift`: stroke crosshair lines using `currentPalette.text.withAlphaComponent(CrosshairLayout.lineAlpha)` and `CrosshairLayout.lineWidthPt`.
  - In `IndicatorRenderData.swift`: add `static let subChartMinBarHeightPt: CGFloat = 1.0`.
  - In `IndicatorRenderData+SubChartsExtra.swift`: update `buildVolBars` `minBar = subChartMinBarHeightPt`; update `buildMacdBars` `width = mapper.geometry.candleWidth` and `minBar = subChartMinBarHeightPt`.
- [ ] **Step 4: Run tests to verify pass**
  - Run: `swift test --package-path ios/Contracts --filter "MainChartLayout|ChartVisualPolishTests"`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/Render/MainChartLayout.swift ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData+SubChartsExtra.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/MainChartLayoutTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartVisualPolishTests.swift`
  - `git commit -m "feat(b2.6): sharpen wicks/dojis/crosshair and unify sub-chart bar widths"`

---

### Task 2: `SubChartCapacityPolicy`, `ChartPanelFrames` 0~4 Split, `IndicatorMapper.yToValue`, `AxisGridLayout`

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartCapacityPolicy.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/GeometryTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/SubChartCapacityPolicyTests.swift`

**Interfaces:**
- Produces:
  - `ChartDisplayLayoutContext` (`.portraitSinglePane`, `.portraitDualPane`, `.iphoneLandscape`, `.ipadLargeScreen`)
  - `SubChartCapacityPolicy.layoutContext(paneMode: PaneDisplayMode, isLandscape: Bool, isLargeScreen: Bool) -> ChartDisplayLayoutContext`
  - `SubChartCapacityPolicy.maxVisibleSubCharts(for context: ChartDisplayLayoutContext) -> Int`
  - `SubChartCapacityPolicy.maxVisibleSubCharts(paneMode: PaneDisplayMode, isLandscape: Bool = false, isLargeScreen: Bool = false) -> Int`
  - `ChartPanelFrames.subCharts: [CGRect]`, `ChartPanelFrames.contentBottomY: CGFloat`, `ChartPanelFrames.init(mainChart: CGRect, subCharts: [CGRect])`
  - `IndicatorMapper.yToValue(_ y: CGFloat) -> Double`

- [ ] **Step 1: Write failing tests**
  - `SubChartCapacityPolicyTests.swift`:
    - `portraitSinglePaneAllowsFour`, `ipadLargeScreenAllowsFourInDualAndSingle`, `portraitDualPaneCapsAtTwo`, `iphoneLandscapeCapsAtTwoInSingleAndDual`.
  - `GeometryTests.swift`:
    - `indicatorMapperYToValueRoundTrip` (verifies `valueToY` ↔ `yToValue` round-trip and `frame.height == 0` / non-finite guard).
  - `DynamicChartGeometryTests.swift`:
    - `splitThreeSubChartsRatio` (`46%` main + `18% × 3`, contiguous, `contentBottomY == rect.maxY`).
    - `splitFourSubChartsRatio` (`40%` main + `15% × 4`, contiguous, `contentBottomY == rect.maxY`, `subCharts.count == 4`).
    - `legacyVolumeAndMacdAnchorsPreservedAcrossZeroToFour`.
- [ ] **Step 2: Run targeted tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter "SubChartCapacityPolicyTests|GeometryTests|DynamicChartGeometryTests"`
  - Expected: FAIL (missing `SubChartCapacityPolicy`, `yToValue`, `subCharts` / 3~4 splits).
- [ ] **Step 3: Implement `SubChartCapacityPolicy`, `ChartPanelFrames` 0~4 split, `IndicatorMapper.yToValue`, `AxisGridLayout.contentBottomY`**
  - Create `SubChartCapacityPolicy.swift`.
  - Update `Geometry.swift`:
    - `ChartPanelFrames`: stored `mainChart`, `subCharts`, `volumeChart`, `macdChart`; computed `contentBottomY`; in every constructor (`init(mainChart:subCharts:)`, legacy 3-arg `init(mainChart:volumeChart:macdChart:)`, and `split`), derive `volumeChart = subCharts.indices.contains(0) ? subCharts[0] : bottomAnchor` and `macdChart = subCharts.last ?? bottomAnchor` consistently (where `bottomAnchor = CGRect(x: mainChart.minX, y: mainChart.maxY, width: mainChart.width, height: 0)` when `subCharts` is empty).
    - `ChartPanelFrames.split(in rect: CGRect, subChartCount: Int)`: `0` (100%), `1` (75/25), `2` (60/15/25), `3` (46/18/18/remainder), `>=4` (40/15/15/15/remainder).
    - Add `IndicatorMapper.yToValue(_ y: CGFloat) -> Double`.
  - Update `AxisGridLayout.swift`: use `frames.contentBottomY` instead of `frames.macdChart.maxY` in `timeTicks`.
- [ ] **Step 4: Run tests to verify pass**
  - Run: `swift test --package-path ios/Contracts --filter "SubChartCapacityPolicyTests|GeometryTests|DynamicChartGeometryTests|AxisGridLayout"`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartCapacityPolicy.swift ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift ios/Contracts/Tests/KlineTrainerContractsTests/GeometryTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/SubChartCapacityPolicyTests.swift`
  - `git commit -m "feat(b2.6): add 0-4 sub-chart panel split, capacity policy, and IndicatorMapper.yToValue"`

---

### Task 3: `ChartIndicatorConfig` (4 Multi-Select Slots + `mainOrder` + Legacy JSON Migration) & `ChartIndicatorCycleState`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+Storage.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+Coding.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+CodingHelpers.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorCycleState.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorConfigTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorCycleStateTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOIndicatorConfigTests.swift`

**Interfaces:**
- Produces:
  - `MainChartIndicatorConfig.defaultMainOrder: [MainIndicatorType]`
  - `MainChartIndicatorConfig.mainOrder: [MainIndicatorType]`
  - `MainChartIndicatorConfig.enabledMainIndicatorsInOrder: [MainIndicatorType]`
  - `MainChartIndicatorConfig.moveMainIndicators(fromOffsets: IndexSet, toOffset: Int)`
  - `SubChartSlotConfig` (`indicators: [SubChartIndicatorType]`, `isEnabled`, `primaryIndicator`, `normalized()`, `mutating func toggle(_ type: SubChartIndicatorType)`, `mutating func move(fromOffsets: IndexSet, toOffset: Int)`)
  - `ChartIndicatorConfig.maxSubChartSlotCount` (`4`), `subChartSlots: [SubChartSlotConfig]`, `enabledSubChartSlots: [(slotIndex: Int, config: SubChartSlotConfig)]`, `applying(cycleState: ChartIndicatorCycleState) -> ChartIndicatorConfig`
  - `MainIndicatorCyclePhase` (`.allOverlay`, `.single(MainIndicatorType)`, `.naked`)
  - `ChartIndicatorCycleState` (`mainPhase`, `subChartIndices`, `activeSubChartIndicator(forSlot:in:)`, `cycleMain(using:)`, `cycleSubChart(slotIndex:using:)`, `reconciled(for:)`)
  - `ChartTapZone` (`.mainChart`, `.subChart(configuredSlotIndex: Int)`), `ChartTapZoneResolver.resolve(at:frames:subCharts:)`

- [ ] **Step 1: Write failing tests**
  - Update `ChartIndicatorConfigTests.swift`:
    - Update `subChart1 = .none` / `activeSubCharts` / `layoutRatioSummary()` assertions for `0...4` slots (`0副图: 100%主图`, `1副图: 75%主图 + 25%副图`, `2副图: 60%主图 + 15%副图1 + 25%副图2`, `3副图: 46%主图 + 18%×3副图`, `4副图: 40%主图 + 15%×4副图`).
    - Add `legacyJsonMigratesWithoutMainOrderOrSubChartSlotsAndPreservesParams` (including `"subChart1": "none"` -> disabled slot 0).
    - Add `mainOrderNormalizationDeduplicatesAndAppendsMissingCases`.
    - Add `subChartSlotToggleMoveAndFourSlotRoundTrip`.
  - Create `ChartIndicatorCycleStateTests.swift`:
    - `mainCycleWithMultipleEnabledRespectsCustomOrder` (`All Overlay -> Ind1 -> Ind2 -> ... -> Naked -> All Overlay`).
    - `mainCycleWithSingleEnabledTogglesIndicatorAndNaked` (`Ind1 <-> Naked`).
    - `mainCycleWithZeroEnabledOrGlobalNakedModeIsNoop`.
    - `subChartSlotCycleLoopsWithinSlotOnlyAndIgnoresSingleItem`.
    - `reconciledConvergesSafelyAfterConfigEdit` (disabled active main indicator or shortened slot list).
    - `applyingCycleStateProducesAccurateEffectiveConfigAndPreservesStyles`.
    - `nonContiguousSlotTapResolvesConfiguredSlotIndex` (slot 0 empty, slots 2 & 3 active).
  - Add legacy JSON round-trip test in `SettingsDAOIndicatorConfigTests.swift`.
- [ ] **Step 2: Run targeted tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter "ChartIndicatorConfigTests|ChartIndicatorCycleStateTests|SettingsDAOIndicatorConfigTests"`
  - Expected: FAIL (missing `mainOrder`, `subChartSlots`, `ChartIndicatorCycleState`).
- [ ] **Step 3: Implement model, coding migration, and cycling state machine**
  - Update `ChartIndicatorConfig.swift` and `ChartIndicatorConfig+Storage.swift`:
    - Add `mainOrder` to `MainChartIndicatorStorage` and `MainChartIndicatorConfig`, `normalizeMainOrder`, `enabledMainIndicatorsInOrder`, `moveMainIndicators(fromOffsets:toOffset:)`.
    - Add `SubChartSlotConfig` and `subChartSlots: [SubChartSlotConfig]` on `ChartIndicatorConfig` (normalized to exact length 4; legacy 4-arg init + `subChart1`/`subChart2` computed properties where `.none` maps to empty slot).
  - Update `ChartIndicatorConfig+Coding.swift` & `+CodingHelpers.swift`:
    - Decode `mainOrder` (fallback `defaultMainOrder`), `subChartSlots` (or migrate legacy `subChart1`/`subChart2` when `subChartSlots` absent). Canonical encode via `JSONEncoder`.
    - Preserve all `subChartParams` and per-line styles losslessly.
  - Create `ChartIndicatorCycleState.swift` with `MainIndicatorCyclePhase`, `ChartIndicatorCycleState`, `ChartIndicatorConfig.applying(cycleState:)`, and `ChartTapZoneResolver`.
- [ ] **Step 4: Run tests to verify pass**
  - Run: `swift test --package-path ios/Contracts --filter "ChartIndicatorConfigTests|ChartIndicatorCycleStateTests|SettingsDAOIndicatorConfigTests"`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+Storage.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+Coding.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+CodingHelpers.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorCycleState.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorConfigTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorCycleStateTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOIndicatorConfigTests.swift`
  - `git commit -m "feat(b2.6): add 4 multi-select sub-chart slots, main order, legacy migration, and cycle state machine"`

---

### Task 4: 0~4 Sub-Chart Calculation, RenderData, Legend Priority Order & `RenderStateBuilder` Capacity Cap

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder+Indicators.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`

**Interfaces:**
- Consumes: `ChartIndicatorConfig.enabledSubChartSlots`, `MainChartIndicatorConfig.mainOrder`, `ChartPanelFrames.split(in:subChartCount:)`, `SubChartCapacityPolicy`, `ChartIndicatorCycleState`.
- Decision: Task 4 owns `TrainingEngine.indicatorCycleState` stored property, `TrainingEngine.effectiveChartIndicatorConfig`, and `chartIndicatorConfig.didSet` reconciliation; Task 6 owns only the two cycle mutators (`cycleMainIndicator`, `cycleSubChartIndicator`) and gesture/UI wiring. Note: `KLineView+SubCharts.swift` is already `[SubChartRenderData]` array-driven and needs no code changes. `TrainingEngine` is recreated per session, so `indicatorCycleState` resets cleanly on every new session.
- Produces:
  - `PanelIndicatorSnapshot.subCharts: [SubChartComputedSeries]` (with backward-compat `subChart1` / `subChart2` computed accessors and legacy init)
  - `TrainingEngine.indicatorCycleState`, `TrainingEngine.effectiveChartIndicatorConfig`
  - `RenderStateBuilder.make(engine:panel:bounds:crosshair:isMainLegendExpanded:topBarStyle:maxVisibleSubCharts:)`

- [ ] **Step 1: Write failing tests**
  - `IndicatorCalculatorTests.swift`: `computeAllSupportsFourEnabledSubChartSlotsAndNonContiguousSlots` (slots 0..3 all enabled -> `snapshot.subCharts.count == 4`; only slots 2 & 3 enabled -> `snapshot.subCharts.count == 2`).
  - `IndicatorLegendLayoutTests.swift`:
    - `defaultMainOrderPreservesLegendOrder` (regression guard).
    - `customMainOrderChangesMainLegendOrder`.
    - `buildSupportsThreeAndFourSubChartsAndPreservesConfiguredSlotIndex`.
  - `RenderStateBuilderIndicatorTests.swift`:
    - `fourSubChartsRenderInSinglePaneAndCapToTwoInDualPane` (same `engine.chartIndicatorConfig` with 4 enabled slots: dual pane renders 2 sub-charts, switching to single pane renders all 4, switching back renders 2 without mutating config).
    - `nonContiguousSlotsPreserveConfiguredSlotIndex` (slot 0 empty, slots 2 & 3 enabled -> `renderState.subCharts.map(\.slotIndex) == [2, 3]`).
- [ ] **Step 2: Run targeted tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter "IndicatorCalculatorTests|IndicatorLegendLayoutTests|RenderStateBuilderIndicatorTests"`
  - Expected: FAIL.
- [ ] **Step 3: Implement 0~4 pipeline & `mainOrder` legend ordering**
  - `IndicatorCalculator.swift`: update `PanelIndicatorSnapshot` to store `subCharts: [SubChartComputedSeries]`, expose `subChart1`/`subChart2` as computed (`subCharts.first`, `subCharts.dropFirst().first`), preserve legacy init; update `computeAll` to compute `norm.enabledSubChartSlots.map { computeSubChart($0.config.primaryIndicator, ...) }`.
  - `IndicatorRenderData.swift`: update `buildSubCharts` to accept `activeSlots: [(slotIndex: Int, config: SubChartSlotConfig)]? = nil` (or read `norm.enabledSubChartSlots`), pair `series` with `panelFrames.subCharts[visibleIdx]`, and set `SubChartRenderData.slotIndex = slot.slotIndex`.
  - `IndicatorLegendLayout.swift`: update `buildMainItems` to iterate `norm.main.mainOrder` and update sub-chart row building to map over `zip(visibleSlots, zip(snapshot.subCharts, panelFrames.subCharts))` preserving `slot.slotIndex`.
  - `TrainingEngine.swift`: add `public private(set) var indicatorCycleState = ChartIndicatorCycleState()` + `public var effectiveChartIndicatorConfig` + `didSet` reconciliation on `chartIndicatorConfig`.
  - `RenderStateBuilder.swift` & `RenderStateBuilder+Indicators.swift`: add `maxVisibleSubCharts: Int? = nil` to `make(...)` and `IndicatorStageInput`; compute `effectiveConfig = engine.effectiveChartIndicatorConfig`; slice visible slots via `prefix(maxVisible)` to split `ChartPanelFrames.split(in: bounds, subChartCount: visibleSlots.count)` and pass into `IndicatorRenderDataBuilder` & `IndicatorLegendLayout`.
- [ ] **Step 4: Run tests to verify pass**
  - Run: `swift test --package-path ios/Contracts --filter "IndicatorCalculatorTests|IndicatorLegendLayoutTests|RenderStateBuilderIndicatorTests"`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder+Indicators.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`
  - `git commit -m "feat(b2.6): support 0-4 sub-chart computation, rendering, legend order, and capacity capping"`

---

### Task 5: Full-Panel Crosshair Sliding & Real-Time Sub-Chart Y-Axis Readings

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSidebarContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSidebarContentTests.swift`

**Interfaces:**
- Produces:
  - `CrosshairHoverZone`, `CrosshairResolved.hoverZone`, `CrosshairResolved.cursorReadingText`
  - `CrosshairLayout.containsInteractivePoint(_:frames:fallbackMainPlotFrame:hasSubCharts:) -> Bool`
  - `CrosshairLayout.formatSubChartValue(_:for:) -> String`
  - `CrosshairLayout.resolve(at:mapper:candles:frames:subCharts:)` (`subCharts` defaults to `[]`)
  - `CrosshairSidebarContent.make(..., cursorReadingOverride: (text: String, color: ValueColor)? = nil)`

- [ ] **Step 1: Write failing tests**
  - `CrosshairLayoutTests.swift`:
    - `slidingIntoSubChartZeroThroughThreeResolvesSubChartValueAndLeftLabel` (0~4 sub-charts; vertical line spans `mainChart.minY ..< contentBottomY`; time label anchors at `contentBottomY`; horizontal line & left axis label sit in hovered sub-chart).
    - `gapAndSubChartLegendBandSnapsToNearestPlotFrameWithoutDisappearing` (no flicker/nil on sub-chart legend strip or main/sub divider seam; `subCharts.isEmpty` keeps main legend strip protection).
    - `formatSubChartValueFormatsVolObvOscillatorsAndDecimals` (`VOL` 万/亿/integer, `OBV` signed compact, `KDJ`/`RSI` `%.1f`, `MACD`/`CMF` `%.2f`/`%.4f`, non-finite `--`).
  - `CrosshairSidebarContentTests.swift`:
    - `cursorReadingOverrideReplacesTopReadingAndRetainsOHLCRows` (top text/color switched to sub-chart value `.neutral`, while `开/高/低/收/涨跌/涨跌幅/成交量/成交额` remain identical).
- [ ] **Step 2: Run targeted tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter "CrosshairLayout|CrosshairWholePanelTests|CrosshairSidebarContentTests"`
  - Expected: FAIL.
- [ ] **Step 3: Implement full-panel crosshair resolution, UIKit rendering, and gesture bounds**
  - `CrosshairLayout.swift`: add `CrosshairHoverZone`, `hoverZone`, `cursorReadingText`, `containsInteractivePoint`, `resolveZone`, `formatSubChartValue`, and extend `resolve(at:mapper:candles:frames:subCharts:)`.
  - `CrosshairSidebarContent.swift`: add `cursorReadingOverride: (text: String, color: ValueColor)? = nil` to `make(...)`.
  - `KLineView+Crosshair.swift`: pass `subCharts: self.renderState.subCharts` to `CrosshairLayout.resolve`; when `.subChart`, pass `cursorReadingOverride: (resolved.cursorReadingText, .neutral)` to `CrosshairSidebarContent.make`.
  - `ChartContainerView.swift`: update `enterCrosshair` and `moveCrosshair` to check `CrosshairLayout.containsInteractivePoint(location, frames: view.renderState.frames, fallbackMainPlotFrame: vp.mainChartFrame, hasSubCharts: !view.renderState.subCharts.isEmpty)` (and also wire `currentMaxVisibleSubCharts` helper in `rebuildRenderState` and `setCrosshair`).
- [ ] **Step 4: Run tests to verify pass**
  - Run: `swift test --package-path ios/Contracts --filter "CrosshairLayout|CrosshairWholePanelTests|CrosshairSidebarContentTests|DynamicChartGeometryTests"`
  - Expected: PASS (including `DynamicChartGeometryTests` zero-overlap main-legend guard).
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSidebarContent.swift ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairLayoutTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSidebarContentTests.swift`
  - `git commit -m "feat(b2.6): allow crosshair in all visible sub-charts with live Y-axis readings"`

---

### Task 6: Sync Tap-to-Cycle Engine Actions, Gesture Routing & UIKit Integration Tests

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/B26ChartInteractionUIKitTests.swift`

**Interfaces:**
- Produces:
  - `TrainingEngine.cycleMainIndicator()`
  - `TrainingEngine.cycleSubChartIndicator(configuredSlotIndex: Int)`
  - `ChartGestureArbiter.onChartTap: ((CGPoint) -> Void)?`

- [ ] **Step 1: Write failing tests**
  - Update `FusedTopBarUIKitTests.nonDrawingBodyTapFiresActivatePanel` (or add sibling test preserving `ChartContainerView` direct `onActivatePanel` compatibility while verifying `TrainingView` / cycle setup does not change `activePanel`). Wait: check `FusedTopBarUIKitTests.swift:120` — `makeFusedSetup` passes `onActivatePanel` directly into `ChartContainerView`; keeping `onActivatePanel` working if explicitly injected by a direct consumer preserves source/unit-test compatibility, while `TrainingView` omits `onActivatePanel` so production taps do NOT change `activePanel`! And in `B26ChartInteractionUIKitTests.swift` (UIKit-gated `#if canImport(UIKit)`):
    - `tapMainChartAndSubChartsSyncBothPanelsWithoutChangingActivePanel` (2 coordinators sharing one `TrainingEngine` with `paneMode == .dual`; tap upper main -> both upper & lower renderState cycle synchronously and `engine.activePanel` stays `.upper`; tap lower sub-chart -> both panels' slot cycles synchronously and `engine.activePanel` stays unchanged).
    - `drawingModeAndCrosshairModeAndTopBarSuppressTapCycling` (drawing tap places anchor without cycling; crosshair tap exits crosshair without cycling; fused top bar tap toggles pane without cycling).
    - `crosshairLongPressAndDragEntersAndTracksSubChartReadings` (long-press inside sub-chart activates crosshair, drag into second sub-chart updates `CrosshairLayout.resolve` hoverZone & reading without dropping).
    - `singlePaneShowsFourSubChartsAndDualPaneCapsAtTwo` (with 4 configured slots, `.single(.upper)` renders 4 sub-charts and `.dual` renders first 2).
    - `mutatingEngineChartIndicatorConfigDidSetConvergesCycleState` (cycles to `.single(.ema)` / slot index `1`, mutates `engine.chartIndicatorConfig` to disable `.ema` and shorten slot list, asserts `engine.indicatorCycleState` immediately converges cleanly).
- [ ] **Step 2: Run host tests / check compilation**
  - Run: `swift test --package-path ios/Contracts`
- [ ] **Step 3: Implement engine cycle actions, arbiter `onChartTap`, container subscription & `TrainingView` wiring**
  - `TrainingEngine.swift`: add `public func cycleMainIndicator()` and `public func cycleSubChartIndicator(configuredSlotIndex: Int)` calling `indicatorCycleState.cycleMain(using:)` / `indicatorCycleState.cycleSubChart(slotIndex:using:)`.
  - `ChartGestureArbiter.swift`: add `public var onChartTap: ((CGPoint) -> Void)?` and invoke `onChartTap?(point)` in `.noop` after `onHandleLegendTap?(point)` returns false (before `onNonDrawingTap?()`).
  - `ChartContainerView.swift`:
    - Read `_ = engine.indicatorCycleState` in `rebuildRenderState(bounds:)` BEFORE the `bounds > 0` guard.
    - Wire `arbiter.onChartTap` to resolve `ChartTapZoneResolver.resolve(at: point, frames: view.renderState.frames, subCharts: view.renderState.subCharts)` and call `engine.cycleMainIndicator()` / `engine.cycleSubChartIndicator(configuredSlotIndex:)`.
  - `TrainingView.swift`: omit `onActivatePanel` on `ChartContainerView(...)` so tapping any chart body never modifies `engine.activePanel`.
- [ ] **Step 4: Run host tests**
  - Run: `swift test --package-path ios/Contracts`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/B26ChartInteractionUIKitTests.swift`
  - `git commit -m "feat(b2.6): wire synchronized multi-panel tap cycling and sub-chart crosshair gestures"`

---

### Task 7: Indicator Management & Quick Sheet UI Upgrades (Main Drag Reorder + 4 Multi-Select Sub-Chart Slots)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsOverviewView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`

**Interfaces:**
- Consumes: `MainChartIndicatorConfig.mainOrder`, `moveMainIndicators`, `ChartIndicatorConfig.subChartSlots`, `SubChartSlotConfig.toggle` & `move`, `ChartIndicatorConfig.layoutRatioSummary()`.

- [ ] **Step 1: Inspect existing UI tests & add/update source guard entries**
  - Add `"Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift"` to `SettingsChartIndicatorsSourceGuardTests.indicatorUIFilePaths` and add pure helper tests if needed for UI state logic (e.g., slot badge formatting, slot 3/4 notice constant).
- [ ] **Step 2: Implement UI updates while strictly obeying `< 500` lines and Swift 6.1.2 `Binding` guard**
  - `SettingsChartIndicatorsView.swift`:
    - Render main 13 indicators in `draftConfig.main.mainOrder` inside a `List` section with `.onMove` + `.deleteDisabled(true)` + `.environment(\.editMode, .constant(.active))` (or clean drag handles on wide/narrow sidebar) calling `applyDraftChange { $0.main.moveMainIndicators(fromOffsets: source, toOffset: destination) }`.
    - Update `rowStatus(for:)` for `.subChart(let subType)` to compute slot badges across all 4 slots `0..<4` (e.g., `"1·3"`).
  - `ChartIndicatorsSubSlotSection.swift` (extracted helper view used by `ChartIndicatorsOverviewView.swift` so both files stay well under 300 lines):
    - 4 slot tabs: `副图 1`, `副图 2`, `副图 3`, `副图 4`.
    - Notice banner: `"第 3、4 副图仅在竖屏单屏及大屏下显示"`.
    - Selected slot's enabled indicators reorderable list (`List` + `.onMove` + `.deleteDisabled(true)` + `.environment(\.editMode, .constant(.active))`), labeling first indicator `"默认"`, plus `"清空本槽"` button.
    - Category filter tabs + multi-select chips for all 22 sub-chart indicators (toggling membership in `subChartSlots[selectedSlotIndex]`).
  - `ChartIndicatorsOverviewView.swift`: wire `ChartIndicatorsSubSlotSection`, clean up obsolete 2-slot `OverviewSubSlot` / `subChartChipsCard` inline code.
  - `SettingsChartIndicatorsDetailView.swift`: replace 2-button slot toggle row with 2×2 grid for slots `1...4` (`副图 1`..`副图 4`, multi-select membership toggle) + `"第 3、4 副图仅在竖屏单屏及大屏下显示"` caption + `config.layoutRatioSummary()`.
- [ ] **Step 3: Run `SettingsChartIndicatorsSourceGuardTests` & full host `swift test`**
  - Run: `swift test --package-path ios/Contracts`
  - Expected: PASS (all `< 500` lines and `Binding(get:set:)` safety checks green!).
- [ ] **Step 4: Commit**
  - `git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsOverviewView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`
  - `git commit -m "feat(b2.6): add main drag-reorder and 4 multi-select reorderable sub-chart slots in UI"`

---

### Task 8: Full Verification, Catalyst Gate Sync, Engineering Quality Audit & Pre-PR Review

- [ ] **Step 1: Run Mac Catalyst test build & execution**
  - Run inside `ios/Contracts`:
    ```bash
    rm -rf /tmp/derived /tmp/catalyst.xcresult /tmp/catalyst-build.log
    set -o pipefail
    xcodebuild test \
      -scheme KlineTrainerContracts-Package \
      -destination 'platform=macOS,variant=Mac Catalyst' \
      -only-testing:KlineTrainerContractsTests \
      -derivedDataPath /tmp/derived \
      -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log
    ```
- [ ] **Step 2: Sync Catalyst gate baselines & fixtures if test counts/UIKit tests changed**
  - Update only data baselines/fixtures (`.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`) if test counts exceed ±30 or UIKit-gated test names changed. Do NOT edit gate scripts unless independently broken.
  - Run `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` → `GATE PASS`.
- [ ] **Step 3: Run `swift test --package-path ios/Contracts` & iOS app `build-for-running`**
  - Verify `swift test --package-path ios/Contracts` passes 100%.
  - Verify iOS app `build-for-running` succeeds (`** BUILD SUCCEEDED **`).
- [ ] **Step 4: Run Engineering Quality incremental audit**
  - Check complexity/size/duplication/lint on changed files against `origin/main` via `./scripts/quality-check.sh --incremental --swift --base origin/main --head HEAD --enforce-mode observe`.
- [ ] **Step 5: Run L2 Independent Pre-PR Review via `omp`**
  - Address any blocking findings, re-verify after final edits, record `FINAL_SHA`, push branch, open PR with review summary, verify all GitHub CI checks pass, and deliver the Chinese non-programmer device acceptance checklist.
