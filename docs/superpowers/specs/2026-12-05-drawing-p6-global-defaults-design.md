# 画线工具扩充 P6：主页「画线全局默认设置」设计规格

- **日期**：2026-12-05
- **分支**：`feat/drawing-p6-global-defaults`（基于 `origin/main` `498d1bea`，已含 11/11 画线工具及 PR #251 服务器地址配置）
- **状态**：Draft（待 L2 独立 Spec Review 收敛）
- **治理与流程**：遵循 `~/.gemini/config/GEMINI.md`、`Workflow Routing V1.0.0`（W3 — Full）、`Review Routing V1.7.1` 与 `engineering-quality`
- **权威参考**：
  - 总设计稿：`docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md`（§3 面板模板、§13 主页「画线设置」、§15 P6 范围）
  - 交互定稿原型：`docs/superpowers/mockups/2026-12-05-drawing-p6-global-defaults.html`（已获用户确认，视觉对齐 `HomeSurfaceTheme` 与 `2026-12-04-home-settings-redesign.html`）
  - 历史参考原型：`docs/superpowers/mockups/2026-07-03-drawing-tools-expansion.html`（§⑤）

---

## 1. 目标与非目标

### 1.1 目标
1. **全局画线默认配置模型与容错持久化**：新增 `DrawingGlobalDefaults`，承载全部 **11 个画线工具**各自独立的默认样式（10 个几何工具的 `DrawingDefaultStyle` + `.text` 工具的 `DrawingTextDefaultStyle`）以及全局默认吸附开关 `snapEnabled: Bool`（出厂默认 `true`）；挂载至 `AppSettings`，通过既有 `settings` key-value 表持久化，对缺键/旧库/损坏 JSON 容错回落系统出厂默认。
2. **设置菜单入口与二级页（`SettingsDrawingDefaultsView`）**：在 `SettingsRoute` 新增 `.drawingDefaults`，在 `SettingsPanel`「外观与偏好」分组挂载「画线设置」入口行；二级页复用 `DrawingStyleParams` / `DrawingTextStyleParams` / `DrawingTypeOverlay` 的工具图标与能力矩阵，配备轻量纯 SwiftUI `Canvas` 实时预览卡片（含 5 根淡色示意 K 线背景）、11 工具（6+5）图标栏、底部单栏绿色「吸附」开关，以及右上角两档「恢复默认」确认（仅当前工具 / 全部含吸附）。
3. **5 大对局入口注入 `DrawingSession`（局部覆盖不回写全局）**：
   - 新开 Normal 训练（`startNewNormalSession`）、新开 Replay（`replay`）、进入复盘（`review` / `resumePendingReview`）：以 `settings.settings.drawingGlobalDefaults` 完整种子 `engine.drawingSession`。
   - 恢复未完成对局（`resumePending` / `resumePendingReplay`）：先以全局默认完整种子 11 工具默认与 `snapEnabled`，再以存档中既有的单槽 `pending.drawingDefaultStyle` 覆盖 `fallbackDefaultStyle` / `defaultStyle`（兼容既有单槽持久化契约与 `CoordinatorDefaultStylePersistTests` T12/T13）。
   - 局内样式或吸附调整仅作用于当局，绝不回写 `SettingsStore`。

### 1.2 明确非目标与硬约束
- **零 DB schema 迁移**：严禁修改 `ios/sql/app_schema_v1.sql` 或新增 SQLite 迁移。
- **零契约版本变更**：严禁修改 `CONTRACT_VERSION`、`DrawingDefaultStyle` 持久化字段集合或 `PendingTraining` / `PendingReplay` 存储结构。
- **不实现训练页局内吸附开关 UI 或吸附算法**：本阶段仅在 `DrawingSession` 增量持有 `snapEnabled` 状态并完成开局注入；局内画线吸附逻辑与界面控件归属并行轨道 A（P4）。
- **「重置资金」不清除画线全局默认**：`resetAllProgress` / `resetCapital` 保留 `drawingGlobalDefaults`，仅极端损坏恢复 `repairAllToDefaults()` 时全量重置为出厂默认。

---

## 2. 并行隔离禁区与既有源码守卫约束

### 2.1 严禁修改的文件（并行轨道隔离）
- **轨道 A（画线 P4）**：`TrainingEngine.swift`、`DrawingNodeDrag.swift`、`DrawingNodeGeometry.swift`、`DrawingNodeRenderer.swift`、`ChartContainerView.swift`、`KLineView*.swift`、`RenderStateBuilder.swift`、`DrawingModeBar.swift`、`TrainingView.swift`、`ChartGestureArbiter.swift`
- **轨道 D（战绩分析）**：`HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter.swift`、`RecordRepository*`、`Analytics*`
- **其他基建**：`backend/**`、`docs/runbooks/**`、`.github/workflows/**`、`CONTRACT_VERSION`、SQLite schema / migration 文件

