import SwiftUI

/// Collects panel frames in the shared `"chart"` coordinate space across all visible multi-grid cells.
public struct MultiGridPanelFramesKey: PreferenceKey {
    public static let defaultValue: [PanelId: CGRect] = [:]

    public static func reduce(value: inout [PanelId: CGRect], nextValue: () -> [PanelId: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Renders a regular `rows × columns` iPad multi-grid layout (`1×1`..`3×3`, max 9 cells).
struct MultiGridChartContainer<CellContent: View>: View {
    let template: MultiGridTemplate
    let paneMode: PaneDisplayMode
    let activePanel: PanelId
    let showsActivePanelHighlight: Bool
    var chartSkin: AppChartSkin = .default
    let cellPeriod: (PanelId) -> Period
    let onActivateCell: (PanelId) -> Void
    @ViewBuilder let cellContent: (PanelId) -> CellContent

    @Environment(\.colorScheme) private var colorScheme

    private var activeBorderColor: Color {
        if chartSkin == .normal {
            return .red.opacity(0.6)
        }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        return AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
            .skinTokens.chrome.activePanelAccent.swiftUIColor.opacity(0.6)
    }

    func activateCellAction(_ panel: PanelId) {
        onActivateCell(panel)
    }

    var body: some View {
        let rows = template.rows
        let cols = template.columns
        let dividerColor = Color.secondary.opacity(0.22)

        VStack(spacing: 1) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(0..<cols, id: \.self) { col in
                        let slotIdx = row * cols + col
                        if let panelId = PanelId(slotIndex: slotIdx) {
                            gridCell(for: panelId)
                        }
                    }
                }
                .background(dividerColor)
            }
        }
        .background(dividerColor)
    }

    @ViewBuilder
    private func gridCell(for panelId: PanelId) -> some View {
        let isHighlighted = TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: showsActivePanelHighlight,
            paneMode: paneMode,
            panel: panelId,
            activePanel: activePanel
        )
        ZStack(alignment: .topTrailing) {
            cellContent(panelId)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            if paneMode.isMultiPanel {
                Button {
                    activateCellAction(panelId)
                } label: {
                    Text("\(panelId.slotIndex + 1)·\(cellPeriod(panelId).shortLabel)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(panelId == activePanel ? activeBorderColor : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 3)
                .padding(.trailing, 4)
                .accessibilityLabel("切换到第\(panelId.slotIndex + 1)格 \(cellPeriod(panelId).shortLabel)")
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: MultiGridPanelFramesKey.self,
                    value: [panelId: proxy.frame(in: .named("chart"))]
                )
            }
        )
        .overlay {
            if isHighlighted {
                Rectangle()
                    .strokeBorder(activeBorderColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}
