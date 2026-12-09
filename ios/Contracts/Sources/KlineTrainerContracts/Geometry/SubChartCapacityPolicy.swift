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
        panelHeight: CGFloat? = nil
    ) -> Int {
        switch formFactor {
        case .largeTabletOrDesktop:
            guard let panelHeight, panelHeight.isFinite else {
                return fullCapacityMax
            }
            if panelHeight >= 300 { return 4 }
            if panelHeight >= 230 { return 3 }
            if panelHeight >= 160 { return 2 }
            if panelHeight >= 110 { return 1 }
            return 0
        case .compactPhone:
            switch paneMode {
            case .single:
                return fullCapacityMax
            case .dual:
                return phonePortraitDualOrLandscapeMax
            }
        }
    }

    public static func orientation(boundsSize: CGSize) -> ScreenOrientation {
        boundsSize.width > boundsSize.height ? .landscape : .portrait
    }

    public static func formFactor(isRegularWidthAndHeight: Bool) -> ScreenFormFactor {
        isRegularWidthAndHeight ? .largeTabletOrDesktop : .compactPhone
    }
}
