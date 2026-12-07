# 轨道 B · B2.5 技术指标体系升级 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expand K-Line Trainer's pure-client OHLCV indicator system from 10 to 35 declarative indicators, add per-line visual styles with lossless B2 migration, separate a top legend safe band (`legendBand` + `plotFrame`) eliminating axis/candle overlap with multi-row wrapping & tap-to-expand overlay, and ship a WenHua/TongHuaShun split-pane parameter management UI with direct keypad numeric input.

**Architecture:** `IndicatorRegistry` serves as the single declarative source of truth for all 35 indicators (13 main + 22 sub-chart) consumed identically by strong-typed `ChartIndicatorConfig`, causal pure-Swift `IndicatorCalculator` extensions, `IndicatorLegendLayout`, and SwiftUI settings/quick-sheet views. `RenderStateBuilder.make` computes horizontal geometry and `focusIndex` first, resolves the legend safe band height (`mainSafeBandHeight` / `subLegendBandHeight`), and constructs `renderViewport` against `mainPlotFrame` so candles, main overlays, `AxisGridLayout.priceTicks`, `CrosshairLayout`, and `DrawingLoupeView` automatically avoid the legend region without circular dependencies.

**Tech Stack:** Swift 6.1.2, SwiftUI, UIKit / CoreGraphics (`#if canImport(UIKit)`), Swift Testing (`@Suite` / `@Test`), Host `swift test`, Mac Catalyst `xcodebuild test` + `.github/scripts/catalyst-gate.sh`, iOS Simulator `xcodebuild`, `./scripts/quality-check.sh`.

**Spec:** [2026-12-06-chart-indicators-v2-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道B/docs/superpowers/specs/2026-12-06-chart-indicators-v2-design.md)

## Global Constraints

1. **Zero backend / zero migration**: 100% client-side computation on in-memory `KLineCandle` + optional `PartialAggregateCandle` (`lastCandleOverride`). Zero backend edits, zero SQLite DB schema migration, no change to `CONTRACT_VERSION`.
2. **Scope boundary**: `Ichimoku` is deferred to a separate future PR. No custom script engine (PineScript/麦语言) and no missing-data indicators (筹码分布/Level-2/`OPI`/委比/大盘相对强弱).
3. **Code size & quality gates**: Every newly created `.swift` file must remain strictly `< 500` lines (target `<= 380`), and pre-existing `> 500`-line files (`RenderStateBuilder.swift`, `ChartContainerView.swift`) must keep edits minimal/surgical via small helper extensions (`file_length` is warning-only in `.swiftlint.yml:36-38` and excluded from blocking checks in `quality-check.sh`); function body `< 60` lines, cyclomatic complexity `< 10`, zero `!` force unwraps, zero `Sources/` compiler warnings.
4. **Source guard constraint (`DrawingStylePanelSourceGuardTests` G5)**: The squeezed substring `1...5` MUST appear **exact 1 time** across all `Sources/` files (`DrawingDefaultStyle.thicknessRange`). Never write `1...5`, `1...50`, `1...500`, etc. in any new or modified `Sources/` file (use `min...max` constants or `2...500` etc.).
5. **Swift 6.1.2 `@isolated(any)` rule**: Inside `@MainActor` SwiftUI Views, NEVER pass a `@MainActor @Sendable` method or `@MainActor`-inferred closure directly into `Binding(get:set:)`; always bridge via local non-isolated closures / `@State` / `@Binding` helpers.
6. **Single color-truth rule**: All customizable curves read `.slot(style.colorIndex)` from `IndicatorLineStyle` (`% 16`); preserve existing static color helper methods on `IndicatorColorPalette` so `IndicatorColorPaletteTests` keeps passing; `VOL` / `MACD` bars keep `.candleUp`/`.candleDown`/`.macdBarPositive`/`.macdBarNegative`; `SAR` uses `IndicatorPointStyle`.
7. **Frame compatibility invariant**: Preserve `SubChartRenderData.frame` as the outer raw panel frame (`frames.volumeChart` / `frames.macdChart` so `RenderStateBuilderIndicatorTests.swift:86` holds) and add `SubChartRenderData.plotFrame: CGRect` below `subLegendBandHeight` for vertical mapping (`IndicatorMapper`), bars, polylines, reference lines, and axis labels.

## Review Focus

1. **Legacy B2 JSON + partial corruption**: Missing v2 keys (`lineWidth`, `dashStyle`, `wmaLines`, `cci`, etc.) and single-field wrong JSON types/`NaN`/unknown enums restore losslessly with old `colorIndex`/periods intact -> pinned in **Task 2** (`ChartIndicatorConfigTests`).
2. **Extreme small chart bounds (`< 95pt` height / `320pt` width) & UIKit text-width drift**: Clamped safe band (`mainPlotFrame >= 78%`), `"裸K"` still gets 1-row band for `periodLabel`, conservative width estimate `>=` actual UIKit width -> pinned in **Task 6** (`IndicatorLegendLayoutTests`) & **Task 7** (`IndicatorLegendUIKitTests`).
3. **Hostile OHLCV candles across all 35 indicators**: `high < low`, `high == low`, `volume == 0`, negative volume, `NaN`/`Inf`, short arrays, intraday Shanghai day rollover vs daily rolling `VWAP` -> pinned in **Task 3** (`IndicatorCalculatorMainV2Tests`) & **Task 4** (`IndicatorCalculatorSubV2Tests`).
4. **Zero axis-label / candle / legend physical overlap & wide overlay containment**: Wide channels (`KC`/`ENV`/`SuperTrend`) and `SAR` included in `PriceRange` (Task 5), off-screen spikes excluded (Task 5), and every `AxisGridLayout.priceTicks` label rect satisfies `rect.minY >= mainPlotFrame.minY` with zero intersection against `mainLegendBand` (Task 6) -> pinned in `RenderStateBuilderIndicatorTests`, `DynamicChartGeometryTests`.
5. **Tap-to-expand precedence & Swift 6 `Binding` guard**: Legend tap toggles `isMainLegendExpanded` only when visible overflow/expanded and after remote crosshair exit, without dropping unintended drawing anchors -> pinned in **Task 7** (`IndicatorLegendUIKitTests`) & **Task 8** (`SettingsChartIndicatorsSourceGuardTests`).

---

## File Structure Map

