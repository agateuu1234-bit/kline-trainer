# 轨道 B · B2.5 技术指标体系升级设计 Spec

- **日期**：2026-12-06
- **分支**：`feat/chart-indicators-v2`（基于最新 `origin/main` `7c5f4d16`，已合入 PR #263 A1.5、PR #264 B2、PR #265 C1.5）
- **轨道**：轨道 B · B2.5
- **Workflow 分类**：**W3**（需求已确认 `1A + 2A + 3A` → Spec + 独立 L2 评审 → Plan + 独立 L2 评审 → TDD 实施 → 全量验证 + 独立 L2 Pre-PR 评审）

---

## 1. 背景、目标、硬边界与 B2 收口清单

### 1.1 背景与目标
B2（PR #264）已在客户端落地了 10 个经典指标（主图 `MA`/`EMA`/`BOLL`，副图 `VOL`/`MACD`/`KDJ`/`RSI`/`WR`/`ATR`/`OBV`）、0/1/2 动态副图与设置持久化。但在实盘看盘场景中仍有 5 项核心痛点与需求需要升级：
1. **指标库扩充至主流全量（35 个 OHLCV 经典指标）+ 声明式注册表**：引入 `IndicatorRegistry` 统一元数据（分组、展示名、参数定义、默认参数/边界、默认线样式、通俗说明文），在现有 10 个基础上新增 **10 个主图指标**与 **15 个副图指标**，共 35 个指标；同时顺手收口 B2 Round-2 评审记录的 5 个非阻塞打磨项。
2. **文华财经 / 同花顺式「指标参数管理专页」**：替代当前全部平铺展开卡片，改为左侧分类指标列表（含已启用状态点；宽屏/横屏/Catalyst 为 `176pt` 标准左栏，iPhone 窄竖屏为 `84pt` 缩写左栏）+ 右侧参数详情与逐线样式、单指标「恢复默认」、底部「指标说明 / 公式含义」；训练顶栏 `TrainingIndicatorQuickSheet` 保持轻量，副图槽位从隐藏下拉菜单升级为横向分类 Chips，并提供「管理全部指标与参数 →」入口。
3. **周期/数值参数直输**：点击周期或浮点参数数值可直接呼出数字/小数键盘编辑（自动全选、范围钳制回落与回车/失焦提交），旁保留 `+/-` 步进微调。
4. **逐线样式定制（颜色 + 线宽/线号 + 线型）与向后兼容持久化**：所有连续曲线开放「16 色自适应高对比度精选色 + 4 档线宽（1.0/1.5/2.0/2.5pt）+ 3 种线型（实线/虚线/点线）」；`SAR` 离散转向点开放「多/空配色 + 4 档点径」；`VOL`/`MACD` 柱体保留红涨绿跌主题语义色。老版本 B2 JSON 无样式或新增字段时无损迁移默认值。
5. **消除主副图纵坐标与顶部指标图例重叠 + 主图多行折行图例**：通过「顶部图例安全带（`legendBand`）+ 有效绘图区（`plotFrame`）」几何拆分，彻底隔离左缘价轴刻度/最高 K 线与顶部图例；主图图例流式自动折行，收起态默认最多 2 行（超出显示 `+N` 徽标），点击主图图例区一键展开/收起全部行（展开态使用半透明底板浮层向下覆盖 `plotFrame` 顶部，不二次压缩 K 线）；同步对齐 `AxisGridLayout`、`CrosshairLayout`、`KLineView+Crosshair`、`DrawingLoupeView` 与 `ChartContainerView`。

### 1.2 硬边界与明确非目标（Out of Scope）
- **零后端 / 零迁移**：100% 纯客户端基于内存中当前周期 `KLineCandle`（OHLCV + `amount?`）实时计算，天然兼容 `v3-iOS` 9 周期（`m1/m3/m5/m15/m30/m60/daily/weekly/monthly`）与 `PartialAggregateCandle` 动态半根聚合蜡烛；**零后端改动、零 SQLite Schema 迁移、不改 `CONTRACT_VERSION`**。
- **不做自定义脚本引擎**：不做 PineScript / 麦语言脚本解析。
- **不做缺少底层数据的指标**：不做筹码分布、Level-2 主力资金流、期货持仓量 `OPI`、盘口委比、大盘相对强弱。
- **首期暂不纳入 `Ichimoku`（一目均衡表）**：`Ichimoku` 标准渲染依赖右侧未来 26 根坐标外延与双先行带交叉红绿多边形云带填充，留待后续独立 PR 实施。

### 1.3 B2 PR #264 Round-2 遗留 5 项收口清单
| # | 遗留项 | 目标文件 | 具体改动 |
|---|---|---|---|
| 1 | `KDJ` 补 `50` 中线参考线 | `SubChartAxisLayout.swift:16-17` | `case .kdj: levels = [(20, "20"), (50, "50"), (80, "80")]` |
| 2 | `RSV` 与 `WR` 对异常脏蜡烛加 `[0, 100]` 钳位 | `IndicatorCalculator+SubCharts.swift`（`WR`: L120、`RSV`: L219） | `min(max(raw, 0.0), 100.0)` |
| 3 | 清理失效文件名注释 | `Render/SubChartLayout.swift:5` | 修正 `KLineView+Volume.swift / KLineView+MACD.swift` 过时引用为 `KLineView+SubCharts.swift`（说明历史 C4 几何保留职责） |
| 4 | 修复测试标题与 `KDJ` 参考线断言 | `Tests/.../IndicatorLegendLayoutTests.swift:66, 70` | 标题 `"WR(-20/-80)"` → `"WR(20/80)"`；同步更新 L70 `kdjLines.map(\.label)` 期望为 `["20", "50", "80"]` |
| 5 | `RSI`/`WR` 值域按 5% 留白 | `IndicatorRenderData.swift:332-335` | `NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)` |

---

## 2. 架构与方案比选（Approaches）

| 方案 | 描述 | 优点 | 缺点 / 结论 |
|---|---|---|---|
| **方案 A（采纳）**：声明式注册表 + 强类型 Config + 逐线样式值模型 + 安全带 PlotFrame 几何拆分 | 用 `IndicatorRegistry` 描述全部 35 个指标元数据与说明；`ChartIndicatorConfig` 保持强类型 `Codable & Sendable & Hashable`，所有现有/新增样式字段带显式默认值；`RenderStateBuilder` 先算图例行数再拆出 `plotFrame`，让 `ChartViewport.mainChartFrame` 直接指向安全带下方的 `plotFrame` | 编译期类型安全与 Swift 6 严格并发零隐患；B2 老 JSON 无损向前兼容；几何一次拆清即可自动让 K 线、主图叠加、价轴、十字星、画线与放大镜同步避让图例；纯值计算与几何全在 macOS `swift test` 验证 | 需为 25 个新指标编写清晰分组的结构体与拆分文件（按 `< 500` 行拆模块即可控制复杂度） |
| **方案 B（否决）**：动态 `[String: Any]` 参数字典 + 通用公式槽 | UI 与配置全部以字符串键字典存取 | 极易拼写错误；`Hashable`/`Codable`/`Sendable` 难以保证类型与范围安全；向后兼容清洗复杂 | 否决 |
| **方案 C（否决）**：继续靠增大 `PriceRange.topPaddingRatio` 规避图例重叠 | 不拆分安全带，仅加大顶部留白比例 | K 线虽下移，但 `AxisGridLayout.priceTicks` 的顶部整数价轴刻度标签仍可能恰好落在 `topPadding` 与图例区重合，无法从几何上根治物理重叠 | 否决 |

---

## 3. 声明式指标注册表（`IndicatorRegistry`）