### 2.2 必须保持全绿的既有源码守卫
| 守卫 | 文件 | 约束内容 | 本设计应对方式 |
|---|---|---|---|
| **G1** | `CoordinatorDefaultStyleSourceGuardTests.swift` | `Sources/` 内 `setDefaultStyle(` 调用点恰好 5 处（`DrawingEditRouter`×2、`TrainingSessionCoordinator`×1、`+Replay`×1、`TrainingEngine`×1） | `DrawingSession.seedGlobalDefaults(_:)` 直接设置内部存储字段，**不调用** `setDefaultStyle(`；`TrainingSessionCoordinator` 调用 `seedGlobalDefaults(_:)`，保留既有的 2 处 `setDefaultStyle(` |
| **G5** | `PersistenceDecoderBoundaryGuardTests.swift` | 除 `DrawingDefaultStyle.thicknessRange` 外不得再写 `1...5` 字面量；粗细夹取委托唯一 sanitizer | `DrawingGlobalDefaults` 全部经 `DrawingDefaultStyle.sanitized(for:)` 夹取和投影，`DrawingTextDefaultStyle` 引用 `DrawingTextDefaultStyle.uiFontSizeRange` |
| **G7** | `PersistenceDecoderBoundaryGuardTests.swift` | 除 `DrawingDefaultStyleColumn.swift` 外，`Sources/` 零处 `JSONDecoder().decode(DrawingDefaultStyle` | `DrawingGlobalDefaults` 编解码统一使用 `JSONSerialization` 逐字段解析 |
| **T2b** | `DrawingToolStyleMatrixGuardTests.swift` | `isRenderableSubType(` 仅允许出现在指定 4 文件，UI 层零命中 | `DrawingGlobalDefaults` 与预览/UI 仅调 `DrawingDefaultStyle.sanitized(for:)`、`DrawingStyleAvailability.uiLineSubTypeEnabled` / `uiLabelModeEnabled` |
| **SettingsServer 守卫** | `SettingsServerViewSourceGuardTests.swift` | `SettingsPanel.swift` 行数 `< 500`（当前 486 行）；`SettingsPanelDependencies` 签名不变 | 将入口行组件 `SettingsDrawingDefaultsEntryRow` 与二级页拆分至独立新文件 `SettingsDrawingDefaultsView.swift`，`SettingsPanel.swift` 仅新增 ≤10 行入口与路由分支，不改动 `SettingsPanelDependencies` |
| **TrackD 守卫** | `TrackDUIViewSourceGuardTests.swift` | `SettingsPanel.swift` 原始文本（**含注释与字符串**）不得包含 `"画线默认"` 或 `"P6 规划"` | 入口文案严格使用 `"画线设置"`，且 **`SettingsPanel.swift` 内代码与注释均不得出现上述两词**；摘要与行组件放入 `SettingsDrawingDefaultsView.swift` |

---

## 3. 数据模型与容错持久化设计

### 3.1 `DrawingGlobalDefaults` 值类型（`ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`）
仅依赖 `Foundation`（含 `CoreFoundation` `CFBooleanGetTypeID` 区分 JSON Bool 与 Int，纯 host 可测）：

```swift
public struct DrawingGlobalDefaults: Equatable, Sendable {
    public static let schemaVersion: Int = 1

    /// 11 个可配置工具的规范显示顺序（与 DrawingTypeOverlay 6+5 对齐）
    public static let allConfigurableTools: [DrawingToolType] = [
        .horizontal, .trend, .channel, .rect, .polyline, .golden,
        .wave, .cycle, .fib, .timeRuler, .text
    ]

    /// 10 个几何工具（不含 .text，不含 legacy .ray/.time）
    public static let geometricTools: [DrawingToolType] = [
        .horizontal, .trend, .channel, .rect, .polyline,
        .golden, .wave, .cycle, .fib, .timeRuler
    ]

    public var snapEnabled: Bool
    public var geometricStyles: [DrawingToolType: DrawingDefaultStyle]
    public var textStyle: DrawingTextDefaultStyle

    public static let `default` = DrawingGlobalDefaults()
}
```

