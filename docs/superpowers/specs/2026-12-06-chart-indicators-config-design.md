# 经典技术指标库、参数自定义与 0/1/2 副图槽位设计 Spec

- **日期**：2026-12-06
- **分支**：`feat/chart-indicators-config`（基线 `origin/main` `99420fd1`，PR #260 已合入）
- **轨道**：轨道 B · B2
- **Workflow 分类**：**W3**（需求对齐已确认 `1A / 2A / 3A(60/15/25) / 4A` → Spec + 独立 L2 评审 → Plan + 独立 L2 评审 → TDD 实施 → 全量验证 + 独立 Pre-PR 评审）

---

## 1. 背景、目标、非目标与并行隔离禁区

### 1.1 背景与目标
当前图表仅支持读取训练组包内预计算的 `KLineCandle.ma66` / `bollUpper/Mid/Lower` / `macdDiff/Dea/Bar`，副图固定为 `成交量(15%) + MACD(25%)` 两槽位（主图固定 `60%`），既不支持多周期均线/EMA/KDJ/RSI/WR/ATR/OBV 与自定义参数，也无法在看盘时切换「纯裸 K / 1 副图 / 2 副图」以释放主图纵向空间。

本设计的目标是在**纯客户端 Swift 层**实现一套完整、微秒级、可配置且与既有交互几何无缝协同的技术指标系统：
1. **100% 纯客户端实时计算**：直接消费内存中当前周期的 `KLineCandle` OHLCV 序列计算全部主/副图指标，零后端改动、零训练组 SQLite/AppDB Schema 迁移、不改变 `CONTRACT_VERSION`。
2. **天然兼容半根动态聚合蜡烛（`PartialAggregateCandle`）**：当当前可见末端是进行中的高周期聚合 K 线（`endGlobalIndex > tick`）时，用已揭示 `.m3` 合成后的 `PartialAggregateCandle` 实时重算末端及受影响指标（零拷贝全数组、零未来数据前窥）。
3. **主图多选自由叠加 + 一键纯裸 K**：支持 MA（最多 6 条独立可开关/改周期均线）、EMA（最多 6 条独立可开关/改周期指数均线）、BOLL（自定义周期 `N` 与倍数 `K`）自由多选叠加，并提供「纯裸 K 模式」一键开关（隐藏全部主图叠加而不丢失原有勾选）。默认配置兼容老体验：`MA66 + BOLL(20, 2.0)` 开启，预置 `MA5/10/20/60/120` 槽位（关）与 6 条 EMA 槽位（关）。
4. **0/1/2 副图动态槽位与 7 类经典副图指标**：支持无（隐藏槽位）、`VOL（含可配均量线）`、`MACD(12, 26, 9)`、`KDJ(9, 3, 3)`、`RSI(6/12/24)`、`WR(6/10)`、`ATR(14)`、`OBV(含可配均线)`。默认槽位 1 = `VOL`、槽位 2 = `MACD`，高度配比：0 副图 = `100%` 主图；1 副图 = `75% / 25%`；2 副图 = `60% / 15% / 25%`。
5. **几何、十字星与 P4 局部放大镜同步对齐**：主图安全区与 `PriceRange` 动态随激活主图叠加包络及 `0/1/2` 副图高度变化；十字星吸附、坐标轴时间标签与 P4 局部放大镜同步联动，绝不裁剪越界或点选失准。
6. **双入口配置与全局持久化**：指标配置挂载到 `AppSettings`，经既有 `settings` key-value 表容错存取；首页「设置 → 看盘指标设置」与训练看盘顶栏「指标」快捷浮层双向同步、跨局生效。

### 1.2 明确非目标（Out of Scope）
- **不做** TradingView PineScript / 文华麦语言式的用户代码或自定义公式解析脚本引擎。
- **不做** 后端接口或训练组数据文件生成管线的任何变更。
- **不做** `AppDB` / `PendingTraining` / `PendingReplay` 表结构迁移。
- **不越界做 `D1`**：不修改双面板上下周期切换手势与 `periodCombos` 列表。

### 1.3 并行隔离禁区（严禁修改）
为确保与轨道 C（`C1.5`）及轨道 A（`A1.5`）并行开发零冲突，以下文件在本分支**严格只读，零改动**：
- **轨道 C（`C1.5`）禁区**：
  - `ios/Contracts/Sources/KlineTrainerContracts/Models.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TickEngine.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/PartialAggregateCandle.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSidebarContent.swift`（本设计在图内顶部紧凑数值栏展示指标数值，完全不改动 `CrosshairSidebarContent.swift`）
  - `backend/**`
- **轨道 A（`A1.5`）禁区**：
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift`

---

## 2. 方案比选（Approaches）

### 方案 A（采纳）：纯 Swift 因果序列计算引擎 + 面板级轻量缓存 + `AppSettings` 容错持久化 + 零侵入几何兼容
- **做法**：
  - 新增 `IndicatorCalculator` 纯函数模块：以 `candles: ArraySlice<KLineCandle>`（因果前缀 `0...currentIdx`）和可选 `lastCandleOverride: KLineCandle?` 为输入，零全数组拷贝完成 10 类指标与聚合末根更新；
  - 在 `TrainingEngine` 内维护 `chartIndicatorConfig`（`@Observable` 属性）与 `@ObservationIgnored` 面板级计算缓存（按 `(panel, period, revealedCount, partialTipSignature, config)` 命中，平移/缩放/移动十字星 O(1) 复用）；
  - `ChartPanelFrames.split(in:subChartCount:)` 保持 `volumeChart` / `macdChart` 对未启用槽位退化为贴 `rect.maxY` 零高矩形，使得既有 `AxisGridLayout.timeTicks` 与 `CrosshairLayout.resolve` **零改动**即可随 0/1/2 副图自动对齐底边与竖线长度；
  - 配置挂载于 `AppSettings.chartIndicatorConfig`，参照 `DrawingGlobalDefaults` 的 `settings` key-value + `decodeTolerant` 模式持久化。
- **优点**：完全满足纯客户端、零迁移、不触碰禁区、微秒级性能、所有核心算法和几何布局可在 macOS `swift test` 全覆盖。

### 方案 B（否决）：扩展训练组 SQLite/Backend 预计算列
- 违反「零后端改动、零 DB Schema 迁移、不改 `CONTRACT_VERSION`」硬边界；无法支持自定义周期及 `PartialAggregateCandle` 动态计算。

### 方案 C（否决）：在 UIKit `KLineView.draw(_:)` 内逐帧重算
- `RenderStateBuilder.make` 在进入 `KLineView.draw(_:)` 之前就需要完整激活指标包络来计算 `PriceRange` 与副图 `NonDegenerateRange`；在 `draw` 内重算会导致坐标轴范围与曲线脱节、无法在无 UIKit 的 host `swift test` 中验证，且在拖拽/十字星移动时造成重复计算。

---

## 3. 数据模型与容错持久化（`ChartIndicatorConfig`）

新增纯值文件：`ios/Contracts/Sources/KlineTrainerContracts/Indicators/ChartIndicatorConfig.swift`（零 UIKit 依赖，遵循 `Equatable, Hashable, Codable, Sendable`）。

### 3.1 主图指标配置
```swift
public struct MovingAverageLineConfig: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var id: Int { slotIndex }
    public let slotIndex: Int        // 0-based 固定槽位号（MA/EMA 0..<6；VOL/WR 0..<2；RSI 0..<3）
    public var isEnabled: Bool
    public var period: Int           // 有效范围 1...500
    public var colorIndex: Int       // 调色板槽位索引 0..<6（用于明确区分多线颜色）
}

