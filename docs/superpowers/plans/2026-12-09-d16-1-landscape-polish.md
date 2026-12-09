# D1.6.1 Implementation Plan — 横屏纵向空间极致优化与全屏看盘/画线细节打磨

**Date**: 2026-12-09  
**Spec**: `docs/superpowers/specs/2026-12-09-d16-1-landscape-polish-design.md` (L2 Spec Review R2: PASS)  
**Baseline**: `origin/main` (`8ac0c75d`, includes D1.6 PR #278)  
**Branch**: `feat/d16-landscape-polish`

---

## Global Constraints & Guardrails
- No edits to `backend/`, `CONTRACT_VERSION`, or frozen contract documents (`docs/governance/m01-*`, `m04-*`, `m05-*`).
- Preserve blind-test anti-spoiler (`TrainingTopBarContent.stockNameDisplay`) and financial guards (`TradeConfirmGuard.apply`, `tradeStripStillValid`).
- Preserve all portrait heights & behaviors (`BottomBarMetrics.height == 43`, `SinglePanePeriodBarMetrics.height == 30`, portrait navBar, portrait single-pane loupe, dual-pane opposite-side loupe).
- Zero warnings in `ios/Contracts/Sources/` (enforced by `.github/scripts/catalyst-gate.sh` G4).
- All new `#if canImport(UIKit)` `@Test` names MUST include a unique ASCII identifier (e.g., `D1.6.1-1A`) so macOS `sort | uniq -d` never collides.
- Sync `.github/scripts/catalyst-uikit-baseline.txt` (via `python3 .github/scripts/uikit-expected-tests.py`) and `.github/scripts/catalyst-total-baseline.txt` cleanly.

---

## Task 1: Landscape Vertical Chrome Compression & Safe Area Parity (§1.1)

- **TDD First**:
  - Update `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift`:
    - Update `compactLandscapeResolvesHorizontalDualAxisAndCompactMetrics` for `topBarHeight == 34`, `singlePanePeriodBarHeight == 24`, `bottomBarHeight == 36`.
    - Add unit test checking `TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom:)` across `-5, 0, 8, 12, 21, 34, .nan, .infinity` (returns `0, 0, 8, 12, 12, 12, 0, 0`).
    - Under `#if canImport(UIKit)`, add test verifying `TrainingLayoutConfiguration.compactLandscapeBottomBarHeight == BottomBarMetrics.compactLandscapeHeight` and `BottomBarMetrics.height(isCompactLandscape: true) == 36`, `height(isCompactLandscape: false) == 43`.
  - Update `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`:
    - Extend `threeBottomBarsShareFixedHeightConstant` to assert ALL 4 bottom bars (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`) pin `BottomBarMetrics.height(isCompactLandscape:` for both portrait (`false`) and landscape (`true` / passed flag) height parity.
    - Add source guard test verifying `TrainingView.swift` applies `.toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)`, `.statusBarHidden(layoutConfig.isCompactLandscape)`, and `.ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])`.
  - Update `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift`:
    - Update `compactLandscapeTopBarFitsWidthAndFixedHeight` expectation from `40` → `34` (`TrainingLayoutConfiguration.compactLandscapeTopBarHeight`).
    - Update `landscapeSymmetricBottomBarsFitAndKeepFixedHeight` (`height == 36` when `bottomSafeInset == 0`, and `36 + 12 = 48` when `bottomSafeInset == 12`).
    - Add `#if canImport(UIKit)` test (`D1.6.1-1A`) asserting all 4 compact-landscape bottom bars (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`) measure identical height (`<= 0.5pt` tolerance) at widths `667, 734, 852, 932` with both `bottomSafeInset: 0` (`36pt`) and `bottomSafeInset: 12` (`48pt`).
  - Update `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift`:
    - Update `compactLandscapeSinglePaneChartFrameIdentical` period bar height parameter `28 → 24` and expected total frame height `313 → 309`.
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/BottomBarMetrics.swift`:
    - Add `static let compactLandscapeHeight: CGFloat = 36` and `static func height(isCompactLandscape: Bool) -> CGFloat { isCompactLandscape ? compactLandscapeHeight : height }`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift`:
    - Update `compactLandscapeTopBarHeight: CGFloat = 34`.
    - Add `compactLandscapeBottomBarHeight: CGFloat = 36`, `compactLandscapeMaxBottomSafeInset: CGFloat = 12`.
    - Add `public static func compactLandscapeBottomSafeInset(safeBottom: CGFloat) -> CGFloat` (`guard safeBottom.isFinite, safeBottom > 0 else { return 0 }; return min(safeBottom, compactLandscapeMaxBottomSafeInset)`).
    - Add `public static func bottomBarHeight(isCompactLandscape: Bool) -> CGFloat`.
    - Update `TrainingLayoutConfiguration.resolve` so `bottomBarHeight: bottomBarHeight(isCompactLandscape: isCompactLandscape)`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`:
    - Update `SinglePanePeriodBarMetrics.compactLandscapeHeight: CGFloat = 24`.
  - `ios/Contracts/Sources/KlineTrainerContracts/App/AppOrientationController.swift`:
    - Add `@MainActor public static func currentWindowBottomSafeAreaInset() -> CGFloat` under `#if canImport(UIKit) && !targetEnvironment(macCatalyst)` and `return 0` under `#else`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingCompactLandscapeTopBar.swift`:
    - Adjust internal button heights (`minHeight: 32`, icon buttons `frame(width: 34, height: 32)`), `.controlSize(.mini)` on `↩ 竖屏`, and keep `.frame(height: TrainingLayoutConfiguration.compactLandscapeTopBarHeight)` (`34pt`).
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`, `ReviewControlBar.swift`, `DrawingModeBar.swift`:
    - Add `bottomSafeInset: CGFloat = 0` to `TradeActionBar`, `LandscapeSymmetricBottomBar`, `ReviewControlBar`, `DrawingBottomBar`, and `PolylineDraftBottomBar`, and `isCompactLandscape: Bool = false` to `DrawingBottomBar` & `PolylineDraftBottomBar`.
    - All 4 bars apply `.padding(.vertical, isCompactLandscape ? 2 : 6)`, `.frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))`, `.padding(.bottom, max(0, bottomSafeInset))` BEFORE `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift`:
    - Add `var bottomBarTotalHeight: CGFloat = BottomBarMetrics.height` and replace `.padding(.bottom, BottomBarMetrics.height + 8)` with `.padding(.bottom, bottomBarTotalHeight + 8)`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`:
    - Compute `landscapeBottomSafeInset`: `layoutConfig.isCompactLandscape ? TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: rootSafeAreaInsets.bottom > 0 ? rootSafeAreaInsets.bottom : AppOrientationController.currentWindowBottomSafeAreaInset()) : 0`.
    - Compute `effectiveBottomBarHeight = BottomBarMetrics.height(isCompactLandscape: layoutConfig.isCompactLandscape) + landscapeBottomSafeInset`.
    - Pass `isCompactLandscape` and `bottomSafeInset: landscapeBottomSafeInset` to all 4 bottom bars, pass `bottomBarTotalHeight: effectiveBottomBarHeight` to `DrawingSettingsPopover`, and pass `bottomBarHeight: effectiveBottomBarHeight` via `ChartPanelsContainer` to `DrawingTextInputBar`.
    - Apply `.ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])`, `.toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)`, and `.statusBarHidden(layoutConfig.isCompactLandscape)` on root `VStack(spacing: 0)`.