新增 `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorRegistry.swift`（纯值、零 UIKit 依赖、`Sendable`）：

```swift
public enum IndicatorPlacement: String, Equatable, Hashable, Codable, Sendable {
    case mainChart
    case subChart
}

public enum IndicatorCategory: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    // 主图分组
    case movingAverage = "均线类"
    case channelAndTrend = "通道与趋势"
    case volumePrice = "量价均线"
    // 副图分组
    case volumeEnergy = "成交量与量能"
    case trendMomentum = "趋势与均线差"
    case oscillator = "超买超卖"
    case sentiment = "情绪与人气"
}

public enum IndicatorID: Equatable, Hashable, Sendable, Identifiable {
    case main(MainIndicatorType)
    case subChart(SubChartIndicatorType) // 不含 .none
    public var id: String { ... }
}

public struct IndicatorParameterSpec: Equatable, Sendable {
    public let key: String
    public let label: String
    public let minValue: Double
    public let maxValue: Double
    public let step: Double
    public let isInteger: Bool
}

public enum IndicatorParameterLayout: Equatable, Sendable {
    case scalar([IndicatorParameterSpec])
    case slotGroup(slotCount: Int, defaultPeriods: [Int], periodMin: Int, periodMax: Int)
}

public struct IndicatorDescriptor: Equatable, Sendable, Identifiable {
    public let id: IndicatorID
    public let placement: IndicatorPlacement
    public let category: IndicatorCategory
    public let displayName: String       // 如 "BOLL 布林带"、"SuperTrend 超级趋势"
    public let shortTitle: String        // 窄左栏(84pt)与副图Chip用短名，如 "BOLL"、"ST"、"StochRSI"
    public let summary: String           // 管理专页底部「指标说明 / 公式含义」通俗文案
    public let parameterLayout: IndicatorParameterLayout
    public let supportsCustomLineStyle: Bool
}
```

### 3.1 `MainIndicatorType` 定义与配置字段映射
仓库当前不存在 `MainIndicatorType`（B2 仅将主图定义为 `MainChartIndicatorConfig` 结构体字段），本期新增该枚举作为注册表、左侧列表、快捷切换与单指标重置的统一身份键：

```swift
public enum MainIndicatorType: String, Equatable, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    case ma, ema, wma, tema, hma
    case boll, bbi, sar, superTrend, kc, dc, env, vwap
    public var id: String { rawValue }
}
```

- **存储映射与开关语义**：
  - **多槽位均线组（`.ma` / `.ema` / `.wma` / `.tema` / `.hma`）**：分别映射 `main.maLines`、`main.emaLines`、`main.wmaLines`、`main.temaLines`、`main.hmaLines`。其「组启用态」定义为 `lines.contains(where: \.isEnabled)`。管理专页/快捷 Chips 总开关关闭时将该组全部槽位 `isEnabled = false`（保留周期与样式）；当全部槽位均关而用户点击总开关开启时，默认点亮该组默认主用槽位（`.ma` 点亮原默认 `slot 4 (MA66)`，其余均线组点亮第 0 槽位），并在右侧参数列表允许单独勾选任意槽位。
  - **单实体指标（`.boll` / `.bbi` / `.sar` / `.superTrend` / `.kc` / `.dc` / `.env` / `.vwap`）**：直接映射 `main.<field>.isEnabled`。
  - **`nakedMode` 门控不变**：所有主图指标在 `MainChartIndicatorConfig` 上均对应 `effective*` 计算属性（例如 `effectiveWMALines`、`effectiveSAR` 等），当 `nakedMode == true` 时一律返回空数组或 `nil`，但保留各指标的 `isEnabled`、参数与逐线样式。

- **唯一数据源**：左栏列表分组排序、管理专页标题与说明卡、`TrainingIndicatorQuickSheet` 副图横向分类 Chips 均直接读取 `IndicatorRegistry.mainDescriptors` / `IndicatorRegistry.subChartDescriptors`（按固定展示顺序排列），杜绝 UI 与模型之间手写两份枚举列表。
- **全量 35 个指标清单**：
  - **主图 13 个**（`MainIndicatorType`）：
    - 均线类（5）：`MA`、`EMA`、`WMA`、`TEMA`、`HMA`
    - 通道与趋势（7）：`BOLL`、`BBI`、`SAR`、`SuperTrend`、`KC`、`DC`、`ENV`
    - 量价均线（1）：`VWAP`
  - **副图 22 个**（`SubChartIndicatorType`，另有 `.none` 表示关闭槽位）：
    - 成交量与量能（6）：`VOL`、`OBV`、`VR`、`MFI`、`CMF`、`EMV`
    - 趋势与均线差（6）：`MACD`、`ATR`、`DMI`、`DMA`、`TRIX`、`MTM`
    - 超买超卖（7）：`KDJ`、`RSI`、`WR`、`CCI`、`BIAS`、`ROC`、`StochRSI`（共 6+6+7+3 = 22 个）
    - 情绪与人气（3）：`PSY`、`ARBR`、`CR`

---

## 4. 逐线样式模型、16 色调色板与向后兼容 `ChartIndicatorConfig`

### 4.1 线宽、线型与点径定义（集中常量，严守 `DrawingStylePanelSourceGuardTests`）
> **Repo 源码守卫约束**：`DrawingStylePanelSourceGuardTests.thickness_domain_has_exactly_one_literal_source` 扫描 `Sources/` 中去空格、去注释后的子串 `1...5`（**注意是子串匹配**，不仅 `1...5`，任何形如 `1...50`、`1...500` 的字面量都会命中，必须恰好仅在 `DrawingDefaultStyle.thicknessRange` 出现 `1` 次）。因此本模块所有范围常量**严禁**出现 `1...5` 前缀字面量，统一使用命名 `min`/`max` 常量或复用 `ChartIndicatorConfig.periodRange` / `min...max`。

```swift
public enum IndicatorLineWidth: Int, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case thin = 1       // 1 号细：1.0pt
    case standard = 2   // 2 号标准：1.5pt（默认）
    case medium = 3     // 3 号较粗：2.0pt
    case bold = 4       // 4 号粗：2.5pt

    public static let minRaw = 1
    public static let maxRaw = 4
    public var lineWidthPt: CGFloat { ... } // 1.0, 1.5, 2.0, 2.5
    public var displayTitle: String { ... } // "1号细", "2号标准", "3号较粗", "4号粗"
}

public enum IndicatorPointSizeTier: Int, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case small = 1      // 1.5pt 半径
    case standard = 2   // 2.0pt 半径（默认）
    case medium = 3     // 2.5pt 半径
    case large = 4      // 3.0pt 半径

    public var radiusPt: CGFloat { ... } // 1.5, 2.0, 2.5, 3.0
    public var displayTitle: String { ... } // "1号细点", "2号标准点", "3号较粗点", "4号大点"
}

public enum IndicatorLineDashStyle: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case solid   // 实线
    case dashed  // 虚线（4pt on / 4pt off，按 displayScale 对齐像素）
    case dotted  // 点线（1.5pt on / 3pt off）

    public func dashPattern(displayScale: CGFloat) -> [CGFloat]?
    public var displayTitle: String { ... } // "实线", "虚线", "点线"
}

public struct IndicatorLineStyle: Equatable, Hashable, Codable, Sendable {
    public var colorIndex: Int           // 0..<16（越界归一化取模）
    public var lineWidth: IndicatorLineWidth
    public var dashStyle: IndicatorLineDashStyle

    public static func `default`(colorIndex: Int,
                                 lineWidth: IndicatorLineWidth = .standard,
                                 dashStyle: IndicatorLineDashStyle = .solid) -> IndicatorLineStyle
    public func normalized() -> IndicatorLineStyle
}

public struct IndicatorPointStyle: Equatable, Hashable, Codable, Sendable {
    public var bullishColorIndex: Int       // 默认 7（珊瑚红）
    public var bearishColorIndex: Int       // 默认 5（翡翠绿）
    public var sizeTier: IndicatorPointSizeTier // 默认 .standard (2.0pt 半径)
    public func normalized() -> IndicatorPointStyle
}
```

