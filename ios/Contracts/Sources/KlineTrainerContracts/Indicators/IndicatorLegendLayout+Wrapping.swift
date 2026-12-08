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

    enum MainLegendMetrics {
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
        let effectiveHasPeriodLabel = (topBarStyle == .legendOnly) ? false : hasPeriodLabel
        return resolveLegacyMainBand(
            items: items,
            mainFrame: mainFrame,
            expanded: expanded,
            hasPeriodLabel: effectiveHasPeriodLabel,
            expandedMaxHeight: expandedMaxHeight
        )
    }

    private static func resolveLegacyMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        expanded: Bool,
        hasPeriodLabel: Bool,
        expandedMaxHeight: CGFloat?
    ) -> MainLegendBandLayout {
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
        let isExpanded = expanded && hasOverflow
        let rows = resolveLegacyVisibleRows(
            items: items,
            wrappedRows: wrappedRows,
            collapsedVisibleCount: collapsedVisibleCount,
            isExpanded: isExpanded,
            mainFrame: mainFrame,
            hasPeriodLabel: hasPeriodLabel
        )
        let expandedCapHeight = resolvedExpandedCapHeight(mainFrame: mainFrame, expandedMaxHeight: expandedMaxHeight)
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

    private static func resolveLegacyVisibleRows(
        items: [IndicatorLegendItem],
        wrappedRows: [[IndicatorLegendItem]],
        collapsedVisibleCount: Int,
        isExpanded: Bool,
        mainFrame: CGRect,
        hasPeriodLabel: Bool
    ) -> [IndicatorLegendRow] {
        let hasOverflow = wrappedRows.count > collapsedVisibleCount
        let activeItemRows: [[IndicatorLegendItem]]
        if isExpanded {
            activeItemRows = hasPeriodLabel
                ? wrapMainItems(items, mainFrame: mainFrame, hasPeriodLabel: hasPeriodLabel, reservePeriodOnAllRows: true)
                : wrappedRows
        } else if hasOverflow {
            activeItemRows = collapseWithOverflowBadge(
                wrappedRows: wrappedRows,
                visibleRowCount: collapsedVisibleCount,
                mainFrame: mainFrame,
                hasPeriodLabel: hasPeriodLabel
            )
        } else {
            activeItemRows = wrappedRows
        }
        return makeLegendRows(
            from: activeItemRows,
            mainFrame: mainFrame,
            hasPeriodLabel: hasPeriodLabel,
            reservePeriodOnAllRows: isExpanded
        )
    }

    static func resolvedExpandedCapHeight(mainFrame: CGRect, expandedMaxHeight: CGFloat?) -> CGFloat {
        if let expandedMaxHeight, expandedMaxHeight.isFinite {
            return max(mainFrame.height, expandedMaxHeight)
        }
        return mainFrame.height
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

    static func rowItemsWidth(_ items: [IndicatorLegendItem]) -> CGFloat {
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
}