public struct BOLLConfig: Equatable, Hashable, Codable, Sendable {
    public var isEnabled: Bool       // 默认 true
    public var period: Int           // 默认 20，有效范围 2...500（std 需 >= 2 才能成带）
    public var multiplier: Double    // 默认 2.0，有效范围 0.1...5.0（保留两位小数）
}

public struct MainChartIndicatorConfig: Equatable, Hashable, Codable, Sendable {
    public var nakedMode: Bool       // 默认 false；true 时关闭全部主图叠加显示与包络计算，保留原有勾选
    public var maLines: [MovingAverageLineConfig]   // 固定 6 条
    public var emaLines: [MovingAverageLineConfig]  // 固定 6 条
    public var boll: BOLLConfig
}
```
- **默认值（`MainChartIndicatorConfig.default`）**：
  - `nakedMode = false`
  - `maLines`（6 槽位）：
    - slot 0: `MA5` (`isEnabled: false`, `period: 5`, `colorIndex: 0`)
    - slot 1: `MA10` (`isEnabled: false`, `period: 10`, `colorIndex: 1`)
    - slot 2: `MA20` (`isEnabled: false`, `period: 20`, `colorIndex: 2`)
    - slot 3: `MA60` (`isEnabled: false`, `period: 60`, `colorIndex: 3`)
    - slot 4: `MA66` (`isEnabled: true`, `period: 66`, `colorIndex: 4` — 紫色兼容老用户习惯)
    - slot 5: `MA120` (`isEnabled: false`, `period: 120`, `colorIndex: 5`)
  - `emaLines`（6 槽位，全部默认关闭）：
    - `EMA12(0), EMA26(1), EMA50(2), EMA100(3), EMA144(4), EMA200(5)`
  - `boll`：`isEnabled: true, period: 20, multiplier: 2.0`
- **有效叠加语义**：
  - 当 `nakedMode == true` 时：`effectiveMALines == []`、`effectiveEMALines == []`、`effectiveBoll == nil`。
  - 当 `nakedMode == false` 时：独立取 `maLines.filter(\.isEnabled)`、`emaLines.filter(\.isEnabled)` 与 `boll.isEnabled ? boll : nil`，**允许三类自由多选叠加**。

### 3.2 副图槽位与参数配置
```swift
public enum SubChartIndicatorType: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case none   // 无（隐藏槽位）
    case vol    // 成交量 + 均量线
    case macd   // MACD
    case kdj    // KDJ
    case rsi    // RSI
    case wr     // WR 威廉指标
    case atr    // ATR 真实波幅均值
    case obv    // OBV + 均线
}

