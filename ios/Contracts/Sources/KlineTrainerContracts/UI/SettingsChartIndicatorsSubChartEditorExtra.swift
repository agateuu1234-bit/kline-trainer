import SwiftUI

/// 副图超买超卖组参数与样式编辑器（KDJ/RSI/WR/CCI/BIAS/ROC/StochRSI）。
struct SubChartOscillatorEditor: View {
    let type: SubChartIndicatorType
    let config: ChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    var body: some View {
        switch type {
        case .kdj:
            kdjEditor
        case .rsi:
            IndicatorSlotGroupEditor(
                prefix: "RSI",
                lines: config.subChartParams.rsi.lines,
                enabled: enabled,
                scheme: scheme
            ) { idx, mutate in
                onMutate { mutate(&$0.subChartParams.rsi.lines[idx]) }
            }
        case .wr:
            IndicatorSlotGroupEditor(
                prefix: "WR",
                lines: config.subChartParams.wr.lines,
                enabled: enabled,
                scheme: scheme
            ) { idx, mutate in
                onMutate { mutate(&$0.subChartParams.wr.lines[idx]) }
            }
        case .cci:
            cciEditor
        case .bias:
            IndicatorSlotGroupEditor(
                prefix: "BIAS",
                lines: config.subChartParams.bias.lines,
                enabled: enabled,
                scheme: scheme
            ) { idx, mutate in
                onMutate { mutate(&$0.subChartParams.bias.lines[idx]) }
            }
        case .roc:
            rocEditor
        case .stochRSI:
            stochRSIEditor
        default:
            EmptyView()
        }
    }

    private var kdjEditor: some View {
        let kdj = config.subChartParams.kdj
        let smoothRange = ChartIndicatorConfig.minPeriod...100
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: kdj.period, range: ChartIndicatorConfig.periodRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.kdj.period = val }
            }
            IndicatorNumericInputRow(title: "K 平滑 M1", value: kdj.kSmooth, range: smoothRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.kdj.kSmooth = val }
            }
            IndicatorNumericInputRow(title: "D 平滑 M2", value: kdj.dSmooth, range: smoothRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.kdj.dSmooth = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "K 线样式", style: kdj.kStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.kdj.kStyle = style }
            }
            IndicatorLineStyleRow(title: "D 线样式", style: kdj.dStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.kdj.dStyle = style }
            }
            IndicatorLineStyleRow(title: "J 线样式", style: kdj.jStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.kdj.jStyle = style }
            }
        }
    }

    private var cciEditor: some View {
        let cci = config.subChartParams.cci
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: cci.period, range: 2...ChartIndicatorConfig.maxPeriod, enabled: enabled) { val in
                onMutate { $0.subChartParams.cci.period = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "CCI 线样式", style: cci.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cci.lineStyle = style }
            }
        }
    }

    private var rocEditor: some View {
        let roc = config.subChartParams.roc
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: roc.period, range: ChartIndicatorConfig.periodRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.roc.period = val }
            }
            IndicatorNumericInputRow(
                title: "均线周期 M",
                value: roc.maPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.roc.maPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "ROC 样式", style: roc.rocStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.roc.rocStyle = style }
            }
            IndicatorLineStyleRow(title: "MAROC 样式", style: roc.maStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.roc.maStyle = style }
            }
        }
    }

    private var stochRSIEditor: some View {
        let stoch = config.subChartParams.stochRSI
        let periodRange = 2...ChartIndicatorConfig.maxPeriod
        let smoothRange = ChartIndicatorConfig.minPeriod...100
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "RSI 周期", value: stoch.rsiPeriod, range: periodRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.stochRSI.rsiPeriod = val }
            }
            IndicatorNumericInputRow(title: "随机周期", value: stoch.stochPeriod, range: periodRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.stochRSI.stochPeriod = val }
            }
            IndicatorNumericInputRow(title: "K 平滑", value: stoch.kSmooth, range: smoothRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.stochRSI.kSmooth = val }
            }
            IndicatorNumericInputRow(title: "D 平滑", value: stoch.dSmooth, range: smoothRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.stochRSI.dSmooth = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "K 线样式", style: stoch.kStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.stochRSI.kStyle = style }
            }
            IndicatorLineStyleRow(title: "D 线样式", style: stoch.dStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.stochRSI.dStyle = style }
            }
        }
    }
}

/// 副图情绪与人气组参数与样式编辑器（PSY/ARBR/CR）。
struct SubChartSentimentEditor: View {
    let type: SubChartIndicatorType
    let config: ChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    var body: some View {
        switch type {
        case .psy:
            psyEditor
        case .arbr:
            arbrEditor
        case .cr:
            crEditor
        default:
            EmptyView()
        }
    }

    private var psyEditor: some View {
        let psy = config.subChartParams.psy
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: psy.period, range: 2...ChartIndicatorConfig.maxPeriod, enabled: enabled) { val in
                onMutate { $0.subChartParams.psy.period = val }
            }
            IndicatorNumericInputRow(
                title: "均线周期 M",
                value: psy.maPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.psy.maPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "PSY 样式", style: psy.psyStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.psy.psyStyle = style }
            }
            IndicatorLineStyleRow(title: "MAPSY 样式", style: psy.maStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.psy.maStyle = style }
            }
        }
    }

    private var arbrEditor: some View {
        let arbr = config.subChartParams.arbr
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "周期 N",
                value: arbr.period,
                range: 2...ChartIndicatorConfig.maxPeriod,
                enabled: enabled
            ) { val in
                onMutate { $0.subChartParams.arbr.period = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "AR 样式", style: arbr.arStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.arbr.arStyle = style }
            }
            IndicatorLineStyleRow(title: "BR 样式", style: arbr.brStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.arbr.brStyle = style }
            }
        }
    }

    private var crEditor: some View {
        let cr = config.subChartParams.cr
        let maRange = ChartIndicatorConfig.periodRange
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "周期 N",
                value: cr.period,
                range: 2...ChartIndicatorConfig.maxPeriod,
                enabled: enabled
            ) { val in
                onMutate { $0.subChartParams.cr.period = val }
            }
            IndicatorNumericInputRow(title: "MA1 周期", value: cr.ma1Period, range: maRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.cr.ma1Period = val }
            }
            IndicatorNumericInputRow(title: "MA2 周期", value: cr.ma2Period, range: maRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.cr.ma2Period = val }
            }
            IndicatorNumericInputRow(title: "MA3 周期", value: cr.ma3Period, range: maRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.cr.ma3Period = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "CR 样式", style: cr.crStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cr.crStyle = style }
            }
            IndicatorLineStyleRow(title: "MA1 样式", style: cr.ma1Style, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cr.ma1Style = style }
            }
            IndicatorLineStyleRow(title: "MA2 样式", style: cr.ma2Style, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cr.ma2Style = style }
            }
            IndicatorLineStyleRow(title: "MA3 样式", style: cr.ma3Style, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cr.ma3Style = style }
            }
        }
    }
}
