import Foundation
import KlineTrainerContracts

extension DefaultAppDB: EpochRepository {

    public func listEpochs() throws -> [TrainingEpoch] {
        try performRead { try EpochRepositoryImpl.listEpochs($0) }
    }

    public func activeEpoch() throws -> TrainingEpoch {
        try performRead { try EpochRepositoryImpl.activeEpoch($0) }
    }

    public func activeBalance() throws -> Double {
        try performRead { try EpochRepositoryImpl.activeBalance($0) }
    }

    public func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
        try performRead { try EpochRepositoryImpl.listRecords($0, epochId: epochId, limit: limit) }
    }

    public func statistics(epochId: Int64) throws -> EpochStatistics {
        try performRead { try EpochRepositoryImpl.statistics($0, epochId: epochId) }
    }

    public func loadLedgerSnapshot() throws -> EpochLedgerSnapshot {
        let hook = onLedgerSnapshotAfterFirstQuery
        return try performRead {
            try EpochRepositoryImpl.loadLedgerSnapshot($0, validatePending: true, afterFirstQuery: hook)
        }
    }

    public func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot {
        try performRead {
            try EpochRepositoryImpl.loadLedgerSnapshot($0, validatePending: false, afterFirstQuery: nil)
        }
    }

    public func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
        try performWrite {
            try EpochRepositoryImpl.updateEpochMetadata($0, id: id, customName: customName, note: note)
        }
    }

    public func deleteArchivedEpoch(id: Int64) throws {
        try performWrite { try EpochRepositoryImpl.deleteArchivedEpoch($0, id: id) }
    }

    public func repairActiveEpochPreservingSettings() throws {
        try performWrite { try EpochRepositoryImpl.repairActiveEpochPreservingSettings($0) }
    }
}
