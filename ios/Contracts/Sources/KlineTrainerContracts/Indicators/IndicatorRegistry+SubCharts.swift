import Foundation

public extension IndicatorRegistry {

    static let subChartDescriptors: [IndicatorDescriptor] = [
        // MARK: - 成交量与量能 (6)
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
            id: .subChart(.vr),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "VR 成交量比率",
            shortTitle: "VR",
            summary: "统计周期内上涨日与下跌日成交量比值（以 100 为多空平衡基线），用于识别低位温和放量吸筹与高位量能过热。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.mfi),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "MFI 资金流量指标",
            shortTitle: "MFI",
            summary: "结合典型价格与成交量计算量价版 RSI（0~100）；高于 80 反映资金流入过热，低于 20 反映抛压接近枯竭。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.cmf),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "CMF 蔡金资金流",
            shortTitle: "CMF",
            summary: "按收盘价在日内高低区间所处位置对成交量加权（-1~+1）；持续位于 0 轴上方表示买盘占优吸筹，下方表示资金流出。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.emv),
            placement: .subChart,
            category: .volumeEnergy,
            displayName: "EMV 简易波动指标",
            shortTitle: "EMV",
            summary: "衡量单位成交量所能推动的价格振幅；较少成交量即可轻松推升价格时 EMV 上扬，突破 0 轴常伴随顺畅趋势段。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),

        // MARK: - 趋势与均线差 (6)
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
            id: .subChart(.dmi),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "DMI 趋向指标",
            shortTitle: "DMI",
            summary: "以 +DI 与 -DI 比较买方/卖方推进力量，配合 Wilder 平滑 ADX 与 ADXR 判断趋势是否确立（ADX>20 提示趋势有效）。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "diPeriod", label: "DI周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "adxPeriod", label: "ADX周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.dma),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "DMA 平行线差指标",
            shortTitle: "DMA",
            summary: "以短期与长期简单均线之差 DIF 及其信号均线 AMA 观察趋势加速与拐点，适合中线波段节奏把握。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "shortPeriod", label: "短期周期", minValue: 1, maxValue: 499, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "longPeriod", label: "长期周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "signalPeriod", label: "信号周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.trix),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "TRIX 三重指数平滑平均",
            shortTitle: "TRIX",
            summary: "对三重指数平滑均线求日变化率并辅以 TRMA 信号线，有效过滤短期杂波，专注识别中长线大波段趋势切换。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "signalPeriod", label: "信号周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.mtm),
            placement: .subChart,
            category: .trendMomentum,
            displayName: "MTM 动量指标",
            shortTitle: "MTM",
            summary: "直接比较当前收盘价与 N 周期前收盘价的差值并配均线，观察价格涨跌速度是否加速或提前衰减。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),

        // MARK: - 超买超卖 (7)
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
        ),
        IndicatorDescriptor(
            id: .subChart(.cci),
            placement: .subChart,
            category: .oscillator,
            displayName: "CCI 顺势指标",
            shortTitle: "CCI",
            summary: "衡量典型价格相对均值的统计学偏离幅度；突破 +100 进入强势多头区间，跌破 -100 进入弱势超卖区间，不设上下限。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.bias),
            placement: .subChart,
            category: .oscillator,
            displayName: "BIAS 乖离率",
            shortTitle: "BIAS",
            summary: "计算收盘价相对 N 日移动平均线的偏离百分比；正乖离过大提示短线获利回吐压力，负乖离过深提示超跌反弹需求。",
            parameterLayout: .slotGroup(slotCount: 3, defaultPeriods: [6, 12, 24], periodMin: 1, periodMax: 500),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.roc),
            placement: .subChart,
            category: .oscillator,
            displayName: "ROC 变动率",
            shortTitle: "ROC",
            summary: "衡量当前收盘价相对 N 周期前收盘价的百分比涨跌幅并配信号均线，兼具动能强弱与零轴上方/下方多空切换信号。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.stochRSI),
            placement: .subChart,
            category: .oscillator,
            displayName: "StochRSI 随机相对强弱",
            shortTitle: "StochRSI",
            summary: "对 RSI 序列再做随机归一化并平滑 K/D 双线（0~100），比传统 RSI 更敏锐地捕捉震荡区间内的高低拐点。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "rsiPeriod", label: "RSI周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "stochPeriod", label: "随机周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "kSmooth", label: "K平滑", minValue: 1, maxValue: 100, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "dSmooth", label: "D平滑", minValue: 1, maxValue: 100, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),

        // MARK: - 情绪与人气 (3)
        IndicatorDescriptor(
            id: .subChart(.psy),
            placement: .subChart,
            category: .sentiment,
            displayName: "PSY 心理线",
            shortTitle: "PSY",
            summary: "统计最近 N 根 K 线中上涨根数所占百分比（0~100）；高于 75 反映做多情绪偏热，低于 25 反映市场悲观超卖。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "maPeriod", label: "均线周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.arbr),
            placement: .subChart,
            category: .sentiment,
            displayName: "ARBR 人气意愿指标",
            shortTitle: "ARBR",
            summary: "AR 反映开盘后盘中多空博弈人气，BR 反映相对前收的追高意愿；以 100 为中轴，低位金叉常提示买气回暖。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        ),
        IndicatorDescriptor(
            id: .subChart(.cr),
            placement: .subChart,
            category: .sentiment,
            displayName: "CR 能量指标",
            shortTitle: "CR",
            summary: "以前一根中位价（(H+L)/2）为基准对比多空推进能量比率，并辅以 3 条因果平滑均线评估支撑压力带。",
            parameterLayout: .scalar([
                IndicatorParameterSpec(key: "period", label: "周期", minValue: 2, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "ma1Period", label: "MA1周期", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "ma2Period", label: "MA2周期", minValue: 1, maxValue: 500, step: 1, isInteger: true),
                IndicatorParameterSpec(key: "ma3Period", label: "MA3周期", minValue: 1, maxValue: 500, step: 1, isInteger: true)
            ]),
            supportsCustomLineStyle: true
        )
    ]
}
