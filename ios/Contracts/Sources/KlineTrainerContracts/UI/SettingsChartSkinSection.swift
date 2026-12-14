// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartSkinSection.swift
// WP-A2：全局「图表主题皮肤」4 卡片选择器与入口行（从 SettingsChartStyleView 拆出以控单文件行数）。

import SwiftUI

struct SettingsChartSkinSection: View {
    let selectedSkin: AppChartSkin
    let baseScheme: AppColorScheme
    let onSelect: (AppChartSkin) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        Section(SettingsChartStyleContent.skinSectionTitle) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(AppChartSkin.allCases, id: \.self) { skin in
                    skinCard(for: skin)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func skinCard(for skin: AppChartSkin) -> some View {
        let isSelected = selectedSkin == skin
        let effective = skin.effectiveColorScheme(for: baseScheme)
        let palette = AppPalette.palette(for: effective, skin: skin)
        let accent = HomeSurfaceTheme.accentColor(for: colorScheme)

        return Button {
            onSelect(skin)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    miniPaletteSwatch(skin: skin, palette: palette)
                    Spacer(minLength: 2)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                Text(skin.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(skin.shortDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(isSelected ? 0.9 : 0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent : HomeSurfaceTheme.hairline(for: colorScheme),
                        lineWidth: isSelected ? 1.5 : 1.0
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(skin.displayName)
        .accessibilityValue(isSelected ? "已选中" : "未选中")
    }

    private func miniPaletteSwatch(skin: AppChartSkin, palette: AppPalette) -> some View {
        let bgColor: Color = skin.usesOpaqueCanvasBackground
            ? palette.background.swiftUIColor
            : (skin.effectiveColorScheme(for: baseScheme) == .dark ? Color.black : Color.white)
        let upFill = palette.skinTokens.candles.upFill.swiftUIColor
        let upStroke = palette.skinTokens.candles.upStroke.swiftUIColor
        let downFill = palette.skinTokens.candles.downFill.swiftUIColor
        let downStroke = palette.skinTokens.candles.downStroke.swiftUIColor
        let mono = skin.usesMonochromeDistinction

        return HStack(spacing: 4) {
            if mono {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(bgColor)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(upStroke, lineWidth: 1.4))
                    .frame(width: 7, height: 14)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(downFill)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(downStroke, lineWidth: 1))
                    .frame(width: 7, height: 11)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(upFill)
                    .frame(width: 7, height: 14)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(downFill)
                    .frame(width: 7, height: 11)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(bgColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.gridLine.swiftUIColor, lineWidth: 0.8)
        )
    }
}

struct SettingsChartStyleEntryRow: View {
    let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "chart.bar.xaxis",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text(SettingsChartStyleContent.entryTitle)
            Spacer()
            Text(SettingsChartStyleContent.summarySubtitle(
                candleStyle: settings.settings.candleGlyphStyle,
                subChartStyle: settings.settings.subChartBarStyle,
                chartSkin: settings.settings.chartSkin,
                copySanitizationMode: settings.settings.copySanitizationMode
            ))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }
}