#### 不变量与纯函数能力
1. **完备归一化（`normalized()`）**：
   - `geometricStyles` 始终仅含且完整覆盖 `geometricTools` 全部 10 个键；每个值经 `style.sanitized(for: tool)` 投影（确保 `.golden`/`.wave` 回落 `.segment`、`labelMode` 合法、`thickness` 落入 `DrawingDefaultStyle.thicknessRange`）。
   - `textStyle.fontSize` 夹取到 `DrawingTextDefaultStyle.uiFontSizeRange`（10...28）。
2. **出厂默认（`factoryDefaultStyle(for tool: DrawingToolType) -> DrawingDefaultStyle`）**：
   - 返回 `DrawingDefaultStyle().sanitized(for: tool)`。
3. **读写与重置方法**：
   - `style(for tool: DrawingToolType) -> DrawingDefaultStyle`：非几何工具（如 `.text`/legacy）回落 `factoryDefaultStyle(for: tool)`。
   - `mutating func setStyle(_ style: DrawingDefaultStyle, for tool: DrawingToolType)`：仅当 `Self.geometricTools.contains(tool)` 时写入 `style.sanitized(for: tool)`；否则 no-op。
   - `mutating func setTextStyle(_ style: DrawingTextDefaultStyle)`：夹取 `fontSize` 后写入。
   - `mutating func resetTool(_ tool: DrawingToolType)`：`.text` 置回 `DrawingTextDefaultStyle()`；几何工具置回 `Self.factoryDefaultStyle(for: tool)`。
   - `mutating func resetAll()`：`self = .default`（同步重置 `snapEnabled = true`、10 几何工具与 `.text`）。
4. **状态查询（供 UI 展示）**：
   - `isCustomized(for tool: DrawingToolType) -> Bool`：
     - `tool == .text`：比较归一化后的 `textStyle`（`fontSize` clamp 至 `uiFontSizeRange`）与 `DrawingTextDefaultStyle()` 是否不等；
     - `Self.geometricTools.contains(tool)`：比较 `style(for: tool) != Self.factoryDefaultStyle(for: tool)`；
     - 其他 legacy 工具（`.ray` / `.time`）：恒返回 `false`。
   - `customizedToolCount: Int`（统计 `allConfigurableTools` 11 个工具中被自定义的数量）
   - `settingsRowSummary() -> String`：若 `customizedToolCount > 0`，返回 `"已自定义 \(customizedToolCount) 项 · 吸附\(snapEnabled ? "开" : "关")"`；否则返回 `"吸附\(snapEnabled ? "开" : "关")"`。

### 3.2 容错编解码（`encodeJSONString()` / `decodeTolerant(from:)`）
采用 `JSONSerialization`（`.sortedKeys` 输出，确保确定性），JSON 形状：
```json
{
  "version": 1,
  "snapEnabled": true,
  "geometricStyles": {
    "horizontal": {
      "lineSubType": "straight",
      "lineStyle": "solid",
      "thickness": 1,
      "colorToken": "orange",
      "labelMode": "hidden"
    }
  },
  "textStyle": {
    "fontSize": 14,
    "textColorToken": "orange",
    "textForm": "borderTransparent"
  }
}
```

#### 容错规则（装饰性偏好，刻意不抛 `.dbCorrupted`）
与 `DrawingDefaultStyleColumn`（D92）保持一致：画线全局默认属装饰性偏好，**任何坏键/损坏 JSON 都不得阻断 `SettingsStore` 初始化或引发财务配置恢复流**。
1. `raw == nil` 或去除空白后为空串 → 直接静默返回 `.default`。
2. 顶层 JSON 解析失败或非 `[String: Any]` 字典 → 记录 `Logger` warning 并返回 `.default`。
3. `version` 字段语义：缺失、非 Int 或为 `CFBoolean` 时按 `v1` 处理；若 `version != 1`（如未来降级读到 `version: 2` 或异常整数），记录 warning 后仍按 v1 已知键（`snapEnabled`、`geometricStyles`、`textStyle`）宽容解析，避免静默抹除用户既有配置。
4. `snapEnabled` 缺失或非 JSON Boolean（严格校验 `CFGetTypeID(val as CFTypeRef) == CFBooleanGetTypeID()`，拒绝数字 `0`/`1` 或字符串）→ 回落 `true`。
5. `geometricStyles` 缺失或非字典 → 10 个工具全部使用各自 `factoryDefaultStyle(for:)`；若存在：
   - 仅遍历 `Self.geometricTools`（自动忽略 `.text`、legacy `.ray`/`.time` 或未知工具键）。
   - 单工具对应值非字典 → 仅该工具回落 `factoryDefaultStyle(for:)`，其余工具保留。
   - 工具内部逐字段解析（`lineSubType`、`lineStyle`、`thickness`（strict Int 且排除 CFBoolean）、`colorToken`、`labelMode`）；单字段缺失/类型错误/非法枚举仅回落该字段默认，最后统一调用 `sanitized(for: tool)`。
