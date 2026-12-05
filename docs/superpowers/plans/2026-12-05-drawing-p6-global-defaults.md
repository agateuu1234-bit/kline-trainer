# 轨道 B：画线 P6（主页「画线全局默认设置」）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking progress.

**Goal:** 实现 K-Line Trainer 画线工具扩充 P6「主页画线全局默认设置」，涵盖 11 工具默认样式与全局吸附开关值模型、既有 `settings` key-value 容错持久化、设置菜单入口与 `SettingsDrawingDefaultsView` 二级页（实时纯 SwiftUI `Canvas` 预览 + 既有参数面板复用）、以及 5 大对局入口注入 `DrawingSession`（局内修改不回写全局）。

**Architecture:** 新增平台无关值类型 `DrawingGlobalDefaults`（仅 `Foundation` / `CoreFoundation`），挂载至 `AppSettings` 并经 `SettingsDAOImpl` 以单键 `drawing_global_defaults` 写入既有 `settings` key-value 表（缺键/损坏 JSON 静默容错回落 `.default`，默认值不占冗余行）。在 `DrawingSession` 上最小增量扩展 `snapEnabled`（`public private(set)`）及 `internal` mutators（`seedGlobalDefaults(_:)`、`setSnapEnabled(_:)`），由 `TrainingSessionCoordinator` 在 5 个对局创建/恢复入口统一注入（续局先全局种子再以单槽 `pending.drawingDefaultStyle` 覆盖）。UI 层新增 `SettingsRoute.drawingDefaults`、纯 SwiftUI `SettingsDrawingPreviewCanvas` 与 `SettingsDrawingDefaultsView`（`@MainActor` 本地回显 `draftDefaults` + 120ms 防抖 / 离散即时持久化 `Sendable` 快照，满足 Swift 6 严格并发）。

**Tech Stack:** Swift 6.0 (`swift-tools-version: 6.0`), SwiftUI, Observation, GRDB (`KlineTrainerPersistence`), Swift Testing (`Testing`) & XCTest, Xcode Mac Catalyst & iOS Simulator.

---

## 权威参考、全局硬约束与并行隔离禁区

- **已批准 Spec**：`docs/superpowers/specs/2026-12-05-drawing-p6-global-defaults-design.md`（L2 Spec Review `PASS`，用户已批准）
- **交互定稿原型**：`docs/superpowers/mockups/2026-12-05-drawing-p6-global-defaults.html`（已获用户确认）
- **零 schema / 零契约版本变更**：
  - 严禁修改 `ios/sql/app_schema_v1.sql` 或新增 SQLite 迁移；
  - 严禁修改 `CONTRACT_VERSION`、`DrawingDefaultStyle` 存储字段集合、`PendingTraining` / `PendingReplay` 持久化结构。
- **并行轨道隔离禁区（严禁触碰）**：
  - **轨道 A（P4）**：`TrainingEngine.swift`、`DrawingNodeDrag.swift`、`DrawingNodeGeometry.swift`、`DrawingNodeRenderer.swift`、`ChartContainerView.swift`、`KLineView*.swift`、`RenderStateBuilder.swift`、`DrawingModeBar.swift`、`TrainingView.swift`、`ChartGestureArbiter.swift`
  - **轨道 D（战绩分析）**：`HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter.swift`、`RecordRepository*`、`Analytics*`
  - **其他基建**：`backend/**`、`docs/runbooks/**`、`.github/workflows/**`
- **必须保持全绿的既有源码守卫**：
  1. **G1**（`CoordinatorDefaultStyleSourceGuardTests.swift`）：`Sources/` 内 `setDefaultStyle(` 调用点恰好 5 处（`DrawingSession.seedGlobalDefaults(_:)` 严禁调用 `setDefaultStyle(`）。
  2. **G5**（`PersistenceDecoderBoundaryGuardTests.swift`）：除 `DrawingDefaultStyle.thicknessRange` 外不得再写 `1...5` 字面量；粗细 clamp 全部委托 `DrawingDefaultStyle.sanitized(for:)`。
  3. **G7**（`PersistenceDecoderBoundaryGuardTests.swift`）：除 `DrawingDefaultStyleColumn.swift` 外，`Sources/` 零处 `JSONDecoder().decode(DrawingDefaultStyle`。
  4. **T2b**（`DrawingToolStyleMatrixGuardTests.swift`）：`isRenderableSubType(` 仅允许原 4 文件，UI/Model 新增代码零命中。
  5. **`DrawingSessionSourceGuardTests.swift`**：`DrawingSession` 的全部 mutator（包含新增 `seedGlobalDefaults(_:)`、`setSnapEnabled(_:)`）必须为 `internal`，类体 4 空格层零 `public func`。
  6. **`DrawingStylePanelSourceGuardTests.swift`**：不动 `DrawingStyleParams` / `DrawingTextStyleParams` 闭合签名（不加 `@Sendable`）。
  7. **`SettingsServerViewSourceGuardTests.swift`**：`SettingsPanel.swift` 行数 `< 500`（当前 486 行，仅余 13 行预算），不改 `SettingsPanelDependencies` 签名。
  8. **`TrackDUIViewSourceGuardTests.swift`**：`SettingsPanel.swift` 原始文本（**含注释与字符串**）严禁包含 `"画线默认"` 或 `"P6 规划"`。

