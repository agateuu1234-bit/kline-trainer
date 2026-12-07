import SwiftUI

/// 副图 22 项指标参数与样式编辑器（量能 + 趋势与均线差分组；其余分组见 Extra）。
struct SettingsChartIndicatorsSubChartEditor: View {
    let type: SubChartIndicatorType
    let config: ChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch IndicatorRegistry.descriptor(for: type)?.category {
        case .volumeEnergy:
            volumeEnergyEditor
        case .trendMomentum:
            trendMomentumEditor
        case .oscillator:
            SubChartOscillatorEditor(type: type, config: config, enabled: enabled, scheme: scheme, onMutate: onMutate)
        case .sentiment:
            SubChartSentimentEditor(type: type, config: config, enabled: enabled, scheme: scheme, onMutate: onMutate)
        default:
            EmptyView()
        }
    }
}

private extension SettingsChartIndicatorsSubChartEditor {
    @ViewBuilder
    var volumeEnergyEditor: some View {
        switch type {
        case .vol:
            volEditor
        case .obv:
            obvEditor
        case .vr:
            vrEditor
        case .mfi:
            mfiEditor
        case .cmf:
            cmfEditor
        case .emv:
            emvEditor
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    var trendMomentumEditor: some View {
        switch type {
        case .macd:
            macdEditor
        case .atr:
            atrEditor
        case .dmi:
            dmiEditor
        case .dma:
            dmaEditor
        case .trix:
            trixEditor
        case .mtm:
            mtmEditor
        default:
            EmptyView()
        }
    }

    var volEditor: some View {
        IndicatorSlotGroupEditor(
            prefix: "MA",
            lines: config.subChartParams.vol.maLines,
            enabled: enabled,
            scheme: scheme
        ) { idx, mutate in
            onMutate { mutate(&$0.subChartParams.vol.maLines[idx]) }
        }
    }

    var obvEditor: some View {
        let obv = config.subChartParams.obv
        let currentMAEnabled = obv.maEnabled
        let mutate = onMutate
        return VStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { currentMAEnabled },
                set: { isOn in mutate { $0.subChartParams.obv.maEnabled = isOn } }
            )) {
                Text("OBV 均线")
                    .font(.system(size: 13))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .disabled(!enabled)

            if obv.maEnabled {
                IndicatorNumericInputRow(
                    title: "均线周期",
                    value: obv.maPeriod,
                    range: ChartIndicatorConfig.periodRange,
                    enabled: enabled
                ) { val in onMutate { $0.subChartParams.obv.maPeriod = val } }
            }
            Divider()
            IndicatorLineStyleRow(title: "OBV 线样式", style: obv.obvStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.obv.obvStyle = style }
            }
            IndicatorLineStyleRow(title: "均线样式", style: obv.maStyle, scheme: scheme, enabled: enabled && obv.maEnabled) { style in
                onMutate { $0.subChartParams.obv.maStyle = style }
            }
        }
    }

    var vrEditor: some View {
        let vr = config.subChartParams.vr
        let minTwoRange = 2...ChartIndicatorConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: vr.period, range: minTwoRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.vr.period = val }
            }
            IndicatorNumericInputRow(
                title: "均线周期 M",
                value: vr.maPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in
                onMutate { $0.subChartParams.vr.maPeriod = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "VR 线样式", style: vr.vrStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.vr.vrStyle = style }
            }
            IndicatorLineStyleRow(title: "MAVR 样式", style: vr.maStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.vr.maStyle = style }
            }
        }
    }

    var mfiEditor: some View {
        let mfi = config.subChartParams.mfi
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: mfi.period, range: 2...ChartIndicatorConfig.maxPeriod, enabled: enabled) { val in
                onMutate { $0.subChartParams.mfi.period = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "MFI 线样式", style: mfi.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.mfi.lineStyle = style }
            }
        }
    }

    var cmfEditor: some View {
        let cmf = config.subChartParams.cmf
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: cmf.period, range: 2...ChartIndicatorConfig.maxPeriod, enabled: enabled) { val in
                onMutate { $0.subChartParams.cmf.period = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "CMF 线样式", style: cmf.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.cmf.lineStyle = style }
            }
        }
    }

    var emvEditor: some View {
        let emv = config.subChartParams.emv
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: emv.period, range: 2...ChartIndicatorConfig.maxPeriod, enabled: enabled) { val in
                onMutate { $0.subChartParams.emv.period = val }
            }
            IndicatorNumericInputRow(
                title: "均线周期 M",
                value: emv.maPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.emv.maPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "EMV 线样式", style: emv.emvStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.emv.emvStyle = style }
            }
            IndicatorLineStyleRow(title: "MAEMV 样式", style: emv.maStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.emv.maStyle = style }
            }
        }
    }

    var macdEditor: some View {
        let macd = config.subChartParams.macd
        let fastRange = ChartIndicatorConfig.minPeriod...499
        let slowRange = max(2, macd.fast + 1)...ChartIndicatorConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "快线 Fast", value: macd.fast, range: fastRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.macd.fast = val }
            }
            IndicatorNumericInputRow(title: "慢线 Slow", value: macd.slow, range: slowRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.macd.slow = val }
            }
            IndicatorNumericInputRow(
                title: "信号 Signal",
                value: macd.signal,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.macd.signal = val } }
            Divider()
            IndicatorLineStyleRow(title: "DIF 线样式", style: macd.difStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.macd.difStyle = style }
            }
            IndicatorLineStyleRow(title: "DEA 线样式", style: macd.deaStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.macd.deaStyle = style }
            }
        }
    }

    var atrEditor: some View {
        let atr = config.subChartParams.atr
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "ATR 周期",
                value: atr.period,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.atr.period = val } }
            Divider()
            IndicatorLineStyleRow(title: "ATR 线样式", style: atr.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.atr.lineStyle = style }
            }
        }
    }

    var dmiEditor: some View {
        let dmi = config.subChartParams.dmi
        let range = 2...ChartIndicatorConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "DI 周期", value: dmi.diPeriod, range: range, enabled: enabled) { val in
                onMutate { $0.subChartParams.dmi.diPeriod = val }
            }
            IndicatorNumericInputRow(title: "ADX 周期", value: dmi.adxPeriod, range: range, enabled: enabled) { val in
                onMutate { $0.subChartParams.dmi.adxPeriod = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "+DI 样式", style: dmi.pdiStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dmi.pdiStyle = style }
            }
            IndicatorLineStyleRow(title: "-DI 样式", style: dmi.mdiStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dmi.mdiStyle = style }
            }
            IndicatorLineStyleRow(title: "ADX 样式", style: dmi.adxStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dmi.adxStyle = style }
            }
            IndicatorLineStyleRow(title: "ADXR 样式", style: dmi.adxrStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dmi.adxrStyle = style }
            }
        }
    }

    var dmaEditor: some View {
        let dma = config.subChartParams.dma
        let shortRange = ChartIndicatorConfig.minPeriod...499
        let longRange = max(2, dma.shortPeriod + 1)...ChartIndicatorConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "短期周期", value: dma.shortPeriod, range: shortRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.dma.shortPeriod = val }
            }
            IndicatorNumericInputRow(title: "长期周期", value: dma.longPeriod, range: longRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.dma.longPeriod = val }
            }
            IndicatorNumericInputRow(
                title: "信号周期",
                value: dma.signalPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.dma.signalPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "DIF 样式", style: dma.difStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dma.difStyle = style }
            }
            IndicatorLineStyleRow(title: "AMA 样式", style: dma.amaStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.dma.amaStyle = style }
            }
        }
    }

    var trixEditor: some View {
        let trix = config.subChartParams.trix
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "周期 N",
                value: trix.period,
                range: 2...ChartIndicatorConfig.maxPeriod,
                enabled: enabled
            ) { val in
                onMutate { $0.subChartParams.trix.period = val }
            }
            IndicatorNumericInputRow(
                title: "信号周期 M",
                value: trix.signalPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.trix.signalPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "TRIX 样式", style: trix.trixStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.trix.trixStyle = style }
            }
            IndicatorLineStyleRow(title: "TRMA 样式", style: trix.trmaStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.trix.trmaStyle = style }
            }
        }
    }

    var mtmEditor: some View {
        let mtm = config.subChartParams.mtm
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: mtm.period, range: ChartIndicatorConfig.periodRange, enabled: enabled) { val in
                onMutate { $0.subChartParams.mtm.period = val }
            }
            IndicatorNumericInputRow(
                title: "均线周期 M",
                value: mtm.maPeriod,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.mtm.maPeriod = val } }
            Divider()
            IndicatorLineStyleRow(title: "MTM 样式", style: mtm.mtmStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.mtm.mtmStyle = style }
            }
            IndicatorLineStyleRow(title: "MAMTM 样式", style: mtm.maStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.subChartParams.mtm.maStyle = style }
            }
        }
    }
}