### 4.2 16 色自适应高可读调色板（`IndicatorColorPalette`）与统一取色规则
- 扩展 `IndicatorColorPalette.paletteCount = 16`。
- **向后兼容 B2**：索引 `0...5` 在深色与浅色两套色表中的 RGB **逐位保持 B2 原值不变**，确保存量 B2 用户配置的 `MA66(colorIndex: 4)`、`MA5(0)` 等色彩完全不偏移。
- 索引 `6...15` 精选高区分度色彩（纯白/墨黑中性色、朱红、青碧、青柠、靛蓝、品红、柔金、冰蓝、淡紫、银灰），并已在校验下逐一确认相对 `AppPalette.dark.background (0.10,0.10,0.12)` 与 `AppPalette.light.background (0.98,0.98,0.99)` 的 **WCAG 2.1 对比度均 `>= 3.0`**（Dark 最小 `6.09`，Light 最小 `4.48`）。
- 归一化变更：`ChartIndicatorConfig.normalizeColorIndex(_ raw: Int) -> Int` 统一对 `IndicatorColorPalette.paletteCount` (`16`) 取模，替代原 B2 的 `% 6`。
- **单一取色真相规则（消除双重来源）**：所有可定制曲线的渲染与图例**统一以 `IndicatorLineStyle`（即 `.slot(style.colorIndex)`）作为唯一权威色彩来源**，确保样式胶囊选择器显示的色点与图表实际绘制色 100% 一致：
  - `MACD` 默认 `difStyle(colorIndex: 6, .standard, .solid)`（对应深色纯白/浅色墨黑）与 `deaStyle(colorIndex: 0, .standard, .solid)`（对应琥珀金/黄）；
  - `BOLL` 默认 `upperStyle(colorIndex: 4, .standard, .dashed)`、`midStyle(colorIndex: 1, .standard, .solid)`、`lowerStyle(colorIndex: 2, .standard, .dashed)`（统一走 16 色槽位体系；接受与 B2 专用 `bollUpper/Mid/Lower` 常量不超过 `0.08` 的单通道微差，同时在 `IndicatorColorPalette` 中保留现有静态辅助方法以免破坏存量 `IndicatorColorPaletteTests`）；
  - `KDJ` 默认 `0/1/2`、`ATR` 默认 `1`、`OBV` 默认 `0`、`OBV-MA` 默认 `2`，与 B2 原槽位完全一致；柱体（`VOL` 量柱、`MACD` 红绿柱）固定使用 `.candleUp`/`.candleDown` 与 `.macdBarPositive`/`.macdBarNegative`。

### 4.3 `ChartIndicatorConfig` 结构扩展与向后兼容编解码
为了满足 `< 500` 行/文件门禁，配置模型拆分为：
- `ChartIndicatorConfig.swift`：根配置 `ChartIndicatorConfig`、`MainChartIndicatorConfig`、`SubChartIndicatorParams`、`MovingAverageLineConfig`（新增 `lineWidth` 与 `dashStyle` 字段，默认 `.standard` 与 `.solid`，保留 4 参便利 `init` 兼容已有测试构造）、`MainIndicatorType`、`SubChartIndicatorType` 及单指标重置方法。
- `ChartIndicatorConfig+MainParams.swift`：10 个新主图参数结构体 + `BOLLConfig`（新增 `upperStyle`/`midStyle`/`lowerStyle`，保留 3 参便利 `init` 兼容旧测试字面量 `BOLLConfig(isEnabled: true, period: 20, multiplier: 2.0)`）。
- `ChartIndicatorConfig+SubParams.swift`：现有 7 个副图参数结构体（补充线样式字段，保留旧 `init` 默认值以兼容既有单测字面量如 `MACDParams(fast: 12, slow: 26, signal: 9)`）+ 15 个新增副图参数结构体。
- `ChartIndicatorConfig+Coding.swift` / `ChartIndicatorConfig+CodingHelpers.swift`：容错编码与向后兼容解码。

**各结构体关键参数与默认值设计**：
1. **主图新增**：
   - `wmaLines: [MovingAverageLineConfig]`（4 槽位：`5, 10, 20, 60`，均默认 `isEnabled: false`）
   - `temaLines: [MovingAverageLineConfig]`（3 槽位：`12, 26, 50`，均默认 `isEnabled: false`）
   - `hmaLines: [MovingAverageLineConfig]`（3 槽位：`9, 21, 55`，均默认 `isEnabled: false`）
   - `bbi: BBIConfig`（`isEnabled: false`, `p1: 3, p2: 6, p3: 12, p4: 24`, `lineStyle`）
   - `sar: SARConfig`（`isEnabled: false`, `afStep: 0.02` 范围 `0.005...0.1`, `afMax: 0.20` 范围 `0.05...0.5`, `pointStyle`）
   - `superTrend: SuperTrendConfig`（`isEnabled: false`, `atrPeriod: 10` 范围 `2...200`, `multiplier: 3.0` 范围 `0.5...10.0`, `upStyle`, `downStyle`）
   - `kc: KCConfig`（`isEnabled: false`, `emaPeriod: 20`, `atrPeriod: 10`, `multiplier: 2.0` 范围 `0.5...6.0`, `upperStyle`, `midStyle`, `lowerStyle`）
   - `dc: DCConfig`（`isEnabled: false`, `period: 20` 范围 `2...500`, `upperStyle`, `midStyle`, `lowerStyle`）
   - `env: ENVConfig`（`isEnabled: false`, `period: 20` 范围 `2...500`, `shiftPercent: 6.0` 范围 `0.5...30.0`, `useEMA: false`, `upperStyle`, `midStyle`, `lowerStyle`）
   - `vwap: VWAPConfig`（`isEnabled: false`, `mode: .sessionDaily | .rolling` 默认 `.sessionDaily`, `rollingPeriod: 20` 范围 `2...500`, `lineStyle`）
2. **副图既有 7 项样式扩展**（均保旧 `init` 签名向后兼容）：
   - `VOLParams`: `maLines` 自动继承 `MovingAverageLineConfig` 的颜色+线宽+线型；柱体固定红涨绿跌。
   - `MACDParams`: 增加 `difStyle`（默认色 6 亮白/墨黑）、`deaStyle`（默认色 0 亮金）；柱体固定红涨绿跌。
   - `KDJParams`: 增加 `kStyle`(0)、`dStyle`(1)、`jStyle`(2)。
   - `RSIParams` / `WRParams`: 复用 `MovingAverageLineConfig`（颜色+线宽+线型）。
   - `ATRParams`: 增加 `lineStyle`(1)。
   - `OBVParams`: 增加 `obvStyle`(0)、`maStyle`(2)。