**Review Focus（供 Plan Review 重点核查）：**
1. Swift 6 严格并发下 `SettingsDrawingDefaultsView` 的 `@MainActor` 本地回显、`Slider` 防抖、外部同步与 `persistGeneration` 失败回滚逻辑是否无竞态或静默丢改；
2. `SettingsDAOImpl.saveSettings` 与 `DefaultSettingsDAOTests` 既有 4 行 / 5 行物理行数断言是否完全兼容；
3. Replay 新局与续局中 `seedDrawingGlobalDefaults` 与 `captureReplayBaseline` 的调用顺序是否防止非出厂全局默认引发 clean-skip 误判；
4. 跨平台（macOS host `swift test`、`canImport(UIKit)` == true 的 Mac Catalyst 与 iOS Simulator）编译及 `Sources/` 零警告要求是否全覆盖。

---

## Task 1：`DrawingGlobalDefaults` 值类型与容错 JSON 编解码（TDD）

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`

- [ ] **Step 1：先编写 `DrawingGlobalDefaultsTests.swift` 失败测试**

在 `ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift` 编写完整行为测试（使用 `Testing` 框架），覆盖：
1. 出厂默认值矩阵：`DrawingGlobalDefaults.default.snapEnabled == true`、`allConfigurableTools.count == 11`（6+5 顺序）、`geometricTools.count == 10`（含 `.horizontal/.trend/.channel/.rect/.polyline/.golden/.wave/.cycle/.fib/.timeRuler`，不含 `.text/.ray/.time`）；`.golden`/`.wave` 默认 `.segment`，其余 8 个几何工具默认 `.straight`；`textStyle` 默认 `14pt` / `.orange` / `.borderTransparent`。
2. 写入投影与夹取：`setStyle(_:for:)` 对 `.text`/`.ray`/`.time` 为 no-op；对 `.horizontal` 设 `.segment` 会投影为 `.straight`；对 `.trend` 设 `lineSubType: .ray, labelMode: .left` 经 `sanitized(for:)` 归一化为 `.hidden`；`thickness = 0 / 99` 夹取到 `DrawingDefaultStyle.thicknessRange`（`1...5`）；`setTextStyle` 对 `fontSize = 4 / 80` 夹取到 `DrawingTextDefaultStyle.uiFontSizeRange`（`10...28`）。
3. 局部与全量重置：`resetTool(.golden)` 仅恢复 `.golden` 不影响其他几何工具、`.text` 或 `snapEnabled`；`resetTool(.text)` 仅恢复 `.text`；`resetAll()` 将 `snapEnabled` 恢复 `true` 并清空全部 11 工具自定义状态。
4. 状态查询与摘要文案：`isCustomized(for:)`、`.text` 越界初始化对比时先 clamp 再判、`legacy .ray/.time` 返回 `false`、`customizedToolCount` 计数、以及 `settingsRowSummary()` 覆盖 `"吸附开"` / `"吸附关"` / `"已自定义 2 项 · 吸附关"`。
5. 确定性编码与容错解码矩阵：
   - 完整自定义 10 几何工具 + `.text` + `snapEnabled = false` 的 `encodeJSONString()` → `decodeTolerant(from:)` 无损往返；
   - `raw == nil`、空串、纯空白串 → 返回 `.default`；
   - 损坏 JSON / 非字典顶层（`"[]"`, `"123"`, `"{bad"`）→ 返回 `.default`（不抛错）；
   - `version` 缺失、非 Int、JSON boolean `true`、或未来 `version: 2` → 宽容解析已知 v1 字段；
   - `snapEnabled` 为 `0` / `1` / `"false"`（非 JSON boolean）→ 严格拒收并回落 `true`；
   - `geometricStyles` 某工具为数组或损坏对象、含未知键 `"futureTool"` / `".ray"` / `".time"` → 仅损坏项回落默认，其余合法工具与 `textStyle` 无损保留；
   - 单工具内单字段损坏（如 `thickness: true`（CFBoolean）、`thickness: 99`、`lineStyle: "unknown"`、`labelMode: "bogus"`）→ 单字段回落或 `sanitized(for:)` 修正，其余合法字段保留；
   - `textStyle` 单字段损坏 / `fontSize: true`（CFBoolean） / `fontSize: 999` → 容错回落与 clamp 至 `10...28`。

- [ ] **Step 2：运行测试确认尚未定义符号导致红（TDD Red）**

Run:
```bash
swift test --package-path ios/Contracts --filter DrawingGlobalDefaultsTests
```
Expected: 编译失败（`cannot find type 'DrawingGlobalDefaults' in scope`）。

- [ ] **Step 3：实现 `DrawingGlobalDefaults.swift`**

创建 `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`：
- 仅 `import Foundation` 与 `import os.log`（Mac/iOS 通用 CoreFoundation `CFBooleanGetTypeID()` via `Foundation`）；
- **核心类型与接口**：
  - `public struct DrawingGlobalDefaults: Equatable, Sendable`
  - `public static let schemaVersion: Int = 1`
  - `public static let allConfigurableTools: [DrawingToolType]`（11 工具：`.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler, .text`）
  - `public static let geometricTools: [DrawingToolType]`（10 几何工具）
  - `public static func toolDisplayName(for tool: DrawingToolType) -> String`（水平线/趋势线/通道线/箱体/折线/黄金率/波浪尺/周期线/斐波那契/时间尺/标注）
  - `public static func toolShortLabel(for tool: DrawingToolType) -> String`（水平/趋势/通道/箱体/折线/黄金/波浪/周期/斐波/时间/标注）
  - `public var snapEnabled: Bool`
  - `public var geometricStyles: [DrawingToolType: DrawingDefaultStyle]`
  - `public var textStyle: DrawingTextDefaultStyle`
  - `public static let \`default\` = DrawingGlobalDefaults()`
  - `public init(snapEnabled: Bool = true, geometricStyles: [DrawingToolType: DrawingDefaultStyle] = [:], textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle())`（构造即完成全集归一化）
  - `public static func factoryDefaultStyle(for tool: DrawingToolType) -> DrawingDefaultStyle`（`DrawingDefaultStyle().sanitized(for: tool)`）
  - `public func normalized() -> DrawingGlobalDefaults`
  - `public func style(for tool: DrawingToolType) -> DrawingDefaultStyle`
  - `public mutating func setStyle(_ style: DrawingDefaultStyle, for tool: DrawingToolType)`
  - `public mutating func setTextStyle(_ style: DrawingTextDefaultStyle)`
  - `public mutating func resetTool(_ tool: DrawingToolType)`
  - `public mutating func resetAll()`
  - `public func isCustomized(for tool: DrawingToolType) -> Bool`
  - `public var customizedToolCount: Int`
  - `public func settingsRowSummary() -> String`
  - `public func encodeJSONString() -> String?`（先 `normalized()`，用 `JSONSerialization.data(withJSONObject:options: [.sortedKeys])`）
  - `public static func decodeTolerant(from raw: String?) -> DrawingGlobalDefaults`