6. `textStyle` 缺失或非字典 → 回落 `DrawingTextDefaultStyle()`；内部逐字段解析 `fontSize`（strict Int 且排除 CFBoolean，clamp 至 `uiFontSizeRange`）、`textColorToken`、`textForm`，单字段损坏仅回落该字段。

### 3.3 `AppSettings`、`SettingsDAOImpl` 与 `InMemorySettingsDAO` 集成
1. **`AppState.swift`**：
   - `AppSettings` 新增字段 `public var drawingGlobalDefaults: DrawingGlobalDefaults`。
   - `init(...)` 追加带默认值的参数 `drawingGlobalDefaults: DrawingGlobalDefaults = .default`，保证所有既有调用方无需改动即可编译通过。
   - `AppSettings.default` 携带 `drawingGlobalDefaults: .default`。
2. **`SettingsDAOImpl.swift`**：
   - 新增键常量 `private static let keyDrawingGlobalDefaults = "drawing_global_defaults"`。
   - `loadSettings(_ db:)`：读取 `dict[keyDrawingGlobalDefaults]`，调用 `DrawingGlobalDefaults.decodeTolerant(from:)`（不抛错）。
   - `saveSettings(_ db:settings:)`：若 `s.drawingGlobalDefaults.normalized().encodeJSONString()` 成功，写入 `(keyDrawingGlobalDefaults, json)` 至 `settings` 表。
   - `resetCapital(_ db:)` 与 `DefaultAppDB.resetAllTrainingProgress(toCapital:)`：**不删除也不覆写** `drawing_global_defaults`（保留用户画线偏好）。
   - `repairAllToDefaults(_ db:)`：在全量修复默认时执行 `DELETE FROM settings WHERE key = ?` 删除 `drawing_global_defaults`（与 `keyBackendBaseURL` 同模式）。
3. **`InMemoryFakes.swift`（`InMemorySettingsDAO`）**：
   - `saveSettings(_:)` 同步对 `drawingGlobalDefaults` 执行 `.normalized()` 后保存。
   - `resetCapital()` 显式透传 `drawingGlobalDefaults: settings.drawingGlobalDefaults`。
   - `repairAllToDefaults()` 赋 `.default`（自然将 `drawingGlobalDefaults` 恢复为 `.default`）。

---

## 4. `DrawingSession` 增量扩展与 5 入口开局注入

### 4.1 `DrawingSession.swift` 极简增量改造
为最大限度减少与轨道 A（P4）的合并冲突面，仅在 `DrawingSession` 中新增以下成员（维持「状态 `public private(set)`、mutator `internal`」的既有契约）：
```swift
/// P6：当前对局吸附开关（由开局时从全局默认种子，局内切换仅影响当局，绝不回写 SettingsStore）。
public private(set) var snapEnabled: Bool = true

/// P6：由 TrainingSessionCoordinator 在开局/恢复入口调用，一次性种子 11 工具默认样式、文字默认与吸附开关。
/// 直接写入内部字典与基线（不经 `setDefaultStyle(_:)`），既保持 G1 调用点不变量，又完整覆盖全部工具。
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

/// P6（供局内调用方切换当局吸附开关，只作用于当前会话）。
func setSnapEnabled(_ enabled: Bool) {
    snapEnabled = enabled
}
```
> **关键边界校验与并行 P4 契约**：
> - **与轨道 A（P4）的共享契约**：`snapEnabled`（`public private(set) var`）与 `setSnapEnabled(_:)`（`internal`）由 P6 在 `DrawingSession` 上定稿，供 P4 消费；两个新增 mutator（`seedGlobalDefaults(_:)`、`setSnapEnabled(_:)`）严格保持 `internal`，满足 `DrawingSessionSourceGuardTests` 的非 `public` 约束。
> - `seedGlobalDefaults` 直接赋值 `stylesByTool`、`fallbackDefaultStyle`、`defaultStyle`、`textDefaultStyle`、`snapEnabled`。随后用户在局内通过 `activate(tool:)` 切到任何工具时，`stylesByTool[tool]` 均已命中该工具专属的全局默认；通过 `DrawingEditRouter` 改样式或通过 `setSnapEnabled` 切吸附时，仅改当前 `DrawingSession` 实例，绝不触碰 `SettingsStore`。
> - 边界注记：若用户在局内先激活 `.text` 再切往其他工具，`DrawingSession.activate(tool:)` 可能会按既有逻辑向 `stylesByTool` 写入 `.text` 键；该行为无害（`.text` 消费 `textDefaultStyle`、且下次 `seedGlobalDefaults` 会整体覆盖 `stylesByTool`），无需改动 `activate(tool:)`。
> - 不调用 `setDefaultStyle(`，完全不触发 `G1` 源码守卫计数变化。