public struct SubChartIndicatorParams: Equatable, Hashable, Codable, Sendable {
    public var vol: VOLParams       // 默认 maLines: [MA5(true), MA10(true)]，周期 1...500
    public var macd: MACDParams     // 默认 fast: 12, slow: 26, signal: 9，范围 1...500 且 fast < slow
    public var kdj: KDJParams       // 默认 period: 9 (1...500), kSmooth: 3 (1...100), dSmooth: 3 (1...100)
    public var rsi: RSIParams       // 默认 lines: [6(true), 12(true), 24(true)]，周期 1...500
    public var wr: WRParams         // 默认 lines: [6(true), 10(true)]，周期 1...500
    public var atr: ATRParams       // 默认 period: 14，范围 1...500
    public var obv: OBVParams       // 默认 maEnabled: true, maPeriod: 30，范围 1...500
}
```
- **副图槽位模型**：
  - `subChart1: SubChartIndicatorType`（默认 `.vol`）
  - `subChart2: SubChartIndicatorType`（默认 `.macd`）
  - `activeSubCharts: [SubChartIndicatorType]`：`[subChart1, subChart2].filter { $0 != .none }`。
  - **紧凑排布不变量**：若槽位 1 设为 `.none`、槽位 2 设为 `.macd`，则 `activeSubCharts == [.macd]`（共 `1` 个副图，占底部 25%，主图占 75%），不会在主图与副图 2 之间留下空洞。
  - 若需限制两副图互不重复或允许同指标不同用途？本设计**允许用户独立选择两个槽位**（如均选 `.none` 为 0 副图），不强制互斥禁用选项；UI 上在两槽位完全相同（非 `.none`）时正常显示或提示，计算引擎按槽位索引分别渲染，互不冲突。

### 3.3 规范化（`normalized()`）与逐字段容错解码
- `ChartIndicatorConfig.normalized() -> ChartIndicatorConfig`（幂等纯函数）：
  - `maLines` / `emaLines` 按 `0..<6` 对齐固定槽位长度与 `slotIndex`（缺位补默认，多余截断），`period` clamp 至 `1...500`，`colorIndex` 取模对齐 `0..<6`。
  - `boll.period` clamp 至 `2...500`；`boll.multiplier` 若非有限（`NaN`/`Inf`）回落 `2.0`，否则 clamp 至 `0.1...5.0` 并四舍五入至 2 位小数防浮点漂移。
  - `macd`：`fast = clamp(fast, 1...499)`，`slow = clamp(slow, (fast + 1)...500)`（确保 `fast < slow` 成立），`signal = clamp(signal, 1...500)`。
  - `kdj`：`period = clamp(period, 1...500)`，`kSmooth = clamp(kSmooth, 1...100)`，`dSmooth = clamp(dSmooth, 1...100)`。
  - `vol.maLines`（2 槽位）、`rsi.lines`（3 槽位）、`wr.lines`（2 槽位）、`atr.period`（`1...500`）、`obv.maPeriod`（`1...500`）均执行相同槽位对齐与区间 clamp。
- **逐字段容错解码 `decodeTolerant(from raw: String?) -> ChartIndicatorConfig`**：
  - 采用基于 `JSONSerialization` 的逐字段/逐子字典解析（不直接用全量 `JSONDecoder` 整树抛错），遵循 `DrawingGlobalDefaults` 容错哲学：
    1. `raw == nil`、空串、非法 JSON、顶层非字典 → 直接返回 `.default`（**绝不抛 `.dbCorrupted`**，不阻塞交易与资金设置加载）。
    2. 某字段缺失、类型不匹配（例如把 `Int` 写成 `"abc"`）、枚举为未知字符串、数值越界或非有限 → **仅该字段/该槽位回落默认**，其余合法字段完整保留。
    3. 列表元素中第 `k` 项合法、第 `k+1` 项损坏 → 仅第 `k+1` 项回落对应默认槽位，第 `k` 项保留。
    4. 最终统一 `.normalized()` 输出。
  - 同时提供标准 `Codable` 实现：`init(from:)` 按默认合成/显式键值解码，容错持久化统一经 `decodeTolerant(from:)`（遵循 `DrawingGlobalDefaults` 单轨实践），`encode(to:)` 输出规范化后的稳定 JSON。

### 3.4 `AppSettings` 与 `SettingsDAO` 持久化（零迁移）
- [AppState.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/AppState.swift)：
  - `AppSettings` 新增 `public var chartIndicatorConfig: ChartIndicatorConfig`；
  - `init(..., chartIndicatorConfig: ChartIndicatorConfig = .default)` 默认参数保持全部既有调用方源码兼容；
  - `init` 体内自动执行 `self.chartIndicatorConfig = chartIndicatorConfig.normalized()`。
- [SettingsDAOImpl.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift)：
  - 新增静态键：`private static let keyChartIndicatorConfig = "chart_indicator_config"`；
  - `loadSettings(_:)`：通过 `ChartIndicatorConfig.decodeTolerant(from: dict[keyChartIndicatorConfig])` 读取（缺键或损坏均安全回落默认，零 `.dbCorrupted`）；
  - `saveSettings(_:settings:)`：规范化后若等于 `.default` 则 `DELETE FROM settings WHERE key = ?`（保持默认态表内零冗余键），否则 `encodeJSONString()` 后 `INSERT OR REPLACE`；
  - `repairAllToDefaults(_:)`：执行 `DELETE FROM settings WHERE key = ?` 清理 `keyChartIndicatorConfig`。
- [InMemoryFakes.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift)：
  - `InMemorySettingsDAO.saveSettings` 同步执行 `normalized.chartIndicatorConfig = s.chartIndicatorConfig.normalized()`；
  - `InMemorySettingsDAO.resetCapital` 透传保留 `chartIndicatorConfig: settings.chartIndicatorConfig`。

---

## 4. 纯 Swift 实时计算引擎（`IndicatorCalculator`）

新增文件：`ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorCalculator.swift`（平台无关纯 Swift，无 UIKit/GRDB 依赖）。

### 4.1 统一输入与因果/聚合约束
```swift
public enum IndicatorCalculator {
    // 统一传入因果可见前缀 allCandles[0...currentIdx]，可选传入末端聚合覆盖蜡烛
    // 当 i == candles.endIndex - 1 且 lastCandleOverride != nil 时，视第 i 根为 lastCandleOverride，其余索引直读 candles[i]，零全数组拷贝
}
```
- **禁止前窥**：渲染管线只将 `allCandles[0...currentIdx]` 传入计算器，未来未揭示 K 线绝不参与任何 EMA/SMA/高低点递推。
- **半根动态聚合 K 线兼容**：只要当前有效最后一根（`currentIdx`）处于未收口聚合状态（`candles[currentIdx].endGlobalIndex > tick`），无论当前视口是否滚动到最新末端（回看历史或停在实时末端），全前缀序列的末端都使用 `PartialAggregateCandle.synthesize(...)` 合成后的覆盖蜡烛参与计算，传入 `lastCandleOverride`（零全数组拷贝、零未来数据前窥）。
- **全局数值安全契约**：
  1. 暖机期长度不足（如 `count < N`）或窗口/前序存在非有限值时返回 `nil`；
  2. 所有输入字段（`open/high/low/close/volume`）先检查 `.isFinite`，任意非有限值立即输出 `nil` 而不让 `NaN`/`Inf` 进入累加器或递推状态；
  3. 计算结果输出前检查 `.isFinite`，非有限一律返回 `nil`；
  4. 所有分母显式判定 `abs(denom) <= 1e-12`（或 `denom <= 0`），绝不出现隐式除零。

### 4.2 全部 10 类指标精确公式与边界规则

1. **`MA(N)`（简单移动平均，用于主图 MA 与均量线）**
   - 周期：`N >= 1`。
   - 对索引 `k ∈ 0..<count`：
     - `k < N - 1` → `nil`。
     - `k >= N - 1`：对窗口 `k - N + 1 ... k` 若全部值 `.isFinite`，输出均值 `sum / Double(N)`；否则 `nil`。
   - 精度防漂移：在长序列使用滑动和时，为消除 `sum += x_in - x_out` 浮点累积误差（或窗口内含非有限后恢复），每 256 步重算一次窗口和，并在窗口内任一元素非有限时跳过输出 `nil`。

2. **`EMA(N)`（指数移动平均，用于主图 EMA 与 MACD 中间量）**
   - 周期：`N >= 1`，平滑系数 $\alpha = \frac{2.0}{N + 1.0}$。
   - 暖机与递推：
     - 维护连续有效输入计数 `validRun` 与当前 `ema: Double?`；
     - 遇到非有限输入：置 `ema = nil`，`validRun = 0`，输出 `nil`；
     - 遇到有限输入：`validRun += 1`；若 `validRun < N` 输出 `nil`；若 `validRun == N` 以最近连续 `N` 个有限值的算术平均作为种子 `ema = SMA_N`；若 `validRun > N` 递推 `ema = prevEMA * (1 - alpha) + value * alpha`。
   - `N == 1` 时 $\alpha = 1.0$，首个有限值即等于自身。

3. **`BOLL(N, K)`（布林带）**
   - 参数：`N >= 2`，`K > 0`（默认 `N = 20, K = 2.0`）。
   - `k < N - 1` 或窗口内存在非有限收盘价 → `(upper: nil, mid: nil, lower: nil)`。
   - `mid = mean(close[k-N+1...k])`。
   - 总体标准差（与国内行情软件 / 原数据生成口径一致）：
     $$\sigma = \sqrt{\max\left(0, \frac{1}{N} \sum_{j=k-N+1}^{k} (c_j - \text{mid})^2\right)}$$
     （采用两遍方差求和 $\sum (c_j - \text{mid})^2$，杜绝单遍平方差 $\sum c_j^2 - N\text{mid}^2$ 的大数吃小数灾难性抵消与负零问题）。
   - `upper = mid + K * std`，`lower = mid - K * std`。
   - 平盘（全相等收盘价）时 `std == 0`，三轨合一等于 `mid`（`upper == mid == lower`），安全有效。

4. **`VOL`（成交量 + 均量线）**
   - 成交量柱值：`Double(max(0, candle.volume))`（兼容 0 成交量停牌/集合竞价边界）。
   - 均量线：对 `volumes: [Double]` 调用 `MA(N)`。

5. **`MACD(fast, slow, signal)`（默认 `12, 26, 9`）与 `EMA` 口径决策**
   - **关于默认 MACD(12,26,9) 与历史预计算列口径的显式架构决策**：
     - 本仓库既有后端预计算管线（`backend/kline_transform.py`）使用 `pandas.Series.ewm(span=N, adjust=False).mean()`（以第 0 根为种子、前段无暖机 `nil`）；而经典金融软件（如文华/同花顺）与纯客户端多周期指标体系中，主图 `EMA(N)` 需要显式暖机期（`i < N-1` 为 `nil`，第 `N-1` 根以 SMA_N 起步）以避免超短样本初期失真。
     - 本设计明确选择：**全客户端统一采用单一、清晰、无条件分叉的标准 EMA + MACD 公式（EMA 前 `N-1` 根暖机 `nil`，第 `N-1` 根用 SMA_N 种子；DIF 从 `slow - 1` 起步，DEA 为 DIF 有效段上的 `EMA(signal)`，即从第 `slow + signal - 2` 根起步，对 `12/26/9` 为索引 `25` 与 `33`；Bar = `2.0 * (DIF - DEA)`）**。
     - **与旧预计算列的差异声明**：在序列最前端（第 0~32 根），动态计算 MACD 将按标准暖机期留空（这与标准 A 股看盘软件开盘前 33 根表现一致），中后段因指数衰减快速收敛并与真实走势吻合。`MA66` 与 `BOLL(20, 2.0, ddof=0)` 与既有后端预计算列数学定义完全一致（纳入客户端 vs 预计算 fixture 容差对拍测试）；MACD 故意采用上述单一标准暖机公式以避免为默认 `12/26/9` 维护两套语义分裂的双口径代码。
   - **MACD 计算定义**：
     - 约束：`1 <= fast < slow <= 500`，`1 <= signal <= 500`。
     - 计算 `emaFast = ema(closes, period: fast)`，`emaSlow = ema(closes, period: slow)`；
     - `dif[i] = (emaFast[i] != nil && emaSlow[i] != nil) ? (emaFast[i]! - emaSlow[i]!) : nil`；
     - `dea`：在 `dif` 序列上跑 `EMA(signal)`（即从首个非 `nil` 的 `dif` 开始计数，前 `signal - 1` 个有效 `dif` 处 `dea = nil`，第 `signal` 个有效 `dif` 处用这 `signal` 个 `dif` 均值作种子，之后指数递推 $\alpha = 2 / (\text{signal} + 1)$）；
     - `bar[i] = (dif[i] != nil && dea[i] != nil) ? 2.0 * (dif[i]! - dea[i]!) : nil`（A 股 2× 倍率标准）。

6. **`KDJ(N, M1, M2)`（默认 `9, 3, 3`）**
   - 周期：`N >= 1, M1 >= 1, M2 >= 1`。
   - 对 `i < N - 1` 或窗口 `[i-N+1...i]` 内 `high`/`low`/`close[i]` 存在非有限值 → `(nil, nil, nil)`，且不污染或推进递推态；
   - 计算窗口最高价 `hhv = max(high)`、窗口最低价 `llv = min(low)`；若 `hhv < llv` 视为脏数据返回 `nil`；
   - `rsv = (hhv - llv) <= 1e-12 ? 50.0 : min(max(((close[i] - llv) / (hhv - llv)) * 100.0, 0.0), 100.0)`（平盘除零保护输出 `50.0`，同时显式 clamp 至 `[0.0, 100.0]` 防止脏数据极端越界导致 `20/50/80` 参考线失效）；
   - 递推初值（首个有效 RSV 之前）：`prevK = 50.0, prevD = 50.0`；
   - $K_i = \frac{(M_1 - 1)\cdot \text{prevK} + \text{RSV}_i}{M_1}$，$D_i = \frac{(M_2 - 1)\cdot \text{prevD} + K_i}{M_2}$，$J_i = 3 K_i - 2 D_i$（注：$J$ 按经典定义可大于 100 或小于 0）。

7. **`RSI(N)`（Wilder 平滑相对强弱指数，默认 `6 / 12 / 24`）**
   - 周期：`N >= 1`。
   - `i == 0` 恒返回 `nil`（无前收盘差值）。
   - 计算逐根涨跌：`delta = close[i] - close[i-1]`，`gain = max(delta, 0)`，`loss = max(-delta, 0)`；任一 `close` 非有限则重置暖机并输出 `nil`。
   - 当连续有效差分个数 `< N`（常规首段为 `i < N`）：输出 `nil`；
   - 刚好满 `N` 个连续有效差分时：`avgGain = sumGain / Double(N)`，`avgLoss = sumLoss / Double(N)`；
   - 后续每根：`avgGain = (prevAvgGain * Double(N - 1) + gain) / Double(N)`，`avgLoss = (prevAvgLoss * Double(N - 1) + loss) / Double(N)`；
   - 除零与平盘保护：
     - `avgGain <= 1e-12 && avgLoss <= 1e-12` → `50.0`（完全平盘中性值）；
     - `avgLoss <= 1e-12` → `100.0`（纯涨无跌）；
     - `avgGain <= 1e-12` → `0.0`（纯跌无涨）；
     - 其余：`100.0 - 100.0 / (1.0 + avgGain / avgLoss)`，clamp 至 `[0.0, 100.0]`。

8. **`WR(N)`（威廉指标，默认 `6 / 10`）**
   - 采用 A 股 / 同花顺主流 **`[0, 100]` 正向口径**：
     $$\text{WR}_i = \frac{\text{HHV}_N - \text{Close}_i}{\text{HHV}_N - \text{LLV}_N} \times 100$$
     （其中 0 代表处于周期最高价超买区，100 代表处于周期最低价超卖区，与图表 Y 轴参考线 `20 / 80` 天然匹配）。
   - `i < N - 1` 或窗口存在非有限值 → `nil`；
   - 平盘保护：`(hhv - llv) <= 1e-12` → `50.0`；结果 clamp 至 `[0.0, 100.0]`。

9. **`ATR(N)`（平均真实波幅，Wilder 平滑，默认 `14`）**
   - 真实波幅 `TR[i]`：
     - `i == 0`（或前一根 `close` 非有限）：`TR[0] = max(0.0, high[0] - low[0])`；
     - `i > 0`：`TR[i] = max(high[i] - low[i], abs(high[i] - close[i-1]), abs(low[i] - close[i-1]))`。
     - 若 `high`/`low`/`close` 非有限，`TR[i] = nil` 并重置暖机。
   - 暖机与 Wilder 递推（与主流 `TR` 序列同长）：
     - `N == 1` 时从 `i == 0` 即有值（`ATR[0] = TR[0]`）；
     - 连续有效 `TR` `< N` 时输出 `nil`；
     - 满 `N` 个时 `ATR = mean(last N TR)`；
     - 之后 `ATR = (prevATR * Double(N - 1) + TR[i]) / Double(N)`。

10. **`OBV`（能量潮 + `MAOBV(M)`，默认 `M = 30`）**
    - `i == 0`：`obv[0] = 0.0`（主流增量基准，若 `close[0]` 非有限则 `nil`）；
    - `i > 0`：
      - 若当前与前序 `close` 皆有限：
        - 若之前无有效 `prevOBV`（例如中间遇到过非有限脏值后恢复），以当前位置重播种 `obv[i] = 0.0`（与 EMA/RSI 等遇到脏值重置暖机的策略保持一致）；
        - 否则按成交量 `v = Double(max(0, candle.volume))` 递推：
          - `close[i] > close[i-1]` → `prevOBV + v`
          - `close[i] < close[i-1]` → `prevOBV - v`
          - `close[i] == close[i-1]` → `prevOBV`
      - 任一 `close` 非有限 → 输出 `nil` 并重置 `prevOBV = nil`；
      - 零成交量时 `obv` 保持不变，完全安全；
    - `maObv`：对 `obv` 序列应用 `MA(M)`（仅当 `obvParams.maEnabled == true` 时启用计算与渲染）。

### 4.3 性能与缓存架构
- **缓存结构**：在 `TrainingEngine` 新增：
  - `public var chartIndicatorConfig: ChartIndicatorConfig = .default`
  - `@ObservationIgnored private var indicatorCache: [PanelId: PanelIndicatorCache] = [:]`
- **缓存键（`IndicatorCacheKey`）**：
  `(period: Period, revealedCount: Int, partialTip: PartialTipFingerprint?, config: ChartIndicatorConfig)`
  其中 `PartialTipFingerprint` 记录当前末端聚合 K 线合成后的 `(globalIndex, open, high, low, close, volume)`（非聚合期或收口期为 `nil`）。
- **收益**：
  - 平移（pan）、双指缩放（pinch）、移动十字星（crosshair）不改变 `revealedCount` 与 `partialTip`，缓存 **O(1) 命中**，仅需从缓存结果中按 `viewport.startIndex ..< startIndex + visibleCount` 切片算 Y 轴极值；
  - 每次 tick 推进仅重算当前周期序列（在最坏情况下如完整加载 9,600+ 根 `.m3` 前缀且全部 6+6 MA/EMA + BOLL + 2 副图全开时，约 ~20 条 `Double?` 序列线性单趟扫描耗时通常在 ~1–3ms 级，对 200~3,000 根周期图在亚毫秒级，满足实时看盘刷新需求）。

---

## 5. 动态 0/1/2 副图几何、值域与同步对齐

### 5.1 `ChartPanelFrames` 动态拆分（[Geometry.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift)）
保持既有公开 API 与字段向后兼容（`mainChart`, `volumeChart`, `macdChart` 及 1-arg `split(in rect: CGRect)`）：
```swift
public static func split(in rect: CGRect) -> ChartPanelFrames {
    split(in: rect, subChartCount: 2)
}

