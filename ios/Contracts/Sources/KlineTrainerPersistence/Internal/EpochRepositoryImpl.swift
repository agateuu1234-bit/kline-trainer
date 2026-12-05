import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// EpochRepository 静态方法实现（Task 2 仅包含行映射与活跃期守卫，Task 3 扩展全量 T1–T4 仓储操作）。
enum EpochRepositoryImpl {

    static func epochFromRow(_ row: Row) throws -> TrainingEpoch {
        let statusRaw: String = row["status"]
        guard let status = TrainingEpochStatus(rawValue: statusRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let epochNumber: Int = row["epoch_number"]
        let initialCapital: Double = row["initial_capital"]
        let endedAt: Int64? = row["ended_at"]
        let revision: Int64 = row["revision"]
        let statusDatesValid = (status == .active && endedAt == nil)
            || (status == .archived && endedAt != nil)
        guard epochNumber >= 1,
              initialCapital.isFinite, initialCapital > 0,
              revision >= 1,
              statusDatesValid else {
            throw AppError.persistence(.dbCorrupted)
        }
        return TrainingEpoch(
            id: row["id"],
            epochNumber: epochNumber,
            initialCapital: initialCapital,
            startedAt: row["started_at"],
            status: status,
            details: TrainingEpochDetails(
                customName: row["custom_name"],
                note: row["note"],
                endedAt: endedAt,
                revision: revision
            )
        )
    }

    static func activeEpoch(_ db: Database) throws -> TrainingEpoch {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs
            WHERE status = 'active'
            """)
        guard rows.count == 1, let row = rows.first else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try epochFromRow(row)
    }

    static func assertActiveEpoch(_ db: Database, id: Int64) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT status FROM training_epochs WHERE id = ?
            """, arguments: [id]),
              let statusRaw: String = row["status"],
              statusRaw == TrainingEpochStatus.active.rawValue else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch \(id) is not active")
        }
    }
}
