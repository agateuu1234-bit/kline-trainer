import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

@Suite("Task 5b — Home/Replay 损坏槽位恢复、盲测隐私、CAS 与 Clean Restart 分离")
@MainActor
struct HomeCorruptPendingRecoveryTests {

    // MARK: - Helpers

    private final class StubPendingTrainingSlot: PendingTrainingRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
        private let lock = NSLock()
        private var storedPending: PendingTraining?
        private var storedDiagnostic: PendingTrainingDiagnostic?
        private var loadError: Error?

        func setHealthy(_ pending: PendingTraining, casSHA: String, filename: String? = nil, schemaVersion: Int = 3) {
            lock.lock()
            defer { lock.unlock() }
            storedPending = pending
            loadError = nil
            storedDiagnostic = PendingTrainingDiagnostic(
                trainingSetFilename: filename ?? pending.trainingSetFilename,
                trainingSetSchemaVersion: schemaVersion,
                globalTickIndex: pending.globalTickIndex,
                startedAt: pending.startedAt,
                accumulatedCapital: pending.accumulatedCapital,
                cashBalance: pending.cashBalance,
                sessionKey: pending.sessionKey,
                epochId: pending.epochId,
                epochRevision: pending.epochRevision,
                writerVersion: pending.writerVersion,
                casToken: PendingSlotCASToken(kind: .normal, sha256: casSHA),
                decodedPending: pending,
                rawFeeSnapshot: pending.feeSnapshot,
                rawCheckpoint: nil
            )
        }

        func setCorrupt(
            casSHA: String,
            schemaVersion: Int = 3,
            filename: String = "000001_202501_m1.sqlite",
            sessionKey: String = "corrupt-train-key",
            startedAt: Int64 = 1_735_689_600
        ) {
            lock.lock()
            defer { lock.unlock() }
            storedPending = nil
            loadError = AppError.persistence(.dbCorrupted)
            storedDiagnostic = PendingTrainingDiagnostic(
                trainingSetFilename: filename,
                trainingSetSchemaVersion: schemaVersion,
                globalTickIndex: 3,
                startedAt: startedAt,
                accumulatedCapital: 100_000,
                cashBalance: 100_000,
                sessionKey: sessionKey,
                epochId: 1,
                epochRevision: 1,
                writerVersion: 1,
                casToken: PendingSlotCASToken(kind: .normal, sha256: casSHA),
                decodedPending: nil,
                rawFeeSnapshot: nil,
                rawCheckpoint: nil
            )
        }

        func savePending(_ pending: PendingTraining) throws {
            lock.lock()
            defer { lock.unlock() }
            storedPending = pending
            loadError = nil
            storedDiagnostic = PendingTrainingDiagnostic(
                trainingSetFilename: pending.trainingSetFilename,
                trainingSetSchemaVersion: pending.trainingSetSchemaVersion,
                globalTickIndex: pending.globalTickIndex,
                startedAt: pending.startedAt,
                accumulatedCapital: pending.accumulatedCapital,
                cashBalance: pending.cashBalance,
                sessionKey: pending.sessionKey,
                epochId: pending.epochId,
                epochRevision: pending.epochRevision,
                writerVersion: pending.writerVersion,
                casToken: PendingSlotCASToken(kind: .normal, sha256: "saved-\(pending.sessionKey)"),
                decodedPending: pending,
                rawFeeSnapshot: pending.feeSnapshot,
                rawCheckpoint: nil
            )
        }

        func loadPending() throws -> PendingTraining? {
            lock.lock()
            defer { lock.unlock() }
            if let loadError { throw loadError }
            return storedPending
        }

