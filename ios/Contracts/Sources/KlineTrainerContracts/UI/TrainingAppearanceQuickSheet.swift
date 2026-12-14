// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingAppearanceQuickSheet.swift
// WP-A3：训练/复盘局内快捷外观切换弹窗。
// 支持在局内不中断对局、不重置视口缩放与偏移、不清空画线与十字光标的前提下实时切换并持久化外观配置。

import SwiftUI

/// 平台无关、host 可测的局内快捷外观弹窗策略与全枚举入口元数据。
public enum TrainingAppearanceQuickSheetPolicy {
    public static let sheetTitle = "局内外观"
    public static let doneButtonTitle = "完成"
    public static let mainGlyphSectionTitle = "主图形态"
    public static let subChartSectionTitle = "副图柱图形态"

    public static let allSkins: [AppChartSkin] = AppChartSkin.allCases
    public static let allMainGlyphStyles: [CandleGlyphStyle] = CandleGlyphStyle.allCases
    public static let allSubChartStyles: [SubChartBarStyle] = SubChartBarStyle.allCases
    public static let allCopyModes: [CopySanitizationMode] = CopySanitizationMode.allCases

    /// 顶栏入口按钮显隐规则：进入画线模式时与周期/指标按钮同步自动隐藏。
    public static func shouldShowTopBarButton(isDrawingActive: Bool) -> Bool {
        !isDrawingActive
    }
}

/// 训练与复盘页共用的局内快捷外观切换弹窗。
public struct TrainingAppearanceQuickSheet: View {
    private let settings: SettingsStore
    private let controller: ChartStyleSelectionController

    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    public init(settings: SettingsStore) {
        self.settings = settings
        self.controller = ChartStyleSelectionController.shared(for: settings)
    }

    private var sheetDetents: Set<PresentationDetent> {
        if horizontalSizeClass == .regular
            && AppOrientationController.currentDeviceFamily == .padOrDesktop {
            return [.large]
        }
        return verticalSizeClass == .compact ? [.large] : [.medium, .large]
    }

    private var baseScheme: AppColorScheme {
        resolveColorScheme(
            displayMode: settings.settings.displayMode,
            traitIsDark: colorScheme == .dark
        )
    }

    private var preferredUIStyle: ColorScheme? {
        guard let fixed = controller.selectedChartSkin.fixedColorScheme else { return nil }
        return fixed == .dark ? .dark : .light
    }

    public var body: some View {
        NavigationStack {
            Form {
                summarySection
                SettingsChartSkinSection(
                    selectedSkin: controller.selectedChartSkin,
                    baseScheme: baseScheme,
                    onSelect: { controller.selectChartSkin($0) }
                )
                copySanitizationSection
                mainGlyphSection
                subChartSection
            }
            .navigationTitle(TrainingAppearanceQuickSheetPolicy.sheetTitle)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(TrainingAppearanceQuickSheetPolicy.doneButtonTitle) { dismiss() }
                }
            }
        }
        .preferredColorScheme(preferredUIStyle)
        .toastOverlay(toast.message)
        .onAppear(perform: syncControllerFromStore)
        .onChange(of: settings.settings.candleGlyphStyle) { _, s in controller.syncFromStore(s) }
        .onChange(of: settings.settings.subChartBarStyle) { _, s in controller.syncSubChartFromStore(s) }
        .onChange(of: settings.settings.chartSkin) { _, s in controller.syncChartSkinFromStore(s) }
        .onChange(of: settings.settings.copySanitizationMode) { _, m in
            controller.syncCopySanitizationModeFromStore(m)
        }
        .onChange(of: controller.failureSequence) { _, _ in
            if let message = controller.lastFailureMessage {
                presentToast(message)
            }
        }
        .applyAdaptiveSheetDetents(
            sheetDetents,
            deviceFamily: AppOrientationController.currentDeviceFamily
        )
        #if canImport(UIKit)
        .background(SheetPreferredSizeBridge(kind: .appearanceQuick))
        #endif
    }

    private var summarySection: some View {
        let subtitle = SettingsChartStyleContent.summarySubtitle(
            candleStyle: controller.selectedStyle,
            subChartStyle: controller.selectedSubChartStyle,
            chartSkin: controller.selectedChartSkin,
            copySanitizationMode: controller.selectedCopySanitizationMode
        )
        let sanitizer = DisplayTextSanitizer(
            skin: controller.selectedChartSkin,
            mode: controller.selectedCopySanitizationMode
        )
        return Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(subtitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(sanitizer.settingsPreviewBadgeSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private var copySanitizationSection: some View {
        Section(CopySanitizationMode.sectionTitle) {
            SettingsCopySanitizationSection(
                selectedMode: controller.selectedCopySanitizationMode,
                selectedSkin: controller.selectedChartSkin,
                isCompact: true,
                onSelect: { controller.selectCopySanitizationMode($0) }
            )
            .padding(.vertical, 2)
        }
    }

    private var mainGlyphSection: some View {
        Section("\(TrainingAppearanceQuickSheetPolicy.mainGlyphSectionTitle)（\(CandleGlyphStyle.allCases.count)）") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(CandleGlyphGroup.allCases, id: \.self) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        let styles = SettingsChartStyleContent.styles(in: group)
                        LazyVGrid(columns: chipColumns, spacing: 6) {
                            ForEach(styles, id: \.self) { style in
                                quickChip(
                                    title: style.displayName,
                                    isSelected: controller.selectedStyle == style,
                                    action: { controller.select(style) }
                                )
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var subChartSection: some View {
        Section("\(TrainingAppearanceQuickSheetPolicy.subChartSectionTitle)（\(SubChartBarStyle.allCases.count)）") {
            LazyVGrid(columns: chipColumns, spacing: 6) {
                ForEach(SubChartBarStyle.allCases, id: \.self) { style in
                    quickChip(
                        title: style.displayName,
                        isSelected: controller.selectedSubChartStyle == style,
                        action: { controller.selectSubChartStyle(style) }
                    )
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var chipColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 112), spacing: 6)]
    }

    private func quickChip(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let accent = HomeSurfaceTheme.accentColor(for: colorScheme)
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(isSelected ? 0.9 : 0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent : HomeSurfaceTheme.hairline(for: colorScheme),
                        lineWidth: isSelected ? 1.4 : 0.8
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "已选中" : "未选中")
    }

    private func syncControllerFromStore() {
        controller.syncFromStore(settings.settings.candleGlyphStyle)
        controller.syncSubChartFromStore(settings.settings.subChartBarStyle)
        controller.syncChartSkinFromStore(settings.settings.chartSkin)
        controller.syncCopySanitizationModeFromStore(settings.settings.copySanitizationMode)
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