3. **副图新增 15 项参数结构体**：
   - `CCIParams` (`period: 14`, `lineStyle`)
   - `DMIParams` (`diPeriod: 14`, `adxPeriod: 6`, `pdiStyle`, `mdiStyle`, `adxStyle`, `adxrStyle`)
   - `BIASParams` (`lines: [MovingAverageLineConfig]` 3 槽位：`6, 12, 24`, 全启用)
   - `DMAParams` (`shortPeriod: 10`, `longPeriod: 50`, `signalPeriod: 10`, `difStyle`, `amaStyle`, 规范化 `longPeriod >= shortPeriod + 1`)
   - `TRIXParams` (`period: 12`, `signalPeriod: 9`, `trixStyle`, `trmaStyle`)
   - `MTMParams` (`period: 12`, `maPeriod: 6`, `mtmStyle`, `maStyle`)
   - `ROCParams` (`period: 12`, `maPeriod: 6`, `rocStyle`, `maStyle`)
   - `StochRSIParams` (`rsiPeriod: 14`, `stochPeriod: 14`, `kSmooth: 3`, `dSmooth: 3`, `kStyle`, `dStyle`)
   - `VRParams` (`period: 26`, `maPeriod: 6`, `vrStyle`, `maStyle`)
   - `MFIParams` (`period: 14`, `lineStyle`)
   - `CMFParams` (`period: 20`, `lineStyle`)
   - `PSYParams` (`period: 12`, `maPeriod: 6`, `psyStyle`, `maStyle`)
   - `ARBRParams` (`period: 26`, `arStyle`, `brStyle`)
   - `CRParams` (`period: 26`, `ma1Period: 10`, `ma2Period: 20`, `ma3Period: 40`, `crStyle`, `ma1Style`, `ma2Style`, `ma3Style`)
   - `EMVParams` (`period: 14`, `maPeriod: 9`, `emvStyle`, `maStyle`)

**单指标重置 API**：
- `mutating func resetMainIndicator(_ type: MainIndicatorType)`：仅将对应主图字段重置为其默认值（不影响 `nakedMode` 及其他主副图指标）。
- `mutating func resetSubChartIndicator(_ type: SubChartIndicatorType)`：仅将 `subChartParams` 中对应指标重置为默认值（不改动当前副图槽位绑定与其余指标）。

**向后兼容编解码（`decodeTolerant`）**：
- 读取 B2 存量 JSON（缺失 `lineWidth`、`dashStyle`、`upperStyle` 等样式键，缺失 `wmaLines`/`cci` 等新增指标键）时，所有既有参数（周期、开关、`colorIndex`、副图槽位）100% 无损保留，新增字段按对应默认值补全。
- 若老 JSON 含非法类型（如布尔混入整型、字符串混入浮点、`NaN`/`Inf`、未知枚举），仅该字段回落默认值，不破坏相邻有效字段；完整 `encodeJSONString()` → `decodeTolerant(from:)` 往返严格幂等。
- `SettingsDAOImpl.saveSettings` 与 `AppSettings.default` 保持现有 `== .default` 删键优化逻辑，零 DB Schema 改动。

---

## 5. 全量 35 个指标数学公式与边界规范

所有计算均在纯 Swift 层基于因果前缀 `ArraySlice<KLineCandle>`（支持可选 `lastCandleOverride: KLineCandle?` 半根实时合成蜡烛）实现，严禁前窥未来索引；暖机期不足或遇到 `NaN`/`Inf`/除零/脏数据时输出 `nil`（折线断段）。

### 5.1 已有 10 个指标（含 B2 收口修正）
- `MA` / `EMA` / `BOLL` / `VOL` / `MACD` / `ATR` / `OBV` 保持 B2 公式。
- **`KDJ`**：`RSV = clamp((C - L_N) / (H_N - L_N) * 100, 0, 100)`（当 `H_N - L_N <= 1e-12` 时 `50.0`），随后 `K/D/J` 沿用 B2 平滑；`SubChartAxisLayout` 增加 `50` 参考线与刻度，形成 `20 / 50 / 80`。
- **`WR`**：`WR = clamp((H_N - C) / (H_N - L_N) * 100, 0, 100)`（当 `H_N - L_N <= 1e-12` 时 `50.0`），`NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)`。
- **`RSI`**：Wilder RSI + `NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)`。

### 5.2 主图新增 10 个指标
> 注：`IndicatorCalculator` 拆分至 `IndicatorCalculator+MainOverlays.swift` 与 `IndicatorCalculator+SubChartsExtra.swift` 等扩展文件中，避免单文件超 500 行。

1. **`WMA(N)`**：加权移动平均，`w_k = N - k`（最近权重最大 `N`，最远 `1`，分母 `N*(N+1)/2`），前置 `0..<(N-1)` 返回 `nil`。
2. **`TEMA(N)`**：`EMA1 = EMA(C, N)`，`EMA2 = EMA(EMA1, N)`，`EMA3 = EMA(EMA2, N)`，`TEMA = 3*EMA1 - 3*EMA2 + EMA3`。仅三层均为有限值时输出。
3. **`HMA(N)`**：`half = max(1, N / 2)`，`sqrtN = max(1, Int(Double(N).squareRoot().rounded()))`；`raw = 2 * WMA(C, half) - WMA(C, N)`；`HMA = WMA(raw, sqrtN)`（对 `N=1` 直接退化返回有效收盘价序列）。
4. **`BBI(p1, p2, p3, p4)`**：`BBI = (SMA(C, p1) + SMA(C, p2) + SMA(C, p3) + SMA(C, p4)) / 4`，4 条均线均非 `nil` 时输出。
5. **`SAR(afStep, afMax)`**：标准 Wilder 抛物线转向：
   - 至少需 2 根有效 OHLC 蜡烛起步：`index 0` 返回 `nil`；`index 1` 按 `close[1] >= close[0]`（含平盘 `==`）判初始多头，否则空头。多头初始 `SAR = low[0]`、`EP = high[1]`；空头初始 `SAR = high[0]`、`EP = low[1]`，`AF = afStep`。
   - 多头递推：`SAR_i = prevSAR + prevAF * (prevEP - prevSAR)`，并在 `i == 1` 时钳制 `SAR_i = min(SAR_i, low[0])`、在 `i >= 2` 时钳制 `SAR_i = min(SAR_i, low[i-1], low[i-2])`。若 `low[i] <= SAR_i` 则反转为 `isBull = false`，反转点 `SAR_i = (i >= 2) ? max(prevEP, high[i], high[i-1]) : max(prevEP, high[i])`，更新 `EP = low[i]`、`AF = afStep`；否则维持多头，若 `high[i] > prevEP` 则更新 `EP = high[i]` 且 `AF = min(afMax, prevAF + afStep)`。空头递推与反转完全对称。
   - 输出结构 `SARIndicatorSeries`：包含每根的 `(value: Double?, isBullish: Bool)`，渲染为离散圆点（非折线）。
6. **`SuperTrend(atrPeriod, multiplier)`**：
   - 使用 Wilder `ATR(atrPeriod)`，`hl2 = (H + L) / 2`。
   - `basicUpper = hl2 + multiplier * ATR`，`basicLower = hl2 - multiplier * ATR`。
   - 粘滞轨约束：若 `basicUpper < prevFinalUpper || prevClose > prevFinalUpper` 取 `basicUpper`，否则维持 `prevFinalUpper`；`finalLower` 对称。
   - 方向切换：当处于空头且 `close > finalUpper` 转多；当处于多头且 `close < finalLower` 转空；输出 `values: [Double?]`（多头取 `finalLower`，空头取 `finalUpper`）与 `isBullish: [Bool]`，按方向分段着 `upStyle` / `downStyle` 绘制。