- **关键守卫对齐**：
  - 严格使用 `DrawingTextDefaultStyle.uiFontSizeRange` 与 `DrawingDefaultStyle.sanitized(for:)`，绝不出现 `1...5` 字面量（G5）、绝不出现 `JSONDecoder().decode(DrawingDefaultStyle`（G7）、绝不出现 `isRenderableSubType(`（T2b）；
  - 解析 Int/Bool 时显式使用 `CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()` 区分 Swift `NSNumber` 中的 Bool 与 Int。

- [ ] **Step 4：运行单元测试与既有守卫验证（TDD Green）**

Run:
```bash
swift test --package-path ios/Contracts --filter 'DrawingGlobalDefaultsTests|PersistenceDecoderBoundaryGuardTests|DrawingToolStyleMatrixGuardTests'
```
Expected: 全部用例通过，零编译警告。

- [ ] **Step 5：Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift
git commit -m "feat(p6): add DrawingGlobalDefaults model and tolerant JSON codec"
```

---

## Task 2：`AppSettings`、`SettingsDAOImpl` 与 `InMemorySettingsDAO` 集成（TDD）

**Files:**
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`

- [ ] **Step 1：在 `DefaultSettingsDAOTests.swift` 与 `InMemoryDBFakesTests.swift` 补齐失败测试**

1. `DefaultSettingsDAOTests.swift` 新增用例（覆盖 Spec §6.1.2）：
   - `test_loadSettings_missing_drawingGlobalDefaults_returns_default`：fresh DB 默认 `.default`；
   - `test_saveSettings_and_load_drawingGlobalDefaults_roundtrip`：写入自定义 10 工具样式 + `.text` 字体/颜色/形式 + `snapEnabled = false` 后 `loadSettings` 完整读回；再覆盖保存 `.default` 时 `drawing_global_defaults` 行被清理、保持与既有 `settings` 行数精简一致；
   - `test_loadSettings_malformed_drawingGlobalDefaults_falls_back_without_throwing`：向 `settings` 插入 `"drawing_global_defaults" = "{corrupted"` 与部分工具损坏 JSON，确认 `db.loadSettings()` 不抛 `.dbCorrupted` 且通过 `SettingsStore(settingsDAO: db)` 可正常加载并继续 `update`；
   - `test_resetCapital_and_resetAllTrainingProgress_preserve_drawingGlobalDefaults`：保存自定义画线默认后，分别执行 `db.resetCapital()` 与 `db.resetAllTrainingProgress(toCapital: 500_000)`，确认 `drawingGlobalDefaults` 完好保留；
   - `test_repairAllToDefaults_clears_drawingGlobalDefaults`：保存自定义画线默认后调用 `db.repairAllToDefaults()`，确认 `loadSettings().drawingGlobalDefaults == .default` 且物理行 `drawing_global_defaults` 已被删除（5 个默认键不变）。
2. `InMemoryDBFakesTests.swift` 新增测试：验证 `InMemorySettingsDAO` 的 `saveSettings` 归一化 `drawingGlobalDefaults`、`resetCapital` 保留 `drawingGlobalDefaults`、`repairAllToDefaults` 置回 `.default`。

- [ ] **Step 2：运行测试确认红（TDD Red）**

Run:
```bash
swift test --package-path ios/Contracts --filter 'DefaultSettingsDAOTests|InMemoryDBFakesTests'
```
Expected: 编译失败（`AppSettings` 尚无 `drawingGlobalDefaults` 成员）。

- [ ] **Step 3：修改 `AppState.swift`、`SettingsDAOImpl.swift` 与 `InMemoryFakes.swift`**

1. `AppState.swift`:
   - `AppSettings` 新增 `public var drawingGlobalDefaults: DrawingGlobalDefaults`；
   - `init(..., backendBaseURL: String? = nil, drawingGlobalDefaults: DrawingGlobalDefaults = .default)`，并在赋值前归一化：`self.drawingGlobalDefaults = drawingGlobalDefaults.normalized()`（或直接赋值，构造与持久化两处均保规范态）；
   - `AppSettings.default` 显式传入 `drawingGlobalDefaults: .default`。