| Area | Create | Modify | Tests |
|---|---|---|---|
| **Styles, Palette & Registry** (Task 1) | `Indicators/IndicatorLineStyle.swift`<br>`Indicators/IndicatorRegistry.swift` | `Indicators/IndicatorColorPalette.swift`<br>`Indicators/ChartIndicatorConfig.swift` (`MainIndicatorType`) | `Indicators/IndicatorColorPaletteTests.swift`<br>`Indicators/IndicatorRegistryTests.swift` |
| **Config & Coding** (Task 2) | `Indicators/ChartIndicatorConfig+MainParams.swift`<br>`Indicators/ChartIndicatorConfig+SubParams.swift`<br>`Indicators/ChartIndicatorConfig+CodingHelpers.swift` | `Indicators/ChartIndicatorConfig.swift`<br>`Indicators/ChartIndicatorConfig+Coding.swift`<br>`Indicators/IndicatorCalculator.swift` (stub `computeSubChart`)<br>`Indicators/SubChartAxisLayout.swift` (stub arm)<br>`UI/SettingsChartIndicatorsSubChartEditor.swift` (stub arm) | `Indicators/ChartIndicatorConfigTests.swift` |
| **Calculators + B2 Polish** (Tasks 3–4) | `Indicators/IndicatorCalculator+MainOverlays.swift`<br>`Indicators/IndicatorCalculator+SubChartsOscillators.swift`<br>`Indicators/IndicatorCalculator+SubChartsEnergy.swift` | `Indicators/IndicatorCalculator.swift`<br>`Indicators/IndicatorCalculator+SubCharts.swift`<br>`Indicators/SubChartAxisLayout.swift`<br>`Render/SubChartLayout.swift` | `Indicators/IndicatorCalculatorTests.swift`<br>`Indicators/IndicatorCalculatorMainV2Tests.swift`<br>`Indicators/IndicatorCalculatorSubV2Tests.swift` |
| **Render Data & Legend Layout** (Tasks 5–6) | `Indicators/IndicatorRenderData+SubChartsExtra.swift`<br>`Indicators/IndicatorLegendLayout+Wrapping.swift` | `Indicators/IndicatorCalculator.swift` (`SubChartComputedSeries` + `computeSubChart`)<br>`Indicators/IndicatorRenderData.swift`<br>`Indicators/SubChartAxisLayout.swift`<br>`Indicators/IndicatorLegendLayout.swift`<br>`Render/AxisGridLayout.swift`<br>`Render/RenderStateBuilder.swift` | `Indicators/IndicatorLegendLayoutTests.swift`<br>`Indicators/DynamicChartGeometryTests.swift`<br>`Indicators/RenderStateBuilderIndicatorTests.swift` |
| **Canvas, Loupe & Gesture** (Task 7) | — | `Render/KLineView.swift`<br>`Render/KLineView+Candles.swift`<br>`Render/KLineView+SubCharts.swift`<br>`Render/KLineView+IndicatorLegend.swift`<br>`Render/KLineView+Crosshair.swift`<br>`Drawing/DrawingLoupeGeometry.swift`<br>`Render/DrawingLoupeView.swift`<br>`ChartEngine/ChartGestureArbiter.swift`<br>`Render/ChartContainerView.swift` | `Indicators/IndicatorLegendUIKitTests.swift` |
| **Split UI & Quick Sheet** (Task 8) | `UI/IndicatorNumericInputRow.swift`<br>`UI/IndicatorLineStylePicker.swift`<br>`UI/SettingsChartIndicatorsDetailView.swift`<br>`UI/SettingsChartIndicatorsMainEditor.swift`<br>`UI/SettingsChartIndicatorsSubChartEditorExtra.swift` | `UI/SettingsChartIndicatorsSubChartEditor.swift`<br>`UI/SettingsChartIndicatorsView.swift`<br>`UI/TrainingIndicatorQuickSheet.swift` | `UI/SettingsChartIndicatorsSourceGuardTests.swift` |

*(All paths under `ios/Contracts/Sources/KlineTrainerContracts/` and `ios/Contracts/Tests/KlineTrainerContractsTests/` unless rooted explicitly.)*

---

### Task 1: Style Value Types, 16-Color Adaptive Palette & `IndicatorRegistry`

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLineStyle.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRegistry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift` (add `MainIndicatorType`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorColorPaletteTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorRegistryTests.swift`

**Interfaces:**
- Consumes: `AppPalette.dark`, `AppPalette.light`, existing `IndicatorColorPalette.contrastRatio(_:_:)`, and existing 7 `SubChartIndicatorType` cases (Task 1 registers the 13 main + 7 existing sub-chart descriptors cleanly without breaking exhaustive switches; Task 2 expands `SubChartIndicatorType` and completes all 22 sub-chart descriptors).
- Produces:
  - `IndicatorLineWidth` (`.thin=1` `1.0pt`, `.standard=2` `1.5pt`, `.medium=3` `2.0pt`, `.bold=4` `2.5pt`), `IndicatorPointSizeTier` (`.small=1` `1.5pt`, `.standard=2` `2.0pt`, `.medium=3` `2.5pt`, `.large=4` `3.0pt`), `IndicatorLineDashStyle` (`.solid`, `.dashed`, `.dotted`, `func dashPattern(displayScale: CGFloat) -> [CGFloat]?`), `IndicatorLineStyle`, `IndicatorPointStyle`.
  - `IndicatorColorPalette.paletteCount == 16`, `slotColor(index:scheme:)` covering `0..<16` with `0...5` RGB unchanged and all 32 tokens WCAG `>= 3.0`.
  - `MainIndicatorType` (13 cases), `IndicatorPlacement`, `IndicatorCategory` (7 cases), `IndicatorID`, `IndicatorParameterSpec`, `IndicatorParameterLayout`, `IndicatorDescriptor`, `IndicatorRegistry`.

