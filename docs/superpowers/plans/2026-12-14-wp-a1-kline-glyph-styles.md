# WP-A1 Implementation Plan: K 线 12 种多形态渲染引擎 + Heikin-Ashi 视觉/撮合隔离 + 全局形态设置与实时预览

> **For agentic workers:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L2 — Deep`), `engineering-quality`, and `test-driven-development`.

**Goal:** Implement 12 K-line candle glyph styles (`CandleGlyphStyle`), pure geometric layout (`CandleGlyphLayout`), Heikin-Ashi visual transformation (`HeikinAshiTransform`) strictly isolated from trading execution/crosshair/indicators/drawing anchors, `UIChartPalette`-derived rendering (`CandleGlyphUIKitRenderer` / `KLineView+Candles.swift`), `AppSettings` + `SettingsDAOImpl` persistence, and `SettingsChartStyleView` with real-time preview.

**Baseline & Branch:** `origin/main @ e82d4823` → `feat/wp-a1-kline-glyph-styles`

---

## Global Constraints & Explicit Non-Goals

- **Strictly IN Scope:** 12 glyph styles (6 classic + 6 minimal geometric), neutral copy, `AppSettings.candleGlyphStyle` persistence, `SettingsRoute.chartStyle` & `SettingsChartStyleView`, live chart & drawing loupe rendering wiring, standalone tests, Catalyst baseline sync.
- **Explicit Non-Goals (DO NOT TOUCH):**
  - No 3 stealth skins or subchart/trade-bar reskinning (`WP-A2`).
  - No copy sanitization modes or in-session quick appearance sheet (`WP-A3`).
  - No boss key, `H` shortcut, or top-bar double-tap.
  - DO NOT modify `backend/**`, `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` (`CONTRACT_VERSION`), `docs/governance/m01-schema-versioning-contract.md`, `ModelsTests.swift`, or `RenderStateBuilderTests.swift`.
  - Platform hardline: `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (no unguarded iOS 18+ APIs), **0 compiler warnings** in `ios/Contracts/Sources/`.
  - Neutral restrained UI copy (`"K 线形态"`, `"经典 K 线"`, `"极简几何形态"` — zero `"摸鱼"`, `"防偷窥"`, `"老板键"`, or `"stealth"`).

---

## Verified Key Decisions

1. **Default Style = `.allSolid` (`全实心`):**
   - Verified in `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift:22-30`: current production fills both up and down bodies solid (`ctx.fill(shape.bodyRect)`).
   - Setting `CandleGlyphStyle.default = .allSolid` guarantees zero visual mutation for existing users on upgrade while offering `.hollowUpSolidDown` (`阳空阴实`) as a classic option.
2. **`AppSettings` Location:**
   - `AppSettings` resides in `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift` (already split from `Models.swift`). Adding `candleGlyphStyle` at the end of `AppSettings` avoids touching `Models.swift` or `CONTRACT_VERSION`.
3. **Palette Decoupling for `WP-A2`:**
   - All 12 glyph styles derive strokes, fills, cylinder highlights, and alpha constants strictly from `UIChartPalette` / `AppPalette` — zero `UIColor.red`, `UIColor.green`, or hardcoded RGB literals in `CandleGlyphUIKitRenderer` / `KLineView+Candles.swift`.
4. **Heikin-Ashi Isolation & Recursion Invariance Contract:**
   - `HeikinAshiTransform.visibleSlice(from: revealed, visibleRange: visibleRange, lastCandleOverride: synthesizedPartial)` **MUST** evaluate the HA recursion from series start (`revealed.startIndex` through `visibleRange.upperBound - 1`, applying `lastCandleOverride` at `revealed.endIndex - 1` when applicable) and then slice `visibleRange` — NEVER compute HA locally over the visible window alone. Invariant: `visibleSlice` equals the corresponding slice of `HeikinAshiTransform.candles(from: fullRevealedSeries)` for any `visibleRange` (scroll-invariant).
   - `HeikinAshiTransform` feeds `KLineRenderState.visualCandles` and `PriceRange` calculation for main chart + `DrawingLoupeState.visualCandles` ONLY.
   - `KLineRenderState.visibleCandles`, `TrainingEngine.currentPrice`, `buy()`/`sell()`, `CrosshairSidebarContent`, indicator calculation (`PanelIndicatorCache`), and `DrawingDragSnap` anchors strictly consume raw OHLC. Consequently, in `.heikinAshi` mode, indicators and drawing anchors remain anchored to raw OHLC (noted clearly in `SettingsChartStyleContent`).
5. **SwiftLint Compliance (`.swiftlint.yml`):**
   - Keep cyclomatic complexity <= 10, function body <= 60 lines, file length <= 500 lines, line length <= 140 chars, parameter count <= 6, zero force unwrapping (`!`).

---

## File Map & Contracts

### New Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Models/CandleGlyphStyle.swift`
   - `public enum CandleGlyphGroup: String, CaseIterable, Equatable, Hashable, Sendable` (`.classic`, `.minimalGeometric`)
   - `public enum CandleGlyphStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable` (12 cases: `.allSolid`, `.hollowUpSolidDown`, `.allHollow`, `.bodyOnlyNoWick`, `.ohlcBar`, `.heikinAshi`, `.tightWaterfallBlocks`, `.roundedCapsule`, `.dumbbell`, `.ellipseBubble`, `.soft3DCylinder`, `.stepRibbonBlocks`)
   - `public static let `default`: CandleGlyphStyle = .allSolid`
   - `decodeTolerant(from: String?) -> CandleGlyphStyle`
2. `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphRenderer.swift`
   - `public enum HeikinAshiTransform` (`candles(from:)`, `visibleSlice(from:visibleRange:lastCandleOverride:)`)
   - Pure geometry primitives (`CandleLineSegment`, `ClassicCandleGlyph`, `OHLCBarGlyph`, `WaterfallBlockGlyph`, `CapsuleGlyph`, `DumbbellGlyph`, `EllipseBubbleGlyph`, `CylinderGlyph`, `StepRibbonLayout`)
   - `public enum CandleGlyphLayout` (pure functions for all 12 styles + extreme boundary guards: empty, single, one-price flat, `< 2pt` width, `volume == 0`, `NaN/Inf`)
3. `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphUIKitRenderer.swift` (`#if canImport(UIKit)`)
   - UIKit `CGContext` drawing functions for all 12 styles consuming `UIChartPalette` exclusively; caches per-direction `CGGradient` once per `draw` call outside candle loop for `.soft3DCylinder`.
4. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift`
   - `SettingsChartStyleContent` (neutral copy + deterministic 28-bar `previewSampleCandles` + Heikin-Ashi isolation note)
   - `OptimisticCandleGlyphStyleState` (instant UI feedback + failure rollback)
   - `SettingsChartStyleEntryRow` & `SettingsChartStyleView` (live visual preview + grouped 6+6 selection + `SettingsStore.update`)

### Modified Production Files
- `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`: append `public var candleGlyphStyle: CandleGlyphStyle` and `candleGlyphStyle: CandleGlyphStyle = .default` parameter at end of `AppSettings.init(...)`
- `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`: `keyCandleGlyphStyle = "candle_glyph_style"` load (tolerant fallback to `.default`), save (`saveDefaultableJSONSetting`), and explicit `DELETE FROM settings WHERE key = ?` in `repairAllToDefaults`
- `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`: preserve all fields (including `periodPaneConfig` and `candleGlyphStyle`) in `InMemorySettingsDAO.resetCapital()`
- `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift`: A1-owned additive symbols only — `AppColorRGBA.blended(with:fraction:)`, `AppPalette` computed helpers (`candleUpCylinderHighlight`, `candleDownCylinderHighlight`, `candleStepLine`), and `UIChartPalette` glyph properties (`candleUpStroke`, `candleUpFill`, `candleDownStroke`, `candleDownFill`, `candleUpCylinderHighlight`, `candleDownCylinderHighlight`, `candleStepLine`, plus `candleCapsuleOuterAlpha`, `candleDumbbellSpineAlpha`, `candleEllipseFillAlpha`, `candleStepUpBlockAlpha`, `candleStepDownBlockAlpha`) for `WP-A2` skin override readiness
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift`: preserve `KLineView.swift:226` 3-arg call site (`drawCandles(ctx:mapper:candles:)`); instance `drawCandles` reads `self.renderState.candleGlyphStyle` and `self.renderState.visualCandles ?? candles` (precedent: `KLineView+Crosshair.swift`), forwarding to static `drawCandles(ctx:mapper:candles:palette:style:visualCandles:)` and `CandleGlyphUIKitRenderer`
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`: add `candleGlyphStyle: CandleGlyphStyle = .default` and `visualCandles: ArraySlice<KLineCandle>? = nil`
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`: add `public var candleGlyphStyle: CandleGlyphStyle = .default`
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`: seed `engine.candleGlyphStyle` inside `seedChartIndicatorConfig(on:)` (shared by new/resume/replay/review; update doc comment to note shared chart appearance seeding)
- `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` & `RenderStateBuilder+Indicators.swift`: compute HA `visualCandles` via `HeikinAshiTransform.visibleSlice` when `.heikinAshi`, use `visualCandles ?? slice` for `PriceRange`, keep `visibleCandles` raw OHLC
- `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`: track `engine.candleGlyphStyle` in `ViewportFreshnessKey` & `rebuildRenderState`, forward to loupe
- `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift` & `Render/DrawingLoupeView.swift`: add `candleGlyphStyle` & `visualCandles` to `DrawingLoupeState` and render via `KLineView.drawCandles`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`: observe `settings.settings.candleGlyphStyle` and sync `engine.candleGlyphStyle`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`: add `case chartStyle`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`: mount `SettingsChartStyleEntryRow` under `appearanceSection` and `SettingsChartStyleView` in `destinationView`

### New Standalone Test Files
1. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CandleGlyphStyleTests.swift`
2. `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartStyleViewTests.swift`
3. `ios/Contracts/Tests/KlineTrainerPersistenceTests/CandleGlyphStylePersistenceTests.swift`

---

## Verification Plan
1. `swift test --package-path ios/Contracts` (host pure Swift + persistence tests)
2. Regenerate `.github/scripts/catalyst-uikit-baseline.txt` (`uikit-expected-tests.py`) and sync `.github/scripts/catalyst-total-baseline.txt`
3. Mac Catalyst test run (`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests ...`)
4. `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (`GATE PASS`, 0 warnings in `ios/Contracts/Sources/`)
5. iOS Simulator (`generic/platform=iOS Simulator`, concrete iPhone Simulator, concrete iPad Simulator) `xcodebuild build`
6. Incremental Swift quality check (`./scripts/quality-check.sh --incremental --swift ...`)
7. Independent L2 Pre-PR Review (`review-routing`)

---

## L2 Plan Review Ledger
- **Review:** Plan (`docs/superpowers/plans/2026-12-14-wp-a1-kline-glyph-styles.md`)
- **Tier:** L2 — Deep
- **Reviewer requested:** `omp_review / opencode-go / glm-5.3 / high`
- **Runtime observed:** `opencode-go / glm-5.3`, stopReason=`stop`, exit=0
- **Rounds:** 2 / 3 / 6
  - **R1:** `CHANGES_REQUIRED` (Major 1: `KLineView.swift:226` dispatch-site; Major 2: `HeikinAshiTransform.visibleSlice` recursion window semantics; Minor 3–6, Suggestion 7).
  - **R2:** `PASS` (All Major/Minor resolutions verified against source; adopted non-blocking suggestion to keep static `drawCandles(ctx:mapper:candles:palette:style:)` at 5 parameters by resolving `visualCandles ?? candles` at call sites).
