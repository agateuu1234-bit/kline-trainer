// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochModels.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §4.1
//
// 平台无关期次/全生涯分析作用域与配置值类型：严格仅 import Foundation。

import Foundation

public enum AnalyticsScope: Equatable, Hashable, Sendable {
    case activeEpoch
    case epoch(Int64)
    case career
}

public enum AnalyticsEquityMode: Equatable, Sendable {
    case capital
    case normalizedNAV
}

public struct AnalyticsBuildOptions: Equatable, Sendable {
    public let equityMode: AnalyticsEquityMode
    public let epochInitialCapital: Double?
    public let authoritativeBalance: Double?

    public init(
        equityMode: AnalyticsEquityMode = .capital,
        epochInitialCapital: Double? = nil,
        authoritativeBalance: Double? = nil
    ) {
        self.equityMode = equityMode
        self.epochInitialCapital = epochInitialCapital
        self.authoritativeBalance = authoritativeBalance
    }
}

internal struct AnalyticsIndexedRecord {
    let seq: Int
    let id: Int64
    let record: TrainingRecord
}