public static func split(in rect: CGRect, subChartCount: Int) -> ChartPanelFrames {
    let clamped = min(max(subChartCount, 0), 2)
    switch clamped {
    case 0:
        let main = rect
        let collapsed = CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0)
        return ChartPanelFrames(mainChart: main, volumeChart: collapsed, macdChart: collapsed)
    case 1:
        let mainH = rect.height * 0.75
        let subH = rect.height - mainH
        let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
        let sub1 = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: subH)
        let collapsed = CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0)
        return ChartPanelFrames(mainChart: main, volumeChart: sub1, macdChart: collapsed)
    default:
        let mainH = rect.height * 0.60
        let volH = rect.height * 0.15
        let macdH = rect.height * 0.25
        let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
        let vol = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: volH)
        let macd = CGRect(x: rect.minX, y: rect.minY + mainH + volH, width: rect.width, height: macdH)
        return ChartPanelFrames(mainChart: main, volumeChart: vol, macdChart: macd)
    }
}

/// 激活的副图矩形列表（0、1 或 2 个，顺序对应 activeSubCharts 槽位）。
public func activeSubChartFrames(subChartCount: Int) -> [CGRect] {
    switch min(max(subChartCount, 0), 2) {
    case 0: return []
    case 1: return [volumeChart]
    default: return [volumeChart, macdChart]
    }
}
```
- **关键不变量**：无论 `subChartCount` 为 `0`、`1` 或 `2`：
  1. `mainChart.minY == rect.minY`、`mainChart.width == rect.width`；
  2. `macdChart.maxY == rect.maxY`（即使在 0/1 副图时退化为高 0 的底边锚定矩形）；
  3. **`AxisGridLayout.timeTicks` 与 `CrosshairLayout.resolve` 完全不用改**：它们读取 `frames.mainChart.minY` 到 `frames.macdChart.maxY`，在 0/1/2 副图下垂直网格线、时间刻度标签、十字星竖线底端自动贯穿整块面板至 `rect.maxY`，绝不悬空或越界！
  4. **单指缩放与平移不变量**：`mainChart.width == rect.width` 在 0/1/2 副图下不变，因此 `RenderStateBuilder.offsetBounds`、`PanLinkage` 与 `PinchZoomModel` 的横向步距几何天然兼容，同时 `RenderStateBuilder.makeViewport` 接收 `subChartCount` 参数确保 `ChartViewport.mainChartFrame` 实时使用 `frames.mainChart` 的新高度。

### 5.2 主图 `PriceRange` 动态包络
在 `Geometry.swift` 的 `PriceRange` 保留原 `calculate(from:)`（保证旧调用点与单测零破坏），新增：
```swift
public static func calculate(
    from candles: ArraySlice<KLineCandle>,
    overlayValues: [Double]
) -> PriceRange
```
- 计算流程：
  1. 取可见 `candles` 的 `min(low)` 与 `max(high)`；
  2. 遍历 `overlayValues`（**仅包含当前激活且非裸 K 状态下主图指标在可见切片内的有限数值**）：更新 `lo = min(lo, v)`，`hi = max(hi, v)`；
  3. 沿用既有 `topPaddingRatio = 0.14` 与 `bottomPaddingRatio = 0.08` 留白（平盘 `hi == lo` 时对称兜底 `pad = max(abs(lo) * bottomPaddingRatio, 1e-6)`）。
- **验证效果**：
  - 当开启 `BOLL` 或大周期 `MA120` 时，`PriceRange` 自动把可见均线/布林上下轨包进安全区内，不截断、不压顶；
  - 当切换为「纯裸 K 模式」或关闭偏离较远的均线时，`overlayValues` 为空，`PriceRange` 立即缩回贴合可见 K 线自身高低价，K 线实体纵向放大、视觉清晰。

### 5.3 各副图 `NonDegenerateRange` 与水平参考线规则
| 副图指标 | 值域采集（仅当前可见窗口切片） | Fallback | Y 轴水平参考线 / 刻度标注 |
| --- | --- | --- | --- |
| `VOL` | `[0.0]` + `visibleVolumes` + 已开启的 `visibleVolMA` 有限值 | `0.0...1.0` | 最大量刻度水平线（复用 `AxisGridLayout.volumeAxis` 格式 `万/亿`） |
| `MACD` | `[0.0]` + `visibleDIF` + `visibleDEA` + `visibleBar` 有限值 | `-0.001...0.001` | `0` 轴水平线与 `"0"` 标签 |
| `KDJ` | `visibleK/D/J` 有限值与 `[0.0, 100.0]` 联合包络（`J` 可超 100 或低于 0） | `0.0...100.0` | `20`、`50`、`80` 三条虚线/细参考线与左缘刻度 |
| `RSI` | 固定 `0.0...100.0`（`NonDegenerateRange.make(values: [0.0, 100.0], paddingRatio: 0.05)`） | `0.0...100.0` | `30`、`70` 参考线与左缘刻度 |
| `WR` | 固定 `0.0...100.0`（`NonDegenerateRange.make(values: [0.0, 100.0], paddingRatio: 0.05)`） | `0.0...100.0` | `20`、`80` 参考线与左缘刻度 |
| `ATR` | `[0.0]` + `visibleATR` 有限值 | `0.0...1.0` | 最大值/中位值参考线与左缘两位小数刻度 |
| `OBV` | `visibleOBV` +（开启时）`visibleMAOBV` 有限值 | `-1.0...1.0` | 若 `0` 在值域内画 `0` 线，顶部标当前窗口最大值（`万/亿` 格式化） |

> 注：副图值域全部通过 `NonDegenerateRange.make(...)` 构建，保证任何全空、暖机不足期（全 `nil`）或全等值输入下 `span > 0`，绝不除零或退化。

### 5.4 P4 局部放大镜与画线同步对齐（零触碰 `DrawingSession.swift`）
1. **高度与坐标映射同步**：
   - `DrawingLoupeLayout.zoomedMapper` 通过 `sourceViewport.mainChartFrame.height` 与 `sourceViewport.priceRange` 计算放大后价格跨度。当副图数量从 `2 → 0`（主图高度从 `60% → 100%`）或主图叠加切换导致 `priceRange` 变化时，`RenderStateBuilder.make` 产生的 `newState.viewport` 自动携带最新 `mainChartFrame` 与 `priceRange`；
   - `ChartContainerView.Coordinator.rebuildRenderState` 在每次重建时都将 `newState.viewport` 写入 `DrawingSession.viewportMappers` 与 `DrawingSession.previewSources`，由于 §6.4 已建立对 `engine.chartIndicatorConfig` 的观察订阅，配置变更将自动通过 `updateUIView -> rebuildRenderState` 同步刷新 P4 放大镜纵横倍率与画线点击映射，无需重复手动触发重绘。
2. **放大镜内叠加指标同步**：
   - 在 [DrawingLoupeGeometry.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift) 的 `DrawingLoupeState` 增加默认 `nil` 的可选字段 `public let mainOverlayData: MainChartOverlayData?`（不破坏任何现有初始化器或 `buildPreviewState`）；
   - `ChartContainerView` 在 `syncLoupeForResolvedDrag` / `syncLoupeForResolvedPendingDrag` 透传 `view.renderState.mainOverlayData`（新增重载参数带默认 `nil`）；
   - `DrawingLoupeCanvasView.draw(_:)` 在 `state.mainOverlayData` 非 `nil` 时按当前配置绘制主图 MA/EMA/BOLL（纯裸 K 时不绘制任何均线/BOLL）；仅当 `mainOverlayData == nil`（如设置页画线预览兜底）时保留旧 fallback 行为。

---

## 6. 渲染流水线与实时指标数值栏

### 6.1 渲染数据包（纯值层 `IndicatorRenderData.swift`）
新建 `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRenderData.swift`：
- `IndicatorSeriesPoint` / `IndicatorLineSeries`：
  - `label: String`（如 `"MA5"`、`"EMA12"`、`"K"`、`"RSI6"`）
  - `values: [Double?]`（与 `visibleCandles` 索引一一对齐的切片或带 base `startIndex` 对齐数组）
  - `colorToken: IndicatorColorToken`
  - `isDashed: Bool`（BOLL 使用虚线）
- `MainChartOverlayData: Equatable, Sendable`：
  - `maSeries: [IndicatorLineSeries]`
  - `emaSeries: [IndicatorLineSeries]`
  - `boll: BOLLSeries?`（`period`, `multiplier`, `upper/mid/lower: [Double?]`）
  - `allOverlayFiniteValues: [Double]`（供 `PriceRange.calculate(from:overlayValues:)` 使用）
- `SubChartRenderData: Equatable, Sendable`：
  - `slotIndex: Int`（`0` 或 `1`）
  - `type: SubChartIndicatorType`
  - `frame: CGRect`
  - `valueRange: NonDegenerateRange`
  - `payload: Payload`（枚举分流：`vol` / `macd` / `lines` 覆盖 KDJ/RSI/WR/ATR/OBV）
  - `referenceLines: [SubChartReferenceLine]`（如 `0`、`20/50/80`、`30/70` 等值与格式化标签）

### 6.2 `KLineRenderState` 与 `RenderStateBuilder` 扩展
- [KLineRenderState.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift) 新增（全部带默认值，完全保持既有 `init` 源兼容）：
  - `public let indicatorConfig: ChartIndicatorConfig = .default`
  - `public let mainOverlayData: MainChartOverlayData? = nil`
  - `public let subCharts: [SubChartRenderData] = []`
- [RenderStateBuilder.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift)：
  - `make(engine:panel:bounds:crosshair:)` 读取 `engine.chartIndicatorConfig`；
  - 由 `activeSubChartCount = config.activeSubCharts.count` 计算 `frames = ChartPanelFrames.split(in: bounds, subChartCount: activeSubChartCount)` 与 `subFrames = frames.activeSubChartFrames(subChartCount: activeSubChartCount)`；
  - 传入 `subChartCount` 给 `makeViewport(...)`，确保 `mainChartFrame` 精确匹配动态主图高度；
  - **末根聚合修正（全局一致）**：只要 `candles[currentIdx].endGlobalIndex > tick` 且 `m3` 有效，即合成 `partialCandle` 用于全前缀指标计算（`lastCandleOverride`），且当 `lastVisibleIdx == currentIdx` 时也用于更新可见切片 `slice[currentIdx]`；
  - **硬性 `PriceRange` 退役不变量**：`makeViewport(...)` 内部产生的 legacy `PriceRange.calculate(from:)` **严禁逃逸至最终渲染态**！无论是否命中 `PartialAggregateCandle` 分支，也不论是否滚动至最新根，`RenderStateBuilder.make` 在**所有路径**下都必须使用 `PriceRange.calculate(from: slice, overlayValues: mainOverlayData?.allOverlayFiniteValues ?? [])` 无条件重建 `renderViewport`（纯裸 K 模式 `overlayValues == []`，直接排除 K 线预计算 `ma66/boll*` 字段的旧包络污染，确保主图纵向立即放大贴合可见 K 线）；
  - **活跃副图紧凑 Zip 接线不变量**：对于 `i ∈ 0..<activeSubChartCount`，严格按位置一一对应绑定 `subCharts[i].slotIndex = i` 且 **`subCharts[i].frame = subFrames[i]`**（即当槽位 1 为 `.none`、槽位 2 为 `.macd` 时，`activeSubCharts == [.macd]`，`subCharts[0].frame == frames.volumeChart`（占底 25%），绝不硬编码绑定 `macdChart`）；同时兼容填充旧字段 `volumeRange` / `macdRange` 供既有读端参考。

### 6.3 `KLineView.draw(_:)`、遗留渲染退役与子图扩展
- [KLineView.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift) 显式退役遗留硬编码派发，防止双重绘制与错位渲染：
  - **主图轴网格**：`AxisGridLayout.resolve(...)` 仅取 `priceTicks`、`timeTicks`、`periodLabel`（**明确禁止 `KLineView+AxisGrid.swift` 的 `drawAxisLabels` 继续绘制 `resolved.volumeLabel` 与 `resolved.macdZeroLabel`**——改为仅在 `renderState.subCharts` 为空且属于传统静态兼容 `.empty` 场景外完全停用，所有激活副图的顶部/参考线标签统一由 `SubChartAxisLayout` 根据 `renderState.subCharts` 的真实 `frame` 渲染）；
  - **主图叠加渲染（退役原 `:138-139` 硬编码）**：在 `KLineView.draw(_:)` 中**移除**直接读取预计算字段的 `drawMA66(...)` 与 `drawBOLL(...)` 调用，统一改为单入口 `drawMainOverlays(ctx: mapper: candles: overlay: renderState.mainOverlayData, palette: currentPalette)`（`nakedMode` 时 `mainOverlayData == nil` 即零叠加）；既有静态方法 `KLineView.drawMA66` / `KLineView.drawBOLL` 仅保留给 `DrawingLoupeView` 在 `mainOverlayData == nil`（设置页预览）时兜底；
  - **副图动态渲染（退役原 `:140-141` 硬编码）**：在 `KLineView.draw(_:)` 中**移除**无条件调用的 `drawVolume(...)` 与 `drawMACD(...)`，统一改为 `drawSubCharts(ctx: viewport: subCharts: renderState.subCharts, candles: renderState.visibleCandles, palette: currentPalette)`（0 副图时不画任何副图；1/2 副图严格按 `subChart.frame` 与 `subChart.payload` 分流渲染）；
  - `drawSubCharts` 对每个 `SubChartRenderData` 先绘顶部分割线、参考虚线与刻度标签，再按 `payload` 渲染：
    - `.vol`：成交量柱（沿用 `SubChartLayout.volumeBars`）+ 均量折线；
    - `.macd`：MACD 柱与 DIF/DEA 折线（基于动态计算的 `dif/dea/bar` 序列，沿用 `D9` 断线与 `D11` 基线钳制）；
    - `.kdj` / `.rsi` / `.wr` / `.atr` / `.obv`：多色折线渲染（遇 `nil` 断段、跳过单点段）。
  - **图内实时指标数值栏**（新增纯计算布局 `IndicatorLegendLayout.swift` + `KLineView+IndicatorLegend.swift`）：
    - 在**主图顶部**（避开右上角周期角标 `44pt` 宽度）和**每个激活副图左上角**，绘制单行/自动换行裁剪的彩色紧凑指标数值读数（如 `MA66:12.34  BOLL(20,2):12.50/12.10/11.70`、`MACD(12,26,9) DIF:0.12 DEA:0.08 MACD:0.08`、`KDJ(9,3,3) K:62.4 D:58.1 J:71.0`）。
    - **取值索引规则**：
      - 当十字星激活且 `CrosshairLayout.resolve(...) != nil` 时，显示吸附蜡烛 `resolved.snappedIndex` 对应的实时指标值；
      - 常态无十字星时，显示当前可见切片最后一根蜡烛（即最新行情/当前 tick）的实时指标值；
      - 暖机不足 `nil` 时显示 `"--"`；
      - **纯裸 K 模式**下主图数值栏不显示指标字样（可选仅保留空白不遮挡 K 线）。
    - 该纯函数 `IndicatorLegendLayout.build(...)` 不依赖 UIKit，可在 host `swift test` 完整验证所有指标读数格式化、十字星联动切换与 `nil` 占位行为。

### 6.4 `@Observable` 订阅链路完整性
在 [ChartContainerView.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift) 的 `Coordinator.rebuildRenderState(bounds:)` 中，`bounds` 早退守卫**之前**必须显式读取：
```swift
_ = engine.chartIndicatorConfig
```
确保即便首帧 `bounds == .zero` 提前返回，SwiftUI `updateUIView` 也已建立对 `engine.chartIndicatorConfig` 的观察订阅；后续用户在训练内或首页修改任意指标开关/参数/副图数量时，双面板立即同步重绘。

---

## 7. 色彩体系（`IndicatorColorPalette`）

新增纯值文件：`ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorColorPalette.swift`（扩展自 `AppColorRGBA` / `AppColorScheme`，不修改 `Theme.swift` 既有 13 个冻结 token 值）。

- 为保证在深色图表背景（`#1A1A1F`）与浅色图表背景（`#FAFAFC`）下均具备高辨识度且相邻均线色相明确区分：
  - **6 条均线色槽位**（MA / EMA 共用语义明确的高对比色系，槽位 4 复用既有 `AppPalette.ma66` 紫色）：
    - Slot 0：琥珀金（明黄/深金）
    - Slot 1：青蓝（亮青/深青）
    - Slot 2：洋红粉（亮粉/深玫红）
    - Slot 3：翠绿蓝 / 天蓝（亮天蓝/深海蓝）
    - Slot 4：紫罗兰（复用 `AppPalette.forScheme(scheme).ma66`）
    - Slot 5：珊瑚橙（亮橙/深棕橙）
  - **BOLL**：复用 `AppPalette.forScheme(scheme).bollLine`（虚线）或明确区分三轨（本设计沿用老版本 `bollLine` 同色虚线，或允许中轨同色高亮、上下轨清晰虚线，保持视觉一致性）。
  - **MACD**：复用 `AppPalette.macdDIF / macdDEA / macdBarPositive / macdBarNegative`。
  - **KDJ**：K = Slot 0（金），D = Slot 1（青），J = Slot 4（紫）。
  - **RSI (6/12/24)**：Line 0 = Slot 0（金），Line 1 = Slot 1（青），Line 2 = Slot 4（紫）。
  - **WR (6/10)**：Line 0 = Slot 0（金），Line 1 = Slot 1（青）。
  - **ATR**：Line 0 = Slot 1（青）。
  - **OBV**：OBV = 白色/深灰（同 `macdDIF`），MAOBV = Slot 0（金）。
  - **VOL 均量线**：Line 0 = Slot 0（金），Line 1 = Slot 4（紫）。
