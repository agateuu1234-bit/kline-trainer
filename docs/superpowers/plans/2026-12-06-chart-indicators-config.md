# 经典技术指标库、参数自定义与 0/1/2 副图槽位实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在纯客户端 Swift 层实现经典技术指标库（MA/EMA/BOLL/VOL/MACD/KDJ/RSI/WR/ATR/OBV）、参数自定义、动态 0/1/2 副图槽位几何、持久化与首页/训练双入口配置同步。

**Architecture:** 新增 `KlineTrainerContracts/Indicators/` 纯值层负责 `ChartIndicatorConfig` 容错模型、`IndicatorCalculator` 因果安全计算（支持 `PartialAggregateCandle` 末根覆盖）、WCAG 色板、副图坐标/图例纯布局与 `TrainingEngine` 面板级缓存；`ChartPanelFrames` 退化锚定与 `RenderStateBuilder` 无条件重建 `PriceRange` 保证零侵入兼容既有 `AxisGridLayout` / `CrosshairLayout` / `DrawingLoupeLayout`；UI 层通过 `SettingsChartIndicatorsView` 与 `TrainingIndicatorQuickSheet` + `ChartIndicatorSync` 实现双向同步与防抖持久化。

**Tech Stack:** Swift 6 / SwiftUI / UIKit (`#if canImport(UIKit)`) / GRDB / Swift Testing / XCTest

**Spec:** [docs/superpowers/specs/2026-12-06-chart-indicators-config-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/docs/superpowers/specs/2026-12-06-chart-indicators-config-design.md)

## Global Constraints

1. **零后端/零迁移边界**：100% 纯客户端实时计算，零后端改动、零训练组/AppDB Schema 迁移、不修改 `CONTRACT_VERSION`、不改 `D1` `periodCombos`。
2. **并行隔离禁区（严禁修改，严格只读）**：
   - 轨道 C（`C1.5`）：`ios/Contracts/Sources/KlineTrainerContracts/Models.swift`、`TickEngine.swift`、`Models/TrainingSetPeriodSemantics.swift`、`Render/PartialAggregateCandle.swift`、`Drawing/TimeRulerMetrics.swift`、`Render/AxisGridLayout.swift`、`UI/TradeActionBar.swift`、`Render/CrosshairSidebarContent.swift`、`backend/**`。
   - 轨道 A（`A1.5`）：`ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`、`Drawing/DrawingSession.swift`、`Drawing/DrawingEditRouter.swift`、`UI/DrawingSettingsPopover.swift`、`UI/SettingsDrawingDefaultsView.swift`、`UI/DrawingSnapLoupeControlsView.swift`。
3. **编译与质量铁律（`.swiftlint.yml` + Catalyst G4 棘轮）**：
   - `ios/Contracts/Sources/**` **零编译器警告**（Catalyst 门禁 G4 见到任意 warning 即 FAIL）。
   - 新增代码禁止强制解包（`!`）、函数 ≤ 60 行、圈复杂度 ≤ 10、参数 ≤ 6、类型 ≤ 350 行、文件 < 500 行、行宽 ≤ 140 字符；使用具名 `struct` 替代 4 元组。
   - `SettingsPanel.swift` 须保持 < 500 行（受 `SettingsDrawingDefaultsSourceGuardTests` 守卫）。
   - `TrainingView.swift` 须完全遵守 `TrainingViewShellSourceGuardTests`：`onChange(of: engine.drawingSession.drawingModeActive) { _, _ in ... }` 闭包体不得含 `if `，保留 `showsFloatingDrawingTool` / `showsActivePanelHighlight` 与 `toggleDrawing()` 结构。
4. **Catalyst UIKit 与总用例基线守卫**：优先编写跨平台 host 可测（无 `#if canImport(UIKit)` 门槛）的单元测试；若新增任何 `#if canImport(UIKit)` `@Test` 或导致 Catalyst 用例总数相对 `.github/scripts/catalyst-total-baseline.txt` 增幅超过 `±30`（`catalyst-gate.sh` G7/G8 守卫），须同步更新 `.github/scripts/catalyst-uikit-baseline.txt`（经 `uikit-expected-tests.py`）和/或 `.github/scripts/catalyst-total-baseline.txt`（记录实际总数并在 PR 说明），并确保 `bash .github/scripts/catalyst-gate.test.sh` 通过。

## Review Focus

