// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsEntryRow.swift
// WP-A9：设置页「仓位快捷档」入口行。

import SwiftUI

struct SettingsPositionPresetsEntryRow: View {
    let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "slider.horizontal.3",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text("仓位快捷档")
            Spacer()
            Text(SettingsPanelContent.positionPresetsSummary(for: settings.settings.positionPresetsConfig))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