- **WCAG 对比度与图例可读性约束**：
  - 全部白天/夜间指标**线色**相对于对应 `AppPalette.forScheme(scheme).background` 的 WCAG 相对亮度对比度均 **≥ 3.0:1**，在 host `swift test` 中自动遍历断言。
  - **图例文本可读性**：图内数值栏的指标名称/数值文本统一使用高对比文本色 `palette.text`（或带色点徽标 + `palette.text` 数值），确保 10pt 小字始终达到文本可读对比度而不受低饱和曲线色影响。

---

## 8. 双入口 UI 与状态同步设计

### 8.1 入口 1：首页「设置 → 看盘指标设置」二级页
1. [SettingsRoute.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift) 新增 `case chartIndicators`。
2. [SettingsPanel.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift)：
   - 在 `appearanceSection`（「外观与偏好」）新增 `NavigationLink(value: SettingsRoute.chartIndicators)`，展示行图标（`chart.xyaxis.line`）、标题「看盘指标设置」与摘要文案（如 `"纯裸K · 0副图"` 或 `"MA66 · BOLL · VOL + MACD"`）。
   - `destinationView(for: .chartIndicators)` 路由到 `SettingsChartIndicatorsView(settings: dependencies.settings)`。
3. 新建 `SettingsChartIndicatorsView.swift`：
   - 严格沿用 `HomeSurfaceTheme`（`canvasBackground`、`cardBackground`、`accentColor`、`hairline`）卡片风格，结构参照 `SettingsDrawingDefaultsView.swift`；
   - **Card 1 · 主图模式与叠加指标**：
     - 顶部「纯裸 K 模式」独立开关（开启时折叠或半透明置灰主图子项并标注「已隐藏全部主图叠加」）；
     - 分段切换「MA 均线（6） / EMA 均线（6） / BOLL 布林带」：
       - MA / EMA：每条展示色点徽标 + 启用 Toggle + 周期步进/输入（`1...500`）+ 快捷周期提示；
       - BOLL：启用 Toggle + 周期 `N`（`2...500`）+ 标准差倍数 `K`（`0.1...5.0`，步进 `0.1`）；
   - **Card 2 · 副图槽位（0 / 1 / 2）**：
     - 顶部实时展示当前高度配比胶囊（`0副图: 100%主图` / `1副图: 75%主图 + 25%副图` / `2副图: 60%主图 + 15%副图1 + 25%副图2`）；
     - 副图槽位 1、副图槽位 2 选择器（`无 / VOL / MACD / KDJ / RSI / WR / ATR / OBV`）；
     - 选中非 `.none` 指标时，下方就地展开该指标参数配置区（VOL 双均量线、MACD 12/26/9、KDJ 9/3/3、RSI 6/12/24、WR 6/10、ATR 14、OBV MA30）。
   - **Toolbar「恢复默认」**：弹出二次确认对话框「恢复默认看盘指标配置」，确认后重置为 `ChartIndicatorConfig.default` 并落盘。
   - **防抖持久化与错误态保护**：`settings.loadError != nil` 时进入只读预览态禁用编辑；编辑文本/数字做 250ms 防抖并在 `.onDisappear` flush；外部修改（例如训练页快捷改动后回到设置页）经 `.onChange(of: settings.settings.chartIndicatorConfig)` 自动同步草稿。