### 4.2 `TrainingSessionCoordinator` 5 入口精确注入点
在 `TrainingSessionCoordinator.swift` 新增内部辅助方法：
```swift
func seedDrawingGlobalDefaults(on engine: TrainingEngine) {
    engine.drawingSession.seedGlobalDefaults(settings.settings.drawingGlobalDefaults)
}
```
五个会话创建/恢复入口逐一接入：
1. **新开 Normal 训练**（`TrainingSessionCoordinator.swift` `makeAndActivateNormalEngine`）：
   - 在 `TrainingEngine.make(...)` 之后、`setActiveSessionCore(...)` 之前调用 `seedDrawingGlobalDefaults(on: engine)`。
2. **续局 Normal 训练**（`TrainingSessionCoordinator.swift` `resumePending`）：
   - 先调用 `seedDrawingGlobalDefaults(on: engine)` 注入全部 10 个几何工具全局默认、`.text` 默认与 `snapEnabled`；
   - **紧随其后**保留既有 `if let s = pending.drawingDefaultStyle { engine.drawingSession.setDefaultStyle(s) }`（用户确认的方案 A：既兼容既有单槽 `CoordinatorDefaultStylePersistTests` T13 与不改 DB schema 的约束，又保证未落在单槽内的其余工具样式、`.text` 与 `snapEnabled` 都能拿到全局默认）。
3. **新开 Replay**（`TrainingSessionCoordinator+Replay.swift` `makeAndActivateFreshReplay`）：
   - 在 `TrainingEngine.make(...)` 之后、**`captureReplayBaseline(from: engine)` 之前**调用 `seedDrawingGlobalDefaults(on: engine)`。
   - **为什么必须在 `captureReplayBaseline` 之前**：`ReplayBaseline` 会捕获 `engine.drawingSession.defaultStyle`；若在捕获之后再种子且全局 `.horizontal` 默认非出厂橙色直虚线，会导致刚开局未操作就被 `replayBaselineMatches` 误判为脏改动并触发无效 `saveReplay`。
4. **续局 Replay**（`TrainingSessionCoordinator+Replay.swift` `makeAndActivateResumedReplay`）：
   - 在 `makeResumedReplayEngine(...)` 成功之后：先调用 `seedDrawingGlobalDefaults(on: engine)`，再保留既有 `if let s = pending.drawingDefaultStyle { engine.drawingSession.setDefaultStyle(s) }`，最后执行既有的 `captureReplayBaseline(from: engine)`（兼容 T12 与 clean-skip）。
5. **进入 / 恢复复盘**（`TrainingSessionCoordinator+Review.swift` `buildReviewEngine`）：
   - `review(recordId:)` 与 `resumePendingReview(recordId:)` 均统一走 `buildReviewEngine`；在 `openAndVerifyReviewSession(...)` 成功后调用 `seedDrawingGlobalDefaults(on: verified.engine)`。

---

## 5. 设置菜单入口与二级页面 UI 架构

### 5.1 路由与菜单挂载
- `SettingsRoute.swift`：新增 `case drawingDefaults`。
- `SettingsPanel.swift`（须维持 `< 500` 行）：
  - 在 `appearanceSection`（「外观与偏好」）中「显示模式」下方新增：
    ```swift
    NavigationLink(value: SettingsRoute.drawingDefaults) {
        SettingsDrawingDefaultsEntryRow(settings: dependencies.settings)
    }
    ```
  - 在 `destinationView(for:)` 新增：
    ```swift
    case .drawingDefaults:
        SettingsDrawingDefaultsView(
            settings: dependencies.settings,
            onClose: { closeSheet() }
        )
    ```
  - 不修改 `SettingsPanelDependencies` 签名，避免破坏既有源码守卫与所有调用方。

### 5.2 `DrawingTypeOverlay.swift` 最小复用改造
将 `DrawingTypeOverlay` 中既有的 11 工具数组与纯渲染辅助函数提升为 `internal static`（不改 `DrawingTypeOverlay` 的对外构造签名、不改 `body` 任何布局或交互语义）：
- `static let row1Tools: [DrawingToolType]`
- `static let row2Tools: [DrawingToolType]`
- `@ViewBuilder static func toolIcon(for tool: DrawingToolType) -> some View`
- `static func toolAccessibilityLabel(for tool: DrawingToolType) -> String`
- 另补一个纯静态短名辅助 `static func toolShortLabel(for tool: DrawingToolType) -> String`（水平/趋势/通道/箱体/折线/黄金/波浪/周期/斐波/时间/标注），供设置二级页底部 6+5 工具按钮展示。

