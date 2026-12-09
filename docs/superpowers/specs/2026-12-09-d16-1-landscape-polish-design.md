# D1.6.1 Design Specification — 横屏纵向空间极致优化与全屏看盘/画线细节打磨

**Date**: 2026-12-09  
**Baseline**: `origin/main` (`8ac0c75d`, includes D1.6 PR #278)  
**Target Branch**: `feat/d16-landscape-polish`  
**Status**: Revised for L2 Spec Review R2 (addressing R1 F1–F8)

---

## 1. Scope & Non-Goals

### 1.1 In Scope (5 Real-Device UX Improvements)
1. **§1.1 Landscape Vertical Chrome Compression**: Reclaim vertical space in landscape without triggering Home Indicator mis-swipes or button mis-taps, while keeping all 4 bottom bars strictly equal-height in landscape (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar` — zero mode-switch jitter).
2. **§1.2 Single-Pane Top Bar Tap Symmetry (Portrait & Landscape Unified)**: Tapping anywhere on the single-pane top chrome (`SinglePanePeriodBar` empty areas, trailing `⤡` button, or main chart `legend.topBarRect`) directly returns to dual-pane mode, symmetric with dual-pane tap-to-zoom, without interfering with period chip taps, `handleLegendPan` horizontal legend scrolling, `DrawingShield` blocking in drawing mode, or 1-period Toast alerts.
3. **§1.3 Enlarged Landscape Single-Pane Drawing Loupe**: Substantially enlarge the drawing loupe **only** in landscape single-pane mode (height ≥ 2× old `110pt`, width enlarged up to the deadband-safe cap: `+12.4%` on SE `299pt`, `+18.7%` on iPhone 15 `356pt`, `+26.7%` on Pro Max `380pt`) while leaving portrait single-pane and dual-pane loupes unchanged, preserving 20pt hysteresis dodging and `DrawingStylePanel` suppression.
4. **§1.4 Landscape Bottom Bar Price Placement**: Move `下单价 ¥ ...` out of center `ZStack` overlay into `HStack` directly adjacent to the action button group in `LandscapeSymmetricBottomBar` (left of `买入` in right-handed mode, right of `持有/观察` in left-handed mode), applied uniformly to both `TradeActionBar` and `ReviewControlBar`.
5. **§1.5 Landscape Single-Pane 3–4 Sub-Chart Capacity & Readability**: Unlock `SubChartCapacityPolicy.maxVisibleSubCharts` to `4` for `compactPhone` + `.landscape` + `.single` (keeping `.dual` at `2`), and fix `SubChartAxisLayout` & `AxisGridLayout` so 3–4 sub-charts render with zero title loss, zero label clipping/overlap, valid crosshair readings, and working tap-to-cycle across slots 0–3.

### 1.2 Non-Goals & Preserved Invariants
- **Do NOT touch**: `backend/`, `CONTRACT_VERSION`, frozen contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`), iPad targets, or existing portrait layout heights (`BottomBarMetrics.height == 43`, `SinglePanePeriodBarMetrics.height == 30`).
- **Blind-test & Financial Invariants**: Top bar continues displaying `TrainingTopBarContent.stockNameDisplay` (blind-test masked outside Review); `TradeConfirmGuard.apply` & `tradeStripStillValid` remain intact.

---

## 2. Detailed Design

### 2.1 Vertical Chrome Compression & Safe Area Budget (`§1.1`)

#### Root Causes & Design
1. **Ghost `NavigationStack` Top Bar (~32pt) & Status Bar**:
   - `AppRootView` pushes `TrainingView` inside `NavigationStack` with `.navigationBarBackButtonHidden(true)` (`AppRootView.swift:177`) without `.toolbar(..., for: .navigationBar)`. In compact landscape, the hidden-back-button navigation bar still reserves ~`32pt` at the top of the container.
   - **Fix**: Apply `.toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)` and `.statusBarHidden(layoutConfig.isCompactLandscape)` on `TrainingView`'s root container. Portrait navigation chrome remains unchanged.
2. **Compact Landscape Top Bar (`40pt → 34pt`)**:
   - Update `TrainingLayoutConfiguration.compactLandscapeTopBarHeight` from `40` to `34`.
   - Inside `TrainingCompactLandscapeTopBar`, metrics occupy ~`23pt` (`8.5pt` label + `10.5pt` value). Action button hit targets shrink slightly from `minHeight: 36` (`frame(width: 36, height: 36)`) to `minHeight: 32` (`frame(width: 34, height: 32)`) and `↩ 竖屏` uses `.controlSize(.mini)` so all controls fit cleanly inside `34pt` without clipping across `667–932pt` widths. *(Tradeoff acknowledged: `36→32pt` is verified explicitly for reliable taps in real-device acceptance.)*
3. **Single-Pane Period Bar (`28pt → 24pt`)**:
   - Update `SinglePanePeriodBarMetrics.compactLandscapeHeight` from `28` to `24` (matches dual-pane fused bar height `24pt`; portrait `SinglePanePeriodBarMetrics.height == 30` is untouched). (`SinglePanePeriodBar.periodButton` already uses `11pt` font and `isCompactBar ? 2 : 4` vertical padding; only the `28→24` constant and expand/collapse button height `barHeight` change.)
4. **Compact Landscape Bottom Bar (`43pt → 36pt`) & Home Indicator Safe Inset (`21pt → 12pt`)**:
   - Add `BottomBarMetrics.compactLandscapeHeight: CGFloat = 36` and `BottomBarMetrics.height(isCompactLandscape: Bool) -> CGFloat` (`36` vs portrait `43`). Mirror `compactLandscapeBottomBarHeight = BottomBarMetrics.compactLandscapeHeight` and `bottomBarHeight(isCompactLandscape:)` in `TrainingLayoutConfiguration`.
   - Portrait `BottomBarMetrics.height == 43` stays unchanged for all portrait callers.
   - Keep `.controlSize(.regular)` (~`31pt` intrinsic button height) inside all 4 landscape bottom bars (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`), reducing `.padding(.vertical, 6)` → `.padding(.vertical, isCompactLandscape ? 2 : 6)`. **Button hit height is preserved (~31–32pt)** with zero shrinkage.
   - Ignore `.bottom` container safe area on `TrainingView`'s `VStack` in compact landscape only: `.ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])`.
   - Compute `TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: CGFloat) -> CGFloat = min(max(0, safeBottom.isFinite ? safeBottom : 0), 12)` (with `compactLandscapeMaxBottomSafeInset: CGFloat = 12`). Apply `bottomSafeInset` via `.padding(.bottom, bottomSafeInset)` *inside* each bottom bar's `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])`, so all 4 bars remain strictly equal height (`36 + bottomSafeInset`):
     - On Face ID iPhones (`safeBottom = 21pt`), the landscape Home Indicator pill sits ~`8pt` from the bezel (~`5pt` tall, top edge at ~`13pt`). With `bottomSafeInset = 12pt` + `2pt` inner padding, button bottoms sit at `14pt` above the physical bezel — **strictly above the ~13pt pill top edge** while reclaiming `9pt`. Real-device acceptance also explicitly tests upward-swipe tolerance vs `preferredScreenEdgesDeferringSystemGestures` if needed.
     - On Home-button iPhones (SE, `safeBottom = 0pt`), `bottomSafeInset = 0pt` (total bottom bar height `36pt`).
   - Safe area fallback: `rootSafeAreaInsets` reader in `TrainingView` keeps `.ignoresSafeArea(.container, edges: .horizontal)` (so `.bottom` stays un-ignored and accurately reports `21pt`); if a first-frame/rotation transient reports `0`, add and fall back to `@MainActor public static func currentWindowBottomSafeAreaInset() -> CGFloat` in `AppOrientationController` (mirroring `currentWindowHorizontalSafeAreaInsets()`, `#else return 0`).
   - Update `DrawingSettingsPopover` (`bottomBarTotalHeight: CGFloat = BottomBarMetrics.height`, `.padding(.bottom, bottomBarTotalHeight + 8)`) and `DrawingTextInputBar` `bottomBarHeight` (`BottomBarMetrics.height(isCompactLandscape:) + landscapeBottomSafeInset`) so overlays stay anchored cleanly above the compact bottom bar.