7. **`KC(emaPeriod, atrPeriod, multiplier)`**：中轨 `EMA(close, emaPeriod)`，上轨 `mid + multiplier * ATR(atrPeriod)`，下轨 `mid - multiplier * ATR(atrPeriod)`。
8. **`DC(period)`**：上轨 `max(high[i-period+1...i])`，下轨 `min(low[i-period+1...i])`，中轨 `(upper + lower) / 2`（含当前根，标准价格包络通道）。
9. **`ENV(period, shiftPercent, useEMA)`**：中轨 `EMA` 或 `SMA`，`ratio = shiftPercent / 100.0`，上轨 `mid * (1 + ratio)`，下轨 `mid * (1 - ratio)`。
10. **`VWAP(mode, rollingPeriod)`**：
    - `KLineCandle` 自带 `period` 与 `datetime` 字段，可直接调用既有 `TrainingSetPeriodSemantics.isCloseLabelled(period)` 判断周期类型，无需改动计算器外部参数签名。
    - 典型价 `tp = (H + L + C) / 3`，单根权重取有效非负 `volume`（脏值 `< 0` 或非有限 OHLC 跳过而不污染累积器）。
    - `.sessionDaily`：若当前周期为分钟级日内周期（`TrainingSetPeriodSemantics.isCloseLabelled(period)` 为 `true`，即 `m1/m3/m5/m15/m30/m60`），按 `Asia/Shanghai` 自然日（`shanghaiCalendar.startOfDay`）重置累积 `sum(tp * vol)` 与 `sum(vol)`；日/周/月周期退化为滚动 `rollingPeriod` 窗口，避免数年日线无限拉平。
    - `.rolling`：滑动 `rollingPeriod` 根计算 `sum(tp * vol) / sum(vol)`；分母 `<= 1e-12` 时输出 `nil`（不产生除零）。

### 5.3 副图新增 15 个指标
1. **`CCI(N)`**：`tp = (H+L+C)/3`，`ma = SMA(tp, N)`，`md = mean(|tp_j - ma_i|)`，当 `md <= 1e-12` 返回 `0.0`（否则 `(tp - ma) / (0.015 * md)`）；参考线 `-100 / 100`。
2. **`DMI(diPeriod, adxPeriod)`**：Wilder `+DM/-DM/TR` 平滑（`N = diPeriod` 均值起步后 Wilder 递归）：`PDI = +DI = 100 * smPlusDM / smTR`，`MDI = -DI = 100 * smMinusDM / smTR`（`smTR <= 1e-12` 则 `0`）；`DX = 100 * |PDI - MDI| / (PDI + MDI)`（分母 `<= 1e-12` 则 `0`）；`ADX` 固定采用 **Wilder SMMA**：前 `adxPeriod` 个有效 `DX` 取算术均值 `SMA` 起步，后续按 `(prevADX * Double(adxPeriod - 1) + DX) / Double(adxPeriod)` 递推；`ADXR = (ADX[i] + ADX[i - adxPeriod]) / 2`；参考线 `20`。
3. **`BIAS(p1, p2, p3)`**：`BIAS_N = (C - SMA(C, N)) / SMA(C, N) * 100`（`SMA <= 1e-12` 输出 `nil`）；参考线 `0`。
4. **`DMA(short, long, signal)`**：`DIF = SMA(C, short) - SMA(C, long)`，`AMA = SMA(DIF, signal)`；参考线 `0`。
5. **`TRIX(N, M)`**：`TR = EMA(EMA(EMA(C, N), N), N)`，`TRIX = (TR[i] - TR[i-1]) / TR[i-1] * 100`（`|TR[i-1]| <= 1e-12` 输出 `nil`），`TRMA = SMA(TRIX, M)`；参考线 `0`。
6. **`MTM(N, M)`**：`MTM = C[i] - C[i - N]`，`MAMTM = SMA(MTM, M)`；参考线 `0`。
7. **`ROC(N, M)`**：`ROC = (C[i] - C[i - N]) / C[i - N] * 100`（`|C[i-N]| <= 1e-12` 输出 `nil`），`MAROC = SMA(ROC, M)`；参考线 `0`。
8. **`StochRSI(rsiPeriod, stochPeriod, kSmooth, dSmooth)`**：先算 Wilder `RSI(rsiPeriod)`，再在最近 `stochPeriod` 个有效 RSI 上算 `rawK = clamp((rsi - minRSI)/(maxRSI - minRSI) * 100, 0, 100)`（区间跨度 `<= 1e-12` 取 `50.0`），`K = SMA(rawK, kSmooth)`，`D = SMA(K, dSmooth)`；参考线 `20 / 80`，值域 `[0, 100]` 按 5% 留白。
9. **`VR(N, M)`**：以连续前收 `prevC` 判涨跌平：`AVS`（`C > prevC` 的 `vol` 和）、`BVS`（`C < prevC` 的 `vol` 和）、`CVS`（`C == prevC` 的 `vol` 和），窗口 `N` 根（首根无前收不计）：若总成交量 `AVS + BVS + CVS <= 1e-12` 则输出 `nil`；否则 `denom = BVS + 0.5 * CVS`，当 `denom <= 1e-12`（有量全涨）时钳制输出 `400.0` 防无穷，其余情况 `VR = (AVS + 0.5 * CVS) / denom * 100`；`MAVR = SMA(VR, M)`；参考线 `100`。
10. **`MFI(N)`**：`tp = (H+L+C)/3`，`mf = tp * vol`，对比前一根 `tp`：`tp > prevTp` 计入 `posMF`，`tp < prevTp` 计入 `negMF`，窗口 `N`：`pos+neg <= 1e-12` 输出 `50.0`（全平且有效窗口），`neg <= 1e-12` 输出 `100.0`，否则 `clamp(100 - 100 / (1 + pos/neg), 0, 100)`；参考线 `20 / 80`，值域 `[0, 100]` 留白 5%。
11. **`CMF(N)`**：`hlSpan = H - L`，`mfm = hlSpan <= 1e-12 ? 0.0 : ((C - L) - (H - C)) / hlSpan`，`mfv = mfm * vol`，窗口 `N`：`sumVol <= 1e-12` 输出 `nil`，否则 `clamp(sumMFV / sumVol, -1.0, 1.0)`；参考线 `0`。
12. **`PSY(N, M)`**：窗口 `N` 根中 `C[k] > C[k-1]` 的个数占比 `* 100`，`clamp(..., 0, 100)`，`MAPSY = SMA(PSY, M)`；参考线 `25 / 75`，值域 `[0, 100]` 留白 5%。
13. **`ARBR(N)`**：窗口 `N` 根：`AR = sum(H - O) / sum(O - L) * 100`；`BR = sum(max(0, H - prevC)) / sum(max(0, prevC - L)) * 100`；分母 `<= 1e-12` 输出 `nil`（不断污染其余有效点）；参考线 `100`。
14. **`CR(N, m1, m2, m3)`**：`mid_prev = (H[i-1] + L[i-1]) / 2`，`p1 = max(0, H[i] - mid_prev)`，`p2 = max(0, mid_prev - L[i])`，窗口 `N` 根 `CR = sum(p1) / sum(p2) * 100`（`sum(p2) <= 1e-12` 输出 `nil`）；`MA1/MA2/MA3` 分别按 `SMA(CR, m_k)`（带标准前移位移 `int(m_k / 2.5 + 1)` 与纯因果 `SMA` 之间：为严格遵守 `IndicatorCalculator` 头注「全函数因果无未来函数」，`CR` 的 3 条均线采用**因果平滑 `SMA(CR, m_k)`** 并在说明文注明，绝不引入滞后/错位歧义）；参考线 `100`。
15. **`EMV(N, M)`**：为避免不同股价/成交量级下出现极小浮点数（`1e-10`）影响刻度精度，采用缩放不变标准定义：`midMove = ((H + L)/2) - ((prevH + prevL)/2)`，`boxRatio = (vol / 10_000.0) / max(H - L, 1e-9)`（若 `vol <= 0` 或 `H == L` 则该根记 `nil`），`rawEMV = midMove / boxRatio`，`EMV = SMA(rawEMV, N)`，`MAEMV = SMA(EMV, M)`；参考线 `0`。