- [ ] **Step 1: Write failing tests in `IndicatorColorPaletteTests.swift` and `IndicatorRegistryTests.swift`**

  In `IndicatorColorPaletteTests.swift`, add `@Test`:
  - Check `IndicatorColorPalette.paletteCount == 16`.
  - Check indices `0...5` match exact B2 dark/light RGB (`dark[4] == AppColorRGBA(red: 0.96, green: 0.68, blue: 0.28)` etc.).
  - Loop `0..<IndicatorColorPalette.paletteCount` asserting `IndicatorColorPalette.contrastRatio(slotColor(index: i, scheme: .dark), AppPalette.dark.background) >= 3.0` and `.light >= 3.0`.
  - Check dash patterns (`IndicatorLineDashStyle.solid.dashPattern(displayScale: 2) == nil`, `.dashed.dashPattern(displayScale: 2) == [4, 4]`, `.dotted.dashPattern(displayScale: 2) == [1.5, 3]`), width tiers (`1.0, 1.5, 2.0, 2.5`), point size tiers (`1.5, 2.0, 2.5, 3.0`).
  - In `IndicatorRegistryTests.swift`: assert `IndicatorRegistry.mainDescriptors.count == 13`, `MainIndicatorType.allCases.count == 13`, unique `id`, non-empty `displayName`, `shortTitle`, `summary`, valid `minValue < maxValue` & `step > 0` in all scalar parameter specs, zero `1...5` substring in style domain constants.

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "IndicatorColorPaletteTests|IndicatorRegistryTests"`
  Expected: FAIL (new types/symbols undefined).

- [ ] **Step 3: Implement `IndicatorLineStyle.swift`, update `IndicatorColorPalette.swift`, create `IndicatorRegistry.swift`**

  - `IndicatorLineStyle.swift`: define `IndicatorLineWidth`, `IndicatorPointSizeTier`, `IndicatorLineDashStyle`, `IndicatorLineStyle`, `IndicatorPointStyle` per Spec §4.1 (use `minRaw = 1`, `maxRaw = 4`, NO `1...5` literals).
  - `ChartIndicatorConfig.swift`: define `public enum MainIndicatorType` (13 cases, matching Spec §4.3 file placement).
  - `IndicatorColorPalette.swift`: expand `paletteCount = 16`, keep indices `0...5` RGB verbatim, add 10 curated dark + light WCAG `>= 3.0` RGB entries (`6...15`: pure white/ink neutral, vermilion red, teal cyan, lime, indigo, magenta, soft gold, ice blue, lavender, silver gray), wrap `index` using `((index % paletteCount) + paletteCount) % paletteCount`. Keep all existing static helper methods (`bollUpper`...`obvMA`) intact for backward test compatibility.
  - `IndicatorRegistry.swift`: define `IndicatorPlacement`, `IndicatorCategory`, `IndicatorID`, `IndicatorParameterSpec`, `IndicatorParameterLayout`, `IndicatorDescriptor`, and `IndicatorRegistry` (13 main descriptors + existing sub-chart descriptors initially; completed to all 22 sub-chart descriptors in Task 2). Keep file `< 380` lines (can split summaries to `IndicatorRegistry+Summaries.swift` if approaching 350 lines).

- [ ] **Step 4: Run tests to verify pass**

  Run: `cd ios/Contracts && swift test --filter "IndicatorColorPaletteTests|IndicatorRegistryTests"`
  Expected: PASS (0 failures).

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLineStyle.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRegistry.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorColorPaletteTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorRegistryTests.swift
  git commit -m "feat(indicators): add line styles, 16-color palette and registry scaffold"
  ```

---

### Task 2: Extended `ChartIndicatorConfig` (35 Indicators, Single Reset & Lossless B2 Codable)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+MainParams.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+SubParams.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+CodingHelpers.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRegistry.swift` (complete 22 sub-chart descriptors)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig+Coding.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift:255` (stub `nil` arm in `computeSubChart` for the 15 new `SubChartIndicatorType` cases, replaced in Task 5)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift:15,45` (stub empty arms in `referenceLines`/`axisLabels` for the 15 new cases, replaced in Task 5)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift:161` (stub fallback arm in `switch type` for the 15 new cases, replaced in Task 8)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorConfigTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorRegistryTests.swift`

**Interfaces:**
- Consumes: `IndicatorLineStyle`, `IndicatorPointStyle`, `IndicatorLineWidth`, `IndicatorPointSizeTier`, `IndicatorLineDashStyle`, `IndicatorColorPalette.paletteCount`, `MainIndicatorType`.
- Produces:
  - `SubChartIndicatorType` (all 22 + `.none`), `MovingAverageLineConfig` (+ `lineWidth`, `dashStyle`, compat 4-param `init`), `BOLLConfig` (+ `upperStyle`, `midStyle`, `lowerStyle`, compat 3-param `init`).
  - 9 new main structs (`BBIConfig`, `SARConfig`, `SuperTrendConfig`, `KCConfig`, `DCConfig`, `ENVConfig`, `VWAPConfig`, `VWAPMode`) + `wmaLines`/`temaLines`/`hmaLines` + `effective*` nakedMode getters on `MainChartIndicatorConfig` + `isMainEnabled(_:)` / `setMainEnabled(_:_:)` + `defaultMainSlotLines` helpers.
  - Updated 7 existing + 15 new sub-chart structs (`CCIParams`, `DMIParams`, `BIASParams`, `DMAParams`, `TRIXParams`, `MTMParams`, `ROCParams`, `StochRSIParams`, `VRParams`, `MFIParams`, `CMFParams`, `PSYParams`, `ARBRParams`, `CRParams`, `EMVParams`) on `SubChartIndicatorParams`.
  - `mutating func resetMainIndicator(_ type: MainIndicatorType)`, `mutating func resetSubChartIndicator(_ type: SubChartIndicatorType)`.
  - `ChartIndicatorConfig.normalizeColorIndex(_ raw: Int) -> Int` (`% 16`), `decodeTolerant(from:)` lossless B2 migration.
  - Full `IndicatorRegistry.allDescriptors` (`13 + 22 == 35`).

- [ ] **Step 1: Write failing tests in `ChartIndicatorConfigTests.swift` and `IndicatorRegistryTests.swift`**

  Add tests covering:
  1. Legacy B2 JSON fixture (without `lineWidth`, `dashStyle`, `upperStyle`, `wmaLines`, `cci`, etc., with `MA66` `isEnabled: true, colorIndex: 4` and `subChart1: "macd"`, `subChart2: "kdj"`) decodes with `MA66` preserved (`colorIndex == 4`, `lineWidth == .standard`, `dashStyle == .solid`) and all v2 fields populated at defaults.
  2. Partially corrupted JSON (invalid type for `macd.fast`, `NaN` string in `boll.multiplier`, unknown enum in `subChart2`) recovers only corrupted fields without wiping sibling valid fields.
  3. Encode → decode round-trip idempotency for customized v2 styles (`lineWidth: .bold`, `dashStyle: .dotted`, `colorIndex: 14`, `sar.pointStyle.sizeTier: .large`).
  4. `resetMainIndicator(.ma)` resets only `maLines` without altering `emaLines`, `sar`, `nakedMode`, or `subChartParams`; `resetSubChartIndicator(.dmi)` resets only `dmi` without altering `subChart1`/`subChart2` or `macd`.
  5. Group toggle semantics: turning off `.ma` disables all 5 `maLines` while keeping periods/styles; turning on `.ma` when all disabled re-enables slot 4 (`MA66`), whereas `.wma` re-enables slot 0 (`WMA5`).
  6. `IndicatorRegistryTests`: `subChartDescriptors.count == 22`, `allDescriptors.count == 35`, 1-to-1 bijection with `MainIndicatorType.allCases` and `SubChartIndicatorType.allCases.filter { $0 != .none }`.

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorConfigTests|IndicatorRegistryTests"`
  Expected: FAIL.

