# B2.6 Design Spec: K-Line/Bar Visual Polish + Full-Panel Crosshair Readings + Main/Sub Multi-Select Order & Sync Tap-Cycling + 0~4 Adaptive Sub-Charts

- **Date:** 2026-12-08
- **Base Commit:** `a6879e5c` (`origin/main`, includes D1.5 PR #274)
- **Branch:** `feat/b26-chart-polish-crosshair-subcharts-cycle`
- **Status:** Approved (L2 Spec Review PASS)

```text
Review: Spec docs/superpowers/specs/2026-12-08-b26-chart-polish-crosshair-subcharts-cycle-design.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go/glm-5.3, stopReason=stop, tools=[read, grep]
Reason: Cross-module chart layout, crosshair, indicator config migration, cycling state machine, and UI spec
Outcome: PASS (after Round 1 CHANGES_REQUIRED fixed)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (2 non-blocking observations addressed in Plan)
```

---

## 1. Scope & Non-Goals

### In Scope
1. **§1.1 Candle Wick / Doji & Crosshair Clarity:** Upgrade candle wick stroke width and doji `minBody` from `1 / displayScale` to `1.0pt`, and sharpen crosshair line visibility (`0.75pt`, `0.85` alpha).
2. **§1.2 Unified Sub-Chart Bar Width:** Unify all `SubChartBarItem` builders (`VOL`, `MACD`, and any future bar sub-charts) to `mapper.geometry.candleWidth` width and `1.0pt` minimum bar height.
3. **§1.3 Full-Panel Crosshair & Real-Time Sub-Chart Y-Axis Reading:** Allow long-press crosshair activation and sticky drag across the entire chart stack (main chart + all visible sub-charts), snap gap hits cleanly without flickering, render horizontal line and left axis value inside the hovered sub-chart via `IndicatorMapper.yToValue(_:)`, and display the formatted sub-chart value in the top centered readout of `CrosshairSidebarContent` while keeping all OHLC/date/time/change/volume/amount rows intact.
4. **§1.4 Main & Per-Slot Sub-Chart Multi-Select, Reorder, Tap-to-Cycle & Multi-Panel Sync:**
   - Add customizable `mainOrder` (13 main indicators) in `MainChartIndicatorConfig` with drag-and-drop reordering in `SettingsChartIndicatorsView`.
   - Upgrade `ChartIndicatorConfig` from 2 single-select slots (`subChart1`, `subChart2`) to 4 multi-select, drag-reorderable slots (`subChartSlots[0...3]`) with lossless backward-compatible JSON migration.
   - Pure cycling state machine `ChartIndicatorCycleState` + `TrainingEngine` sync actions: tapping any panel's main chart cycles main indicators (`All Overlay → Indicator 1 → ... → Indicator N → Naked → All Overlay`, simplified to `Indicator 1 ↔ Naked` when `N == 1`, no-op when `N == 0` or `nakedMode == true`); tapping any panel's `k`-th sub-chart cycles only that slot's ordered indicator list (`I1 → I2 → ... → I1`, no-op when `count <= 1`, no naked/overlay).
   - Zero-conflict gesture boundary: only fires when non-drawing, non-crosshair, and not consumed by legend/top-bar controls; syncs across all panels in single-pane and dual-pane without changing `activePanel` red border. No sub-chart top-left dropdown menu.
5. **§1.5 Adaptive 0~4 Sub-Charts:** Single unified `0~4` slot configuration shared between Settings and in-game `📈` sheet; pure `SubChartCapacityPolicy.maxVisibleSubCharts` returns `4` for portrait single-pane & iPad large screen and `2` for portrait dual-pane & iPhone landscape; `ChartPanelFrames`, `PanelIndicatorSnapshot`, `IndicatorRenderDataBuilder`, `IndicatorLegendLayout`, and `KLineView+SubCharts` support `0...4` dynamic slots with slot `3`/`4` visibility guidance copy in UI.

### Non-Goals
- No backend changes, no `CONTRACT_VERSION` changes, and no edits to frozen Wave 0 governance docs (`docs/governance/m01-*`, `m04-*`, `m05-*`).
- No sub-chart top-left dropdown quick-select menu.
- No iPhone landscape full layout or iPad split-view implementation beyond providing the `SubChartCapacityPolicy` interface and layout hookup.

---

## 2. Detailed Design

### 2.1 §1.1 Candle Wick, Doji & Crosshair Clarity
- **`MainChartLayout` (`ios/Contracts/Sources/KlineTrainerContracts/Render/MainChartLayout.swift`)**:
  - Add constants:
    - `static let wickLineWidthPt: CGFloat = 1.0`
    - `static let minDojiBodyHeightPt: CGFloat = 1.0`
  - In `MainChartLayout.candleShapes(for:mapper:)`: replace `let minBody = 1 / mapper.displayScale` with `let minBody = minDojiBodyHeightPt`, and update the stale `L6` comment (`minBody = 1/displayScale`) to document `minDojiBodyHeightPt = 1.0pt`.
- **`KLineView+Candles.swift`**:
  - In `drawCandles(ctx:mapper:candles:palette:)`: replace `ctx.setLineWidth(1 / mapper.displayScale)` with `ctx.setLineWidth(MainChartLayout.wickLineWidthPt)`.
- **`CrosshairLayout` (`ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift`)**:
  - Add constants:
    - `static let lineWidthPt: CGFloat = 0.75`
    - `static let lineAlpha: CGFloat = 0.85`
- **`KLineView+Crosshair.swift`**:
  - Replace `currentPalette.text.setStroke()` and `ctx.setLineWidth(1 / mapper.displayScale)` with:
    - `currentPalette.text.withAlphaComponent(CrosshairLayout.lineAlpha).setStroke()`
    - `ctx.setLineWidth(CrosshairLayout.lineWidthPt)`
  - Rationale: `0.75pt` at `0.85` alpha eliminates `0.33pt` Retina hairline faintness while staying visually subordinate to `1.0pt` wicks/dojis and candles.

### 2.2 §1.2 Unified Sub-Chart Bar Width
- **`IndicatorRenderDataBuilder` (`ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift` & `+SubChartsExtra.swift`)**:
  - Add constant:
    - `static let subChartMinBarHeightPt: CGFloat = 1.0`
  - In `buildVolBars` (which already uses `mapper.geometry.candleWidth`): update `minBar` from `1 / max(1, displayScale)` to `subChartMinBarHeightPt`.
  - In `buildMacdBars`: replace `max(1, mapper.geometry.candleWidth * 0.6)` with `mapper.geometry.candleWidth` and update `minBar` from `1 / max(1, displayScale)` to `subChartMinBarHeightPt`.
  - All `SubChartBarItem` builders (`buildVolBars`, `buildMacdBars`, and any future bar builders) share `mapper.geometry.candleWidth` and `subChartMinBarHeightPt` so main candles and all sub-chart bars align vertically with identical width.

### 2.3 §1.3 Full-Panel Crosshair & Sub-Chart Y-Axis Readings
- **`IndicatorMapper` (`Geometry.swift`)**:
  - Add `public func yToValue(_ y: CGFloat) -> Double`:
    - If `frame.height <= 0 || !y.isFinite`, return `(valueRange.lower + valueRange.upper) / 2`.
    - `let ratio = Double((frame.maxY - y) / frame.height)`
    - `return valueRange.lower + ratio * valueRange.span`
  - Exact inverse of `valueToY(_:)` (`valueToY` uses `frame.maxY - ratio * frame.height`).
- **`CrosshairHoverZone` & `CrosshairResolved` (`CrosshairLayout.swift`)**:
  - Define:
    ```swift
    enum CrosshairHoverZone: Equatable, Sendable {
        case mainChart(clampedY: CGFloat)
        case subChart(
            visibleIndex: Int,
            slotIndex: Int,
            type: SubChartIndicatorType,
            frame: CGRect,
            plotFrame: CGRect,
            valueRange: NonDegenerateRange,
            clampedY: CGFloat
        )
    }
    ```
  - Add `hoverZone: CrosshairHoverZone` and `cursorReadingText: String` (keeping `priceLabel` for left-edge axis label and `snappedIndex`).
  - `CrosshairLayout.resolve(at point: CGPoint?, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>, frames: ChartPanelFrames? = nil, subCharts: [SubChartRenderData] = []) -> CrosshairResolved?`:
    - When `frames == nil`: preserve exact legacy main-chart-only behavior (`frame.contains(point)`, `hoverZone = .mainChart(clampedY: point.y)`).
    - When `frames != nil`:
      - Valid interactive area check (`containsInteractivePoint(point, frames: frames, fallbackMainPlotFrame: mapper.viewport.mainChartFrame, hasSubCharts: !subCharts.isEmpty)`):
        - `x` in `[mainPlotFrame.minX, mainPlotFrame.maxX)` (same half-open X check as `CGRect.contains`).
        - If `subCharts.isEmpty`: preserve main-plot protection (`mainPlotFrame.contains(point)` so long-press/crosshair in the main legend safe band does NOT activate and `DynamicChartGeometryTests` zero-overlap invariant holds).
        - If `!subCharts.isEmpty`: allow `y` in `[mainPlotFrame.minY, frames.contentBottomY)` (covering main plot area, main-to-sub seam, and all visible sub-chart slots including sub-chart legend safe bands so sliding smoothly across sub-charts never vanishes). Note: long-press activation (`enterCrosshair`) also checks `containsInteractivePoint`, so users can activate crosshair directly inside any visible sub-chart or main plot area while the main legend safe band remains protected for legend taps.
      - Resolve `CrosshairHoverZone` via `resolveZone(at: point.y, mainFrame: frames.mainChart, mainPlotFrame: mapper.viewport.mainChartFrame, subCharts: subCharts)`:
        - Build ordered candidate zones: `[main(frame: frames.mainChart, plotFrame: mapper.viewport.mainChartFrame)] + visible subCharts (frame, plotFrame, valueRange)`.
        - Note: `ChartPanelFrames.split` produces contiguous outer band frames (`mainChart.maxY == subCharts[0].minY`), while each zone's `plotFrame` is inset below its top legend safe band (`mainSafeBandHeight` / `subSafeBandHeight`). Thus points landing in a sub-chart's top legend strip or near the divider seam between `mainPlotFrame.maxY` / `subPlotFrame.minY` resolve to the owning zone (or nearest zone on any gap, tie-breaking to the upper zone) and clamp `y` into that zone's `plotFrame` (`[plotFrame.minY, plotFrame.maxY]`), preventing flickering or disappearing.
      - **Vertical line**: `x = snappedX`, from `frames.mainChart.minY` to `frames.contentBottomY`.
      - **Time label**: bottom aligned at `frames.contentBottomY - timeHeight`, centered on `snappedX` (clamped horizontally inside `[mainChart.minX, mainChart.maxX - timeWidth]`).
      - **Horizontal line**: `y = zone.clampedY`, spanning `[zone.frame.minX, zone.frame.maxX]`.
      - **Left axis label (`priceLabel`)**:
        - Placed at `x = zone.frame.minX`, `y` clamped inside `[zone.plotFrame.minY, zone.plotFrame.maxY - priceHeight]` (falling back to `zone.frame` when `plotFrame.height < priceHeight`) around `zone.clampedY - priceHeight / 2`.
        - If `.mainChart`: `price = mapper.yToPrice(clampedY)`, text = `String(format: "%.2f", price)`.
        - If `.subChart`: construct `IndicatorMapper(frame: plotFrame, valueRange: valueRange, geometry: mapper.viewport.geometry, viewport: mapper.viewport, displayScale: mapper.displayScale)`, compute `val = subMapper.yToValue(clampedY)`, text = `formatSubChartValue(val, for: type)`.
- **`CrosshairLayout.formatSubChartValue(_ value: Double, for type: SubChartIndicatorType) -> String`**:
  - `!value.isFinite` → `"--"`.
  - `.vol`: `let clamped = max(0, value)`:
    - `clamped >= 100_000_000` → `String(format: "%.1f亿", clamped / 1e8)`
    - `clamped >= 10_000` → `String(format: "%.1f万", clamped / 1e4)`
    - else `"\(Int64(clamped.rounded()))"`
  - `.obv`:
    - `abs(value) >= 100_000_000` → `String(format: "%.2f亿", value / 1e8)`
    - `abs(value) >= 10_000` → `String(format: "%.1f万", value / 1e4)`
    - else `String(format: "%.0f", value)`
  - `.kdj, .rsi, .wr, .stochRSI, .mfi, .psy, .dmi, .cci, .vr, .arbr, .cr`: `String(format: "%.1f", value)`
  - `.macd, .atr, .bias, .dma, .trix, .mtm, .roc, .cmf, .emv`:
    - `abs(value) >= 1000` → `String(format: "%.1f", value)`
    - `abs(value) > 0 && abs(value) < 0.01` → `String(format: "%.4f", value)`
    - else `String(format: "%.2f", value)`
  - `.none`: `"--"`
- **`CrosshairSidebarContent.make(...)`**:
  - Add optional parameter `cursorReadingOverride: (text: String, color: ValueColor)? = nil` (default `nil`, source-compatible).
  - When `cursorReadingOverride` is non-nil, `cursorPriceText = override.text` and `cursorPriceColor = override.color`; otherwise retain stock price + direction color vs `previousClose`. All rows (`日期/时间`, `开/高/低/收`, `涨跌`, `涨跌幅`, `均价`, `成交量`, `成交额`) remain unchanged.
- **`KLineView+Crosshair.swift`**:
  - Pass `subCharts: self.renderState.subCharts` to `CrosshairLayout.resolve(...)`.
  - Use `resolved.hoverZone`:
    - `.mainChart(clampedY)`: pass `cursorReadingOverride: nil`, `cursorPrice: mapper.yToPrice(clampedY)`.
    - `.subChart`: pass `cursorReadingOverride: (resolved.cursorReadingText, .neutral)` while retaining `drawSidebar(..., panelFrame: frames.mainChart)` so the floating card stays docked cleanly in the main chart top-left/top-right without covering sub-charts.
- **`ChartContainerView.Coordinator`**:
  - In `enterCrosshair(at location:)` and `moveCrosshair(to location:)`: validate `CrosshairLayout.containsInteractivePoint(location, frames: view.renderState.frames, fallbackMainPlotFrame: vp.mainChartFrame, hasSubCharts: !view.renderState.subCharts.isEmpty)` instead of `vp.mainChartFrame.contains(location)`.
  - Haptic feedback: keep existing `if idx != lastSnappedIndex` deduplication so moving vertically across main↔sub zones on the same candle stays silent while moving horizontally across candles still triggers light haptic once per candle.
  - Ensure `ChartGestureArbiter` passes `.began`/`.changed` touch locations in `KLineView` coordinates directly to `onCrosshairMove` regardless of whether `location.y` is in `mainChart` or any `subChart`.

### 2.4 §1.4 Main & Sub-Chart Multi-Select, Drag Reorder, Tap-Cycling & Multi-Panel Sync

#### 2.4.1 Data Model & Lossless JSON Migration
- **`MainChartIndicatorConfig` & `MainChartIndicatorStorage`**:
  - Add `public var mainOrder: [MainIndicatorType]` (default: `MainChartIndicatorConfig.defaultMainOrder`, matching `IndicatorRegistry.mainDescriptors.map(\.mainType)` = `[.ma, .ema, .wma, .tema, .hma, .boll, .bbi, .sar, .superTrend, .kc, .dc, .env, .vwap]`).
  - Normalization (`normalizeMainOrder(_:)`): preserve valid order of known cases, deduplicate, and append any missing `MainIndicatorType.allCases` in default order so `mainOrder` is always a valid 13-element permutation.
  - Add `public var enabledMainIndicatorsInOrder: [MainIndicatorType]` returning `mainOrder.filter { isMainEnabled($0) }`.
  - Add `public mutating func moveMainIndicators(fromOffsets: IndexSet, toOffset: Int)` (reordering `mainOrder`).
- **`SubChartSlotConfig`**:
  ```swift
  public struct SubChartSlotConfig: Equatable, Hashable, Codable, Sendable {
      public var indicators: [SubChartIndicatorType]
      public init(indicators: [SubChartIndicatorType] = []) { ... }
      public var isEnabled: Bool { !indicators.isEmpty }
      public var primaryIndicator: SubChartIndicatorType { indicators.first ?? .none }
      public func normalized() -> SubChartSlotConfig // deduplicated, excludes .none
      public mutating func toggle(_ type: SubChartIndicatorType)
      public mutating func move(fromOffsets: IndexSet, toOffset: Int)
  }
  ```
- **`ChartIndicatorConfig`**:
  - Add `public static let maxSubChartSlotCount = 4`
  - Replace stored `subChart1`, `subChart2` with `public var subChartSlots: [SubChartSlotConfig]` (always normalized to exactly 4 slots `0...3`).
  - Default `.default`:
    - slot 0: `[.vol]`
    - slot 1: `[.macd]`
    - slot 2: `[]`
    - slot 3: `[]`
  - Backward-compatible computed properties:
    - `public var subChart1: SubChartIndicatorType { get { subChartSlots[0].primaryIndicator } set { setLegacySingleSlot(0, to: newValue) } }`
    - `public var subChart2: SubChartIndicatorType { get { subChartSlots[1].primaryIndicator } set { setLegacySingleSlot(1, to: newValue) } }`
    - `setLegacySingleSlot(slotIndex, to: newValue)`: if `newValue == .none`, sets `subChartSlots[slotIndex] = SubChartSlotConfig(indicators: [])` (disabled); otherwise sets `subChartSlots[slotIndex] = SubChartSlotConfig(indicators: [newValue])`.
    - Legacy 4-arg `init(main:subChart1:subChart2:subChartParams:)` remains intact and initializes `subChartSlots` with `[slot(subChart1), slot(subChart2), empty, empty]` (where `.none` maps to `SubChartSlotConfig()`).
    - New primary `init(main:subChartSlots:subChartParams:)`.
  - Slot accessors:
    - `public var enabledSubChartSlots: [(slotIndex: Int, config: SubChartSlotConfig)]` (each slot `i` where `!subChartSlots[i].indicators.isEmpty`).
    - `public var activeSubCharts: [SubChartIndicatorType]` (`enabledSubChartSlots.map { $0.config.primaryIndicator }`).
    - `public var subChartCount: Int { enabledSubChartSlots.count }`.
- **JSON Persistence & Backward Compatibility (`ChartIndicatorConfig+Coding.swift`, `ChartIndicatorConfig+Storage.swift`)**:
  - `MainChartIndicatorStorage.init(from decoder:)`: use `decodeIfPresent([MainIndicatorType].self, forKey: .mainOrder) ?? MainChartIndicatorConfig.defaultMainOrder`, and normalize.
  - `ChartIndicatorConfig+Coding.swift`:
    - Decode `mainOrder` via `decodeMainOrder(dict["mainOrder"])` (defaults to `defaultMainOrder` when key is missing or invalid).
    - If `root["subChartSlots"]` exists as an array: decode up to 4 `SubChartSlotConfig` items (padding missing trailing slots with empty).
    - If `root["subChartSlots"]` is absent (legacy JSON): read `root["subChart1"]` (fallback `.vol`) and `root["subChart2"]` (fallback `.macd`) into `[slot1, slot2, empty, empty]`. Preserve all `subChartParams` and per-line styles untouched.
    - Encode decision (locked): `Codable` `encode(to:)` writes the canonical schema (`main` including `mainOrder`, `subChartSlots`, and `subChartParams`) via `JSONEncoder` (`encodeJSONString()`); legacy `{subChart1, subChart2}` keys are read-migrated only and not duplicated on write.

#### 2.4.2 Cycling State Machine & Tap Resolution
- **New file `ChartIndicatorCycleState.swift` (`Indicators/`)**:
  - `public enum MainIndicatorCyclePhase: Equatable, Hashable, Sendable`:
    - `case allOverlay`
    - `case single(MainIndicatorType)`
    - `case naked`
  - `public struct ChartIndicatorCycleState: Equatable, Hashable, Sendable`:
    - `public var mainPhase: MainIndicatorCyclePhase = .allOverlay`
    - `public var subChartIndices: [Int: Int] = [:]` (keyed by configured slot index `0...3`, value = selected index in `config.subChartSlots[slot].indicators`, default `0`).
    - `public func activeSubChartIndicator(forSlot slotIndex: Int, in config: ChartIndicatorConfig) -> SubChartIndicatorType`
    - `public mutating func cycleMain(using config: ChartIndicatorConfig)`:
      - Let `norm = config.normalized()`; if `norm.main.nakedMode`, keep `.allOverlay` / no-op.
      - Let `enabled = norm.main.enabledMainIndicatorsInOrder`.
      - `enabled.count == 0` → no-op (`mainPhase = .allOverlay`).
      - `enabled.count == 1` → `.allOverlay ↔ .naked` (if currently `.single(_)` or `.allOverlay` → `.naked`, if `.naked` → `.allOverlay`).
      - `enabled.count >= 2` → `.allOverlay` → `.single(enabled[0])` → `.single(enabled[1])` → ... → `.single(enabled[N-1])` → `.naked` → `.allOverlay`. (If current `.single(t)` was removed, reconcile first).
    - `public mutating func cycleSubChart(slotIndex: Int, using config: ChartIndicatorConfig)`:
      - Let `norm = config.normalized()`, `guard norm.subChartSlots.indices.contains(slotIndex)`.
      - Let `list = norm.subChartSlots[slotIndex].indicators`; `guard list.count > 1 else { return }`.
      - `let cur = subChartIndices[slotIndex] ?? 0` (clamped `0..<list.count`).
      - `subChartIndices[slotIndex] = (cur + 1) % list.count`.
    - `public func reconciled(for config: ChartIndicatorConfig) -> ChartIndicatorCycleState`:
      - Reconciles `mainPhase`:
        - If `config.main.nakedMode || enabled.isEmpty`: `.allOverlay`.
        - If `enabled.count == 1`: `.single(_)` collapses to `.allOverlay`; `.naked` stays `.naked`; `.allOverlay` stays `.allOverlay`.
        - If `enabled.count >= 2`: `.single(t)` stays `.single(t)` if `enabled.contains(t)`, otherwise `.allOverlay`.
      - Reconciles `subChartIndices`: for each slot `0..<4`, drop entry if slot empty or count <= 1; clamp or reset to `0` if out of bounds.
- **`ChartIndicatorConfig.applying(cycleState: ChartIndicatorCycleState) -> ChartIndicatorConfig`**:
  - Returns an effective `ChartIndicatorConfig` reflecting the active display state:
    - Main:
      - If `main.nakedMode`: keep `nakedMode = true`.
      - Else switch `cycleState.mainPhase`:
        - `.allOverlay`: keep all enabled main indicators as configured.
        - `.single(target)`: disable all main indicators except `target` (preserving `target`'s exact line slots/params/styles).
        - `.naked`: set `effective.main.nakedMode = true`.
    - Sub-charts:
      - For each slot `0..<4`: if `subChartSlots[i].indicators` is non-empty, set slot `i` to `[cycleState.activeSubChartIndicator(forSlot: i, in: self)]` (single active indicator for calculation/rendering/legend while preserving `subChartParams`).
- **Tap Hit Testing (`ChartTapZoneResolver` in `ChartIndicatorCycleState.swift`)**:
  - `public enum ChartTapZone: Equatable, Sendable { case mainChart; case subChart(configuredSlotIndex: Int) }`
  - `resolve(at point: CGPoint, frames: ChartPanelFrames, subCharts: [SubChartRenderData]) -> ChartTapZone?`:
    - If `frames.mainChart.contains(point)` → `.mainChart`.
    - Else find first `slot` in `subCharts` where `slot.frame.contains(point)` → `.subChart(configuredSlotIndex: slot.slotIndex)`.
    - Else `nil`.
- **Gesture & Sync Wiring**:
  - `ChartGestureArbiter.swift`:
    - Add `public var onChartTap: ((CGPoint) -> Void)?`.
    - In `handleTapForTesting(at point: CGPoint)`:
      - `.exitLocal, .requestGlobalExit`: `onCrosshairExit?()` (no cycling!).
      - `.drawingAnchor`: `if onHandleLegendTap?(point) == true { return }; onTap?(point)` (no cycling!).
      - `.noop`: `if onHandleLegendTap?(point) == true { return }; onChartTap?(point); onNonDrawingTap?()`.
  - `TrainingEngine.swift`:
    - Add `public private(set) var indicatorCycleState = ChartIndicatorCycleState()`.
    - When `chartIndicatorConfig` is updated (via `didSet`), reconcile `indicatorCycleState = indicatorCycleState.reconciled(for: chartIndicatorConfig.normalized())`.
    - Add `public var effectiveChartIndicatorConfig: ChartIndicatorConfig { chartIndicatorConfig.normalized().applying(cycleState: indicatorCycleState) }`.
    - Add `public func cycleMainIndicator()` and `public func cycleSubChartIndicator(configuredSlotIndex: Int)` — both mutate `indicatorCycleState` on `TrainingEngine` directly so all panels observing `engine.indicatorCycleState` update synchronously.
    - Note: `indicatorCycleState` is session-ephemeral view state (resets to `.allOverlay` / slot index `0` on new session), while `chartIndicatorConfig` remains the durable persisted config.
  - `ChartContainerView.swift`:
    - Subscribe to `_ = engine.indicatorCycleState` in `rebuildRenderState` BEFORE the `bounds > 0` guard.
    - Wire `arbiter.onChartTap` to resolve `ChartTapZoneResolver.resolve(at: point, frames: view.renderState.frames, subCharts: view.renderState.subCharts)` and invoke `engine.cycleMainIndicator()` or `engine.cycleSubChartIndicator(configuredSlotIndex:)`.
  - `TrainingView.swift`:
    - Remove `onActivatePanel` from `ChartContainerView(...)` (pass `nil` / omit) so tapping any chart panel surface does NOT move the `activePanel` red border; `activePanel` remains controlled by the bottom bar `Picker` / period switching. (Keep `ChartContainerView`'s `onActivatePanel` parameter default `nil` for source compatibility).

### 2.5 §1.5 0~4 Sub-Charts & Dynamic Capacity Policy
- **`SubChartCapacityPolicy` (`Indicators/SubChartCapacityPolicy.swift`)**:
  ```swift
  public enum ChartDisplayLayoutContext: Equatable, Sendable {
      case portraitSinglePane
      case portraitDualPane
      case iphoneLandscape
      case ipadLargeScreen
  }

  public enum SubChartCapacityPolicy {
      public static func layoutContext(
          paneMode: PaneDisplayMode,
          isLandscape: Bool,
          isLargeScreen: Bool
      ) -> ChartDisplayLayoutContext {
          if isLargeScreen { return .ipadLargeScreen }
          if isLandscape { return .iphoneLandscape }
          return paneMode == .dual ? .portraitDualPane : .portraitSinglePane
      }

      public static func maxVisibleSubCharts(for context: ChartDisplayLayoutContext) -> Int {
          switch context {
          case .portraitSinglePane, .ipadLargeScreen: return 4
          case .portraitDualPane, .iphoneLandscape: return 2
          }
      }

      public static func maxVisibleSubCharts(
          paneMode: PaneDisplayMode,
          isLandscape: Bool = false,
          isLargeScreen: Bool = false
      ) -> Int {
          maxVisibleSubCharts(for: layoutContext(
              paneMode: paneMode,
              isLandscape: isLandscape,
              isLargeScreen: isLargeScreen
          ))
      }
  }
  ```
  - Note: `isLargeScreen` takes precedence over `paneMode`, so an iPad large screen yields `4` sub-charts in both single-pane and dual-pane, whereas portrait dual-pane (iPhone) and any iPhone landscape layout yield `2`.
- **`RenderStateBuilder.make` & `ChartContainerView` trait wiring**:
  - Update `RenderStateBuilder.make(engine:panel:bounds:crosshair:isMainLegendExpanded:topBarStyle:maxVisibleSubCharts:)` with default `maxVisibleSubCharts: Int? = nil`. When `nil`, defaults to `SubChartCapacityPolicy.maxVisibleSubCharts(paneMode: engine.paneMode)`.
  - Thread `maxVisibleSubCharts` into `IndicatorStageInput` (replacing legacy `subChartCount` split inside `RenderStateBuilder.make`).
  - `ChartContainerView.Coordinator` computes a helper `currentMaxVisibleSubCharts(for engine: TrainingEngine, view: KLineView) -> Int` on both `rebuildRenderState(bounds:)` and `setCrosshair(_:)`:
    - `let idiom = view.traitCollection.userInterfaceIdiom`
    - `let windowBounds = view.window?.bounds`
    - `let isLargeScreen = (idiom == .pad) && ((windowBounds?.width ?? 0) >= 768)`
    - `let isLandscape = (idiom == .phone) && ((windowBounds?.width ?? 0) > (windowBounds?.height ?? 0))`
    - Returns `SubChartCapacityPolicy.maxVisibleSubCharts(paneMode: engine.paneMode, isLandscape: isLandscape, isLargeScreen: isLargeScreen)`.
  - Headless Catalyst tests where `view.window == nil` naturally get `isLargeScreen = false` and `isLandscape = false`, letting tests verify dual-pane cap `2` and single-pane cap `4` cleanly, while rotation triggers `layoutSubviews` → `onBoundsChange` → `rebuildRenderState` and recomputes traits.
- **`ChartPanelFrames` (`Geometry/Geometry.swift`)**:
  - Add `public let subCharts: [CGRect]` and `public var contentBottomY: CGFloat { subCharts.last?.maxY ?? mainChart.maxY }`.
  - Keep `public let volumeChart: CGRect` and `public let macdChart: CGRect` for backward compatibility:
    - `volumeChart` = `subCharts.indices.contains(0) ? subCharts[0] : bottomAnchor`
    - `macdChart` = `subCharts.last ?? bottomAnchor` (maintains `macdChart.maxY == rect.maxY` invariant across 0...4 sub-charts for any legacy caller).
  - Keep legacy 3-arg `init(mainChart:volumeChart:macdChart:)` and add `init(mainChart:subCharts:)`.
  - `ChartPanelFrames.split(in rect: CGRect, subChartCount: Int) -> ChartPanelFrames`:
    - `<= 0`: `100%` main, `subCharts = []`
    - `1`: `75%` main + `25%` sub0
    - `2`: `60%` main + `15%` sub0 + `25%` sub1
    - `3`: `46%` main + `18%` sub0 + `18%` sub1 + remainder (`18%`) sub2
    - `>= 4` (clamped to 4): `40%` main + `15%` sub0 + `15%` sub1 + `15%` sub2 + remainder (`15%`) sub3
    - Note: last sub-chart computes `height = rect.maxY - currentY` so `contentBottomY == rect.maxY` without floating-point drift.
- **Calculation, RenderData, Legend & AxisGrid (`0...4`)**:
  - `PanelIndicatorSnapshot`: add `public let subCharts: [SubChartComputedSeries]` (indexed `0..<enabledSlots.count`). Note semantic shift: `subChart1` / `subChart2` become computed properties returning `subCharts.first` and `subCharts.dropFirst().first` (first two *visible/enabled* computed sub-charts in order), retained strictly for legacy caller/test compatibility; legacy `init(mainMA:..., subChart1:subChart2:)` populates `subCharts` from `[subChart1, subChart2].compactMap { $0 }`.
  - `IndicatorCalculator.computeAll`: read `norm.enabledSubChartSlots` (and compute `subCharts` for each enabled slot's `primaryIndicator`).
  - `RenderStateBuilder.make` & `RenderStateBuilder+Indicators`:
    - Compute `effectiveConfig = engine.effectiveChartIndicatorConfig` (already applies `cycleState`).
    - Determine `maxVisible = maxVisibleSubCharts ?? SubChartCapacityPolicy.maxVisibleSubCharts(paneMode: engine.paneMode)`.
    - Slice visible slots: `let visibleSlots = Array(effectiveConfig.enabledSubChartSlots.prefix(maxVisible))`.
    - Split `ChartPanelFrames.split(in: bounds, subChartCount: visibleSlots.count)`.
    - Pass `visibleSlots` (preserving each slot's configured `slotIndex: 0...3`) and `frames.subCharts` into `IndicatorRenderDataBuilder.buildSubCharts` and `IndicatorLegendLayout.build`.
    - Note: `PanelIndicatorCache` caches by `effectiveConfig` (all enabled slots in `effectiveConfig`), while `IndicatorRenderDataBuilder` and `IndicatorLegendLayout` slice `visibleSlots` to `prefix(maxVisible)` so toggling dual↔single pane does not invalidate indicator math cache!
  - `IndicatorLegendLayout.buildMainItems`: iterate `norm.main.mainOrder` instead of hardcoded order so legend order reflects the user's drag-reordered main indicator priority (and default `mainOrder` reproduces today's exact legend order).
  - `AxisGridLayout`: replace `frames.macdChart.maxY` with `frames.contentBottomY` for vertical grid lines and bottom time labels.

### 2.6 UI Upgrades (Settings & Quick Sheet)
- **`SettingsChartIndicatorsView.swift` (Left Sidebar)**:
  - Main 13 section: render in `draftConfig.main.mainOrder` using a reorderable `List` section (`.onMove` + `.deleteDisabled(true)` + `.environment(\.editMode, .constant(.active))` or compact reorder toggle) so users can drag-reorder the 13 main indicators; `onMove` updates `draftConfig.main.moveMainIndicators(fromOffsets:toOffset:)`.
  - Sub-chart 22 section: compute `slotBadge` across all 4 slots (`draftConfig.subChartSlots`), e.g. `"1·3"` if an indicator is enabled in both slot 1 and slot 3.
  - Keep file strictly `< 500` lines and Swift 6.1.2 `Binding` guard compliant.
- **`ChartIndicatorsOverviewView.swift` (+ extracted helper `ChartIndicatorsSubSlotSection.swift` to stay `< 500` lines)**:
  - Slot picker expanded from 2 tabs (`副图 1`, `副图 2`) to 4 tabs (`副图 1`, `副图 2`, `副图 3`, `副图 4`).
  - Selected slot card supports:
    - Reorderable enabled indicator list (when `slot.indicators.count >= 1`) using `List` / `ForEach` + `.onMove` + `.deleteDisabled(true)` + `.environment(\.editMode, .constant(.active))` (proven reliable drag-handle pattern from D1.5), marking index `0` as `"默认"`.
    - Multi-select toggle chips across the 22 sub-chart indicators (tapping an indicator toggles its membership in the current slot's list rather than overwriting; plus a quick `"清空本槽"` button to disable the slot).
    - Helper notice text: `"第 3、4 副图仅在竖屏单屏及大屏下显示"` (shown prominently in the sub-chart section).
- **`SettingsChartIndicatorsDetailView.swift`**:
  - Expand slot toggles from 2 buttons (`设为副图 1`, `设为副图 2`) to a 2×2 grid of 4 multi-select toggle buttons (`副图 1`, `副图 2`, `副图 3`, `副图 4`), toggling membership in `config.subChartSlots[i]` while preserving order, plus the notice `"第 3、4 副图仅在竖屏单屏及大屏下显示"`.
  - Update `ChartIndicatorConfig.layoutRatioSummary()` to describe `0...4` sub-chart proportions accurately.
- **`SettingsChartIndicatorsSourceGuardTests.swift`**:
  - Register any newly extracted indicator UI file in `indicatorUIFilePaths` so `< 500` lines and `Binding(get:set:)` safety guards cover it too.

---

## 3. Contract Test Updates & New Test Inventory

### Existing Contract Tests Requiring Intentional Updates
1. `MainChartLayoutTests.swift`: update `dojiMinBody` expectation from `0.5` (`1/displayScale` @2x) to `1.0` (`1.0pt`).
2. `ChartIndicatorConfigTests.swift`: update assertions covering `subChart1 = .none` / `activeSubCharts` / `layoutRatioSummary()` to match `subChartSlots` (4 slots) and `0...4` ratio copy.
3. `IndicatorLegendLayoutTests.swift`: verify default `mainOrder` preserves existing item order, and add tests for custom `mainOrder` + 3/4 sub-chart legend rows.
4. `DynamicChartGeometryTests.swift`: preserve 0/1/2 split tests and `mainPlotFrame` safe-band zero-overlap tests; add 3/4 sub-chart split & `contentBottomY` tests.
5. `FusedTopBarUIKitTests.swift`: update `nonDrawingBodyTapFiresActivatePanel` to verify chart body tap cycles indicators and does **not** move `activePanel` / fire `onActivatePanel` in `TrainingView` wiring (while preserving `onActivatePanel` default parameter compatibility on `ChartContainerView`).

### New Pure Unit & UIKit Tests
- `ChartVisualPolishTests.swift`: `1.0pt` wick & doji, `0.75pt`/`0.85` crosshair constants, unified `candleWidth` & `1.0pt` min height across VOL and MACD `SubChartBarItem` builders.
- `SubChartCapacityPolicyTests.swift`: all `ChartDisplayLayoutContext` cases (`portraitSinglePane -> 4`, `ipadLargeScreen -> 4`, `portraitDualPane -> 2`, `iphoneLandscape -> 2`) and `isLargeScreen` precedence.
- `ChartIndicatorCycleStateTests.swift`: `N >= 2` main cycle, `N == 1` (`Ind1 <-> Naked`), `N == 0` no-op, `nakedMode` no-op, per-slot sub-chart cycling (no naked/overlay, `count <= 1` no-op), config edit reconciliation (`reconciled(for:)`), legacy `{subChart1, subChart2}` lossless JSON decode without `mainOrder`, `ChartTapZoneResolver` hit-testing.
- `CrosshairLayoutTests.swift` & `CrosshairSidebarContentTests.swift` additions: `IndicatorMapper.yToValue(_:)` round-trip, sliding into any visible sub-chart (0..3), gap/legend-band snapping without flicker, bottom time label on lowest sub-chart vs main chart (0 sub-charts), `formatSubChartValue` across VOL/OBV/KDJ/RSI/MACD/etc., and `CrosshairSidebarContent` top reading override preserving OHLC rows.
- UIKit tests (registered in `catalyst-uikit-baseline.txt` if needed): dual-pane synchronous indicator tap-cycling without altering `activePanel`, drawing-mode & crosshair-mode tap conflict exclusion, long-press & drag crosshair into sub-charts, single-pane 4 sub-charts vs dual-pane 2 sub-charts cap.

---

## 4. Risks & Invariants
1. **Crosshair coordinate clamping vs existing tests**: `CrosshairLayout.resolve(at:mapper:candles:frames:)` without `subCharts` or with `frames == nil` must pass every existing `CrosshairLayoutTests` case (half-open bounds, right-aligned snap, `Asia/Shanghai` formatting) and keep the main legend safe-band non-overlap invariant in `DynamicChartGeometryTests`.
2. **Cache correctness (`PanelIndicatorCache`)**: `PanelIndicatorCache.CacheKey` hashes `ChartIndicatorConfig`. Passing `engine.effectiveChartIndicatorConfig` to `snapshot(...)` ensures cycle changes hit/miss cleanly without showing stale series, while slicing `prefix(maxVisible)` only at render/legend time preserves math cache across single↔dual pane switches.
3. **Swift 6.1.2 concurrency & `Sources/` zero warnings**: All new public types must be `Equatable, Sendable`, and any `Binding(get:set:)` in indicator UI files must only capture local `let` bindings.
4. **Line budget (`< 500` lines)**: Extract subviews rather than bloating `ChartIndicatorsOverviewView.swift` or `SettingsChartIndicatorsView.swift`.
