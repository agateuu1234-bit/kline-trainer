import SwiftUI

/// 单条连续指标曲线样式胶囊预览（10pt 色点 + 线宽/线型样本 + 如「2号·虚」）。
struct IndicatorLineStyleCapsule: View {
    let style: IndicatorLineStyle
    let scheme: AppColorScheme

    @Environment(\.colorScheme) private var colorScheme

    private var strokeColor: Color {
        IndicatorColorPalette.color(style.resolvedColorRole.rgba(for: scheme))
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(strokeColor)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(HomeSurfaceTheme.hairlineStrong(for: colorScheme), lineWidth: 0.7))

            IndicatorLineSampleShape(lineWidth: style.lineWidth.lineWidthPt, dashStyle: style.dashStyle, color: strokeColor)
                .frame(width: 22, height: 10)

            Text("\(style.lineWidth.rawValue)号·\(style.dashStyle.shortTitle)")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(HomeSurfaceTheme.mutedBackground(for: colorScheme), in: Capsule())
        .overlay(Capsule().stroke(HomeSurfaceTheme.hairlineStrong(for: colorScheme), lineWidth: 1))
    }
}

/// 连续指标曲线样式选择器（14 标准色 + 自由色盘 + 7 档线宽 + 6 种线型）。
struct IndicatorLineStylePicker: View {
    let title: String
    let style: IndicatorLineStyle
    let scheme: AppColorScheme
    let enabled: Bool
    let onChange: (IndicatorLineStyle) -> Void