2. `SettingsDAOImpl.swift`:
   - 新增 `private static let keyDrawingGlobalDefaults = "drawing_global_defaults"`；
   - `loadSettings(_ db:)`: `let drawingGlobalDefaults = DrawingGlobalDefaults.decodeTolerant(from: dict[keyDrawingGlobalDefaults])`（不 `throws`）并传入 `AppSettings(...)`；
   - `saveSettings(_ db:settings:)`:
     ```swift
     let normalizedDrawingDefaults = s.drawingGlobalDefaults.normalized()
     if normalizedDrawingDefaults == .default {
         try db.execute(
             sql: "DELETE FROM settings WHERE key = ?",
             arguments: [keyDrawingGlobalDefaults]
         )
     } else if let encodedDrawingDefaults = normalizedDrawingDefaults.encodeJSONString() {
         try db.execute(
             sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
             arguments: [keyDrawingGlobalDefaults, encodedDrawingDefaults]
         )
     }
     ```
     > **为什么默认值删行**：既保持与 `keyBackendBaseURL` 完全一致的最小存储策略，又保证未修改画线设置的调用（包括 `DefaultSettingsDAOTests` 既有用例 3/28 的 `rowCount == 4` 物理断言）100% 零回归。
   - `resetCapital(_ db:)`: 不触碰 `keyDrawingGlobalDefaults`；
   - `repairAllToDefaults(_ db:)`: 追加 `try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [keyDrawingGlobalDefaults])`。
3. `InMemoryFakes.swift` (`InMemorySettingsDAO`):
   - `saveSettings(_:)`: `normalized.drawingGlobalDefaults = s.drawingGlobalDefaults.normalized()`；
   - `resetCapital()`: 传 `drawingGlobalDefaults: settings.drawingGlobalDefaults`；
   - `repairAllToDefaults()`: 保留 `settings = .default`。

- [ ] **Step 4：运行持久化、Fake 与 `AppSettings` 默认值测试（TDD Green）**

Run:
```bash
swift test --package-path ios/Contracts --filter 'DefaultSettingsDAOTests|InMemoryDBFakesTests|AppSettingsDefaultTests|SettingsStore'
```
Expected: 全部用例通过，既有 `test_saveSettings_overwrites_existing` 与 `test_repairAllToDefaults_*` 无回归。

- [ ] **Step 5：Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/AppState.swift ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift
git commit -m "feat(p6): persist DrawingGlobalDefaults in AppSettings and SettingsDAOImpl"
```

---

## Task 3：`DrawingSession` 增量扩展与 5 入口对局注入（TDD）

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DrawingSessionGlobalDefaultsTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`

- [ ] **Step 1：先编写 `DrawingSessionGlobalDefaultsTests.swift` 失败测试**

参考 `CoordinatorDefaultStylePersistTests.swift` 搭建真-DB Coordinator Harness，覆盖 Spec §6.1.3 全量需求：
1. **Unit — `DrawingSession.seedGlobalDefaults` & `setSnapEnabled`**：
   - 验证传入自定义 `DrawingGlobalDefaults`（含 `.horizontal` 青色 Dash2、` .trend` 蓝色线段、`.golden` 紫色、` .text` 20pt/绿色/plain、`snapEnabled = false`）后，`session.snapEnabled == false`、`session.textDefaultStyle` 更新、依次 `activate(tool: .horizontal / .trend / .golden)` 各自命中对应全局默认；
   - `setSnapEnabled(true)` 只改当局，不影响外部值。
2. **新开 Normal / Replay / Review / ResumePendingReview 均由 `SettingsStore` 注入**：
   - 在 `SettingsStore.update` 中设置自定义 11 工具默认与 `snapEnabled = false`，分别调 `startNewNormalSession()`、`replay(recordId:)`、`review(recordId:)`、`resumePendingReview(recordId:)`，验证各自 `engine.drawingSession` 的 `snapEnabled`、`textDefaultStyle` 及切到多个几何工具时的默认样式均匹配全局默认。
3. **Replay clean-skip 关键回归**：
   - 将全局 `.horizontal` 自定义为非出厂值（如 `.cyan` + `.dash2`）后调用 `replay(recordId:)`；
   - 开局未做任何操作直接调用 `try await coordinator.saveProgress(engine: engine)`，验证 `try db.loadReplay() == nil`（`ReplayBaseline` 准确捕获了全局种子后的 `defaultStyle`，未被误判脏写）。
   - 注记：一旦用户在 Replay 中显式调用 `activate(tool:)` 切到另一带有不同全局默认的工具并使 `defaultStyle` 发生变化，该变化按既有 `ReplayBaseline` 契约属“会话默认已切 工具”，可随存档延续（不影响开局零操作 clean-skip 不变量）。
4. **续局单槽兼容（方案 A：`resumePending` / `resumePendingReplay`）**：
   - 全局设 `.horizontal` = 青色、`.trend` = 紫色、`.text` = 22pt、`snapEnabled = false`；
   - 先开局并调用 `engine.drawingSession.setDefaultStyle(savedSessionStyle)`（仅局内修改默认样式到黄色 `.dash3`）并 `saveProgress`；
   - 用同一 DB 重建 Coordinator 并调用 `resumePending()` / `resumePendingReplay(recordId:)`：验证 `resumed.drawingSession.defaultStyle == savedSessionStyle`（保留存档单槽覆盖），同时 `snapEnabled == false`、`textDefaultStyle.fontSize == 22`、切到 `.trend` 仍命中全局紫色（未落在单槽内的其他工具由全局默认补齐）。
5. **局内修改绝不回写全局**：
   - 在局内调 `engine.drawingSession.setDefaultStyle(...)`、`setTextDefaultStyle(...)`、`setSnapEnabled(true)` 并 `saveProgress`，确认 `settingsStore.settings.drawingGlobalDefaults` 原封不动；再新开下一局，依然从主页全局默认初始化。

- [ ] **Step 2：运行测试确认红（TDD Red）**

Run:
```bash
swift test --package-path ios/Contracts --filter DrawingSessionGlobalDefaultsTests
```
Expected: 编译失败（`DrawingSession` 尚无 `snapEnabled` / `seedGlobalDefaults` / `setSnapEnabled`）。

