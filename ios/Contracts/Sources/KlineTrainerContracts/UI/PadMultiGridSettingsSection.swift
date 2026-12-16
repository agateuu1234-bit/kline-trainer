import SwiftUI

/// Platform-independent preview & option helpers for iPad multi-grid layout settings.
public enum PadMultiGridSettingsContent {
    public static func pickerOptions() -> [MultiGridTemplate?] {
        [nil] + MultiGridTemplate.allCases
    }

    public static func optionTitle(_ template: MultiGridTemplate?) -> String {
        template?.displayTitle ?? "跟随默认双/单屏"
    }

    public static func previewSummary(
        config: MultiGridLayoutConfig,
        orientation: MultiGridOrientation,
        enabledOrder: [Period],
        fallbackPaneMode: DefaultPaneMode
    ) -> (resolved: ResolvedPadGridLayout, assignmentText: String, fallbackNote: String?) {
        let referenceSize: CGSize = (orientation == .portrait)
            ? CGSize(width: 834, height: 1112)
            : CGSize(width: 1112, height: 834)
        let resolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: referenceSize,
            isCompactHorizontalSizeClass: false,
            config: config,
            availableOrder: enabledOrder,
            fallbackPaneMode: fallbackPaneMode
        )
        let assignment = resolved.assignedPeriods.isEmpty
            ? "无可用周期"
            : resolved.assignedPeriods.map(\.shortLabel).joined(separator: " · ")
        let desired = config.template(for: orientation)
        let note: String?
        if let desired, desired != resolved.effectiveTemplate {
            note = "当前仅启用 \(enabledOrder.count) 个周期，已自动回落至 \(resolved.effectiveTemplate.displayTitle)"
        } else {
            note = nil
        }
        return (resolved, assignment, note)
    }
}

/// iPad-only settings & quick-sheet section allowing independent portrait/landscape grid template selection.
public struct PadMultiGridSettingsSection: View {
    @Binding private var config: MultiGridLayoutConfig
    private let enabledOrder: [Period]
    private let fallbackPaneMode: DefaultPaneMode
    private let deviceFamily: AppDeviceFamily

    public init(
        config: Binding<MultiGridLayoutConfig>,
        enabledOrder: [Period],
        fallbackPaneMode: DefaultPaneMode,
        deviceFamily: AppDeviceFamily = AppOrientationController.currentDeviceFamily
    ) {
        self._config = config
        self.enabledOrder = enabledOrder
        self.fallbackPaneMode = fallbackPaneMode
        self.deviceFamily = deviceFamily
    }

    public var body: some View {
        if deviceFamily == .padOrDesktop {
            Section {
                Picker("竖屏网格", selection: $config.portraitTemplate) {
                    ForEach(PadMultiGridSettingsContent.pickerOptions(), id: \.self) { option in
                        Text(PadMultiGridSettingsContent.optionTitle(option)).tag(option)
                    }
                }
                Picker("横屏网格", selection: $config.landscapeTemplate) {
                    ForEach(PadMultiGridSettingsContent.pickerOptions(), id: \.self) { option in
                        Text(PadMultiGridSettingsContent.optionTitle(option)).tag(option)
                    }
                }
                previewRow(title: "竖屏分配", orientation: .portrait)
                previewRow(title: "横屏分配", orientation: .landscape)
            } header: {
                Text("iPad 多宫格布局")
            } footer: {
                Text("按启用周期顺序自动分配至各宫格；iPhone 与窄分屏会自动保持单/双屏展示。")
            }
        }
    }

    @ViewBuilder
    private func previewRow(title: String, orientation: MultiGridOrientation) -> some View {
        let summary = PadMultiGridSettingsContent.previewSummary(
            config: config,
            orientation: orientation,
            enabledOrder: enabledOrder,
            fallbackPaneMode: fallbackPaneMode
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(summary.resolved.effectiveTemplate.displayTitle)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(summary.assignmentText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let note = summary.fallbackNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }
}
