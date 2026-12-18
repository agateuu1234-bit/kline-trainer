import Foundation

public enum PendingTrainingHomeProbe: Equatable, Sendable {
    case empty
    case resumable
    case corrupt(reason: String, casToken: PendingSlotCASToken)
    case legacyUnreadableFallback
}

public enum PendingReplayHomeProbe: Equatable, Sendable {
    case empty
    case resumable(recordId: Int64)
    case corrupt(reason: String, casToken: PendingSlotCASToken)
}

@MainActor
extension TrainingSessionCoordinator {

    /// Read-only inspection of `pending_training` for Home without deleting or upgrading slots.
    public func probePendingTrainingForHome(knownNonSchema3HasPending: Bool? = nil) -> PendingTrainingHomeProbe {
        do {
            guard let diag = try pendingTrainingDiagnosticsPort?.inspectPendingTrainingDiagnostic() else {
                if let known = knownNonSchema3HasPending {
                    return known ? .resumable : .empty
                }
                do {
                    return (try pendingRepo.loadPending()) != nil ? .resumable : .empty
                } catch {
                    return .legacyUnreadableFallback
                }
            }
            guard diag.trainingSetSchemaVersion == 3 else {
                if let known = knownNonSchema3HasPending {
                    return known ? .resumable : .empty
                }
                do {
                    return (try pendingRepo.loadPending()) != nil ? .resumable : .empty
                } catch {
                    return .legacyUnreadableFallback
                }
            }
            guard let pending = diag.decodedPending else {
                lastPendingTrainingDiagnostic = diag
                return .corrupt(
                    reason: Self.blindTrainingCorruptDiagnostic(for: AppError.persistence(.dbCorrupted)),
                    casToken: diag.casToken
                )
            }
            do {
                try verifySchema3PendingTrainingReadOnly(pending: pending, diagnostic: diag)
                lastPendingTrainingDiagnostic = nil
                return .resumable
            } catch {
                lastPendingTrainingDiagnostic = diag
                return .corrupt(
                    reason: Self.blindTrainingCorruptDiagnostic(for: error),
                    casToken: diag.casToken
                )
            }
        } catch {
            return .legacyUnreadableFallback
        }
    }

    /// Read-only inspection of `pending_replay` for Home & HistoryActionSheet without mutating slots.
    public func probePendingReplayForHome() -> PendingReplayHomeProbe {
        do {
            guard let diag = try pendingReplayDiagnosticsPort?.inspectPendingReplayDiagnostic() else {
                if let recordId = try? replaySlotRecordIdThrowing() {
                    return .resumable(recordId: recordId)
                }
                return .empty
            }
            guard diag.trainingSetSchemaVersion == 3 else {
                if let recordId = try? replaySlotRecordIdThrowing() {
                    return .resumable(recordId: recordId)
                }
                return .empty
            }
            guard let replay = diag.decodedReplay else {
                lastPendingReplayDiagnostic = diag
                return .corrupt(
                    reason: DisplayTextSanitizer.sanitize("未完成重投存档数据结构已损坏，请核实后显式丢弃"),
                    casToken: diag.casToken
                )
            }
            do {
                try verifySchema3PendingReplayReadOnly(pending: replay, diagnostic: diag)
                lastPendingReplayDiagnostic = nil
                return .resumable(recordId: replay.recordId)
            } catch {
                lastPendingReplayDiagnostic = diag
                return .corrupt(
                    reason: Self.replayCorruptDiagnostic(for: error),
                    casToken: diag.casToken
                )
            }
        } catch {
            return .empty
        }
    }

    // MARK: - Private Read-Only Validators

    private func verifySchema3PendingTrainingReadOnly(
        pending: PendingTraining,
        diagnostic: PendingTrainingDiagnostic
    ) throws {
        guard let matchedFile = cache.listAvailable().first(where: {
            $0.filename == pending.trainingSetFilename && $0.schemaVersion == 3
        }) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let expectedEpoch = try validatePendingForResume(pending)
        let expectedOpening = try epochRepo?.activeBalance()
        let position = try JSONDecoder().decode(PositionManager.self, from: pending.positionData)

        let reader = try dbFactory.openAndVerify(file: matchedFile.localURL, expectedSchemaVersion: 3)
        defer { reader.close() }
        let meta = try reader.loadMeta()
        let allCandles = try reader.loadAllCandles()
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              let lastAtomic = atomic.last else {
            throw AppError.trainingSet(.emptyData)
        }
        let maxTick = lastAtomic.endGlobalIndex
        _ = try verifyPlayableTickBoundsAndCandles(
            startDatetime: meta.startDatetime,
            globalTickIndex: pending.globalTickIndex,
            allCandles: allCandles,
            maxTick: maxTick
        )
        let loaded = LoadedResumeTrainingSet(
            reader: reader,
            file: matchedFile,
            meta: meta,
            allCandles: allCandles,
            maxTick: maxTick
        )
        if pending.writerVersion != nil {
            _ = try resolveSchema3NormalResume(
                pending: pending,
                position: position,
                loaded: loaded,
                expectedEpoch: expectedEpoch,
                expectedOpening: expectedOpening,
                diagnostic: diagnostic
            )
        } else {
            // Read-only pre-0014 sanity checks without triggering DB mutation on Home load
            guard try pendingRepo.loadPending() != nil else {
                throw AppError.persistence(.dbCorrupted)
            }
            guard isValidRawFee(pending.feeSnapshot),
                  isValidOldDrawdownDomain(pending.drawdown, openingCapital: pending.accumulatedCapital) else {
                throw AppError.internalError(module: "PendingDiagnostics", detail: "pending_training")
            }
        }
    }

