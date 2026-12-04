// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCommissionView.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.6(2)

import SwiftUI

public struct SettingsCommissionView: View {
    private static let presets: [(label: String, value: String)] = [
        ("万1", "1.000"),
        ("万1.5", "1.500"),
        ("万2.5", "2.500"),
        ("万3", "3.000")
    ]

    private let settings: SettingsStore
    private let onClose: (() -> Void)?
    private let onDataChanged: (() -> Void)?

    @State private var rateInput = ""
    @State private var minCommissionEnabled = true
    @State private var isSubmitting = false
    @State private var actionErrorMessage = ""
    @State private var toast = ToastState()
    @State private var didInitialize = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        settings: SettingsStore,
        onClose: (() -> Void)? = nil,
        onDataChanged: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.onClose = onClose
        self.onDataChanged = onDataChanged
    }

    private var parsedDecimalRate: Double? {
        SettingsPanelContent.parseCommissionUIInput(rateInput)
    }

    private var preview: SettingsPanelContent.CommissionPreview {
        SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: rateInput,
            fallbackRate: settings.settings.commissionRate,
            minCommissionEnabled: minCommissionEnabled
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                commissionEditorCard
                previewCard
                saveButton
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("佣金与免 5")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    if let onClose { onClose() } else { dismiss() }
                }
            }
        }
        .toastOverlay(toast.message)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            rateInput = SettingsPanelContent.formatCommissionUIInput(settings.settings.commissionRate)
            minCommissionEnabled = settings.settings.minCommissionEnabled
        }
    }

    private var commissionEditorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("佣金费率（万分之一）")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text("支持 3 位小数")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            presetRateButtons

            HStack(spacing: 8) {
                TextField("如 1.000", text: $rateInput)
                    .textFieldStyle(.roundedBorder)
                    #if canImport(UIKit)
                    .keyboardType(.decimalPad)
                    #endif
                    .onChange(of: rateInput) { _, _ in
                        actionErrorMessage = ""
                    }
                Text("万分之一")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            if parsedDecimalRate == nil {
                Text("请输入有效的非负数字（万分之一，如 1.000）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            } else if !actionErrorMessage.isEmpty {
                Text(actionErrorMessage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Toggle("最低 5 元佣金", isOn: $minCommissionEnabled)
                    .font(.system(size: 14, weight: .semibold))
                Text("开启=单笔不足 5 元收 5 元；关闭=免 5")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
        }
        .padding(16)
        .background(
            HomeSurfaceTheme.cardBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    private var presetRateButtons: some View {
        HStack(spacing: 8) {
            ForEach(Self.presets, id: \.value) { preset in
                let formattedCurrent = String(
                    format: "%.3f",
                    locale: Locale(identifier: "en_US_POSIX"),
                    preview.effectiveRateTenThousandth
                )
                let isSelected = parsedDecimalRate != nil && formattedCurrent == preset.value
                Button {
                    rateInput = preset.value
                    actionErrorMessage = ""
                } label: {
                    Text(preset.label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(
                            isSelected ? .white : HomeSurfaceTheme.primaryText(for: colorScheme)
                        )
                        .background(
                            isSelected
                                ? HomeSurfaceTheme.accentColor(for: colorScheme)
                                : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var previewCard: some View {
        let rateFormatted = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            preview.effectiveRateTenThousandth
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text("实时佣金试算预览")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))

            Text("单笔成交 ¥10,000（按万 \(rateFormatted)）：")
                .font(.system(size: 12.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("预计收取佣金：")
                    .font(.system(size: 13))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(preview.estimatedFeeText)
                    .font(.system(size: 16, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(preview.ruleHintText)
                    .font(.system(size: 12))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.accentSoftBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.accentColor(for: colorScheme).opacity(0.25), lineWidth: 1)
        )
    }

    private var saveButton: some View {
        Button {
            saveCommission()
        } label: {
            Text("保存佣金设置")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    HomeSurfaceTheme.accentGradient(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(parsedDecimalRate == nil || isSubmitting)
    }

    private func saveCommission() {
        guard let rate = parsedDecimalRate else { return }
        let enabled = minCommissionEnabled
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await settings.update {
                    $0.commissionRate = rate
                    $0.minCommissionEnabled = enabled
                }
                actionErrorMessage = ""
                onDataChanged?()
                presentToast("已保存佣金设置")
            } catch {
                let message = "保存失败：\((error as? AppError)?.userMessage ?? "未知错误")"
                actionErrorMessage = message
                presentToast(message)
            }
        }
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