以下五类最易击穿实现的边界条件须在对应 Task 的单测中显式钉死：
1. **部分损坏 JSON 与类型混淆（Task 1）**：`decodeTolerant` 遇到布尔值伪装成数字（`{"period": true}`）、数组单槽损坏、缺键、`NaN`/越界值或 `fast >= slow` 时，必须仅坏字段/槽位回落默认而不整树丢失合法字段或抛出 `.dbCorrupted`。
2. **因果零前窥、半根聚合与数值污染（Task 2）**：序列头部不足暖机期、`NaN`/`±Inf`、零成交量与连续平盘输入必须安全返回 `nil` 或合规夹取中性值且不得污染后续有效窗口；`lastCandleOverride` 结果必须与显式替换末根的切片完全一致。
3. **非 partial 路径下旧 `PriceRange` 包络逃逸与槽位空洞（Task 3 / Task 4）**：关闭局部聚合或回看历史时切换 `nakedMode = true`，主图 `PriceRange` 绝不能继续被 `candle.ma66` / `candle.bollUpper/Lower` 撑开；`subChart1 = .none` 且 `subChart2 = .macd` 时，`subCharts[0].frame` 必须紧缩至底部 `frames.volumeChart`（占 25% 高度）且无留白空洞。
4. **首帧零尺寸 `@Observable` 订阅丢失与 P4 裸 K 放大镜一致性（Task 5）**：`ChartContainerView.Coordinator.rebuildRenderState` 必须在 `bounds.width > 0` 早退前读取 `engine.chartIndicatorConfig`；放大镜渲染需区分「训练期纯裸 K（`MainChartOverlayData.empty`，不画任何叠加）」与「设置页预览兜底（`mainOverlayData == nil`）」。
5. **窄屏 375pt 顶栏布局与双向异步防抖不回环（Task 6）**：训练顶栏指标按钮不得破坏 375pt 标的名/指标行定宽预算与 `TrainingViewShellSourceGuardTests` 守卫；训练内改指标需即时更新 `engine` 并经 `ChartIndicatorSync` 单调代次异步落盘，`loadError != nil` 时保留会话内生效并给出诚实提示。

---

## File Structure

### 新建文件（生产）
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift`：主/副图配置模型、默认值、`normalized()`、`decodeTolerant(from:)`、`encodeJSONString()`、摘要文本。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift`：纯 Swift 10 类指标因果计算（主图 MA/EMA/BOLL 与共享基础函数）。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+SubCharts.swift`：副图指标计算（VOL+MA、MACD、KDJ、RSI、WR、ATR、OBV+MA），控制单文件 < 500 行。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift`：白天/夜间 WCAG ≥ 3.0:1 色板与 UIKit/SwiftUI 桥接。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift`：主图/副图/参考线渲染数据包值类型。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift`：7 类副图分割线、参考线与左缘刻度标签纯布局计算。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`：主/副图顶部实时指标数值栏纯格式化布局（常态末根 / 十字星吸附根 / 暖机 `--` / 裸 K 隐藏）。
- `ios/Contracts/Sources/KlineTrainerContracts/Indicators/PanelIndicatorCache.swift`：`PartialTipFingerprint`、`IndicatorCacheKey`、`ComputedPanelIndicators` 与切片投影。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+SubCharts.swift`：动态副图绘制（分割线、参考线、VOL 柱+均量、MACD 柱+双线、KDJ/RSI/WR/ATR/OBV 折线）。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`：主/副图顶部紧凑彩色数值栏绘制。
- `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorSync.swift`：双向同步、代次防并发乱序与 `loadError` 降级提示纯状态协调器。
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift`：首页「设置 → 看盘指标设置」二级页与入口行。
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift`：副图槽位选择与 7 类参数编辑器子视图（保持视图文件小巧）。
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift`：训练/复盘顶栏轻量快捷浮层。

### 修改文件（生产）
- `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift`：`AppSettings` 增加 `chartIndicatorConfig`（含默认值 + 自动 `normalized()`）。
- `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`：新增 `keyChartIndicatorConfig` 容错读写、默认删键与 `repairAllToDefaults` 清理。
- `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`：`InMemorySettingsDAO` 规范化与 `resetCapital` 保留 `chartIndicatorConfig`。
- `ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift`：`ChartPanelFrames.split(in:subChartCount:)`、`activeSubChartFrames(subChartCount:)`、`PriceRange.calculate(from:overlayValues:)`。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/MainChartLayout.swift`：通用 `polylineSegments(values:startIndex:mapper:)`。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartLayout.swift`：通用 `polylineSegments(values:startIndex:mapper:)` 与 `macdBars(values:startIndex:mapper:)`。
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`：`chartIndicatorConfig` 与 `@ObservationIgnored` 面板缓存。
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` / `+Epochs.swift` / `+Replay.swift` / `+Review.swift`：全 5 处激活点（覆盖 6 大入口）注入 `seedChartIndicatorConfig(on:)`。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`：增加带默认值的 `indicatorConfig`、`mainOverlayData`、`subCharts`。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`：动态副图高度、`PartialAggregateCandle` 末根覆盖、无条件重建 `PriceRange`、紧凑 zip `subCharts`。
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift` / `KLineView+Candles.swift` / `KLineView+AxisGrid.swift`：退役硬编码指标调用与旧副图标签，接入动态主/副图与图例绘制。
- `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift` / `Render/DrawingLoupeView.swift` / `Render/ChartContainerView.swift`：观察订阅与 P4 放大镜叠加同步。
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift` / `SettingsPanel.swift` / `TrainingView.swift`：双入口路由挂载与顶栏按钮。

