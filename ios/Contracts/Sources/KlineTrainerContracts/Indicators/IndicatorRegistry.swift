import Foundation

/// 指标所处图区位置。
public enum IndicatorPlacement: String, Equatable, Hashable, Codable, Sendable {
    case mainChart
    case subChart
}

/// 指标功能分组（对应管理专页左栏与快捷芯片分类）。
public enum IndicatorCategory: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case movingAverage = "均线类"
    case channelAndTrend = "通道与趋势"
    case volumePrice = "量价均线"
    case volumeEnergy = "成交量与量能"
    case trendMomentum = "趋势与均线差"
    case oscillator = "超买超卖"
    case sentiment = "情绪与人气"
}

/// 注册表统一指标标识。
public enum IndicatorID: Equatable, Hashable, Sendable, Identifiable {
    case main(MainIndicatorType)
    case subChart(SubChartIndicatorType)

    public var id: String {
        switch self {
        case .main(let type):
            return "main.\(type.rawValue)"
        case .subChart(let type):
            return "sub.\(type.rawValue)"
        }
    }
}

/// 标量数值参数元数据（供直输步进条与范围钳制共用）。
public struct IndicatorParameterSpec: Equatable, Sendable {
    public let key: String
    public let label: String
    public let minValue: Double
    public let maxValue: Double
    public let step: Double
    public let isInteger: Bool

    public init(
        key: String,
        label: String,
        minValue: Double,
        maxValue: Double,
        step: Double,
        isInteger: Bool
    ) {
        self.key = key
        self.label = label
        self.minValue = minValue
        self.maxValue = maxValue
        self.step = step
        self.isInteger = isInteger
    }
}

/// 指标参数组织形态：标量组或均线多槽位组。
public enum IndicatorParameterLayout: Equatable, Sendable {
    case scalar([IndicatorParameterSpec])
    case slotGroup(slotCount: Int, defaultPeriods: [Int], periodMin: Int, periodMax: Int)
}

/// 单个技术指标的声明式元数据与说明描述。
public struct IndicatorDescriptor: Equatable, Sendable, Identifiable {
    public let id: IndicatorID
    public let placement: IndicatorPlacement
    public let category: IndicatorCategory
    public let displayName: String
    public let shortTitle: String
    public let summary: String
    public let parameterLayout: IndicatorParameterLayout
    public let supportsCustomLineStyle: Bool

    public init(
        id: IndicatorID,
        placement: IndicatorPlacement,
        category: IndicatorCategory,
        displayName: String,
        shortTitle: String,
        summary: String,
        parameterLayout: IndicatorParameterLayout,
        supportsCustomLineStyle: Bool
    ) {
        self.id = id
        self.placement = placement
        self.category = category
        self.displayName = displayName
        self.shortTitle = shortTitle
        self.summary = summary
        self.parameterLayout = parameterLayout
        self.supportsCustomLineStyle = supportsCustomLineStyle
    }
}

/// 技术指标声明式注册表：UI 分组列表、参数边界与说明文唯一数据源。
public enum IndicatorRegistry {