- **Verification**: `swift test --package-path ios/Contracts --filter "TrainingLayoutMetricsTests|TrainingViewShellSourceGuardTests"`.

---

## Task 2: Single-Pane Top Bar Tap Symmetry Across Portrait & Landscape (§1.2)

- **TDD First**:
  - Update `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendFusedTopBarTests.swift`:
    - Update `legendOnlyTopBarStyle` (`:105`) so non-empty `.legendOnly` asserts `band.topBarRect == band.hitRect` (while `emptyBand.topBarRect == .zero` remains unchanged).
  - Add host tests in `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`:
    - `.legendOnly` with non-empty items sets `topBarRect == hitRect` (full width × `safeBandHeight`), whereas `.legacyTrailingPeriod` keeps `topBarRect == .zero`, and empty items keep `topBarRect == .zero`.
  - Add source-guard test in `TrainingViewShellSourceGuardTests.swift` confirming `SinglePanePeriodBar.swift` attaches empty-area tap return (`Color.clear.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)`, `ScrollView` `.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)`) plus inner chip-group `.onTapGesture {}` seam absorber.
  - Update and extend `ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift`:
    - Update `singlePaneLegendOnlyAndVerticalSwipeGate` to expect `legend.topBarRect == legend.mainHitRect` and tapping it toggles back to dual (`toggled == true`), while keeping `handleLegendPan` horizontal legend scrolling and vertical period swipe active.
    - Add UIKit test `singlePaneLegendTapRespectsDrawingShieldAndTogglesWhenUnshielded_D161_2A` verifying:
      - In `.single(.upper)` drawing mode with `session.shield[0] == .pending` or `.rect` covering `legend.topBarRect`, `handleTapForTesting` on `legend.topBarRect` does NOT toggle pane AND `handleSinglePanForTesting` does NOT scroll legend.
      - When `session.shield[0] == .unshielded` (and no `textInputShields[0]` hit), `handleTapForTesting` on `legend.topBarRect` toggles pane (`toggled == true`).
    - Add host/engine test verifying 1-period training set `handleTogglePane` continues returning `.stayedSingleOnlyOnePeriod` and does not exit single-pane.
    - *(Note: On single-pane `topBarRect` taps, `ChartGestureArbiter` returns on `onHandleLegendTap` before `.noop` panel activation `onNonDrawingTap`, which is safe because single-pane only has one panel.)*
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`:
    - Wrap `HStack(spacing: 6)` in `ZStack` with sibling `Color.clear.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)` behind it.
    - Add `.contentShape(Rectangle()).onTapGesture {}` on inner chip `HStack(spacing: 4)` and `.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)` on `ScrollView(.horizontal, showsIndicators: false)`.
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout+Wrapping.swift`:
    - Add `exposesTopBarRect: Bool = false` parameter to `resolveLegacyMainBand(...)`, passing `exposesTopBarRect: topBarStyle == .legendOnly` from `resolveMainBand(...)`. When `exposesTopBarRect && !items.isEmpty`, pass `topBarRect: hitRect`.
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+Legend.swift`:
    - Add private `isPointShieldedInDrawingMode(_ point: CGPoint) -> Bool` checking `engine?.drawingSession.drawingModeActive`, `session.shield[panelIndex]` (`.pending` / `.rect`), and `session.textInputShields[panelIndex]`.
    - Update `handleLegendTap` to return `false` when `isPointShieldedInDrawingMode(point)` is true, and allow `(view.showsFusedTopBar || view.paneDisplayMode != .dual)` with `onTogglePane != nil` and `legend.topBarRect.contains(point)` to invoke `onTogglePane?()` and return `true`.
    - Update `handleLegendPan` `.began` branch to return `false` when `isPointShieldedInDrawingMode(point)` is true.
- **Verification**: `swift test --package-path ios/Contracts --filter "IndicatorLegendFusedTopBarTests|IndicatorLegendLayoutTests|TrainingViewShellSourceGuardTests"`.

---

## Task 3: Enlarged Landscape Single-Pane Drawing Loupe (§1.3)

- **TDD First**:
  - Update & expand `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeSinglePaneTests.swift`:
    - Update `landscapeSinglePaneLoupeBoundsAndHysteresis` (`width <= 300` → deadband-safe enlarged bounds: `width >= 240 && width <= 380`, `height >= 220`, `panelFrame.contains(frame)`, zero overlap at `midX + 10` and `midX + 19` deadband edges, hysteresis flip at `midX ± 21`).
    - Add device-matrix tests covering SE (`667×281` → `299×220`), iPhone 15 (`793×287` → `356×223`), and iPhone 15 Pro Max (`873×324` → `380×252`), verifying height ≥ `2×` old `110pt`, zero overlap with left/right fingers AND deadband edge fingers, plus invariance tests confirming portrait `singlePaneLoupeFrame` (`390×600`) and dual-pane `DrawingLoupeLayout.loupeFrame` remain unchanged.
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+SinglePane.swift`:
    - Keep `isLandscapePanel == false` (portrait) branch 100% unchanged.
    - When `isLandscapePanel == true`:
      - Compute `hysteresis = 20`, `fingerGap = 8`, `deadbandSafeMaxWidth = floor(panelFrame.width * 0.5 - horizontalInset - hysteresis - fingerGap)`, `landscapeWidthCap = min(maxWidth, max(0, deadbandSafeMaxWidth))`, `landscapePreferredWidth = min(max(150, floor(panelFrame.width * 0.45)), 380)`, and `loupeWidth = landscapeWidthCap > 0 ? min(landscapePreferredWidth, landscapeWidthCap) : min(landscapePreferredWidth, maxWidth)`.
      - Compute `loupeHeight = min(max(220, floor(panelFrame.height * 0.78)), min(340, max(0, availableVertical)))`.
