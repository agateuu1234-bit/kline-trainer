# WP-A7 Implementation Plan (v3): 当日分时图与五日分时 (`P1-1a`)

> **For agentic workers:** Execute this plan slice-by-slice with TDD, keeping `Models.Period`, `CONTRACT_VERSION`, `AppDB`, and `backend/` completely untouched.

**Goal:** Implement A-share intraday (当日分时 `.oneDay`) and 5-day intraday (五日分时 `.fiveDay`) charts reusing the existing `v3` `1m` atomic axis (with graceful `v2` `3m` support), including same-basis VWAP yellow average line, `previousClose` 0% centered baseline, minute volume bars, trade markers, crosshair & bidirectional cross-pane `CrosshairSyncBridge` support, 4-skin zero-red/green stealth compatibility, two-tier copy sanitization, and UI switches across iPhone portrait, iPhone landscape, and iPad single/dual/multi-grid modes.

**Architecture:** Model intraday view as an orthogonal session-transient per-panel mode (`IntradayChartMode`: `.off`, `.oneDay`, `.fiveDay`) on `TrainingEngine` rather than mutating `Models.Period`. Pure platform-independent geometry, VWAP, slot mapping, and zero-future-leakage slicing live in `IntradayRenderBuilder` + `IntradayRenderState`, rendered via `KLineView+Intraday` (`#if canImport(UIKit)`).

