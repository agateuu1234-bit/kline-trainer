import CoreGraphics
import Foundation

extension IndicatorLegendLayout {
    static func resolveFusedMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        compactMainLegend: Bool = false
    ) -> MainLegendBandLayout {
        let leadingReserve = compactMainLegend
            ? MainLegendMetrics.compactFusedLeadingPeriodReserve
            : MainLegendMetrics.fusedLeadingPeriodReserve
        let trailingReserve = compactMainLegend
            ? MainLegendMetrics.compactFusedTrailingToggleReserve
            : MainLegendMetrics.fusedTrailingToggleReserve
        let minFusedWidth = leadingReserve + trailingReserve
        guard mainFrame.width.isFinite, mainFrame.height.isFinite,
              mainFrame.width > minFusedWidth, mainFrame.height >= 40 else {
            return .empty
        }

        let singleRowHeight = fusedSingleRowHeight(for: mainFrame)
        let toggleRect = CGRect(
            x: mainFrame.maxX - trailingReserve,
            y: mainFrame.minY,
            width: trailingReserve,
            height: min(singleRowHeight, MainLegendMetrics.fusedMinSingleRowHeight)
        )
        let topBarRect = CGRect(
            x: mainFrame.minX,
            y: mainFrame.minY,
            width: mainFrame.width,
            height: singleRowHeight
        )
        let scrollX = mainFrame.minX + leadingReserve
        let scrollWidth = max(0, mainFrame.width - leadingReserve - trailingReserve)
        let mainScrollRect = CGRect(
            x: scrollX,
            y: mainFrame.minY,
            width: scrollWidth,
            height: singleRowHeight
        )
        guard !items.isEmpty else {
            return MainLegendBandLayout(
                rows: [],
                safeBandHeight: singleRowHeight,
                hitRect: topBarRect,
                mainScrollRect: mainScrollRect,
                mainContentWidth: 0,
                maxHorizontalScrollOffset: 0,
                hasOverflow: false,
                toggleIconRect: toggleRect,
                topBarRect: topBarRect
            )
        }

        let firstRowTopPad = max(2, floor((singleRowHeight - MainLegendMetrics.rowHeight) * 0.5))
        let rowFrame = CGRect(
            x: scrollX,
            y: mainFrame.minY + firstRowTopPad,
            width: scrollWidth,
            height: MainLegendMetrics.rowHeight
        )
        let fontSize = compactMainLegend ? MainLegendMetrics.compactFontSize : MainLegendMetrics.fontSize
        let itemGap = compactMainLegend ? MainLegendMetrics.compactItemGap : MainLegendMetrics.itemGap
        let contentWidth = singleRowContentWidth(items, fontSize: fontSize, itemGap: itemGap)
        let maxScroll = maxHorizontalScrollOffset(contentWidth: contentWidth, viewportWidth: scrollWidth)

        return MainLegendBandLayout(
            rows: [IndicatorLegendRow(items: items, frame: rowFrame)],
            safeBandHeight: singleRowHeight,
            hitRect: topBarRect,
            mainScrollRect: mainScrollRect,
            mainContentWidth: contentWidth,
            maxHorizontalScrollOffset: maxScroll,
            hasOverflow: maxScroll > 0,
            toggleIconRect: toggleRect,
            topBarRect: topBarRect
        )
    }

    private static func fusedSingleRowHeight(for mainFrame: CGRect) -> CGFloat {
        if mainFrame.height >= 93 {
            return MainLegendMetrics.fusedMinSingleRowHeight
        }
        let compact = min(24, max(18, floor(mainFrame.height * 0.45)))
        return min(mainFrame.height - 20, compact)
    }
}