- [ ] **Step 3: Implement extended config structs, single reset methods, tolerant coding & complete 35 descriptors**

  - Update co-located switches in `ChartIndicatorConfig.swift:129-152` (`displayName` / short title) plus all 3 external exhaustive `SubChartIndicatorType` switch sites in `Sources/` deterministically with temporary compile-clean stub arms until their owning tasks replace them:
    - `IndicatorCalculator.swift:255` (`computeSubChart`: return `nil` for the 15 new cases — replaced in Task 5; note `SubChartComputedSeries` itself stays 7-case until Task 5 so `IndicatorRenderData.swift` and `IndicatorLegendLayout.swift` need zero stubbing in Task 2).
    - `SubChartAxisLayout.swift:15,45` (`referenceLines` / `axisLabels`: return `[]` for the 15 new cases — replaced in Task 5).
    - `SettingsChartIndicatorsSubChartEditor.swift:161` (`switch type`: return `EmptyView()` for the 15 new cases — replaced in Task 8).
  - Keep every file `< 380` lines; split main params (`ChartIndicatorConfig+MainParams.swift`), sub params (`ChartIndicatorConfig+SubParams.swift`), and decode helpers (`ChartIndicatorConfig+CodingHelpers.swift`).
  - Use explicit bounds constants (never write `1...5` substring!).

- [ ] **Step 4: Run full host `swift test` to ensure clean compile + pass of config & registry suites**

  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorConfigTests|IndicatorRegistryTests|DrawingStylePanelSourceGuardTests"`
  Expected: PASS (`DrawingStylePanelSourceGuardTests` also passes — confirms no accidental `1...5` substring!).

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/ ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/
  git commit -m "feat(indicators): extend ChartIndicatorConfig to 35 indicators with lossless B2 migration"
  ```

---

### Task 3: B2 Polish Fixes + 10 New Main Chart Calculators

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+MainOverlays.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+SubCharts.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartLayout.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift` (B2 item 4 only — lines 66, 70)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorMainV2Tests.swift`

**Interfaces:**
- Consumes: `KLineCandle` (`period`, `datetime`, OHLCV), `TrainingSetPeriodSemantics.isCloseLabelled(_:)`, `TrainingSetPeriodSemantics.shanghaiCalendar`, `MainChartIndicatorConfig`, `SARIndicatorSeries`, `SuperTrendIndicatorSeries`, `StyledValueSeries`, `StyledBandSeries` (defined alongside `MAIndicatorSeries` / `IndicatorCalculator+MainOverlays.swift`).
- Produces:
  - Extended `PanelIndicatorSnapshot` preserving existing 5-param `init` with default empty/nil values for all new main & sub fields.
  - Reusable internal helpers (`computeWMA`, `computeEMAFull`, `computeWilderATR`, `computeWilderRSI`, `computeSMA(overOptional:)`) for Task 4.
  - All 10 main calculators (`WMA`, `TEMA`, `HMA`, `BBI`, `SAR`, `SuperTrend`, `KC`, `DC`, `ENV`, `VWAP`) wired into `IndicatorCalculator.computeAll(...)`.
  - B2 Round-2 polish items #1 (`KDJ` `20/50/80` in `SubChartAxisLayout.swift`), #2 (`WR`/`RSV` `[0,100]` clamp in `IndicatorCalculator+SubCharts.swift`), #3 (`SubChartLayout.swift:5` comment), #4 (`IndicatorLegendLayoutTests.swift:66,70`).

- [ ] **Step 1: Write failing tests in `IndicatorCalculatorTests.swift`, `IndicatorLegendLayoutTests.swift`, and `IndicatorCalculatorMainV2Tests.swift`**

  - B2 polish tests in `IndicatorCalculatorTests.swift`: inverted candle `high < low` clamps `RSV` and `WR` into `[0, 100]` instead of negative/`> 100`.
  - Update `IndicatorLegendLayoutTests.swift:66` title to `"WR(20/80)"` and line `70` expectation to `["20", "50", "80"]`.
  - In `IndicatorCalculatorMainV2Tests.swift`:
    - Hand-calculated numeric verification for `WMA(3)`, `TEMA(3)`, `HMA(4)`, `BBI(2,3,4,6)`, `DC(3)`, `KC(3,3,2.0)`, `ENV(3,5.0,SMA/EMA)`, `SuperTrend(3,2.0)`.
    - `SAR`: flat tie `close[1] == close[0]` starts bullish with `SAR[1] = min(SAR_raw, low[0])`, reversal triggers when `low[i] <= SAR_i`, `isBullish` flips cleanly; dirty `NaN` / reversed `high < low` safety.
    - `VWAP`: intraday `.m3` resets accumulator across `Asia/Shanghai` midnight; daily `.daily` `.sessionDaily` falls back to rolling `rollingPeriod`; zero-volume window yields `nil` (no div-by-zero); `lastCandleOverride` partial candle updates last bar causally without mutating earlier indices.

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "IndicatorCalculatorTests|IndicatorCalculatorMainV2Tests|IndicatorLegendLayoutTests"`
  Expected: FAIL.

- [ ] **Step 3: Implement B2 polish items #1–#4, shared Wilder/SMA/WMA/EMA helpers, and 10 main calculators**

  - `IndicatorCalculator+SubCharts.swift`: add `[0.0, 100.0]` clamp in `WR` and `computeRSV`; expose `internal` `computeWilderATRValues` and `computeWilderRSIValues` to reuse in `SuperTrend`/`KC`/`StochRSI` without duplicating Wilder smoothing code.
  - `IndicatorCalculator+MainOverlays.swift`: implement all 10 main overlays strictly causally per Spec §5.2 (`< 380` lines; split helper functions cleanly).
  - `IndicatorCalculator.swift`: extend `PanelIndicatorSnapshot` with main + optional sub-chart fields (defaulted in init) and compute main overlays in `computeAll`.
  - `SubChartAxisLayout.swift`, `SubChartLayout.swift`: apply B2 items #1 & #3.

- [ ] **Step 4: Run tests to verify pass**

  Run: `cd ios/Contracts && swift test --filter "IndicatorCalculatorTests|IndicatorCalculatorMainV2Tests|IndicatorLegendLayoutTests"`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/ ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartLayout.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/
  git commit -m "feat(indicators): finish B2 polish and add 10 main overlay calculators"
  ```

---

### Task 4: 15 New Sub-Chart Calculators (Pure Functions + Snapshot Fields)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+SubChartsOscillators.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+SubChartsEnergy.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorSubV2Tests.swift`

**Interfaces:**
- Consumes: `KLineCandle`, `SubChartIndicatorParams`, `IndicatorCalculator.computeWMA` / `computeEMAFull` / `computeWilderRSIValues` / `computeSMA(overOptional:)`.
- Produces:
  - Typed result structs (`CCIIndicatorSeries`, `DMIIndicatorSeries`, `BIASIndicatorSeries`, `DMAIndicatorSeries`, `TRIXIndicatorSeries`, `MTMIndicatorSeries`, `ROCIndicatorSeries`, `StochRSIIndicatorSeries`, `VRIndicatorSeries`, `MFIIndicatorSeries`, `CMFIndicatorSeries`, `PSYIndicatorSeries`, `ARBRIndicatorSeries`, `CRIndicatorSeries`, `EMVIndicatorSeries`) and static causal calculators on `IndicatorCalculator` (`cci(...)`, `dmi(...)`, `bias(...)`, `dma(...)`, `trix(...)`, `mtm(...)`, `roc(...)`, `stochRSI(...)`, `vr(...)`, `mfi(...)`, `cmf(...)`, `psy(...)`, `arbr(...)`, `cr(...)`, `emv(...)`).
  - *(Note: `SubChartComputedSeries` enum expansion & `computeSubChart` wiring happen in **Task 5** together with `IndicatorRenderData` & `IndicatorLegendLayout` switch arms so Task 4 stays 100% compilable without orphan enum switch warnings/errors.)*

