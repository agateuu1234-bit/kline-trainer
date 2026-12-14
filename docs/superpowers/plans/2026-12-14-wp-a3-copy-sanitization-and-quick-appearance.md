# WP-A3 Implementation Plan: 两档文案脱敏与局内快捷外观切换弹窗

> **For agentic workers:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L2 — Deep`), `engineering-quality`, `verification-before-completion`, and `test-driven-development`.

**Goal:** Deliver `WP-A3` as a focused `P0-S` convergence package with two cohesive capabilities:
1. **Two-mode Copy Sanitization (`CopySanitizationMode` + `DisplayTextSanitizer`):** Add `.colorsOnly` (default, standard financial copy) and `.neutralTerms` (statistical report copy, **active ONLY when `skin != .normal`**), persist `copySanitizationMode` in `AppSettings` / `SettingsDAOImpl` / `InMemoryFakes`, expose the「界面术语风格」card + live preview linkage in `SettingsChartStyleView`, and wire sanitized terminology across Training/Review top bars, `TradeActionBar`, `TradeBox`, `TradeFeedback`, `CrosshairSidebarContent`, `ReviewControlBar`, `TrainingPeriodQuickSheet`, `DrawingSettingsPopover`, and `SettlementView`/`SettlementContent` while guaranteeing **100% verbatim zero-regression output whenever `skin == .normal`**.
2. **In-Session Quick Appearance Sheet (`TrainingAppearanceQuickSheet`):** Add a subtle appearance icon button (`paintpalette`) in Training and Review top bars (iPhone portrait, compact landscape, iPad wide; auto-hidden when `isDrawingActive == true`) that opens an adaptive quick sheet (`AdaptiveSheetKind.appearanceQuick`) to switch all 4 chart skins, 19 main glyph styles, 7 sub-chart styles, and 2 copy modes in real time via `ChartStyleSelectionController.shared(for:)` with direct `SettingsStore` persistence and **zero disruption** to viewport zoom/offset, drawings, crosshair state, or session progress.

**Baseline & Branch:** `origin/main @ fcf867c3` → `feat/wp-a3-copy-sanitization-and-quick-appearance`

---

## Global Constraints & Explicit Non-Goals

- **Strictly IN Scope:**
  1. `CopySanitizationMode` + `DisplayTextSanitizer` (Foundation-only, host-tested).
  2. `AppSettings.copySanitizationMode` persistence + `OptimisticCopySanitizationModeState` & `ChartStyleSelectionController` coalesced support + `SettingsCopySanitizationSection` in `SettingsChartStyleView` with preview sync.
  3. End-to-end wiring of `copySanitizationMode` across `TrainingEngine`, `TrainingSessionCoordinator+Epochs`, `KLineView`, `ChartContainerView`, `CrosshairSidebarContent`, `KLineView+Crosshair`, `TrainingTopBarContent`, `TrainingCompactLandscapeTopBar`, `TrainingView`, `TradeActionBar`, `TradeBoxContent`, `TradeBoxView`, `TradeFeedback`, `ReviewControlBar`, `TrainingPeriodQuickSheet`, `DrawingSettingsPopover`, `SettlementContent`, `SettlementView`, and `AppRootView`.
  4. `TrainingAppearanceQuickSheet` + `.appearanceQuick` in `AdaptiveLayoutPolicy` + top-bar entry button (auto-hidden in drawing mode) + zero-disruption guarantees.
- **Explicit Non-Goals (HARD RED LINES):**
  - ❌ NO boss key, NO `H` keyboard shortcut, NO top-bar double-tap quick switch.
  - ❌ DO NOT modify core geometry or color-ramp logic of the 19 main styles, 7 sub-chart styles, or 4 skins (`WP-A1/A1b/A2` delivered).
  - ❌ NO multi-period cross-pane synced crosshair (deferred to `WP-A4`).
- **Track 2 (`WP-B2`) Anti-Collision Boundary (Minimal Blast Radius):**
  - ❌ NEVER modify `backend/**`, `ios/Contracts/Sources/KlineTrainerContracts/Models.swift`, `CONTRACT_VERSION`, or `docs/governance/m01-schema-versioning-contract.md`.
  - ❌ NEVER modify `KLineRenderState.swift` or `RenderStateBuilder.swift` (route `copySanitizationMode` via `KLineView` + `ChartContainerView`, keeping `KLineRenderState.empty`, `RenderStateBuilderTests`, and 43 render-state test consumers untouched).
  - ❌ Put ALL new unit tests in **new standalone test files** (`DisplayTextSanitizerTests.swift`, `CopySanitizationPersistenceTests.swift`, `TrainingAppearanceQuickSheetTests.swift`); NEVER edit `ModelsTests.swift` or `RenderStateBuilderTests.swift`.
  - *(Note: `docs/superpowers/plans/` contains `2026-12-14-wp-b1-auth-core.md`; `WP-B2` edits Track-2 schema/backend/Models boundaries per master plan §1-4, with which this plan has zero overlapping files.)*
- **Platform, Lint & Neutral Copy:**
  - `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, **0 compiler warnings** in `ios/Contracts/Sources/`.
  - Neutral UI copy strictly enforced in `ios/Contracts/Sources/`: zero `"摸鱼"`, `"防偷窥"`, `"老板键"`, `"stealth"`, `"Stealth"` in any source string literals.
  - SwiftLint (`.swiftlint.yml`): `file_length <= 500`, `type_body_length <= 350`, `function_body_length <= 60`, `cyclomatic_complexity <= 10`, `line_length <= 140`, `function_parameter_count <= 6`, zero force unwrap (`!`).

---

## Architecture & Authoritative Copy Mapping

### 1. `CopySanitizationMode` (`ios/Contracts/Sources/KlineTrainerContracts/Theme/CopySanitizationMode.swift`)
- `import Foundation` only.
- `public enum CopySanitizationMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable`:
  - `case colorsOnly` (`"仅切换配色（标准术语）"`, shortName: `"标准术语"`) — default (`.default = .colorsOnly`).
  - `case neutralTerms` (`"统计报表术语"`, shortName: `"统计术语"`).
- `public static let normalSkinInactiveHint = "切换至商务/极客/墨水屏主题时生效"`
- `public func isNeutralTermsActive(for skin: AppChartSkin) -> Bool { self == .neutralTerms && skin != .normal }`
- `public static func decodeTolerant(from raw: String?) -> CopySanitizationMode`: decodes raw string (`"colorsOnly"`, `"neutralTerms"`) or JSON-quoted string (`"\"neutralTerms\""`), falling back losslessly to `.colorsOnly` on `nil`, empty, or unknown values.

### 2. `DisplayTextSanitizer` (`DisplayTextSanitizer.swift` + `DisplayTextSanitizer+Settlement.swift` if needed to keep every type/file `< 300` lines)
- `import Foundation` only.
- `public struct DisplayTextSanitizer: Equatable, Hashable, Sendable` initialized with `(skin: AppChartSkin = .default, mode: CopySanitizationMode = .default)`.
- `public var usesNeutralTerms: Bool { mode.isNeutralTermsActive(for: skin) }`.
- **Hard Invariant:** Whenever `!usesNeutralTerms` (always true when `skin == .normal`, or when `mode == .colorsOnly`), every property/method returns the **exact verbatim baseline string** from `origin/main` (including punctuation, spaces, `¥`, and unsigned Settlement P&L).

| Surface | Baseline (`.normal` or `.colorsOnly`) | `.neutralTerms` (when `skin != .normal`) |
|---|---|---|
| TopBar blind label (training) | `"训练标的 · 盲测"` | `"样本序列 · 盲测"` |
| TopBar review with `stockName`+`stockCode` | `"\(name)（\(code)）"` | `"\(name)（\(code)）"` *(review reveals target; blind training never leaks)* |
| TopBar metrics | `"总资金"`, `"成本/股"` (portrait/wide) / `"成本"` (compact), `"股数"`, `"仓位"`, `"本局盈亏"` (portrait/wide) / `"盈亏"` (compact) | `"累计值"`, `"基准值"`, `"份数"`, `"权重"`, `"净偏"` |
| TopBar capital / PnL currency | `"¥100,000"`, `"+¥1,234"` | `"100,000"`, `"+1,234"` *(same comma grouping & rounding)* |
| TopBar a11y (`clock` / end / exit) | `"本局周期"`, `"结束本局"`, `"结束复盘"` | `"当前周期"`, `"结束采样"`, `"结束回溯"` |
| `TrainingPeriodQuickSheet` | `"本局周期设置"`, `"已启用周期 · 仅本局生效"` | `"当前周期设置"`, `"已启用周期 · 仅当前生效"` |
| `DrawingSettingsPopover` | `"仅本局生效"` | `"仅当前生效"` |
| `TradeActionBar` | `"买入"`, `"卖出"`, `"持有"`, `"观察"`, `"下单价 ¥ X,XXX.XX"` | `"增配"`, `"减配"`, `"步进"`, `"观测"`, `"参考价 X,XXX.XX"` |
| `TradeBox` title / price | `"买入"` / `"卖出"`, `"现价 ¥X.XX"` (portrait) / `"¥X.XX"` (compact) | `"增配"` / `"减配"`, `"当前 X.XX"` / `"X.XX"` |
| `TradeBox` limit & tiers | `"可买 N 股"`, `"可卖 N 股"`, `"全仓"`, `"清仓"`, `"减100股"`, `"加100股"` | `"可增配 N 份"`, `"可释放 N 份"`, `"满配"`, `"归零"`, `"减100份"`, `"加100份"` |
| `TradeBox` estimate & confirm | `"预估 ¥ X"` / `"预估 —"`, `"买入 N 股"` / `"卖出 N 股"` | `"估算 X"` / `"估算 —"`, `"增配 N 份"` / `"减配 N 份"` |
| `TradeFeedback` (in-session `.trade` errors) | `"可用资金不足"`, `"持仓不足"`, `"股数非法"` *(via `AppError.userMessage`)* | `"可用额度不足"`, `"可释放份额不足"`, `"份数无效"` *(sanitized at `TradeFeedback` seam without modifying frozen `AppError.swift`)* |
| `CrosshairSidebarContent` rows | `"开"`, `"高"`, `"低"`, `"收"`, `"涨跌"`, `"涨跌幅"`, `"均价"`, `"成交量"`, `"成交额"` | `"起"`, `"峰"`, `"谷"`, `"终"`, `"变动"`, `"变幅"`, `"均值"`, `"频次"`, `"总额"` |
| `CrosshairSidebarContent` units | `"N 股"`, `"X.XX 亿"`, `"X.XX 万"`, `"N 元"` | `"N 份"`, `"X.XX 亿"`, `"X.XX 万"`, `"N"` |
| `ReviewControlBar` | `"下一根"`, `"快进到结尾"`, `"下单价 ¥ X.XX"` | `"下一节点"`, `"快进到结尾"`, `"参考价 X.XX"` |
| `Settlement` header / badges | `"本局结算"`, `"再次训练练习"`, `"盲测揭晓"`, `"本局标的与起始周期已揭晓"`, `"本局盈亏金额"` | `"周期汇总"`, `"再次采样练习"`, `"盲测归档"`, `"样本序列与起始区间已揭晓"`, `"本组净偏数值"` |
| `Settlement` replay notice banner | `"再次训练练习不修改首页总资金，也不计入历史战绩统计"` | `"再次采样练习不修改首页累计值，也不计入历史汇总统计"` |
| `Settlement` KPIs & subtitles | `"总收益率"` (`"跑赢本局起始资金"` / `"低于本局起始资金"` / `"未产生净收益波动"`), `"最大回撤"`, `"买入次数"` (`"建仓 / 加仓成交笔数"`), `"卖出次数"` (`"包含收盘强平结算"`), `"本局盈利"` / `"本局亏损"` / `"持平观望"` | `"总偏差率"` (`"高于本组起始基准"` / `"低于本组起始基准"` / `"未产生净偏波动"`), `"最大回落"`, `"增配次数"` (`"增配操作触发次数"`), `"减配次数"` (`"包含期末归零处理"`), `"正向偏移"` / `"负向偏移"` / `"持平状态"` |
| `Settlement` capital & basis | `"本局起始资金"`, `"结算后总资金"`, `"本局执行口径"`, `"推进进度"`, `"适用佣金"`, `"免 5"` / `"最低 5 元"`, `"共 N 根（已全部走完）"` / `"共 0 根"`, `"¥ X.XX"` | `"本组起始基准"`, `"汇总后累计值"`, `"本组执行口径"`, `"样本进度"`, `"折算费率"`, `"无下限"` / `"最低 5.00"`, `"共 N 项（已全部走完）"` / `"共 0 项"`, `"X.XX"` |

*Note on numerical precision & unsigned Settlement P&L:* All numeric formatters keep their exact rounding and decimal digits (`%.2f`, integer commas, etc.), and when `skin == .normal`, `SettlementContent` continues omitting `+/-` signs on P&L.

### 3. Accepted Residuals (Guard-Frozen Alerts, Indicator Registry & Out-of-Session Surfaces)
By design, the following boundaries remain unchanged in `WP-A3` and are explicitly verified/documented:
1. **Guard-Frozen In-Session Alerts (`TrainingView.swift`):** `FinalizeFailureAlertSourceGuardTests` pins verbatim finalize-failure alert copy (`"结算入账失败"`, `"退出本局"`, `"放弃本局"`, `"这一局会丢失"`, `"保存进度失败"`), and the non-`.alert(...)` rule keeps `.alert(...)` confirmation dialogs (`"结束本局训练"`, `"确定要提前结束本局训练并进入结算吗？"`, `"结束复盘"`) untouched so frozen alert source guards and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` stay intact. `DisplayTextSanitizerTests` asserts this explicit residual boundary testably remains covered without accidentally altering alert strings.
2. **In-Session Indicator Quick Sheet & Registry Metadata (`TrainingIndicatorQuickSheet` / `IndicatorRegistry`):** `ChartIndicatorsOverviewContent`, `IndicatorRegistry`, and `IndicatorRegistry+SubCharts` (including `"VOL 成交量"`, `"VR 成交量比率"`, and indicator summaries containing `"资金"` / `"吸筹"` / `"持仓"`) remain outside `WP-A3` wired scope per the strict indicator/chrome boundary and are explicitly disclosed in the PR's Chinese physical-device acceptance checklist.
3. **Out-of-Session Home / History / Analytics Chrome:** `WP-A3` targets in-session training, review, crosshair, and settlement screens. Non-session Home (`HistoryActionSheet.swift` `"本局盈亏"`) and Analytics pages retain standard copy and are explicitly noted in the PR's Chinese physical-device acceptance checklist.

### 4. Persistence, Selection Controller & Settings UI (`<= 500` File Lines)
- **`AppSettings.swift`:** Append `public var copySanitizationMode: CopySanitizationMode` at the end with default `.default` (`.colorsOnly`).
- **`SettingsDAOImpl.swift` & `InMemoryFakes.swift`:**
  - `SettingsDAOImpl`: add `keyCopySanitizationMode = "copy_sanitization_mode"`, decode via `CopySanitizationMode.decodeTolerant(from: rows[Self.keyCopySanitizationMode])`, pass `copySanitizationMode` explicitly into `AppSettings(commissionRate: ..., copySanitizationMode: copySanitizationMode)` in `loadSettings()`, persist via `saveDefaultableJSONSetting`, and include `Self.keyCopySanitizationMode` in `repairAllToDefaults()`. `resetCapital()` preserves it automatically.
  - `InMemorySettingsDAO.resetCapital()` (`InMemoryFakes.swift:540-551`): explicitly preserve `copySanitizationMode: current.copySanitizationMode`.
- **`SettingsChartStyleSelection.swift`:**
  - Add `OptimisticCopySanitizationModeState` (parallel to `OptimisticChartSkinState`).
  - Add `public struct ChartStyleCopySanitizationBinding` (with static `.noop` default) accepted as a single defaulted parameter on `ChartStyleSelectionController.init`, keeping parameter count growth safe while preserving source compatibility for all callers.
  - Wire `convenience init(settings:)` to persist `settings.update { $0.copySanitizationMode = mode }`, add `selectedCopySanitizationMode`, `selectCopySanitizationMode(_:)`, `syncCopySanitizationModeFromStore(_:)`, and handle `pendingCopySanitizationTarget` in `drainPendingSelections()`. Type body remains ~285 lines (`<= 350`), file remains ~410 lines (`<= 500`).
- **Keeping `SettingsChartStyleView.swift` well under 500 lines (`487 → ~385` lines):**
  - Extract the ~120-line preview slot builders (`buildPreviewVolumeSlot`, `buildPreviewMacdSlot`, `computePreviewMACD`, `snappedSlot`) from `SettingsChartStyleView.swift` into a new companion file `SettingsChartStylePreviewBuilder.swift`.
  - Put `SettingsCopySanitizationSection` in its own new file `SettingsCopySanitizationSection.swift` (usable in both `SettingsChartStyleView` and `TrainingAppearanceQuickSheet`), wired into both compact & regular `Form` sections + `.onChange(of: settings.settings.copySanitizationMode)` + preview subtitle/badge in `SettingsChartStyleView.swift`.
  - Keep `SettingsChartStyleContent.summarySubtitle(candleStyle:subChartStyle:chartSkin:copySanitizationMode:)` backward-compatible (`copySanitizationMode: CopySanitizationMode = .default`); append `" · 统计术语"` only when `copySanitizationMode.isNeutralTermsActive(for: chartSkin)` is `true`.

### 5. Crosshair Live Sync Without Touching `KLineRenderState` / `RenderStateBuilder`
- **`KLineView.swift`:** Add `public var copySanitizationMode: CopySanitizationMode = .default { didSet { guard copySanitizationMode != oldValue else { return }; if renderState.crosshairPoint != nil { setNeedsDisplay() } } }` so changing copy mode triggers an immediate redraw only when a crosshair overlay is currently displayed (zero wasted redraws otherwise).
- **`ChartContainerView.swift`:**
  - Observe `_ = engine.copySanitizationMode` in `registerObservationDependencies(engine:)`.
  - Set `view.copySanitizationMode = engine.copySanitizationMode` inside `Coordinator.sync(...)` (which runs before `rebuildRenderState`), leaving `ViewportFreshnessKey`, `KLineRenderState.swift`, and `RenderStateBuilder.swift` completely untouched so toggling copy mode NEVER triggers a render-state or viewport rebuild.
- **`KLineView+Crosshair.swift`:** Inside `drawCrosshair(ctx:at:viewport:)`, pass `chartSkin: renderState.chartSkin, copySanitizationMode: self.copySanitizationMode` into `CrosshairSidebarContent.make(...)`.

### 6. In-Session Quick Appearance Sheet & Source-Guard Invariants
- **`AdaptiveLayoutPolicy.swift`:** Add `case appearanceQuick` to `AdaptiveSheetKind` with `CGSize(width: 660, height: 680)` clamped to 90% of `windowSize`.
- **Top-bar placement:** Subtle `Image(systemName: "paintpalette")` button (`accessibilityIdentifier("trainingAppearanceButton")`, `accessibilityLabel("外观设置")`) placed beside period/indicator buttons in:
  1. `TrainingView.portraitTopBar` (gated by `if !isDrawingActive`)
  2. `TrainingView.wideTopBar` (gated by `if !isDrawingActive`)
  3. `TrainingCompactLandscapeTopBar` (gated by `if !isDrawingActive`)
- **Mutual exclusion & Source Guards (`TrainingView.swift`):**
  - `openAppearanceSheet()` dismisses `tradeStrip = nil`, `drawingSettingsPresented = false`, `showsPeriodSheet = false`, `showsIndicatorSheet = false`, and sets `showsAppearanceSheet = true`.
  - `openPeriodSheet()`, `openIndicatorSheet()`, and `toggleDrawing()` set `showsAppearanceSheet = false`.
  - Inside `.onChange(of: engine.drawingSession.drawingModeActive) { _, _ in ... }`: add `showsAppearanceSheet = false` unconditionally right next to `showsIndicatorSheet = false` (NO `if` statement inside this closure per `TrainingViewShellSourceGuardTests`).
  - Add `|| showsAppearanceSheet` to `hasBlockingKeyboardModal` (currently 13 direct clauses; `TrainingAppearanceQuickSheetTests.swift` adds a standalone source guard asserting `"showsAppearanceSheet"` is included in `hasBlockingKeyboardModal`, keeping all new assertions in new standalone test files without touching `TrainingKeyboardShortcutPolicyTests.swift`).
  - Do NOT alter any `.alert(...)` blocks (`FinalizeFailureAlertSourceGuardTests`) or `BottomBarMetrics.height(isCompactLandscape:)` lines (`TrainingViewShellSourceGuardTests`).
- **Quick Sheet Layout (`TrainingAppearanceQuickSheet.swift`):**
  - Binds to `ChartStyleSelectionController.shared(for: settings)` so selections immediately reflect in `SettingsStore` and SQLite and persist across sessions.
  - Exposes compact grouped controls for all **4 `AppChartSkin`**, **2 `CopySanitizationMode`** (via `SettingsCopySanitizationSection`), **19 `CandleGlyphStyle`** (grouped by `CandleGlyphGroup`), and **7 `SubChartBarStyle`**.
  - Reuses `AdaptiveSheetKind.appearanceQuick`, `applyAdaptiveSheetDetents`, and `SheetPreferredSizeBridge`.
  - **Zero-Disruption Invariant:** Changing skin/glyph/subChart/copyMode only writes `SettingsStore` -> syncs stored `@Observable` properties on `TrainingEngine` -> updates views/crosshair without ever touching `upperPanel`/`lowerPanel` viewport zoom/offset, `drawings`/drafts, `crosshairPoint`, or `tick.globalTickIndex`.

---

## File Map (Exact Plan Scope)

### New Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Theme/CopySanitizationMode.swift`
2. `ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift`
3. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStylePreviewBuilder.swift`
4. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCopySanitizationSection.swift`
5. `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingAppearanceQuickSheet.swift`

### Modified Production Files
- **Settings Model & Persistence:**
  - `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift` *(append `copySanitizationMode` at end)*
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift` *(`InMemorySettingsDAO.resetCapital` preserves `copySanitizationMode`)*
- **Settings Selection & Preview UI:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleSelection.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift`
- **Engine & Crosshair Render Pipeline (without touching `KLineRenderState` / `RenderStateBuilder`):**
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSidebarContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift`
- **Training, Review, Trade, Feedback & Settlement UI:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/AdaptiveLayoutPolicy.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingTopBarContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingCompactLandscapeTopBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeFeedback.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/ReviewControlBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`

### New Standalone Test Files
1. `ios/Contracts/Tests/KlineTrainerContractsTests/UI/DisplayTextSanitizerTests.swift` *(host-compiled: all 4 skins × 2 modes across every sanitizer surface including `TradeFeedback` & `Settlement` replay/returnRate notes, `.normal` verbatim parity + unsigned Settlement P&L, zero leaked terms under `.neutralTerms`, blind-test safety, math precision, neutral UI copy guard, and explicit guard-frozen alert residual boundary check)*
2. `ios/Contracts/Tests/KlineTrainerPersistenceTests/CopySanitizationPersistenceTests.swift` *(host-compiled: legacy missing key, round-trip, corrupt fallback, `repairAllToDefaults`, `resetCapital` in SQLite + `InMemorySettingsDAO`, `OptimisticCopySanitizationModeState`, `ChartStyleSelectionController` coalescing)*
3. `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingAppearanceQuickSheetTests.swift` *(host-compiled: `TrainingAppearanceQuickSheetPolicy`, `AdaptiveSheetSizing.preferredSize(for: .appearanceQuick, ...)`, `TrainingEngine` + `SettingsStore` zero-disruption viewport/tick/drawings + cross-session persistence, source guards for drawing-mode auto-hide, `"showsAppearanceSheet"` in `hasBlockingKeyboardModal`, & no boss-key/`H` shortcut; `#if canImport(UIKit)`: live `KLineView.copySanitizationMode` + crosshair redraw without clearing `crosshairPoint` & quick-sheet construction coverage)*

---

## Verification Matrix
1. `swift test --package-path ios/Contracts` (0 warnings in `Sources/`, 100% pass).
2. `./scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` (`blocking=0`).
3. `git diff --name-only origin/main` confirms zero edits to `backend/**`, `Models.swift`, `CONTRACT_VERSION`, `m01-schema-versioning-contract.md`, `ModelsTests.swift`, `RenderStateBuilderTests.swift`, `KLineRenderState.swift`, `RenderStateBuilder.swift`.
4. Mac Catalyst full `xcodebuild test` + sync `.github/scripts/catalyst-total-baseline.txt`, `catalyst-uikit-baseline.txt`, `catalyst-gate.test.sh` & fixtures (+ `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` fixture count note if refreshed) + `bash .github/scripts/catalyst-gate.test.sh` + `bash .github/scripts/catalyst-gate.sh <log>` (`GATE PASS`, 0 warnings).
5. Concrete iPhone Simulator + concrete iPad Simulator `xcodebuild build`.
6. L2 Independent Pre-PR Review (`omp_review`) + non-programmer Chinese physical-device acceptance checklist in PR.

---

## L2 Plan Review Ledger

```text
Review: Plan / feat/wp-a3-copy-sanitization-and-quick-appearance (Round 1 -> Round 2 -> Round 3)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (read-only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3, exit=0, stderr=0B, tools=['glob','grep','read']
Outcome: CHANGES_REQUIRED (R1) -> CHANGES_REQUIRED (R2) -> PASS (R3)
Rounds: 3 / 3 / 6
Failed invocations: 0
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Closed Critical #1 (`SettlementContent` `returnRateSubtitle` & `replayNoticeText`), Major #2 (`TradeFeedback` seam), Major #3 & Minor #11 (Accepted Residuals section for guard-frozen `.alert(...)` & out-of-session Home/Analytics), Major #4 (`SettingsChartStylePreviewBuilder.swift` extraction + `SettingsCopySanitizationSection.swift`), Major #5 (`OptimisticCopySanitizationModeState` + `ChartStyleCopySanitizationBinding` + `drainPendingSelections`), Major #6 / Minor #7 / Suggestion #14 (dropped `KLineRenderState.swift` & `RenderStateBuilder.swift`, routed via `KLineView` + `ChartContainerView`), Minor #8-#10 & #12 (`InMemorySettingsDAO.resetCapital`, modal counts, `"本局"` quick-sheet/popover/a11y strings, host/UIKit test split).
- **Round 2 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Closed Major #1 (unambiguous `if renderState.crosshairPoint != nil { setNeedsDisplay() }` on `KLineView` + `renderState.chartSkin` / `self.copySanitizationMode` in `KLineView+Crosshair.swift`), Minor #2 (explicit standalone source guard for `showsAppearanceSheet` inside `hasBlockingKeyboardModal`), Suggestion #3 (`SettingsDAOImpl.loadSettings()` explicit `AppSettings(..., copySanitizationMode:)`).
- **Round 3 (`PASS` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Verified all Round 2 closures against source. 0 Critical, 0 Major, 0 Minor remaining. Ready for implementation.

## L2 Pre-PR Review Ledger

```text
Review: Pre-PR / feat/wp-a3-copy-sanitization-and-quick-appearance (commit 541d7a46 vs origin/main)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (read-only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3, exit=0, stderr=0B, tools=['glob','grep','read']
Outcome: PASS (with Major scope-documentation closure + Minor hardening note)
Rounds: 1 / 1 / 6
Failed invocations: 0
Unresolved blockers: none
```

- **Major #1 (Closed by plan §3 amendment + PR disclosure):** Reviewer noted in-session `TrainingIndicatorQuickSheet` (`IndicatorRegistry+SubCharts.swift` `"VOL 成交量"` / `"VR 成交量比率"`, `IndicatorRegistry.swift` summaries) was not yet listed alongside Home/Analytics in plan §3 `Accepted Residuals`. Amended §3 item 2 and added explicit disclosure to the PR Chinese physical-device checklist without touching indicator files outside `WP-A3` scope.
- **Minor #2 (Documented intentional hardening):** `DisplayTextSanitizer.targetDisplay` adds `!name.isEmpty && !code.isEmpty` guards so pathological empty strings fall back to blind-test label instead of `"（600519）"` on `.normal`; normal non-empty and nil records are 100% verbatim.
- **Checklist Verification:** Reviewer independently confirmed `.normal` 100% verbatim zero-regression, neutral-terms completeness on all 12 wired surfaces, SQLite/`InMemorySettingsDAO` persistence & rollback, `TrainingAppearanceQuickSheet` drawing-mode auto-hide + modal blocking + zero-disruption guarantees, and zero touches to forbidden files (`backend/**`, `Models.swift`, `CONTRACT_VERSION`, `RenderStateBuilder.swift`, existing tests).
