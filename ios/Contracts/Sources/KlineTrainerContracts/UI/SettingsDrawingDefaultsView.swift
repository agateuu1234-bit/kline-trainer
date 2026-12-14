// SettingsDrawingDefaultsView.swift
// 主页设置 -> 「画线设置」二级页与入口行（轨道 B P6，Spec §5.3）。
import SwiftUI

struct SettingsDrawingDefaultsEntryRow: View {
    let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "pencil.and.ruler",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text("画线设置")
            Spacer()
            Text(settings.settings.drawingGlobalDefaults.settingsRowSummary())
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

public struct SettingsDrawingDefaultsView: View {
    private let settings: SettingsStore

    @State private var selectedTool: DrawingToolType = .horizontal
    @State private var draftDefaults: DrawingGlobalDefaults = .default
    @State private var persistGeneration: UInt64 = 0
    @State private var debounceTask: Task<Void, Never>?
    @State private var lastDispatchedSnapshot: DrawingGlobalDefaults?
    @State private var showResetConfirmation: Bool = false
    @State private var toast = ToastState()
    @Environment(\.colorScheme) private var colorScheme

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                drawingParametersCard
                snapAndLoupeCard
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("画线设置")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("恢复默认") {
                    showResetConfirmation = true
                }
                .disabled(settings.loadError != nil)
            }
        }
        .confirmationDialog(
            "恢复默认画线设置",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("仅恢复「\(selectedToolName)」默认") {
                resetCurrentToolDefaults()
            }
            Button("恢复全部画线默认（含连续画线、吸附与倍率）", role: .destructive) {
                resetAllDefaults()
            }
            Button("取消", role: .cancel) {}
        }
        .toastOverlay(toast.message)
        .onAppear {
            draftDefaults = settings.settings.drawingGlobalDefaults.normalized()
        }
        .onChange(of: settings.settings.drawingGlobalDefaults) { _, newValue in
            let normalizedNew = newValue.normalized()
            if normalizedNew == lastDispatchedSnapshot {
                return
            }
            debounceTask?.cancel()
            debounceTask = nil
            persistGeneration &+= 1
            lastDispatchedSnapshot = nil
            draftDefaults = normalizedNew
        }
        .onDisappear {
            flushPendingDraftOnDisappear()
        }
    }
}

private extension SettingsDrawingDefaultsView {
    var selectedToolName: String {
        DrawingGlobalDefaults.toolDisplayName(for: selectedTool)
    }

    var activeChartSkin: AppChartSkin {
        settings.settings.chartSkin
    }

    var effectiveScheme: AppColorScheme {
        let baseScheme = resolveColorScheme(
            displayMode: settings.settings.displayMode,
            traitIsDark: colorScheme == .dark
        )
        return activeChartSkin.effectiveColorScheme(for: baseScheme)
    }

    var isEditingEnabled: Bool {
        settings.loadError == nil
    }

    var activePalette: AppPalette {
        AppPalette.palette(for: effectiveScheme, skin: activeChartSkin)
    }

    var readOnlyLabelColor: Color {
        activeChartSkin == .normal
            ? HomeSurfaceTheme.profitColor(for: colorScheme)
            : activePalette.skinTokens.chrome.destructiveActionTint.swiftUIColor
    }

    var snapBadgeColor: Color {
        activeChartSkin == .normal
            ? HomeSurfaceTheme.lossColor(for: colorScheme)
            : activePalette.skinTokens.chrome.snapAccent.swiftUIColor
    }

    var drawingParametersCard: some View {
        let isCustom = draftDefaults.isCustomized(for: selectedTool)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SettingsRowBadge(
                    systemName: "pencil.and.ruler",
                    color: HomeSurfaceTheme.accentColor(for: colorScheme)
                )
                Text("画线参数")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(selectedToolName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Text(isCustom ? "已自定义" : "系统默认")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        isCustom
                            ? HomeSurfaceTheme.accentColor(for: colorScheme)
                            : HomeSurfaceTheme.secondaryText(for: colorScheme)
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        isCustom
                            ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                            : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                        in: Capsule()
                    )
                Spacer(minLength: 6)
                if !isEditingEnabled {
                    Text("只读预览")
                        .font(.system(size: 11.5))
                        .foregroundStyle(readOnlyLabelColor)
                }
            }

            toolSelectorGrid

            SettingsDrawingPreviewCanvas(
                tool: selectedTool,
                geometricStyle: draftDefaults.style(for: selectedTool),
                textStyle: draftDefaults.textStyle,
                effectiveScheme: effectiveScheme,
                chartSkin: activeChartSkin
            )

            Text(
                selectedTool == .text
                    ? "训练中新建文字标注默认采用以上字号、颜色与边框形式"
                    : "训练中使用「\(selectedToolName)」画线时默认采用以上样式"
            )
            .font(.system(size: 11.5))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

            #if canImport(UIKit)
            if selectedTool == .text {
                DrawingTextStyleParams(
                    style: draftDefaults.textStyle,
                    enabled: isEditingEnabled,
                    scheme: effectiveScheme,
                    chartSkin: activeChartSkin
                ) { mutate in
                    applyDraftChange({ defaults in
                        var textStyle = defaults.textStyle
                        mutate(&textStyle)
                        defaults.setTextStyle(textStyle)
                    }, debounced: true)
                }
            } else {
                DrawingStyleParams(
                    style: draftDefaults.style(for: selectedTool),
                    enabled: isEditingEnabled,
                    toolType: selectedTool,
                    scheme: effectiveScheme,
                    chartSkin: activeChartSkin
                ) { mutate in
                    applyDraftChange({ defaults in
                        var style = defaults.style(for: selectedTool)
                        mutate(&style)
                        defaults.setStyle(style, for: selectedTool)
                    }, debounced: false)
                }
            }
            #else
            Text("请在 iOS 或 Mac Catalyst 界面调试画线参数")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
            #endif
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

