import Foundation
import os.log

public enum DefaultPaneMode: String, Codable, Equatable, Hashable, Sendable {
    case dual
    case single
}

public struct PeriodPair: Codable, Equatable, Hashable, Sendable {
    public let upper: Period
    public let lower: Period

    public init(upper: Period, lower: Period) {
        self.upper = upper
        self.lower = lower
    }
}

public struct PeriodPaneReconcileResult: Equatable, Sendable {
    public let config: PeriodPaneConfig
    public let fallbackNotice: String?

    public init(config: PeriodPaneConfig, fallbackNotice: String?) {
        self.config = config
        self.fallbackNotice = fallbackNotice
    }
}

public struct PeriodPaneConfig: Codable, Equatable, Sendable {
    public static let schemaVersion: Int = 1
    public static let minimumEnabledCount: Int = 2
    public static let minimumEnabledBlockedMessage = "至少保留 2 个周期"

    public static let allPeriodsSmallToLarge: [Period] = [
        .m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly
    ]
    public static let allPeriodsLargeToSmall: [Period] = Array(allPeriodsSmallToLarge.reversed())
    public static let commonPreset: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]

    public static let `default` = PeriodPaneConfig(
        enabledOrder: commonPreset,
        defaultPaneMode: .dual,
        defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
        defaultSinglePeriod: .daily
    )

    private static let codingLogger = Logger(subsystem: "kline.trainer", category: "period-pane-config")

    public var enabledOrder: [Period]
    public var defaultPaneMode: DefaultPaneMode
    public var defaultDualPair: PeriodPair
    public var defaultSinglePeriod: Period

    public init(
        enabledOrder: [Period] = PeriodPaneConfig.commonPreset,
        defaultPaneMode: DefaultPaneMode = .dual,
        defaultDualPair: PeriodPair = PeriodPair(upper: .m60, lower: .daily),
        defaultSinglePeriod: Period = .daily
    ) {
        self.enabledOrder = enabledOrder
        self.defaultPaneMode = defaultPaneMode
        self.defaultDualPair = defaultDualPair
        self.defaultSinglePeriod = defaultSinglePeriod
    }

    public var adjacentPairs: [PeriodPair] {
        Self.adjacentPairs(for: enabledOrder)
    }

    public static func adjacentPairs(for order: [Period]) -> [PeriodPair] {
        guard order.count >= 2 else { return [] }
        return zip(order, order.dropFirst()).map { PeriodPair(upper: $0, lower: $1) }
    }

    public func normalized() -> PeriodPaneConfig {
        var seen = Set<Period>()
        var order = enabledOrder.filter { seen.insert($0).inserted }
        if order.count < Self.minimumEnabledCount {
            for candidate in Self.commonPreset + Self.allPeriodsSmallToLarge {
                if seen.insert(candidate).inserted {
                    order.append(candidate)
                }
                if order.count >= Self.minimumEnabledCount { break }
            }
        }
        let pairs = Self.adjacentPairs(for: order)
        let resolvedDualPair: PeriodPair
        if pairs.contains(defaultDualPair) {
            resolvedDualPair = defaultDualPair
        } else {
            resolvedDualPair = Self.fallbackDualPair(preferred: defaultDualPair, in: order, pairs: pairs)
        }

        let resolvedSingle: Period
        if seen.contains(defaultSinglePeriod) {
            resolvedSingle = defaultSinglePeriod
        } else if seen.contains(.daily) {
            resolvedSingle = .daily
        } else {
            resolvedSingle = order[0]
        }

        return PeriodPaneConfig(
            enabledOrder: order,
            defaultPaneMode: defaultPaneMode,
            defaultDualPair: resolvedDualPair,
            defaultSinglePeriod: resolvedSingle
        )
    }

    public static func reconcile(
        afterEditing previous: PeriodPaneConfig,
        candidate: PeriodPaneConfig
    ) -> PeriodPaneReconcileResult {
        let prevNorm = previous.normalized()
        let nextNorm = candidate.normalized()
        let notice: String?
        switch nextNorm.defaultPaneMode {
        case .dual:
            if prevNorm.defaultDualPair != nextNorm.defaultDualPair,
               prevNorm.defaultPaneMode == .dual {
                notice = "默认双屏组合已自动调整为 \(nextNorm.defaultDualPair.upper.shortLabel) / \(nextNorm.defaultDualPair.lower.shortLabel)"
            } else {
                notice = nil
            }
        case .single:
            if prevNorm.defaultSinglePeriod != nextNorm.defaultSinglePeriod,
               prevNorm.defaultPaneMode == .single {
                notice = "默认单屏周期已自动调整为 \(nextNorm.defaultSinglePeriod.shortLabel)"
            } else {
                notice = nil
            }
        }
        return PeriodPaneReconcileResult(config: nextNorm, fallbackNotice: notice)
    }

    public func toggling(_ period: Period) -> (config: PeriodPaneConfig, blockedReason: String?) {
        let current = normalized()
        if let idx = current.enabledOrder.firstIndex(of: period) {
            guard current.enabledOrder.count > Self.minimumEnabledCount else {
                return (current, Self.minimumEnabledBlockedMessage)
            }
            var next = current
            next.enabledOrder.remove(at: idx)
            return (next.normalized(), nil)
        } else {
            var next = current
            next.enabledOrder.append(period)
            return (next.normalized(), nil)
        }
    }

    public func moving(fromOffsets source: IndexSet, toOffset destination: Int) -> PeriodPaneConfig {
        var next = normalized()
        var items = next.enabledOrder
        let moving = source.sorted().compactMap { items.indices.contains($0) ? items[$0] : nil }
        for index in source.sorted(by: >) where items.indices.contains(index) {
            items.remove(at: index)
        }
        let shiftedDestination = destination - source.filter { $0 < destination }.count
        let clampedDestination = max(0, min(items.count, shiftedDestination))
        items.insert(contentsOf: moving, at: clampedDestination)
        next.enabledOrder = items
        return next.normalized()
    }

    public func sortedSmallToLarge() -> PeriodPaneConfig {
        let current = normalized()
        let enabledSet = Set(current.enabledOrder)
        var next = current
        next.enabledOrder = Self.allPeriodsSmallToLarge.filter { enabledSet.contains($0) }
        return next.normalized()
    }

    public func sortedLargeToSmall() -> PeriodPaneConfig {
        let current = normalized()
        let enabledSet = Set(current.enabledOrder)
        var next = current
        next.enabledOrder = Self.allPeriodsLargeToSmall.filter { enabledSet.contains($0) }
        return next.normalized()
    }

    public func resetAllNine() -> PeriodPaneConfig {
        var next = normalized()
        next.enabledOrder = Self.allPeriodsSmallToLarge
        return next.normalized()
    }

    public func resetCommonPreset() -> PeriodPaneConfig {
        var next = normalized()
        next.enabledOrder = Self.commonPreset
        return next.normalized()
    }

    public func encodeJSONString() -> String? {
        let norm = normalized()
        let payload = Serialized(
            schemaVersion: Self.schemaVersion,
            enabledOrder: norm.enabledOrder.map(\.rawValue),
            defaultPaneMode: norm.defaultPaneMode.rawValue,
            defaultDualPair: PairPayload(upper: norm.defaultDualPair.upper.rawValue, lower: norm.defaultDualPair.lower.rawValue),
            defaultSinglePeriod: norm.defaultSinglePeriod.rawValue
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeTolerant(from raw: String?) -> PeriodPaneConfig {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return .default }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            codingLogger.warning("decodeTolerant: malformed JSON for period_pane_config; falling back to default")
            return .default
        }

        let order: [Period]
        if let rawOrder = root["enabledOrder"] as? [Any] {
            var seen = Set<Period>()
            let parsed = rawOrder.compactMap { ($0 as? String).flatMap(Period.init(rawValue:)) }
                .filter { seen.insert($0).inserted }
            order = parsed.count >= minimumEnabledCount ? parsed : Self.default.enabledOrder
        } else {
            order = Self.default.enabledOrder
        }

        let paneMode = (root["defaultPaneMode"] as? String).flatMap(DefaultPaneMode.init(rawValue:)) ?? .dual

        let dualPair: PeriodPair
        if let pairDict = root["defaultDualPair"] as? [String: Any],
           let uRaw = pairDict["upper"] as? String, let u = Period(rawValue: uRaw),
           let lRaw = pairDict["lower"] as? String, let l = Period(rawValue: lRaw) {
            dualPair = PeriodPair(upper: u, lower: l)
        } else {
            dualPair = Self.default.defaultDualPair
        }

        let singlePeriod = (root["defaultSinglePeriod"] as? String).flatMap(Period.init(rawValue:))
            ?? Self.default.defaultSinglePeriod

        return PeriodPaneConfig(
            enabledOrder: order,
            defaultPaneMode: paneMode,
            defaultDualPair: dualPair,
            defaultSinglePeriod: singlePeriod
        ).normalized()
    }

    private struct PairPayload: Codable {
        let upper: String
        let lower: String
    }

    private struct Serialized: Codable {
        let schemaVersion: Int
        let enabledOrder: [String]
        let defaultPaneMode: String
        let defaultDualPair: PairPayload
        let defaultSinglePeriod: String
    }

    private static func fallbackDualPair(
        preferred: PeriodPair,
        in order: [Period],
        pairs: [PeriodPair]
    ) -> PeriodPair {
        let factory = PeriodPair(upper: .m60, lower: .daily)
        if pairs.contains(factory) { return factory }
        if let matchBoth = pairs.first(where: { $0.upper == preferred.upper || $0.lower == preferred.lower }) {
            return matchBoth
        }
        if let matchAny = pairs.first(where: {
            $0.upper == preferred.lower || $0.lower == preferred.upper
                || $0.upper == .daily || $0.lower == .daily
        }) {
            return matchAny
        }
        return pairs.first ?? PeriodPair(upper: order[0], lower: order[min(1, order.count - 1)])
    }
}