- [ ] **Step 1: Write failing tests in `IndicatorCalculatorSubV2Tests.swift`**

  Test all 15 pure sub-chart calculator functions directly:
  - Hand-verified numerical series for each (`CCI(3)`, `DMI(3,3)` checking Wilder SMMA `ADX` + `ADXR`, `BIAS(3,6)`, `DMA(2,4,2)`, `TRIX(3,2)`, `MTM(3,2)`, `ROC(3,2)`, `StochRSI(3,3,2,2)`, `VR(3,2)`, `MFI(3)`, `CMF(3)`, `PSY(4,2)`, `ARBR(3)`, `CR(3,2,3,4)` causal SMAs, `EMV(3,2)` scale-invariant `vol/10_000`).
  - Hostile & boundary cases: warmup leading `nil` count, all-zero volume (`VR` -> `nil`, `CMF` -> `nil`, `EMV` -> `nil`), all-up volume (`VR` clamped `400.0`), flat candles `high == low` (`CCI` -> `0.0`, `CMF` -> `0.0`), `NaN` / negative volume ignored/propagated safely, `lastCandleOverride` causal last-bar update, sequence shorter than period.

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter IndicatorCalculatorSubV2Tests`
  Expected: FAIL.

- [ ] **Step 3: Implement the 15 sub-chart calculators cleanly in 2 modular files (`< 380` lines each)**

  - `IndicatorCalculator+SubChartsOscillators.swift`: `CCI`, `DMI`, `BIAS`, `DMA`, `TRIX`, `MTM`, `ROC`, `StochRSI` + series structs.
  - `IndicatorCalculator+SubChartsEnergy.swift`: `VR`, `MFI`, `CMF`, `PSY`, `ARBR`, `CR`, `EMV` + series structs.
  - Reuse shared sliding-window / `SMA(overOptional:)` helpers rather than duplicating loops.

- [ ] **Step 4: Run tests to verify pass**

  Run: `cd ios/Contracts && swift test --filter "IndicatorCalculatorTests|IndicatorCalculatorMainV2Tests|IndicatorCalculatorSubV2Tests"`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/ ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorSubV2Tests.swift
  git commit -m "feat(indicators): add 15 sub-chart indicator calculators"
  ```

---

### Task 5: Full 35-Indicator Render Data, `PriceRange` Sweep & Sub-Chart Reference Lines

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData+SubChartsExtra.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift` (`SubChartComputedSeries` + `computeSubChart`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift:317,355`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift:15,45`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift:104` (placeholder `[title]` arm for the 15 new `SubChartComputedSeries` cases until Task 6 expands full subchart legend items)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`

**Interfaces:**
- Consumes: `PanelIndicatorSnapshot`, `ChartIndicatorConfig` (with `IndicatorLineStyle` / `IndicatorPointStyle`), `IndicatorPolylineBuilder`, `SubChartLayout`, `ChartViewport`, `ChartPanelFrames`.
- Produces:
  - `MainOverlayPolyline` (+ `lineWidthPt: CGFloat = 1.5`), `MainOverlayScatterPoint`, `MainOverlayScatterGroup`.
  - `MainChartOverlayData` (+ `extraPolylines: [MainOverlayPolyline]`, `scatterGroups: [MainOverlayScatterGroup]`; preserves 4-param compat init & `.empty`).
  - `SubChartRenderData` (+ `plotFrame: CGRect`; keeps `frame: CGRect` as raw panel frame & compat init defaulting `plotFrame = frame`).
  - `IndicatorRenderDataBuilder.buildMainOverlay(snapshot:config:candles:viewport:displayScale:)` sweeping all 13 main indicators (`extraPolylines`, `SuperTrend` segmented bull/bear color splits, `SAR` `scatterGroups`).
  - `IndicatorRenderDataBuilder.collectVisibleMainOverlayValues(snapshot:config:visibleIndices:)` sweeping **all 13** active main overlays (zero off-screen contamination).
  - `IndicatorRenderDataBuilder.buildSubChart(...)` mapping inside `plotFrame` (`RSI`/`WR`/`StochRSI`/`MFI`/`PSY` all using `[0, 100]` with `paddingRatio: 0.05` — B2 polish #5), single-truth colors `.slot(style.colorIndex)` & `line.lineWidthPt` / `dashPattern`.
  - `SubChartAxisLayout.referenceLines` & `axisLabels` covering all 22 sub-charts (`CCI` `-100/100`, `DMI` `20`, `VR/ARBR/CR` `100`, `StochRSI/MFI` `20/80`, `PSY` `25/75`, `BIAS/DMA/TRIX/MTM/ROC/CMF/EMV` `0`).

- [ ] **Step 1: Write failing tests in `RenderStateBuilderIndicatorTests.swift` and `DynamicChartGeometryTests.swift`**

  - Verify `RSI` and `WR` `valueRange` has `lower < 0.0` and `upper > 100.0` (`paddingRatio: 0.05` => `-5...105`).
  - Verify wide main overlays (`KC`, `ENV`, `SuperTrend`) & `SAR` visible points expand `viewport.priceRange` (`PriceRange` includes all 13 main overlays' visible finite values) while off-screen spikes stay isolated. (`mainPlotFrame` safe-band partitioning & point-in-plot bounds assertions are verified in Task 6.)
  - Verify `SuperTrend` produces segments with `upStyle` & `downStyle` color roles/lineWidthPt/dashPattern; `SAR` populates `scatterGroups` with bull/bear color roles and `pointStyle.sizeTier.radiusPt`.
  - Verify `MACD` defaults `DIF=.slot(6)`, `DEA=.slot(0)` and `BOLL` defaults `4/1/2` (single color truth).
  - Verify `SubChartAxisLayout` reference lines & labels for `CCI` (`-100, 100`), `DMI` (`20`), `StochRSI` (`20, 80`), `VR/ARBR/CR` (`100`), `PSY` (`25, 75`), `CMF/BIAS/DMA/TRIX/MTM/ROC/EMV` (`0`), and verify `subCharts[0].frame` still equals raw `frames.volumeChart`.

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "RenderStateBuilderIndicatorTests|DynamicChartGeometryTests"`
  Expected: FAIL.

