# WP-A1b Implementation Plan: 主图 7 种非柱状形态 + 副图 7 种去柱状形态 + 设置持久化与主/副图联动实时预览

> **For agentic workers:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L2 — Deep`), `engineering-quality`, and `test-driven-development`.

**Goal:** Extend `CandleGlyphStyle` with 7 non-bar telemetry/dot styles (19 total, keeping existing 12 raw values, `.default = .allSolid`, and Heikin-Ashi isolation intact), introduce `SubChartBarStyle` (7 styles covering all `SubChartBarItem` sub-charts including VOL & MACD while preserving `DIF`/`DEA` polylines on top), persist `subChartBarStyle` backward-compatibly in `AppSettings` / `SettingsDAOImpl`, and upgrade `SettingsChartStyleView` / `SettingsChartStylePreviewCanvas` to linked Main + VOL + MACD live preview.

**Baseline & Branch:** `origin/main @ b19172dd` → `feat/wp-a1b-non-bar-kline-and-subchart-styles`

---

## Global Constraints & Explicit Non-Goals

- **Strictly IN Scope:**
  1. Main chart `CandleGlyphStyle`: add `.telemetryAndDots` group (`"流线与点云"`) and 7 cases (`extremeEnvelope`, `openCloseRibbon`, `closeLineExtremeDots`, `ecgPathLine`, `statisticalErrorBar`, `horizontalDash`, `directionalChevron`) + pure geometry (`CandleGlyphRenderer+NonBar.swift`) + UIKit rendering (`CandleGlyphUIKitRenderer+NonBar.swift`).
  2. Sub-chart `SubChartBarStyle`: new enum with 7 cases (`classicBars`, `tightGaplessBars`, `gaplessStepArea`, `continuousMountain`, `symmetricZeroWave`, `compactHeatmapStrip`, `lollipopPins`), pure geometry (`SubChartBarRenderer.swift`), UIKit rendering (`SubChartBarUIKitRenderer.swift`), `KLineView+SubCharts.swift` dispatch, and `TrainingEngine` / `KLineRenderState` / `RenderStateBuilder` / `ChartContainerView` / `TrainingView` wiring.
  3. Persistence & Preview: `AppSettings.subChartBarStyle` (default `.classicBars`), `SettingsDAOImpl` (`sub_chart_bar_style`), `InMemorySettingsDAO.resetCapital()`, and `SettingsChartStyleView` / `SettingsChartStylePreviewCanvas` coaxial Main + VOL + MACD linked preview.
- **Explicit Non-Goals (DO NOT TOUCH):**
  - No 3 stealth skins or global reskinning (`WP-A2`).
  - No copy sanitization modes or in-session quick appearance sheet (`WP-A3`).
  - No boss key, `H` shortcut, or top-bar double-tap.
  - DO NOT modify `backend/**`, `CONTRACT_VERSION` in `Models.swift`, or `docs/governance/m01-schema-versioning-contract.md`.
- **Platform & Quality Hardlines:**
  - `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, **0 compiler warnings** in `ios/Contracts/Sources/`.
  - Neutral UI copy only (zero `"摸鱼"`, `"防偷窥"`, `"老板键"`, `"stealth"`).
  - SwiftLint compliance (`.swiftlint.yml`): cyclomatic complexity <= 10, function body <= 60 lines, type body <= 350 lines, file length <= 500 lines, line length <= 140 chars, parameter count <= 6, zero force unwrapping (`!`).
  - Palette decoupling for `WP-A2`: derive all colors from `UIChartPalette` / `AppPalette` / `IndicatorColorRole`; zero hardcoded `UIColor.red` / `UIColor.green` or fixed RGB literals in renderers.
  - 120Hz performance: zero per-bar `CGGradient` allocations or heavy per-frame array allocations in UIKit render hot paths.

---

## Verified Key Decisions & File Map

### New Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Models/SubChartBarStyle.swift`
   - `public enum SubChartBarStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable` (`.classicBars`, `.tightGaplessBars`, `.gaplessStepArea`, `.continuousMountain`, `.symmetricZeroWave`, `.compactHeatmapStrip`, `.lollipopPins`), `.default = .classicBars`, `decodeTolerant(from:)`, `displayName`, `shortDescription`.
2. `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphRenderer+NonBar.swift`
   - Pure geometry primitives + `forEach*` streaming generators + array summary helpers for all 7 new main chart styles, guarding empty, single-bar, flat (`O==H==L==C`), `< 2pt` narrow slot, zero volume, and `NaN`/`Inf` (breaking continuous runs cleanly).
3. `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphUIKitRenderer+NonBar.swift` (`#if canImport(UIKit)`)
   - UIKit `CGContext` drawing functions for all 7 non-bar styles using `UIChartPalette` exclusively, including single-bar visible fallback marks.
4. `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartBarRenderer.swift`
   - Platform-independent pure geometry (`SubChartBarLayout`) supporting both unipolar (`zeroLineY == nil`, e.g. VOL) and bipolar (`zeroLineY != nil`, e.g. MACD) sub-charts for all 7 styles, plus extreme boundary guards (empty, single, `< 2pt` width, all-zero values, `NaN`/`Inf`).
5. `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartBarUIKitRenderer.swift` (`#if canImport(UIKit)`)
   - UIKit `CGContext` rendering for all 7 sub-chart styles deriving colors via `UIChartPalette` / `IndicatorColorRole`, creating at most one `CGGradient` per sub-chart draw outside bar loops.

### Modified Production Files
- `ios/Contracts/Sources/KlineTrainerContracts/Models/CandleGlyphStyle.swift`: add `CandleGlyphGroup.telemetryAndDots` (`"流线与点云"`) and 7 new `CandleGlyphStyle` cases while keeping existing 12 cases and raw values unchanged.
- `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift`: add `AppColorRGBA.withAlpha(_:)`, `AppPalette` derived envelope/open-ref/neutral tokens, `CandleGlyphAlpha` / `SubChartBarAlpha` constants, and cached `UIChartPalette` properties.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphRenderer.swift`: expose internal mapping helpers for `CandleGlyphRenderer+NonBar.swift`.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphUIKitRenderer.swift`: expose internal `RenderContext` and dispatch the 7 new cases to `drawNonBarStyles(_:style:)`.
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift` & `IndicatorRenderData+SubChartsExtra.swift`: append optional defaulted `slotMinX`, `slotMaxX`, `numericValue`, `barIndex` to `SubChartBarItem`; populate pixel-snapped slot bounds and numeric values in `buildVolBars` & `buildMacdBars` (polyline-only oscillator/energy sub-charts such as KDJ/RSI/ATR remain unaffected).
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+SubCharts.swift`: `drawSubCharts(ctx:subCharts:scheme:)` keeps its signature in `KLineView.swift` and reads `self.renderState.subChartBarStyle`, dispatching bar rendering through `SubChartBarUIKitRenderer.draw(...)` before `drawSubChartPolylines(...)` (preserving `DIF`/`DEA`/`VOL MA` lines on top).
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`: append `subChartBarStyle: SubChartBarStyle = .default`.
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`: add `public var subChartBarStyle: SubChartBarStyle = .default`.
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`: seed `engine.subChartBarStyle` in `seedChartIndicatorConfig(on:)`.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`: pass `subChartBarStyle: engine.subChartBarStyle`.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`: include `subChartBarStyle` in `ViewportFreshnessKey` and `registerObservationDependencies(engine:)`.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`: sync `engine.subChartBarStyle` in `.onAppear` and `.onChange`.
- `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`: append `public var subChartBarStyle: SubChartBarStyle = .default`.
- `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`: load/save/repair `keySubChartBarStyle = "sub_chart_bar_style"` with tolerant fallback `.classicBars`.
- `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`: preserve `subChartBarStyle` in `InMemorySettingsDAO.resetCapital()`.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift`, `SettingsChartStyleSelection.swift` (split optimistic states & `ChartStyleSelectionController` to keep all files < 500 lines), `SettingsChartStylePreviewCanvas.swift`, and `SettingsChartStyleHostPreview.swift`: extend `ChartStyleSelectionController` to manage both main + sub-chart styles serially, add `linkedPreviewData` (computing deterministic EMA12/EMA26/DIF/DEA/MACD + VOL from `previewSampleCandles` without mutating existing `previewSampleCandles` OHLCV), and upgrade UI & preview canvas while preserving all existing public APIs.

### Test Files
- Minimal count sync in `CandleGlyphStyleTests.swift` and `SettingsChartStyleViewTests.swift` (`12` → `19`).
- New standalone `ios/Contracts/Tests/KlineTrainerContractsTests/Render/NonBarCandleGlyphStyleTests.swift`
- New standalone `ios/Contracts/Tests/KlineTrainerContractsTests/Render/SubChartBarStyleTests.swift`
- New standalone `ios/Contracts/Tests/KlineTrainerPersistenceTests/SubChartBarStylePersistenceTests.swift`

---

## Verification Plan
1. `swift test --package-path ios/Contracts`
2. `./scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` (`blocking=0`)
3. Mac Catalyst full test run + sync `.github/scripts/catalyst-uikit-baseline.txt`, `catalyst-total-baseline.txt`, `catalyst-gate.test.sh`, and fixtures + `bash .github/scripts/catalyst-gate.test.sh` + `bash .github/scripts/catalyst-gate.sh <log>` (`GATE PASS`, 0 warnings)
4. `xcodebuild build` for `generic/platform=iOS Simulator`, concrete iPhone Simulator, and concrete iPad Simulator
5. Independent L2 Pre-PR Review (`review-routing`)

---

## L2 Plan Review Ledger
- **Review:** Plan (`docs/superpowers/plans/2026-12-14-wp-a1b-non-bar-kline-and-subchart-styles.md`)
- **Tier:** L2 — Deep
- **Reviewer requested:** `omp_review / opencode-go / glm-5.3 / high`
- **Runtime observed:** `opencode-go / glm-5.3`, stopReason=`stop`, exit=0
- **Rounds:** 1 / 3 / 6
- **Outcome:** `PASS` (0 Critical, 0 Major, 3 Minor, 2 Suggestion)
- **Dispositions:** Adopted Minor 1 (pre-declared `SettingsChartStyleSelection.swift` & `SettingsChartStyleHostPreview.swift` split for <500-line SwiftLint compliance), Minor 2 (clarified deterministic EMA12/EMA26/DIF/DEA/MACD computation in `linkedPreviewData`), Minor 3 (explicitly noted polyline-only sub-charts unaffected), Suggestion 4 (`numericValue` instead of `rawValue`), and Suggestion 5 (explicitly documented `KLineView+SubCharts.swift` internal dispatch reading `self.renderState.subChartBarStyle`).

---

## L2 Pre-PR Review Ledger
- **Round 1:**
  - **Target commit:** `14c8f4bf1f4ee97900923f2649258a6223daab5d` (diff against `origin/main` `b19172dd`)
  - **Tier / Reviewer:** `L2 — Deep` (`omp / opencode-go/glm-5.3 / high`, exit=0)
  - **Outcome:** `VERDICT: PASS` (0 Critical, 0 Major, 2 Minor, 4 Suggestion)
  - **Dispositions:** Resolved Minor 1 (`SettingsChartStyleView.swift` dead `summarySubtitle(for:)` overload deleted), Minor 2 (`SettingsChartStyleHostPreview.swift` macOS host canvas fidelity aligned for `extremeEnvelope`, `openCloseRibbon`, `statisticalErrorBar`), Suggestion 1 (`SubChartBarUIKitRenderer.swift` color lookup cached outside loops), and Suggestion 4 (`Theme.swift` `SubChartBarAlpha.lollipopStem = 0.65`); synced `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` (`1864→2941`) for `FinalizeFailureAlertSourceGuardTests`.
- **Round 2 (Delta Confirmation):**
  - **Target commit:** `13bc666c8a07d2dc657d46034d5462e5d5488d79` (delta `14c8f4bf..HEAD`, all post-edit verification gates re-run and green)
  - **Tier / Reviewer:** `L2 — Deep` (`omp / opencode-go/glm-5.3 / high`, exit=0)
  - **Outcome:** `VERDICT: PASS` (0 Critical, 0 Major, 2 non-blocking host-only Minor cosmetic notes in `SettingsChartStyleHostPreview.swift`, 1 pre-existing Suggestion)