**Tech Stack:** Swift 6 / SwiftUI / UIKit (`ios/Contracts`), `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, zero `ios/Contracts/Sources/` compiler warnings.

---

## Global Constraints & Red Lines

1. **Zero Schema / Contract Churn**: Do NOT modify `backend/**`, `CONTRACT_VERSION` (`"1.24"`), `Models.Period` (9 cases), `AppDB` migrations, `docs/governance/m01-schema-versioning-contract.md`, or version assertions in `ModelsTests.swift` / `RenderStateBuilderTests.swift`.
2. **Non-Goals**: No VPVR volume-by-price histogram (`WP-A8`); no custom order presets or TP/SL (`WP-A9`/`WP-A10`).
3. **Zero Future Leakage**: Strictly never read `atomicCandles` past `min(tick, atomicCandles.count - 1)` or any candle with `endGlobalIndex > tick`. Never derive `previousClose` from a daily bar overlapping or after the first displayed intraday day. Never render trade markers with `globalTick > tick`.
4. **Platform Target**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6`; no unguarded iOS 18+ APIs; `0` compiler warnings in `ios/Contracts/Sources/`.
5. **Stealth Skin & Copy Sanitization**: `.biReport`, `.grafana`, and `.inkPaper` MUST have zero red/green color leakage across all intraday tokens (`.inkPaper` uses dashed VWAP for monochrome distinction); `DisplayTextSanitizer` translates intraday UI terms in `.neutralTerms` mode.

---

## File Inventory & Slice Breakdown

### Slice 1 — Models, Skin Tokens & Display Text Sanitizer
- **Create** `ios/Contracts/Sources/KlineTrainerContracts/Models/IntradayChartMode.swift`
  - `public enum IntradayChartMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable { case off, oneDay, fiveDay }`
  - Properties: `isActive: Bool`, `dayCount: Int` (`0`, `1`, `5`), `shortLabel: String` (`""`, `"分时"`, `"五日"`), `fullLabel: String` (`"K线"`, `"当日分时"`, `"五日分时"`), `nextCycleMode: IntradayChartMode` (`.off -> .oneDay -> .fiveDay -> .off`).
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme+ChartSkins.swift` & `Theme.swift`
  - Add `public struct IntradaySkinTokens: Equatable, Sendable`:
    - `priceLine`, `priceAreaTop`, `priceAreaBottom`, `averageLine`, `averageLineDashed`, `referenceBaseline`, `dayDivider`, `volumeUp`, `volumeDown`, `volumeFlat`.
  - Add `intraday: IntradaySkinTokens` to `ChartSkinTokens` (`.normalDark`, `.normalLight`), `AppPalette` (`.biReport`, `.grafana`, `.inkPaper`), and bridge all intraday tokens onto `UIChartPalette` in `Theme.swift`.
  - Color discipline:
    - `.normalDark`: white price line, blue-white subtle gradient fill, yellow VWAP, dashed gray 0% baseline, red/green/gray volume.
    - `.normalLight`: deep blue price line, soft blue gradient fill, amber VWAP, dashed gray 0% baseline, light-mode red/green/gray volume.
    - `.biReport` / `.grafana`: blue/cyan/indigo/slate stealth colors (zero red/green).
    - `.inkPaper`: monochrome grayscale (`averageLineDashed = true`, zero red/green).
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift`
  - Add `intradayShortLabel(for:)`: `.oneDay` → `"日内"` (normal `"分时"`), `.fiveDay` → `"五日"` (both).
  - Add `intradayFullLabel(for:)`: `.oneDay` → `"当日序列"` (normal `"当日分时"`), `.fiveDay` → `"五日序列"` (normal `"五日分时"`).
  - Add `intradaySectionTitle` (`"日内视图"` vs `"分时视图"`), `intradayKLineOptionTitle` (`"周期序列"` vs `"K线"`), `intradayPriceLabel` (`"当前"` vs `"现价"`), `intradayVwapLabel` (`"均值"` vs `"均价"`), `intradayDrawingDisabledToast`.

### Slice 2 — Pure Intraday Render State & Builder
- **Create** `ios/Contracts/Sources/KlineTrainerContracts/Render/IntradayRenderState.swift`
  - Pure `Equatable, Sendable` types (`Foundation` + `CoreGraphics` only, zero UIKit):
    - `IntradayPoint`: `slotIndex`, `dayIndex`, `x`, `priceY`, `vwapY`, `close`, `vwap`, `volume`, `amount`, `datetime`, `globalTick`, `volumeDirection` (`+1` / `-1` / `0`).
    - `IntradayDaySlice`: `dayIndex`, `dateLabel` (`"MM-dd"`), `startSlot`, `slotCount`, `dividerX: CGFloat?`, `centerX: CGFloat`.
    - `IntradayPriceAxisTick`: `y: CGFloat`, `priceText: String`, `percentText: String`, `direction: Int` (`+1`/`0`/`-1`).
    - `IntradayTimeAxisTick`: `x: CGFloat`, `text: String`, `alignment: Int` (`-1` left, `0` center, `+1` right).
    - `IntradayVolumeBar`: `x: CGFloat`, `width: CGFloat`, `topY: CGFloat`, `bottomY: CGFloat`, `direction: Int`.
    - `IntradayMarkerPoint`: `x: CGFloat`, `y: CGFloat`, `direction: TradeDirection`, `globalTick: Int`.
    - `IntradayCrosshairResolved`: `snappedPointIndex: Int`, `point: IntradayPoint`, `horizontalY: CGFloat`, `verticalX: CGFloat`, `priceLabelText: String`, `percentLabelText: String`, `timeLabelText: String`.
    - `IntradayRenderState`: `mode`, `atomicPeriod`, `previousClose`, `priceRange`, `maxVolume`, `totalSlots`, `slotsPerDay`, `topBarRect`, `toggleIconRect`, `readoutRect`, `mainPlotFrame`, `volumePlotFrame`, `timeAxisRect`, `baselineY`, `points`, `days`, `priceAxisTicks`, `timeAxisTicks`, `volumeBars`, `markers`, `crosshair`, `syncedCrosshairX: CGFloat?`, `syncedTimeLabel: String?`, `syncedPointIndex: Int?`, `syncedHighlightBandRect: CGRect?`.
- **Create** `ios/Contracts/Sources/KlineTrainerContracts/Render/IntradayRenderBuilder.swift`
  - `build(mode:allCandles:tick:bounds:markers:topBarStyle:compactMainLegend:crosshairInput:)` -> `IntradayRenderState?`
  - **Slicing**: Resolve `(atomicPeriod, atomicCandles)` via `TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)`. Clamp `clampedTick = min(tick, atomicCandles.count - 1)` and filter/stop at `endGlobalIndex <= tick`.
  - **Backwards Day Grouping**: Walk backwards from `clampedTick` using `TrainingSetPeriodSemantics.shanghaiCalendar` collecting up to `mode.dayCount` (`1` or `5`) distinct `(year, month, day)` groups; reverse into chronological order.
  - **`previousClose` Derivation (strictly `<= tick`)**:
    1. `firstDisplayedAtomicIndex > 0` → `atomicCandles[firstDisplayedAtomicIndex - 1].close`
    2. Else latest candle in `allCandles[.daily]` with `endGlobalIndex < firstDisplayedAtomicIndex` and strictly earlier Shanghai calendar day than first displayed day
    3. Fallback → earliest displayed atomic candle's `.open`
    - Guard finite and `> 0`.
  - **Same-Basis VWAP**:
    - Cumulative from start of the displayed window (1 day for `.oneDay`; continuous 5-day cumulative for `.fiveDay`).
    - For each candle `c`: if `amount` is finite `> 0`, `volume > 0`, and `amount / Double(volume)` lies inside `[c.low * (1 - 1e-6), c.high * (1 + 1e-6)]`, use `barTurnover = amount`; else use `barTurnover = c.close * Double(c.volume)`.
    - `cumTurnover += barTurnover`, `cumVolume += Double(c.volume)`; if `cumVolume > 0`, `vwap = cumTurnover / cumVolume`, else carry forward prior `vwap` (or `c.close` on first bar).
  - **Fixed A-Share Session Slot Mapping**:
    - `slotsPerDay = (atomicPeriod == .m1) ? 240 : 80`.
    - Morning (`<= 11:30`): `clamp(totalMin - (9*60+31), 0, 119)`; Afternoon (`> 11:30`): `120 + clamp(totalMin - (13*60+1), 0, 119)`; for `.m3`, `clamp(minSlot / 3, 0, 79)`.
    - `totalSlots = days.count * slotsPerDay`; `x = mainPlotFrame.minX + (CGFloat(globalSlot) + 0.5) / CGFloat(totalSlots) * mainPlotFrame.width`.
    - Deduplicate colliding slots by keeping the latest chronological bar.
  - **Symmetric Price & % Y-Axis (Explicit Financial Math)**:
    - `maxDev = max(|close - prevClose|, |vwap - prevClose|)` across displayed points; `halfSpan = max(maxDev * 1.05, max(prevClose * 0.01, 0.01))`.
    - `[prevClose - halfSpan, prevClose + halfSpan]` puts `prevClose` (0.00%) strictly at `mainPlotFrame.midY`.
    - Normalized tick fractions: `[1.0, 0.5, 0.0, -0.5, -1.0]` (or `[1.0, 0.0, -1.0]` when `mainPlotFrame.height < 110`).
    - For each fraction `f`: `tickPrice = prevClose + f * halfSpan`; `tickPercent = (f * halfSpan / prevClose) * 100.0` (e.g. `prevClose = 10`, `halfSpan = 0.2` → top tick price `"10.20"`, percent `"+2.00%"`; bottom tick price `"9.80"`, percent `"-2.00%"`; middle `"0.00%"`).
  - **Time Axis & Day Dividers**:
    - `.oneDay`: 3 fixed ticks regardless of close-labelled `09:31` first bar — `"09:30"` (`x = mainPlotFrame.minX`, left-aligned), `"11:30/13:00"` (`x = mainPlotFrame.midX`, center-aligned, plus subtle vertical midday divider at `midX`), `"15:00"` (`x = mainPlotFrame.maxX`, right-aligned).
    - `.fiveDay`: 1 centered `"MM-dd"` tick per displayed day (`centerX = mainPlotFrame.minX + (CGFloat(d) + 0.5) / CGFloat(days.count) * mainPlotFrame.width`), plus `dividerX = mainPlotFrame.minX + CGFloat(d) / CGFloat(days.count) * mainPlotFrame.width` for `d in 1..<days.count`.
  - **Volume Bars & Normalization**:
    - `volumeDirection` per point: compare `point.close` against `priorClose` (`previousClose` for index 0; `points[i - 1].close` for `i > 0`): `> priorClose` → `+1`, `< priorClose` → `-1`, `==` → `0`.
    - `maxVolume = max(1, points.map(\.volume).max() ?? 1)`; `volumeCeiling = Double(maxVolume) * 1.02` (2% top headroom). Bar `topY = volumePlotFrame.maxY - CGFloat(Double(pt.volume) / volumeCeiling) * volumePlotFrame.height`, `bottomY = volumePlotFrame.maxY`, bar width `max(1.0, (mainPlotFrame.width / CGFloat(totalSlots)) * 0.72)`.
  - **Trade Markers (Strict `<= tick` Guard)**:
    - Filter `markers` strictly to `m.globalTick <= tick`.
    - Map each matching marker to the displayed `IntradayPoint` with `pt.globalTick == m.globalTick` (or nearest prior displayed point on the same Shanghai calendar day if `m.globalTick` falls between slots); skip markers outside the displayed 1d/5d window.
    - Anchor X at matched `pt.x` and Y via `priceToY(m.price)` clamped inside `[mainPlotFrame.minY + 4, mainPlotFrame.maxY - 4]`.
  - **Layout Geometry**:
    - When `topBarStyle == .fusedLeadingPeriodTrailingToggle`: compute `topBarRect` and `toggleIconRect` directly via `IndicatorLegendLayout.resolveFusedMainBand(items: [], mainFrame: bounds, compactMainLegend: compactMainLegend)` (never duplicate fused height or reserve constants; respects `fusedSingleRowHeight(for:)`, `38`/`32` trailing reserves, and width/height guards), followed by a `16pt` readout strip.
    - When `.legendOnly` or `.legacyTrailingPeriod`: `topBarRect = .zero`, `toggleIconRect = .zero`, `16pt` readout strip at top.
    - Remaining vertical area splits ~72% `mainPlotFrame` / ~28% `volumePlotFrame` + `16pt` bottom `timeAxisRect`.
  - **Crosshair & Bidirectional Crosshair Sync**:
    - Interactive hit testing (`containsInteractivePoint(_:in:)`): accepts points inside `mainPlotFrame` or `volumePlotFrame`.
    - `resolveCrosshair(at:in:)`: snaps by X strictly within `0..<points.count` (never snaps into unrevealed future empty slots).
    - `resolveSyncedCrosshair(syncedState:allCandles:tick:in:)` consumes `CrosshairSyncState` (`sourcePeriod`, `sourceCandle`, `sourceIndex`) and reuses `CrosshairTimeAlignment.align(sourcePeriod: state.sourcePeriod, sourceCandle: state.sourceCandle, sourceIndex: state.sourceIndex, targetPeriod: atomicPeriod, revealedTargetCandles: atomicCandles[0...clampedTick])`:
      - Preserves exact `.daily` / `.weekly` / `.monthly` / intraday `CrosshairTimeAlignment` semantics!
      - Checks if `aligned.snappedIndex` maps to a point in `points` (via `globalTick == atomicCandles[aligned.snappedIndex].globalIndex`); if yes, computes `syncedCrosshairX = pt.x`, `syncedTimeLabel`, `syncedPointIndex`, and optional `syncedHighlightBandRect` if `aligned.highlightIndexRange` intersects `points`. If outside the displayed 1d/5d window, returns `(nil, nil, nil, nil)`.

### Slice 3 — Engine, RenderState & UIKit Integration
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` & `TrainingEngine+MultiGrid.swift`
  - Add `public private(set) var panelIntradayModes: [PanelId: IntradayChartMode] = [:]` (transient, non-persisted).
  - Add `intradayMode(of:)`, `setIntradayMode(_:for:)`, `cycleIntradayMode(for:)`, `effectiveStepPeriod(for:)`, and private `clearIntradayModeIfPeriodChanged(for:oldPeriod:newPeriod:)`.
  - **Exhaustive Period-Change Invalidation**: Hook intraday mode clearing into **every** period-mutation path: `setPanelPeriod(_:panel:)`, `commitPeriodPairChange`, `applyReconciledPeriodPaneState`, `switchPeriodCombo`, `applyRestoredSlotPeriods`, `applySlotPeriodAssignments`, `switchMultiGridWindowCombo`, and `selectSinglePanePeriod` (explicit K-line choice also exits intraday on `visiblePanel`). Preserve `panelIntradayModes` across `togglePaneMode` / `enterMultiGridTemporaryZoom` / `restoreFromMultiGridTemporaryZoom` when a panel keeps its period.
  - End active drawing session cleanly if an active drawing panel enters intraday mode (`drawingSession.drawingModeActive` → `endDrawingSessionIfActive()`).
  - Use `effectiveStepPeriod(for:)` (`atomicPeriod` when intraday active, else `period(of:)`) in `advanceAndAccount(panel:)`, `stepReviewForward()`, `stepReviewForward(panel:)`, `buy(panel:shares:)`, and `sell(panel:shares:)`.
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift` & `RenderStateBuilder.swift`
  - Add `syncedState: CrosshairSyncState? = nil` to `CrosshairRenderInput`.
  - Add `public let intradayState: IntradayRenderState? = nil` to `KLineRenderState`.
  - **Early Intraday Branch in `RenderStateBuilder.make`**: Check `options.panelStateOverride == nil && engine.intradayMode(of: panel).isActive` **BEFORE** the base-period `!candles.isEmpty` and `effectiveCurrentCandleIndex` guards! When active, build `IntradayRenderState` via `IntradayRenderBuilder.build(...)` (passing `allCandles`, `tick`, `bounds`, `markers`, `topBarStyle`, `compactMainLegend`, `crosshairInput`). Populate `KLineRenderState` with `intradayState: builtIntraday`, `chartSkin: engine.chartSkin`, and `indicatorLegend: IndicatorLegendData(mainItems: [], subChartRows: [], topBarRect: builtIntraday.topBarRect, toggleIconRect: builtIntraday.toggleIconRect)` so `ChartContainerView+Legend.handleLegendTap` works seamlessly!
- **Create** `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Intraday.swift` (`#if canImport(UIKit)`)
  - Render grid lines, 0% dashed baseline, midday/5-day dividers, price area gradient fill, price polyline, VWAP polyline (dashed on `.inkPaper`), minute volume bars, trade markers, left price / right % / bottom time labels, fused top bar & live intraday readout strip, and intraday crosshair card / synced crosshair line (with `DisplayTextSanitizer`).
- **Modify** `KLineView.swift`, `KLineView+IndicatorLegend.swift`, `ChartContainerView.swift`, `ChartContainerView+CrosshairSync.swift`, `ChartContainerView+MultiGridPerf.swift`
  - `KLineView.swift` `copySanitizationMode.didSet`: redraw when `renderState.crosshairPoint != nil || renderState.syncedCrosshair != nil || renderState.intradayState != nil` so toggling `.neutralTerms` on an intraday panel with no active crosshair immediately refreshes sanitized top-bar/readout text.
  - `KLineView.draw(_:)`: after opaque skin background fill, if `let intraday = renderState.intradayState`, call `drawIntradayChart(...)` and `return`.
  - `drawFusedPeriodPill`: display `DisplayTextSanitizer(skin: renderState.chartSkin, mode: copySanitizationMode).intradayShortLabel(for: intraday.mode)` when `renderState.intradayState != nil`, else `renderState.panel.period.shortLabel`.
  - **Observation & Renderability**:
    - Add `_ = engine.panelIntradayModes` to `registerObservationDependencies(engine:)`.
    - Add `intradayMode: engine.intradayMode(of: panel)` to `ViewportFreshnessKey` (and `RenderInputFingerprint`).
    - Update `needsViewportRebuild` (`guard !view.renderState.visibleCandles.isEmpty || view.renderState.intradayState != nil else { return true }`) and `shouldSkipRedundantRenderRebuild` (`return !view.renderState.visibleCandles.isEmpty || view.renderState.intradayState != nil || ...`).
    - In `publishDrawingSessionSources`: clear viewport mapper/preview source when `newState.intradayState != nil` (while still updating `lastBuiltViewportKey`).
  - **Interaction & Bidirectional Crosshair Sync**:
    - When `engine.intradayMode(of: panel).isActive`: ignore horizontal pan & pinch, fail-closed on drawing tap & node drag capture, and skip `cycleMainIndicator`/`cycleSubChartIndicator` (while preserving `handleLegendTap` for top-bar zoom/toggle and `onActivatePanel`).
    - Store `var syncedCrosshairState: CrosshairSyncState?` on `Coordinator` and pass it inside `CrosshairRenderInput`.
    - Update `enterCrosshair`, `moveCrosshair`, `clampStickyCrosshairIfNeeded`, `scheduleStickyCrosshairRepublishIfNeeded`, `publishSyncedCrosshair`, `applySyncedCrosshair`, and `reconcileCrosshairLifecycleInSync` (track `lastSyncedIntradayMode`) with explicit intraday branches publishing the revealed atomic candle + `atomicPeriod` + `pt.globalTick`, and receiving incoming `CrosshairSyncState` without K-line scrolling.

### Slice 4 — UI Controls & Keyboard Shortcut
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`
  - Add `var intradayMode: IntradayChartMode = .off`, `var onSelectIntradayMode: ((IntradayChartMode) -> Void)? = nil`, `var chartSkin: AppChartSkin = .default`, `var copySanitizationMode: CopySanitizationMode = .default`.
  - Render leading `分时` (`singlePaneIntradayOneDayChip`) and `五日` (`singlePaneIntradayFiveDayChip`) pills sanitized via `DisplayTextSanitizer`, suppress K-line pill `isSelected` highlight when `intradayMode.isActive`, and auto-scroll `ScrollViewReader` to the active intraday chip when `intradayMode` becomes active.
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
  - Add top `Section(sanitizer.intradaySectionTitle)` with segmented `Picker` (`K线` / `当日分时` / `五日分时`, sanitized) bound to `engine.intradayMode(of: targetPanel)`.
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift` & `ReviewControlBar.swift`
  - Add `var panelIntradayModes: [PanelId: IntradayChartMode] = [:]` (default empty) to both views, and store `private let copySanitizationMode: CopySanitizationMode` on `ReviewControlBar` (previously discarded after constructing `ReviewControlBarContent`).
  - Use a shared label helper (`panelDisplayLabel(for:fallbackPeriod:)`) backed by `DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)` so `.dual` segmented picker, `.single` pill, `.multiGrid` (`cellCount == 1`, `items.count == 2`, `Menu`), and accessibility labels all display sanitized `intradayShortLabel` (e.g. `"分时"` / `"日内"` / `"五日"`) whenever that panel's intraday mode is active.
- **Modify** `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutPolicy.swift`, `TrainingKeyboardShortcutBridge.swift`, & `TrainingView.swift`
  - Add `case toggleIntradayMode` for `"t"` (and `.shift` + `"t"`) in `TrainingKeyboardShortcutPolicy` AND register `UIKeyCommand(input: "t", ...)` + `.shift` in `TrainingKeyboardShortcutBridge.buildKeyCommands()`.
  - Wire `SinglePanePeriodBar` intraday callbacks, `panelIntradayModes` to `TradeActionBar`/`ReviewControlBar`, drawing-mode toast guard in `toggleDrawing()`, and `.toggleIntradayMode` handler in `TrainingView`.

### Slice 5 — Tests & Catalyst Baseline Sync
- **Create** `ios/Contracts/Tests/KlineTrainerContractsTests/Render/IntradayRenderBuilderTests.swift` (host SwiftPM tests):
  - Zero-future-leakage, empty-base-period early intraday (e.g. monthly not yet started while `1m` has data), 1-day & 5-day grouping across lunch break & gaps, `previousClose` derivation & symmetric Y-axis (exact numeric price & % tick values including compact 3-tick mode), VWAP exact vs fallback math, `1m` (240) & `3m` (80) slot mapping, fixed `09:30`/`11:30/13:00`/`15:00` and 5-day `MM-dd`/divider positions, volume bar direction & ceiling, trade markers (`<= tick` only, future `tick+1` hidden, out-of-window skipped, `TradeMarker.price` anchored), crosshair snap & bidirectional `CrosshairTimeAlignment` sync (intraday↔daily/weekly/monthly, out-of-window `nil`), stealth skin zero red/green leakage + `.inkPaper` dashed VWAP, `DisplayTextSanitizer` neutral terms, `TrainingEngine` atomic stepping, invalidation across all period-mutation paths (quick-sheet reorder/reset, dual swipe, single selection, pad-grid relayout, multi-grid window step, zoom/restore preservation), and `t` shortcut policy.
- **Create** `ios/Contracts/Tests/KlineTrainerContractsTests/Render/IntradayUIKitRenderTests.swift` (`#if canImport(UIKit)` Catalyst UIKit tests):
  - `KLineView` rasterization across `.oneDay`/`.fiveDay` × 4 skins & compact multi-grid bounds (including empty base period and toggling `.neutralTerms` copy sanitization at a fixed tick with no active crosshair); `ChartContainerView.Coordinator` no-op pan/pinch, fail-closed drawing tap, mode-only observation invalidation, fused top-bar toggle/zoom tap, intraday crosshair snap & bidirectional `CrosshairSyncBridge` sync with K-line panel; `SinglePanePeriodBar`, `TrainingPeriodQuickSheet`, `TradeActionBar`/`ReviewControlBar` (dual/single/multi-grid sanitized intraday labels), and `TrainingKeyboardShortcutHostController` `t` command dispatch tests.
- **Sync Catalyst Baselines**:
  - Run cold Mac Catalyst `xcodebuild test` and update `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-gate.test.sh`, and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`.

---

## Verification Commands

1. `swift test --package-path ios/Contracts --disable-sandbox`
2. Cold Mac Catalyst test & gate (from repository root, running `xcodebuild` in a subshell):
   ```bash
   (cd ios/Contracts && set -o pipefail && xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived-wp-a7 \
     -resultBundlePath /tmp/catalyst-wp-a7.xcresult 2>&1 | tee /tmp/catalyst-wp-a7.log)
   bash .github/scripts/catalyst-gate.sh /tmp/catalyst-wp-a7.log
   bash .github/scripts/catalyst-gate.test.sh
   ```
3. iOS Simulator build:
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived-wp-a7 CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build-wp-a7.log`
4. Engineering quality check:
   - `bash scripts/quality-check.sh --incremental --swift --shell --base origin/main --enforce-mode lint`
5. Diff hygiene check:
   - `git diff --stat origin/main` (verify 0 touches to `backend/**`, `CONTRACT_VERSION`, `Models.Period`, `ModelsTests.swift`, `RenderStateBuilderTests.swift`).
