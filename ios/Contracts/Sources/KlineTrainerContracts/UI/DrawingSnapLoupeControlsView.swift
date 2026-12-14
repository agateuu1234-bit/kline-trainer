// ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md（D200 / D201）

import SwiftUI

/// 局内「⚙ 画线设置」浮层与首页「画线默认」吸附放大镜卡片共用的纯值视图控件。
/// 不直连 `TrainingEngine` / `SettingsStore`，全部改动经回调注入。
struct DrawingSnapLoupeControlsView: View {
    private static let targetOptions: [(kind: DrawingSnapKind, label: String)] = [
        (.high, "最高 H"),
        (.low, "最低 L"),
        (.open, "开盘 O"),
        (.close, "收盘 C")
    ]

    let continuousDrawingEnabled: Bool
    let snapEnabled: Bool
    let snapTargets: DrawingSnapTargets
    let magnification: CGFloat
    let previewSource: DrawingSession.LoupePreviewSource?
    let effectiveScheme: AppColorScheme
    var chartSkin: AppChartSkin = .default
    let isEditingEnabled: Bool
    let onSetContinuousDrawingEnabled: (Bool) -> Void
    let onSetSnapEnabled: (Bool) -> Void
    let onSetSnapTargets: (DrawingSnapTargets) -> Void
    let onSetMagnification: (CGFloat) -> Void

    @Environment(\.displayScale) private var envDisplayScale

    private var resolvedScheme: AppColorScheme {
        chartSkin.effectiveColorScheme(for: effectiveScheme)
    }

    private var snapTint: Color {
        AppPalette.palette(for: resolvedScheme, skin: chartSkin).snapAccent.swiftUIColor
    }

    private var normalizedMagnification: CGFloat {
        DrawingDragSnap.normalizedLoupeMagnification(magnification)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("连续画线")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { continuousDrawingEnabled },
                    set: { onSetContinuousDrawingEnabled($0) }
                ))
                .labelsHidden()
                .tint(snapTint)
                .accessibilityLabel("连续画线")
                .disabled(!isEditingEnabled)
            }

            Divider()

            HStack {
                Text("价格吸附")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { snapEnabled },
                    set: { onSetSnapEnabled($0) }
                ))
                .labelsHidden()
                .tint(snapTint)
                .accessibilityLabel("价格吸附")
                .disabled(!isEditingEnabled)
            }

            HStack(spacing: 6) {
                ForEach(Self.targetOptions, id: \.kind) { option in
                    let selected = snapTargets.contains(option.kind)
                    Button {
                        var next = snapTargets
                        next.set(option.kind, enabled: !selected)
                        onSetSnapTargets(next)
                    } label: {
                        Text(option.label)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? snapTint.opacity(0.16) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        selected ? snapTint : Color.primary.opacity(0.14),
                                        lineWidth: selected ? 1.2 : 1.0
                                    )
                            )
                            .foregroundStyle(selected ? snapTint : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                    .accessibilityValue(selected ? "开启" : "关闭")
                }
            }
            .opacity(snapEnabled ? 1.0 : 0.42)
            .disabled(!isEditingEnabled || !snapEnabled)

            if snapEnabled && snapTargets.isEmpty {
                Text("未勾选任何价位，当前不会触发吸附")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("放大镜倍率")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(String(format: "%.1fx", normalizedMagnification))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { Double(normalizedMagnification) },
                        set: { newValue in
                            onSetMagnification(DrawingDragSnap.normalizedLoupeMagnification(CGFloat(newValue)))
                        }
                    ),
                    in: Double(DrawingDragSnap.loupeMagnificationRange.lowerBound)...Double(
                        DrawingDragSnap.loupeMagnificationRange.upperBound
                    ),
                    step: Double(DrawingDragSnap.loupeMagnificationStep)
                )
                .tint(snapTint)
                .accessibilityLabel("放大镜倍率")
                .disabled(!isEditingEnabled)

                HStack {
                    Text("1.5x")
                    Spacer()
                    Text("2.2x")
                    Spacer()
                    Text("3.5x")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            previewSection
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        #if canImport(UIKit)
        DrawingLoupePreviewView(
            state: DrawingLoupeLayout.buildPreviewState(
                scheme: resolvedScheme,
                magnification: normalizedMagnification,
                sourceViewport: previewSource?.viewport,
                visibleCandles: previewSource?.visibleCandles,
                displayScale: previewSource?.displayScale ?? envDisplayScale,
                chartSkin: chartSkin
            )
        )
        .frame(height: 114)
        .clipShape(RoundedRectangle(cornerRadius: DrawingLoupeLayout.cornerRadius, style: .continuous))
        #else
        RoundedRectangle(cornerRadius: DrawingLoupeLayout.cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.1))
            .frame(height: 114)
        #endif
    }
}
