import SwiftUI

/// WP-A8: 全局设置与局内快捷浮层共用的 VPVR（可见范围成交量分布）开关与分档数设置卡片。
struct ChartIndicatorsVpvrSection: View {
    let config: ChartIndicatorConfig
    let isEditingEnabled: Bool
    var chartSkin: AppChartSkin = .default
    var copySanitizationMode: CopySanitizationMode = .default
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func resolvedCopy(
        skin: AppChartSkin,
        mode: CopySanitizationMode
    ) -> (title: String, subtitle: String) {
        let sanitizer = DisplayTextSanitizer(skin: skin, mode: mode)
        return (title: sanitizer.vpvrTitle, subtitle: sanitizer.vpvrSubtitle)
    }

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

    private var isVpvrEffectivelyEnabled: Bool {
        !config.main.nakedMode && config.vpvr.isEnabled
    }

    private var toggleTintColor: Color {
        guard chartSkin != .normal else {
            return HomeSurfaceTheme.accentColor(for: colorScheme)
        }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        let effective = chartSkin.effectiveColorScheme(for: baseScheme)
        return AppPalette.palette(for: effective, skin: chartSkin).skinTokens.chrome.activePanelAccent.swiftUIColor
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let copy = Self.resolvedCopy(skin: chartSkin, mode: copySanitizationMode)

        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                isOn: Binding(
                    get: { isVpvrEffectivelyEnabled },
                    set: { enabled in
                        onMutate {
                            if enabled && $0.main.nakedMode {
                                $0.main.disableAllMainIndicators()
                                $0.main.nakedMode = false
                            }
                            $0.vpvr = VPVRConfig(
                                isEnabled: enabled,
                                bucketCount: $0.vpvr.bucketCount
                            )
                        }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(copy.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text(copy.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            .tint(toggleTintColor)
            .disabled(!isEditingEnabled)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    bucketCountLabel
                    Spacer(minLength: 4)
                    presetChipsRow
                }

                VStack(alignment: .leading, spacing: 6) {
                    bucketCountLabel
                    ScrollView(.horizontal, showsIndicators: false) {
                        presetChipsRow
                            .padding(.vertical, 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(isVpvrEffectivelyEnabled ? 1.0 : 0.72)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
        .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }

    private var bucketCountLabel: some View {
        Text(sanitizer.vpvrBucketLabel(config.vpvr.bucketCount))
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var presetChipsRow: some View {
        HStack(spacing: 6) {
            ForEach(VPVRConfig.presetBucketCounts, id: \.self) { count in
                IndicatorCandidateChipButton(
                    title: "\(count)",
                    accessibilityTitle: sanitizer.vpvrBucketLabel(count),
                    isActive: config.vpvr.bucketCount == count,
                    isEnabled: isEditingEnabled
                ) {
                    onMutate {
                        $0.vpvr = VPVRConfig(
                            isEnabled: $0.vpvr.isEnabled,
                            bucketCount: count
                        )
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
    }
}
