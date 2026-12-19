// Kline Trainer Swift Contracts — P4 PendingTrainingRepository
// Spec: kline_trainer_modules_v1.4.md §P4 (line 1863-1937，protocol 体 1879-1883)

public protocol PendingTrainingRepository: Sendable {
    func savePending(_: PendingTraining) throws
    func loadPending() throws -> PendingTraining?
    func clearPending() throws
    func clearPending(ifSessionKey sessionKey: String) throws -> Bool
    func clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool
}

public extension PendingTrainingRepository {
    func clearPending(ifSessionKey _: String) throws -> Bool {
        throw AppError.internalError(
            module: "PendingTrainingRepository",
            detail: "clearPending(ifSessionKey:) unimplemented"
        )
    }

    func clearPending(ifCASToken _: PendingSlotCASToken) throws -> Bool {
        throw AppError.internalError(
            module: "PendingTrainingRepository",
            detail: "clearPending(ifCASToken:) unimplemented"
        )
    }
}

/// 原子清槽端口：在单事务内同时清除 `pending_training` 与 `pending_replay` 中指向指定坏训练组文件名的槽位。
public protocol PendingSlotAtomicEvicting: Sendable {
    func clearPendingSlots(matchingFilename filename: String) throws
    func clearPendingSlots(matchingFilename filename: String, schemaVersion: Int) throws
}

public extension PendingSlotAtomicEvicting {
    func clearPendingSlots(matchingFilename filename: String, schemaVersion: Int) throws {
        try clearPendingSlots(matchingFilename: filename)
    }
}