### 8.2 入口 2：训练看盘中顶栏快捷浮层（`TrainingIndicatorQuickSheet`）
1. **顶栏入口布局与三态宽度预算**（[TrainingView.swift](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/%E8%BD%A8%E9%81%93B/ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift)）：
   - `topBar` 第一行是三段分布：`返回`（左侧）— `Spacer` — `stockNameDisplay`（居中）— `Spacer` — 右侧工具区。目前指标数据行 `metricCell` 总定宽 ≤ 320pt（适配 375pt 窄屏），而第一行左侧「返回」约 32pt、右侧当前已有「画图」(`~24pt`) + `Spacer(28pt)` + 「结束」(`~32pt`)。
   - **三态挂载与紧凑间距规则**：
     - **Normal / Replay 非画线态（`showsTradeButtons && !isDrawingActive`）**：在「画图」按钮左侧放置轻量指标按钮（`Image(systemName: "chart.line.uptrend.xyaxis")` 或 `"指标"` 紧凑按钮，宽度 ≤ 28pt，与「画图」间距收紧为 `14pt`，与「结束」保留既有的 `28pt` 防误触间距，右侧总宽 ~124pt，375pt 屏上仍为居中标的名留足空间）；
     - **Review 态（`isReview`）**：在「结束」按钮左侧放置同一轻量指标按钮（间距 `20pt`，复盘看盘也可随时切换指标与副图数量，且完全不影响 `showsFloatingDrawingTool` 复盘浮动铅笔钮）；
     - **画线态（`showsTradeButtons && isDrawingActive`）**：保持既有「退出」按钮单独展示，隐藏指标按钮以保持顶栏简洁防误触。
   - 点击时同步清掉未确认 `tradeStrip = nil` 与 `drawingSettingsPresented = false`，置 `indicatorSheetPresented = true`。