### 新建/修改文件（测试）
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorConfigTests.swift`
- `ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOIndicatorConfigTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorTests.swift`
- `ios/Contracts/Tests/KlineTrainerPersistenceTests/IndicatorFixtureParityTests.swift`（MA66/BOLL(20,2) 与 `FixtureIndicatorMath` / 已导入 fixture 预计算列容差对拍，因 `FixtureIndicatorMath` 归属 `KlineTrainerPersistence` 模块）
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorColorPaletteTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`
- `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorIndicatorConfigSeedingTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift`（扩展）
- `ios/Contracts/Tests/KlineTrainerContractsTests/UI/ChartIndicatorSyncTests.swift`
- `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`

---

## Tasks

### Task 1: `ChartIndicatorConfig` 模型、规范化与容错持久化

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift:438-485`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift:7-44,103-157,210-235`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:462-527`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/ChartIndicatorConfigTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOIndicatorConfigTests.swift`

**Interfaces:**
- Produces:
  - `MovingAverageLineConfig`, `BOLLConfig`, `MainChartIndicatorConfig`, `SubChartIndicatorType`, `VOLParams`, `MACDParams`, `KDJParams`, `RSIParams`, `WRParams`, `ATRParams`, `OBVParams`, `SubChartIndicatorParams`, `ChartIndicatorConfig`
  - `ChartIndicatorConfig.default`, `.normalized() -> ChartIndicatorConfig`, `.decodeTolerant(from: String?) -> ChartIndicatorConfig`, `.encodeJSONString() -> String?`, `.activeSubCharts: [SubChartIndicatorType]`, `.subChartCount: Int`, `.settingsRowSummary() -> String`, `.layoutRatioSummary() -> String`
  - `AppSettings.chartIndicatorConfig: ChartIndicatorConfig`

- [ ] **Step 1: Write failing tests for config normalization, tolerant decoding, and DAO persistence**
  编写 `ChartIndicatorConfigTests.swift`（覆盖默认值、MA66/BOLL 默认开启、6/6 槽位对齐、边界 clamp、`fast >= slow` 修正、BOLL multiplier `NaN`/两位小数、`normalized()` 幂等性、`decodeTolerant` 坏 JSON / 空串 / 类型错位 / JSON Bool `true` 当整数 / 单槽位损坏不影响兄弟槽位保留）与 `SettingsDAOIndicatorConfigTests.swift`（真实 SQLite 往返、默认值删键保持 settings 4 行、腐坏 JSON 不抛 `.dbCorrupted`、`repairAllToDefaults` 清理、`InMemorySettingsDAO.resetCapital` 保留自定义配置）。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorConfigTests|SettingsDAOIndicatorConfigTests"`
  Expected: FAIL（`ChartIndicatorConfig` 与 `AppSettings.chartIndicatorConfig` 未定义）。

- [ ] **Step 3: Implement `ChartIndicatorConfig.swift`, `AppState.swift`, `SettingsDAOImpl.swift`, and `InMemoryFakes.swift`**
  按 Spec §3 实现全值模型与基于 `JSONSerialization` 的逐字段容错解码（用辅助函数拆分各子字典/数组解码，严格用 `CFGetTypeID` / `CFBooleanGetTypeID()` 拒绝 JSON `true`/`false` 混入整数/浮点字段）；更新 `AppSettings` 默认参数与 `SettingsDAOImpl` / `InMemorySettingsDAO`。

- [ ] **Step 4: Run tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorConfigTests|SettingsDAOIndicatorConfigTests|DefaultSettingsDAOTests|AppSettingsDefaultTests"`
  Expected: PASS（含已有 `DefaultSettingsDAOTests` 4 行校验全绿）。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(indicators): add ChartIndicatorConfig model and tolerant persistence"`

---

### Task 2: 纯 Swift 实时计算引擎（`IndicatorCalculator`）与 WCAG 色板（`IndicatorColorPalette`）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator+SubCharts.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorCalculatorTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/IndicatorFixtureParityTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorColorPaletteTests.swift`

**Interfaces:**
- Consumes: `KLineCandle`, `MovingAverageLineConfig`, `VOLParams`, `MACDParams`, `KDJParams`, `RSIParams`, `WRParams`, `ATRParams`, `OBVParams`, `AppColorRGBA`, `AppColorScheme`, `AppPalette`
- Produces:
  - `IndicatorCalculator`: `ma`, `ema`, `boll`, `vol`, `macd`, `kdj`, `rsi`, `wr`, `atr`, `obv`（均接收因果切片 `ArraySlice<KLineCandle>` + 可选 `lastCandleOverride: KLineCandle?`）
  - `BOLLResult`, `MACDResult`, `KDJResult`, `VOLResult`, `VOLLineSeries`, `OBVResult`
  - `IndicatorColorToken`, `IndicatorColorPalette.rgba(for:scheme:)` 及 UIKit/SwiftUI 条件桥接

