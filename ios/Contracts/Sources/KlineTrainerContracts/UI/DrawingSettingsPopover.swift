// ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md（D200）

#if canImport(UIKit)
import SwiftUI

/// 点击画线底栏右侧 `⚙` 键弹出的局内画线设置浮层；点空白层收起，改动仅作用于当前对局会话。
struct DrawingSettingsPopover: View {
    let continuousDrawingEnabled: Bool
    let snapEnabled: Bool
    let snapTargets: DrawingSnapTargets
    let magnification: CGFloat
    let previewSource: DrawingSession.LoupePreviewSource?
    let effectiveScheme: AppColorScheme
    var chartSkin: AppChartSkin = .default
    var copySanitizationMode: CopySanitizationMode = .default
    let onSetContinuousDrawingEnabled: (Bool) -> Void
    let onSetSnapEnabled: (Bool) -> Void
    let onSetSnapTargets: (DrawingSnapTargets) -> Void
    let onSetMagnification: (CGFloat) -> Void
    let onDismiss: () -> Void
    var isCompactLandscape: Bool = false
    var bottomBarTotalHeight: CGFloat = BottomBarMetrics.height
    var anchorLeading: Bool = false

    private var cardAlignment: Alignment {
        anchorLeading ? .bottomLeading : .bottomTrailing
    }

    var body: some View {
        ZStack(alignment: cardAlignment) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            Group {
                if isCompactLandscape {
                    ScrollView(.vertical, showsIndicators: false) {
                        popoverContent
                    }
                    .frame(maxWidth: 360, maxHeight: 224)
                } else {
                    popoverContent
                        .frame(maxWidth: 336)
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
            .padding(anchorLeading ? .leading : .trailing, 12)
            .padding(.bottom, bottomBarTotalHeight + 8)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cardAlignment)
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: isCompactLandscape ? 8 : 10) {
            HStack(spacing: 8) {
                Text("画线设置")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode).currentSessionOnlyBadge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }

            DrawingSnapLoupeControlsView(
                continuousDrawingEnabled: continuousDrawingEnabled,
                snapEnabled: snapEnabled,
                snapTargets: snapTargets,
                magnification: magnification,
                previewSource: previewSource,
                effectiveScheme: effectiveScheme,
                chartSkin: chartSkin,
                isEditingEnabled: true,
                onSetContinuousDrawingEnabled: onSetContinuousDrawingEnabled,
                onSetSnapEnabled: onSetSnapEnabled,
                onSetSnapTargets: onSetSnapTargets,
                onSetMagnification: onSetMagnification
            )
        }
        .padding(isCompactLandscape ? 10 : 12)
    }
}
#endif
