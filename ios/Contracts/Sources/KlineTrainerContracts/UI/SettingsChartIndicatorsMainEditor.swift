import SwiftUI

/// 多槽位均线/振荡线统一编辑器（支持单线开关 + 周期直输 + 逐线样式）。
struct IndicatorSlotGroupEditor: View {
    let prefix: String
    let lines: [MovingAverageLineConfig]
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutateSlot: (Int, @escaping (inout MovingAverageLineConfig) -> Void) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(lines.indices, id: \.self) { idx in
                IndicatorLineSlotRow(
                    prefix: prefix,
                    line: lines[idx],
                    enabled: enabled,
                    scheme: scheme
                ) { mutate in
                    onMutateSlot(idx, mutate)
                }
            }
        }
    }
}

/// 单个多槽位曲线行：开关 + 样式胶囊 + 周期键盘直输。
struct IndicatorLineSlotRow: View {
    let prefix: String
    let line: MovingAverageLineConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout MovingAverageLineConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let currentEnabled = line.isEnabled
        let mutate = onMutate
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { currentEnabled },
                    set: { isOn in mutate { $0.isEnabled = isOn } }
                )) {
                    Text("\(prefix)\(line.period)")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                }
                .toggleStyle(.switch)
                .disabled(!enabled)

                IndicatorLineStylePicker(
                    title: "\(prefix)\(line.period)",
                    style: line.lineStyle,
                    scheme: scheme,
                    enabled: enabled
                ) { newStyle in
                    onMutate { $0.lineStyle = newStyle }
                }
            }

            IndicatorNumericInputRow(
                title: "周期",
                value: line.period,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { period in
                onMutate { $0.period = period }
            }
        }
        .padding(10)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(line.isEnabled ? 0.55 : 0.28),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }
}

/// 主图 13 项指标参数与样式编辑器。
struct SettingsChartIndicatorsMainEditor: View {
    let type: MainIndicatorType
    let main: MainChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout MainChartIndicatorConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch type {
        case .ma, .ema, .wma, .tema, .hma:
            maSlotEditor(for: type)
        case .boll, .bbi, .sar, .superTrend:
            channelTrendEditor(for: type)
        case .kc, .dc, .env, .vwap:
            bandVolumeEditor(for: type)
        }
    }
}

private extension SettingsChartIndicatorsMainEditor {
    @ViewBuilder
    func maSlotEditor(for mainType: MainIndicatorType) -> some View {
        switch mainType {
        case .ma:
            IndicatorSlotGroupEditor(prefix: "MA", lines: main.maLines, enabled: enabled, scheme: scheme) { idx, mutate in
                onMutate { mutate(&$0.maLines[idx]) }
            }
        case .ema:
            IndicatorSlotGroupEditor(prefix: "EMA", lines: main.emaLines, enabled: enabled, scheme: scheme) { idx, mutate in
                onMutate { mutate(&$0.emaLines[idx]) }
            }
        case .wma:
            IndicatorSlotGroupEditor(prefix: "WMA", lines: main.wmaLines, enabled: enabled, scheme: scheme) { idx, mutate in
                onMutate { mutate(&$0.wmaLines[idx]) }
            }
        case .tema:
            IndicatorSlotGroupEditor(prefix: "TEMA", lines: main.temaLines, enabled: enabled, scheme: scheme) { idx, mutate in
                onMutate { mutate(&$0.temaLines[idx]) }
            }
        case .hma:
            IndicatorSlotGroupEditor(prefix: "HMA", lines: main.hmaLines, enabled: enabled, scheme: scheme) { idx, mutate in
                onMutate { mutate(&$0.hmaLines[idx]) }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func channelTrendEditor(for mainType: MainIndicatorType) -> some View {
        switch mainType {
        case .boll:
            bollEditor
        case .bbi:
            bbiEditor
        case .sar:
            sarEditor
        case .superTrend:
            superTrendEditor
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func bandVolumeEditor(for mainType: MainIndicatorType) -> some View {
        switch mainType {
        case .kc:
            kcEditor
        case .dc:
            dcEditor
        case .env:
            envEditor
        case .vwap:
            vwapEditor
        default:
            EmptyView()
        }
    }

    var bollEditor: some View {
        VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 N", value: main.boll.period, range: BOLLConfig.periodRange, enabled: enabled) { val in
                onMutate { $0.boll.period = val }
            }
            IndicatorNumericInputRow(
                title: "标准差倍数 K",
                value: main.boll.multiplier,
                range: BOLLConfig.minMultiplier...BOLLConfig.maxMultiplier,
                step: 0.1,
                enabled: enabled
            ) { val in onMutate { $0.boll.multiplier = val } }
            Divider()
            IndicatorLineStyleRow(title: "上轨样式", style: main.boll.upperStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.boll.upperStyle = style }
            }
            IndicatorLineStyleRow(title: "中轨样式", style: main.boll.midStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.boll.midStyle = style }
            }
            IndicatorLineStyleRow(title: "下轨样式", style: main.boll.lowerStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.boll.lowerStyle = style }
            }
        }
    }

