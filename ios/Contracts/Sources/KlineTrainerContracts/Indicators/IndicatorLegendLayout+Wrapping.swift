import CoreGraphics
import Foundation

public struct MainLegendBandLayout: Equatable, Sendable {
    public let rows: [IndicatorLegendRow]
    public let safeBandHeight: CGFloat
    public let hitRect: CGRect
    public let hasOverflow: Bool
    public let isExpanded: Bool
    public let overflowBadgeRect: CGRect?
    public let toggleIconRect: CGRect
    public let topBarRect: CGRect

    public init(
        rows: [IndicatorLegendRow],
        safeBandHeight: CGFloat,
        hitRect: CGRect,
        hasOverflow: Bool,
        isExpanded: Bool,
        overflowBadgeRect: CGRect? = nil,
        toggleIconRect: CGRect = .zero,
        topBarRect: CGRect = .zero
    ) {
        self.rows = rows
        self.safeBandHeight = safeBandHeight
        self.hitRect = hitRect
        self.hasOverflow = hasOverflow
        self.isExpanded = isExpanded
        self.overflowBadgeRect = overflowBadgeRect
        self.toggleIconRect = toggleIconRect
        self.topBarRect = topBarRect
    }
}

extension IndicatorLegendLayout {

    private enum MainLegendMetrics {
        static let fontSize: CGFloat = 10
        static let leftPad: CGFloat = 6
        static let rightPad: CGFloat = 8
        static let periodReserveWidth: CGFloat = 52
        static let itemGap: CGFloat = 8
        static let rowHeight: CGFloat = 14
        static let rowGap: CGFloat = 2
        static let topPad: CGFloat = 4
        static let bottomPad: CGFloat = 3
        static let maxCollapsedRows: Int = 2
        static let maxBandHeightRatio: CGFloat = 0.22
        static let fusedLeadingPeriodReserve: CGFloat = 54
        static let fusedTrailingToggleReserve: CGFloat = 32
        static let fusedMinSingleRowHeight: CGFloat = 24
        static let fusedTopPad: CGFloat = 5
        static let fusedBottomPad: CGFloat = 5
        static let fusedMaxBandHeightRatio: CGFloat = 0.26
    }

    /// 平台无关的保守字宽估算（ASCII/数字按 `0.72 * fontSize`，中文/全角按 `1.22 * fontSize`）。
    public static func measureTextWidth(_ text: String, fontSize: CGFloat = 10) -> CGFloat {
        guard fontSize.isFinite, fontSize > 0, !text.isEmpty else { return 0 }
        var width: CGFloat = 0
        for character in text {
            let factor: CGFloat = character.unicodeScalars.allSatisfy(\.isASCII) ? 0.72 : 1.22
            width += factor * fontSize
        }
        return width
    }

