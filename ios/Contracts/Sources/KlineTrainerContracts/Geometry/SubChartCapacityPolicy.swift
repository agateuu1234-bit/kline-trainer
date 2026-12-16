import CoreGraphics

/// B2.6 §1.5: 副图动态容量策略（纯函数，为 D1.6 横屏及 D2 iPad 大屏预留）。
public enum SubChartCapacityPolicy {

    public enum ScreenOrientation: Equatable, Sendable {
        case portrait
        case landscape
    }

    public enum ScreenFormFactor: Equatable, Sendable {
        case compactPhone
        case largeTabletOrDesktop
    }

    public static let phonePortraitDualOrLandscapeMax = 2
    public static let fullCapacityMax = 4

    /// 按屏幕形态、方向、面板高度与单双屏决定当前最多渲染的副图槽位数。
    public static func maxVisibleSubCharts(
        paneMode: PaneDisplayMode,
        orientation: ScreenOrientation = .portrait,
        formFactor: ScreenFormFactor = .compactPhone,
        panelHeight: CGFloat? = nil,
        customConfig: PadSubChartCapacityConfig = .default,
        dualPaneAxis: DualPaneLayoutAxis? = nil
    ) -> Int {
        switch formFactor {
        case .largeTabletOrDesktop:
            let effectiveAxis = dualPaneAxis ?? (orientation == .landscape ? .horizontal : .vertical)
            let rowBucket = SubChartGridRowBucket.from(paneMode: paneMode, dualPaneAxis: effectiveAxis)
            if let fixedLimit = customConfig.preference(for: orientation, rows: rowBucket).fixedLimit {
                return min(max(fixedLimit, 0), fullCapacityMax)
            }
            return maxLargeTabletSubCharts(paneMode: paneMode, panelHeight: panelHeight)
        case .compactPhone:
            switch paneMode {
            case .single:
                return fullCapacityMax
            case .dual:
                return phonePortraitDualOrLandscapeMax
            case .multiGrid(let template):
                return template.cellCount >= 2 ? phonePortraitDualOrLandscapeMax : fullCapacityMax
            }
        }
    }

    private static func maxLargeTabletSubCharts(
        paneMode: PaneDisplayMode,
        panelHeight: CGFloat?
    ) -> Int {
        if case .multiGrid(let template) = paneMode {
            return maxMultiGridSubCharts(template: template, panelHeight: panelHeight)
        }
        guard let panelHeight, panelHeight.isFinite else {
            return fullCapacityMax
        }
        if panelHeight >= 300 { return 4 }
        if panelHeight >= 230 { return 3 }
        if panelHeight >= 160 { return 2 }
        if panelHeight >= 110 { return 1 }
        return 0
    }

    private static func maxMultiGridSubCharts(
        template: MultiGridTemplate,
        panelHeight: CGFloat?
    ) -> Int {
        guard let panelHeight, panelHeight.isFinite else {
            return template.rows >= 3 ? 1 : 2
        }
        if panelHeight >= 420 { return 4 }
        if panelHeight >= 370 { return 3 }
        if panelHeight >= 295 { return 2 }
        if panelHeight >= 210 { return 1 }
        return 0
    }

    public static func orientation(boundsSize: CGSize) -> ScreenOrientation {
        boundsSize.width > boundsSize.height ? .landscape : .portrait
    }

    public static func formFactor(isRegularWidthAndHeight: Bool) -> ScreenFormFactor {
        isRegularWidthAndHeight ? .largeTabletOrDesktop : .compactPhone
    }
}