- [ ] **Step 1: Write failing tests for all 10 indicators, fixture parity, and WCAG color contrast**
  编写 `IndicatorCalculatorTests.swift`（覆盖 10 类指标手工黄金基准值、暖机期 `nil` 首有效索引、`MACD(12,26,9)` 标准暖机 25/33、平盘除零、`volume == 0`、`NaN`/`±Inf` 脏值注入不传播且恢复后正确重播种、`lastCandleOverride` 与显式替换拷贝全等且不污染前序历史、3,000 根性能冒烟测试）、`IndicatorFixtureParityTests.swift`（在 `KlineTrainerPersistenceTests` 目标下验证 `IndicatorCalculator` 的 `MA66` 与 `BOLL(20, 2.0)` 相对 `FixtureIndicatorMath` 及 fixture 蜡烛预计算列误差 `< 1e-4`）与 `IndicatorColorPaletteTests.swift`（遍历 `.light`/`.dark` 全部线色对 `AppPalette.forScheme(scheme).background` 验证 WCAG 相对亮度对比度 `>= 3.0`，且槽位 4 复用 `ma66`）。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "IndicatorCalculatorTests|IndicatorFixtureParityTests|IndicatorColorPaletteTests"`
  Expected: FAIL（类型未定义）。

- [ ] **Step 3: Implement `IndicatorCalculator.swift`, `IndicatorCalculator+SubCharts.swift`, and `IndicatorColorPalette.swift`**
  按 Spec §4.2 与 §7 实现 10 类公式与双套色板，保持每文件 < 500 行、每函数 ≤ 60 行、无 force unwrap；使用共享序列读取助件直接读取 `candles` + `lastCandleOverride` 避免拷贝。

- [ ] **Step 4: Run tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "IndicatorCalculatorTests|IndicatorFixtureParityTests|IndicatorColorPaletteTests|FixtureIndicatorMathTests"`
  Expected: PASS。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(indicators): implement IndicatorCalculator and WCAG IndicatorColorPalette"`

---

### Task 3: 动态 0/1/2 副图几何、`IndicatorRenderData`、`SubChartAxisLayout` 与 `IndicatorLegendLayout`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift:22-43,79-110`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/SubChartAxisLayout.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/MainChartLayout.swift:59-98`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/SubChartLayout.swift:53-108`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`

**Interfaces:**
- Consumes: `ChartPanelFrames`, `PriceRange`, `NonDegenerateRange`, `CoordinateMapper`, `IndicatorMapper`, `SubChartIndicatorType`, `IndicatorColorToken`, `CrosshairLayout`, `AxisGridLayout`
- Produces:
  - `ChartPanelFrames.split(in rect: CGRect, subChartCount: Int) -> ChartPanelFrames`
  - `ChartPanelFrames.activeSubChartFrames(subChartCount: Int) -> [CGRect]`
  - `PriceRange.calculate(from candles: ArraySlice<KLineCandle>, overlayValues: [Double]) -> PriceRange`
  - `IndicatorLineSeries`, `BOLLSeries`, `MainChartOverlayData`（`maSeries`, `emaSeries`, `boll` 与 `allOverlayFiniteValues` **均严格仅从当前可见窗口切片 `viewport.startIndex ..< startIndex + visibleCount` 生成**，严禁携带窗口外历史指标值污染 `PriceRange`；提供 `.empty` 供裸 K 显式标识）、`SubChartReferenceLine`, `SubChartRenderData`
  - `SubChartAxisLayout.resolve(subChart:displayScale:) -> SubChartAxisResolved`
  - `IndicatorLegendLayout.buildMain(...)`, `.buildSubChart(...)`
  - 共享折线分段助件 `IndicatorPolylineBuilder.segments(values:startIndex:mapX:mapY:)`（放在 `IndicatorRenderData.swift`，供 `MainChartLayout.polylineSegments(values:startIndex:mapper:)` 与 `SubChartLayout.polylineSegments(values:startIndex:mapper:)` 复用以消除重复逻辑），以及 `SubChartLayout.macdBars(values:startIndex:mapper:)`