---

## 6. 顶部图例安全带、纵坐标防重叠与多行折行布局

### 6.1 无循环依赖的渲染布局流水线（`RenderStateBuilder.make`）
为从几何根源彻底解决 `AxisGridLayout` 左上角价轴标签与顶部图例重合的问题，定义**单向有向计算顺序**：

1. **步骤 1（面板外框拆分）**：`let frames = ChartPanelFrames.split(in: bounds, subChartCount: config.subChartCount)`。
2. **步骤 2（水平几何与 focusIndex）**：`baseViewport = makeViewport(..., mainChartFrame: frames.mainChart)`。注意 `indexToX` / `nearestIndex` / `visibleRange` **仅依赖水平分量**（`width`, `startIndex`, `visibleCount`, `pixelShift`, `candleStep`），完全不依赖垂直安全带高度，因此可直接由 `baseViewport` + `crosshair?.x` 无环算出 `focusIndex` 与图例项列表 `mainItems`！
3. **步骤 3（安全带与折行排版，纯平台无关布局）**：
   - 使用保守字宽估算纯函数 `IndicatorLegendLayout.measureTextWidth(_:fontSize:)`（ASCII/数字按 `0.65 * fontSize`、中文/全角字符按 `1.05 * fontSize` 估算，host `swift test` 100% 确定性断言折行、截断、`+N` 与安全带高度）；同时绘制层 `KLineView+IndicatorLegend.drawLegendRow` 仍按真实 `UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)` 的 `size(withAttributes:)` 逐项排版并保留 `cursorX + size.width > maxX` 的防御性截断守卫（并加单测验证常用图例项估算宽度 `>=` UIKit 实测宽度，确保绝不向右碰撞周期角标）。
   - 调用 `IndicatorLegendLayout.resolveMainBand(items:mainFrame:expanded:hasPeriodLabel:)`：
     - **行 0** 左侧起点 `mainFrame.minX + 6`，右侧为右上角周期角标预留 `periodReserveWidth = 52pt`（`maxX = mainFrame.maxX - 52`）；**行 1 及后续行**可用全宽（`maxX = mainFrame.maxX - 8`）。
     - **收起态（默认 `expanded == false`）**：
       - 最多展示 `maxCollapsedRows = 2` 行。
       - 实际占用行数 `visibleRowCount = min(wrappedRows.count, maxCollapsedRows)`；令安全带高度上限 `maxSafeBandHeight = floor(mainFrame.height * 0.22)`，在 2 副图紧凑屏幕下若 2 行高度超出 `maxSafeBandHeight` 则优先降为 1 行；若极端小窗（`mainFrame.height < ~95pt`）下连 1 行也超出 `maxSafeBandHeight`，则终端兜底将 `mainLegendBandHeight` 钳制为 `maxSafeBandHeight`（当 `< 14pt` 时跳过绘制图例文字），确保 `mainPlotFrame` 恒定保留 `>= 78%` 的主图高度。
       - 若存在未展示条目，在最后一可见行行尾扣出 `+N` 徽标宽度并追加 `+N` 溢出项（如 `+4`），保证永不越界。
       - **`mainLegendBandHeight`**：`min(maxSafeBandHeight, topPad(4) + visibleRowCount * rowHeight(14) + max(0, visibleRowCount - 1) * rowGap(2) + bottomPad(3))`（常规 1 行 ≈ `21pt`，2 行 ≈ `37pt`，若主图有 `nakedMode` 仍保留 1 行安全带以容纳 `"裸K"` 与右上角周期角标 `periodLabel`）。
     - **展开态（`expanded == true`）**：
       - **K 线绘图区保持与收起态相同的 `mainLegendBandHeight`**（即点击展开**不挤压/跳动 K 线坐标**），全部折行在下方以半透明圆角背景浮层（`background.withAlphaComponent(0.88)` + 细边框）向下铺开，覆盖于 `mainPlotFrame` 顶部之上；`hitRect` 覆盖完整当前图例区域，再点即收起。
   - **副图安全带**：每个激活副图统一在顶部划出单行紧凑安全带 `subLegendBandHeight = min(15.0, floor(subFrame.height * 0.30))`（`subFrame.height <= 0` 时为 `0`），副图 `subPlotFrame = CGRect(x: subFrame.minX, y: subFrame.minY + subLegendBandHeight, width: subFrame.width, height: max(0, subFrame.height - subLegendBandHeight))`。
4. **步骤 4（构造有效绘图区 `renderViewport` 与 `AxisGrid` / 叠加层）**：
   - `mainPlotFrame = CGRect(x: frames.mainChart.minX, y: frames.mainChart.minY + legendLayout.safeBandHeight, width: frames.mainChart.width, height: max(1, frames.mainChart.height - legendLayout.safeBandHeight))`
   - `renderViewport` 的 `mainChartFrame` 直接赋值为 `mainPlotFrame`！
   - 这样一来：
     - `CoordinateMapper.priceToY` / `yToPrice`、`MainChartLayout.candleShapes`、`IndicatorRenderDataBuilder.buildMainOverlay` 全部自动绘制在 `mainPlotFrame` 内，K 线最高点（即便有 14% `topPaddingRatio`）永远不会触及顶部图例安全带；
     - `AxisGridLayout.priceTicks` 在 `frame = mapper.viewport.mainChartFrame`（即 `mainPlotFrame`）内生成标签时，将 `rect.origin.y` 钳制在 `[frame.minY + 2, frame.maxY - labelH - 2]`，且顶部标签天然处于 `mainLegendBand` 下方，**物理零重叠**；
     - `AxisGridLayout.periodLabel` 仍固定于 `frames.mainChart`（全主图右上角 `minY + 4`），与第 0 行图例并排对齐，不随 `mainPlotFrame` 下移；
     - `AxisGridLayout.timeTicks` 的垂直网格线仍从 `frames.mainChart.minY` 贯穿到 `frames.macdChart.maxY`；
     - `CrosshairLayout.resolve` 触发区域与价签位置自动遵循 `viewport.mainChartFrame`（`mainPlotFrame`），长按不会在图例安全带内误触发或挡住图例；`KLineView+Crosshair.drawSidebar` 的悬浮信息卡顶部 `y` 对齐 `renderState.viewport.mainChartFrame.minY + 7`（紧贴安全带下方，不压主图图例）；
     - `SubChartRenderData` 的 `IndicatorMapper` 使用 `subPlotFrame`，副图 `maxVol` / `ATR` 顶部刻度标签与参考线/曲线均绘制于 `subPlotFrame` 内，不再与副图单行图例（如 `VOL:1.2万 MA5:...`）重叠；
     - `DrawingLoupeView` 消费 `viewport.mainChartFrame`、`mainOverlayData`，在放大镜内 1:1 还原用户定制的主图线宽、线型、色彩与 `SAR` 圆点。

### 6.2 图例点击展开/收起交互接线
- `KLineRenderState` 中的 `indicatorLegend` 携带主图换行布局结果（含可点击热区 `mainHitRect` 与 `hasHiddenOverflow` / `isExpanded`）。
- `ChartContainerView.Coordinator` 持有视图层瞬态 `@ObservationIgnored private var isMainLegendExpanded = false`（与 `crosshairPoint` 同属纯视图层展示态，不污染持久化设置）。
- `ChartGestureArbiter` 增加 `public var onHandleLegendTap: ((CGPoint) -> Bool)?`。`handleTap` 中优先顺序：
  1. 本地/远端十字光标退出（保持 `CrosshairTapResolver` 最高优先级）；
  2. 若 `!isMainLegendExpanded && !hasOverflow` 则不拦截；否则若 `onHandleLegendTap?(point) == true`，翻转 `isMainLegendExpanded` 并立刻 `rebuildRenderState`（避免画线模式下误落锚点）；
  3. 否则若 `drawingMode == true`，正常转发 `onTap?(point)`。