- [ ] **Step 3: Implement `IndicatorRenderData` extensions, `PriceRange` sweep, `plotFrame` support & `SubChartAxisLayout`**

  - Keep `IndicatorRenderData.swift` `< 380` lines by placing the 15 new sub-chart builders in `IndicatorRenderData+SubChartsExtra.swift` and reusing a small helper to convert `(values, lineStyle, displayScale)` -> `SubChartPolyline` / `MainOverlayPolyline`.
  - Map `subLegendBandHeight` consistently using a shared helper `IndicatorLegendLayout.subSafeBandHeight(for:)` (`min(15.0, floor(subFrameHeight * 0.30))`, `<= 0` -> `0`; define identically across Tasks 5 & 6).
  - Ensure `RenderStateBuilder.swift` calls `buildSubChart` with the computed `subPlotFrame`.

- [ ] **Step 4: Run tests to verify pass**

  Run: `cd ios/Contracts && swift test --filter "RenderStateBuilderIndicatorTests|DynamicChartGeometryTests"`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/ ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/
  git commit -m "feat(indicators): support render data and axis layout for all 35 indicators"
  ```

---

### Task 6: Top Legend Safe Band, Multi-Row Wrapping & Non-Overlapping `RenderStateBuilder` Pipeline

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout+Wrapping.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`

**Interfaces:**
- Consumes: `ChartIndicatorConfig`, `PanelIndicatorSnapshot`, `ChartPanelFrames`, `IndicatorColorRole`, `CoordinateMapper`.
- Produces:
  - `IndicatorLegendRow` (`items: [IndicatorLegendItem]`, `frame: CGRect`).
  - `IndicatorLegendData` (+ `mainRows: [IndicatorLegendRow]`, `mainSafeBandHeight: CGFloat`, `mainHitRect: CGRect`, `hasMainOverflow: Bool`, `isMainExpanded: Bool`; preserves `mainItems` & `subChartRows` compat).
  - `IndicatorLegendLayout.measureTextWidth(_:fontSize:) -> CGFloat` (ASCII `0.65`, CJK/wide `1.05`).
  - `IndicatorLegendLayout.subSafeBandHeight(for subFrameHeight: CGFloat) -> CGFloat` (`min(15.0, floor(subFrameHeight * 0.30))`, `<= 0` -> `0`).
  - `IndicatorLegendLayout.resolveMainBand(items:mainFrame:expanded:hasPeriodLabel:)` implementing collapsed max 2 rows, `maxSafeBandHeight = floor(mainFrame.height * 0.22)`, `< 95pt` degenerate fallback, `+N` overflow badge, `"裸K"` 1-row band preserving space for top-right `periodLabel`, and expanded `mainHitRect` without changing `mainSafeBandHeight`.
  - `IndicatorLegendLayout.build(config:snapshot:focusIndex:panelFrames:mainExpanded: Bool = false)`.
  - `RenderStateBuilder.make(engine:panel:bounds:crosshair: CGPoint? = nil, isMainLegendExpanded: Bool = false)` executing the strict 4-step cycle-free pipeline (§6.1) assigning `renderViewport.mainChartFrame = mainPlotFrame`.
  - `AxisGridLayout.priceTicks` clamping label rect `origin.y` inside `[frame.minY + 2, frame.maxY - labelH - 2]`.

- [ ] **Step 1: Write failing tests in `IndicatorLegendLayoutTests.swift` and `DynamicChartGeometryTests.swift`**

  - Legend text generation tests covering new main indicators (`SAR`, `SuperTrend`, `KC`, `VWAP`, etc.) and sub-charts (`CCI`, `DMI`, `StochRSI`, `VR`, etc.) matching Spec single color-truth.
  - Multi-row wrapping tests on narrow `320pt` width: row 0 reserves `52pt` right margin for `periodLabel`, row 1+ uses full width; collapsed caps at `2` rows and appends `"+N"` overflow item cleanly inside `maxX`.
  - Compact 2-subchart height test: with `mainFrame.height = 140pt`, `maxSafeBandHeight = 30pt` forces 1-row collapsed (`<= 22%`); degenerate tiny height `mainFrame.height = 60pt` clamps `mainSafeBandHeight <= 13pt` and preserves `mainPlotFrame.height >= mainFrame.height * 0.78`.
  - Expanded overlay invariant: `mainSafeBandHeight` with `mainExpanded: true` equals `mainSafeBandHeight` with `mainExpanded: false`, while `mainRows.count` contains all rows and `mainHitRect` covers the expanded card.
  - Overlap zero-intersection test via `RenderStateBuilder.make`: `mainPlotFrame.minY == rs.frames.mainChart.minY + safeBandHeight`, `mainPlotFrame.maxY == rs.frames.mainChart.maxY`, every `AxisGridLayout.priceTicks(mapper: Mapper(rs.viewport)).labels` has `rect.minY >= rs.viewport.mainChartFrame.minY`, and `rect.intersects(mainLegendBandRect) == false`; `periodLabel` stays in top-right corner (`minY + 4` of raw `frames.mainChart`); sub-chart `axisLabels` fall strictly inside `subChart.plotFrame` (`y >= subPlotFrame.minY`).

- [ ] **Step 2: Run tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "IndicatorLegendLayoutTests|DynamicChartGeometryTests|RenderStateBuilderIndicatorTests"`
  Expected: FAIL.

- [ ] **Step 3: Implement wrapping/safe-band layout, axis tick Y-clamp, and 4-step `RenderStateBuilder.make`**

  - Keep `IndicatorLegendLayout.swift` & `IndicatorLegendLayout+Wrapping.swift` `< 380` lines each.
  - Notice `CrosshairLayout.resolve` already uses `viewport.mainChartFrame`, and verify in tests that `CrosshairLayout.resolve` places price pills inside `mainPlotFrame` below `mainLegendBand`.

- [ ] **Step 4: Run tests to verify pass**

  Run: `cd ios/Contracts && swift test --filter "IndicatorLegendLayoutTests|DynamicChartGeometryTests|RenderStateBuilderIndicatorTests"`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Indicators/ ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/
  git commit -m "feat(layout): add top legend safe band, multi-row wrap and overlap-free pipeline"
  ```

---

### Task 7: UIKit Canvas Rendering (`KLineView`), Loupe (`DrawingLoupeView`) & Tap-to-Expand Wiring

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+SubCharts.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendUIKitTests.swift` (`#if canImport(UIKit)`)