- **Verification**: `swift test --package-path ios/Contracts --filter DrawingLoupeSinglePaneTests`.

---

## Task 4: Landscape Bottom Bar Price Adjacent to Action Buttons (§1.4)

- **TDD First**:
  - Extend `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift`:
    - Test `LandscapeHandedness.rightHanded.bottomBarSlotOrder == [.controls, .price, .actions]` and `.leftHanded.bottomBarSlotOrder == [.actions, .price, .controls]`.
  - Extend `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`:
    - Assert `TradeActionBar.swift` (`LandscapeSymmetricBottomBar`) does not overlay `priceLabel` via `ZStack` and renders `priceView` adjacent inside the action `HStack` for both `.rightHanded` and `.leftHanded`.
  - Extend `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift` (`D1.6.1-4A`):
    - Verify `TradeActionBar` and `ReviewControlBar` fit without clipping or horizontal overflow across `667, 734, 852, 932` widths in both `.dual` and `.single(.upper)` pane modes and both `.rightHanded` / `.leftHanded` handedness modes.
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift`:
    - Add `public enum LandscapeBottomBarSlot: Equatable, Sendable { case controls, price, actions }` and `public extension LandscapeHandedness { var bottomBarSlotOrder: [LandscapeBottomBarSlot] }`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`:
    - Refactor `LandscapeSymmetricBottomBar` from `ZStack` to a single `HStack(spacing: 8)`:
      - `.rightHanded`: `selectorAndToggle()`, `Spacer(minLength: 8)`, `HStack(spacing: 8) { priceView; actionButtons() }`.
      - `.leftHanded`: `HStack(spacing: 8) { actionButtons(); priceView }`, `Spacer(minLength: 8)`, `selectorAndToggle()`.
    - Ensure `priceView` uses `.fixedSize(horizontal: true, vertical: false)`, `.lineLimit(1)`, `.allowsHitTesting(false)`.