- [ ] **Step 1: Write failing tests for 0/1/2 panel split, crosshair vertical span, dynamic PriceRange, subchart axis and legend formatting**
  编写 `DynamicChartGeometryTests.swift`（0/1/2 副图比例与 `mainChart.minY == rect.minY`/`macdChart.maxY == rect.maxY`/`mainChart.width == rect.width` 不变量、`CrosshairLayout.resolve` 0/1/2 竖线贯穿全高不越界、`PriceRange.calculate(from:overlayValues:)` 裸 K 收缩 / MA / BOLL 包络 / 平盘 / 非有限过滤、7 类副图 `SubChartAxisLayout` 参考线与刻度标签、通用 `polylineSegments` 与 `macdBars` 按 `startIndex` 对齐断段）与 `IndicatorLegendLayoutTests.swift`（末根常态 / 十字星吸附根 / `--` 暖机占位 / 裸 K 空数组）。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "DynamicChartGeometryTests|IndicatorLegendLayoutTests"`
  Expected: FAIL。

- [ ] **Step 3: Implement `Geometry.swift` extensions, `IndicatorRenderData.swift`, `SubChartAxisLayout.swift`, `IndicatorLegendLayout.swift`, and `MainChartLayout`/`SubChartLayout` generic helpers**
  实现零侵入退化矩形 `CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0)` 与 7 类副图值域/参考线解析，不改动被隔离的 `AxisGridLayout.swift` 和 `CrosshairSidebarContent.swift`。

- [ ] **Step 4: Run tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "DynamicChartGeometryTests|IndicatorLegendLayoutTests|GeometryTests|CrosshairLayoutTests|MainChartLayoutTests|SubChartLayoutTests"`
  Expected: PASS。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(geometry): add 0/1/2 ChartPanelFrames, dynamic PriceRange, subchart axis and legend layouts"`

---

### Task 4: `TrainingEngine` 缓存、`KLineRenderState`、`RenderStateBuilder` 与 `TrainingSessionCoordinator` 全局注入

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Indicators/PanelIndicatorCache.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:80-115`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:95-183`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift:52-78`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift:166-220`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift:334-349`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift:49-115`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift:44-182,505-553`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/RenderStateBuilderIndicatorTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorIndicatorConfigSeedingTests.swift`

**Interfaces:**
- Consumes: `ChartIndicatorConfig`, `IndicatorCalculator`, `IndicatorRenderData`, `SubChartAxisLayout`, `ChartPanelFrames`, `PriceRange`, `PartialAggregateCandle`
- Produces:
  - `TrainingEngine.chartIndicatorConfig: ChartIndicatorConfig`（设值自动 `normalized()`）
  - `TrainingEngine.computedIndicators(for:period:candles:currentIdx:partialCandle:) -> ComputedPanelIndicators`
  - `TrainingSessionCoordinator.seedChartIndicatorConfig(on: TrainingEngine)`
  - `KLineRenderState(..., indicatorConfig:, mainOverlayData:, subCharts:)`
  - `RenderStateBuilder.makeViewport(..., subChartCount: Int = 2)`

- [ ] **Step 1: Write failing tests for dynamic RenderStateBuilder, non-partial PriceRange shrinkage, slot compaction, cache hit, and coordinator seeding**
  编写 `RenderStateBuilderIndicatorTests.swift`（0/1/2 副图高度分配；非 partial 历史状态切换 `nakedMode` 后 `viewport.priceRange` 严禁被 `candle.ma66/boll*` 撑开；**窗口外历史极端 MA/BOLL 值绝不撑开当前可见 `viewport.priceRange`（验证 `allOverlayFiniteValues` 仅取可见切片）**；对称覆盖副图排布矩阵——默认双副图 `VOL+MACD`、仅有槽位 1（`slot2 == .none` 时占底 25% `frames.volumeChart`）与仅有槽位 2（`slot1 == .none && slot2 == .macd` 时 `subCharts.count == 1 && subCharts[0].frame == frames.volumeChart`）；聚合 K 线无论是否停留在末根都实时影响前向因果指标；pan/pinch/crosshair 命中缓存无重算；`nakedMode == true` 输出 `MainChartOverlayData.empty`）与 `CoordinatorIndicatorConfigSeedingTests.swift`（覆盖 `startNewNormalSession`、`resumePending`、`replay`、`resumePendingReplay`、`review`、`resumePendingReview` 全部 6 入口注入自定义指标配置，且 Replay clean-skip 回归不被破坏）。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "RenderStateBuilderIndicatorTests|CoordinatorIndicatorConfigSeedingTests"`
  Expected: FAIL。

- [ ] **Step 3: Implement `PanelIndicatorCache.swift`, `TrainingEngine` cache, `TrainingSessionCoordinator` seeding, `KLineRenderState`, and `RenderStateBuilder`**
  注意：
  - `RenderStateBuilder.make` 在所有路径（含非 partial 路径）无条件用 `PriceRange.calculate(from: slice, overlayValues: mainOverlayData?.allOverlayFiniteValues ?? [])` 重建 `renderViewport`；
  - `nakedMode == true` 时 `mainOverlayData = .empty`（非 `nil`），保留 `KLineRenderState.empty.mainOverlayData == nil` 语义以区分训练裸 K 与设置页预览兜底。

- [ ] **Step 4: Run tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "RenderStateBuilderIndicatorTests|CoordinatorIndicatorConfigSeedingTests|RenderStateBuilderTests|DrawingSessionGlobalDefaultsTests"`
  Expected: PASS。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(render-state): wire panel indicator cache, dynamic subcharts, and coordinator seeding"`

