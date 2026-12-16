import CoreGraphics
import Foundation

public struct MainLegendBandLayout: Equatable, Sendable {
    public let rows: [IndicatorLegendRow]
    public let safeBandHeight: CGFloat
    public let hitRect: CGRect
    public let mainScrollRect: CGRect
    public let mainContentWidth: CGFloat
    public let maxHorizontalScrollOffset: CGFloat
    public let hasOverflow: Bool
    public let toggleIconRect: CGRect
    public let topBarRect: CGRect

    public static let empty = MainLegendBandLayout(
        rows: [],
        safeBandHeight: 0,
        hitRect: .zero,
        mainScrollRect: .zero,
        mainContentWidth: 0,
        maxHorizontalScrollOffset: 0,
        hasOverflow: false
    )

    public init(
        rows: [IndicatorLegendRow],
        safeBandHeight: CGFloat,
        hitRect: CGRect,
        mainScrollRect: CGRect = .zero,
        mainContentWidth: CGFloat = 0,
        maxHorizontalScrollOffset: CGFloat = 0,
        hasOverflow: Bool,
        toggleIconRect: CGRect = .zero,
        topBarRect: CGRect = .zero
    ) {
        self.rows = rows
        self.safeBandHeight = safeBandHeight
        self.hitRect = hitRect
        self.mainScrollRect = mainScrollRect
        self.mainContentWidth = mainContentWidth
        self.maxHorizontalScrollOffset = maxHorizontalScrollOffset
        self.hasOverflow = hasOverflow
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
        static let topPad: CGFloat = 4
        static let bottomPad: CGFloat = 3
        static let maxBandHeightRatio: CGFloat = 0.22
        static let fusedLeadingPeriodReserve: CGFloat = 54
        static let fusedTrailingToggleReserve: CGFloat = 32
        static let fusedMinSingleRowHeight: CGFloat = 24
        static let compactFontSize: CGFloat = 8.5
        static let compactItemGap: CGFloat = 4
        static let compactFusedLeadingPeriodReserve: CGFloat = 42
        static let compactFusedTrailingToggleReserve: CGFloat = 38
        static let minInteractiveBandHeight: CGFloat = 14
    }

    public static func measureTextWidth(_ text: String, fontSize: CGFloat = 10) -> CGFloat {
        guard fontSize.isFinite, fontSize > 0, !text.isEmpty else { return 0 }
        var width: CGFloat = 0
        for character in text {
            let factor: CGFloat = character.unicodeScalars.allSatisfy(\.isASCII) ? 0.72 : 1.22
            width += fontSize * factor
        }
        return width
    }

    public static func singleRowContentWidth(
        _ items: [IndicatorLegendItem],
        fontSize: CGFloat = 10,
        itemGap: CGFloat = 8
    ) -> CGFloat {
        rowItemsWidth(items, fontSize: fontSize, itemGap: itemGap)
    }

    public static func maxHorizontalScrollOffset(contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        guard contentWidth.isFinite, viewportWidth.isFinite,
              contentWidth > 0, viewportWidth > 0 else {
            return 0
        }
        return max(0, contentWidth - viewportWidth)
    }

    public static func maxHorizontalScrollOffset(for legend: IndicatorLegendData) -> CGFloat {
        maxHorizontalScrollOffset(
            contentWidth: legend.mainContentWidth,
            viewportWidth: legend.mainScrollRect.width
        )
    }

    public static func clampedHorizontalScrollOffset(_ offset: CGFloat, for legend: IndicatorLegendData) -> CGFloat {
        guard offset.isFinite else { return 0 }
        return min(max(0, offset), maxHorizontalScrollOffset(for: legend))
    }

    public static func shouldBeginHorizontalLegendPan(at point: CGPoint, legend: IndicatorLegendData) -> Bool {
        guard point.x.isFinite, point.y.isFinite,
              legend.mainSafeBandHeight >= MainLegendMetrics.minInteractiveBandHeight,
              legend.maxHorizontalScrollOffset > 0 else {
            return false
        }
        return legend.mainScrollRect.contains(point)
    }

