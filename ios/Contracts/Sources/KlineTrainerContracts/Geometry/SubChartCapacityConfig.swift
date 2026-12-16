import Foundation

/// Per-group sub-chart capacity preference for iPad layouts.
/// `.auto` preserves dynamic height-based degradation (`WP-A5`); `.zero`...`.four` enforce an explicit cap.
public enum SubChartCapacityPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case zero = "0"
    case one = "1"
    case two = "2"
    case three = "3"
    case four = "4"

    /// Explicit upper bound when set manually; `nil` when `.auto`.
    public var fixedLimit: Int? {
        switch self {
        case .auto: return nil
        case .zero: return 0
        case .one: return 1
        case .two: return 2
        case .three: return 3
        case .four: return 4
        }
    }

    public var displayTitle: String {
        switch self {
        case .auto: return "自动"
        case .zero: return "0"
        case .one: return "1"
        case .two: return "2"
        case .three: return "3"
        case .four: return "4"
        }
    }
}

/// Row-count bucket (`1行 / 2行 / 3行`) used to group iPad sub-chart capacity preferences.
public enum SubChartGridRowBucket: Int, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case oneRow = 1
    case twoRows = 2
    case threeRows = 3

    public var displayTitle: String {
        "\(rawValue) 行"
    }

    public static func from(
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis
    ) -> SubChartGridRowBucket {
        switch paneMode {
        case .single:
            return .oneRow
        case .dual:
            return dualPaneAxis == .horizontal ? .oneRow : .twoRows
        case .multiGrid(let template):
            if template.rows >= 3 { return .threeRows }
            if template.rows == 2 { return .twoRows }
            return .oneRow
        }
    }
}

/// Independent iPad sub-chart limit preferences grouped by orientation (`横屏/竖屏`) × row count (`1/2/3 行`).
/// Missing or unknown JSON fields decode losslessly as `.auto`.
public struct PadSubChartCapacityConfig: Codable, Equatable, Hashable, Sendable {
    public var portrait1Row: SubChartCapacityPreference
    public var portrait2Rows: SubChartCapacityPreference
    public var portrait3Rows: SubChartCapacityPreference
    public var landscape1Row: SubChartCapacityPreference
    public var landscape2Rows: SubChartCapacityPreference
    public var landscape3Rows: SubChartCapacityPreference

    public init(
        portrait1Row: SubChartCapacityPreference = .auto,
        portrait2Rows: SubChartCapacityPreference = .auto,
        portrait3Rows: SubChartCapacityPreference = .auto,
        landscape1Row: SubChartCapacityPreference = .auto,
        landscape2Rows: SubChartCapacityPreference = .auto,
        landscape3Rows: SubChartCapacityPreference = .auto
    ) {
        self.portrait1Row = portrait1Row
        self.portrait2Rows = portrait2Rows
        self.portrait3Rows = portrait3Rows
        self.landscape1Row = landscape1Row
        self.landscape2Rows = landscape2Rows
        self.landscape3Rows = landscape3Rows
    }

    public static let `default` = PadSubChartCapacityConfig()

    private enum CodingKeys: String, CodingKey {
        case portrait1Row
        case portrait2Rows
        case portrait3Rows
        case landscape1Row
        case landscape2Rows
        case landscape3Rows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decodePref(_ key: CodingKeys) throws -> SubChartCapacityPreference {
            let raw = try c.decodeIfPresent(String.self, forKey: key)
            return raw.flatMap(SubChartCapacityPreference.init(rawValue:)) ?? .auto
        }
        self.portrait1Row = try decodePref(.portrait1Row)
        self.portrait2Rows = try decodePref(.portrait2Rows)
        self.portrait3Rows = try decodePref(.portrait3Rows)
        self.landscape1Row = try decodePref(.landscape1Row)
        self.landscape2Rows = try decodePref(.landscape2Rows)
        self.landscape3Rows = try decodePref(.landscape3Rows)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(portrait1Row.rawValue, forKey: .portrait1Row)
        try c.encode(portrait2Rows.rawValue, forKey: .portrait2Rows)
        try c.encode(portrait3Rows.rawValue, forKey: .portrait3Rows)
        try c.encode(landscape1Row.rawValue, forKey: .landscape1Row)
        try c.encode(landscape2Rows.rawValue, forKey: .landscape2Rows)
        try c.encode(landscape3Rows.rawValue, forKey: .landscape3Rows)
    }

    public func preference(
        for orientation: SubChartCapacityPolicy.ScreenOrientation,
        rows: SubChartGridRowBucket
    ) -> SubChartCapacityPreference {
        switch (orientation, rows) {
        case (.portrait, .oneRow): return portrait1Row
        case (.portrait, .twoRows): return portrait2Rows
        case (.portrait, .threeRows): return portrait3Rows
        case (.landscape, .oneRow): return landscape1Row
        case (.landscape, .twoRows): return landscape2Rows
        case (.landscape, .threeRows): return landscape3Rows
        }
    }

    public mutating func setPreference(
        _ preference: SubChartCapacityPreference,
        for orientation: SubChartCapacityPolicy.ScreenOrientation,
        rows: SubChartGridRowBucket
    ) {
        switch (orientation, rows) {
        case (.portrait, .oneRow): portrait1Row = preference
        case (.portrait, .twoRows): portrait2Rows = preference
        case (.portrait, .threeRows): portrait3Rows = preference
        case (.landscape, .oneRow): landscape1Row = preference
        case (.landscape, .twoRows): landscape2Rows = preference
        case (.landscape, .threeRows): landscape3Rows = preference
        }
    }

    public func encodeJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeTolerant(from jsonString: String?) -> PadSubChartCapacityConfig {
        guard let jsonString,
              let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PadSubChartCapacityConfig.self, from: data) else {
            return .default
        }
        return decoded
    }
}
