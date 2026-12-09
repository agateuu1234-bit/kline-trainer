# D1.6.1 Design Specification — 横屏纵向空间极致优化与全屏看盘/画线细节打磨

**Date**: 2026-12-09  
**Baseline**: `origin/main` (`8ac0c75d`, includes D1.6 PR #278)  
**Target Branch**: `feat/d16-landscape-polish`  
**Status**: Draft for L2 Spec Review

---

## 1. Scope & Non-Goals

### 1.1 In Scope (5 Real-Device UX Improvements)
1. **§1.1 Landscape Vertical Chrome Compression**: Reclaim vertical space in landscape without triggering Home Indicator mis-swipes or button mis-taps, while keeping all 4 bottom bars strictly equal-height in landscape (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar` — zero mode-switch jitter).
2. **§1.2 Single-Pane Top Bar Tap Symmetry (Portrait & Landscape Unified)**: Tapping anywhere on the single-pane top chrome (`SinglePanePeriodBar` empty areas, trailing `⤡` button, or main chart `legend.topBarRect`) directly returns to dual-pane mode, symmetric with dual-pane tap-to-zoom, without interfering with period chip taps, `handleLegendPan` horizontal legend scrolling, `DrawingShield` blocking in drawing mode, or 1-period Toast alerts.
3. **§1.3 Enlarged Landscape Single-Pane Drawing Loupe**: Substantially enlarge the drawing loupe **only** in landscape single-pane mode (height ≥ 2× old `110pt`, width increased to `356–380pt` on iPhone 15 / 15 Pro Max within deadband safety limits) while leaving portrait single-pane and dual-pane opposite-side loupes unchanged, preserving 20pt hysteresis dodging and `DrawingStylePanel` suppression.
4. **§1.4 Landscape Bottom Bar Price Placement**: Move `下单价 ¥ ...` out of center `ZStack` overlay into `HStack` directly adjacent to the action button group in `LandscapeSymmetricBottomBar` (left of `买入` in right-handed mode, right of `持有/观察` in left-handed mode), applied uniformly to both `TradeActionBar` and `ReviewControlBar`.
5. **§1.5 Landscape Single-Pane 3–4 Sub-Chart Capacity & Readability**: Unlock `SubChartCapacityPolicy.maxVisibleSubCharts` to `4` in `compactPhone` + `.landscape` + `.single` (keeping `.dual` at `2`), and fix `SubChartAxisLayout` & `AxisGridLayout` so 3–4 sub-charts render with zero title loss, zero label clipping/overlap, valid crosshair readings, and working tap-to-cycle across slots 0–3.

### 1.2 Non-Goals & Preserved Invariants
- **Do NOT touch**: `backend/`, `CONTRACT_VERSION`, frozen contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`), iPad targets, or existing portrait layout heights (`BottomBarMetrics.height == 43`, `SinglePanePeriodBarMetrics.height == 30`).
- **Blind-test & Financial Invariants**: Top bar continues displaying `TrainingTopBarContent.stockNameDisplay` (blind-test masked outside Review); `TradeConfirmGuard.apply` & `tradeStripStillValid` remain intact.

---

## 2. Detailed Design

### 2.1 Vertical Chrome Compression & Safe Area Budget (`§1.1`)

#### Root Causes & Design
1. **Ghost `NavigationStack` Top Bar (~32pt) & Status Bar**:
   - `AppRootView` pushes `TrainingView` inside `NavigationStack` with `.navigationBarBackButtonHidden(true)` but previously omitted `.toolbar(..., for: .navigationBar)`. In compact landscape, the hidden-back-button navigation bar still reserves ~`32pt` at the top of the container.
   - **Fix**: Apply `.toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)` and `.statusBarHidden(layoutConfig.isCompactLandscape)` on `TrainingView`'s root container. Portrait navigation chrome remains unchanged.
2. **Compact Landscape Top Bar (`40pt → 34pt`)**:
   - Update `TrainingLayoutConfiguration.compactLandscapeTopBarHeight` from `40` to `34`.
   - Inside `TrainingCompactLandscapeTopBar`, metrics occupy ~`23pt` (`8.5pt` label + `10.5pt` value); use `frame(minHeight: 32)` / `frame(width: 34, height: 32)` for action targets and `.controlSize(.mini)` (or compact horizontal/vertical padding) for `↩ 竖屏` so all controls sit comfortably inside `34pt` without clipping or horizontal overflow across `667–932pt` widths.
3. **Single-Pane Period Bar (`28pt → 24pt`)**:
   - Update `SinglePanePeriodBarMetrics.compactLandscapeHeight` from `28` to `24` (matches dual-pane fused bar height `24pt`; portrait `SinglePanePeriodBarMetrics.height == 30` is untouched).
   - Adjust compact chip `.padding(.vertical, isCompactBar ? 2 : 4)` and font `11pt` with expand/collapse button frame height matching `barHeight` (`24pt`).
4. **Compact Landscape Bottom Bar (`43pt → 36pt`) & Home Indicator Safe Inset (`21pt → 11pt`)**:
   - Add `BottomBarMetrics.compactLandscapeHeight: CGFloat = 36` and `BottomBarMetrics.height(isCompactLandscape: Bool) -> CGFloat` (`36` vs portrait `43`). Mirror `compactLandscapeBottomBarHeight = BottomBarMetrics.compactLandscapeHeight` and `bottomBarHeight(isCompactLandscape:)` in `TrainingLayoutConfiguration`.
   - Portrait `BottomBarMetrics.height == 43` stays unchanged for all portrait callers.
   - Keep `.controlSize(.regular)` (~`31pt` intrinsic button height) inside all 4 landscape bottom bars (`TradeActionBar`, `ReviewControlBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`), reducing `.padding(.vertical, 6)` → `.padding(.vertical, isCompactLandscape ? 2 : 6)`. **Button hit height is preserved (~31–32pt)** with zero shrinkage or mis-tap risk.
   - Ignore `.bottom` container safe area on `TrainingView`'s `VStack` in compact landscape only: `.ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])`.
   - Compute `TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: CGFloat) -> CGFloat = min(max(0, safeBottom.isFinite ? safeBottom : 0), 11)` (with `maxBottomSafeInset = 11`). Apply `bottomSafeInset` via `.padding(.bottom, bottomSafeInset)` *inside* each bottom bar's `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])`, so all 4 bars remain strictly equal height (`36 + bottomSafeInset`):
     - On Face ID iPhones (`safeBottom = 21pt`), `bottomSafeInset = 11pt` (+ `2pt` inner padding → button bottom sits `13pt` above physical bezel, strictly above the ~5pt Home Indicator pill top edge while saving `10pt`).
     - On Home-button iPhones (SE, `safeBottom = 0pt`), `bottomSafeInset = 0pt` (total bottom bar height `36pt`).
   - Safe area fallback: `rootSafeAreaInsets` reader in `TrainingView` keeps `.ignoresSafeArea(.container, edges: .horizontal)` (so `.bottom` stays un-ignored and accurately reports `21pt`); if a first-frame/rotation transient reports `0`, fall back to `AppOrientationController.currentWindowBottomSafeAreaInset()`.
   - Update `DrawingSettingsPopover` bottom padding (`bottomBarTotalHeight + 8`, where `bottomBarTotalHeight = BottomBarMetrics.height(isCompactLandscape:) + landscapeBottomSafeInset`) and `DrawingTextInputBar` `bottomBarHeight` so overlays remain cleanly anchored right above the compact bottom bar.

#### Before / After Pixel Budget Table (Landscape Full-Height Container)
*(Columns below list **Container Chrome** inside Safe Area / Layout first, plus separate note for the hidden ~32pt NavigationBar gain.)*

| Metric (Landscape) | iPhone SE (`667×375`) Before → After | iPhone 15 (`852×393`) Before → After | iPhone 15 Pro Max (`932×430`) Before → After |
|---|---|---|---|
| System NavBar Inset (`NavigationStack`) | `~32pt → 0pt` (`-32pt`) | `~32pt → 0pt` (`-32pt`) | `~32pt → 0pt` (`-32pt`) |
| `TrainingCompactLandscapeTopBar` | `40pt → 34pt` (`-6pt`) | `40pt → 34pt` (`-6pt`) | `40pt → 34pt` (`-6pt`) |
| `SinglePanePeriodBar` (Single only) | `28pt → 24pt` (`-4pt`) | `28pt → 24pt` (`-4pt`) | `28pt → 24pt` (`-4pt`) |
| Bottom Bar Content Height | `43pt → 36pt` (`-7pt`) | `43pt → 36pt` (`-7pt`) | `43pt → 36pt` (`-7pt`) |
| Bottom Home Indicator Inset | `0pt → 0pt` (`0pt`) | `21pt → 11pt` (`-10pt`) | `21pt → 11pt` (`-10pt`) |
| **Dual-Pane Chart Height** *(excl. NavBar fix)* | `292pt → 305pt` (`+13pt`) | `289pt → 312pt` (`+23pt`) | `326pt → 349pt` (`+23pt`) |
| **Dual-Pane Chart Height** *(incl. NavBar fix)* | `~260pt → 305pt` (`+45pt`) | `~257pt → 312pt` (`+55pt`) | `~294pt → 349pt` (`+55pt`) |
| **Single-Pane Chart Height** *(excl. NavBar fix)* | `264pt → 281pt` (`+17pt`) | `261pt → 288pt` (`+27pt`) | `298pt → 325pt` (`+27pt`) |
| **Single-Pane Chart Height** *(incl. NavBar fix)* | `~232pt → 281pt` (`+49pt`) | `~229pt → 288pt` (`+59pt`) | `~266pt → 325pt` (`+59pt`) |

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
   - 1-period Toast behavior: `onTogglePane` invokes `TrainingView.handleTogglePane(for:)`, which preserves `engine.togglePaneMode` returning `.blockedSinglePeriod` + Toast display.

---

### 2.3 Enlarged Landscape Single-Pane Drawing Loupe (`§1.3`)

Scoped exclusively to `DrawingLoupeLayout.singlePaneLoupeFrame` when `isLandscapePanel = panelFrame.width > panelFrame.height`. **Portrait `singlePaneLoupeFrame` and dual-pane `loupeFrame` stay 100% unchanged.**

#### Exact Geometry Formula (Landscape Single-Pane)
- Constants: `horizontalInset = 6`, `bottomInset = 8`, `hysteresis = 20`, `fingerClearanceGap = 8`.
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

#### Resulting Landscape Single-Pane Loupe Dimensions
| Device (`panelFrame`) | Old Size | New Size (`W × H`) | Vertical Ratio (`H / panelH`) | Worst-Case Deadband Gap |
|---|---|---|---|---|
| iPhone SE (`667×281`) | `266 × 110` | **`299 × 220`** | `78.3%` (2.0× H) | `8.5pt` |
| iPhone 15 (`793×288`) | `300 × 110` | **`356 × 224`** | `77.8%` (2.04× H, +18.7% W) | `14.5pt` |
| iPhone 15 Pro Max (`873×325`) | `300 × 110` | **`380 × 253`** | `77.8%` (2.30× H, +26.7% W) | `30.5pt` |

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
   - Action group + spacing + price: Trade (`3×64 + 2×6 + 8 + ~110`) ≈ `322pt`; Review (`~190 + 8 + ~110`) ≈ `308pt`.
   - Controls cluster (`104` segmented + `6` + `~68` toggle) ≈ `178pt`.
   - Total minimum content width ≤ `508pt` (+24pt horizontal padding = `532pt`) vs `667pt` (SE) / `793pt` (iPhone 15) / `873pt` (Pro Max) → `135–341pt` spare width, **zero squeeze or overlap**.

---

### 2.5 Landscape Single-Pane 3–4 Sub-Charts & Readability (`§1.5`)

1. **Capacity Policy (`SubChartCapacityPolicy.swift`)**:
   - `.compactPhone` + `.landscape`:
     - `.single` → `fullCapacityMax` (`4`)
     - `.dual` → `phonePortraitDualOrLandscapeMax` (`2`)
   - `.compactPhone` + `.portrait` and `.largeTabletOrDesktop` keep existing values (`4` in portrait single, `2` in portrait dual, `4` on iPad/Catalyst).
2. **Sub-Chart Axis Label Bug Fixes (`SubChartAxisLayout.swift`)**:
   When 4 sub-charts are active on iPhone 15 / SE landscape (`frame.height = 42.15–43.2pt`, `subSafeBandHeight = 12pt`, `plotFrame.height = 30.15–31.2pt`):
   - **Bug A (`.vol`/`.atr`/`.obv` stale `+14` offset)**: Previously used `topY = frame.minY + 14` on `plotFrame` (legend band already subtracted), placing the 14pt label box at `minY + 28`, clipping/crowding bottom. Fix: `let labelHeight: CGFloat = 14`, `let minY = frame.minY + 1`, `let maxY = max(minY, frame.maxY - labelHeight - 1)`, `topY = min(frame.minY + 2, maxY)`.
   - **Bug B (`.macd` and reference-line labels bottom clipping & vertical overlap)**: Previously clamped to `frame.maxY - 10` (4pt bottom clip!) and drew all levels even if vertically closer than `14pt`.
     - Fix: clamp all label origins strictly to `[minY, maxY]` (`maxY = frame.maxY - 15`).
     - For multi-level reference types (`default`), filter out overlapping labels using `minSeparation = 14pt`: prioritize outer boundary levels first (`firstIndex`, then `lastIndex`, then remaining interior indices in ascending order), then restore original index order. Result: at tall heights (`100pt`), KDJ still emits all 3 `["20", "50", "80"]`; at compact `30–31pt` landscape height, KDJ cleanly emits outer bounds `["20", "80"]` with zero overlap and zero clipping!
3. **Main-Chart Price Ticks De-Overlap (`AxisGridLayout.swift`)**:
   - On 4 sub-charts at SE/iPhone 15 landscape, `mainPlotFrame.height ≈ 91–94pt`. `maxTicks = 6` × `16pt = 96pt > 94pt` can touch/overlap ticks.
   - Compute `effectiveMaxTicks = max(2, min(maxTicks, Int(floor(max(0, frame.height - 4) / 22))))` and pass into `niceTickValues(lo:hi:maxTicks:)`. Heights ≥ `136pt` preserve `maxTicks = 6` identically; `91–94pt` caps at `4` ticks cleanly spaced without touching.
4. **Crosshair & Tap-to-Cycle Readability Verification**:
   - Verify with 3 and 4 sub-charts at SE (`667×281`), iPhone 15 (`793×288`), and Pro Max (`873×325`): all sub-chart legend safe bands `>= 12pt` (titles rendered), zero axis overlap/clipping, `CrosshairLayout.resolve` / `resolveZone` resolves readings in sub-charts `0..3`, and `ChartTapZoneResolver` + `engine.cycleSubChartIndicator(configuredSlotIndex:)` cycles all slots `0..3`.

---

## 3. Verification Plan
1. **Host unit tests**: `swift test --package-path ios/Contracts` (pure metrics, bottom bar slot order, loupe geometry matrix across SE/15/ProMax + portrait/dual invariance, `SubChartCapacityPolicy`, `SubChartAxisLayout` & `AxisGridLayout` overlap/clipping invariants, `RenderStateBuilder` 3/4 sub-chart crosshair + tap-to-cycle).
2. **Mac Catalyst UIKit tests & Gate**: `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests` + `.github/scripts/catalyst-gate.test.sh` + `.github/scripts/catalyst-gate.sh` (updated `.github/scripts/catalyst-uikit-baseline.txt` & `catalyst-total-baseline.txt`, unique ASCII names on all new `#if canImport(UIKit)` tests, zero warnings in `Sources/`).
3. **iOS App target build**: `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`.
4. **CI & Real-Device Acceptance**: Push PR, wait for all GitHub CI checks green, and provide a non-programmer executable Chinese real-device acceptance checklist (iPhone 15 Pro Max focused).