    @State private var isPresented = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            isPresented = true
        } label: {
            IndicatorLineStyleCapsule(style: style, scheme: scheme)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
        .accessibilityLabel("\(title)样式")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            popoverContent
                .presentationCompactAdaptation(.popover)
        }
    }

    private var sampleColor: Color {
        IndicatorColorPalette.color(style.resolvedColorRole.rgba(for: scheme))
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            StylePopoverHeader(title: "\(title)样式") { isPresented = false }
            lineSection("线色") {
                IndicatorColorPickerSection(
                    selectedSlotIndex: style.colorIndex,
                    customColorHex: style.customColorHex,
                    scheme: scheme,
                    onSelectSlot: { idx in
                        var updated = style
                        updated.colorIndex = idx
                        updated.customColorHex = nil
                        onChange(updated.normalized())
                    },
                    onSelectCustomHex: { hex in
                        var updated = style
                        updated.customColorHex = hex
                        onChange(updated.normalized())
                    }
                )
            }
            lineSection("线宽") { lineWidthGrid }
            lineSection("线型") { dashStyleGrid }
        }
        .padding(14)
        .frame(width: 272)
    }

    private func lineSection<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            content()
        }
    }

    private var lineWidthGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            ForEach(IndicatorLineWidth.allCases, id: \.self) { width in
                let selected = style.lineWidth == width
                Button {
                    var updated = style
                    updated.lineWidth = width
                    onChange(updated.normalized())
                } label: {
                    HStack(spacing: 6) {
                        IndicatorLineSampleShape(lineWidth: width.lineWidthPt, dashStyle: .solid, color: sampleColor)
                            .frame(width: 22, height: 10)
                        Text(width.displayTitle)
                            .font(.system(size: 11, weight: selected ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .modifier(StyleTileSelectionModifier(selected: selected))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var dashStyleGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(IndicatorLineDashStyle.allCases, id: \.self) { dash in
                let selected = style.dashStyle == dash
                Button {
                    var updated = style
                    updated.dashStyle = dash
                    onChange(updated.normalized())
                } label: {
                    VStack(spacing: 4) {
                        IndicatorLineSampleShape(lineWidth: 2.0, dashStyle: dash, color: sampleColor)
                            .frame(width: 34, height: 8)
                        Text(dash.displayTitle)
                            .font(.system(size: 11, weight: selected ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .modifier(StyleTileSelectionModifier(selected: selected))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 指标编辑页通用逐线样式设置行。
struct IndicatorLineStyleRow: View {
    let title: String
    let style: IndicatorLineStyle
    let scheme: AppColorScheme
    let enabled: Bool
    let onChange: (IndicatorLineStyle) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(
                    enabled
                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme)
                )
            Spacer()
            IndicatorLineStylePicker(title: title, style: style, scheme: scheme, enabled: enabled, onChange: onChange)
        }
    }
}

/// SAR 专用点样式选择器（多头色 + 空头色 + 4 档点径，不含线型）。
struct IndicatorPointStylePicker: View {
    let title: String
    let style: IndicatorPointStyle
    let scheme: AppColorScheme
    let enabled: Bool
    let onChange: (IndicatorPointStyle) -> Void

    @State private var isPresented = false
    @Environment(\.colorScheme) private var colorScheme

    private var bullColor: Color {
        IndicatorColorPalette.color(style.resolvedColorRole(isBullish: true).rgba(for: scheme))
    }

    private var bearColor: Color {
        IndicatorColorPalette.color(style.resolvedColorRole(isBullish: false).rgba(for: scheme))
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Button {
                isPresented = true
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(bullColor).frame(width: 9, height: 9)
                    Circle().fill(bearColor).frame(width: 9, height: 9)
                    Text(style.sizeTier.displayTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(HomeSurfaceTheme.mutedBackground(for: colorScheme), in: Capsule())
                .overlay(Capsule().stroke(HomeSurfaceTheme.hairlineStrong(for: colorScheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1.0 : 0.45)
            .popover(isPresented: $isPresented, arrowEdge: .trailing) {
                pointPopoverContent
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var pointPopoverContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                StylePopoverHeader(title: "\(title)样式") { isPresented = false }
                pointColorSection(
                    title: "多头颜色",
                    selectedIndex: style.bullishColorIndex,
                    customHex: style.bullishCustomColorHex,
                    onSelectSlot: { idx in
                        var updated = style
                        updated.bullishColorIndex = idx
                        updated.bullishCustomColorHex = nil
                        onChange(updated.normalized())
                    },
                    onSelectCustomHex: { hex in
                        var updated = style
                        updated.bullishCustomColorHex = hex
                        onChange(updated.normalized())
                    }
                )
                pointColorSection(
                    title: "空头颜色",
                    selectedIndex: style.bearishColorIndex,
                    customHex: style.bearishCustomColorHex,
                    onSelectSlot: { idx in
                        var updated = style
                        updated.bearishColorIndex = idx
                        updated.bearishCustomColorHex = nil
                        onChange(updated.normalized())
                    },
                    onSelectCustomHex: { hex in
                        var updated = style
                        updated.bearishCustomColorHex = hex
                        onChange(updated.normalized())
                    }
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text("点径大小")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    pointSizeGrid
                }
            }
            .padding(14)
        }
        .frame(width: 272)
        .frame(maxHeight: 420)
    }

    private func pointColorSection(
        title: String,
        selectedIndex: Int,
        customHex: String?,
        onSelectSlot: @escaping (Int) -> Void,
        onSelectCustomHex: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            IndicatorColorPickerSection(
                selectedSlotIndex: selectedIndex,
                customColorHex: customHex,
                scheme: scheme,
                onSelectSlot: onSelectSlot,
                onSelectCustomHex: onSelectCustomHex
            )
        }
    }

    private var pointSizeGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            ForEach(IndicatorPointSizeTier.allCases, id: \.self) { tier in
                let selected = style.sizeTier == tier
                Button {
                    var updated = style
                    updated.sizeTier = tier
                    onChange(updated.normalized())
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(bullColor)
                            .frame(width: tier.radiusPt * 2.4, height: tier.radiusPt * 2.4)
                        Text(tier.displayTitle)
                            .font(.system(size: 11.5, weight: selected ? .bold : .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .modifier(StyleTileSelectionModifier(selected: selected))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct StyleTileSelectionModifier: ViewModifier {
    let selected: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                selected ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme) : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8).stroke(
                    selected ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.hairline(for: colorScheme),
                    lineWidth: 1
                )
            )
    }
}

private struct IndicatorLineSampleShape: View {
    let lineWidth: CGFloat
    let dashStyle: IndicatorLineDashStyle
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Path { path in
                let midY = proxy.size.height * 0.5
                path.move(to: CGPoint(x: 0, y: midY))
                path.addLine(to: CGPoint(x: proxy.size.width, y: midY))
            }
            .stroke(
                color,
                style: StrokeStyle(
                    lineWidth: lineWidth,
                    lineCap: .round,
                    dash: dashStyle.dashPattern(displayScale: 2.0, lineWidthPt: lineWidth) ?? []
                )
            )
        }
    }
}

private struct StylePopoverHeader: View {
    let title: String
    let onDone: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
            Spacer()
            Button("完成", action: onDone)
                .font(.system(size: 13, weight: .semibold))
        }
    }
}