---

### Task 5: UIKit 渲染管线替换、实时数值栏、`ChartContainerView` 观察订阅与 P4 局部放大镜同步

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+SubCharts.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift:111-172`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Candles.swift:33-80`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+AxisGrid.swift:27-38`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift:7-66,184-262`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift:70-85`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift:206-249,725-773`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift`

**Interfaces:**
- Consumes: `KLineRenderState.mainOverlayData`, `.subCharts`, `.indicatorConfig`, `SubChartAxisLayout`, `IndicatorLegendLayout`, `IndicatorColorPalette`
- Produces:
  - `KLineView.drawMainOverlays(...)`, `KLineView.drawSubCharts(...)`, `KLineView.drawIndicatorLegends(...)`
  - `DrawingLoupeState(..., mainOverlayData: MainChartOverlayData? = nil)`
  - `DrawingLoupeLayout.buildState(..., mainOverlayData: MainChartOverlayData? = nil)` & `buildPendingPolylineState(..., mainOverlayData: MainChartOverlayData? = nil)`

- [ ] **Step 1: Extend failing host tests in `DrawingLoupeGeometryTests.swift`**
  补充测试用例：0/1/2 副图改变 `sourceViewport.mainChartFrame.height` 时 `DrawingLoupeLayout.zoomedMapper` 纵向跨度按高度比等比响应；`buildState` 与 `buildPendingPolylineState` 透传 `mainOverlayData`（含 `MainChartOverlayData.empty` 裸 K 态）。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "DrawingLoupeGeometryTests"`
  Expected: FAIL（`mainOverlayData` 参数/字段尚未存在）。

- [ ] **Step 3: Implement UIKit rendering files, `ChartContainerView` subscription, and P4 Loupe sync**
  - `KLineView.swift`：移除旧 `drawMA66`/`drawBOLL`/`drawVolume`/`drawMACD` 直接调用；**明确退役 `AxisGridLayout.resolve(...)` 合并出的 `volumeAxis`/`macdZero` 网格线与标签**——在 `!renderState.visibleCandles.isEmpty` 时直接调用同模块内部函数 `AxisGridLayout.priceTicks(mapper:)`、`AxisGridLayout.timeTicks(mapper:candles:period:frames:)`、`AxisGridLayout.periodLabel(period:frames:)`（绝不再在动态槽位或 0 副图中绘制静态遗留量图/MACD 网格线或标签）；统一接入 `drawMainOverlays`、`drawSubCharts`、`drawAxisLabels(...)`、`drawIndicatorLegends`，然后再画 `drawCrosshair`。（注：相对于 Spec §6.3 的“兼容 `.empty` 场景保留旧标签”表述，因 `.empty` 含空 `visibleCandles` 本身不画任何网格标签，本计划统一始终走动态副图网格与标签绘制，消除死分支。）
  - `KLineView+AxisGrid.swift` & 显式组装 `AxisGridResolved`：`KLineView.swift` 直接调用同模块 `AxisGridLayout.priceTicks(mapper:)`、`timeTicks(mapper:candles:period:frames:)`、`periodLabel(period:frames:)` 按成员构造 `AxisGridResolved`（`volumeLabel: nil, macdZeroLabel: nil, gridLines: price.gridLines + time.gridLines`，不改 `AxisGridLayout.swift`）；`drawAxisLabels(ctx:resolved:includeLegacySubChartLabels: Bool = false)` 默认仅绘制 `priceLabels`、`timeLabels`、`periodLabel`。
  - 在可跨平台 host 直跑的 `SettingsChartIndicatorsSourceGuardTests`（而非仅 Catalyst 的 `#if canImport(UIKit)` 测试）中增加断言：确认 `KLineView.swift` 已不再直接调用 `AxisGridLayout.resolve` / `drawMA66` / `drawBOLL` / `drawVolume` / `drawMACD`。
  - `KLineView+Candles.swift`：新增 `drawMainOverlays` 渲染 MA/EMA/BOLL（保留旧 `drawMA66`/`drawBOLL` 供 `DrawingLoupeCanvasView` 在 `mainOverlayData == nil` 时兜底）。
  - `KLineView+SubCharts.swift` & `KLineView+IndicatorLegend.swift`：实现副图分割线/参考虚线/7 类绘图及主/副图顶部紧凑数值栏（均严格遵循 `saveGState`/`restoreGState` 配对、单点段跳过、右上角周期角标避让）。
  - `ChartContainerView.swift`：`rebuildRenderState(bounds:)` 在 `bounds` guard 之前显式读取 `_ = engine.chartIndicatorConfig`；在两个 `syncLoupeForResolved*` 透传 `mainOverlayData: view.renderState.mainOverlayData`。
  - `DrawingLoupeView.swift`：若 `let overlay = state.mainOverlayData`（非 nil），按 `overlay` 渲染（空则不画叠加）；仅当 `mainOverlayData == nil`（设置页预览）走旧 `drawMA66`/`drawBOLL` 兜底。