### 6.3 全量主图叠加包络（`PriceRange`）与渲染数据模型扩展
针对新增的 10 个主图叠加指标，同步扩展快照、包络收集与渲染数据模型：
1. **快照扩展（`PanelIndicatorSnapshot`）**：新增 `mainWMA: [MAIndicatorSeries]`、`mainTEMA: [MAIndicatorSeries]`、`mainHMA: [MAIndicatorSeries]`、`bbi: StyledValueSeries?`、`sar: SARIndicatorSeries?`、`superTrend: SuperTrendIndicatorSeries?`、`kc: StyledBandSeries?`、`dc: StyledBandSeries?`、`env: StyledBandSeries?`、`vwap: StyledValueSeries?`（新增字段带默认值，保留现有 5 参便利构造兼容旧测试）。
2. **`PriceRange` 包络全覆盖**：`IndicatorRenderDataBuilder.collectVisibleMainOverlayValues` 必须遍历**全部 13 个主图激活叠加输出**的有限值（含 `WMA/TEMA/HMA/BBI/VWAP`、通道三轨 `BOLL/KC/DC/ENV`、`SuperTrend` 与 `SAR` 离散点价位），确保 `KC`、`ENV`、`SuperTrend` 等宽幅轨道在任何行情下都不会越出 `mainPlotFrame` 顶部或底部。
3. **逐线样式与散点渲染结构（`MainChartOverlayData`）**：
   - `MainOverlayPolyline` 新增 `lineWidthPt: CGFloat = 1.5`（UIKit CoreGraphics 点坐标直传，不再除以 `scale` 以保证 1x/2x/3x Retina 视觉一致；`SubChartPolyline` 同步改用点坐标直传 `line.lineWidth`）。
   - 新增 `MainOverlayScatterPoint`（`center: CGPoint`, `colorRole: IndicatorColorRole`）与 `MainOverlayScatterGroup`（`points: [MainOverlayScatterPoint]`, `radiusPt: CGFloat`）承载 `SAR` 离散圆点。
   - `MainChartOverlayData` 保留 `maPolylines` / `emaPolylines` / `bollPolylines`（维持向后兼容）并新增 `extraPolylines: [MainOverlayPolyline]`（承载 `WMA/TEMA/HMA/BBI/SuperTrend/KC/DC/ENV/VWAP` 分段折线）与 `scatterGroups: [MainOverlayScatterGroup]`（承载 `SAR`）。
4. **`KLineView` 与 `DrawingLoupeView` 联动**：
   - `KLineView.drawMainOverlays` 渲染 `maPolylines + emaPolylines + bollPolylines + extraPolylines`（逐线应用 `polyline.lineWidthPt` 与 `polyline.dashPattern`）及 `scatterGroups`（`ctx.fillEllipse` 绘制圆点）。
   - `DrawingLoupeLayout.reprojectMainOverlay` 同步重投影 `extraPolylines`（保留 `lineWidthPt` / `dashPattern`）与 `scatterGroups`（将点坐标从 `sourceViewport` 映射至 `zoomedMapper`，点径按 `radiusPt * min(1.5, max(1.0, magnification * 0.5))` 适度缩放或保留 `radiusPt`）。

### 6.4 本期增量 API 变更清单
- `RenderStateBuilder.make(engine:panel:bounds:crosshair:isMainLegendExpanded: Bool = false)`（新增默认参数，零破坏现有调用方）。
- `IndicatorLegendLayout.build(config:snapshot:focusIndex:panelFrames:mainExpanded: Bool = false)`（保留原 4 参默认兼容）。
- `IndicatorLegendData` 新增 `mainRows: [IndicatorLegendRow]`、`mainSafeBandHeight: CGFloat`、`mainHitRect: CGRect`、`hasMainOverflow: Bool`、`isMainExpanded: Bool`（保留 `mainItems` 与 `subChartRows` 兼容既有单测）。
- `KLineView` 绘制调用链：`drawIndicatorLegend` 与 `drawSidebar` 分别消费 `frames.mainChart`（含顶部安全带全区）与 `renderState.viewport.mainChartFrame`（即 `mainPlotFrame`，使悬浮信息卡停靠在安全带正下方）。

---

## 7. UI / UX 设计：文华/同花顺式专页、数字直输与快捷浮层

### 7.1 文华/同花顺式「指标参数管理专页」（`SettingsChartIndicatorsView`）
保留 `SettingsRoute.chartIndicators` 与 `SettingsChartIndicatorsView(settings: SettingsStore)` 对外初始化签名不变；同时增加可选 `engine: TrainingEngine? = nil` 重载供训练内页直达专页时实时同步当前看盘引擎：
- **布局自适应（`horizontalSizeClass` / `GeometryReader` 宽度阈值 `>= 520pt`）**：
  - **宽屏 / 横屏 / Mac Catalyst**：标准左右分栏 —— 左侧指标清单 `176pt` + 右侧详情面板自适应剩余宽度。
  - **iPhone 窄竖屏（`< 520pt`）**：同花顺移动端式窄左栏（`84pt`）显示缩写 `shortTitle` 与唤醒点 + 右侧参数详情区。
- **左侧指标列表**：
  - 顶置一个紧凑「纯裸 K 模式」状态提示或顶部控制项，主体分「主图指标（13）」与「副图指标（22）」两大分组。
  - 每个指标行显示：主图以 `isEnabled` 决定绿/强调色状态点；副图以当前是否绑定至 `副图1` / `副图2` 显示醒目状态点及微型角标（`1` / `2` / `1·2`）。
- **右侧详情面板**（随左侧选中指标切换）：
  1. **头部栏**：完整 `displayName` + 总开关（主图切换启用；副图提供「设为副图 1」「设为副图 2」双切换按钮，再点可取消为 `.none`）+ **「恢复默认」按钮**（仅重置当前所选指标，调用 `config.resetMainIndicator` / `resetSubChartIndicator`）。
  2. **参数配置区**：逐条列出该指标参数（多均线槽位含独立开关 + 周期 + 样式胶囊；复合参数含数值直输步进条 + 各输出线样式胶囊）。
  3. **底部说明区**：卡片展示 `descriptor.summary`（通俗说明指标意义、金叉/死叉或超买超卖含义及公式逻辑）。
- **页面 Toolbar**：保留右上角「恢复全部默认」（带二次 `confirmationDialog`）。

### 7.2 参数数值「直接点击数字键盘输入」+ `+/-` 微调（`IndicatorNumericInputRow`）
- 替代原只带 `Stepper` 的 `IndicatorIntStepperRow` 与 `BOLL` 倍数行，提供统一整型与浮点参数行组件：
  - **结构**：参数名左对齐；右侧由 `[ - ]` 微调按钮、`[ 可点击数字胶囊 ]`、`[ + ]` 微调按钮组成。
  - **键盘直输交互**：点击数字胶囊激活内联 `TextField`（iOS 下 `.keyboardType(.numberPad)` 或 `.decimalPad`，绑定 `@FocusState` 并在聚焦时自动全选文本，工具栏附带「完成」收起按钮），支持 `onSubmit` 与失焦校验：
    - 若输入为空或非合法数字，回退当前有效值；
    - 若越界，自动钳制到 `[minValue, maxValue]`（浮点按步长精度如 2 位小数规整）并触发微弱视觉反馈或即时提交。
  - **`+/-` 步进**：单次按步长加减，遵守最小/最大边界与如 `MACD.slow >= fast + 1`、`DMA.long >= short + 1` 等跨参数约束。

