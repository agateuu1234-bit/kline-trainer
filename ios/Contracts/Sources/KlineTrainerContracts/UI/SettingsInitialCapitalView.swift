// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.6(1)

import SwiftUI

public struct SettingsInitialCapitalView: View {
    private static let presetWans = [10, 50, 100, 500]

    private let settings: SettingsStore
    private let onSaveAndResetInitialCapital: (Double) async throws -> Void
    private let onClose: (() -> Void)?
    private let onDataChanged: (() -> Void)?

    @State private var capitalInput = ""
    @State private var isSubmitting = false
    @State private var actionErrorMessage = ""
    @State private var toast = ToastState()
    @State private var didInitialize = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        settings: SettingsStore,
        onSaveAndResetInitialCapital: @escaping (Double) async throws -> Void,
        onClose: (() -> Void)? = nil,
        onDataChanged: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.onSaveAndResetInitialCapital = onSaveAndResetInitialCapital
        self.onClose = onClose
        self.onDataChanged = onDataChanged
    }

    private var validation: SettingsPanelContent.InitialCapitalValidation {
        SettingsPanelContent.validateInitialCapitalWan(capitalInput)
    }

    private var validationErrorMessage: String? {
        SettingsPanelContent.initialCapitalErrorMessage(validation)
    }

    private var validYuan: Double? {
        if case .valid(let yuan) = validation { return yuan }
        return nil
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                editorCard
                ruleExplanationCard
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("初始资金")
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
            capitalInput = SettingsPanelContent.formatInitialCapitalWan(settings.settings.initialCapital)
        }
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设定每局初始资金")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text("1 ~ 10,000 万元")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            presetTierRow

            HStack(spacing: 8) {
                TextField(SettingsPanelContent.initialCapitalPlaceholder, text: $capitalInput)
                    .textFieldStyle(.roundedBorder)
                    #if canImport(UIKit)
                    .keyboardType(.decimalPad)
                    #endif
                    .onChange(of: capitalInput) { _, _ in
                        actionErrorMessage = ""
                    }
                Text("万元")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            if let error = validationErrorMessage {
                Text(error)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            } else if !actionErrorMessage.isEmpty {
                Text(actionErrorMessage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            }

            actionButtons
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

    private var presetTierRow: some View {
        HStack(spacing: 8) {
            ForEach(Self.presetWans, id: \.self) { wan in
                let isSelected = validYuan == Double(wan) * 10_000
                Button {
                    capitalInput = "\(wan)"
                    actionErrorMessage = ""
                } label: {
                    Text("\(wan) 万")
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

    private var actionButtons: some View {
        VStack(spacing: 8) {
            Button {
                saveOnly()
            } label: {
                Text("仅保存初始资金")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        HomeSurfaceTheme.mutedBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(validYuan == nil || isSubmitting)

            Button {
                saveAndReset()
            } label: {
                Text("保存并重置当前资金")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        HomeSurfaceTheme.accentGradient(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(validYuan == nil || isSubmitting)
        }
        .padding(.top, 2)
    }

    private var ruleExplanationCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("• 仅保存初始资金：仅作下次重置开启新期时的默认本金，不改变当前进行中轮次的初始资金与当前资金。")
            Text("• 保存并重置当前资金：直接开启新轮次（0 局空期则原地更新），将当前资金恢复为新设定值并清除未完成对局，所有历史存档完整保留。")
        }
        .font(.system(size: 12))
        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func saveOnly() {
        guard let yuan = validYuan else { return }
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await settings.update { $0.initialCapital = yuan }
                actionErrorMessage = ""
                onDataChanged?()
                presentToast("已保存初始资金：\(SettingsPanelContent.formatInitialCapitalWan(yuan)) 万元")
            } catch {
                let message = "保存失败：\((error as? AppError)?.userMessage ?? "未知错误")"
                actionErrorMessage = message
                presentToast(message)
            }
        }
    }

    private func saveAndReset() {
        guard let yuan = validYuan else { return }
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await onSaveAndResetInitialCapital(yuan)
                actionErrorMessage = ""
                onDataChanged?()
                presentToast("已保存并重置资金为 \(SettingsPanelContent.formatCapitalYuan(yuan))")
            } catch {
                let message = "保存并重置失败：\((error as? AppError)?.userMessage ?? "未知错误")"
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
