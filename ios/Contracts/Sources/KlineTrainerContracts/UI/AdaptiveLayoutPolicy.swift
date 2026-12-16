import CoreGraphics
import Foundation

/// Home page responsive layout breakpoint mode derived from actual container logical width.
public enum HomeLayoutMode: Equatable, Sendable {
    case compactSingleColumn
    case centeredSingleColumn(maxWidth: CGFloat)

    public var contentMaxWidth: CGFloat? {
        switch self {
        case .compactSingleColumn:
            return nil
        case .centeredSingleColumn(let maxWidth):
            return maxWidth
        }
    }
}

public enum HomeLayoutMetrics {
    public static func mode(forWidth width: CGFloat) -> HomeLayoutMode {
        guard width.isFinite else { return .compactSingleColumn }
        if width >= 960 {
            return .centeredSingleColumn(maxWidth: 840)
        }
        if width >= 700 {
            return .centeredSingleColumn(maxWidth: 700)
        }
        return .compactSingleColumn
    }
}

/// Analytics page responsive grid metrics.
public enum AnalyticsLayoutMetrics {
    public static let maxContentWidth: CGFloat = 1160

    public static func gridColumns(forWidth width: CGFloat) -> Int {
        guard width.isFinite else { return 1 }
        return width >= 760 ? 2 : 1
    }
}

/// Settlement view responsive layout mode derived from container logical width.
public enum SettlementLayoutMode: Equatable, Sendable {
    case compactSingleColumn
    case centeredSingleColumn(maxWidth: CGFloat)
    case twoColumn(spacing: CGFloat)
}

public enum SettlementLayoutMetrics {
    public static func mode(forWidth width: CGFloat) -> SettlementLayoutMode {
        guard width.isFinite else { return .compactSingleColumn }
        if width >= 780 {
            return .twoColumn(spacing: 24)
        }
        if width >= 600 {
            return .centeredSingleColumn(maxWidth: 640)
        }
        return .compactSingleColumn
    }

    public static func confirmButtonMaxWidth(forWidth width: CGFloat) -> CGFloat? {
        guard width.isFinite, width >= 600 else { return nil }
        return 420
    }
}

/// Logical modal kind for iOS 17.6-compatible iPad sheet preferred sizing.
public enum AdaptiveSheetKind: Equatable, Sendable {
    case settings
    case cacheManagement
    case periodQuick
    case indicatorQuick
    case appearanceQuick
    case settlement
}

public enum AdaptiveSheetSizing {
    public static func usesPresentationDetents(for deviceFamily: AppDeviceFamily) -> Bool {
        deviceFamily == .phone
    }

    public static func preferredSize(
        for kind: AdaptiveSheetKind,
        windowSize: CGSize?
    ) -> CGSize {
        let ideal: CGSize
        switch kind {
        case .settings:
            ideal = CGSize(width: 720, height: 760)
        case .cacheManagement:
            ideal = CGSize(width: 680, height: 700)
        case .periodQuick:
            ideal = CGSize(width: 600, height: 620)
        case .indicatorQuick:
            ideal = CGSize(width: 700, height: 680)
        case .appearanceQuick:
            ideal = CGSize(width: 660, height: 680)
        case .settlement:
            ideal = CGSize(width: 760, height: 740)
        }
        guard let windowSize,
              windowSize.width.isFinite,
              windowSize.height.isFinite,
              windowSize.width > 0,
              windowSize.height > 0 else {
            return ideal
        }
        return CGSize(
            width: min(ideal.width, floor(windowSize.width * 0.90)),
            height: min(ideal.height, floor(windowSize.height * 0.90))
        )
    }
}

/// Adaptive breakpoint policy for iPad multi-grid column availability (Split View / Slide Over safe).
public enum MultiGridAdaptivePolicy {
    public static let minimumMultiGridWidth: CGFloat = 560
    public static let minimumThreeColumnWidth: CGFloat = 720
    public static let minimumMultiGridHeight: CGFloat = 420

    public static func maxAllowedColumns(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        isCompactHorizontalSizeClass: Bool
    ) -> Int? {
        guard deviceFamily == .padOrDesktop,
              !isCompactHorizontalSizeClass,
              containerSize.width.isFinite,
              containerSize.height.isFinite,
              containerSize.width >= minimumMultiGridWidth,
              containerSize.height >= minimumMultiGridHeight else {
            return nil
        }
        return containerSize.width >= minimumThreeColumnWidth ? 3 : 2
    }
}