- [ ] **Step 3：实施 `DrawingSession.swift` 与 `TrainingSessionCoordinator*.swift` 改动**

1. `DrawingSession.swift`（紧邻 `defaultStyle` / `stylesByTool` 区域，保持 4 空格缩进且 **绝对不加 `public` 在 `func` 前**，**绝对不调用 `setDefaultStyle(`**）：
   ```swift
   /// P6：当前对局吸附开关（由开局从全局默认种子，局内切换仅作用于当局，绝不回写 SettingsStore）。
   public private(set) var snapEnabled: Bool = true

   /// P6：在开局/续局入口由 TrainingSessionCoordinator 调用，一次性种子 11 工具默认与吸附开关。
   /// 直接写入内部存储字段（不经 `setDefaultStyle(_:)`），既保持 G1 调用点计数，又完整覆盖全部工具。
   func seedGlobalDefaults(_ defaults: DrawingGlobalDefaults) {
       let normalized = defaults.normalized()
       snapEnabled = normalized.snapEnabled
       textDefaultStyle = normalized.textStyle
       stylesByTool = normalized.geometricStyles
       let targetTool = activeDrawingTool ?? .horizontal
       let seededCurrent = normalized.style(for: targetTool)
       fallbackDefaultStyle = seededCurrent
       defaultStyle = seededCurrent
   }

   /// P6：切换当局吸附开关（仅作用于当前会话，供轨道 A 消费）。
   func setSnapEnabled(_ enabled: Bool) {
       snapEnabled = enabled
   }
   ```
2. `TrainingSessionCoordinator.swift`：
   - 新增辅助：
     ```swift
     func seedDrawingGlobalDefaults(on engine: TrainingEngine) {
         engine.drawingSession.seedGlobalDefaults(settings.settings.drawingGlobalDefaults)
     }
     ```
   - `makeAndActivateNormalEngine`：`TrainingEngine.make(...)` 之后、`setActiveSessionCore(...)` 之前调用 `seedDrawingGlobalDefaults(on: engine)`；
   - `resumePending`：在 `let engine = try makeResumedNormalEngine(...)` 后、**既有 `if let s = pending.drawingDefaultStyle` 之前**调用 `seedDrawingGlobalDefaults(on: engine)`。
3. `TrainingSessionCoordinator+Replay.swift`：
   - `makeAndActivateFreshReplay`：`TrainingEngine.make(...)` 之后、**`captureReplayBaseline(from: engine)` 之前**调用 `seedDrawingGlobalDefaults(on: engine)`；
   - `makeAndActivateResumedReplay`：`makeResumedReplayEngine(...)` 成功之后，先调 `seedDrawingGlobalDefaults(on: engine)`，再保留既有 `if let s = pending.drawingDefaultStyle { engine.drawingSession.setDefaultStyle(s) }`，随后再调用 `captureReplayBaseline(from: engine)`。
4. `TrainingSessionCoordinator+Review.swift`：
   - `buildReviewEngine`：`openAndVerifyReviewSession(...)` 成功后调用 `seedDrawingGlobalDefaults(on: verified.engine)`。

- [ ] **Step 4：运行测试与 G1/`DrawingSession` 源码守卫（TDD Green）**

Run:
```bash
swift test --package-path ios/Contracts --filter 'DrawingSessionGlobalDefaultsTests|CoordinatorDefaultStyle|DrawingSessionSourceGuardTests'
```
Expected: 全部通过；G1 仍为恰好 5 处 `setDefaultStyle(`，`DrawingSessionSourceGuardTests` 全部绿。

- [ ] **Step 5：Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DrawingSessionGlobalDefaultsTests.swift
git commit -m "feat(p6): seed DrawingSession global defaults across all 5 session entry points"
```

---

## Task 4：设置入口、工具栏复用、`SettingsDrawingPreviewCanvas` 与 `SettingsDrawingDefaultsView`（TDD + Source Guards）

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingPreviewCanvas.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`

- [ ] **Step 1：先编写 `SettingsDrawingDefaultsSourceGuardTests.swift` 失败测试**

在 `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift`（不包在 `#if canImport(UIKit)` 内，保证 host `swift test` 必跑且不改动 `catalyst-uikit-baseline.txt`）编写以下守卫：
1. `SettingsRoute` 包含 `case drawingDefaults`；
2. `SettingsPanel.swift` 保持 `< 500` 行，包含 `NavigationLink(value: SettingsRoute.drawingDefaults)` 与 `SettingsDrawingDefaultsEntryRow(` 与 `case .drawingDefaults:`，且 `SettingsPanelDependencies` 签名不被扩展、原文不含 `"画线默认"` / `"P6 规划"`；
3. `DrawingTypeOverlay.swift` 暴露 `static let row1Tools`、`static let row2Tools`、`static func toolIcon(`、`static func toolAccessibilityLabel(`、`static func toolShortLabel(`；
4. `SettingsDrawingDefaultsView.swift`：
   - 使用 `"画线设置"`、两档恢复确认（含当前工具恢复与 `"恢复全部画线默认（含吸附）"`）、Toast 文案（`"已恢复「"`、`"已恢复全部画线默认设置"`）、`"K线背景"`/`"纯净画布"`、`"吸附"` 与 `HomeSurfaceTheme.lossColor`；
   - `#if canImport(UIKit)` 复用 `DrawingStyleParams(`、`DrawingTextStyleParams(` 与 `DrawingTypeOverlay.`；
   - 具备 `@State private var draftDefaults`、单调 `persistGeneration`、仅传 `Sendable` 快照至 `settings.update`、以及 `.onChange(of: settings.settings.drawingGlobalDefaults)` 与 `.onDisappear` flush；
   - 严禁触碰轨道 A/D 禁用符号（`TrainingEngine`、`ChartContainerView`、`KLineView`、`RenderStateBuilder`、`TrainingView`、`HomeView`、`AppRootView`）；
