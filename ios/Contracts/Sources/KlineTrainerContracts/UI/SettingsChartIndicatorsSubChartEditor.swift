import SwiftUI

struct IndicatorLineSlotRow: View {
    let prefix: String
    let line: MovingAverageLineConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onToggle: (Bool) -> Void
    let onChangePeriod: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(IndicatorColorPalette.color(IndicatorColorPalette.slotColor(index: line.colorIndex, scheme: scheme)))
                .frame(width: 9, height: 9)

            Toggle(isOn: Binding(get: { line.isEnabled }, set: { onToggle($0) })) {
                Text("\(prefix)\(line.period)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .toggleStyle(.switch)
            .disabled(!enabled)

            Stepper(
                value: Binding(get: { line.period }, set: { onChangePeriod($0) }),
                in: ChartIndicatorConfig.periodRange
            ) {
                EmptyView()
            }
            .labelsHidden()
            .disabled(!enabled)
        }
        .padding(.vertical, 2)
    }
}

struct IndicatorIntStepperRow: View {
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    let enabled: Bool
    let onChange: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Text("\(value)")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .frame(minWidth: 32, alignment: .trailing)
            Stepper(
                title,
                value: Binding(get: { value }, set: { onChange($0) }),
                in: range
            )
            .labelsHidden()
            .disabled(!enabled)
        }
    }
}

struct SettingsChartIndicatorsSubChartEditor: View {
    let config: ChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let compact: Bool
    let onMutate: ((inout ChartIndicatorConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            slotPickerRow(
                title: "副图 1",
                selection: config.subChart1,
                onSelect: { newType in onMutate { $0.subChart1 = newType } }
            )
            slotPickerRow(
                title: "副图 2",
                selection: config.subChart2,
                onSelect: { newType in onMutate { $0.subChart2 = newType } }
            )

            Text(config.layoutRatioSummary())
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())

            let activeUnique = uniqueActiveTypes
            if !activeUnique.isEmpty {
                Divider()
                ForEach(activeUnique, id: \.self) { type in
                    subChartParamsSection(for: type)
                }
            }
        }
    }
}

private extension SettingsChartIndicatorsSubChartEditor {
    var uniqueActiveTypes: [SubChartIndicatorType] {
        var seen: Set<SubChartIndicatorType> = []
        var result: [SubChartIndicatorType] = []
        for item in [config.subChart1, config.subChart2] where item != .none {
            if seen.insert(item).inserted {
                result.append(item)
            }
        }
        return result
    }

    func slotPickerRow(
        title: String,
        selection: SubChartIndicatorType,
        onSelect: @escaping (SubChartIndicatorType) -> Void
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Picker(title, selection: Binding(get: { selection }, set: { onSelect($0) })) {
                ForEach(SubChartIndicatorType.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .disabled(!enabled)
        }
    }

    @ViewBuilder
    func subChartParamsSection(for type: SubChartIndicatorType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(type.displayName) 参数")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            subChartParamsBody(for: type)
        }
        .padding(10)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(0.45),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    @ViewBuilder
    func subChartParamsBody(for type: SubChartIndicatorType) -> some View {
        switch type {
        case .none:
            EmptyView()
        case .vol:
            volEditor
        case .macd:
            macdEditor
        case .kdj:
            kdjEditor
        case .rsi:
            rsiEditor
        case .wr:
            wrEditor
        case .atr:
            atrEditor
        case .obv:
            obvEditor
        case .cci, .dmi, .bias, .dma, .trix, .mtm, .roc, .stochRSI,
             .vr, .mfi, .cmf, .psy, .arbr, .cr, .emv:
            EmptyView()
        }
    }

    var volEditor: some View {
        ForEach(config.subChartParams.vol.maLines.indices, id: \.self) { idx in
            let line = config.subChartParams.vol.maLines[idx]
            IndicatorLineSlotRow(
                prefix: "MA",
                line: line,
                enabled: enabled,
                scheme: scheme,
                onToggle: { isOn in onMutate { $0.subChartParams.vol.maLines[idx].isEnabled = isOn } },
                onChangePeriod: { period in onMutate { $0.subChartParams.vol.maLines[idx].period = period } }
            )
        }
    }

    var macdEditor: some View {
        VStack(spacing: 6) {
            IndicatorIntStepperRow(
                title: "快线 Fast",
                value: config.subChartParams.macd.fast,
                range: 1...499,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.macd.fast = val } }
            IndicatorIntStepperRow(
                title: "慢线 Slow",
                value: config.subChartParams.macd.slow,
                range: max(2, config.subChartParams.macd.fast + 1)...500,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.macd.slow = val } }
            IndicatorIntStepperRow(
                title: "信号 Signal",
                value: config.subChartParams.macd.signal,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.macd.signal = val } }
        }
    }

    var kdjEditor: some View {
        VStack(spacing: 6) {
            IndicatorIntStepperRow(
                title: "周期 N",
                value: config.subChartParams.kdj.period,
                range: ChartIndicatorConfig.periodRange,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.kdj.period = val } }
            IndicatorIntStepperRow(
                title: "K 平滑 M1",
                value: config.subChartParams.kdj.kSmooth,
                range: 1...100,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.kdj.kSmooth = val } }
            IndicatorIntStepperRow(
                title: "D 平滑 M2",
                value: config.subChartParams.kdj.dSmooth,
                range: 1...100,
                enabled: enabled
            ) { val in onMutate { $0.subChartParams.kdj.dSmooth = val } }
        }
    }

    var rsiEditor: some View {
        ForEach(config.subChartParams.rsi.lines.indices, id: \.self) { idx in
            let line = config.subChartParams.rsi.lines[idx]
            IndicatorLineSlotRow(
                prefix: "RSI",
                line: line,
                enabled: enabled,
                scheme: scheme,
                onToggle: { isOn in onMutate { $0.subChartParams.rsi.lines[idx].isEnabled = isOn } },
                onChangePeriod: { period in onMutate { $0.subChartParams.rsi.lines[idx].period = period } }
            )
        }
    }

    var wrEditor: some View {
        ForEach(config.subChartParams.wr.lines.indices, id: \.self) { idx in
            let line = config.subChartParams.wr.lines[idx]
            IndicatorLineSlotRow(
                prefix: "WR",
                line: line,
                enabled: enabled,
                scheme: scheme,
                onToggle: { isOn in onMutate { $0.subChartParams.wr.lines[idx].isEnabled = isOn } },
                onChangePeriod: { period in onMutate { $0.subChartParams.wr.lines[idx].period = period } }
            )
        }
    }

    var atrEditor: some View {
        IndicatorIntStepperRow(
            title: "ATR 周期",
            value: config.subChartParams.atr.period,
            range: ChartIndicatorConfig.periodRange,
            enabled: enabled
        ) { val in onMutate { $0.subChartParams.atr.period = val } }
    }

    var obvEditor: some View {
        VStack(spacing: 6) {
            Toggle(isOn: Binding(
                get: { config.subChartParams.obv.maEnabled },
                set: { isOn in onMutate { $0.subChartParams.obv.maEnabled = isOn } }
            )) {
                Text("OBV 均线")
                    .font(.system(size: 13))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .disabled(!enabled)

            if config.subChartParams.obv.maEnabled {
                IndicatorIntStepperRow(
                    title: "均线周期",
                    value: config.subChartParams.obv.maPeriod,
                    range: ChartIndicatorConfig.periodRange,
                    enabled: enabled
                ) { val in onMutate { $0.subChartParams.obv.maPeriod = val } }
            }
        }
    }
}