### 5.3 二级页面 `SettingsDrawingDefaultsView`（`ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`）
遵循 `2026-12-05-drawing-p6-global-defaults.html` 定稿布局与 `HomeSurfaceTheme` 昼夜令牌，整体结构自上而下：
1. **导航栏**：
   - 标题：`"画线设置"`（`.inline`）
   - 右上角：`ToolbarItem` 按钮 `"恢复默认"`（触发两档重置确认弹窗：`confirmationDialog` / `alert`，提供「仅恢复「\<当前工具\>」默认」「恢复全部画线默认（含吸附）」与「取消」）。
   - 支持 `ToastOverlay` 展示操作反馈（文案与原型对齐：`"已恢复「\(toolName)」默认设置"`、`"已恢复全部画线默认设置"`）以及 `SettingsStore.update` 错误反馈（当 `settings.loadError != nil` 时遵循写保护拒绝写入并弹提示）。
2. **顶部实时预览卡片（`SettingsDrawingPreviewCanvas.swift`）**：
   - 卡片背景：`HomeSurfaceTheme.cardBackground(for: colorScheme)`，圆角 16，`HomeSurfaceTheme.hairline(for: colorScheme)` 描边，与设置各子页（如 `SettingsServerView`）保持一致。
   - 顶部标题行：当前选中工具名称（如「黄金率」「标注」）+ 状态徽章（「已自定义」蓝色软底 pill / 「系统默认」灰底 pill）+ 右侧分段切换胶囊 `K线背景` / `纯净画布`（`@State private var showKlineBackground = true`，与已确认 HTML 原型一一对应）。
   - 预览画布（`SettingsDrawingPreviewCanvas`，纯 SwiftUI `Canvas`，高约 132pt，零 UIKit 图表耦合）：
     - 背景固定绘制 3 条淡虚网格线；当 `showKlineBackground == true` 时叠加 5 根半透明 A 股红涨绿跌示意 K 线，`false` 时为纯净画布；
     - 前景按当前选中工具与当前参数（`DrawingDefaultStyle` 或 `DrawingTextDefaultStyle`）实时绘制 11 种工具效果：
       - `horizontal` / `trend` / `channel` / `rect` / `polyline` / `golden` / `wave` / `cycle` / `fib` / `timeRuler` / `text`；
       - 线宽与虚线样式直接复用 `DrawingStyleIconSpec.iconLineWidth(forThickness:)` 与 `DrawingStyleIconSpec.dashPattern(for:)`；
       - 颜色直接复用 `DrawingColorResolver.resolve(_:scheme:)`，其中的 `effectiveScheme` 由 `resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)` 计算（确保即便用户处于「白天」或「夜间」强制模式，预览色与面板「线色/字色」圆点也能与设置生效模式严格一致）。
