import SwiftUI

/// Helper providing structured option labels & group metadata for iPad sub-chart capacity configuration.
public enum PadSubChartCapacitySettingsContent {
    public static func pickerOptions() -> [SubChartCapacityPreference] {
        SubChartCapacityPreference.allCases
    }

    public static func optionTitle(_ pref: SubChartCapacityPreference) -> String {
        pref.displayTitle
    }

    public static func orientationTitle(_ orientation: SubChartCapacityPolicy.ScreenOrientation) -> String {
        orientation == .landscape ? "横屏" : "竖屏"
    }

    public static func rowBucketTitle(_ bucket: SubChartGridRowBucket) -> String {
        bucket.displayTitle
    }
}

/// iPad-only section configuring maximum visible sub-chart count independently per orientation (`横屏/竖屏`) × row count (`1/2/3 行`).
public struct PadSubChartCapacitySettingsSection: View {
    @Binding private var config: PadSubChartCapacityConfig
    private let deviceFamily: AppDeviceFamily

    public init(
        config: Binding<PadSubChartCapacityConfig>,
        deviceFamily: AppDeviceFamily = AppOrientationController.currentDeviceFamily
    ) {
        self._config = config
        self.deviceFamily = deviceFamily
    }

    public var body: some View {
        if deviceFamily == .padOrDesktop {
            Section {
                orientationGroup(title: "竖屏各行数副图上限", orientation: .portrait)
                orientationGroup(title: "横屏各行数副图上限", orientation: .landscape)
            } header: {
                Text("iPad 副图数量上限（按方向与行数）")
            } footer: {
                Text("“自动”按单格实际高度动态保护主图；手动选择 0~4 时，各行数网格按设定上限显示（受已启用副图指标数约束）。")
            }
            .accessibilityIdentifier("padSubChartCapacitySettingsSection")
        }
    }

    @ViewBuilder
    private func orientationGroup(
        title: String,
        orientation: SubChartCapacityPolicy.ScreenOrientation
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(SubChartGridRowBucket.allCases, id: \.self) { bucket in
                let orientTitle = PadSubChartCapacitySettingsContent.orientationTitle(orientation)
                let rowTitle = PadSubChartCapacitySettingsContent.rowBucketTitle(bucket)
                let orientKey = (orientation == .landscape) ? "landscape" : "portrait"
                Picker(
                    "\(orientTitle) · \(rowTitle)",
                    selection: binding(for: orientation, bucket: bucket)
                ) {
                    ForEach(PadSubChartCapacitySettingsContent.pickerOptions(), id: \.self) { option in
                        Text(PadSubChartCapacitySettingsContent.optionTitle(option)).tag(option)
                    }
                }
                .accessibilityIdentifier("padSubChartCapacityPicker_\(orientKey)_\(bucket.rawValue)")
            }
        }
        .padding(.vertical, 2)
    }

    private func binding(
        for orientation: SubChartCapacityPolicy.ScreenOrientation,
        bucket: SubChartGridRowBucket
    ) -> Binding<SubChartCapacityPreference> {
        Binding(
            get: { config.preference(for: orientation, rows: bucket) },
            set: { next in
                var updated = config
                updated.setPreference(next, for: orientation, rows: bucket)
                if updated != config {
                    config = updated
                }
            }
        )
    }
}
