// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCopySanitizationSection.swift
// WP-A3：全局「界面术语风格」双档选择卡片（复用于全局设置页与局内快捷外观弹窗）。

import SwiftUI

struct SettingsCopySanitizationSection: View {
    let selectedMode: CopySanitizationMode
    let selectedSkin: AppChartSkin
    var isCompact: Bool = false
    let onSelect: (CopySanitizationMode) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
            HStack(spacing: 8) {
                ForEach(CopySanitizationMode.allCases, id: \.self) { mode in
                    modeCard(for: mode)
                }
            }

            if selectedSkin == .normal {
                hintRow(
                    icon: "info.circle",
                    text: selectedMode == .neutralTerms
                        ? "已预设统计术语，\(CopySanitizationMode.normalSkinInactiveHint)"
                        : CopySanitizationMode.normalSkinInactiveHint
                )
            } else {
                let sanitizer = DisplayTextSanitizer(skin: selectedSkin, mode: selectedMode)
                hintRow(
                    icon: selectedMode == .neutralTerms ? "checkmark.seal" : "textformat",
                    text: "预览术语：\(sanitizer.settingsPreviewBadgeSummary)"
                )
            }
        }
    }

    private func modeCard(for mode: CopySanitizationMode) -> some View {
        let isSelected = selectedMode == mode
        let accent = HomeSurfaceTheme.accentColor(for: colorScheme)

        return Button {
            onSelect(mode)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(isCompact ? mode.shortName : mode.displayName)
                        .font((isCompact ? Font.caption : Font.subheadline).weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                if !isCompact {
                    Text(mode.shortDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(isCompact ? 8 : 10)
            .frame(maxWidth: .infinity, minHeight: isCompact ? 42 : 70, alignment: .topLeading)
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
        .accessibilityLabel(mode.displayName)
        .accessibilityValue(isSelected ? "已选中" : "未选中")
    }

    private func hintRow(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
    }
}