#### Before / After Pixel Budget Table (Landscape Full-Height Container)
| Metric (Landscape) | iPhone SE (`667×375`) Before → After | iPhone 15 (`852×393`) Before → After | iPhone 15 Pro Max (`932×430`) Before → After |
|---|---|---|---|
| System NavBar Inset (`NavigationStack`) | `~32pt → 0pt` (`-32pt`) | `~32pt → 0pt` (`-32pt`) | `~32pt → 0pt` (`-32pt`) |
| `TrainingCompactLandscapeTopBar` | `40pt → 34pt` (`-6pt`) | `40pt → 34pt` (`-6pt`) | `40pt → 34pt` (`-6pt`) |
| `SinglePanePeriodBar` (Single only) | `28pt → 24pt` (`-4pt`) | `28pt → 24pt` (`-4pt`) | `28pt → 24pt` (`-4pt`) |
| Bottom Bar Content Height | `43pt → 36pt` (`-7pt`) | `43pt → 36pt` (`-7pt`) | `43pt → 36pt` (`-7pt`) |
| Bottom Home Indicator Inset | `0pt → 0pt` (`0pt`) | `21pt → 12pt` (`-9pt`) | `21pt → 12pt` (`-9pt`) |
| **Dual-Pane Chart Height** *(excl. NavBar fix)* | `292pt → 305pt` (`+13pt`) | `289pt → 311pt` (`+22pt`) | `326pt → 348pt` (`+22pt`) |
| **Dual-Pane Chart Height** *(incl. NavBar fix)* | `~260pt → 305pt` (`+45pt`) | `~257pt → 311pt` (`+54pt`) | `~294pt → 348pt` (`+54pt`) |
| **Single-Pane Chart Height** *(excl. NavBar fix)* | `264pt → 281pt` (`+17pt`) | `261pt → 287pt` (`+26pt`) | `298pt → 324pt` (`+26pt`) |
| **Single-Pane Chart Height** *(incl. NavBar fix)* | `~232pt → 281pt` (`+49pt`) | `~229pt → 287pt` (`+58pt`) | `~266pt → 324pt` (`+58pt`) |