    /// 主图顶部图例安全带与多行折行/展开排版纯函数。
    public static func resolveMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        expanded: Bool,
        hasPeriodLabel: Bool,
        expandedMaxHeight: CGFloat? = nil,
        topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod
    ) -> MainLegendBandLayout {
        if topBarStyle == .fusedLeadingPeriodTrailingToggle {
            return resolveFusedMainBand(
                items: items,
                mainFrame: mainFrame,
                expanded: expanded,
                expandedMaxHeight: expandedMaxHeight
            )
        }
        guard mainFrame.width.isFinite, mainFrame.height.isFinite,
              mainFrame.width > 0, mainFrame.height > 0 else {
            return MainLegendBandLayout(
                rows: [], safeBandHeight: 0, hitRect: .zero, hasOverflow: false, isExpanded: false
            )
        }
        let maxSafeBandHeight = floor(mainFrame.height * MainLegendMetrics.maxBandHeightRatio)
        guard maxSafeBandHeight >= MainLegendMetrics.rowHeight else {
            return MainLegendBandLayout(
                rows: [], safeBandHeight: 0, hitRect: .zero, hasOverflow: false, isExpanded: false
            )
        }
        guard !items.isEmpty else {
            let emptyBandHeight = hasPeriodLabel ? min(maxSafeBandHeight, bandHeight(forRowCount: 1)) : 0
            return MainLegendBandLayout(
                rows: [], safeBandHeight: emptyBandHeight, hitRect: .zero, hasOverflow: false, isExpanded: false
            )
        }

        let wrappedRows = wrapMainItems(items, mainFrame: mainFrame, hasPeriodLabel: hasPeriodLabel)
        let twoRowHeight = bandHeight(forRowCount: MainLegendMetrics.maxCollapsedRows)
        let collapsedRowCap = (wrappedRows.count >= MainLegendMetrics.maxCollapsedRows && twoRowHeight <= maxSafeBandHeight)
            ? MainLegendMetrics.maxCollapsedRows
            : 1
        let collapsedVisibleCount = min(wrappedRows.count, collapsedRowCap)
        let safeBandHeight = min(maxSafeBandHeight, bandHeight(forRowCount: collapsedVisibleCount))
        let hasOverflow = wrappedRows.count > collapsedVisibleCount

        let collapsedItemRows = hasOverflow
            ? collapseWithOverflowBadge(
                wrappedRows: wrappedRows,
                visibleRowCount: collapsedVisibleCount,
                mainFrame: mainFrame,
                hasPeriodLabel: hasPeriodLabel
            )
            : wrappedRows

        let isExpanded = expanded && hasOverflow
        let expandedRows = (isExpanded && hasPeriodLabel)
            ? wrapMainItems(items, mainFrame: mainFrame, hasPeriodLabel: hasPeriodLabel, reservePeriodOnAllRows: true)
            : wrappedRows
        let activeItemRows = isExpanded ? expandedRows : collapsedItemRows
        let rows = makeLegendRows(
            from: activeItemRows,
            mainFrame: mainFrame,
            hasPeriodLabel: hasPeriodLabel,
            reservePeriodOnAllRows: isExpanded
        )
        let expandedCapHeight: CGFloat
        if let expandedMaxHeight, expandedMaxHeight.isFinite {
            expandedCapHeight = max(mainFrame.height, expandedMaxHeight)
        } else {
            expandedCapHeight = mainFrame.height
        }
        let hitHeight = isExpanded
            ? min(expandedCapHeight, bandHeight(forRowCount: rows.count))
            : safeBandHeight
        let hitRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: hitHeight)

        return MainLegendBandLayout(
            rows: rows,
            safeBandHeight: safeBandHeight,
            hitRect: hitRect,
            hasOverflow: hasOverflow,
            isExpanded: isExpanded
        )
    }

    /// 展开态超出 `hitRect` 底边时的最大可滚动偏移（`0` 表示全部行均已在 `hitRect` 内可见）。
    public static func maxExpandedScrollOffset(rows: [IndicatorLegendRow], hitRect: CGRect) -> CGFloat {
        guard !rows.isEmpty,
              hitRect.width.isFinite, hitRect.height.isFinite,
              hitRect.width > 0, hitRect.height > 0,
              hitRect.maxY.isFinite,
              let bottomOfRows = rows.map(\.frame.maxY).max(),
              bottomOfRows.isFinite else {
            return 0
        }
        return max(0, bottomOfRows + MainLegendMetrics.bottomPad - hitRect.maxY)
    }

    /// 展开态最大可滚动偏移便捷重载（未展开时恒为 `0`）。
    public static func maxExpandedScrollOffset(for legend: IndicatorLegendData) -> CGFloat {
        guard legend.isMainExpanded else { return 0 }
        return maxExpandedScrollOffset(rows: legend.mainRows, hitRect: legend.mainHitRect)
    }

    private static func wrapMainItems(
        _ items: [IndicatorLegendItem],
        mainFrame: CGRect,
        hasPeriodLabel: Bool,
        reservePeriodOnAllRows: Bool = false
    ) -> [[IndicatorLegendItem]] {
        var rows: [[IndicatorLegendItem]] = []
        var currentRow: [IndicatorLegendItem] = []
        var currentWidth: CGFloat = 0

        for item in items {
            let itemWidth = measureTextWidth(item.text, fontSize: MainLegendMetrics.fontSize)
            let rowIndex = rows.count
            let maxRowWidth = availableRowWidth(
                rowIndex: rowIndex,
                mainFrame: mainFrame,
                hasPeriodLabel: hasPeriodLabel,
                reservePeriodOnAllRows: reservePeriodOnAllRows
            )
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

    private static func collapseWithOverflowBadge(
        wrappedRows: [[IndicatorLegendItem]],
        visibleRowCount: Int,
        mainFrame: CGRect,
        hasPeriodLabel: Bool
    ) -> [[IndicatorLegendItem]] {
        let prefixRows = Array(wrappedRows.prefix(visibleRowCount - 1))
        let lastRowIndex = visibleRowCount - 1
        var tailItems = wrappedRows[lastRowIndex]
        var hiddenCount = wrappedRows.dropFirst(visibleRowCount).reduce(0) { $0 + $1.count }
        let maxRowWidth = availableRowWidth(rowIndex: lastRowIndex, mainFrame: mainFrame, hasPeriodLabel: hasPeriodLabel)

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

    private static func makeLegendRows(
        from itemRows: [[IndicatorLegendItem]],
        mainFrame: CGRect,
        hasPeriodLabel: Bool,
        reservePeriodOnAllRows: Bool = false
    ) -> [IndicatorLegendRow] {
        itemRows.enumerated().map { rowIndex, rowItems in
            let rowWidth = availableRowWidth(
                rowIndex: rowIndex,
                mainFrame: mainFrame,
                hasPeriodLabel: hasPeriodLabel,
                reservePeriodOnAllRows: reservePeriodOnAllRows
            )
            let rowY = mainFrame.minY
                + MainLegendMetrics.topPad
                + CGFloat(rowIndex) * (MainLegendMetrics.rowHeight + MainLegendMetrics.rowGap)
            let frame = CGRect(
                x: mainFrame.minX + MainLegendMetrics.leftPad,
                y: rowY,
                width: rowWidth,
                height: MainLegendMetrics.rowHeight
            )
            return IndicatorLegendRow(items: rowItems, frame: frame)
        }
    }

    private static func availableRowWidth(
        rowIndex: Int,
        mainFrame: CGRect,
        hasPeriodLabel: Bool,
        reservePeriodOnAllRows: Bool = false
    ) -> CGFloat {
        let needsPeriodReserve = hasPeriodLabel && (rowIndex == 0 || reservePeriodOnAllRows)
        let rightReserve = needsPeriodReserve
            ? MainLegendMetrics.periodReserveWidth
            : MainLegendMetrics.rightPad
        return max(0, mainFrame.width - MainLegendMetrics.leftPad - rightReserve)
    }

    private static func rowItemsWidth(_ items: [IndicatorLegendItem]) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        let totalText = items.reduce(CGFloat(0)) { partial, item in
            partial + measureTextWidth(item.text, fontSize: MainLegendMetrics.fontSize)
        }
        return totalText + CGFloat(max(0, items.count - 1)) * MainLegendMetrics.itemGap
    }

    private static func bandHeight(forRowCount rowCount: Int) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        return MainLegendMetrics.topPad
            + CGFloat(rowCount) * MainLegendMetrics.rowHeight
            + CGFloat(max(0, rowCount - 1)) * MainLegendMetrics.rowGap
            + MainLegendMetrics.bottomPad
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

    private static func resolveFusedMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        expanded: Bool,
        expandedMaxHeight: CGFloat?
    ) -> MainLegendBandLayout {
        let minFusedWidth = MainLegendMetrics.fusedLeadingPeriodReserve + MainLegendMetrics.fusedTrailingToggleReserve
        guard mainFrame.width.isFinite, mainFrame.height.isFinite,
              mainFrame.width > minFusedWidth, mainFrame.height >= 40 else {
            return MainLegendBandLayout(
                rows: [], safeBandHeight: 0, hitRect: .zero, hasOverflow: false, isExpanded: false
            )
        }

        let singleRowHeight: CGFloat
        let maxSafeBandHeight: CGFloat
        if mainFrame.height >= 93 {
            singleRowHeight = MainLegendMetrics.fusedMinSingleRowHeight
            maxSafeBandHeight = floor(mainFrame.height * MainLegendMetrics.fusedMaxBandHeightRatio)
        } else {
            let compact = min(24, max(18, floor(mainFrame.height * 0.45)))
            singleRowHeight = min(mainFrame.height - 20, compact)
            maxSafeBandHeight = singleRowHeight
        }

        let toggleRect = CGRect(
            x: mainFrame.maxX - MainLegendMetrics.fusedTrailingToggleReserve,
            y: mainFrame.minY,
            width: MainLegendMetrics.fusedTrailingToggleReserve,
            height: min(singleRowHeight, MainLegendMetrics.fusedMinSingleRowHeight)
        )

        guard !items.isEmpty else {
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

        let wrappedRows = wrapFusedMainItems(items, mainFrame: mainFrame)
        let twoRowHeight = fusedBandHeight(forRowCount: MainLegendMetrics.maxCollapsedRows, singleRowHeight: singleRowHeight)
        let collapsedRowCap = (mainFrame.height >= 93
            && wrappedRows.count >= MainLegendMetrics.maxCollapsedRows
            && twoRowHeight <= maxSafeBandHeight)
            ? MainLegendMetrics.maxCollapsedRows
            : 1
        let collapsedVisibleCount = min(wrappedRows.count, collapsedRowCap)
        let safeBandHeight = min(
            maxSafeBandHeight,
            fusedBandHeight(forRowCount: collapsedVisibleCount, singleRowHeight: singleRowHeight)
        )
        let hasOverflow = wrappedRows.count > collapsedVisibleCount

        let collapsedItemRows = hasOverflow
            ? collapseFusedWithOverflowBadge(
                wrappedRows: wrappedRows,
                visibleRowCount: collapsedVisibleCount,
                mainFrame: mainFrame
            )
            : wrappedRows

        let isExpanded = expanded && hasOverflow
        let activeItemRows = isExpanded ? wrappedRows : collapsedItemRows
        let rows = makeFusedLegendRows(
            from: activeItemRows,
            mainFrame: mainFrame,
            singleRowHeight: singleRowHeight
        )

        let expandedCapHeight: CGFloat
        if let expandedMaxHeight, expandedMaxHeight.isFinite {
            expandedCapHeight = max(mainFrame.height, expandedMaxHeight)
        } else {
            expandedCapHeight = mainFrame.height
        }
        let hitHeight = isExpanded
            ? min(expandedCapHeight, fusedBandHeight(forRowCount: rows.count, singleRowHeight: singleRowHeight))
            : safeBandHeight
        let hitRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: hitHeight)
        let topBarRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: safeBandHeight)

        let overflowBadgeRect: CGRect?
        if hasOverflow && !isExpanded, let lastRow = rows.last, let badge = lastRow.items.last {
            let prefixItems = Array(lastRow.items.dropLast())
            let prefixWidth = rowItemsWidth(prefixItems)
            let badgeStartOffset = prefixItems.isEmpty ? 0 : (prefixWidth + MainLegendMetrics.itemGap)
            let rawBadgeWidth = measureTextWidth(badge.text, fontSize: MainLegendMetrics.fontSize)
            let slop: CGFloat = 4
            let rawX = lastRow.frame.minX + badgeStartOffset - slop
            let rawY = lastRow.frame.minY - slop
            let rawW = rawBadgeWidth + slop * 2
            let rawH = MainLegendMetrics.rowHeight + slop * 2
            let rawRect = CGRect(x: rawX, y: rawY, width: rawW, height: rawH)
            let allowedRight = (rows.count == 1) ? toggleRect.minX : topBarRect.maxX
            let safeContainer = CGRect(
                x: topBarRect.minX,
                y: topBarRect.minY,
                width: max(0, allowedRight - topBarRect.minX),
                height: topBarRect.height
            )
            let clamped = rawRect.intersection(safeContainer)
            overflowBadgeRect = (!clamped.isNull && !clamped.isEmpty) ? clamped : nil
        } else {
            overflowBadgeRect = nil
        }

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

    private static func fusedRowOriginAndWidth(rowIndex: Int, mainFrame: CGRect) -> (x: CGFloat, width: CGFloat) {
        if rowIndex == 0 {
            let x = mainFrame.minX + MainLegendMetrics.fusedLeadingPeriodReserve
            let width = max(0, mainFrame.width - MainLegendMetrics.fusedLeadingPeriodReserve - MainLegendMetrics.fusedTrailingToggleReserve)
            return (x, width)
        } else {
            let x = mainFrame.minX + MainLegendMetrics.leftPad
            let width = max(0, mainFrame.width - MainLegendMetrics.leftPad - MainLegendMetrics.rightPad)
            return (x, width)
        }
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
