import CoreGraphics
import Foundation

extension IndicatorLegendLayout {
    static func resolveFusedMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        expanded: Bool,
        expandedMaxHeight: CGFloat?
    ) -> MainLegendBandLayout {
        let minFusedWidth = MainLegendMetrics.fusedLeadingPeriodReserve
            + MainLegendMetrics.fusedTrailingToggleReserve
        guard mainFrame.width.isFinite, mainFrame.height.isFinite,
              mainFrame.width > minFusedWidth, mainFrame.height >= 40 else {
            return MainLegendBandLayout(
                rows: [], safeBandHeight: 0, hitRect: .zero, hasOverflow: false, isExpanded: false
            )
        }

        let metrics = fusedVerticalMetrics(for: mainFrame)
        let toggleRect = CGRect(
            x: mainFrame.maxX - MainLegendMetrics.fusedTrailingToggleReserve,
            y: mainFrame.minY,
            width: MainLegendMetrics.fusedTrailingToggleReserve,
            height: min(metrics.singleRowHeight, MainLegendMetrics.fusedMinSingleRowHeight)
        )
        guard !items.isEmpty else {
            return emptyFusedMainBand(
                mainFrame: mainFrame,
                singleRowHeight: metrics.singleRowHeight,
                toggleRect: toggleRect
            )
        }
        return buildNonEmptyFusedMainBand(
            items: items,
            mainFrame: mainFrame,
            expanded: expanded,
            expandedMaxHeight: expandedMaxHeight,
            metrics: metrics,
            toggleRect: toggleRect
        )
    }

    private static func buildNonEmptyFusedMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        expanded: Bool,
        expandedMaxHeight: CGFloat?,
        metrics: (singleRowHeight: CGFloat, maxSafeBandHeight: CGFloat),
        toggleRect: CGRect
    ) -> MainLegendBandLayout {
        let wrappedRows = wrapFusedMainItems(items, mainFrame: mainFrame)
        let twoRowHeight = fusedBandHeight(
            forRowCount: MainLegendMetrics.maxCollapsedRows,
            singleRowHeight: metrics.singleRowHeight
        )
        let canCollapseTwoRows = mainFrame.height >= 93
            && wrappedRows.count >= MainLegendMetrics.maxCollapsedRows
            && twoRowHeight <= metrics.maxSafeBandHeight
        let collapsedVisibleCount = min(wrappedRows.count, canCollapseTwoRows ? MainLegendMetrics.maxCollapsedRows : 1)
        let safeBandHeight = min(
            metrics.maxSafeBandHeight,
            fusedBandHeight(forRowCount: collapsedVisibleCount, singleRowHeight: metrics.singleRowHeight)
        )
        let hasOverflow = wrappedRows.count > collapsedVisibleCount
        let isExpanded = expanded && hasOverflow
        let activeItemRows: [[IndicatorLegendItem]] = (hasOverflow && !isExpanded)
            ? collapseFusedWithOverflowBadge(
                wrappedRows: wrappedRows,
                visibleRowCount: collapsedVisibleCount,
                mainFrame: mainFrame
            )
            : wrappedRows
        let rows = makeFusedLegendRows(
            from: activeItemRows,
            mainFrame: mainFrame,
            singleRowHeight: metrics.singleRowHeight
        )
        let cap = resolvedExpandedCapHeight(mainFrame: mainFrame, expandedMaxHeight: expandedMaxHeight)
        let hitHeight = isExpanded
            ? min(cap, fusedBandHeight(forRowCount: rows.count, singleRowHeight: metrics.singleRowHeight))
            : safeBandHeight
        let hitRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: hitHeight)
        let topBarRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: safeBandHeight)
        let overflowBadgeRect = fusedOverflowBadgeRect(
            hasOverflow: hasOverflow,
            isExpanded: isExpanded,
            rows: rows,
            toggleRect: toggleRect,
            topBarRect: topBarRect
        )

        return MainLegendBandLayout(
            rows: rows,
            safeBandHeight: safeBandHeight,
            hitRect: hitRect,
            hasOverflow: hasOverflow,
            isExpanded: isExpanded,
            overflowBadgeRect: overflowBadgeRect,
            toggleIconRect: toggleRect,
            topBarRect: topBarRect
        )
    }

    private static func fusedVerticalMetrics(
        for mainFrame: CGRect
    ) -> (singleRowHeight: CGFloat, maxSafeBandHeight: CGFloat) {
        if mainFrame.height >= 93 {
            return (
                MainLegendMetrics.fusedMinSingleRowHeight,
                floor(mainFrame.height * MainLegendMetrics.fusedMaxBandHeightRatio)
            )
        }
        let compact = min(24, max(18, floor(mainFrame.height * 0.45)))
        let singleRowHeight = min(mainFrame.height - 20, compact)
        return (singleRowHeight, singleRowHeight)
    }

    private static func emptyFusedMainBand(
        mainFrame: CGRect,
        singleRowHeight: CGFloat,
        toggleRect: CGRect
    ) -> MainLegendBandLayout {
        let topBarRect = CGRect(
            x: mainFrame.minX,
            y: mainFrame.minY,
            width: mainFrame.width,
            height: singleRowHeight
        )
        return MainLegendBandLayout(
            rows: [],
            safeBandHeight: singleRowHeight,
            hitRect: topBarRect,
            hasOverflow: false,
            isExpanded: false,
            overflowBadgeRect: nil,
            toggleIconRect: toggleRect,
            topBarRect: topBarRect
        )
    }

    private static func fusedOverflowBadgeRect(
        hasOverflow: Bool,
        isExpanded: Bool,
        rows: [IndicatorLegendRow],
        toggleRect: CGRect,
        topBarRect: CGRect
    ) -> CGRect? {
        guard hasOverflow, !isExpanded, let lastRow = rows.last, let badge = lastRow.items.last else {
            return nil
        }
        let prefixItems = Array(lastRow.items.dropLast())
        let prefixWidth = rowItemsWidth(prefixItems)
        let badgeStartOffset = prefixItems.isEmpty ? 0 : (prefixWidth + MainLegendMetrics.itemGap)
        let rawBadgeWidth = measureTextWidth(badge.text, fontSize: MainLegendMetrics.fontSize)
        let slop: CGFloat = 4
        let rawRect = CGRect(
            x: lastRow.frame.minX + badgeStartOffset - slop,
            y: lastRow.frame.minY - slop,
            width: rawBadgeWidth + slop * 2,
            height: MainLegendMetrics.rowHeight + slop * 2
        )
        let allowedRight = (rows.count == 1) ? toggleRect.minX : topBarRect.maxX
        let safeContainer = CGRect(
            x: topBarRect.minX,
            y: topBarRect.minY,
            width: max(0, allowedRight - topBarRect.minX),
            height: topBarRect.height
        )
        let clamped = rawRect.intersection(safeContainer)
        return (!clamped.isNull && !clamped.isEmpty) ? clamped : nil
    }

    private static func fusedBandHeight(forRowCount rowCount: Int, singleRowHeight: CGFloat) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        if rowCount == 1 {
            return singleRowHeight
        }
        return MainLegendMetrics.fusedTopPad
            + CGFloat(rowCount) * MainLegendMetrics.rowHeight
            + CGFloat(max(0, rowCount - 1)) * MainLegendMetrics.rowGap
            + MainLegendMetrics.fusedBottomPad
    }

    private static func fusedRowOriginAndWidth(rowIndex: Int, mainFrame: CGRect) -> (x: CGFloat, width: CGFloat) {
        if rowIndex == 0 {
            let x = mainFrame.minX + MainLegendMetrics.fusedLeadingPeriodReserve
            let width = max(
                0,
                mainFrame.width
                    - MainLegendMetrics.fusedLeadingPeriodReserve
                    - MainLegendMetrics.fusedTrailingToggleReserve
            )
            return (x, width)
        }
        let x = mainFrame.minX + MainLegendMetrics.leftPad
        let width = max(0, mainFrame.width - MainLegendMetrics.leftPad - MainLegendMetrics.rightPad)
        return (x, width)
    }

    private static func wrapFusedMainItems(
        _ items: [IndicatorLegendItem],
        mainFrame: CGRect
    ) -> [[IndicatorLegendItem]] {
        var rows: [[IndicatorLegendItem]] = []
        var currentRow: [IndicatorLegendItem] = []
        var currentWidth: CGFloat = 0

        for item in items {
            let itemWidth = measureTextWidth(item.text, fontSize: MainLegendMetrics.fontSize)
            let maxRowWidth = fusedRowOriginAndWidth(rowIndex: rows.count, mainFrame: mainFrame).width
            if currentRow.isEmpty {
                currentRow.append(item)
                currentWidth = itemWidth
                continue
            }
            let needed = currentWidth + MainLegendMetrics.itemGap + itemWidth
            if needed <= maxRowWidth {
                currentRow.append(item)
                currentWidth = needed
            } else {
                rows.append(currentRow)
                currentRow = [item]
                currentWidth = itemWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    private static func collapseFusedWithOverflowBadge(
        wrappedRows: [[IndicatorLegendItem]],
        visibleRowCount: Int,
        mainFrame: CGRect
    ) -> [[IndicatorLegendItem]] {
        let prefixRows = Array(wrappedRows.prefix(visibleRowCount - 1))
        let lastRowIndex = visibleRowCount - 1
        var tailItems = wrappedRows[lastRowIndex]
        var hiddenCount = wrappedRows.dropFirst(visibleRowCount).reduce(0) { $0 + $1.count }
        let maxRowWidth = fusedRowOriginAndWidth(rowIndex: lastRowIndex, mainFrame: mainFrame).width

        while true {
            let badge = IndicatorLegendItem(text: "+\(hiddenCount)", colorRole: .text)
            let candidate = tailItems + [badge]
            if rowItemsWidth(candidate) <= maxRowWidth || tailItems.isEmpty {
                tailItems = candidate
                break
            }
            tailItems.removeLast()
            hiddenCount += 1
        }
        return prefixRows + [tailItems]
    }

    private static func makeFusedLegendRows(
        from itemRows: [[IndicatorLegendItem]],
        mainFrame: CGRect,
        singleRowHeight: CGFloat
    ) -> [IndicatorLegendRow] {
        let firstRowTopPad = max(2, floor((singleRowHeight - MainLegendMetrics.rowHeight) * 0.5))
        return itemRows.enumerated().map { rowIndex, rowItems in
            let rowSpan = fusedRowOriginAndWidth(rowIndex: rowIndex, mainFrame: mainFrame)
            let rowY: CGFloat
            if rowIndex == 0 {
                rowY = mainFrame.minY + firstRowTopPad
            } else {
                rowY = mainFrame.minY
                    + MainLegendMetrics.fusedTopPad
                    + CGFloat(rowIndex) * (MainLegendMetrics.rowHeight + MainLegendMetrics.rowGap)
            }
            let frame = CGRect(
                x: rowSpan.x,
                y: rowY,
                width: rowSpan.width,
                height: MainLegendMetrics.rowHeight
            )
            return IndicatorLegendRow(items: rowItems, frame: frame)
        }
    }
}