2. **快捷浮层形态与零 Shield 冲突**：
   - 采用原生 `.sheet(isPresented: $indicatorSheetPresented)` + `.presentationDetents([.medium, .large])` 呈现 `TrainingIndicatorQuickSheet`（不作为 overlay 叠在 `ChartPanelsContainer` 上，从根源上零干扰画线 shield 几何）；
   - 内容精简高效：
     1. 一键「纯裸 K 模式」切换开关 + 当前布局徽标（`全主图` / `1副图` / `2副图`）；
     2. 主图快捷胶囊开关区：已配置 MA 线快捷点选开关（如 `MA5`, `MA10`, `MA20`, `MA60`, `MA66`, `MA120`）、常用 EMA 开关、`BOLL` 开关；
     3. 副图 1 / 副图 2 快捷菜单选择器（含「无」即可实时收起对应副图释放主图高度）；
     4. 底部展开入口「调整周期参数」+ 「恢复默认」按钮。
3. **全局同步与持久化链路（决策 `4A`）**：
   - **开局/续局/复盘/回放注入**：在 `TrainingSessionCoordinator` 的 `seedDrawingGlobalDefaults(on:)` 同级增加 `seedGlobalPreferences(on:)`（或独立 `seedChartIndicatorConfig(on:)`），覆盖全部 6 处开局/恢复入口（`makeAndActivateNormalEngine`、`resumePending`、`TrainingSessionCoordinator+Epochs`、`TrainingSessionCoordinator+Replay` 两处、`TrainingSessionCoordinator+Review`），将 `settings.settings.chartIndicatorConfig` 注入 `engine.chartIndicatorConfig`；
   - **看盘中修改即时生效并全局落盘**：
     - 浮层内的变更回调经纯辅助 `ChartIndicatorSync`（可测纯函数）立即更新 `engine.chartIndicatorConfig = normalized`（图表毫秒级重绘），同时异步调用 `lifecycle.coordinator.settings.update { $0.chartIndicatorConfig = normalized }` 持久化；
     - 并发防乱序：使用单调递增 `generation` 或串行 `SettingsStore.update` 队列；若 `SettingsStore` 因 `loadError != nil` 写入被阻，内存态仍允许临时看盘切换并在 UI 给出轻量 toast 提示「本地设置未恢复，本次修改仅当前会话有效」；
   - **守卫红线保护**：`TrainingView.swift` 的修改严格遵守 `TrainingViewShellSourceGuardTests` 全部断言（不在 `onChange(of: engine.drawingSession.drawingModeActive) { _, _ in ... }` 闭包内添加任何 `if` 语句；保留 `showsFloatingDrawingTool` / `showsActivePanelHighlight` 谓词字面）。