---

### 2.2 Single-Pane Top Bar Tap Symmetry (`§1.2`)

Unified across **both portrait and landscape** single-pane modes:
1. **`SinglePanePeriodBar.swift`**:
   - Wrap content in a `ZStack`: place a sibling `Color.clear.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)` behind the `HStack` so leading/trailing safe-area insets and trailing bar whitespace trigger `onReturnToDual`.
   - Attach `.contentShape(Rectangle()).onTapGesture(perform: onReturnToDual)` directly to `ScrollView(.horizontal, showsIndicators: false)` so empty space to the right of period chips also returns to dual-pane without swallowing horizontal scroll gestures or child chip `Button` taps.
   - Attach `.contentShape(Rectangle()).onTapGesture {}` to the inner chip `HStack(spacing: 4)` (inside the `ScrollView`) so missed taps in the 4pt gap between adjacent period chips are absorbed instead of unexpectedly closing single-pane.
   - Keep each period `Button` calling `onSelectPeriod(period)` and trailing `⤡` `Button` calling `onReturnToDual()`.
2. **`IndicatorLegendLayout+Wrapping.swift`**:
   - Pass `exposesTopBarRect: Bool = (topBarStyle == .legendOnly)` to `resolveLegacyMainBand`.
   - When `exposesTopBarRect && !items.isEmpty` (`singleBandHeight >= rowHeight`), set `topBarRect = hitRect` (full width × `singleBandHeight` across the single-pane legend strip). `.legacyTrailingPeriod` keeps `topBarRect = .zero`.
