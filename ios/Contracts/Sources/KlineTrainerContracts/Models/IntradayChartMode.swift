import Foundation

/// Session-transient per-panel intraday view mode (`WP-A7`).
/// Orthogonal to `Models.Period` so 9-period v3 contracts, `CONTRACT_VERSION`, and AppDB remain untouched.
public enum IntradayChartMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off
    case oneDay
    case fiveDay

    public var isActive: Bool {
        self != .off
    }

    public var dayCount: Int {
        switch self {
        case .off: return 0
        case .oneDay: return 1
        case .fiveDay: return 5
        }
    }

    public var shortLabel: String {
        switch self {
        case .off: return ""
        case .oneDay: return "分时"
        case .fiveDay: return "五日"
        }
    }

    public var fullLabel: String {
        switch self {
        case .off: return "K线"
        case .oneDay: return "当日分时"
        case .fiveDay: return "五日分时"
        }
    }

    public var nextCycleMode: IntradayChartMode {
        switch self {
        case .off: return .oneDay
        case .oneDay: return .fiveDay
        case .fiveDay: return .off
        }
    }
}