    var snapAndLoupeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: "magnet",
                    color: snapBadgeColor
                )
                Text("画线交互与辅助")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
            }

            DrawingSnapLoupeControlsView(
                continuousDrawingEnabled: draftDefaults.continuousDrawingEnabled,
                snapEnabled: draftDefaults.snapEnabled,
                snapTargets: draftDefaults.snapTargets,
                magnification: draftDefaults.loupeMagnification,
                previewSource: nil,
                effectiveScheme: effectiveScheme,
                chartSkin: activeChartSkin,
                isEditingEnabled: isEditingEnabled,
                onSetContinuousDrawingEnabled: { v in
                    applyDraftChange({ $0.continuousDrawingEnabled = v }, debounced: false)
                },
                onSetSnapEnabled: { v in
                    applyDraftChange({ $0.snapEnabled = v }, debounced: false)
                },
                onSetSnapTargets: { t in
                    applyDraftChange({ $0.snapTargets = t }, debounced: false)
                },
                onSetMagnification: { m in
                    applyDraftChange({ $0.loupeMagnification = m }, debounced: true)
                }
            )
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

    @ViewBuilder
    var toolSelectorGrid: some View {
        #if canImport(UIKit)
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(DrawingTypeOverlay.row1Tools, id: \.self) { toolGridCell($0) }
            }
            HStack(spacing: 6) {
                ForEach(DrawingTypeOverlay.row2Tools, id: \.self) { toolGridCell($0) }
                Spacer(minLength: 0)
            }
        }
        #else
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(DrawingGlobalDefaults.allConfigurableTools, id: \.self) { toolGridCell($0) }
        }
        #endif
    }

    func toolGridCell(_ tool: DrawingToolType) -> some View {
        let isSelected = selectedTool == tool
        let isCustom = draftDefaults.isCustomized(for: tool)
        return Button {
            selectedTool = tool
        } label: {
            VStack(spacing: 3) {
                #if canImport(UIKit)
                DrawingTypeOverlay.toolIcon(for: tool)
                    .frame(height: 16)
                Text(DrawingTypeOverlay.toolShortLabel(for: tool))
                    .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
                #else
                Text(DrawingGlobalDefaults.toolShortLabel(for: tool))
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                #endif
            }
            .foregroundStyle(
                isSelected
                    ? HomeSurfaceTheme.accentColor(for: colorScheme)
                    : HomeSurfaceTheme.secondaryText(for: colorScheme)
            )
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                isSelected
                    ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                    : HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected
                            ? HomeSurfaceTheme.accentColor(for: colorScheme)
                            : HomeSurfaceTheme.hairline(for: colorScheme),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .overlay(alignment: .topTrailing) {
                if isCustom {
                    Circle()
                        .fill(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .frame(width: 6, height: 6)
                        .padding(4)
                }
            }
        }
        .buttonStyle(.plain)
        #if canImport(UIKit)
        .accessibilityLabel(DrawingTypeOverlay.toolAccessibilityLabel(for: tool))
        #else
        .accessibilityLabel(DrawingGlobalDefaults.toolDisplayName(for: tool))
        #endif
    }

    func applyDraftChange(_ mutateDraft: (inout DrawingGlobalDefaults) -> Void, debounced: Bool) {
        guard isEditingEnabled else {
            presentToast(settings.loadError?.userMessage ?? "请先在设置页恢复本地配置")
            return
        }
        var next = draftDefaults
        mutateDraft(&next)
        draftDefaults = next.normalized()

        persistGeneration &+= 1
        let gen = persistGeneration
        debounceTask?.cancel()
        debounceTask = nil

        if debounced {
            debounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                await commitSnapshot(generation: gen)
            }
        } else {
            Task { @MainActor in
                await commitSnapshot(generation: gen)
            }
        }
    }

    func commitSnapshot(generation gen: UInt64) async {
        guard gen == persistGeneration else { return }
        let snapshot = draftDefaults.normalized()
        lastDispatchedSnapshot = snapshot
        do {
            try await settings.update { $0.drawingGlobalDefaults = snapshot }
            if persistGeneration == gen {
                lastDispatchedSnapshot = nil
            }
        } catch {
            if persistGeneration == gen {
                lastDispatchedSnapshot = nil
                draftDefaults = settings.settings.drawingGlobalDefaults.normalized()
                presentToast((error as? AppError)?.userMessage ?? "保存失败，请先恢复本地设置")
            }
        }
    }

    func flushPendingDraftOnDisappear() {
        debounceTask?.cancel()
        debounceTask = nil
        guard isEditingEnabled else { return }
        let snapshot = draftDefaults.normalized()
        guard snapshot != settings.settings.drawingGlobalDefaults.normalized() else { return }
        persistGeneration &+= 1
        lastDispatchedSnapshot = snapshot
        Task { @MainActor in
            try? await settings.update { $0.drawingGlobalDefaults = snapshot }
        }
    }

    func resetCurrentToolDefaults() {
        guard isEditingEnabled else {
            presentToast(settings.loadError?.userMessage ?? "配置待恢复，暂不支持修改")
            return
        }
        let toolName = selectedToolName
        applyDraftChange({ $0.resetTool(selectedTool) }, debounced: false)
        presentToast("已恢复「\(toolName)」默认设置")
    }

    func resetAllDefaults() {
        guard isEditingEnabled else {
            presentToast(settings.loadError?.userMessage ?? "配置待恢复，暂不支持修改")
            return
        }
        applyDraftChange({ $0.resetAll() }, debounced: false)
        presentToast("已恢复全部画线默认设置")
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
