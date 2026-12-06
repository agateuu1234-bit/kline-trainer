import SwiftUI

/// 指标颜色选择器：12 种高区分度标准色（含日间黑/夜间白）+ 系统原生自由色盘（ColorPicker）。
struct IndicatorColorPickerSection: View {
    let selectedSlotIndex: Int
    let customColorHex: String?
    let scheme: AppColorScheme
    let onSelectSlot: (Int) -> Void
    let onSelectCustomHex: (String) -> Void

    @State private var pickedColor: Color = .clear
    @State private var lastSyncedHex: String = ""
    @State private var showExtendedSlots: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var normalizedCustomHex: String? {
        IndicatorColorPalette.normalizeHex(customColorHex)
    }

    private var normalizedSlotIndex: Int {
        IndicatorColorPalette.normalizedIndex(selectedSlotIndex)
    }

    private var isSupplementarySlotActive: Bool {
        normalizedCustomHex == nil
            && IndicatorColorPalette.supplementaryPresets.contains { $0.slotIndex == normalizedSlotIndex }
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
            if showExtendedSlots {
                swatchGrid(presets: IndicatorColorPalette.supplementaryPresets)
            }
            customPickerRow
        }
        .onAppear {
            if isSupplementarySlotActive { showExtendedSlots = true }
            syncPickedColor()
        }
        .onChange(of: selectionKey) { _, _ in
            if isSupplementarySlotActive { showExtendedSlots = true }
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
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)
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
                        .frame(width: 24, height: 24)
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
        VStack(alignment: .leading, spacing: 6) {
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

            Button {
                showExtendedSlots.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(showExtendedSlots ? "收起兼容预设" : "兼容旧预设色 (4)")
                    Image(systemName: showExtendedSlots ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            .buttonStyle(.plain)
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