- **Verification**: `swift test --package-path ios/Contracts --filter "TrainingLayoutMetricsTests|TrainingViewShellSourceGuardTests"`.

---

## Task 5: Landscape Single-Pane 3–4 Sub-Charts & Axis Readability (§1.5)

- **TDD First**:
  - Update existing capacity tests:
    - `ios/Contracts/Tests/KlineTrainerContractsTests/Geometry/SubChartCapacityPolicyTests.swift`: `.compactPhone` + `.landscape` + `.single` → `4`, `.dual` → `2`.
    - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift`: rename/update `subChartCapacity` test so `.single(.upper)` & `.single(.lower)` in compact landscape return `4` while `.dual` returns `2`.
    - `ios/Contracts/Tests/KlineTrainerContractsTests/App/LandscapeOrientationWiringSourceGuardTests.swift`: update `.single(.upper)` landscape assertion from `2` → `4` while keeping `.dual == 2`.
  - Add new host readability & interaction tests:
    - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/AxisGridLayoutTests.swift`: assert `priceTicks` at compact main height `91pt` (`4` sub-charts on SE/iPhone 15 landscape) emits zero vertically overlapping price labels while heights `>= 136pt` preserve up to `6` ticks.
    - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`:
      - Add landscape single-pane 3-sub-chart and 4-sub-chart tests at SE (`667×281`), iPhone 15 (`793×287`), and Pro Max (`873×324`) bounds verifying:
        - `subCharts.count` matches 3 / 4 (`maxVisibleSubCharts == 4` vs `.dual == 2`).
        - Every sub-chart satisfies `subSafeBandHeight >= 12` and `plotFrame.height > 16`.
        - Every `SubChartAxisLabel` across `.vol`, `.macd`, `.kdj`, `.rsi`, `.cci`, `.atr`, `.obv` satisfies `position.y >= plotFrame.minY`, `position.y + 14 <= plotFrame.maxY`, and pairwise separation `>= 14pt` (zero clipping, zero overlap; tall `100pt` frame still emits KDJ `["20", "50", "80"]`).
        - `CrosshairLayout.resolve(at:mapper:candles:frames:)` returns non-nil `CrosshairResolved` with `resolved.hoverZone` matching `.subChart(slotIndex: i, ...)` and non-empty `resolved.cursorReadingText` when probing inside each of sub-charts `0, 1, 2, 3`.
        - `ChartTapZoneResolver.resolve` resolves `.subChart(slotIndex: 0..3)` and `engine.cycleSubChartIndicator(configuredSlotIndex:)` advances all 4 slots.
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/Geometry/SubChartCapacityPolicy.swift`:
    - Under `.compactPhone` → `.landscape`, switch on `paneMode`: `.single` returns `fullCapacityMax` (`4`), `.dual` returns `phonePortraitDualOrLandscapeMax` (`2`).
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift`:
    - Define `labelHeight: CGFloat = 14`, `minY = frame.minY + 1`, `maxY = max(minY, frame.maxY - labelHeight - 1)`.
    - `.vol`, `.atr`, `.obv`: `topY = min(frame.minY + 2, maxY)`.
    - `.macd`: `clampedY = max(minY, min(maxY, zeroY - labelHeight * 0.5))`.
    - `default` (reference-line indicators): clamp each `(line.y - labelHeight * 0.5)` into `[minY, maxY]` and run `filterOverlappingReferenceLabels(_:minSeparation: 14)` prioritizing outer bounds (`0`, `count - 1`) before interior levels, returning survivors in original order.
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift`:
    - In `priceTicks(mapper:)`, compute `effectiveMaxTicks = max(2, min(maxTicks, Int(floor(max(0, frame.height - 4) / 22))))` and pass `maxTicks: effectiveMaxTicks` into `niceTickValues(lo:hi:maxTicks:)`.