    var bbiEditor: some View {
        let range = BBIConfig.minPeriod...BBIConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "周期 1", value: main.bbi.p1, range: range, enabled: enabled) { val in
                onMutate { $0.bbi.p1 = val }
            }
            IndicatorNumericInputRow(title: "周期 2", value: main.bbi.p2, range: range, enabled: enabled) { val in
                onMutate { $0.bbi.p2 = val }
            }
            IndicatorNumericInputRow(title: "周期 3", value: main.bbi.p3, range: range, enabled: enabled) { val in
                onMutate { $0.bbi.p3 = val }
            }
            IndicatorNumericInputRow(title: "周期 4", value: main.bbi.p4, range: range, enabled: enabled) { val in
                onMutate { $0.bbi.p4 = val }
            }
            Divider()
            IndicatorLineStyleRow(title: "BBI 线样式", style: main.bbi.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.bbi.lineStyle = style }
            }
        }
    }

    var sarEditor: some View {
        VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "加速步长 AF",
                value: main.sar.afStep,
                range: SARConfig.minAFStep...SARConfig.maxAFStep,
                step: 0.005,
                enabled: enabled
            ) { val in onMutate { $0.sar.afStep = val } }
            IndicatorNumericInputRow(
                title: "最大加速 Max",
                value: main.sar.afMax,
                range: SARConfig.minAFMax...SARConfig.maxAFMax,
                step: 0.01,
                enabled: enabled
            ) { val in onMutate { $0.sar.afMax = val } }
            Divider()
            IndicatorPointStylePicker(title: "转向点样式", style: main.sar.pointStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.sar.pointStyle = style }
            }
        }
    }

    var superTrendEditor: some View {
        VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "ATR 周期",
                value: main.superTrend.atrPeriod,
                range: SuperTrendConfig.minATRPeriod...SuperTrendConfig.maxATRPeriod,
                enabled: enabled
            ) { val in onMutate { $0.superTrend.atrPeriod = val } }
            IndicatorNumericInputRow(
                title: "倍数",
                value: main.superTrend.multiplier,
                range: SuperTrendConfig.minMultiplier...SuperTrendConfig.maxMultiplier,
                step: 0.1,
                enabled: enabled
            ) { val in onMutate { $0.superTrend.multiplier = val } }
            Divider()
            IndicatorLineStyleRow(title: "多头轨样式", style: main.superTrend.upStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.superTrend.upStyle = style }
            }
            IndicatorLineStyleRow(title: "空头轨样式", style: main.superTrend.downStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.superTrend.downStyle = style }
            }
        }
    }

    var kcEditor: some View {
        let periodRange = KCConfig.minPeriod...KCConfig.maxPeriod
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(title: "EMA 周期", value: main.kc.emaPeriod, range: periodRange, enabled: enabled) { val in
                onMutate { $0.kc.emaPeriod = val }
            }
            IndicatorNumericInputRow(title: "ATR 周期", value: main.kc.atrPeriod, range: periodRange, enabled: enabled) { val in
                onMutate { $0.kc.atrPeriod = val }
            }
            IndicatorNumericInputRow(
                title: "倍数",
                value: main.kc.multiplier,
                range: KCConfig.minMultiplier...KCConfig.maxMultiplier,
                step: 0.1,
                enabled: enabled
            ) { val in onMutate { $0.kc.multiplier = val } }
            Divider()
            IndicatorLineStyleRow(title: "上轨样式", style: main.kc.upperStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.kc.upperStyle = style }
            }
            IndicatorLineStyleRow(title: "中轨样式", style: main.kc.midStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.kc.midStyle = style }
            }
            IndicatorLineStyleRow(title: "下轨样式", style: main.kc.lowerStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.kc.lowerStyle = style }
            }
        }
    }

    var dcEditor: some View {
        VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "周期 N",
                value: main.dc.period,
                range: DCConfig.minPeriod...DCConfig.maxPeriod,
                enabled: enabled
            ) { val in onMutate { $0.dc.period = val } }
            Divider()
            IndicatorLineStyleRow(title: "上轨样式", style: main.dc.upperStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.dc.upperStyle = style }
            }
            IndicatorLineStyleRow(title: "中轨样式", style: main.dc.midStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.dc.midStyle = style }
            }
            IndicatorLineStyleRow(title: "下轨样式", style: main.dc.lowerStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.dc.lowerStyle = style }
            }
        }
    }

    var envEditor: some View {
        let currentUseEMA = main.env.useEMA
        let mutate = onMutate
        return VStack(spacing: 8) {
            IndicatorNumericInputRow(
                title: "周期 N",
                value: main.env.period,
                range: ENVConfig.minPeriod...ENVConfig.maxPeriod,
                enabled: enabled
            ) { val in onMutate { $0.env.period = val } }
            IndicatorNumericInputRow(
                title: "偏离(%)",
                value: main.env.shiftPercent,
                range: ENVConfig.minShiftPercent...ENVConfig.maxShiftPercent,
                step: 0.5,
                enabled: enabled
            ) { val in onMutate { $0.env.shiftPercent = val } }
            Toggle(isOn: Binding(
                get: { currentUseEMA },
                set: { val in mutate { $0.env.useEMA = val } }
            )) {
                Text("中轨使用 EMA")
                    .font(.system(size: 13))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .disabled(!enabled)
            Divider()
            IndicatorLineStyleRow(title: "上轨样式", style: main.env.upperStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.env.upperStyle = style }
            }
            IndicatorLineStyleRow(title: "中轨样式", style: main.env.midStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.env.midStyle = style }
            }
            IndicatorLineStyleRow(title: "下轨样式", style: main.env.lowerStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.env.lowerStyle = style }
            }
        }
    }

    var vwapEditor: some View {
        let currentMode = main.vwap.mode
        let mutate = onMutate
        return VStack(alignment: .leading, spacing: 8) {
            Picker("计算模式", selection: Binding(
                get: { currentMode },
                set: { mode in mutate { $0.vwap.mode = mode } }
            )) {
                ForEach(VWAPMode.allCases, id: \.self) { mode in
                    Text(mode.displayTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)

            IndicatorNumericInputRow(
                title: "滚动周期",
                value: main.vwap.rollingPeriod,
                range: VWAPConfig.minPeriod...VWAPConfig.maxPeriod,
                enabled: enabled
            ) { val in onMutate { $0.vwap.rollingPeriod = val } }

            Text("注：日内分钟周期按交易日重置，日线及以上自动使用滚动周期")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

            Divider()
            IndicatorLineStyleRow(title: "VWAP 线样式", style: main.vwap.lineStyle, scheme: scheme, enabled: enabled) { style in
                onMutate { $0.vwap.lineStyle = style }
            }
        }
    }
}
