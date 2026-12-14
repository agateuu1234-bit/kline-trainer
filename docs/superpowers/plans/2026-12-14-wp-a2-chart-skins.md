# WP-A2 Implementation Plan: 4 套主题皮肤与全端零红绿泄露语义色阶

> **For agentic workers:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L2 — Deep`), `engineering-quality`, and `test-driven-development`.

**Goal:** Introduce `AppChartSkin` (`normal`, `biReport`, `grafana`, `inkPaper`), extend `AppPalette` and `UIChartPalette` with full semantic skin tokens (covering monochrome ink-paper shape/dash distinction across all 19 main chart styles and 7 sub-chart styles), eliminate 100% high-saturation stock red/green leakage across all chart surfaces, 13 main + 22 sub-chart indicators (16 palette slots + custom hex sanitization), drawings (render-time color resolution without mutating persisted tokens), crosshair cards, markers, top/bottom toolbars, trade boxes, review chrome, and settlement/preview sheets when a non-`.normal` skin is active, persist `chartSkin` in `AppSettings` / `SettingsDAOImpl`, and upgrade `SettingsChartStyleView` & `SettingsChartStylePreviewCanvas` for live skin + main + sub-chart linked preview.

**Baseline & Branch:** `origin/main @ 4ca6040a` → `feat/wp-a2-chart-skins`

---

## Global Constraints & Explicit Non-Goals

- **Strictly IN Scope:**
  1. `AppChartSkin: String, Codable, CaseIterable, Equatable, Hashable, Sendable` (`.normal`, `.biReport`, `.grafana`, `.inkPaper`).
  2. Full semantic palettes (`AppPalette` + `UIChartPalette`), monochrome distinction flags (`usesMonochromeDistinction`), indicator palettes (`IndicatorColorPalette` + custom red/green render-time sanitization), drawing color resolution (`DrawingColorResolver`), and UI chrome skinning across Training, Review, Trade, Settlement, and Settings preview canvases.
  3. All **19 main chart styles** and **7 sub-chart styles** automatically consume active skin tokens; `.inkPaper` distinguishes up/positive from down/negative across all 19 + 7 styles via hollow-ink vs solid/shaded/dashed forms without modifying geometry.
  4. `AppSettings.chartSkin` persistence + `SettingsChartStyleView` 4-card theme skin selector + live linked preview (`skin + main + subChart`).
- **Explicit Non-Goals (DO NOT TOUCH):**
  - No copy/terminology sanitization ("买入→增配") and no in-session quick appearance sheet (`WP-A3`).
  - No boss key, `H` shortcut, or top-bar double-tap.
  - **Protected Geometry & Matching Files (DO NOT MODIFY):** `CandleGlyphRenderer.swift`, `CandleGlyphRenderer+NonBar.swift`, `SubChartBarRenderer.swift`, layout files (`MainChartLayout` / `IndicatorLegendLayout+FusedTopBar.swift`), and trading/matching logic. *(Note: UIKit renderer files `CandleGlyphUIKitRenderer.swift`, `CandleGlyphUIKitRenderer+NonBar.swift`, `SubChartBarUIKitRenderer.swift` permit color/fill/stroke/dash-only edits with geometry untouched.)*
  - DO NOT modify `backend/**`, `CONTRACT_VERSION` in `Models.swift`, or `docs/governance/m01-schema-versioning-contract.md`.
- **Track 2 (`WP-B2`) Anti-Collision Rules:**
  - `AppChartSkin` lives in its own standalone file: `ios/Contracts/Sources/KlineTrainerContracts/Theme/AppChartSkin.swift`.
  - Only append `chartSkin` at the end of `AppSettings.swift`.
  - ALL new unit tests live in standalone new files (`StealthSkinTests.swift`, `ChartSkinPersistenceTests.swift`); NEVER modify `ModelsTests.swift` or `RenderStateBuilderTests.swift`.
- **Platform, Lint & Neutral Copy:**
  - `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, **0 compiler warnings** in `ios/Contracts/Sources/`.
  - Neutral UI copy strictly enforced in production `Sources/` user-facing strings: `"图表主题"`, `"正常红绿盘"`, `"商务报表风"`, `"极客监控风"`, `"墨水屏笔记风"` (zero `"摸鱼"`, `"防偷窥"`, `"老板键"`, `"stealth"` in `Sources/` string literals; test filenames/identifiers such as `StealthSkinTests.swift` are exempt).
  - SwiftLint (`.swiftlint.yml`): file <= 500 lines, type <= 350 lines, function <= 60 lines, cyclomatic complexity <= 10, line <= 140 chars, parameters <= 6, zero force unwrap (`!`).

---

## Semantic Skin Palette Architecture & Hard Invariants

### 1. Effective Polarity & `DisplayMode` Compatibility
- `.normal`: `fixedColorScheme == nil` → follows `DisplayMode` (`.light`/`.dark`/`.system`). `.dark` and `.light` stay channel-for-channel identical to pre-WP-A2 `AppPalette.dark` / `AppPalette.light`. `usesOpaqueCanvasBackground == false` (preserves transparent `KLineView` OLED `#000` / `#FFF` system background).
- `.biReport`: `fixedColorScheme == .light`, `usesOpaqueCanvasBackground == true` (`#F8FAFC` / `#FFFFFF`).
- `.grafana`: `fixedColorScheme == .dark`, `usesOpaqueCanvasBackground == true` (`#0D1117` / `#161B22`).
- `.inkPaper`: `fixedColorScheme == .light`, `usesOpaqueCanvasBackground == true` (`#F6F4EC` / `#FAF8F2`), `usesMonochromeDistinction == true`.
- `TrainingView`, `SettlementView`, `CandleGlyphPreviewCanvas`, and `KLineView` apply `skin.effectiveColorScheme(for: displayScheme)` and root `.preferredColorScheme` override only when `skin.fixedColorScheme != nil` (`nil` when `.normal`).

### 2. Canonical Palette Token Specification (Exact RGBA / Hex Baseline & Skins)

*(Note: `UIChartPalette` already exposes `candleUpStroke/Fill/candleDownStroke/Fill`; WP-A2 promotes them as stored semantic properties on `AppPalette` as well so host tests and SwiftUI chrome read the exact same tokens, plus adds chrome/marker/crosshair tokens below with backward-compatible defaults equal to `.normal` literals.)*

| Semantic Token | `.normal` (`.dark`) | `.normal` (`.light`) | `.biReport` (fixed `.light`) | `.grafana` (fixed `.dark`) | `.inkPaper` (fixed `.light`) |
| --- | --- | --- | --- | --- | --- |
| `background` | `#1A1A1F` (`0.10,0.10,0.12`) | `#FAFAFC` (`0.98,0.98,0.99`) | `#F8FAFC` | `#0D1117` | `#F6F4EC` |
| `surfaceSecondary` | `#1C1C1E` (system secondary) | `#F2F2F7` (system secondary) | `#FFFFFF` | `#161B22` | `#FAF8F2` |
| `gridLine` | `white 0.50 @ 0.25` | `white 0.45 @ 0.30` | `#0F172A @ 0.08` | `#F0F6FC @ 0.07` | `#1C1917 @ 0.08` |
| `text` | `white 0.92` | `white 0.13` | `#1E293B` | `#E6EDF3` | `#1C1917` |
| `candleUp` / `profitRed` | `(0.86, 0.18, 0.20)` | `(0.82, 0.10, 0.12)` | `#1D4ED8` (CR 6.45) | `#38BDF8` (CR ~8.8) | `#1C1917` (CR 16.0) |
| `candleUpStroke` / `candleUpFill` | same as `candleUp` / same (`fillDiffers = false`) | same as `candleUp` / same | `#2563EB` / `#2563EB` | `#38BDF8` / `#38BDF8` | `#1C1917` / `#FAF8F2` *(hollow paper)* |
| `candleDown` / `lossGreen` | `(0.16, 0.66, 0.36)` | `(0.05, 0.55, 0.25)` | `#475569` (CR 7.21) | `#A78BFA` (CR ~6.9) | `#44403C` (CR ~9.3) |
| `candleDownStroke` / `candleDownFill` | same as `candleDown` / same | same as `candleDown` / same | `#64748B` / `#64748B` | `#A78BFA` / `#A78BFA` | `#44403C` / `#292524` *(solid charcoal)* |
| `candleHollowDownFill` | same as `candleDownFill` | same as `candleDownFill` | `#64748B` | `#A78BFA` | `#DDD8CC` *(tinted wash for `.allHollow` down)* |
| `macdDIF` / `macdDEA` | `white 1.0` / `(1.00,0.84,0.20)` | `(0.15,0.15,0.18)` / `(0.70,0.45,0.00)` | `#1E293B` / `#4F46E5` | `#E6EDF3` / `#E3B341` | `#1C1917` / `#57534E` |
| `ma66` / `bollLine` | `(0.60,0.42,0.95)` / `(0.95,0.70,0.20)` | `(0.42,0.25,0.72)` / `(0.75,0.50,0.05)` | `#4F46E5` / `#0284C7` | `#A78BFA` / `#E3B341` | `#44403C` / `#57534E` |
| `usesMonochromeDistinction` | `false` | `false` | `false` | `false` | `true` |
| `activePanelAccent` | `(1.00, 0.231, 0.188)` (`systemRed`) | `(1.00, 0.231, 0.188)` (`systemRed`) | `#1D4ED8` | `#38BDF8` | `#1C1917` |
| `buyButtonTint` / `sellButtonTint` | `(1.00,0.231,0.188)` / `(0.20,0.78,0.35)` | `(1.00,0.231,0.188)` / `(0.157,0.804,0.255)` | `#1D4ED8` / `#475569` | `#38BDF8` / `#A78BFA` | `#1C1917` / `#57534E` |
| `destructiveActionTint` | `(1.00,0.231,0.188)` | `(1.00,0.231,0.188)` | `#475569` | `#A78BFA` | `#44403C` |
| `snapAccent` | `(0.20, 0.78, 0.35)` | `(0.20, 0.78, 0.35)` | `#0369A1` | `#58A6FF` | `#44403C` |
| `buyMarkerFill` / `Text` / `Stroke` | `candleUp` / `#FFFFFF` / `nil` | `candleUp` / `#FFFFFF` / `nil` | `#1D4ED8` / `#FFFFFF` / `nil` | `#38BDF8` / `#0D1117` / `nil` | `#FAF8F2` / `#1C1917` / `#1C1917` |
| `sellMarkerFill` / `Text` / `Stroke` | `candleDown` / `#000000` / `nil` | `candleDown` / `#000000` / `nil` | `#475569` / `#FFFFFF` / `nil` | `#A78BFA` / `#0D1117` / `nil` | `#1C1917` / `#FAF8F2` / `nil` |
| `crosshairCardBackground` | `black @ 0.82` | `black @ 0.82` | `#FFFFFF @ 0.96` | `#161B22 @ 0.94` | `#FAF8F2 @ 0.96` |
| `crosshairCardBorder` | `white 1.0 @ 0.25` | `white 1.0 @ 0.25` | `#0F172A @ 0.18` | `#F0F6FC @ 0.18` | `#1C1917 @ 0.28` |
| `crosshairCardLabel` | `white 0.55` | `white 0.55` | `#475569` | `#8B949E` | `#57534E` |
| `crosshairCardFlat` | `white 1.0` | `white 1.0` | `#0F172A` | `#E6EDF3` | `#1C1917` |
| `crosshairCardNeutral` | `(0.94, 0.82, 0.23)` | `(0.94, 0.82, 0.23)` | `#0369A1` | `#E3B341` | `#44403C` |

*Regression Proof for `.normal`:* Because `candleUpFill == candleUpStroke` and `usesMonochromeDistinction == false` for `.normal`, the `drawClassicBody` stroke guard is behaviorally inert on `.normal`; `crosshairCard*`, `buyMarker*`, `sellMarker*`, `activePanelAccent`, `snapAccent`, and trade button tints preserve the exact existing hardcoded RGBA values, verified by `StealthSkinTests`.

### 3. Monochrome Ink-Paper Distinction Rules (`usesMonochromeDistinction == true`, ALL 19 Main + 7 Sub-Chart Styles)
1. **Classic Filled & Minimal Solid Body Glyphs (8 main + 3 sub-chart):**
   - Main (8): `.allSolid`, `.bodyOnlyNoWick`, `.heikinAshi`, `.tightWaterfallBlocks`, `.roundedCapsule`, `.dumbbell`, `.ellipseBubble`, `.soft3DCylinder`.
   - Sub-chart (3): `.classicBars`, `.tightGaplessBars`, `.lollipopPins`.
   - Rule: **Up/Positive** = filled with warm paper `#FAF8F2` (`candleUpFill`) + crisp deep ink stroke `#1C1917` (`candleUpStroke`). `drawClassicBody` strokes whenever `glyph.isHollow || (glyph.isUp && fillDiffersFromStroke)` so `.allSolid`/`.bodyOnlyNoWick`/`.heikinAshi` UP bodies remain crisp hollow rectangles. **Down/Negative** = solid dark charcoal `#292524` (`candleDownFill`).
2. **Classic Hollow-Capable Styles (2 main):**
   - Main (2): `.hollowUpSolidDown`, `.allHollow`.
   - Rule: **Up** = paper fill `#FAF8F2` + solid ink stroke `#1C1917`. **Down** in `.hollowUpSolidDown` (`isHollow == false`) = solid charcoal fill `#292524`. **Down** in `.allHollow` (`isHollow == true` & `!isUp` & `usesMonochromeDistinction`) = tinted warm-slate fill `#DDD8CC` + dashed `[3, 2]` charcoal stroke `#44403C` (clearly distinguishable from UP's pure paper hollow box even when side-by-side!).
3. **Line / Ribbon / Path / Dot / Chevron Styles (9 main + 3 sub-chart):**
   - Main (9): `.ohlcBar`, `.stepRibbonBlocks`, `.extremeEnvelope`, `.openCloseRibbon`, `.closeLineExtremeDots`, `.ecgPathLine`, `.statisticalErrorBar`, `.horizontalDash`, `.directionalChevron`.
   - Sub-chart (3): `.gaplessStepArea`, `.continuousMountain`, `.symmetricZeroWave`.
   - Rule: **Up/Positive** = solid deep ink `#1C1917` stroke (and hollow ink-ring markers where dots appear). **Down/Negative** = dashed charcoal `#44403C` stroke (`ctx.setLineDash(phase: 0, lengths: [3, 2])`, with `saveGState`/`restoreGState` per stroke) + solid `#292524` dots/fills where filled. `.stepRibbonBlocks` down uses solid charcoal `#292524` tint (`CandleGlyphAlpha.stepDownBlock`) vs UP hollow ink frame.
4. **Heatmap Strip Sub-Chart (1 sub-chart):**
   - Sub-chart (1): `.compactHeatmapStrip` → **Positive** = light paper `#FAF8F2` cell with `1pt` `#1C1917` border; **Negative** = solid `#292524` charcoal cell.
5. **Settings Live Preview Parity (`CandleGlyphPreviewCanvas` + `HostCandleGlyphPreviewCanvas`):**
   - `CandleGlyphPreviewCanvas` and `HostCandleGlyphPreviewCanvas` both accept `skin: AppChartSkin = .default`, compute `effectiveScheme = skin.effectiveColorScheme(for: scheme)`, and resolve `AppPalette.palette(for: effectiveScheme, skin: skin)` / `UIChartPalette.palette(for: effectiveScheme, skin: skin)`.
   - On UIKit/iOS/Catalyst, `CandleGlyphPreviewCanvas` paints `palette.background` and delegates directly to `CandleGlyphUIKitRenderer` + `SubChartBarUIKitRenderer`, inheriting 100% of rules 1–4.
   - On SwiftUI macOS Host (`SettingsChartStyleHostPreview.swift`), `HostCandleGlyphPreviewCanvas` mirrors rules 1–4 identically: consumes `candleUpStroke`/`candleUpFill`/`candleDownStroke`/`candleDownFill`/`candleHollowDownFill`, draws UP body glyphs as paper-filled + `#1C1917` stroked vs DOWN as `#292524` solid (or `#DDD8CC` + dashed `[3, 2]` `#44403C` for `.allHollow`), and draws DOWN line/ribbon/bar/step-area glyphs with dashed `StrokeStyle(dash: [3, 2])` when `palette.usesMonochromeDistinction` is true.

### 4. Indicator 16-Slot Palette & Custom Color Sanitization (`IndicatorColorPalette.swift`)
Covers **13 main-chart indicators + 22 sub-chart indicators + all 16 slots + `.custom(hex)`**:
- `.normal`: unchanged `darkSlotRGBA` / `lightSlotRGBA`.
- **`.biReport` (16 collision-free non-red/green slots on `#F8FAFC`, H outside red `[335°..360°, 0°..25°]` and green `[80°..172°]`):**
  - 0: `#9A7214` (ochre-gold, H=42°), 1: `#0284C7` (sky blue), 2: `#6D28D9` (indigo-purple), 3: `#4F46E5` (royal indigo), 4: `#92600A` (bronze), 5: `#334155` (slate — remaps 翠绿), 6: `#0F172A` (navy-ink), 7: `#1D4ED8` (ocean blue — remaps 赤红), 8: `#0369A1` (cerulean), 9: `#6366F1` (periwinkle — remaps 青柠), 10: `#2563EB` (cobalt), 11: `#7C3AED` (violet — remaps 玫红), 12: `#78552B` (taupe), 13: `#0E4D75` (deep sea), 14: `#5B21B6` (deep plum), 15: `#475569` (cool slate).
- **`.grafana` (16 collision-free non-red/green slots on `#0D1117`):**
  - 0: `#E3B341` (Grafana gold), 1: `#38BDF8` (cyan-sky), 2: `#A78BFA` (indigo-violet), 3: `#60A5FA` (soft blue), 4: `#CCA133` (amber-gold), 5: `#818CF8` (periwinkle — remaps 翠绿), 6: `#E6EDF3` (silver-white), 7: `#58A6FF` (Telemetry blue — remaps 赤红), 8: `#56D4DD` (ice-cyan, H=184°), 9: `#7DD3FC` (pale cyan — remaps 青柠), 10: `#3B82F6` (cobalt), 11: `#C084FC` (lavender — remaps 玫红), 12: `#C69749` (brass), 13: `#93C5FD` (mist blue), 14: `#DDD6FE` (pale violet), 15: `#8B949E` (graphite slate).
- **`.inkPaper` (16 monochrome warm-ink shades, HSL saturation `S <= 0.08`, contrast >= 3.0 on `#F6F4EC`):**
  - Slots cycle distinct gray steps (`#1C1917`, `#33302C`, `#4A4641`, `#262320`, `#57534E`, `#66615B`, `#141210`, `#2E2B28`, `#5C5751`, `#403C38`, `#383430`, `#4E4A45`, `#6D6862`, `#221F1C`, `#524E49`, `#615C56`).
- **`sanitizeCustomColor(_:scheme:skin:)`:** converts `.inkPaper` custom colors to contrast-safe warm grayscale; remaps `.biReport`/`.grafana` high-saturation red (`H <= 25° || H >= 335°` with `S >= 0.25`) / green (`H ∈ [80°, 172°]` with `S >= 0.22`) deterministically to skin accent tones without mutating stored `ChartIndicatorConfig`.
- **`destructiveActionTint` Scope:** themed on all in-session surfaces (`TrainingView` top bar, `TrainingCompactLandscapeTopBar`, `TrainingPeriodQuickSheet`), plus `SettlementView`; standard Settings list delete buttons (`SettingsPeriodPaneView`, `ChartIndicatorsOverviewView`) remain native iOS chrome and are explicitly outside non-`.normal` chart/session leakage scope.

---

## File Map (Exact Plan Scope)

### New Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Theme/AppChartSkin.swift`
2. `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme+ChartSkins.swift`
3. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartSkinSection.swift`

### Modified Production Files
- **Theme / Indicators / Drawing Colors:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingColorResolver.swift`
- **Engine / Render State / Persistence:**
  - `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- **UIKit Chart Renderers & Drawing Tools:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+SubCharts.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Crosshair.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Markers.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphUIKitRenderer.swift` *(color/fill/stroke/dash only)*
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphUIKitRenderer+NonBar.swift` *(color/fill/stroke/dash only)*
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartBarUIKitRenderer.swift` *(color/fill/stroke/dash only)*
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingTool.swift` + 11 built-in tools (`HorizontalLineTool.swift`, `TrendLineTool.swift`, `ChannelTool.swift`, `RectTool.swift`, `PolylineTool.swift`, `GoldenRatioTool.swift`, `WaveRulerTool.swift`, `CycleLineTool.swift`, `FibonacciTimeTool.swift`, `TimeRulerTool.swift`, `TextTool.swift`) via non-breaking protocol extension + skin-aware overload
- **Training / Review / Trade / Settings / Settlement Chrome:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingCompactLandscapeTopBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/ReviewControlBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTextStyleParams.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingPreviewCanvas.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleSelection.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStylePreviewCanvas.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleHostPreview.swift`

### New Standalone Test Files
1. `ios/Contracts/Tests/KlineTrainerContractsTests/Theme/StealthSkinTests.swift`
   - Zero red/green RGB/HSV leakage check across all palette tokens, 16 indicator slots, all indicator roles (`13` main + `22` sub-chart mappings + `.custom` red/green hex sanitization), all `DrawingColorToken.allCases`, markers, crosshair cards, active panel borders, and trade button tints for `.biReport`, `.grafana`, `.inkPaper`.
   - Monochrome invariant (`HSL saturation <= 0.12`, `candleUpFill != candleUpStroke`) for `.inkPaper`.
   - WCAG contrast ratio >= 4.5:1 scoped to skin-specific foreground text (`text`, `profitRed`/`lossGreen`, `crosshairCardFlat`/`crosshairCardLabel`, `buyMarkerText`/`sellMarkerText` on marker fills) on skin backgrounds (`.normal` existing indicator slots remain untouched per `IndicatorColorPalette`).
   - `.normal` full regression gate: exact channel-for-channel equality for all 13 `AppPalette.dark`/`light` fields AND all new `.normal` chrome/marker/crosshair/snap tokens against today's baseline literals.
   - `DisplayMode` x `AppChartSkin` polarity matrix.
   - Neutral copy check scanning `ios/Contracts/Sources/` string literals for forbidden terms (`"摸鱼"`, `"防偷窥"`, `"老板键"`, `"stealth"`).
   - Render safety pass (19 main styles x 4 skins + 7 sub-chart styles x 4 skins across `KLineView` / UIKit renderers AND `SettingsChartStylePreviewCanvas` / `HostCandleGlyphPreviewCanvas` + `SettingsDrawingPreviewCanvas` resolution).
2. `ios/Contracts/Tests/KlineTrainerPersistenceTests/ChartSkinPersistenceTests.swift`
   - Legacy missing `chart_skin` row fallback, corrupt value fallback, round-trip persistence for all 4 cases, `resetCapital()` preservation (`SettingsDAOImpl` + `InMemorySettingsDAO`), `repairAllToDefaults()` reset, and `OptimisticChartSkinState` / `ChartStyleSelectionController` rollback behavior.

---

## Verification Plan
1. `swift test --package-path ios/Contracts` (0 warnings in `Sources/`).
2. `./scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` (`blocking=0`).
3. Mac Catalyst full test run + sync `.github/scripts/catalyst-uikit-baseline.txt`, `catalyst-total-baseline.txt`, `catalyst-gate.test.sh` & fixtures (plus `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` if `FinalizeFailureAlertSourceGuardTests` line count shifts) + `bash .github/scripts/catalyst-gate.test.sh` + `bash .github/scripts/catalyst-gate.sh <log>` (`GATE PASS`, 0 warnings).
4. `xcodebuild build` for `generic/platform=iOS Simulator`, concrete iPhone Simulator, and concrete iPad Simulator.
5. Independent L2 Pre-PR Review (`omp_review`) & non-programmer Chinese physical-device acceptance checklist in PR.

---

## L2 Plan Review Ledger
- **Round 1 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Resolved MA-1 (added explicit rules for `.hollowUpSolidDown` & `.allHollow` covering all 19/19 main + 7/7 sub-chart styles).
  - Resolved MA-2 (added `SettingsDrawingPreviewCanvas.swift` & `SettingsDrawingDefaultsView.swift` + `TrainingPeriodQuickSheet.swift` to File Map).
  - Resolved MA-3 (added complete `.normal` baseline token table + test assertions for all new chrome/marker/crosshair/snap tokens).
  - Resolved MI-1..MI-4 & S-1..S-3 (added canonical `.biReport`/`.grafana`/`.inkPaper` hex tables + 16-slot indicator palette, documented `destructiveActionTint` scope, clarified geometry vs UIKit color edits, scoped neutral-copy scan to `Sources/` and WCAG >= 4.5 check to skin chrome/foregrounds).
- **Round 2 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Resolved MA-R2-1 (added explicit Rule 5 requiring `HostCandleGlyphPreviewCanvas` + `CandleGlyphPreviewCanvas` parity across all 19 + 7 styles under `.inkPaper` and test coverage in `StealthSkinTests`).
  - Resolved MI-R2-1 (clarified HSL saturation space for `<= 0.08` slot spec and `<= 0.12` test invariant).
  - Resolved MI-R2-2 (corrected approximate contrast ratio notes for `#38BDF8` and `#44403C`).
  - Resolved MI-R2-3 (replaced `axisText` reference with actual `AppPalette.text` and `crosshairCardLabel` tokens).
- **Round 3 (`PASS` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Confirmed closure of MA-R2-1 (`HostCandleGlyphPreviewCanvas` + `CandleGlyphPreviewCanvas` parity across all 19+7 styles) and MI-R2-1..3 (HSL saturation, corrected CR notes, actual `AppPalette.text` + `crosshairCardLabel` tokens). 0 Critical, 0 Major, 0 Minor remaining. Implementation ready.

## L2 Pre-PR Review Ledger

```text
Review: Pre-PR / feat/wp-a2-chart-skins @ a4d9cf09 (Round 1) -> 8d4b07c9 (Round 2)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (read-only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3, exit=0, stderr=0B, tools=['glob','grep','read']
Reason: Cross-module WP-A2 implementation across Theme, Indicators, Drawings, Renderers, Persistence, and SwiftUI views
Outcome: CHANGES_REQUIRED (Round 1 @ a4d9cf09) -> PASS (Round 2 @ 8d4b07c9)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, commit `a4d9cf09`):**
  - Finding 1 (Major): `SettingsDrawingDefaultsView.swift:151,226` used unsanitized `HomeSurfaceTheme.profitColor` ("只读预览") and `HomeSurfaceTheme.lossColor` (`magnet` badge). Fixed in `8d4b07c9` (`readOnlyLabelColor` / `snapBadgeColor` routing via `skinTokens.chrome` when non-`.normal`).
  - Finding 2 (Minor): `ChartIndicatorsMainSection` & `ChartIndicatorsSubSlotSection` used `.red.opacity(0.8)` / `HomeSurfaceTheme.profitColor` inside in-session indicator sheet (`TrainingIndicatorQuickSheet`). Fixed in `8d4b07c9` via `chartSkin` injection from `ChartIndicatorsOverviewView`.
  - Finding 4 (Minor): `.biReport` `snapAccent` (`0x0284C7`) had ~4.1:1 contrast with white loupe snap pill text. Fixed in `8d4b07c9` (`0x0369A1`, >= 4.5:1 WCAG AA verified in `StealthSkinTests`).
  - Finding 3 & 5 (Minor/Suggestion): `.biReport` ochre gold slot naming (`0x9A7214`) intentionally provides warm non-red/non-green series separation; documented as clean.
  - Finding 6 (Test quality): Added `.normal` `crosshairCard` 5-token regression parity and `biReport` `snapAccent` WCAG assertions to `StealthSkinTests.swift`.
- **Round 2 (`PASS` — `opencode-go / glm-5.3 / high`, commit `8d4b07c9`):**
  - Verified closure of Finding 1 (`SettingsDrawingDefaultsView.swift`), Finding 2 (`ChartIndicatorsOverviewView` / `ChartIndicatorsMainSection` / `ChartIndicatorsSubSlotSection`), Finding 4 (`.biReport` `snapAccent` `0x0369A1`), and Finding 6 (`StealthSkinTests`), with zero code regressions or unresolved blockers. Noted doc-only table sync for `#0369A1`, synced above.