    /// 主图顶部恒定单行图例排版纯函数（支持横向裁剪与安全滚动范围计算）。
    public static func resolveMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        hasPeriodLabel: Bool,
        topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod,
        compactMainLegend: Bool = false
    ) -> MainLegendBandLayout {
        if topBarStyle == .fusedLeadingPeriodTrailingToggle {
            return resolveFusedMainBand(
                items: items,
                mainFrame: mainFrame,
                compactMainLegend: compactMainLegend
            )
        }
        let effectiveHasPeriodLabel = (topBarStyle == .legendOnly) ? false : hasPeriodLabel
        return resolveLegacyMainBand(
            items: items,
            mainFrame: mainFrame,
            hasPeriodLabel: effectiveHasPeriodLabel,
            exposesTopBarRect: topBarStyle == .legendOnly
        )
    }

    private static func resolveLegacyMainBand(
        items: [IndicatorLegendItem],
        mainFrame: CGRect,
        hasPeriodLabel: Bool,
        exposesTopBarRect: Bool = false
    ) -> MainLegendBandLayout {
        guard mainFrame.width.isFinite, mainFrame.height.isFinite,
              mainFrame.width > 0, mainFrame.height > 0 else {
            return .empty
        }
        let maxSafeBandHeight = floor(mainFrame.height * MainLegendMetrics.maxBandHeightRatio)
        guard maxSafeBandHeight >= MainLegendMetrics.rowHeight else {
            return .empty
        }
        let singleBandHeight = min(maxSafeBandHeight, bandHeight(forRowCount: 1))
        guard !items.isEmpty else {
            let emptyBandHeight = hasPeriodLabel ? singleBandHeight : 0
            return MainLegendBandLayout(
                rows: [],
                safeBandHeight: emptyBandHeight,
                hitRect: .zero,
                mainScrollRect: .zero,
                mainContentWidth: 0,
                maxHorizontalScrollOffset: 0,
                hasOverflow: false
            )
        }

        let rightReserve = hasPeriodLabel ? MainLegendMetrics.periodReserveWidth : MainLegendMetrics.rightPad
        let rowX = mainFrame.minX + MainLegendMetrics.leftPad
        let rowWidth = max(0, mainFrame.width - MainLegendMetrics.leftPad - rightReserve)
        let rowFrame = CGRect(
            x: rowX,
            y: mainFrame.minY + MainLegendMetrics.topPad,
            width: rowWidth,
            height: MainLegendMetrics.rowHeight
        )
        let mainScrollRect = CGRect(x: rowX, y: mainFrame.minY, width: rowWidth, height: singleBandHeight)
        let contentWidth = singleRowContentWidth(items)
        let maxScroll = maxHorizontalScrollOffset(contentWidth: contentWidth, viewportWidth: mainScrollRect.width)
        let hitRect = CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: singleBandHeight)

        return MainLegendBandLayout(
            rows: [IndicatorLegendRow(items: items, frame: rowFrame)],
            safeBandHeight: singleBandHeight,
            hitRect: hitRect,
            mainScrollRect: mainScrollRect,
            mainContentWidth: contentWidth,
            maxHorizontalScrollOffset: maxScroll,
            hasOverflow: maxScroll > 0,
            topBarRect: exposesTopBarRect ? hitRect : .zero
        )
    }

    static func rowItemsWidth(
        _ items: [IndicatorLegendItem],
        fontSize: CGFloat = MainLegendMetrics.fontSize,
        itemGap: CGFloat = MainLegendMetrics.itemGap
    ) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        let totalText = items.reduce(CGFloat(0)) { partial, item in
            partial + measureTextWidth(item.text, fontSize: fontSize)
        }
        return totalText + CGFloat(max(0, items.count - 1)) * itemGap
    }

    private static func bandHeight(forRowCount rowCount: Int) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        return MainLegendMetrics.topPad
            + CGFloat(rowCount) * MainLegendMetrics.rowHeight
            + MainLegendMetrics.bottomPad
    }
}
