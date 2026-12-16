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
    var onTogglePane: ((PanelId) -> Void)? = nil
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

        GeometryReader { proxy in
            let dividerThickness: CGFloat = 1
            let totalW = max(0, proxy.size.width)
            let totalH = max(0, proxy.size.height)
            let colDividers = CGFloat(max(0, cols - 1)) * dividerThickness
            let rowDividers = CGFloat(max(0, rows - 1)) * dividerThickness
            let cellWidth = cols > 0 ? max(0, (totalW - colDividers) / CGFloat(cols)) : 0
            let cellHeight = rows > 0 ? max(0, (totalH - rowDividers) / CGFloat(rows)) : 0

            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<cols, id: \.self) { col in
                            let slotIdx = row * cols + col
                            if let panelId = PanelId(slotIndex: slotIdx) {
                                gridCell(for: panelId, width: cellWidth, height: cellHeight)
                            }
                            if col < cols - 1 {
                                dividerColor.frame(width: dividerThickness, height: cellHeight)
                            }
                        }
                    }
                    if row < rows - 1 {
                        dividerColor.frame(width: totalW, height: dividerThickness)
                    }
                }
            }
            .frame(width: totalW, height: totalH, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func gridCell(for panelId: PanelId, width: CGFloat, height: CGFloat) -> some View {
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

            if paneMode.isMultiPanel || (template.cellCount > 1 && onTogglePane != nil) {
                HStack(spacing: 4) {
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
                        .accessibilityLabel("切换到第\(panelId.slotIndex + 1)格 \(cellPeriod(panelId).shortLabel)")
                    }
                    if template.cellCount > 1, let onTogglePane {
                        Button {
                            onTogglePane(panelId)
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(panelId == activePanel ? activeBorderColor : .secondary)
                                .padding(4)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("临时放大第\(panelId.slotIndex + 1)格")
                        .accessibilityIdentifier("multiGridZoomButton_\(panelId.slotIndex)")
                    }
                }
                .padding(.top, 3)
                .padding(.trailing, 4)
            }
        }
        .frame(width: width, height: height)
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