    public static let mainDescriptors: [IndicatorDescriptor] = [
        IndicatorDescriptor(
            id: .main(.ma),
            placement: .mainChart,
            category: .movingAverage,
            displayName: "MA 移动平均线",
            shortTitle: "MA",
            summary: "对最近 N 根收盘价做等权算术平均，直观反映价格中期趋势方向与支撑/阻力位置；短期均线上穿长期均线常视为偏多信号。",
            parameterLayout: .slotGroup(slotCount: 6, defaultPeriods: [5, 10, 20, 60, 66, 120], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.ema),
            placement: .mainChart,
            category: .movingAverage,
            displayName: "EMA 指数均线",
            shortTitle: "EMA",
            summary: "赋予近期收盘价更高指数衰减权重，相比普通 MA 对最新价格转折更敏锐，常用于短中线趋势跟随与拐点确认。",
            parameterLayout: .slotGroup(slotCount: 6, defaultPeriods: [12, 26, 50, 100, 144, 200], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.wma),
            placement: .mainChart,
            category: .movingAverage,
            displayName: "WMA 加权均线",
            shortTitle: "WMA",
            summary: "按线性递增权重对窗口内收盘价加权平均（最新 K 线权重为 N，最远为 1），兼具平滑噪点与快速贴近现价的特点。",
            parameterLayout: .slotGroup(slotCount: 4, defaultPeriods: [5, 10, 20, 60], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.tema),
            placement: .mainChart,
            category: .movingAverage,
            displayName: "TEMA 三重指数均线",
            shortTitle: "TEMA",
            summary: "通过三层 EMA 组合（3×EMA1 - 3×EMA2 + EMA3）抵消传统均线滞后效应，在趋势启动与反转阶段反应更快。",
            parameterLayout: .slotGroup(slotCount: 3, defaultPeriods: [12, 26, 50], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.hma),
            placement: .mainChart,
            category: .movingAverage,
            displayName: "HMA 赫尔均线",
            shortTitle: "HMA",
            summary: "利用半周期与全周期 WMA 差值再以 √N 平滑，显著降低均线滞后同时保持曲线顺滑，适合识别波段趋势切换。",
            parameterLayout: .slotGroup(slotCount: 3, defaultPeriods: [9, 21, 55], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.boll),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "BOLL 布林带",
            shortTitle: "BOLL",
            summary: "以 N 周期均线为中轨、上下叠加 K 倍标准差构成动态价格通道；通道收口常预示变盘，价格沿上下轨运行反映强弱趋势。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "multiplier", label: "倍数", minValue: 0.1, maxValue: 5.0, step: 0.1, isInteger: false)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.bbi),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "BBI 多空指标",
            shortTitle: "BBI",
            summary: "将 4 条不同周期的简单移动平均线取均值合成为一条多空分界线；价格站稳 BBI 上方且线体向上通常偏多，跌破则偏空。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "p1", label: "周期1", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "p2", label: "周期2", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "p3", label: "周期3", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "p4", label: "周期4", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.sar),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "SAR 抛物线转向",
            shortTitle: "SAR",
            summary: "在 K 线下方或上方绘制跟随加速的离散止损转向点；价格跌破多头点或突破空头点即触发方向翻转，常用于移动止盈止损。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "afStep", label: "加速步长", minValue: 0.005, maxValue: 0.1, step: 0.005, isInteger: false),
                IndicatorParameterSpec(key: "afMax", label: "最大加速", minValue: 0.05, maxValue: 0.5, step: 0.01, isInteger: false)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.superTrend),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "SuperTrend 超级趋势",
            shortTitle: "ST",
            summary: "基于 Wilder ATR 波动幅度的粘滞跟踪趋势线，顺势阶段只向有利方向收紧不回撤，清晰划分多头支撑带与空头压制带。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "atrPeriod", label: "ATR周期", minValue: 2, maxValue: 200, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "multiplier", label: "倍数", minValue: 0.5, maxValue: 10.0, step: 0.1, isInteger: false)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.kc),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "KC 肯特纳通道",
            shortTitle: "KC",
            summary: "以 EMA 为中轨、上下加减倍数 ATR 构建波动率通道；相比布林带受单根极端插针影响更小，适合趋势突破与回踩跟踪。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "emaPeriod", label: "EMA周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "atrPeriod", label: "ATR周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "multiplier", label: "倍数", minValue: 0.5, maxValue: 6.0, step: 0.1, isInteger: false)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.dc),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "DC 唐奇安通道",
            shortTitle: "DC",
            summary: "统计最近 N 根 K 线最高价与最低价形成上下边界及中位线；突破上轨常标志海龟式趋势开启，跌破下轨警示走弱。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.env),
            placement: .mainChart,
            category: .channelAndTrend,
            displayName: "ENV 均线包络线",
            shortTitle: "ENV",
            summary: "将中心均线按固定百分比上下偏移形成等比例包络通道，用于衡量价格相对均线的超涨偏离与均值回归区间。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "shiftPercent", label: "偏离(%)", minValue: 0.5, maxValue: 30.0, step: 0.5, isInteger: false)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .main(.vwap),
            placement: .mainChart,
            category: .volumePrice,
            displayName: "VWAP 成交量加权均价",
            shortTitle: "VWAP",
            summary: "以成交量为权重计算典型价格的加权平均成本（日内按交易日重置，日线及以上按滚动窗口），代表市场真实持仓平均成本线。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "rollingPeriod", label: "滚动周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        )
    ]

    public static let subChartDescriptors: [IndicatorDescriptor] = [
        IndicatorDescriptor(
            id: .subChart(.vol),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "VOL 成交量",
            shortTitle: "VOL",
            summary: "展示每根 K 线对应的成交量红绿柱及均量线；放量突破或缩量回调常用于验证价格趋势的资金参与度。",
            parameterLayout: .slotGroup(slotCount: 2, defaultPeriods: [5, 10], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.obv),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "OBV 能量潮",
            shortTitle: "OBV",
            summary: "将涨日成交量记为正、跌日成交量记为负并累计求和，用于观察量能先行变化与价量背离现象。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.macd),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "MACD 平滑异同移动平均线",
            shortTitle: "MACD",
            summary: "通过快慢 EMA 差值 DIF 与信号线 DEA 及红绿柱反映中短期动能强弱；零轴上方金叉偏多，顶底背离提示趋势衰减。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "fast", label: "快线", minValue: 1, maxValue: 499, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "slow", label: "慢线", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "signal", label: "信号", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.atr),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "ATR 平均真实波幅",
            shortTitle: "ATR",
            summary: "基于 Wilder 平滑衡量包含跳空缺口在内的真实波动幅度，不指示方向但常用于衡量活跃度与设定动态止损距离。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.kdj),
            placement: .subChart,
            category: .oscillator,
            displayName: "KDJ 随机指标",
            shortTitle: "KDJ",
            summary: "结合周期内最高/最低与收盘位置 RSV 平滑出 K/D/J 三线；20 以下常视为超卖、80 以上常视为超买，适合震荡波段参考。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "kSmooth", label: "K平滑", minValue: 1, maxValue: 100, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "dSmooth", label: "D平滑", minValue: 1, maxValue: 100, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.rsi),
            placement: .subChart,
            category: .oscillator,
            displayName: "RSI 相对强弱",
            shortTitle: "RSI",
            summary: "以 Wilder 平滑统计上涨与下跌平均幅度比值（0~100）；高于 70 偏超买、低于 30 偏超卖，并可观察强弱背离。",
            parameterLayout: .slotGroup(slotCount: 3, defaultPeriods: [6, 12, 24], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.wr),
            placement: .subChart,
            category: .oscillator,
            displayName: "WR 威廉指标",
            shortTitle: "WR",
            summary: "反映当前收盘价在最近 N 日高低区间中所处的相对位置（0~100）；低于 20 接近高位超买区，高于 80 接近低位超卖区。",
            parameterLayout: .slotGroup(slotCount: 2, defaultPeriods: [6, 10], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        )
    ]

    public static var allDescriptors: [IndicatorDescriptor] {
        mainDescriptors + subChartDescriptors
    }

    public static func descriptor(for id: IndicatorID) -> IndicatorDescriptor? {
        allDescriptors.first { $0.id == id }
    }

    public static func descriptor(for mainType: MainIndicatorType) -> IndicatorDescriptor? {
        descriptor(for: .main(mainType))
    }

    public static func descriptor(for subChartType: SubChartIndicatorType) -> IndicatorDescriptor? {
        guard subChartType != .none else { return nil }
        return descriptor(for: .subChart(subChartType))
    }
}