3. **中部参数设置卡片（直接复用既有参数面板）**：
   - 当选中工具 `!= .text` 时，在 `#if canImport(UIKit)` 下直接复用 `DrawingStyleParams(style: currentStyle, enabled: settings.loadError == nil, toolType: selectedTool, scheme: effectiveScheme) { mutate in ... }`。
   - 当选中工具 `== .text` 时，在 `#if canImport(UIKit)` 下直接复用 `DrawingTextStyleParams(style: defaults.textStyle, enabled: settings.loadError == nil, scheme: effectiveScheme) { mutate in ... }`。
   - **Swift 6 并发安全与本地回显写路径（不改 `DrawingStyleParams` / `DrawingTextStyleParams` 签名与既有一致性守卫）**：
     - 鉴于本仓启用 `swift-tools-version: 6.0` 严格并发，`SettingsStore.update` 的闭包为 `@Sendable`，而 `DrawingStyleParams.onChange` / `DrawingTextStyleParams.onChange` 传入的非 `@Sendable` `mutate` 闭包不得被捕获进 `settings.update`（且不能给 `DrawingStyleParams` 加 `@Sendable`，否则破坏 `DrawingStylePanelSourceGuardTests.commitNeverReadsRenderedSnapshot` 签名锚）。
     - 同时，`SettingsStore.update` 在 `Task.detached` 写库完成后才提交 `self.settings`。
     - 因此，`SettingsDrawingDefaultsView` 在 `@MainActor` 上维护本地回显状态 `@State private var draftDefaults: DrawingGlobalDefaults`（`.onAppear` 从 `settings.settings.drawingGlobalDefaults` 同步，且 `.onChange(of: settings.settings.drawingGlobalDefaults)` 在外部重置或恢复时同步；`.onDisappear` 仅取消未触发的防抖延迟并立即 flush 待提交的最新快照）：
       1. 参数控件（`DrawingStyleParams` / `DrawingTextStyleParams`）与预览卡片、`isCustomized` 状态均绑定 `@MainActor` 上的 `draftDefaults`；
       2. 每次 `onChange` 回调在 `@MainActor` 同步执行 `mutate(&style)` 并回写 `draftDefaults`（使所有点选与字号 `Slider` 拖动均在当帧即时回显，零 DB 往返卡顿）；
       3. 同时合并调度持久化（coalesced persist）：取消上一条尚未启动的防抖延迟任务，把**纯值类型 `Sendable` 快照** `let snapshot = draftDefaults.normalized()` 传给 `settings.update { $0.drawingGlobalDefaults = snapshot }`（对高频触发如 `Slider` 防抖约 120ms，离散点击/吸附开关/退出前若相对 `settings.settings.drawingGlobalDefaults` 仍有未落盘脏改动则立即 flush 最新快照；若外部变化已先更新 store，`.onChange` 会先取消未启动防抖并同步），使 `SettingsStore.update` 仅捕获 `Sendable` 值 `snapshot`，完全符合 Swift 6 编译要求；
       4. 当 `settings.loadError != nil` 时控件已置灰禁用；若 `settings.update` 意外失败，将 `draftDefaults` 回滚至 `settings.settings.drawingGlobalDefaults` 并弹出错误 Toast。
4. **底部停靠区（Docked Bottom Region）**：
   - **紧贴底栏上方一行（6+5 两行网格）11 工具图标栏**：在 `#if canImport(UIKit)` 下复用 `DrawingTypeOverlay.row1Tools` / `row2Tools` / `toolIcon(for:)`，每个工具格展示图标 + 短标签 + 自定义状态右上角小蓝点（`isCustomized(for:)`）。点选切换 `selectedTool`（即时切换上方预览与参数面板，不弹窗）。
   - **底部单栏全局「吸附」开关**：图标徽章 + `"吸附"` + 副标题 `"新开局默认开启 K 线高低点吸附"` + `Toggle("", isOn: snapBinding).tint(HomeSurfaceTheme.lossColor(for: colorScheme))`（开=绿色），修改即时持久化到 `SettingsStore`。

---

## 6. 测试与验证计划

### 6.1 新增单元测试（host `swift test` 全覆盖）
1. **`DrawingGlobalDefaultsTests.swift`**（`KlineTrainerContractsTests/Settings/`）：
   - 默认值校验：11 工具全覆盖、`snapEnabled == true`、`geometricTools.count == 10`、`.golden`/`.wave` 默认 `.segment`、其余几何工具默认 `.straight`、`textStyle` 默认 14pt/橙色/`borderTransparent`。
   - `setStyle(_:for:)` 对非几何工具（`.text`/`.ray`/`.time`）为 no-op，对几何工具经 `sanitized(for:)` 投影合法化（如 `.horizontal` + `.segment` → `.straight`；越域 thickness 被 clamp；射线+左标注归 `.hidden`）。
   - `setTextStyle` 夹取超出 `10...28` 的 `fontSize`。
   - `resetTool(_:)` 仅重置单工具不波及他工具与 `snapEnabled`；`resetAll()` 重置全部 11 工具与 `snapEnabled = true`。
   - `isCustomized(for:)` / `customizedToolCount` / `settingsRowSummary()` 覆盖零自定义、部分自定义及吸附开关变化。
   - JSON 编解码往返与容错矩阵：
     - `nil` / 空串 → `.default`；
     - `version` 缺失 / 非 Int / `CFBoolean` / `version: 2` → 宽容解析已知 v1 字段；
     - 损坏顶层 JSON / 非字典（如 `[]`、`"abc"`）→ `.default`；
     - `snapEnabled` 为 `"false"` / `0` / `1`（非 JSON Bool）→ 回落 `true`；
     - 单工具 JSON 损坏 / 未知工具键（`"futureTool"`、`".ray"`、`".time"`）→ 仅损坏工具回落默认，其余工具无损保留；
     - 单字段类型错误（如 `thickness: true` 或 `thickness: 99`、`lineStyle: "bad"`）→ 仅该字段或越域值被修正，其余字段保留；
     - `textStyle` 部分字段损坏 / `fontSize: true` / `fontSize: 999` → 容错回落与夹取。
