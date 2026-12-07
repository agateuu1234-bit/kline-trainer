import SwiftUI

/// 指标颜色选择器：14 种高区分度常规标准色（2×7 含赤橙黄绿青蓝紫、粉/天蓝与自适应黑白）+ 系统原生自由色盘（ColorPicker）。
struct IndicatorColorPickerSection: View {
    let selectedSlotIndex: Int
    let customColorHex: String?
    let scheme: AppColorScheme
    let onSelectSlot: (Int) -> Void
    let onSelectCustomHex: (String) -> Void

    @State private var pickedColor: Color = .clear
    @State private var lastSyncedHex: String = ""
    @Environment(\.colorScheme) private var colorScheme

    private var normalizedCustomHex: String? {
        IndicatorColorPalette.normalizeHex(customColorHex)
    }

    private var normalizedSlotIndex: Int {
        IndicatorColorPalette.normalizedIndex(selectedSlotIndex)
    }

    private var resolvedRGBA: AppColorRGBA {
        if let hex = normalizedCustomHex, let rgba = IndicatorColorPalette.parseHex(hex) {
            return rgba
        }
        return IndicatorColorPalette.slotColor(index: normalizedSlotIndex, scheme: scheme)
    }

    private var selectionKey: String {
        "\(normalizedSlotIndex)-\(normalizedCustomHex ?? "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            swatchGrid(presets: IndicatorColorPalette.standardPresets)
            customPickerRow
        }
        .onAppear {
            syncPickedColor()
        }
        .onChange(of: selectionKey) { _, _ in
            syncPickedColor()
        }
        .onChange(of: scheme) { _, _ in
            syncPickedColor()
        }
        .onChange(of: pickedColor) { _, newValue in
            guard let nextHex = IndicatorColorPalette.hexString(from: newValue),
                  nextHex != lastSyncedHex else { return }
            lastSyncedHex = nextHex
            onSelectCustomHex(nextHex)
        }
    }

    private func swatchGrid(presets: [IndicatorColorPalette.StandardColorPreset]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(presets) { preset in
                let color = IndicatorColorPalette.color(
                    IndicatorColorPalette.slotColor(index: preset.slotIndex, scheme: scheme)
                )
                let selected = normalizedCustomHex == nil && normalizedSlotIndex == preset.slotIndex
                Button {
                    onSelectSlot(preset.slotIndex)
                } label: {
                    Circle()
                        .fill(color)
                        .frame(width: 23, height: 23)
                        .overlay(Circle().stroke(HomeSurfaceTheme.hairlineStrong(for: colorScheme), lineWidth: 0.9))
                        .padding(2.5)
                        .overlay(
                            Circle().stroke(
                                selected ? HomeSurfaceTheme.accentColor(for: colorScheme) : Color.clear,
                                lineWidth: 2
                            )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.displayName(for: scheme))
            }
        }
    }

    private var customPickerRow: some View {
        HStack(spacing: 8) {
            ColorPicker(selection: $pickedColor, supportsOpacity: false) {
                HStack(spacing: 6) {
                    Text("自定义色盘")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    if let hex = normalizedCustomHex {
                        Text(hex)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    }
                }
            }

            if normalizedCustomHex != nil {
                Button("还原预设") {
                    onSelectSlot(normalizedSlotIndex)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(HomeSurfaceTheme.mutedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }

    private func syncPickedColor() {
        let targetHex = IndicatorColorPalette.hexString(from: resolvedRGBA)
        if targetHex == lastSyncedHex { return }
        let color = IndicatorColorPalette.color(resolvedRGBA)
        let synced = IndicatorColorPalette.hexString(from: color) ?? targetHex
        lastSyncedHex = synced
        pickedColor = color
    }
}