- **Verification**: `swift test --package-path ios/Contracts --filter "SubChartCapacityPolicyTests|TrainingLayoutMetricsTests|LandscapeOrientationWiringSourceGuardTests|AxisGridLayoutTests|RenderStateBuilderIndicatorTests"`.

---

## Task 6: Baselines Sync, Full Local Verification & Review Gates
1. Regenerate `.github/scripts/catalyst-uikit-baseline.txt` with `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` and verify `sort | uniq -d` is empty.
2. Run all 5 local verification commands:
   - `swift test --package-path ios/Contracts`
   - `rm -rf /tmp/catalyst.xcresult && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log` (inside `ios/Contracts`, matching `.github/workflows/catalyst-build.yml` and `.github/scripts/catalyst-result-tests.sh`'s default `/tmp/catalyst.xcresult` bundle path)
   - Update `.github/scripts/catalyst-total-baseline.txt` to exact observed swift-testing total count if delta exceeded; re-run Catalyst test + gate if changed
   - `bash .github/scripts/catalyst-gate.test.sh`
   - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (reads `/tmp/catalyst.xcresult`)
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
3. Run L2 Independent Pre-PR Review (`origin/main..HEAD`), fix any blockers, re-verify, record `FINAL_SHA`.
4. Push `feat/d16-landscape-polish`, open PR, monitor all GitHub CI checks to green, and deliver Chinese real-device acceptance checklist.

---

## Review Focus (for L2 Plan Review)
1. Does every existing test in §3.1 of the Spec have a concrete update step before implementation?
2. Are all overlay offsets (`DrawingSettingsPopover`, `DrawingTextInputBar`) and safe-area transient fallbacks (`AppOrientationController.currentWindowBottomSafeAreaInset()`) wired end-to-end without leaving stale `BottomBarMetrics.height` assumptions?
3. Are `DrawingBottomBar` and `PolylineDraftBottomBar` signature additions backward-compatible or cleanly updated across all call sites?
4. Do all UIKit test additions use unique ASCII identifiers to pass `catalyst-gate.sh` G8?

---

## Independent Plan Review Record

```text
Review: Plan Review — docs/superpowers/plans/2026-12-09-d16-1-landscape-polish.md (0af61894)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go / glm-5.3 (tools: grep, read)
Reason: Execution plan covering layout constants, safe-area wiring, gesture routing, loupe geometry, sub-chart axis layout, and Catalyst gate compliance.
Outcome: PASS (R2 after fixing R1 Major 1-2, Minor 3-5, Suggestion 6-7)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

