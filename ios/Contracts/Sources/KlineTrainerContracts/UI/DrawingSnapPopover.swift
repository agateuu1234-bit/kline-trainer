// ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapPopover.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md（D195）

#if canImport(UIKit)
import SwiftUI

/// 长按画线底栏 🔒 键弹出的局内「吸附」开关浮层；点空白透传收起，开关开启为 #34C759 绿色。
struct DrawingSnapPopover: View {
    private static let snapGreen = Color(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0)

    let snapEnabled: Bool
    let onSetSnapEnabled: (Bool) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            HStack(spacing: 10) {
                Text("吸附")
                    .font(.system(size: 13, weight: .semibold))
                Toggle("", isOn: Binding(
                    get: { snapEnabled },
                    set: { onSetSnapEnabled($0) }
                ))
                .labelsHidden()
                .tint(Self.snapGreen)
                .accessibilityLabel("吸附")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.16), radius: 8, y: 4)
            .padding(.leading, 48)
            .padding(.bottom, BottomBarMetrics.height + 8)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}
#endif