3. **`ChartContainerView+Legend.swift`**:
   - Add helper `isPointShieldedInDrawingMode(_ point: CGPoint) -> Bool`: when `engine.drawingSession.drawingModeActive`, check `session.shield[panelIndex]` (`.pending` rejects all, `.rect(r)` rejects `r.contains(point)`) and `session.textInputShields[panelIndex]` (`contains(point)`).
   - `handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool`:
     - If `isPointShieldedInDrawingMode(point)` → return `false` (`DrawingShield` always wins).
     - If `(view.showsFusedTopBar || view.paneDisplayMode != .dual)`, `onTogglePane != nil`, `legend.topBarRect.contains(point)` → call `onTogglePane?()` and return `true`.
   - `handleLegendPan(at point: CGPoint, ...)`: on `.began`, return `false` if `isPointShieldedInDrawingMode(point)` so a `.top`-docked `DrawingStylePanel` shield blocks legend pan as well as tap; normal horizontal legend scrolling continues when unshielded.
   - **Intentional behavior deltas**:
     - Tapping the single-pane legend band (`topBarRect`, ~`21pt` top strip) now returns to dual-pane instead of cycling main indicator (and consumes the tap before arbiter panel-activation callback `onNonDrawingTap`, which is already a no-op in single-pane; users still cycle main indicators anywhere in the main chart plot area below `legend.topBarRect`, preserving full `subChart` / `mainChart` tap cycling).
     - In drawing mode, unshielded taps inside `legend.topBarRect` return to dual-pane (symmetric with existing dual-pane fused bar behavior verified by `FusedTopBarUIKitTests.topBarTapTogglesPaneAndSuppressesDrawingAnchor`, where `returnToDualPane` re-arms drawing via `rearmDrawingAfterReturningToDual`).
   - 1-period Toast behavior: `onTogglePane` invokes `TrainingView.handleTogglePane(for:)`, which preserves `engine.togglePaneMode(for:)` returning `.stayedSingleOnlyOnePeriod` (`TrainingEngine.swift:18`, consumed at `TrainingView.swift:1078`) and displaying the existing Toast.

---

### 2.3 Enlarged Landscape Single-Pane Drawing Loupe (`§1.3`)

Scoped exclusively to `DrawingLoupeLayout.singlePaneLoupeFrame` when `isLandscapePanel = panelFrame.width > panelFrame.height`. **Portrait `singlePaneLoupeFrame` and dual-pane `loupeFrame` stay 100% unchanged.**

#### Exact Geometry Formula (Landscape Single-Pane)
- Constants (from `DrawingLoupeLayout`): `horizontalInset = 6`, `bottomInset = 3`, `hysteresis = 20`, `fingerClearanceGap = 8`.
- **Height**:
  ```swift
  let landscapePreferredHeight = max(220, floor(panelFrame.height * 0.78))
  let loupeHeight = min(landscapePreferredHeight, min(340, max(0, availableVertical)))
  ```
  Guarantees height ≥ `220pt` (≥ 2× old `110pt` floor) and stays inside `[topInset + 4, panelFrame.maxY - bottomInset]`.
- **Width (Deadband-Safe Cap)**:
  With `20pt` corner-flip hysteresis, when previous corner is `.topRight`, a finger stays in `.topRight` mode up to `midX + 20`. To guarantee the loupe never overlaps the finger even at the worst-case hysteresis boundary, `loupeWidth` is capped to leave at least `fingerClearanceGap (8pt)` from `midX - hysteresis` (and symmetrically `midX + hysteresis` for `.topLeft`):
  ```swift
  let deadbandSafeMaxWidth = floor(panelFrame.width * 0.5 - horizontalInset - hysteresis - fingerClearanceGap)
  let landscapeWidthCap = min(maxWidth, max(0, deadbandSafeMaxWidth))
  let landscapePreferredWidth = min(max(150, floor(panelFrame.width * 0.45)), 380)
  let loupeWidth = landscapeWidthCap > 0
      ? min(landscapePreferredWidth, landscapeWidthCap)
      : min(landscapePreferredWidth, maxWidth)
  ```
  *(Note: On 375pt-tall SE (`667pt` wide), the deadband-safe cap mathematically limits width to `299pt` (`+12.4%`) so the loupe never collides with a finger inside the `±20pt` deadband; iPhone 15 (`356pt`, `+18.7%`) and Pro Max (`380pt`, `+26.7%`) achieve the full width boost.)*