---

## 9. 测试与验证门禁策略

### 9.1 Host `swift test` 新增覆盖范围
1. **`IndicatorCalculatorTests`**：
   - **10 类指标精确数值基准测试**：对照手工/权威公式逐点验证 `MA`、`EMA`、`BOLL`、`VOL+MA`、`MACD`、`KDJ`、`RSI`、`WR`、`ATR`、`OBV+MA`；
   - **与真实导入 fixture 的预计算列容差对拍**：校验客户端 `MA66` 与 `BOLL(20, 2.0, ddof=0)` 与既有测试 fixture 中 `candle.ma66` / `candle.bollUpper/Mid/Lower` 误差在 `1e-4` 以内（MACD 按 §4.2-5 已记录口径差异，豁免与旧列逐点对拍）；
   - **暖机不足期（Warmup）**：验证不足周期前输出严格为 `nil`，首个有效索引恰好为约定边界（如 `MA(N)` 在 `N-1`，`RSI(N)` 在 `N`，`MACD(12,26,9)` DIF 在 `25`、DEA/Bar 在 `33`）；
   - **异常与退化输入防护**：零成交量、连续平盘（`high == low == open == close`）、`NaN` / `+inf` / `-inf` 注入不传播、不崩溃且全部输出有限值或 `nil`；
   - **`PartialAggregateCandle` 实时末根测试**：验证仅传 `lastCandleOverride` 与修改数组拷贝计算结果完全一致，且前序历史 K 线指标不被未来数据污染；
   - **性能基准验证**：3,000 根 K 线计算全套主/副图指标耗时控制在亚毫秒/数毫秒级。
2. **`ChartIndicatorConfigTests` & `SettingsDAOIndicatorConfigTests`**：
   - `normalized()` 幂等性与全部边界 clamp（含 `fast >= slow` 修正、`multiplier` NaN/越界修正、槽位长度补齐/截断）；
   - `decodeTolerant` 容错矩阵：空串 / 坏 JSON / 非对象 / 未知副图枚举 / 部分槽位类型错误 → 仅坏字段回落，其余合法设置保留；
   - `SettingsDAOImpl`（真实 SQLite 临时库）与 `InMemorySettingsDAO` 往返读写、默认值不留冗余 key、`repairAllToDefaults` 清理与 `resetCapital` 保留测试。
3. **`DynamicChartGeometryTests`（扩展 `GeometryTests` / `RenderStateBuilderTests`）**：
   - `ChartPanelFrames.split(in:subChartCount:)` 在 `0 / 1 / 2` 副图与各种边界尺寸下的高度占比、`mainChart.minY == rect.minY`、`macdChart.maxY == rect.maxY`；
   - `CrosshairLayout.resolve` 在 0/1/2 副图下竖线长度与时签底部贴齐 `rect.maxY`；
   - `PriceRange.calculate(from:overlayValues:)` 在裸 K、MA、BOLL、平盘下的上下界包络；
   - `RenderStateBuilder.make` 在 `0/1/2` 副图、`nakedMode` 切换、`PartialAggregateCandle` 聚合与 `TrainingEngine` 缓存命中下的一致性验证——含 **非 partial 路径下裸 K 模式的 `PriceRange` 绝不被预计算 `candle.ma66/boll*` 撑开** 与 **槽位 1=`.none`、槽位 2=`.macd` 时 `subCharts[0].frame == frames.volumeChart`（占底 25% 紧凑排布）** 的回归断言；
   - `DrawingLoupeLayout` 在 0/1/2 副图高度变化及 `mainOverlayData` 透传下的映射准确性。
4. **`IndicatorColorPaletteTests` & `IndicatorLegendLayoutTests`**：
   - 校验 light/dark 两套色板全部颜色相对对应背景 WCAG 对比度 `>= 3.0`；
   - 校验主/副图图例文本在常态（最新根）、十字星激活态（吸附根）、暖机不足（`--`）与纯裸 K 下的输出。
5. **Source Guard Tests**：
   - `SettingsChartIndicatorsSourceGuardTests`（验证 `SettingsRoute.chartIndicators` 与 `SettingsPanel` 路由挂载）。

### 9.2 完整命令验证门禁（实施完成后全部在最终 commit 前跑通）
1. `cd ios/Contracts && swift test`
2. `bash .github/scripts/catalyst-gate.sh`
3. `bash .github/scripts/catalyst-gate.test.sh`
4. Mac Catalyst `xcodebuild test`（通过 `catalyst-gate.sh` 或等效命令）与 iOS App build（`xcodebuild build`）
5. `./scripts/quality-check.sh --swift`

---

## 10. Spec Review Record

```text
Review: 2026-12-06-chart-indicators-config-design.md (Spec Gate)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[glob, grep, read], stopReason=stop (effort not independently observable in JSONL event fields)
Reason: W3 Spec Gate — cross-module chart geometry, pure indicator math, persistence tolerance, and Track A/C isolation
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED`)**：发现 3 个 Major（遗留渲染派发未退役、MACD 暖机种子口径与 1A 兼容性冲突未显式决策、非 partial 路径旧 `PriceRange` 包络逃逸）与 7 个 Minor。
- **Round 2 (`PASS`)**：3 个 Major 与 7 个 Minor 全部闭环验证通过；附带 1 处非阻塞 Minor（`DrawingGlobalDefaults.swift` 路径勘误至 `Models/`），已于本节记录前顺手更正。

