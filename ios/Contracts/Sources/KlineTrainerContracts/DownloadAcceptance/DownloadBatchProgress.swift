// ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadBatchProgress.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.5.3
import Foundation

public enum DetailedAcceptanceOutcome: Equatable, Sendable {
    case confirmed(TrainingSetFile)
    case pendingConfirmation(TrainingSetFile, AppError)
    case failed(AppError)
    case cancelled
}

public struct DownloadBatchProgressUpdate: Equatable, Sendable {
    public let completedCount: Int
    public let totalCount: Int
    public let currentItemLabel: String
    public let latestOutcome: DetailedAcceptanceOutcome?

    public init(
        completedCount: Int,
        totalCount: Int,
        currentItemLabel: String,
        latestOutcome: DetailedAcceptanceOutcome? = nil
    ) {
        self.completedCount = completedCount
        self.totalCount = totalCount
        self.currentItemLabel = currentItemLabel
        self.latestOutcome = latestOutcome
    }
}
