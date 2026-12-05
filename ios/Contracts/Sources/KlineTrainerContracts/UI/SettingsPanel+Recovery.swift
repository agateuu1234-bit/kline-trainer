// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel+Recovery.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.1.4 & §5.2.7

import SwiftUI

struct SettingsPanelRecoverySection: View {
    let hasSettingsError: Bool
    let epochCorruptionMessage: String?
    let recoveryMessage: String
    let isRecovering: Bool
    let onRetry: () -> Void
    let onRepair: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var hasAnyIssue: Bool {
        hasSettingsError || epochCorruptionMessage != nil
    }

    private var statusTitle: String {
        if hasSettingsError { return "配置待恢复" }
        if epochCorruptionMessage != nil { return "轮次待修复" }
        return "正常"
    }

    var body: some View {
        Section("系统与状态") {
            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: hasAnyIssue ? "exclamationmark.shield" : "checkmark.shield",
                    color: hasAnyIssue
                        ? HomeSurfaceTheme.profitColor(for: colorScheme)
                        : HomeSurfaceTheme.lossColor(for: colorScheme)
                )
                Text("本地数据完整性")
                Spacer()
                Text(statusTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(
                        hasAnyIssue
                            ? HomeSurfaceTheme.profitColor(for: colorScheme)
                            : HomeSurfaceTheme.lossColor(for: colorScheme)
                    )
            }

            if hasSettingsError {
                settingsRecoveryControls
            } else if let epochMsg = epochCorruptionMessage {
                epochRecoveryControls(message: epochMsg)
            }

            HStack(spacing: 10) {
                SettingsRowBadge(systemName: "info.circle", color: .gray)
                Text("契约与数据版本")
                Spacer()
                Text("Contract \(CONTRACT_VERSION) · Schema v\(TRAINING_SET_SCHEMA_VERSION)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var settingsRecoveryControls: some View {
        Button(action: onRetry) {
            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: "arrow.clockwise",
                    color: HomeSurfaceTheme.warningColor(for: colorScheme)
                )
                Text("重试读取设置")
            }
        }
        .disabled(isRecovering)

        if !recoveryMessage.isEmpty {
            Text(recoveryMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            Button(role: .destructive, action: onRepair) {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "trash",
                        color: HomeSurfaceTheme.profitColor(for: colorScheme)
                    )
                    Text("恢复为默认设置")
                }
            }
            .disabled(isRecovering)
        }
    }

    @ViewBuilder
    private func epochRecoveryControls(message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

        Button(action: onRetry) {
            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: "arrow.clockwise",
                    color: HomeSurfaceTheme.warningColor(for: colorScheme)
                )
                Text("重试读取账本")
            }
        }
        .disabled(isRecovering)

        if !recoveryMessage.isEmpty {
            Text(recoveryMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Button(role: .destructive, action: onRepair) {
            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: "wrench.and.screwdriver",
                    color: HomeSurfaceTheme.profitColor(for: colorScheme)
                )
                Text("修复活跃轮次（保留偏好与服务器配置）")
            }
        }
        .disabled(isRecovering)
    }
}

struct SettingsRowBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
