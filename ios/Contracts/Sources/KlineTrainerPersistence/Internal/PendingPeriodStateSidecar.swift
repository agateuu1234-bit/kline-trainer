import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

enum PendingPeriodStateSidecar {
    static let keyTrainingState = "pending_training_period_state"
    static let keyReplayState = "pending_replay_period_state"

    private struct TrainingEnvelope: Codable {
        let sessionKey: String
        let state: SessionPeriodPaneState
    }

    private struct ReplayEnvelope: Codable {
        let recordId: Int64
        let startedAt: Int64
        let replaySessionKey: String?
        let state: SessionPeriodPaneState
    }

    static func saveTrainingState(_ db: Database, sessionKey: String, state: SessionPeriodPaneState?) throws {
        guard let state,
              let json = encodeString(TrainingEnvelope(sessionKey: sessionKey, state: state)) else {
            try clearTrainingState(db)
            return
        }
        try db.execute(
            sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
            arguments: [keyTrainingState, json]
        )
    }

    static func loadTrainingState(_ db: Database, sessionKey: String) throws -> SessionPeriodPaneState? {
        guard let raw = try String.fetchOne(
            db,
            sql: "SELECT value FROM settings WHERE key = ?",
            arguments: [keyTrainingState]
        ),
              let data = raw.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(TrainingEnvelope.self, from: data),
              envelope.sessionKey == sessionKey else {
            return nil
        }
        return envelope.state
    }

    static func clearTrainingState(_ db: Database) throws {
        try db.execute(
            sql: "DELETE FROM settings WHERE key = ?",
            arguments: [keyTrainingState]
        )
    }

    static func saveReplayState(
        _ db: Database,
        recordId: Int64,
        startedAt: Int64,
        replaySessionKey: String? = nil,
        state: SessionPeriodPaneState?
    ) throws {
        guard let state,
              let json = encodeString(
                  ReplayEnvelope(
                      recordId: recordId,
                      startedAt: startedAt,
                      replaySessionKey: replaySessionKey,
                      state: state
                  )
              ) else {
            try clearReplayState(db)
            return
        }
        try db.execute(
            sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
            arguments: [keyReplayState, json]
        )
    }

    static func loadReplayState(
        _ db: Database,
        recordId: Int64,
        startedAt: Int64,
        replaySessionKey: String? = nil
    ) throws -> SessionPeriodPaneState? {
        guard let dbValue = try DatabaseValue.fetchOne(
            db,
            sql: "SELECT value FROM settings WHERE key = ?",
            arguments: [keyReplayState]
        ),
              case .string(let raw) = dbValue.storage,
              let data = raw.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(ReplayEnvelope.self, from: data),
              envelope.recordId == recordId,
              envelope.startedAt == startedAt,
              envelope.replaySessionKey == replaySessionKey else {
            return nil
        }
        if let replaySessionKey, !LedgerKernel.isNonEmptyTrimmedKey(replaySessionKey) {
            return nil
        }
        return envelope.state
    }

    static func clearReplayState(_ db: Database) throws {
        try db.execute(
            sql: "DELETE FROM settings WHERE key = ?",
            arguments: [keyReplayState]
        )
    }

    private static func encodeString<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