**Interfaces:**
- Consumes: `MainChartOverlayData` (`extraPolylines`, `scatterGroups`, `lineWidthPt`, `dashPattern`), `IndicatorLegendData` (`mainRows`, `mainHitRect`, `isMainExpanded`, `hasMainOverflow`, `mainSafeBandHeight`, `subChartRows`), `SubChartRenderData` (`frame`, `plotFrame`), `DrawingLoupeLayout`.
- Produces:
  - Direct point-coordinate strokes (`line.lineWidthPt` in main overlays, `line.lineWidth` in subcharts) + `ctx.setLineDash` + `ctx.fillEllipse` for `SAR` scatter dots.
  - Multi-row legend drawing in `KLineView+IndicatorLegend.swift`, expanded translucent backdrop (`palette.background` alpha `0.88` + hairline border) when `isMainExpanded`, runtime UIKit width check (`cursorX + size.width > maxX`), skip legend text cleanly if `safeBandHeight < 14pt`.
  - Sidebar top alignment in `KLineView+Crosshair.swift` anchored at `viewport.mainChartFrame.minY + 7`.
  - `DrawingLoupeLayout.reprojectMainOverlay` & `DrawingLoupeView` rendering all `extraPolylines` (preserving `lineWidthPt` + `dashPattern`) + `scatterGroups` (`SAR`).
  - `ChartGestureArbiter.onHandleLegendTap: ((CGPoint) -> Bool)?` & `ChartContainerView.Coordinator.isMainLegendExpanded` tap precedence.

- [ ] **Step 1: Write failing UIKit tests in `IndicatorLegendUIKitTests.swift` (`#if canImport(UIKit)`)**

  Use `@Suite` and `@Test` following repo conventions (`uikit-expected-tests.py` scans `#if canImport(UIKit)` tests!):
  - `"measureTextWidth 对常见中英文图例字符串保守 >= UIKit 实测宽度"` (test ASCII `"MA5:1234.56"`, `"SuperTrend:99.50"`, CJK `"裸K"`, `"布林:100.25"`).
  - `"KLineView 渲染 SAR 散点与定制线宽虚线、展开态半透明图例浮层且不越过安全带"` (off-screen `UIGraphicsImageRenderer` verifying non-empty distinct pixels for `lineWidth: .bold` dashed overlay, `SAR` dots, and expanded legend backdrop).
  - `"ChartGestureArbiter 图例点击优先级：先退远端光标，有溢出时切展开态而不误落画线锚点"` (test `onShouldExitRemoteCrosshair`, `onHandleLegendTap`, and `onTap` precedence).
  - `"DrawingLoupeLayout 重投影 extraPolylines（线宽/虚线）与 SAR 散点"` (host or UIKit geometric reprojection assertion).

- [ ] **Step 2: Run Mac Catalyst test target filtered to `IndicatorLegendUIKitTests` to verify failure**

  Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/IndicatorLegendUIKitTests` (first check scheme name or mirror `.github/workflows/` invocation; check `swift test` first for host tests).
  Expected: FAIL.

- [ ] **Step 3: Implement UIKit draw updates, Loupe reprojection, and tap-to-expand wiring**

  - Keep `ChartContainerView.swift` surgical (add `@ObservationIgnored private var isMainLegendExpanded = false` and extract `handleLegendTap` into a minimal helper extension `Render/ChartContainerView+Legend.swift` if needed so existing >500-line file does not bloat).
  - Ensure `KLineView.draw(_:)` draws `drawIndicatorLegend` **after** `drawCandles`/`drawMainOverlays`/`drawAxisLabels` so an expanded translucent legend overlay cleanly sits above candles while collapsed legend sits cleanly inside `legendBand` with zero overlap!

- [ ] **Step 4: Run host + Catalyst filtered UIKit tests to verify pass**

  Run:
  - `cd ios/Contracts && swift test --filter "RenderStateBuilderIndicatorTests|DynamicChartGeometryTests"`
  - Catalyst `xcodebuild test ... -only-testing:KlineTrainerContractsTests/IndicatorLegendUIKitTests`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/ ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendUIKitTests.swift
  git commit -m "feat(render): render styled overlays, SAR dots, loupe reprojection and expandable legend"
  ```

---