#### Resulting Landscape Single-Pane Loupe Dimensions
*(Per `TrainingLayoutConfiguration.chartHorizontalInsets`, landscape chart panels inset **only** the Dynamic Island edge by `59pt` and keep `0pt` on the opposite edge, so real chart frames are **`667×281` (SE)**, **`793×287` (iPhone 15)**, and **`873×324` (iPhone 15 Pro Max)**; `734×287` is additionally kept as a synthetic symmetric-inset test reference.)*

| Device / Fixture (`chartFrame`) | Old Size | New Size (`W × H`) | Vertical Ratio (`H / panelH`) | Worst-Case Deadband Gap |
|---|---|---|---|---|
| iPhone SE (`667×281`) | `266 × 110` | **`299 × 220`** | `78.3%` (2.00× H, `+12.4%` W) | `8.5pt` |
| Synthetic symmetric ref (`734×287`) | `293 × 110` | **`330 × 223`** | `77.7%` (2.03× H, `+12.6%` W) | `11.0pt` |
| iPhone 15 (`793×287`) | `300 × 110` | **`356 × 223`** | `77.7%` (2.03× H, `+18.7%` W) | `14.5pt` |
| iPhone 15 Pro Max (`873×324`) | `300 × 110` | **`380 × 252`** | `77.8%` (2.29× H, `+26.7%` W) | `30.5pt` |

Hysteresis (`±20pt`) and `TrainingView`'s `suppressStylePanelForLoupe` cooperation remain intact.

---

### 2.4 Landscape Bottom Bar Price Adjacent to Action Buttons (`§1.4`)

1. **Layout Change (`LandscapeSymmetricBottomBar` in `TradeActionBar.swift`)**:
   - Remove the `ZStack` centered price overlay and lay out a single unified `HStack(spacing: 8)`:
     - `.rightHanded`: `selectorAndToggle()`, `Spacer(minLength: 8)`, `HStack(spacing: 8) { priceView; actionButtons() }`
     - `.leftHanded`: `HStack(spacing: 8) { actionButtons(); priceView }`, `Spacer(minLength: 8)`, `selectorAndToggle()`
   - `priceView` uses `.fixedSize(horizontal: true, vertical: false)` + `.lineLimit(1)` + `.allowsHitTesting(false)`.
   - Automatically applies to both `TradeActionBar` and `ReviewControlBar`.
2. **Pure Testable Model (`TrainingLayoutMetrics.swift`)**:
   - Add `LandscapeBottomBarSlot: Equatable, Sendable { case controls, price, actions }` and `LandscapeHandedness.bottomBarSlotOrder: [LandscapeBottomBarSlot]`:
     - `.rightHanded` → `[.controls, .price, .actions]`
     - `.leftHanded` → `[.actions, .price, .controls]`
3. **Horizontal Width Budget Verification**:
   - Face ID iPhones report `59pt` safe area on **both** landscape edges (`932pt - 118pt = 814pt` Pro Max; `852pt - 118pt = 734pt` iPhone 15), and `LandscapeSymmetricBottomBar` applies `.padding(.leading, max(12, horizontalSafeLeading))` + `.padding(.trailing, max(12, horizontalSafeTrailing))` (`24pt` total inner margin on SE `667pt` → `643pt` inner width).
   - Action group + spacing + price: Trade (`3×64 + 2×6 + 8 + ~110`) ≈ `322pt`; Review (`~190 + 8 + ~110`) ≈ `308pt`.
   - Controls cluster (`104` segmented + `6` + `~68` toggle) ≈ `178pt`.
   - Total bar content width ≤ `508pt` (with `8pt` Spacer → `516pt`) vs usable inner width `643pt` (SE, `≥127pt` spare) / `734pt` (iPhone 15, `≥218pt` spare) / `814pt` (Pro Max, `≥298pt` spare) → **zero squeeze or overlap** across all devices.

---

