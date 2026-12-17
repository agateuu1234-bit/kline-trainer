// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift
// WP-A9：设置页「仓位快捷档」入口行与 1~5 档编辑器视图。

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

public struct SettingsPositionPresetsView: View {
    private struct EditablePresetRow: Identifiable, Equatable {
        let id: UUID
        var kind: TradePositionPresetKind
        var inputText: String
    }

    private let settings: SettingsStore
    private let controller: PositionPresetsEditorController

    @State private var rows: [EditablePresetRow] = []
    @State private var didInitialize = false
    @State private var toast = ToastState()
    @Environment(\.colorScheme) private var colorScheme

    public init(settings: SettingsStore) {
        self.settings = settings
        self.controller = PositionPresetsEditorController.shared(for: settings)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let loadError = settings.loadError {
                    readOnlyBanner(message: loadError.userMessage)
                }
                previewCard
                editorCard
                actionButtons
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("仓位快捷档")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toastOverlay(toast.message)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            controller.onAppear()
            syncRowsFromControllerDraft()
            if let pending = controller.consumePendingFailure() {
                presentToast(pending)
            }
        }
        .onDisappear {
            didInitialize = false
        }
        .onChange(of: settings.settings.positionPresetsConfig) { _, latest in
            controller.syncFromStore(latest)
        }
        .onChange(of: controller.syncSequence) { _, _ in
            syncRowsFromControllerDraft()
        }
        .onChange(of: controller.failureSequence) { _, _ in
            if let pending = controller.consumePendingFailure() {
                presentToast(pending)
            }
        }
    }
}

private extension SettingsPositionPresetsView {
    var activeChartSkin: AppChartSkin {
        settings.settings.chartSkin
    }