5. `SettingsDrawingPreviewCanvas.swift`：复用 `DrawingStyleIconSpec.dashPattern`、`DrawingStyleIconSpec.iconLineWidth`、`DrawingColorResolver.resolve`；
6. `DrawingGlobalDefaults.swift`：补 `G5` / `G7` / `T2b` 源码守卫反向断言（不含 `1...5`、`JSONDecoder().decode(DrawingDefaultStyle`、`isRenderableSubType(`）；
7. `DrawingSession.swift`：存在 `func seedGlobalDefaults(` 与 `func setSnapEnabled(`，且均非 `public`。

- [ ] **Step 2：运行守卫测试确认红（TDD Red）**

Run:
```bash
swift test --package-path ios/Contracts --filter SettingsDrawingDefaultsSourceGuardTests
```
Expected: 失败（`SettingsRoute.drawingDefaults` 与新文件尚不存在）。

- [ ] **Step 3：修改 `DrawingTypeOverlay.swift` 与 `SettingsRoute.swift`**

1. `DrawingTypeOverlay.swift`（保留 `#if canImport(UIKit)` 与全部现有布局和 `init`）：
   - 将 `row1Tools`、`row2Tools`、`toolIcon(for:)`、`toolAccessibilityLabel(for:)` 改为 `static`（即 `internal static`）；
   - 新增 `static func toolShortLabel(for tool: DrawingToolType) -> String { DrawingGlobalDefaults.toolShortLabel(for: tool) }`（复用单一名称真源）；
   - `body` 与 `toolButton(_:)` 内部改调 `Self.toolIcon(for:)` 与 `Self.toolAccessibilityLabel(for:)`。
2. `SettingsRoute.swift`：新增 `case drawingDefaults`。

- [ ] **Step 4：创建 `SettingsDrawingPreviewCanvas.swift`**

纯 SwiftUI `View`（不 `#if canImport(UIKit)` 互斥，保证 macOS host 与 iOS/Catalyst 均能无条件编译）：
- 输入参数：`tool: DrawingToolType`、`geometricStyle: DrawingDefaultStyle`、`textStyle: DrawingTextDefaultStyle`、`effectiveScheme: AppColorScheme`、`showKlineBackground: Bool`。
- 颜色桥接助手：直接读取 `let rgba = DrawingColorResolver.resolve(token, scheme: effectiveScheme)` → `Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)`（全平台原生 SwiftUI `Color`，零 UIKit 强依赖、零平台条件编译漂移！）。
- 画布背景：按 `effectiveScheme == .dark` 区分微弱深底或浅底，固定画 3 条淡虚网格线；当 `showKlineBackground` 为 `true` 时，使用 `HomeSurfaceTheme.profitColor`（A 股红涨）/ `HomeSurfaceTheme.lossColor`（A 股绿跌）以适当低透明度绘制 5 根示意 K 线（对齐 `2026-12-05-drawing-p6-global-defaults.html`）。
- 前景按 `tool` 实时渲染 11 种工具：
  - 线宽取 `DrawingStyleIconSpec.iconLineWidth(forThickness: geometricStyle.thickness)`；
  - 虚线模式取 `DrawingStyleIconSpec.dashPattern(for: geometricStyle.lineStyle)`；
  - 对允许扩展端点的线型（`.straight` / `.ray` / `.segment`），按 `geometricStyle.lineSubType` 表现水平延伸/单侧射线/区间线段；
  - `labelMode != .hidden` 时在 `.horizontal`/`.trend`/`.rect`/`.golden`/`.wave`/`.fib`/`.timeRuler` 相应位置渲染小标签（如水平价签、`38.2%/61.8%`、通道起止点等）；
  - `.text` 工具按 `textStyle.fontSize`（等比缩放到预览高度安全区间）、`textColorToken` 与 `textForm`（`.borderTransparent` / `.borderFilled` / `.plain`）绘制带引出尾标的示意气泡（如 `"支撑关注"`）。

- [ ] **Step 5：创建 `SettingsDrawingDefaultsView.swift` 并挂载进 `SettingsPanel.swift`**