- [ ] **Step 4: Run host tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "DrawingLoupeGeometryTests|RenderStateBuilderIndicatorTests|KLineViewCompileTests"`
  Expected: PASS。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(render): render dynamic main overlays, 0/1/2 subcharts, legends, and loupe sync"`

---

### Task 6: 双入口 UI（首页「看盘指标设置」二级页、训练顶栏快捷浮层与双向同步）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorSync.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift:5-12`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift:245-300`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:100-115,440-632`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/ChartIndicatorSyncTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`

**Interfaces:**
- Consumes: `ChartIndicatorConfig`, `SettingsStore`, `TrainingEngine`, `HomeSurfaceTheme`, `IndicatorColorPalette`
- Produces:
  - `ChartIndicatorSync`（即时更新 `engine.chartIndicatorConfig` + 代次防并发乱序持久化 + `loadError` 降级提示 + 外部变更防回环）
  - `SettingsRoute.chartIndicators`、`SettingsChartIndicatorsEntryRow`、`SettingsChartIndicatorsView`、`TrainingIndicatorQuickSheet`

- [ ] **Step 1: Write failing tests `ChartIndicatorSyncTests.swift` and `SettingsChartIndicatorsSourceGuardTests.swift`**
  `ChartIndicatorSyncTests` 验证：即时应用到 `engine`、异步落盘至 `SettingsStore`、快速连续变更代次收敛不回滚旧值、`settings.loadError != nil` 时内存生效且返回会话有效提示、外部 `SettingsStore` 变更同步进 `engine` 且自身回显不循环。`SettingsChartIndicatorsSourceGuardTests` 验证路由、入口行、`SettingsPanel.swift` 行数 `< 500`、设置页遵循 `HomeSurfaceTheme` 且不耦合交易引擎、训练顶栏挂载「指标」按钮及 `.sheet` 且不违背 `TrainingViewShellSourceGuardTests`。

- [ ] **Step 2: Run test to verify it fails**
  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorSyncTests|SettingsChartIndicatorsSourceGuardTests"`
  Expected: FAIL。

- [ ] **Step 3: Implement `ChartIndicatorSync.swift`, settings views, `TrainingIndicatorQuickSheet.swift`, and wire `SettingsRoute`, `SettingsPanel`, `TrainingView`**
  严格遵守：
  - `SettingsPanel.swift` 仅在 `appearanceSection` 加 `NavigationLink(value: SettingsRoute.chartIndicators)` 并在 `destinationView` 加 `case .chartIndicators`，保持 < 500 行；
  - `TrainingView.swift` 顶栏在 Normal/Replay 非画线态（「画图」左侧、`14pt` 间距）与 Review 态（「结束」左侧、`20pt` 间距）挂载紧凑指标图标按钮；使用 `.sheet(isPresented: $indicatorSheetPresented)` + `.presentationDetents([.medium, .large])` 零干扰画线盾几何；不触碰 `showsFloatingDrawingTool`、`showsActivePanelHighlight`、`drawingModeActive` 的 `onChange` 签名与内部分支结构；注意表达式拆分为私有小属性以防 Catalyst Swift 类型检查超时。

- [ ] **Step 4: Run host tests to verify pass**
  Run: `cd ios/Contracts && swift test --filter "ChartIndicatorSyncTests|SettingsChartIndicatorsSourceGuardTests|SettingsDrawingDefaultsSourceGuardTests|TrainingViewShellSourceGuardTests"`
  Expected: PASS。

- [ ] **Step 5: Commit**
  Run (`BypassSandbox: true`): `git add ... && git commit -m "feat(ui): add chart indicators settings page and training quick sheet"`

---

## Verification & Pre-PR Review Checklist (Stage C & Stage D)

1. 隔离审计：`git diff --name-only origin/main...HEAD` 无任何 Track A / Track C 禁区文件或 `backend/**`。
2. Host 全量测试：`cd ios/Contracts && swift test` 全绿。
3. Catalyst 自测与真测+闸门：
   - 同步更新 `.github/scripts/catalyst-total-baseline.txt`（G7 用例总数基线），并在新增 UIKit 测试时运行 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 G8 UIKit 基线；
   - `bash .github/scripts/catalyst-gate.test.sh`；
   - `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log` + `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` 全绿且 `Sources/` 零警告。
4. iOS App 构建：`xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log` 成功。
5. Swift 质量门禁：`./scripts/quality-check.sh --swift` 与 `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint` 均退出 0。
6. 独立 L2 全分支 Pre-PR 评审（`omp / opencode-go / glm-5.3 / high`）：逐轮闭环所有阻塞项至 `PASS`，把 Plan Review Record 与 Pre-PR Review Record 写入文档并汇报用户。

---

## Plan Review Record