    var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(
            skin: activeChartSkin,
            mode: settings.settings.copySanitizationMode
        )
    }

    var effectiveScheme: AppColorScheme {
        let base = resolveColorScheme(
            displayMode: settings.settings.displayMode,
            traitIsDark: colorScheme == .dark
        )
        return activeChartSkin.effectiveColorScheme(for: base)
    }

    var alertTintColor: Color {
        if activeChartSkin == .normal {
            return HomeSurfaceTheme.profitColor(for: colorScheme)
        }
        return AppPalette.palette(for: effectiveScheme, skin: activeChartSkin)
            .skinTokens.chrome.destructiveActionTint.swiftUIColor
    }

    var parsedValidPresets: [TradePositionPreset]? {
        var result: [TradePositionPreset] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            guard case .valid(let preset) = SettingsPanelContent.validatePositionPresetInput(
                row.inputText,
                kind: row.kind
            ) else {
                return nil
            }
            result.append(preset)
        }
        return result
    }

    var duplicateOrListValidationError: String? {
        guard let presets = parsedValidPresets else { return nil }
        return SettingsPanelContent.validatePositionPresetsDraft(presets)
    }

    var canSave: Bool {
        !controller.isInteractionDisabled
            && parsedValidPresets != nil
            && duplicateOrListValidationError == nil
    }

    var previewPresets: [TradePositionPreset] {
        parsedValidPresets ?? controller.draft.presets
    }

    var previewCard: some View {
        let usesDefaultFraction = TradePositionPresetsConfig(presets: previewPresets) == .default
        return cardContainer {
            HStack {
                Text("买卖框快捷档预览")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text(SettingsPanelContent.positionPresetsSummary(
                    for: TradePositionPresetsConfig(presets: previewPresets)
                ))
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(previewPresets.enumerated()), id: \.offset) { _, preset in
                        Text(sanitizer.positionPresetLabel(
                            preset,
                            isBuy: true,
                            usesDefaultFractionLabels: usesDefaultFraction
                        ))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                        .background(
                            HomeSurfaceTheme.mutedBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                }
            }
        }
    }

    var editorCard: some View {
        cardContainer(spacing: 12) {
            HStack {
                Text("快捷档列表（1~5 档）")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text("\(rows.count)/\(TradePositionPresetsConfig.maxCount) 档")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                presetRowEditor(index: index, row: row)
                if index < rows.count - 1 {
                    Divider()
                }
            }

            if rows.count < TradePositionPresetsConfig.maxCount {
                Button {
                    addRow()
                } label: {
                    Label("添加快捷档", systemImage: "plus.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .background(
                            HomeSurfaceTheme.accentSoftBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(controller.isInteractionDisabled)
            }

            if let listError = duplicateOrListValidationError ?? controller.errorMessage {
                Text(listError)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(alertTintColor)
            }
        }
    }

    func cardContainer<Content: View>(
        spacing: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.cardBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    private func presetRowEditor(index: Int, row: EditablePresetRow) -> some View {
        let validation = SettingsPanelContent.validatePositionPresetInput(row.inputText, kind: row.kind)
        let rowError = SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: row.kind)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("第 \(index + 1) 档")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

                Spacer(minLength: 8)

                Picker("第 \(index + 1) 档类型", selection: kindBinding(for: row.id)) {
                    Text(kindTitle(.ratio)).lineLimit(1).tag(TradePositionPresetKind.ratio)
                    Text(kindTitle(.amount)).lineLimit(1).tag(TradePositionPresetKind.amount)
                    Text(kindTitle(.shares)).lineLimit(1).tag(TradePositionPresetKind.shares)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("第 \(index + 1) 档类型")
                .disabled(controller.isInteractionDisabled)

                if rows.count > TradePositionPresetsConfig.minCount {
                    Button {
                        removeRow(id: row.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(alertTintColor.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除第 \(index + 1) 档")
                    .disabled(controller.isInteractionDisabled)
                }
            }

            HStack(spacing: 8) {
                TextField(placeholder(for: row.kind), text: textBinding(for: row.id))
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .accessibilityLabel("第 \(index + 1) 档数值")
                    #if canImport(UIKit)
                    .keyboardType(.numberPad)
                    #endif
                    .disabled(controller.isInteractionDisabled)

                if let unit = unitSuffix(for: row.kind) {
                    Text(unit)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }

            if let rowError = sanitizedRowError(rowError) {
                Text(rowError)
                    .font(.system(size: 11.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(alertTintColor)
            }
        }
    }

    var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                _ = controller.submit()
            } label: {
                Text(controller.isSubmitting ? "正在保存…" : "保存快捷档")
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
            .disabled(!canSave)

            Button {
                _ = controller.resetToDefault()
            } label: {
                Text("恢复默认 5 档")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        HomeSurfaceTheme.mutedBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(controller.isInteractionDisabled)
        }
    }

    func readOnlyBanner(message: String) -> some View {
        Text("配置异常，暂为只读预览：\(message)")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(alertTintColor)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                HomeSurfaceTheme.mutedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }

    func kindBinding(for rowID: UUID) -> Binding<TradePositionPresetKind> {
        Binding(
            get: { rows.first(where: { $0.id == rowID })?.kind ?? .ratio },
            set: { newKind in
                guard !controller.isInteractionDisabled,
                      let idx = rows.firstIndex(where: { $0.id == rowID }),
                      rows[idx].kind != newKind else { return }
                controller.clearError()
                rows[idx].kind = newKind
                rows[idx].inputText = Self.defaultInputText(for: newKind)
                pushValidRowsToController()
            }
        )
    }

    func textBinding(for rowID: UUID) -> Binding<String> {
        Binding(
            get: { rows.first(where: { $0.id == rowID })?.inputText ?? "" },
            set: { newText in
                guard !controller.isInteractionDisabled,
                      let idx = rows.firstIndex(where: { $0.id == rowID }),
                      rows[idx].inputText != newText else { return }
                controller.clearError()
                rows[idx].inputText = newText
                pushValidRowsToController()
            }
        )
    }

    func addRow() {
        guard !controller.isInteractionDisabled,
              rows.count < TradePositionPresetsConfig.maxCount else { return }
        controller.clearError()
        let existing = Set(parsedValidPresets ?? [])
        let candidates: [TradePositionPreset] = [
            .ratio(0.25), .ratio(0.5), .amount(50_000), .shares(500), .ratio(0.1), .ratio(0.75)
        ]
        let nextPreset = candidates.first(where: { !existing.contains($0) }) ?? .ratio(0.15)
        rows.append(Self.makeRow(from: nextPreset))
        pushValidRowsToController()
    }

    func removeRow(id: UUID) {
        guard !controller.isInteractionDisabled,
              rows.count > TradePositionPresetsConfig.minCount else { return }
        controller.clearError()
        rows.removeAll { $0.id == id }
        pushValidRowsToController()
    }

    func pushValidRowsToController() {
        guard let presets = parsedValidPresets else { return }
        controller.replaceDraft(TradePositionPresetsConfig(presets: presets))
    }

    func syncRowsFromControllerDraft() {
        rows = controller.draft.presets.map(Self.makeRow(from:))
    }

    func kindTitle(_ kind: TradePositionPresetKind) -> String {
        switch kind {
        case .ratio: return "比例"
        case .amount: return sanitizer.usesNeutralTerms ? "定额" : "金额"
        case .shares: return sanitizer.usesNeutralTerms ? "份数" : "股数"
        }
    }

    func unitSuffix(for kind: TradePositionPresetKind) -> String? {
        switch kind {
        case .ratio: return "%"
        case .amount: return sanitizer.usesNeutralTerms ? nil : "元"
        case .shares: return sanitizer.usesNeutralTerms ? "份" : "股"
        }
    }

    func placeholder(for kind: TradePositionPresetKind) -> String {
        switch kind {
        case .ratio: return "1~100"
        case .amount: return "100~100000000"
        case .shares: return "100 整手"
        }
    }

    func sanitizedRowError(_ message: String?) -> String? {
        guard let message, sanitizer.usesNeutralTerms else { return message }
        return message
            .replacingOccurrences(of: "股数", with: "份数")
            .replacingOccurrences(of: "股", with: "份")
            .replacingOccurrences(of: "金额", with: "定额")
            .replacingOccurrences(of: " 元", with: "")
            .replacingOccurrences(of: "元", with: "")
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }

    private static func makeRow(from preset: TradePositionPreset) -> EditablePresetRow {
        let kind: TradePositionPresetKind
        switch preset {
        case .ratio: kind = .ratio
        case .amount: kind = .amount
        case .shares: kind = .shares
        }
        return EditablePresetRow(
            id: UUID(),
            kind: kind,
            inputText: SettingsPanelContent.formatPositionPresetInput(preset)
        )
    }

    static func defaultInputText(for kind: TradePositionPresetKind) -> String {
        switch kind {
        case .ratio: return "20"
        case .amount: return "10000"
        case .shares: return "100"
        }
    }
}