    private func verifySchema3PendingReplayReadOnly(
        pending: PendingReplay,
        diagnostic: PendingReplayDiagnostic
    ) throws {
        if pending.writerVersion != nil {
            guard let ownerKey = pending.replaySessionKey, !ownerKey.isEmpty else {
                throw AppError.internalError(module: "PendingDiagnostics", detail: "replaySessionKey")
            }
        }
        guard pending.recordId > 0 else {
            throw AppError.internalError(module: "PendingDiagnostics", detail: "recordId")
        }
        let (source, _, _) = try recordRepo.loadRecordBundleRawFees(id: pending.recordId)
        guard source.trainingSetFilename == pending.trainingSetFilename else {
            throw AppError.internalError(module: "PendingDiagnostics", detail: "trainingSetFilename")
        }
        guard let matchedFile = cache.listAvailable().first(where: {
            $0.filename == pending.trainingSetFilename && $0.schemaVersion == 3
        }) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let position = try JSONDecoder().decode(PositionManager.self, from: pending.positionData)
        let sourcePolicy = try resolveReplaySourceEffectiveFee(source: source)
        let reader = try dbFactory.openAndVerify(file: matchedFile.localURL, expectedSchemaVersion: 3)
        defer { reader.close() }
        let meta = try reader.loadMeta()
        let allCandles = try reader.loadAllCandles()
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              let lastAtomic = atomic.last else {
            throw AppError.trainingSet(.emptyData)
        }
        let maxTick = lastAtomic.endGlobalIndex
        _ = try verifyPlayableTickBoundsAndCandles(
            startDatetime: meta.startDatetime,
            globalTickIndex: pending.globalTickIndex,
            allCandles: allCandles,
            maxTick: maxTick
        )
        let loaded = LoadedResumeTrainingSet(
            reader: reader,
            file: matchedFile,
            meta: meta,
            allCandles: allCandles,
            maxTick: maxTick
        )
        if pending.writerVersion != nil {
            _ = try resolveSchema3ReplayResume(
                Schema3ReplayResumeRequest(
                    pending: pending,
                    position: position,
                    source: source,
                    sourceMode: sourcePolicy.mode,
                    effectiveFee: sourcePolicy.effectiveFee,
                    loaded: loaded,
                    diagnostic: diagnostic
                )
            )
        } else {
            guard try pendingReplayRepo.loadReplay() != nil else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
    }

    static func blindTrainingCorruptDiagnostic(for error: Error) -> String {
        let base: String
        switch error as? AppError {
        case .trainingSet(.fileNotFound), .trainingSet(.emptyData), .trainingSet(.versionMismatch):
            base = "未完成训练关联的训练组不可用（缺失或已损坏）"
        case .persistence:
            base = "未完成训练存档已损坏，无法恢复"
        default:
            base = "未完成训练与当前周期账本或参数校验不一致，无法安全继续"
        }
        return DisplayTextSanitizer.sanitize(base)
    }

    private static func replayCorruptDiagnostic(for error: Error) -> String {
        let base: String
        switch error as? AppError {
        case .trainingSet(.fileNotFound), .trainingSet(.emptyData), .trainingSet(.versionMismatch):
            base = "未完成重投关联的训练组不可用（缺失或已损坏）"
        case .internalError(_, let detail) where detail.contains("replaySessionKey"):
            base = "未完成重投存档缺少或失配会话所有权键（replaySessionKey）"
        case .internalError:
            base = "未完成重投存档与来源历史记录校验不一致"
        case .persistence:
            base = "未完成重投存档数据结构已损坏，无法继续"
        default:
            base = "未完成重投校验失败，请核实后显式丢弃"
        }
        return DisplayTextSanitizer.sanitize(base)
    }
}