### 7.3 逐线样式预览胶囊与轻量样式调节浮层（`IndicatorLineStylePicker`）
- 每条支持定制的曲线在右侧以紧凑「样式预览胶囊」呈现（圆角胶囊内：10pt 颜色圆点 + 线宽与线型小样线段 + 如 `2号·虚` 简洁标识）。
- 点击胶囊弹出轻量 `.popover`（iPhone 窄屏适配 `.presentationCompactAdaptation(.popover)` 或紧凑 `sheet`）：
  - **线色（16 色网格 4×4）**：实时随当前浅色/深色主题取色，当前选中色加外环高亮。
  - **线宽（4 档分段按钮）**：`1号细(1.0)`、`2号标准(1.5)`、`3号较粗(2.0)`、`4号粗(2.5)`，每档附真实粗细横线预览图标。
  - **线型（3 档分段按钮）**：`实线`、`虚线`、`点线`，每档附真实线型预览图标。
- 对 `SARConfig` 专用轻量点样式弹窗：提供「多头颜色（16 色）」「空头颜色（16 色）」「点径大小（4 档圆点预览）」，不显示线型选项。

### 7.4 训练中顶栏快捷浮层（`TrainingIndicatorQuickSheet`）
- 保持轻量、高频即时切换定位，不堆叠复杂嵌套编辑器：
  1. **一键「纯裸 K 模式」**开关；
  2. **主图常用快捷切换 Chips**：流式排列全部 13 个主图指标切换 Chip（点击直接开启/关闭，当前启用的高亮；若为 `MA`/`EMA` 等多线指标且此前全关则开启默认常用线或切换总显隐）；
  3. **副图 1 / 副图 2 横向分类 Chips**：替代原 `.menu` 下拉，先点槽位分段（`副图 1` / `副图 2`），下方按 4 个分类横滑或折行排列 Chips（含 `关闭(无)`），点选立即生效并展示当前分屏比例胶囊（`0副图: 100%主图` 等）；
  4. **底部跳转入口按钮**：「管理全部指标与参数 →」点击后在当前 Sheet 的 `NavigationStack` 内 `push` 完整文华/同花顺式管理专页（复用同一套分栏编辑器组件，共享 `ChartIndicatorSync` 同步至 `SettingsStore` 与 `engine`）。

### 7.5 Swift 6.1.2 编译器与仓内门禁规范
- **严禁 `@isolated(any)` 崩溃写法**：在 `@MainActor` SwiftUI View 中，**禁止**将 `@MainActor @Sendable` 方法或带 `@MainActor` 推断的闭包直接传入 `Binding(get:set:)`，所有 `Binding` 统一通过本地普通局部 `let` 闭包或显式 `@State` / `@Binding` 中继。
- **文件长度与复杂度拆分**：所有新增或修改的 `.swift` 文件严格控制 **< 500 行**（目标 <= 380 行），每个函数 **< 60 行**、圈复杂度 **< 10**、零 `!` 强解包、零 `Sources/` 编译警告。
- **源码守卫同步**：`SettingsChartIndicatorsSourceGuardTests.swift` 保留对 `SettingsRoute.chartIndicators`、`SettingsPanel` 挂载与 `< 500` 行、`TrainingView` 挂载 `TrainingIndicatorQuickSheet`、`KLineView` 使用 `drawSubCharts`/`drawIndicatorLegend` 的核心守卫，并补充对新分栏专页与 `1...5` 单一字面量守卫不退化的校验。

---

## 8. 验证与验收标准

### 8.1 单元测试矩阵（macOS Host + Mac Catalyst）
1. **数学引擎测试（`IndicatorCalculatorTests` + `IndicatorCalculatorV2Tests`）**：
   - 覆盖全部 35 个指标（含 25 个新增指标）的标准数值手算对拍；
   - 覆盖前置暖机 `nil`、序列长度不足 `period`、除零（平盘 `high == low`、`volume == 0`、`sum == 0`）、`NaN`/`Inf` 脏蜡烛、反向高低 `high < low` 钳位（含 `RSV`/`WR` `[0,100]` 钳位）；
   - 覆盖 `PartialAggregateCandle` 半根聚合实时重写最后 1 根；
   - 覆盖 `VWAP` 日内按 `Asia/Shanghai` 交易日切换归零累积 vs 跨日连续与滚动模式。
2. **注册表、配置与向后兼容测试（`ChartIndicatorConfigTests` + `IndicatorRegistryTests`）**：
   - `IndicatorRegistry` 35 个指标完备性、短名非空、说明非空、与 `MainIndicatorType`/`SubChartIndicatorType` 一一对应；
   - **老版本 B2 JSON 无损解码**：不含 `lineWidth`/`dashStyle`/新指标字段的 B2 JSON 解码后，原有参数与 `colorIndex` 完全保留，新字段自动补默认；
   - `resetMainIndicator` / `resetSubChartIndicator` 仅重置目标指标、不影响其他配置；
   - `IndicatorColorPalette` 深浅两套共 32 个色彩 token 全量满足 **WCAG >= 3.0** 且索引 `0...5` 保持 B2 不变。
3. **顶部图例安全带、防重叠与折行布局测试（`IndicatorLegendLayoutTests` + `DynamicChartGeometryTests`）**：
   - 验证 `mainLegendBand` + `mainPlotFrame` 分区不变量：`mainPlotFrame.minY == mainFrame.minY + safeBandHeight`、`mainPlotFrame.maxY == mainFrame.maxY`；
   - 验证 `AxisGridLayout.priceTicks` 所有标签矩形 `rect.minY >= mainPlotFrame.minY`，与 `mainLegendBand` 交集为 `.null`（**零物理重叠**）；
   - 验证多行折行、默认最多 2 行、2 副图紧凑模式高度 `<= 22%` 主图高、`+N` 溢出计数准确、点击展开态不缩减 `mainPlotFrame`；
   - 验证副图单行安全带使得副图刻度标签与曲线不与副图图例重叠；
   - 验证 `CrosshairLayout.resolve` 与 `DrawingLoupeLayout.reprojectMainOverlay` 对安全带 `plotFrame`、线宽、线型与 `SAR` 散点的映射一致性。
4. **UI 源码守卫与同步测试**：
   - `SettingsChartIndicatorsSourceGuardTests`（含 Swift 6.1.2 `Binding` 安全性与 `< 500` 行校验）、`ChartIndicatorSyncTests`、Catalyst UIKit-gated 测试与基线同步（`.github/scripts/catalyst-uikit-baseline.txt`）。

### 8.2 全量门禁执行要求
1. Host `swift test`（全通过，0 failures）
2. Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`（同步最新测试基线与 fixture）
3. iOS Simulator `KlineTrainer` app build 通过
4. `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint`（全量文件 `< 500` 行、`Sources/` 零警告、复杂度合标）
5. 独立 L2 Pre-PR 评审达到 `PASS`

---

## Review Record (L2 Spec Review)

```text
Review: W3 Spec / docs/superpowers/specs/2026-12-06-chart-indicators-v2-design.md (Round 1 -> Round 2)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (read-only: read, grep, glob)
Runtime observed: provider=opencode-go, model=glm-5.3, isTerminal=true, stopReason=stop, read-only tools only (R1: glob/grep/read; R2: 43 calls glob/grep/read), exit=0; server-side reasoning effort not independently observable
Reason: W3 multi-module indicator library, Codable compatibility, chart geometry/legend layout & UI spec review
Outcome: PASS (Round 1: CHANGES_REQUIRED on F1-F11; Round 2: PASS, all F1-F11 closed; 2 non-blocking prose tweaks applied)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
