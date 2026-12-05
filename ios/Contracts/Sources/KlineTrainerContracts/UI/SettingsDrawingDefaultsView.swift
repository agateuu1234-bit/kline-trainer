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
    @State private var showKlineBackground: Bool = true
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
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    previewCard
                    parametersCard
                }
                .padding(16)
            }
            dockedBottomBar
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
            Button("恢复全部画线默认（含吸附）", role: .destructive) {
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

    var effectiveScheme: AppColorScheme {
        resolveColorScheme(
            displayMode: settings.settings.displayMode,
            traitIsDark: colorScheme == .dark
        )
    }

    var isEditingEnabled: Bool {
        settings.loadError == nil
    }

    var previewCard: some View {
        let isCustom = draftDefaults.isCustomized(for: selectedTool)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(selectedToolName)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))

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

                HStack(spacing: 4) {
                    backgroundModePill("K线背景", active: showKlineBackground) {
                        showKlineBackground = true
                    }
                    backgroundModePill("纯净画布", active: !showKlineBackground) {
                        showKlineBackground = false
                    }
                }
                .padding(2)
                .background(
                    HomeSurfaceTheme.mutedBackground(for: colorScheme),
                    in: Capsule()
                )
            }

            SettingsDrawingPreviewCanvas(
                tool: selectedTool,
                geometricStyle: draftDefaults.style(for: selectedTool),
                textStyle: draftDefaults.textStyle,
                effectiveScheme: effectiveScheme,
                showKlineBackground: showKlineBackground
            )

            Text(
                selectedTool == .text
                    ? "新建文字标注默认采用以上字号、颜色与边框形式"
                    : "新开局使用「\(selectedToolName)」时自动采用以上默认样式"
            )
            .font(.system(size: 11.5))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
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

    func backgroundModePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(
                    active
                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme)
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    active ? HomeSurfaceTheme.cardBackground(for: colorScheme) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    var parametersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selectedTool == .text ? "文字标注参数" : "画线默认参数")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                if !isEditingEnabled {
                    Text("配置待恢复，只读预览")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                }
            }

            #if canImport(UIKit)
            if selectedTool == .text {
                DrawingTextStyleParams(
                    style: draftDefaults.textStyle,
                    enabled: isEditingEnabled,
                    scheme: effectiveScheme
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
                    scheme: effectiveScheme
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

    var dockedBottomBar: some View {
        VStack(spacing: 10) {
            Divider()
            toolSelectorGrid
                .padding(.horizontal, 12)

            HStack(spacing: 10) {
                SettingsRowBadge(
                    systemName: "magnet",
                    color: HomeSurfaceTheme.lossColor(for: colorScheme)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("吸附")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("新开局默认开启 K 线高低点吸附")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer(minLength: 8)
                Toggle("吸附", isOn: snapBinding)
                    .labelsHidden()
                    .tint(HomeSurfaceTheme.lossColor(for: colorScheme))
                    .disabled(!isEditingEnabled)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .background(HomeSurfaceTheme.elevatedBackground(for: colorScheme))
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

    var snapBinding: Binding<Bool> {
        Binding(
            get: { draftDefaults.snapEnabled },
            set: { newValue in
                applyDraftChange({ $0.snapEnabled = newValue }, debounced: false)
            }
        )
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
        let toolName = selectedToolName
        applyDraftChange({ $0.resetTool(selectedTool) }, debounced: false)
        presentToast("已恢复「\(toolName)」默认设置")
    }

    func resetAllDefaults() {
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