```text
Review: 2026-12-06-chart-indicators-config.md (Plan Gate)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[glob, grep, read], stopReason=stop (effort not independently observable in JSONL event fields)
Reason: W3 Plan Gate — cross-module chart geometry, pure indicator math, persistence tolerance, SwiftLint/Catalyst gates, and Track A/C isolation
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED`)**：发现 4 个 Major（`AxisGridLayout.resolve` 仍输出 legacy 量/MACD 网格线、Catalyst G7 `catalyst-total-baseline.txt` 未同步、`FixtureIndicatorMath` 跨目标引用未置入 `KlineTrainerPersistenceTests`、`MainChartOverlayData.allOverlayFiniteValues` 仅取可见切片边界未钉死）与 3 个 Minor。
- **Round 2 (`PASS`)**：4 个 Major 与 Minor 全部闭环验证通过；附带 2 处非阻塞 Minor 澄清（显式组装 `AxisGridResolved`、`KLineView` 源码守卫放入 host-runnable `SettingsChartIndicatorsSourceGuardTests`），已在本节提交前顺手补入 Task 5。

---

## Pre-PR Review Record

```text
Review: feat/chart-indicators-config vs origin/main (Whole-Branch Pre-PR Gate)
Tier: L2
Reviewed Commit SHA: 9f786844e0b5eda77cfb542c85d64c378ddcb076
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[grep, read] (Round 1: [glob, grep, read]), errors=[]
Reason: W3 Pre-PR Gate — whole-branch verification of indicator math, dynamic 0/1/2 geometry, persistence, UI sync, verification gates, and Track A/C isolation
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (3 Minor + 2 Suggestion non-blocking polish items noted below)
```

- **Round 1 (`CHANGES_REQUIRED`, Commit `0dfad4b3e70d8099e3b3b57168fd24777393869f`)**：
  - `C1 (Critical)`：`ChartPanelFrames.split(in:subChartCount:)` 在 0/1 副图时将折叠槽位设为 `.zero`，导致依赖 `frames.macdChart.maxY` 的 `AxisGridLayout.timeTicks` 与 `CrosshairLayout.resolve` 竖线/时间标签错位到 `y = 0`。已在 `9f786844` 通过 `bottomAnchor`（`minX: rect.minX, y: rect.maxY, width: rect.width, height: 0`）修复，并在 `DynamicChartGeometryTests` 新增跨 `0/1/2` 副图回归测试。
  - `M1 (Major)`：`WR` 公式使用负值区间的 `-100...0` 写法，与 Spec §4.2-8 规定的 `(HHV - Close)/(HHV - LLV) * 100`（`0...100`、平盘 `50.0`、参考线 `20/80`）不一致。已在 `9f786844` 在计算器、值域兜底、参考线布局及单测中统一修复。
  - `m4 (Minor)`：已删除零调用遗留文件 `KLineView+Volume.swift` 与 `KLineView+MACD.swift`。
  - `m6 (Minor)`：`TrainingView.swift` 顶部指标入口打开前显式关闭 `tradeStrip` 与 `drawingSettingsPresented`。
  - `m8`：`docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md:54` 基线字符串受 `FinalizeFailureAlertSourceGuardTests.acceptanceDocCountsMatchReality()` 约束，需与 `catalyst-total-baseline.txt` 同步。
- **Round 2 (`PASS`, Commit `9f786844e0b5eda77cfb542c85d64c378ddcb076`)**：
  - 全量验证 `C1`、`M1`、`m4`、`m6` 均彻底闭环，Track A / Track C / `backend/**` 严格零修改，无任何 Critical/Major 遗留问题。
  - 记入非阻塞 polish 观察：`F1`（KDJ 参考线当前为 `20/80`，未含 `50` 中线）、`F2`（RSV/WR 仅校验 `.isFinite`，未对 `close > high` 类脏蜡烛加 `[0, 100]` 钳位）、`F3`（`SubChartLayout.swift:5` 头部旧文件名注释）、`S1`（`IndicatorLegendLayoutTests.swift:66` 测试标题文字）、`S2`（RSI/WR 兜底区间未加 5% 留白）。

### Stage C Verification Summary (at `9f786844e0b5eda77cfb542c85d64c378ddcb076`)
- Host `swift test --disable-sandbox`: `KlineTrainerPersistenceTests`（243 tests / 35 suites + XCTests）与 `KlineTrainerContractsTests`（2357 tests / 284 suites + XCTests）全部通过，0 failures。
- Mac Catalyst `xcodebuild test`: `** TEST SUCCEEDED **`（`2514 tests in 305 suites passed`，`Sources/` 0 compiler warnings）；`catalyst-gate.sh` `GATE PASS`；`catalyst-gate.test.sh` `58/58` 通过。
- iOS Simulator App Build (`KlineTrainer` scheme): `** BUILD SUCCEEDED **`，0 errors。
- Swift Incremental Quality Lint: `blocking=0`。