### 2.5 Landscape Single-Pane 3–4 Sub-Charts & Readability (`§1.5`)

1. **Capacity Policy (`SubChartCapacityPolicy.swift`)**:
   - `.compactPhone` + `.landscape`:
     - `.single` → `fullCapacityMax` (`4`)
     - `.dual` → `phonePortraitDualOrLandscapeMax` (`2`)
   - `.compactPhone` + `.portrait` and `.largeTabletOrDesktop` keep existing values (`4` in portrait single, `2` in portrait dual, `4` on iPad/Catalyst).
2. **Sub-Chart Axis Label Bug Fixes (`SubChartAxisLayout.swift`)**:
   When 4 sub-charts are active on iPhone 15 / SE landscape (`frame.height = 42.15–43.05pt`, `subSafeBandHeight = 12pt`, `plotFrame.height = 30.15–31.05pt`):
   - **Bug A (`.vol`/`.atr`/`.obv` stale `+14` offset)**: Previously used `topY = frame.minY + 14` on `plotFrame` (legend band already subtracted), placing the 14pt label box at `minY + 28`, clipping/crowding bottom. Fix: `let labelHeight: CGFloat = 14`, `let minY = frame.minY + 1`, `let maxY = max(minY, frame.maxY - labelHeight - 1)`, `topY = min(frame.minY + 2, maxY)`.
   - **Bug B (`.macd` and reference-line labels bottom clipping & vertical overlap)**: Previously clamped to `frame.maxY - 10` (4pt bottom clip!) and drew all levels even if vertically closer than `14pt`.
     - Fix: clamp all label origins strictly to `[minY, maxY]` (`maxY = frame.maxY - 15`).
     - For multi-level reference types (`default`), filter out overlapping labels using `minSeparation = 14pt`: prioritize outer boundary levels first (`firstIndex`, then `lastIndex`, then remaining interior indices in ascending order), then restore original index order. Result: at tall heights (`100pt`), KDJ still emits all 3 `["20", "50", "80"]`; at compact `30–31pt` landscape height, KDJ cleanly emits outer bounds `["20", "80"]` with zero overlap and zero clipping.
3. **Main-Chart Price Ticks De-Overlap (`AxisGridLayout.swift`)**:
   - On 4 sub-charts at SE/iPhone 15 landscape, `mainPlotFrame.height ≈ 91–94pt`. `maxTicks = 6` × `16pt = 96pt > 94pt` can touch/overlap ticks.
   - Compute `effectiveMaxTicks = max(2, min(maxTicks, Int(floor(max(0, frame.height - 4) / 22))))` and pass into `niceTickValues(lo:hi:maxTicks:)`. Heights ≥ `136pt` preserve `maxTicks = 6` identically; `91–94pt` caps at `4` ticks cleanly spaced without touching.
4. **Crosshair & Tap-to-Cycle Readability Verification**:
   - Verify with 3 and 4 sub-charts at SE (`667×281`), iPhone 15 (`793×287`), and Pro Max (`873×324`): all sub-chart legend safe bands `>= 12pt` (titles rendered), zero axis overlap/clipping, `CrosshairLayout.resolve` / `resolveZone` resolves readings in sub-charts `0..3`, and `ChartTapZoneResolver` + `engine.cycleSubChartIndicator(configuredSlotIndex:)` cycles all slots `0..3`.

---

## 3. Existing Contract Tests to Update & Verification Plan