1. `SettingsDrawingDefaultsView.swift` 结构：
   - **`SettingsDrawingDefaultsEntryRow: View`**（`internal struct`，供 `SettingsPanel` 调用）：
     - `SettingsRowBadge(systemName: "pencil.and.ruler", color: HomeSurfaceTheme.accentColor(for: colorScheme))` + `Text("画线设置")` + `Spacer()` + `Text(settings.settings.drawingGlobalDefaults.settingsRowSummary()).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)`。
   - **`SettingsDrawingDefaultsView: View`**（`public struct`）：
     - 属性：`private let settings: SettingsStore`、`private let onClose: (() -> Void)?`
     - 状态：
       - `@State private var selectedTool: DrawingToolType = .horizontal`
       - `@State private var showKlineBackground: Bool = true`
       - `@State private var draftDefaults: DrawingGlobalDefaults = .default`
       - `@State private var persistGeneration: UInt64 = 0`
       - `@State private var debounceTask: Task<Void, Never>?`
       - `@State private var lastDispatchedSnapshot: DrawingGlobalDefaults?`
       - `@State private var showResetConfirmation = false`
       - `@State private var toast = ToastState()`
       - `@Environment(\.dismiss) private var dismiss`、`@Environment(\.colorScheme) private var colorScheme`
     - **核心 Swift 6 并发与防抖写路径（务必严谨）**：
       - `effectiveScheme` = `resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)`
       - `applyDraftChange(_ mutateDraft: (inout DrawingGlobalDefaults) -> Void, debounced: Bool)`：
         1. 若 `settings.loadError != nil`，同步弹写保护 Toast（`settings.loadError?.userMessage ?? "本地配置待恢复，请先在设置页恢复"`）并 return；
         2. 同步更新 `draftDefaults` 并归一化：`var next = draftDefaults; mutateDraft(&next); draftDefaults = next.normalized()`；
         3. 自增 `persistGeneration &+= 1; let gen = persistGeneration`；
         4. 取消既有 `debounceTask`；
         5. 若 `debounced`（用于 `DrawingTextStyleParams` 滑块连续回调）：启动 `debounceTask = Task { @MainActor in try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return }; await commitSnapshot(generation: gen) }`；
         6. 否则：直接 `Task { @MainActor in await commitSnapshot(generation: gen) }`。
       - `commitSnapshot(generation gen: UInt64) async`：
         - 若 `gen != persistGeneration` 则直接 return（只落盘最新快照）；
         - 捕获纯值类型 `Sendable` 快照：`let snapshot = draftDefaults.normalized(); lastDispatchedSnapshot = snapshot`；
         - 执行 `do { try await settings.update { $0.drawingGlobalDefaults = snapshot }; if persistGeneration == gen { lastDispatchedSnapshot = nil } } catch { if persistGeneration == gen { lastDispatchedSnapshot = nil; draftDefaults = settings.settings.drawingGlobalDefaults.normalized(); presentToast((error as? AppError)?.userMessage ?? "保存失败，请先恢复本地设置") } }`。
       - 生命周期同步：
         - `.onAppear`: `draftDefaults = settings.settings.drawingGlobalDefaults.normalized()`
         - `.onChange(of: settings.settings.drawingGlobalDefaults) { _, newValue in let normalizedNew = newValue.normalized(); if normalizedNew == lastDispatchedSnapshot { return }; debounceTask?.cancel(); debounceTask = nil; persistGeneration &+= 1; lastDispatchedSnapshot = nil; draftDefaults = normalizedNew }`（对齐 Spec §5.3-3：外部变更落地时先取消未触发防抖并同步，仅忽略自身在途快照回执）。
         - `.onDisappear`: 取消 `debounceTask` 并 `debounceTask = nil`；若 `draftDefaults.normalized() != settings.settings.drawingGlobalDefaults.normalized()` && `settings.loadError == nil`，立即自增 `persistGeneration &+= 1; let snapshot = draftDefaults.normalized(); lastDispatchedSnapshot = snapshot; Task { @MainActor in try? await settings.update { $0.drawingGlobalDefaults = snapshot } }`（防用户拖动滑块后 120ms 内直接点返回导致最后一次字号丢改）。
     - **页面布局与交互细节（对齐 `2026-12-05-drawing-p6-global-defaults.html`）**：
       - Top：预览卡片（左：工具名称 + `"已自定义"`/`"系统默认"` 胶囊徽章；右：`"K线背景"`/`"纯净画布"` 分段切换胶囊；主体：`SettingsDrawingPreviewCanvas`）。
       - Middle：参数设置卡片（在 `#if canImport(UIKit)` 下，`.text` 用 `DrawingTextStyleParams(style: draftDefaults.textStyle, enabled: settings.loadError == nil, scheme: effectiveScheme) { mutate in applyDraftChange({ var ts = $0.textStyle; mutate(&ts); $0.setTextStyle(ts) }, debounced: true) }`；几何工具用 `DrawingStyleParams(style: draftDefaults.style(for: selectedTool), enabled: settings.loadError == nil, toolType: selectedTool, scheme: effectiveScheme) { mutate in applyDraftChange({ var gs = $0.style(for: selectedTool); mutate(&gs); $0.setStyle(gs, for: selectedTool) }, debounced: false) }`；`#else` 下提供轻量占位 `Text("仅 iOS / Mac Catalyst 支持交互样式调参")`，保证 macOS host 零警告编译通过）。
       - Bottom Dock（`.safeAreaInset(edge: .bottom, spacing: 0)` 或独立停靠底部容器，随内容自适应不被遮挡）：
         - 上行 11 工具 6+5 网格（`#if canImport(UIKit)` 复用 `DrawingTypeOverlay.row1Tools` / `row2Tools` / `toolIcon(for:)` / `toolAccessibilityLabel(for:)` / `toolShortLabel(for:)`，非 UIKit fallback 使用 `DrawingGlobalDefaults.allConfigurableTools`）；选中项蓝色边框与浅蓝高亮底，`isCustomized(for:)` 时右上角显示 6pt 蓝色指示圆点。
         - 底栏全局 `"吸附"` 开关行：磁铁图标徽章 + `"吸附"` + 副标题 `"新开局默认开启 K 线高低点吸附"` + `Toggle("吸附", isOn: snapBinding).labelsHidden().tint(HomeSurfaceTheme.lossColor(for: colorScheme))`（开=绿色），绑定写入调 `applyDraftChange({ $0.snapEnabled = newValue }, debounced: false)`。
       - Toolbar：右上角 `"恢复默认"` 按钮（`ToolbarItemGroup(placement: .primaryAction)` 与 `"完成"` 并列，或仅右上角 `"恢复默认"` + 左上系统返回，确认用 `.confirmationDialog("恢复默认画线设置", isPresented: $showResetConfirmation, titleVisibility: .visible)` 提供 `"仅恢复「\(toolName)」默认"`、`"恢复全部画线默认（含吸附）"`（`.destructive`）和 `"取消"`（`.cancel`））。重置后立即同步写入 `SettingsStore` 并弹出 Toast：`"已恢复「\(toolName)」默认设置"` 或 `"已恢复全部画线默认设置"`。