### Task 8: WenHua/TongHuaShun Split-Pane Management UI, Keypad Input, Style Picker & Quick Sheet

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/IndicatorNumericInputRow.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/IndicatorLineStylePicker.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsMainEditor.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditorExtra.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`

**Interfaces:**
- Consumes: `IndicatorRegistry`, `ChartIndicatorConfig` (single reset + main enable helpers), `IndicatorLineStyle`, `IndicatorPointStyle`, `IndicatorColorPalette`, `SettingsStore`, `TrainingEngine`, `ChartIndicatorSync`.
- Produces:
  - `IndicatorNumericInputRow`: unified Int/Double inline keypad-editable parameter row (`+/-` stepper + tappable numeric pill opening numeric/decimal pad with focus auto-select, clamp/fallback on commit/blur, keyboard toolbar "完成").
  - `IndicatorLineStylePicker`: compact capsule preview (`IndicatorLineStyleCapsule`) + `.popover`/compact sheet with 4x4 16-color grid + 4 line-width buttons + 3 dash-style buttons + dedicated `IndicatorPointStylePicker` for `SAR`.
  - `SettingsChartIndicatorsView(settings: SettingsStore, engine: TrainingEngine? = nil)` (preserving `init(settings:)` compat & `SettingsChartIndicatorsEntryRow`): adaptive split pane (`>= 520pt` -> `176pt` left / `< 520pt` -> `84pt` narrow left with `shortTitle`), left grouped list (Main 13 + Sub 22 with status dot & slot badges `1`/`2`), right detail pane (title + toggle / Slot1&Slot2 toggles + single-indicator 「恢复默认」 + parameters + bottom explanation card), toolbar 「恢复全部默认」 with confirmation.
  - `TrainingIndicatorQuickSheet`: naked-K toggle, 13 main indicator chips, SubChart 1/2 segmented picker + 4-category horizontal chips, push link `NavigationLink` -> `SettingsChartIndicatorsView(settings: settings, engine: engine)` inside `NavigationStack`.
  - Updated `SettingsChartIndicatorsSourceGuardTests` verifying `< 500` lines on all indicator UI files, no `@MainActor`-closure directly passed to `Binding(get:set:)`, and compatibility with `SettingsPanel` / `TrainingView`.

- [ ] **Step 1: Write failing source-guard & UI tests in `SettingsChartIndicatorsSourceGuardTests.swift`**

  Add tests asserting:
  - Every indicator UI `.swift` file is `< 500` lines.
  - No `Binding(get:` in indicator UI files directly passes a SwiftUI/View `@MainActor` method reference; views use explicit local helper closures or `@Binding`.
  - `SettingsChartIndicatorsView.swift` preserves `SettingsRoute.chartIndicators` entry row & `init(settings: SettingsStore)` and reads `IndicatorRegistry.mainDescriptors` / `IndicatorRegistry.subChartDescriptors`.
  - `TrainingIndicatorQuickSheet.swift` wraps in `NavigationStack`, renders `IndicatorRegistry` descriptors, and navigates to `SettingsChartIndicatorsView`.

- [ ] **Step 2: Run source guard tests to verify failure**

  Run: `cd ios/Contracts && swift test --filter "SettingsChartIndicatorsSourceGuardTests|ChartIndicatorSyncTests"`
  Expected: FAIL.

- [ ] **Step 3: Implement numeric input, style picker, split-pane settings views, and upgraded quick sheet**

  - Keep every UI file `< 380` lines and every View `body` / helper `< 60` lines (split parameter editors cleanly into sub-views per category).
  - Explicitly delete legacy `IndicatorIntStepperRow` (`SettingsChartIndicatorsSubChartEditor.swift:41` and all its call sites in `SettingsChartIndicatorsSubChartEditor.swift` and `SettingsChartIndicatorsView.swift`), replacing every numeric stepper row with `IndicatorNumericInputRow` so zero dead code remains.
  - Strictly test any SwiftUI numeric parsing/clamping helper as a pure static helper (add unit tests for integer/decimal clamp & rollback in `ChartIndicatorConfigTests`).
  - Verify `ChartIndicatorSync` keeps `SettingsStore` and active `TrainingEngine` synchronized whether edited from `SettingsPanel` or pushed from `TrainingIndicatorQuickSheet`.

- [ ] **Step 4: Run source guard, sync & config tests + verify iOS Simulator & Catalyst compile**

  Run: `cd ios/Contracts && swift test --filter "SettingsChartIndicatorsSourceGuardTests|ChartIndicatorSyncTests|DrawingStylePanelSourceGuardTests"`
  Expected: PASS.

- [ ] **Step 5: Commit**

  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/UI/ ios/Contracts/Tests/KlineTrainerContractsTests/UI/
  git commit -m "feat(ui): build split-pane indicator manager, keypad input, style picker and quick sheet"
  ```

---

### Task 9: Full Verification Gates, Catalyst Baseline Sync & L2 Pre-PR Review

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-gate.test.sh` (live-baseline echo assertion around `:658-667`)

**Interfaces:**
- Consumes: Complete implementation from Tasks 1–8.
- Produces: Zero failures across all project build, test, lint, and Catalyst self-verification gates + L2 Pre-PR Review `PASS`.

- [ ] **Step 1: Run full Host `swift test`**

  Run: `cd ios/Contracts && swift test`
  Expected: All tests pass, 0 failures.

- [ ] **Step 2: Synchronize all Catalyst baselines & fixtures, then run Mac Catalyst `xcodebuild test` + `catalyst-gate.sh` + `catalyst-gate.test.sh`**

  1. Regenerate `.github/scripts/catalyst-uikit-baseline.txt` via `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` (inspect diff to confirm new `IndicatorLegendUIKitTests` entries).
  2. Run `xcodebuild test` for Mac Catalyst capturing `/tmp/catalyst.xcresult` and `/tmp/catalyst-build.log`:
     `rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log && cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
  3. Complete the four-way sync mandated by `.github/scripts/catalyst-gate.test.sh:405-407,573-575,658-667`:
     - Update `.github/scripts/catalyst-total-baseline.txt` with the executed `swift-testing` count from `/tmp/catalyst-build.log`;
     - Re-clip `.github/scripts/fixtures/pass-main-current.log` directly from `/tmp/catalyst-build.log` (never hand-fabricate lines) and regenerate `.github/scripts/fixtures/all-passed.tests.json` via `.github/scripts/catalyst-result-tests.sh /tmp/catalyst-build.log`;
     - Update the hardcoded live-baseline count & UIKit count assertions at `.github/scripts/catalyst-gate.test.sh:658-667`.
  4. Re-run `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` and `bash .github/scripts/catalyst-gate.test.sh`.
  Expected: `GATE PASS` and all gate self-tests pass. Clean up `/tmp/catalyst.xcresult` and `/tmp/catalyst-build.log`.

- [ ] **Step 3: Run iOS Simulator `KlineTrainer` build & quality-check lint gate**

  - Run iOS Simulator `xcodebuild build`:
    `set -o pipefail && xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log && rm -f /tmp/app-build.log`
  - Run `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint`.
  Expected: 0 build errors, all newly created `.swift` files `< 500` lines, `Sources/` 0 compiler warnings, complexity compliant.

- [ ] **Step 4: Run Independent L2 Pre-PR Review via `review-routing` (`omp`)**

  - Check `review-routing` rules: invoke read-only `omp` reviewer on full diff (`git diff origin/main...HEAD`) + Spec + Plan + test logs, iterating any valid findings with regression tests until `VERDICT: PASS`.
  - Retain final Pre-PR `Review:` metadata block for PR description and remove all temporary `/tmp/omp-*` files.

- [ ] **Step 5: Commit baseline sync / final polish**

  ```bash
  git add .github/scripts/ ios/Contracts/
  git commit -m "chore(ci): sync Catalyst baselines after B2.5 test expansion"
  ```

---

## Plan Self-Review Record

- **Spec coverage**: Every section (§1.3 5 B2 polish items, §3 `IndicatorRegistry` + `MainIndicatorType`, §4 16-color WCAG palette / styles / B2 Codable migration / single reset, §5 all 35 formulas & boundaries, §6 legend safe band / multi-row wrap / `mainPlotFrame` / `AxisGridLayout` / `Crosshair` / `DrawingLoupeView` / `ChartGestureArbiter`, §7 WenHua/TongHuaShun split UI / keypad numeric row / style picker / quick sheet / Swift 6.1.2 `Binding` guard, §8 gates) maps 1:1 to Tasks 1–9.
- **Step scan & type consistency**: `MainIndicatorType`, `SubChartIndicatorType`, `IndicatorLineStyle`, `IndicatorPointSizeTier`, `SubChartRenderData.frame` vs `plotFrame`, `MainOverlayPolyline.lineWidthPt`, `MainOverlayScatterPoint`/`Group`, `IndicatorLegendLayout.build(... mainExpanded:)`, `RenderStateBuilder.make(... isMainLegendExpanded:)` match across all tasks and match the Spec verbatim.
- **Review Focus coverage**: All 5 risk items are pinned to concrete failing tests in Tasks 2, 3, 4, 5, 6, and 7.

## Review Record (L2 Plan Review)

```text
Review: W3 Plan / docs/superpowers/plans/2026-12-06-chart-indicators-v2.md (Round 1 -> Round 2)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (read-only: read, grep, glob)
Runtime observed: provider=opencode-go, model=glm-5.3, isTerminal=true, stopReason=stop, read-only tools only (R1: 71 calls glob/grep/read; R2: 42 calls glob/grep/read), exit=0; server-side reasoning effort not independently observable
Reason: W3 9-task TDD decomposition, compile-order dependency & Catalyst gate/source-guard verification
Outcome: PASS (Round 1: CHANGES_REQUIRED on B1-B3 & N1-N6; Round 2: PASS, all B1-B3 & N1-N6 closed; non-blocking precision notes applied)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
