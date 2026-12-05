// Kline Trainer Swift Contracts — P4 EpochRepository

import Foundation

public struct EpochStatistics: Equatable, Sendable {
    public let totalCount: Int
    public let winCount: Int
    public let currentCapital: Double

    public init(totalCount: Int, winCount: Int, currentCapital: Double) {
        self.totalCount = totalCount
        self.winCount = winCount
        self.currentCapital = currentCapital
    }
}

public struct EpochAuxiliaryContext: Equatable, Sendable {
    public let hasPending: Bool
    public let reviewMarkers: [Int64: ReviewMarker]
    public let replaySlotRecordId: Int64?

    public init(
        hasPending: Bool = false,
        reviewMarkers: [Int64: ReviewMarker] = [:],
        replaySlotRecordId: Int64? = nil
    ) {
        self.hasPending = hasPending
        self.reviewMarkers = reviewMarkers
        self.replaySlotRecordId = replaySlotRecordId
    }
}

public struct EpochLedgerSnapshot: Equatable, Sendable {
    public let epochs: [TrainingEpoch]
    public let activeEpoch: TrainingEpoch
    public let activeRecords: [TrainingRecord]
    public let activeStatistics: EpochStatistics
    public let allRecords: [TrainingRecord]
    public let auxiliary: EpochAuxiliaryContext

    /// <= 6 parameters per SwiftLint/Lizard function_parameter_count limits.
    public init(
        epochs: [TrainingEpoch],
        activeEpoch: TrainingEpoch,
        activeRecords: [TrainingRecord],
        activeStatistics: EpochStatistics,
        allRecords: [TrainingRecord],
        auxiliary: EpochAuxiliaryContext = .init()
    ) {
        self.epochs = epochs
        self.activeEpoch = activeEpoch
        self.activeRecords = activeRecords
        self.activeStatistics = activeStatistics
        self.allRecords = allRecords
        self.auxiliary = auxiliary
    }
}

public protocol EpochRepository: Sendable {
    func listEpochs() throws -> [TrainingEpoch]
    func activeEpoch() throws -> TrainingEpoch
    func activeBalance() throws -> Double
    func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord]
    func statistics(epochId: Int64) throws -> EpochStatistics
    func loadLedgerSnapshot() throws -> EpochLedgerSnapshot
    func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot
    func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch
    func deleteArchivedEpoch(id: Int64) throws
    func repairActiveEpochPreservingSettings() throws
}