### 3.1 Existing Tests Updated Intentionally by D1.6.1
| File | Test Name | Old Expectation → New Expectation |
|---|---|---|
| `Render/FusedTopBarUIKitTests.swift` | `singlePaneLegendOnlyAndVerticalSwipeGate` (`:180`, `:199`) | `legend.topBarRect == .zero` / `toggled == false` → `legend.topBarRect == legend.mainHitRect` / tapping toggles to dual (`toggled == true`) |
| `Indicators/IndicatorLegendFusedTopBarTests.swift` | `legendOnlyTopBarStyle` (`:105`) | `.legendOnly` with non-empty items: `band.topBarRect == .zero` → `band.topBarRect == band.hitRect` (empty items remains `.zero`) |
| `Render/DrawingLayoutInvariantTests.swift` | `compactLandscapeSinglePaneChartFrameIdentical` (`:192-220`) | Update period bar fixture parameter `28 → 24` and expected height `313 → 309` to match production |
| `App/LandscapeOrientationWiringSourceGuardTests.swift` | `landscapeWindowBoundsCapSubChartsAtTwoEvenWhenSinglePaneWidthIsNarrowerThanHeight` (`:74-79`) | Rename / update `.single` assertion from `2` → `4` while keeping `.dual == 2` |
| `UI/TrainingLayoutMetricsTests.swift` | `compactLandscapeResolvesHorizontalDualAxisAndCompactMetrics` (`:35-37`) & `subChartCapacityCapsCompactLandscapeAtTwoAndRestoresFourInPortraitSinglePane` (`:74-76`) | Top bar `40→34`, period bar `28→24`, bottom bar `43→36`, single-landscape sub-chart capacity `2→4` (dual stays `2`) |
| `Geometry/SubChartCapacityPolicyTests.swift` | `landscapePhoneCapacity` (`:33-49`) | `.single == 4`, `.dual == 2` under `.compactPhone` + `.landscape` |
| `Drawing/DrawingLoupeSinglePaneTests.swift` | `landscapeSinglePaneLoupeBoundsAndHysteresis` (`:161`) | Update `width <= 300` check for `734pt`/`549pt` to assert deadband-safe enlarged bounds (`width >= 220`, `height >= 220`, `<= 380`, zero deadband finger overlap) |
| `Render/TrainingViewShellSourceGuardTests.swift` | `threeBottomBarsShareFixedHeightConstant` (`:54-65`) | Extend to verify ALL 4 bottom bars (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`) pin `BottomBarMetrics.height(isCompactLandscape:` AND verify `.toolbar(... .navigationBar)` / `.statusBarHidden(...)` in `TrainingView` |
| `Render/DrawingBottomBarHeightTests.swift` | `equalHeight_734`, `compactLandscapeTopBarFitsWidthAndFixedHeight`, `landscapeSymmetricBottomBarsFitAndKeepFixedHeight` | Update expected landscape heights (`topBar = 34`, `bottomBar = 36` / `36 + bottomSafeInset`), add 4-bar compact-landscape equal-height test (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`) |

### 3.2 Full Verification Matrix
1. **Host unit tests**: `swift test --package-path ios/Contracts` (pure metrics, bottom bar slot order, loupe geometry matrix across SE/15/ProMax + portrait/dual invariance, `SubChartCapacityPolicy`, `SubChartAxisLayout` & `AxisGridLayout` overlap/clipping invariants, `RenderStateBuilder` 3/4 sub-chart crosshair + tap-to-cycle).
2. **Mac Catalyst UIKit tests & Gate**: `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests` + `.github/scripts/catalyst-gate.test.sh` + `.github/scripts/catalyst-gate.sh` (updated `.github/scripts/catalyst-uikit-baseline.txt` & `catalyst-total-baseline.txt`, unique ASCII names on all new `#if canImport(UIKit)` tests, zero warnings in `Sources/`).
3. **iOS App target build**: `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`.
4. **CI & Real-Device Acceptance**: Push PR, wait for all GitHub CI checks green, and provide a non-programmer executable Chinese real-device acceptance checklist (iPhone 15 Pro Max focused, including Home Indicator upward-swipe A/B, top-bar 32pt tap reliability, single-pane legend-band tap return vs plot tap cycle, and 3/4 sub-charts crosshair + tap cycling).

---

## 4. Independent Spec Review Record

```text
Review: Spec Review — docs/superpowers/specs/2026-12-09-d16-1-landscape-polish-design.md (eb929cff)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go / glm-5.3 (tools: glob, grep, read)
Reason: Cross-module UI layout, gesture routing, drawing geometry, sub-chart axis layout, and test-contract impact.
Outcome: PASS (R2 after fixing R1 F1-F8; minor wording cleanups N1/N2 applied post-PASS)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