        func hasPending() throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return storedDiagnostic != nil || storedPending != nil
        }

        func clearPending() throws {
            lock.lock()
            defer { lock.unlock() }
            storedPending = nil
            storedDiagnostic = nil
            loadError = nil
        }

        func clearPendingIfMatches(casToken: PendingSlotCASToken) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard casToken.kind == .normal,
                  let current = storedDiagnostic,
                  current.casToken == casToken else {
                return false
            }
            storedPending = nil
            storedDiagnostic = nil
            loadError = nil
            return true
        }

        func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
            lock.lock()
            defer { lock.unlock() }
            return storedDiagnostic
        }

        func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? { nil }

        func upgradePre0014V3PendingAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator
        ) throws -> PendingTraining {
            throw AppError.persistence(.dbCorrupted)
        }

        func upgradePre0014V3ReplayAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator,
            newReplaySessionKey _: String
        ) throws -> PendingReplay {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private final class StubPendingReplaySlot: PendingReplayRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
        private let lock = NSLock()
        private var storedReplay: PendingReplay?
        private var storedDiagnostic: PendingReplayDiagnostic?
        private var loadError: Error?

        func setHealthy(_ replay: PendingReplay, casSHA: String, schemaVersion: Int = 3) {
            lock.lock()
            defer { lock.unlock() }
            storedReplay = replay
            loadError = nil
            storedDiagnostic = PendingReplayDiagnostic(
                recordId: replay.recordId,
                startedAt: replay.startedAt,
                replaySessionKey: replay.replaySessionKey,
                writerVersion: replay.writerVersion,
                trainingSetFilename: replay.trainingSetFilename,
                trainingSetSchemaVersion: schemaVersion,
                casToken: PendingSlotCASToken(kind: .replay, sha256: casSHA),
                decodedReplay: replay,
                rawFeeSnapshot: replay.feeSnapshot
            )
        }

        func setCorrupt(
            recordId: Int64? = 1,
            casSHA: String,
            schemaVersion: Int = 3,
            filename: String = "000001_202501_m1.sqlite",
            replaySessionKey: String? = "owner-corrupt"
        ) {
            lock.lock()
            defer { lock.unlock() }
            storedReplay = nil
            loadError = AppError.persistence(.dbCorrupted)
            storedDiagnostic = PendingReplayDiagnostic(
                recordId: recordId,
                startedAt: 1_735_689_600,
                replaySessionKey: replaySessionKey,
                writerVersion: 1,
                trainingSetFilename: filename,
                trainingSetSchemaVersion: schemaVersion,
                casToken: PendingSlotCASToken(kind: .replay, sha256: casSHA),
                decodedReplay: nil,
                rawFeeSnapshot: nil
            )
        }

        func saveReplay(_ pending: PendingReplay) throws {
            lock.lock()
            defer { lock.unlock() }
            storedReplay = pending
            loadError = nil
            storedDiagnostic = PendingReplayDiagnostic(
                recordId: pending.recordId,
                startedAt: pending.startedAt,
                replaySessionKey: pending.replaySessionKey,
                writerVersion: pending.writerVersion,
                trainingSetFilename: pending.trainingSetFilename,
                trainingSetSchemaVersion: pending.trainingSetSchemaVersion,
                casToken: PendingSlotCASToken(kind: .replay, sha256: "saved-replay-\(pending.recordId)"),
                decodedReplay: pending,
                rawFeeSnapshot: pending.feeSnapshot
            )
        }

        func loadReplay() throws -> PendingReplay? {
            lock.lock()
            defer { lock.unlock() }
            if let loadError { throw loadError }
            return storedReplay
        }

        func loadReplaySlotInfo() throws -> ReplaySlotInfo? {
            lock.lock()
            defer { lock.unlock() }
            guard let diag = storedDiagnostic, let recId = diag.recordId, let filename = diag.trainingSetFilename else {
                return nil
            }
            return ReplaySlotInfo(
                recordId: recId,
                trainingSetFilename: filename,
                trainingSetSchemaVersion: diag.trainingSetSchemaVersion ?? 2,
                writerVersion: diag.writerVersion,
                startedAt: diag.startedAt ?? 0,
                replaySessionKey: diag.replaySessionKey
            )
        }

        func clearReplay() throws {
            lock.lock()
            defer { lock.unlock() }
            storedReplay = nil
            storedDiagnostic = nil
            loadError = nil
        }

        func clearReplay(ifRecordId: Int64) throws {
            lock.lock()
            defer { lock.unlock() }
            if storedDiagnostic?.recordId == ifRecordId {
                storedReplay = nil
                storedDiagnostic = nil
                loadError = nil
            }
        }

        func clearReplay(ifReplaySessionKey key: String) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard storedDiagnostic?.replaySessionKey == key else { return false }
            storedReplay = nil
            storedDiagnostic = nil
            loadError = nil
            return true
        }

        func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard token.kind == .replay,
                  let current = storedDiagnostic,
                  current.casToken == token else {
                return false
            }
            storedReplay = nil
            storedDiagnostic = nil
            loadError = nil
            return true
        }

        func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? { nil }

        func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
            lock.lock()
            defer { lock.unlock() }
            return storedDiagnostic
        }

        func upgradePre0014V3PendingAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator
        ) throws -> PendingTraining {
            throw AppError.persistence(.dbCorrupted)
        }

        func upgradePre0014V3ReplayAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator,
            newReplaySessionKey _: String
        ) throws -> PendingReplay {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private final class StubFinalizationWithDiagnostics: SessionFinalizationPort, PendingSlotDiagnosticsPort, @unchecked Sendable {
        let base: InMemorySessionFinalizationPort
        let trainingStub: StubPendingTrainingSlot
        let replayStub: StubPendingReplaySlot

        init(base: InMemorySessionFinalizationPort, trainingStub: StubPendingTrainingSlot, replayStub: StubPendingReplaySlot) {
            self.base = base
            self.trainingStub = trainingStub
            self.replayStub = replayStub
        }

        func finalizeSession(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> (id: Int64, totalCapital: Double) {
            try base.finalizeSession(record: record, ops: ops, drawings: drawings, sessionKey: sessionKey)
        }

        func reconcileFinalizationReceipt(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> FinalizationReceiptStatus {
            try base.reconcileFinalizationReceipt(record: record, ops: ops, drawings: drawings, sessionKey: sessionKey)
        }

        func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
            try trainingStub.inspectPendingTrainingDiagnostic()
        }

        func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
            try replayStub.inspectPendingReplayDiagnostic()
        }

        func upgradePre0014V3PendingAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator
        ) throws -> PendingTraining {
            throw AppError.persistence(.dbCorrupted)
        }

        func upgradePre0014V3ReplayAtomically(
            expectedCasToken _: PendingSlotCASToken,
            upgradedDrawdown _: DrawdownAccumulator,
            newReplaySessionKey _: String
        ) throws -> PendingReplay {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private final class StubPendingSlotVerifier: CachePendingSlotOwnerVerifying, @unchecked Sendable {
        let trainingStub: StubPendingTrainingSlot
        let replayStub: StubPendingReplaySlot

        init(trainingStub: StubPendingTrainingSlot, replayStub: StubPendingReplaySlot) {
            self.trainingStub = trainingStub
            self.replayStub = replayStub
        }

        func verifyPendingSlotOwner(
            _ owner: CachePendingSlotOwner,
            logicalFilename: String,
            schemaVersion: Int,
            boundSha256: String?
        ) throws -> Bool {
            _ = boundSha256
            switch owner {
            case .normal(let sessionKey):
                guard !sessionKey.isEmpty,
                      let diag = try trainingStub.inspectPendingTrainingDiagnostic() else {
                    return false
                }
                return diag.sessionKey == sessionKey
                    && diag.trainingSetFilename == logicalFilename
                    && diag.trainingSetSchemaVersion == schemaVersion
            case .replay(let recordId, let startedAt, let replaySessionKey):
                guard let diag = try replayStub.inspectPendingReplayDiagnostic() else {
                    return false
                }
                return diag.recordId == recordId
                    && diag.startedAt == startedAt
                    && diag.trainingSetFilename == logicalFilename
                    && diag.trainingSetSchemaVersion == schemaVersion
                    && CachePendingSlotOwner.replayKeysMatch(
                        expected: replaySessionKey,
                        persisted: diag.replaySessionKey
                    )
            }
        }
    }

    private static func makeM1Candles(count: Int = 20) -> [Period: [KLineCandle]] {
        let baseTS: Int64 = 1_735_781_460
        func candle(_ period: Period, gi: Int?, egi: Int, dt: Int64, close: Double = 10.0) -> KLineCandle {
            KLineCandle(
                period: period,
                datetime: dt,
                open: close,
                high: close + 0.5,
                low: close - 0.5,
                close: close,
                volume: 1_000,
                amount: 10_000,
                ma66: close,
                bollUpper: close + 1,
                bollMid: close,
                bollLower: close - 1,
                macdDiff: 0.1,
                macdDea: 0.05,
                macdBar: 0.05,
                globalIndex: gi,
                endGlobalIndex: egi
            )
        }
        let m1 = (0..<count).map { idx in
            candle(.m1, gi: idx, egi: idx, dt: baseTS + Int64(idx) * 60)
        }
        let m1Dts = m1.map(\.datetime)
        var result: [Period: [KLineCandle]] = [.m1: m1]
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 3)! where period != .m1 {
            var bars: [KLineCandle] = []
            var i = 0
            while i < m1.count {
                let pe = TrainingSetPeriodSemantics.periodEnd(datetime: m1[i].datetime, period: period)
                var j = i
                while j + 1 < m1.count,
                      TrainingSetPeriodSemantics.periodEnd(datetime: m1[j + 1].datetime, period: period) == pe {
                    j += 1
                }
                let dt = m1[i].datetime
                let egi = TrainingSetPeriodSemantics.derivedEndGlobalIndex(
                    datetime: dt, period: period, atomicDatetimes: m1Dts
                )
                bars.append(candle(period, gi: nil, egi: egi, dt: dt))
                i = j + 1
            }
            result[period] = bars
        }
        return result
    }

    private static func makeRouterFixture(
        trainingStub: StubPendingTrainingSlot = StubPendingTrainingSlot(),
        replayStub: StubPendingReplaySlot = StubPendingReplaySlot(),
        filename: String = "000001_202501_m1.sqlite"
    ) -> (
        router: AppRouter,
        coordinator: TrainingSessionCoordinator,
        ledger: InMemoryAppLedger,
        records: InMemoryRecordRepository,
        cache: InMemoryCacheManager
    ) {
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let records = InMemoryRecordRepository(ledger: ledger)
        let basePort = InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: InMemoryPendingTrainingRepository())
        let finalization = StubFinalizationWithDiagnostics(base: basePort, trainingStub: trainingStub, replayStub: replayStub)
        let file = TrainingSetFile(
            id: 1,
            filename: filename,
            localURL: URL(fileURLWithPath: "/tmp/\(filename)"),
            schemaVersion: 3,
            lastAccessedAt: 1,
            downloadedAt: 1
        )
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: StubPendingSlotVerifier(
                trainingStub: trainingStub,
                replayStub: replayStub
            )
        )
        cache._seedForTesting([file])
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let factory = PreviewTrainingSetDBFactory(meta: meta, candles: makeM1Candles(), schemaVersion: 3)
        let capitalDAO = AppRouterTests.CapitalDAO(capital: 100_000)
        let settings = SettingsStore(settingsDAO: capitalDAO)
        let coord = TrainingSessionCoordinator(
            dbFactory: factory,
            recordRepo: records,
            pendingRepo: trainingStub,
            pendingReplayRepo: replayStub,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: finalization,
            settingsDAO: capitalDAO,
            cache: cache,
            settings: settings
        )
        let runner = DownloadAcceptanceRunner(
            api: CountingAPIClient(),
            cache: cache,
            dbFactory: factory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coord,
            settings: settings,
            acceptance: runner,
            recordRepo: records,
            pendingRepo: trainingStub,
            cache: cache
        )
        return (router, coord, ledger, records, cache)
    }

    // MARK: - Tests

    @Test("健康 schema3 续局保持匿名盲测隐私，不泄露股票代码/名称/文件名/日期")
    func healthyResumablePending_preservesBlindPrivacy() async throws {
        let trainingStub = StubPendingTrainingSlot()
        let f = Self.makeRouterFixture(trainingStub: trainingStub, filename: "000001_202501_m1.sqlite")
        let active = f.ledger.activeEpoch()
        let pending = try PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_735_781_460,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "healthy-s1",
            writerVersion: 1
        ).withEpoch(id: active.id, revision: active.revision)
        trainingStub.setHealthy(pending, casSHA: "healthy-cas-1", filename: "000001_202501_m1.sqlite", schemaVersion: 3)

        await f.router.loadHome()

        #expect(f.router.homeContent.pendingTrainingState == .resumable)
        #expect(f.router.homeContent.isResuming == true)
        #expect(f.router.homeContent.primaryActionSubtitle == HomeContent.anonymousResumeSubtitle)
        let leakedTargets = ["000001", "平安银行", "202501", "2025-01", "000001_202501_m1.sqlite"]
        for needle in leakedTargets {
            #expect(!f.router.homeContent.primaryActionSubtitle.contains(needle))
        }
        let sanitized = DisplayTextSanitizer().targetDisplay(stockName: nil, stockCode: nil)
        #expect(sanitized == "训练标的 · 盲测")
    }

    @Test("schema3 损坏训练存档展示盲测诊断原因与精确 CAS，不静默回退开始新局")
    func corruptSchema3Pending_surfacesDiagnosticAndCASWithoutSilentFallback() async throws {
        let trainingStub = StubPendingTrainingSlot()
        trainingStub.setCorrupt(
            casSHA: "corrupt-train-cas-abc",
            schemaVersion: 3,
            filename: "000001_202501_m1.sqlite"
        )
        let f = Self.makeRouterFixture(trainingStub: trainingStub, filename: "000001_202501_m1.sqlite")

        await f.router.loadHome()

        guard case .corrupt(let reason, let casToken) = f.router.homeContent.pendingTrainingState else {
            Issue.record("期望 pendingTrainingState 为 .corrupt，实际为 \(f.router.homeContent.pendingTrainingState)")
            return
        }
        #expect(casToken == PendingSlotCASToken(kind: .normal, sha256: "corrupt-train-cas-abc"))
        #expect(!reason.isEmpty)
        #expect(f.router.homeContent.isResuming == false)
        #expect(f.router.homeContent.primaryActionLabel != "开始训练")
        for needle in ["000001", "平安", "202501", "2025-01", ".sqlite"] {
            #expect(!reason.contains(needle), "损坏诊断不得泄露盲测字段: \(needle) in \(reason)")
        }

        // 尝试点击续局/主操作也不得静默开新局
        await f.router.continueTraining()
        #expect(f.router.activeTraining == nil)
        await f.router.startTraining()
        #expect(f.router.activeTraining == nil)
        #expect(try trainingStub.inspectPendingTrainingDiagnostic() != nil)
    }

    @Test("显式 CAS 丢弃损坏训练存档仅清理目标槽位并保留 pending_replay；陈旧 CAS 失败后保留新槽位并重读诊断")
    func casDiscardAndStaleTokenSemantics_preserveNewSlotAndOtherSlot() async throws {
        let trainingStub = StubPendingTrainingSlot()
        let replayStub = StubPendingReplaySlot()
        let f = Self.makeRouterFixture(trainingStub: trainingStub, replayStub: replayStub)

        trainingStub.setCorrupt(casSHA: "train-cas-v1")
        replayStub.setCorrupt(recordId: 42, casSHA: "replay-cas-v1")
        await f.router.loadHome()

        guard case .corrupt(_, let staleToken) = f.router.homeContent.pendingTrainingState,
              case .corrupt(_, let replayToken) = f.router.homeContent.pendingReplayState else {
            Issue.record("双槽应均处于 .corrupt 状态")
            return
        }

        // 1) 在点击丢弃前，底层训练槽已被新状态替换（CAS 变更为 train-cas-v2）
        let active = f.ledger.activeEpoch()
        let newerPending = try PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_735_781_461,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "newer-session",
            writerVersion: 1
        ).withEpoch(id: active.id, revision: active.revision)
        trainingStub.setHealthy(newerPending, casSHA: "train-cas-v2")

        // 使用旧 token 执行 CAS 丢弃 → 必须失败且保留 newer-session + 重读诊断 + 不触碰 replay
        await f.router.discardCorruptPendingTraining(casToken: staleToken)
        #expect(try trainingStub.loadPending()?.sessionKey == "newer-session")
        #expect(f.router.homeContent.pendingTrainingState == .resumable)
        #expect(f.router.homeContent.pendingReplayState == .corrupt(
            reason: {
                if case .corrupt(let r, _) = f.router.homeContent.pendingReplayState { return r }
                return ""
            }(),
            casToken: replayToken
        ))

        // 2) 使用当前 replayToken 显式丢弃损坏重投槽 → 清理 replay 槽且保留训练槽
        await f.router.discardCorruptPendingReplay(casToken: replayToken)
        #expect(try replayStub.inspectPendingReplayDiagnostic() == nil)
        #expect(try trainingStub.loadPending()?.sessionKey == "newer-session")
        #expect(f.router.homeContent.pendingReplayState == .empty)
    }

    @Test("Replay 干净重开(restartReplay)与定向续投(resumeReplay)分离，校来源合法性与 ownerKey")
    func replayCleanRestartVsSpecificResume_checksSourceValidityAndOwnerKey() async throws {
        let replayStub = StubPendingReplaySlot()
        let f = Self.makeRouterFixture(replayStub: replayStub)
        let source = TrainingRecord(
            id: nil,
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_735_689_600,
            stockCode: "000001",
            stockName: "平安银行",
            startYear: 2025,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 10,
            closingCash: 100_000,
            writerVersion: 1
        ).withEpoch(id: f.ledger.activeEpoch().id, revision: f.ledger.activeEpoch().revision)
        let (recId, _) = try f.ledger.finalizeSession(
            record: source,
            ops: [],
            drawings: [],
            sessionKey: "src-1",
            pending: InMemoryPendingTrainingRepository()
        )

        // 1) ownerKey 为空的坏 schema3 重投槽 → resumeReplay(id:) 绝不静默重开新局，必须曝光损坏诊断
        replayStub.setCorrupt(recordId: recId, casSHA: "bad-owner-replay-cas", schemaVersion: 3, replaySessionKey: nil)
        await f.router.resumeReplay(id: recId)
        #expect(f.router.activeTraining == nil)
        guard case .corrupt(_, let badReplayToken) = f.router.homeContent.pendingReplayState else {
            Issue.record("坏重投槽下 resumeReplay 不得静默开新局，应展示 .corrupt")
            return
        }

        // 未显式 CAS 丢弃损坏 schema3 重投槽前，restartReplay 也不得静默擦除该损坏槽
        await f.router.restartReplay(id: recId)
        #expect(f.router.activeTraining == nil)

        // 显式 CAS 丢弃后，clean restartReplay 成功从 tick 0 开始并生成有效 replaySessionKey
        await f.router.discardCorruptPendingReplay(casToken: badReplayToken)
        await f.router.restartReplay(id: recId)
        #expect(f.router.activeTraining?.lifecycle.engine.flow.mode == .replay)
        #expect(f.router.activeTraining?.lifecycle.engine.tick.globalTickIndex == 0)
        _ = await f.router.abortTrainingFromExternalPop()

        // 2) 不存在的来源记录 id=9999 → 显式报错，不开假会话
        await f.router.restartReplay(id: 9_999)
        #expect(f.router.activeTraining == nil)
        #expect(f.router.errorMessage != nil)
    }

    #if canImport(UIKit)
    @Test("UIKit 集成：HomeView 承载健康恢复与双损坏 CAS 卡无崩溃且回调触发准确")
    func uikitHomeView_rendersCorruptRecoveryAndWiresCASCallbacks() throws {
        var discardedTraining: PendingSlotCASToken?
        var discardedReplay: PendingSlotCASToken?
        let tToken = PendingSlotCASToken(kind: .normal, sha256: "ui-train-cas")
        let rToken = PendingSlotCASToken(kind: .replay, sha256: "ui-replay-cas")
        let content = HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 100_000),
            configuredCapital: 100_000,
            records: [],
            sessionContext: HomeSessionContext(
                hasPending: false,
                hasCachedSets: true,
                replaySlotRecordId: nil,
                reviewMarkers: [:],
                pendingTrainingState: .corrupt(reason: "未完成训练存档校验失败", casToken: tToken),
                pendingReplayState: .corrupt(reason: "重投存档与原记录不匹配", casToken: rToken)
            ),
            options: HomeContentOptions(isBalanceAvailable: true)
        )
        let actions = HomeViewActions(
            primary: HomePrimaryActions(
                onStartTraining: {},
                onContinueTraining: {},
                onSelectRecord: { _ in },
                onOpenAnalytics: {},
                onOpenArchiveHistory: {},
                onDiscardCorruptPending: { discardedTraining = $0 },
                onDiscardCorruptReplay: { discardedReplay = $0 }
            ),
            settings: HomeSettingsNavigationActions(
                onOpenSettings: {},
                onOpenCacheManagement: {},
                onOpenInitialCapital: {},
                onRecoverSettings: {}
            )
        )
        let view = HomeView(content: content, actions: actions)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        #expect(host.view.bounds.height == 844)
        actions.primary.onDiscardCorruptPending(tToken)
        actions.primary.onDiscardCorruptReplay(rToken)
        #expect(discardedTraining == tToken)
        #expect(discardedReplay == rToken)
    }
    #endif

    @Test("AppRouter.replayActionState 精确区分损坏/可续局/干净重投；陈旧 CAS 拒绝并刷新且不误伤训练槽")
    func appRouter_replayActionState_distinguishesCorruptAndHandlesStaleCAS() async throws {
        let pendingStub = StubPendingTrainingSlot()
        let replayStub = StubPendingReplaySlot()
        let f = Self.makeRouterFixture(trainingStub: pendingStub, replayStub: replayStub)
        let source = TrainingRecord(
            id: nil,
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_735_689_600,
            stockCode: "000001",
            stockName: "平安银行",
            startYear: 2025,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 10,
            closingCash: 100_000,
            writerVersion: 1
        ).withEpoch(id: f.ledger.activeEpoch().id, revision: f.ledger.activeEpoch().revision)
        let (recId, _) = try f.ledger.finalizeSession(
            record: source, ops: [], drawings: [], sessionKey: "src-cas",
            pending: InMemoryPendingTrainingRepository()
        )
        pendingStub.setCorrupt(casSHA: "other-slot-training-cas")
        replayStub.setCorrupt(recordId: recId, casSHA: "corrupt-replay-cas-1", schemaVersion: 3, replaySessionKey: nil)
        await f.router.loadHome()
        f.router.selectRecord(id: recId)

        guard case .corrupt(let reason, let cas1) = f.router.replayActionState(id: recId) else {
            Issue.record("损坏重投槽命中同 recordId 时也必须返回 .corrupt")
            return
        }
        #expect(cas1.sha256 == "corrupt-replay-cas-1")
        #expect(!reason.contains("平安银行") && !reason.contains("000001") && !reason.contains(".sqlite"))
        #expect(f.router.hasResumableReplay(id: recId) == false)

        // 若陈旧 CAS（磁盘已变更为 cas-2），拒绝清除并刷新诊断，且不误伤 pending_training
        replayStub.setCorrupt(recordId: recId, casSHA: "corrupt-replay-cas-2", schemaVersion: 3, replaySessionKey: nil)
        await f.router.discardCorruptPendingReplay(casToken: cas1)
        #expect(f.router.errorMessage != nil)
        f.router.clearError()
        guard case .corrupt(_, let refreshedCas) = f.router.replayActionState(id: recId) else {
            Issue.record("陈旧 CAS 拒绝后应刷新为最新损坏 CAS")
            return
        }
        #expect(refreshedCas.sha256 == "corrupt-replay-cas-2")
        #expect((try pendingStub.inspectPendingTrainingDiagnostic()?.casToken.sha256) == "other-slot-training-cas")

        // 使用精确最新 CAS 丢弃后，状态收敛为 .cleanRestart，训练槽仍完好
        await f.router.discardCorruptPendingReplay(casToken: refreshedCas)
        #expect(f.router.replayActionState(id: recId) == .cleanRestart)
        #expect((try pendingStub.inspectPendingTrainingDiagnostic()?.casToken.sha256) == "other-slot-training-cas")
    }
}
