import SwiftUI

/// 指标参数管理专页右侧详情面板（头部开关/槽位 + 单指标恢复默认 + 参数样式 + 指标说明卡）。
struct SettingsChartIndicatorsDetailView: View {
    let descriptor: IndicatorDescriptor
    let config: ChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void
    let onNotify: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerCard
                paramsCard
                summaryCard
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private extension SettingsChartIndicatorsDetailView {
    var headerCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(descriptor.category.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())

                        Text(descriptor.displayName)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    }

                    Spacer(minLength: 6)

                    Button("恢复默认") {
                        resetSingleIndicator()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!enabled)
                }

                headerControls
            }
        }
    }

    @ViewBuilder
    var headerControls: some View {
        switch descriptor.id {
        case .main(let mainType):
            mainHeaderControls(for: mainType)
        case .subChart(let subType):
            subChartHeaderControls(for: subType)
        }
    }

    func mainHeaderControls(for mainType: MainIndicatorType) -> some View {
        let currentEnabled = config.main.isMainEnabled(mainType)
        let mutate = onMutate
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { currentEnabled },
                set: { isOn in mutate { $0.main.setMainEnabled(mainType, isOn) } }
            )) {
                Text("启用主图叠加")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .disabled(!enabled)

            if config.main.nakedMode {
                Text("当前已开启「纯裸 K 模式」：可预设参数与样式，关闭裸 K 后显示")
                    .font(.system(size: 11))
                    .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
            }
        }
    }

    func subChartHeaderControls(for subType: SubChartIndicatorType) -> some View {
        let slots = ChartIndicatorConfig.normalizeSubChartSlots(config.subChartSlots)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(0..<2, id: \.self) { idx in
                    let active = slots[idx].items.contains(subType)
                    slotToggleButton(title: "加入副图 \(idx + 1)", active: active) {
                        onMutate { $0.toggleSubChartItem(subType, inSlot: idx) }
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(2..<4, id: \.self) { idx in
                    let active = slots[idx].items.contains(subType)
                    slotToggleButton(title: "加入副图 \(idx + 1)", active: active) {
                        onMutate { $0.toggleSubChartItem(subType, inSlot: idx) }
                    }
                }
            }

            Text(config.layoutRatioSummary())
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text("第 3、4 副图仅在竖屏单屏及大屏下显示")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
        }
    }

    func slotToggleButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(
                active
                    ? HomeSurfaceTheme.accentColor(for: colorScheme)
                    : HomeSurfaceTheme.primaryText(for: colorScheme)
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                active
                    ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                    : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(
                    active
                        ? HomeSurfaceTheme.accentColor(for: colorScheme)
                        : HomeSurfaceTheme.hairline(for: colorScheme),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    var paramsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                Text("参数与样式")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))

                switch descriptor.id {
                case .main(let mainType):
                    SettingsChartIndicatorsMainEditor(
                        type: mainType,
                        main: config.main,
                        enabled: enabled,
                        scheme: scheme
                    ) { mutateMain in
                        onMutate { $0.main = $0.main.mutated(by: mutateMain) }
                    }
                case .subChart(let subType):
                    SettingsChartIndicatorsSubChartEditor(
                        type: subType,
                        config: config,
                        enabled: enabled,
                        scheme: scheme,
                        onMutate: onMutate
                    )
                }
            }
        }
    }

    var summaryCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    Text("指标说明 / 公式含义")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                }

                Text(descriptor.summary)
                    .font(.system(size: 12.5))
                    .lineSpacing(3)
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
            )
    }

    func resetSingleIndicator() {
        switch descriptor.id {
        case .main(let mainType):
            onMutate { $0.resetMainIndicator(mainType) }
        case .subChart(let subType):
            onMutate { $0.resetSubChartIndicator(subType) }
        }
        onNotify("已恢复「\(descriptor.shortTitle)」默认设置")
    }
}
