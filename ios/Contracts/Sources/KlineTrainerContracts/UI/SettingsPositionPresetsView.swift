// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift
// WP-A9：设置页「仓位快捷档」1~5 档编辑器视图。

import SwiftUI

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
    @State private var showResetConfirmation = false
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
                    statusBannerLabel(
                        "配置异常，暂为只读预览：\(loadError.userMessage)",
                        foreground: alertTintColor,
                        background: HomeSurfaceTheme.mutedBackground(for: colorScheme)
                    )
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
        .alert("确认恢复默认 5 档？", isPresented: $showResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认恢复默认", role: activeChartSkin == .normal ? .destructive : nil) {
                _ = controller.resetToDefault()
            }
        } message: {
            Text("确认后将立即恢复并保存为系统默认 5 档，当前自定义快捷档将被覆盖。")
        }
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

    var alertTintColor: Color {
        if activeChartSkin == .normal {
            return HomeSurfaceTheme.profitColor(for: colorScheme)
        }
        let base = resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)
        let scheme = activeChartSkin.effectiveColorScheme(for: base)
        return AppPalette.palette(for: scheme, skin: activeChartSkin).skinTokens.chrome.destructiveActionTint.swiftUIColor
    }

    var parsedValidPresets: [TradePositionPreset]? {
        let parsed = rows.compactMap { row -> TradePositionPreset? in
            if case .valid(let preset) = SettingsPanelContent.validatePositionPresetInput(
                row.inputText, kind: row.kind
            ) { return preset }
            return nil
        }
        return parsed.count == rows.count ? parsed : nil
    }

    var duplicateOrListValidationError: String? {
        guard let presets = parsedValidPresets else { return nil }
        return SettingsPanelContent.validatePositionPresetsDraft(presets)
    }

    var canSave: Bool {
        !controller.isInteractionDisabled && validPreviewConfig != nil
    }

    var hasUnsavedValidChanges: Bool {
        guard settings.loadError == nil, !controller.isSubmitting, let validConfig = validPreviewConfig else {
            return false
        }
        return validConfig != settings.settings.positionPresetsConfig
    }

    var validPreviewConfig: TradePositionPresetsConfig? {
        guard let presets = parsedValidPresets,
              duplicateOrListValidationError == nil else {
            return nil
        }
        return TradePositionPresetsConfig(presets: presets)
    }

    var previewCard: some View {
        let validConfig = validPreviewConfig
        let summaryText = validConfig.map(SettingsPanelContent.positionPresetsSummary(for:)) ?? "待修正"
        let feedbackText = duplicateOrListValidationError != nil
            ? "存在重复快捷档，请调整为不同档位"
            : "存在未完成或无效档位，请修正下方提示项"
        return cardContainer {
            HStack {
                Text(sanitizer.usesNeutralTerms ? "快捷档预览" : "买卖框快捷档预览")
                    .font(.system(size: 13.5, weight: .bold))
                    .lineLimit(1)
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer(minLength: 8)
                Text(summaryText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(validConfig == nil ? alertTintColor : HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            if let validConfig {
                let usesDefaultFraction = validConfig == .default
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(validConfig.presets.enumerated()), id: \.offset) { _, preset in
                            Text(sanitizer.positionPresetLabel(
                                preset, isBuy: true, usesDefaultFractionLabels: usesDefaultFraction
                            ))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            .background(
                                HomeSurfaceTheme.mutedBackground(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                    }
                }
            } else {
                Text(feedbackText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 28, alignment: .leading)
                    .foregroundStyle(alertTintColor)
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
                    .fixedSize(horizontal: false, vertical: true)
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

                let kindSelection = rowBinding(for: row.id, \.kind, default: .ratio) { item in
                    item.inputText = Self.defaultInputText(for: item.kind)
                }
                Picker("第 \(index + 1) 档类型", selection: kindSelection) {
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
                TextField(placeholder(for: row.kind), text: rowBinding(for: row.id, \.inputText, default: ""))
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
        let unsavedTemplate = "尚未保存：当前修改未生效，可先收起键盘再点保存"
        let activeText = hasUnsavedValidChanges
            ? unsavedTemplate
            : (controller.isSubmitting ? "正在保存设置，请稍候…" : "支持自定义 1~5 档，修改后请点击下方保存")
        return VStack(spacing: 10) {
            ZStack(alignment: .leading) {
                statusBannerLabel(unsavedTemplate, foreground: .clear, background: .clear)
                    .hidden()
                    .accessibilityHidden(true)

                statusBannerLabel(
                    activeText,
                    foreground: hasUnsavedValidChanges
                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme),
                    background: hasUnsavedValidChanges
                        ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                        : HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(0.6)
                )
            }

            Button { _ = controller.submit() } label: {
                Text(controller.isSubmitting ? "正在保存…" : "保存快捷档")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(
                        HomeSurfaceTheme.accentGradient(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canSave)

            Button { showResetConfirmation = true } label: {
                Text("恢复默认 5 档")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(
                        HomeSurfaceTheme.mutedBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(controller.isInteractionDisabled)
        }
    }

    func statusBannerLabel(_ text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(foreground)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rowBinding<Value: Equatable>(
        for rowID: UUID,
        _ keyPath: WritableKeyPath<EditablePresetRow, Value>,
        default fallback: Value,
        afterSet: ((inout EditablePresetRow) -> Void)? = nil
    ) -> Binding<Value> {
        Binding(
            get: { rows.first(where: { $0.id == rowID })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard !controller.isInteractionDisabled,
                      let idx = rows.firstIndex(where: { $0.id == rowID }),
                      rows[idx][keyPath: keyPath] != newValue else { return }
                controller.clearError()
                rows[idx][keyPath: keyPath] = newValue
                afterSet?(&rows[idx])
                pushValidRowsToController()
            }
        )
    }

    func addRow() {
        guard !controller.isInteractionDisabled, rows.count < TradePositionPresetsConfig.maxCount else { return }
        controller.clearError()
        let existing = Set(parsedValidPresets ?? [])
        let candidates: [TradePositionPreset] = [.ratio(0.25), .ratio(0.5), .amount(50_000), .shares(500), .ratio(0.1), .ratio(0.75)]
        rows.append(Self.makeRow(from: candidates.first { !existing.contains($0) } ?? .ratio(0.15)))
        pushValidRowsToController()
    }

    func removeRow(id: UUID) {
        guard !controller.isInteractionDisabled, rows.count > TradePositionPresetsConfig.minCount else { return }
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
        case .ratio: "比例"
        case .amount: sanitizer.usesNeutralTerms ? "定额" : "金额"
        case .shares: sanitizer.usesNeutralTerms ? "份数" : "股数"
        }
    }

    func unitSuffix(for kind: TradePositionPresetKind) -> String? {
        switch kind {
        case .ratio: "%"
        case .amount: sanitizer.usesNeutralTerms ? nil : "元"
        case .shares: sanitizer.usesNeutralTerms ? "份" : "股"
        }
    }

    func placeholder(for kind: TradePositionPresetKind) -> String {
        switch kind {
        case .ratio: "1~100"
        case .amount: "100~100000000"
        case .shares: "100 整手"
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
        let kind: TradePositionPresetKind = switch preset {
        case .ratio: .ratio
        case .amount: .amount
        case .shares: .shares
        }
        return EditablePresetRow(id: UUID(), kind: kind, inputText: SettingsPanelContent.formatPositionPresetInput(preset))
    }

    static func defaultInputText(for kind: TradePositionPresetKind) -> String {
        switch kind {
        case .ratio: "20"
        case .amount: "10000"
        case .shares: "100"
        }
    }
}
