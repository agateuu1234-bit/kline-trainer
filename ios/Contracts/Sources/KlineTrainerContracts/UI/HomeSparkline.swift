// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSparkline.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.1.3
// 平台无关纯值类型：把历史训练记录归一化为资产卡迷你走势图（Sparkline）点列。
// 平台守卫：仅 import Foundation，不 import SwiftUI/UIKit —— host swift test 全测。

import Foundation

public struct HomeSparklinePoint: Equatable, Sendable {
    public let x: Double // [0, 1]
    public let y: Double // [0, 1]，0 = 底部（最小值），1 = 顶部（最大值）

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct HomeSparkline: Equatable, Sendable {
    public let points: [HomeSparklinePoint]
    public let trendSign: ProfitSign
    public var isEmpty: Bool { points.isEmpty }
    public var isSinglePoint: Bool { points.count == 1 }

    public init(points: [HomeSparklinePoint], trendSign: ProfitSign) {
        self.points = points
        self.trendSign = trendSign
    }

    public static func buildValues(from records: [TrainingRecord], maxPoints: Int = 30) -> [Double] {
        guard maxPoints > 0 else { return [] }
        let valid: [(id: Int64, record: TrainingRecord, closingCash: Double)] = records.compactMap { record in
            guard let id = record.id,
                  record.totalCapital.isFinite,
                  let closingCash = try? record.resolvedClosingCash() else {
                return nil
            }
            return (id: id, record: record, closingCash: closingCash)
        }
        let sorted = valid.sorted { lhs, rhs in
            lhs.id < rhs.id
        }
        let slice = Array(sorted.suffix(maxPoints))
        guard let firstRecord = slice.first else { return [] }
        return [max(0, firstRecord.record.totalCapital)] + slice.map(\.closingCash)
    }

    public static func build(from records: [TrainingRecord], maxPoints: Int = 30) -> HomeSparkline {
        let values = buildValues(from: records, maxPoints: maxPoints)
        guard !values.isEmpty else {
            return HomeSparkline(points: [], trendSign: .zero)
        }

        let minVal = values.min() ?? 0
        let maxVal = values.max() ?? 0
        let span = maxVal - minVal
        let isFlat = values.count == 1 || span <= 0 || !span.isFinite

        let points = values.enumerated().map { index, value in
            let x = values.count == 1 ? 0.5 : Double(index) / Double(values.count - 1)
            let y = isFlat ? 0.5 : (value - minVal) / span
            return HomeSparklinePoint(x: x, y: y)
        }

        let first = values[0]
        let last = values[values.count - 1]
        let trendSign: ProfitSign = last > first ? .positive : (last < first ? .negative : .zero)
        return HomeSparkline(points: points, trendSign: trendSign)
    }
}