2. **`DefaultSettingsDAOTests.swift`**（`KlineTrainerPersistenceTests/`）与 **`InMemoryDBFakesTests.swift`**：
   - `drawing_global_defaults` 写入与读回完整往返（含 10 工具不同配置 + `.text` + `snapEnabled == false`）。
   - 老库缺失 `drawing_global_defaults` 键 → 加载返回 `.default`，不抛错。
   - 库中 `drawing_global_defaults` 为损坏字符串 → `loadSettings` 容错回落 `.default`，不抛 `.dbCorrupted`、不阻塞 `SettingsStore`。
   - `resetCapital` 与 `DefaultAppDB.resetAllTrainingProgress` 保留用户的 `drawingGlobalDefaults`。
   - `repairAllToDefaults` 清除 `drawing_global_defaults` 并恢复为 `.default`。
3. **`DrawingSessionGlobalDefaultsTests.swift`**（`KlineTrainerPersistenceTests/`）：
   - `startNewNormalSession`、`replay`、`review`、`resumePendingReview` 均以 `SettingsStore` 中的 11 工具默认与 `snapEnabled` 初始化 `engine.drawingSession`（含切换不同工具验证各自默认、验证 `.text` 默认、验证 `snapEnabled`）。
   - **Replay clean-skip 关键回归**：全局默认自定义为非出厂值（如 `.horizontal` 改为 `.cyan` + `.dash2`）后开新 `replay`，未做任何操作前不触发 dirty（`replayBaselineMatches` 成立，`saveProgress` 不落冗余行）。
   - **续局单槽兼容（方案 A）**：`resumePending` / `resumePendingReplay` 均保留全局 `.text`、`snapEnabled` 及未在单槽覆盖的工具默认，同时保留存档的 `pending.drawingDefaultStyle` 在 `defaultStyle` 上。
   - **不回写全局不变量**：在局内修改 `DrawingSession` 样式或调用 `setSnapEnabled` 后，`settingsStore.settings.drawingGlobalDefaults` 保持原样不变；新开下一局仍使用主页全局默认。
4. **`SettingsDrawingDefaultsSourceGuardTests.swift`**（`KlineTrainerContractsTests/UI/`）：
   - 守卫 `SettingsRoute` 包含 `case drawingDefaults`；
   - 守卫 `SettingsPanel.swift` 行数 `< 500`、不含 `"画线默认"` / `"P6 规划"`、在 `appearanceSection` 挂载 `NavigationLink(value: SettingsRoute.drawingDefaults)` 且路由到 `SettingsDrawingDefaultsView`；
   - 守卫 `SettingsDrawingDefaultsView.swift` 不直接调用被隔离轨道禁用类型（`TrainingEngine`、`KLineView`、`RenderStateBuilder`、`HomeView`、`AppRootView` 等）；
   - 守卫 `DrawingSession.swift` 中新增的 `func seedGlobalDefaults(` 与 `func setSnapEnabled(` 均存在且不为 `public`；
   - 守卫 `DrawingGlobalDefaults` 编解码与归一化不破坏既有 `G1`/`G5`/`G7`/`T2b`。

### 6.2 验收与交付门禁
1. Host 测试：`swift test --package-path ios/Contracts` 全绿；
2. Mac Catalyst 门禁：`xcodebuild test`（含 `bash .github/scripts/catalyst-gate.sh` 与 `bash .github/scripts/catalyst-gate.test.sh`）；
3. iOS Simulator 构建：`xcodebuild build -project ios/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`；
4. 代码质量检查：`./scripts/quality-check.sh --swift`。

---

## 独立评审记录（L2 Spec Review）

```text
Review: P6 Design Spec (docs/superpowers/specs/2026-12-05-drawing-p6-global-defaults-design.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[glob, grep, read], stopReason=stop, errors=[]
Reason: 跨模块配置模型、容错持久化、Settings UI 与 5 入口对局注入，涉及多个源码守卫与并发约束
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1（`CHANGES_REQUIRED`）**：指出 Swift 6 `@Sendable` 闭包捕获不兼容（M1）、`Slider` 异步落盘导致回显延迟（M2）、遗漏原型「K线背景/纯净画布」切换（m1）、`version` 语义未定（m2）、P4 共享契约与 `internal` 守卫缺失（m3）、`TrackD` raw 文本含注释限制（m4）及 `isCustomized` / toast 文案细节（s1-s3）。
- **Round 2（`PASS`）**：全部阻塞项与次要项均已修订回 Spec 并经逐文件核验关闭；无新增缺陷。