2. `SettingsPanel.swift`（486 → ≤496 行，严禁超 500 行、严禁出现 `"画线默认"` / `"P6 规划"`）：
   - `appearanceSection` 内「显示模式」下方新增：
     ```swift
     NavigationLink(value: SettingsRoute.drawingDefaults) {
         SettingsDrawingDefaultsEntryRow(settings: dependencies.settings)
     }
     ```
   - `destinationView(for:)` 新增：
     ```swift
     case .drawingDefaults:
         SettingsDrawingDefaultsView(settings: dependencies.settings, onClose: { closeSheet() })
     ```

- [ ] **Step 6：运行 UI 守卫与全部 Contracts 测试（TDD Green）**

Run:
```bash
swift test --package-path ios/Contracts --filter 'SettingsDrawingDefaultsSourceGuardTests|SettingsServerViewSourceGuardTests|TrackDUIViewSourceGuardTests|DrawingStylePanelSourceGuardTests'
```
Expected: 全部通过；`SettingsPanel.swift` 行数 `< 500`。

- [ ] **Step 7：Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingPreviewCanvas.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift
git commit -m "feat(p6): add SettingsDrawingDefaultsView, preview canvas, and Settings menu route"
```

---

## Task 5：全量验证门禁与工程质量核查

**Files:**
- Optionally Modify (ONLY if `catalyst-gate.sh` total test delta > +30): `.github/scripts/catalyst-total-baseline.txt`

- [ ] **Step 1：运行全量 Host `swift test`**

```bash
swift test --package-path ios/Contracts
```
Expected: 全部 `KlineTrainerContractsTests` 与 `KlineTrainerPersistenceTests` 通过，无跳测、无编译错误。

- [ ] **Step 2：运行 Mac Catalyst 测试与双门禁脚本（与 CI 完全一致）**

先在**仓库根目录**运行闸门自测（临时日志与 xcresult 写至 `/tmp/p6-catalyst*` 并验后清理）：
```bash
bash .github/scripts/catalyst-gate.test.sh
```
接着进入 `ios/Contracts` 目录执行 Catalyst 构建与测试：
```bash
set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath /tmp/p6-catalyst-derived \
  -resultBundlePath /tmp/p6-catalyst.xcresult 2>&1 | tee /tmp/p6-catalyst-build.log
```
最后回到**仓库根目录**运行闸门校验：
```bash
bash .github/scripts/catalyst-gate.sh /tmp/p6-catalyst-build.log
```
- 若 `catalyst-gate.sh` 仅因 `N_TESTS > TOTAL_BASELINE + 30`（当前 `2337`，容差 `30`）报错，记录实际通过用例总数，更新 `.github/scripts/catalyst-total-baseline.txt` 为新总数并重新执行 `bash .github/scripts/catalyst-gate.sh /tmp/p6-catalyst-build.log` 与 `bash .github/scripts/catalyst-gate.test.sh` 直至双向 `GATE PASS`（严禁改 `.github/workflows/**`）。
- 验证完毕后删除 `/tmp/p6-catalyst*`；若更新了基线文件，单独提交：`git commit -m "chore(p6): sync catalyst-total-baseline for P6 tests"`。

- [ ] **Step 3：运行 iOS Simulator App 构建验证**

```bash
xcodebuild build \
  -project ios/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO
```
Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 4：运行代码质量脚本并审计并行隔离范围**

```bash
./scripts/quality-check.sh --swift
git diff --name-only origin/main
```
Expected:
- `--swift` 质量门禁零新增债务；
- `git diff --name-only origin/main` 逐一核对，零触碰轨道 A、轨道 D、`ios/sql/`、`CONTRACT_VERSION`、`backend/`、`docs/runbooks/`、`.github/workflows/`。

- [ ] **Step 5：Pre-PR 独立 L2 Review**

全部实现与 4 项验证完成后，按 `Review Routing V1.7.1` 执行 **L2 Pre-PR Review**（附完整 branch diff 与上述真实运行输出作为证据），修复全部阻断项直至 **`PASS`**，然后汇报结果供创 PR。

---

## 独立评审记录（L2 Plan Review）

```text
Review: P6 Implementation Plan (docs/superpowers/plans/2026-12-05-drawing-p6-global-defaults.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[glob, grep, read], stopReason=stop, errors=[]
Reason: 跨模块数据模型、容错持久化、Swift 6 UI 并发回显与 5 入口对局注入，涉及多项源码守卫与并行隔离约束
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1（`PASS`）**：经独立对源码实证核验，0 个 Major/Critical 阻断项；4 条 Minor 已就地吸纳进本计划：
  - **Minor 1**：明确 Task 5 Step 2 中 `catalyst-gate.test.sh` / `catalyst-gate.sh` 在仓库根目录执行、`xcodebuild test` 在 `ios/Contracts` 执行；
  - **Minor 2**：将 `SettingsDrawingDefaultsView` 的 `.onChange(of: settings.settings.drawingGlobalDefaults)` 收口为识别 `lastDispatchedSnapshot` 后取消未触发防抖并同步外部变更（严格对齐 Spec §5.3-3）；
  - **Minor 3**：在 Task 3 补清 Replay 仅开局零操作 clean-skip 与显式 `activate(tool:)` 切换工具的边界注记；
  - **Minor 4**：在 Task 4 `SettingsDrawingDefaultsSourceGuardTests` 补全对 `DrawingGlobalDefaults.swift` 的 `G5` / `G7` / `T2b` 反向源码守卫断言。
