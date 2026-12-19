import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("PendingReplayKeyIsolationTests (Task 3a Raw Fee Read Isolation)")
struct PendingReplayKeyIsolationTests {

    @Test("GRDB 持久化负费率 pre-0014 .m1 源读隔离：loadRecordBundle/listRecords 照常清洗为 0.0，loadRecordBundleRawFees 同行同事务直返原始负费率 -0.001；v1 畸形费率双双拒收 .dbCorrupted；InMemory 对等")
    func loadRecordBundleRawFees_distinguishesPre0014NegativeFeeFromSanitizedLegacyRead() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawFeeIso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        let active = try db.activeEpoch()

        // 1) Pre-0014 .m1 (writerVersion == nil, schemaVersion == 3) 持久化负费率 -0.001
        let rawNegativeFeeRec = TrainingRecord(
            id: nil, trainingSetFilename: "m1_hist.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000, stockCode: "999003", stockName: "历史负费",
            startYear: 2025, startMonth: 12,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: true),
            finalTick: 10
        ).withEpoch(id: active.id, revision: active.revision)
        let histId = try db.insertRecord(rawNegativeFeeRec, ops: [], drawings: [])

        let sanitizedBundle = try db.loadRecordBundle(id: histId)
        #expect(sanitizedBundle.0.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(sanitizedBundle.0.feeSnapshot.minCommissionEnabled == true)
        #expect(try db.listRecords(limit: nil).first?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)

        let rawBundle = try db.loadRecordBundleRawFees(id: histId)
        #expect(rawBundle.0.feeSnapshot.commissionRate == -0.001)
        #expect(rawBundle.0.feeSnapshot.minCommissionEnabled == true)
        #expect(rawBundle.0.writerVersion == nil)
        #expect(rawBundle.0.epochRevision == nil)

        // 2) v1 (writerVersion == 1) 若库内底层被污染为负费率，loadRecordBundle 与 loadRecordBundleRawFees 双双拒收 .dbCorrupted
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let activeV1 = try db.activeEpoch()
        let validV1 = TrainingRecord(
            id: nil, trainingSetFilename: "m1_v1.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_100, stockCode: "999003", stockName: "严格V1",
            startYear: 2026, startMonth: 1,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: true),
            finalTick: 10, closingCash: 100_000, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: activeV1.id, revision: activeV1.revision)
        let v1Id = try db.finalizeSession(record: validV1, ops: [], drawings: [], sessionKey: "sk-v1-raw").id
        let loadedV1 = try db.loadRecordBundleRawFees(id: v1Id)
        #expect(loadedV1.0.writerVersion == 1)
        #expect(loadedV1.0.closingCash == 100_000)
        #expect(loadedV1.0.epochRevision == activeV1.revision)

        try db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE training_records SET fee_snapshot = '{"commissionRate":-0.001,"minCommissionEnabled":true}' WHERE id = ?"#,
                arguments: [v1Id]
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadRecordBundle(id: v1Id)
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadRecordBundleRawFees(id: v1Id)
        }

        // 3) InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecs, pending: memPending)
        let memActive = ledger.activeEpoch()

        let memHistId = try memRecs.insertRecord(
            rawNegativeFeeRec.withEpoch(id: memActive.id, revision: memActive.revision), ops: [], drawings: []
        )
        #expect(try memRecs.loadRecordBundle(id: memHistId).0.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(try memRecs.listRecords(limit: nil).first?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(try memRecs.loadRecordBundleRawFees(id: memHistId).0.feeSnapshot.commissionRate == -0.001)

        let memV1 = try memPort.finalizeSession(
            record: validV1.withEpoch(id: memActive.id, revision: memActive.revision),
            ops: [], drawings: [], sessionKey: "sk-v1-mem"
        )
        let memLoadedV1 = try memRecs.loadRecordBundleRawFees(id: memV1.id)
        #expect(memLoadedV1.0.writerVersion == 1)
        #expect(memLoadedV1.0.closingCash == 100_000)
        #expect(memLoadedV1.0.epochRevision == memActive.revision)

        ledger.injectCorruptRecordFeeForTesting(id: memV1.id, commissionRate: -0.001)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memRecs.loadRecordBundle(id: memV1.id)
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memRecs.loadRecordBundleRawFees(id: memV1.id)
        }
    }

    // MARK: - Task 3b Helpers

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)
    private static let validFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let paneState = SessionPeriodPaneState(
        periodOrder: [.m5, .m60, .daily],
        paneMode: .single(.upper),
        activePanel: .upper,
        singlePaneReturnSide: .upper
    )

    private static func makeBuyOp(tick: Int, price: Double, shares: Int, fees: FeeSnapshot) -> TradeOperation {
        let notional = price * Double(shares)
        let rawComm = notional * fees.commissionRate
        let comm = (fees.minCommissionEnabled && rawComm < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount : rawComm
        return TradeOperation(
            globalTick: tick, period: .m1, direction: .buy, price: price, shares: shares,
            positionTier: .tier5, commission: comm, stampDuty: 0.0,
            totalCost: notional + comm, createdAt: 1_700_000_000
        )
    }

    private static func makeDrawing(id: String = "dr-keep") -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m1, candleIndex: 1, price: 10.0)],
            isExtended: false,
            panelPosition: 0
        )
    }

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Task 3b Tests

    @Test("全量 schema3 pending_training/pending_replay (含 writerVersion==nil 与 1) 原始解码守卫：loadPending/loadReplay 禁预先清洗并校验原始非负有限费率；schema2 保留 legacy 清洗；InMemory 对等")
    func schema3PendingLoaders_stopPreSanitizingAndRejectRawNegativeFeesWithoutMutation() throws {
        let dir = try Self.makeTempDir("PendingSchema3FeeGuard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()

        let srcRec = TrainingRecord(
            id: nil, trainingSetFilename: "m1_src.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000, stockCode: "999003", stockName: "源",
            startYear: 2026, startMonth: 1, totalCapital: 100_000, profit: 0,
            returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: Self.validFees, finalTick: 10,
            closingCash: 100_000, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: active.id, revision: active.revision)
        let recId = try db.finalizeSession(record: srcRec, ops: [], drawings: [], sessionKey: "sk-src-guard").id

        // 1) schemaVersion == 3, writerVersion == nil with negative fee -> throws .dbCorrupted & preserves row + sidecar
        let negFee = FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: true)
        let prePending = try PendingTraining(
            trainingSetFilename: "m1_src.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: negFee, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_100, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-pre-dirty", periodPaneState: Self.paneState, writerVersion: nil
        ).withEpoch(id: active.id, revision: active.revision)
        try db.savePending(prePending)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadPending()
        }
        let normalDiag = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(normalDiag.rawFeeSnapshot == negFee)
        #expect(normalDiag.decodedPending == nil)
        #expect(normalDiag.trainingSetSchemaVersion == 3)
        #expect(normalDiag.writerVersion == nil)

        // 2) schemaVersion == 3, writerVersion == 1 with negative fee (raw SQL) -> throws .dbCorrupted & preserves row + sidecar
        let validV1Pending = try PendingTraining(
            trainingSetFilename: "m1_src.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_100, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-v1-dirty", periodPaneState: Self.paneState,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: active.id, revision: active.revision)
        try db.savePending(validV1Pending)
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE pending_training SET fee_snapshot = '{"commissionRate":-0.002,"minCommissionEnabled":false}' WHERE id = 1"#
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadPending()
        }
        let v1Diag = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(v1Diag.writerVersion == 1)
        #expect(v1Diag.rawFeeSnapshot == FeeSnapshot(commissionRate: -0.002, minCommissionEnabled: false))

        // 3) pending_replay schemaVersion == 3 (both nil and 1) with negative fee -> throws .dbCorrupted & preserves row
        let preReplay = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_src.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: negFee, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_200, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: nil, replaySessionKey: nil
        )
        try db.saveReplay(preReplay)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadReplay()
        }
        let repDiagNil = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(repDiagNil.writerVersion == nil)
        #expect(repDiagNil.rawFeeSnapshot == negFee)
        #expect(repDiagNil.decodedReplay == nil)

        let v1Replay = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_src.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_200, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: 1, replaySessionKey: "rk-v1-dirty"
        )
        try db.saveReplay(v1Replay)
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE pending_replay SET fee_snapshot = '{"commissionRate":-0.003,"minCommissionEnabled":true}' WHERE id = 1"#
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadReplay()
        }
        let repDiagV1 = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(repDiagV1.writerVersion == 1)
        #expect(repDiagV1.replaySessionKey == "rk-v1-dirty")
        #expect(repDiagV1.rawFeeSnapshot == FeeSnapshot(commissionRate: -0.003, minCommissionEnabled: true))

        // 4) schemaVersion == 2 preserves legacy sanitization
        let v2Pending = try PendingTraining(
            trainingSetFilename: "m3.sqlite", trainingSetSchemaVersion: 2,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: negFee, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_300, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-v2", writerVersion: nil
        )
        try db.savePending(v2Pending)
        let loadedV2Pending = try #require(try db.loadPending())
        #expect(loadedV2Pending.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(loadedV2Pending.feeSnapshot.minCommissionEnabled == true)

        let v2Replay = try PendingReplay(
            recordId: recId, trainingSetFilename: "m3.sqlite", trainingSetSchemaVersion: 2,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: negFee, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_300, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            writerVersion: nil, replaySessionKey: nil
        )
        try db.saveReplay(v2Replay)
        let loadedV2Replay = try #require(try db.loadReplay())
        #expect(loadedV2Replay.feeSnapshot.commissionRate == AppSettings.default.commissionRate)

        // 5) InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memPending = InMemoryPendingTrainingRepository()
        let memReplay = InMemoryPendingReplayRepository()
        ledger.attach(pending: memPending, replay: memReplay)
        try memPending.savePending(prePending)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memPending.loadPending()
        }
        #expect(try memPending.inspectPendingTrainingDiagnostic()?.rawFeeSnapshot == negFee)
        try memPending.savePending(v2Pending)
        #expect(try memPending.loadPending()?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)

        try memReplay.saveReplay(preReplay)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memReplay.loadReplay()
        }
        #expect(try memReplay.inspectPendingReplayDiagnostic()?.rawFeeSnapshot == negFee)
        try memReplay.saveReplay(v2Replay)
        #expect(try memReplay.loadReplay()?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
    }

    @Test("同秒同 recordId 新 Replay 生成新 replaySessionKey：旧 sidecar/旧 key/nil clearReplay 均不能命中新槽，新 key 精确清理；CAS 升级绑定原记录原始费率/本金且失配/损坏零改动")
    func replaySessionKey_isolatesSameSecondReplacement_andAtomicUpgradeValidatesSource() throws {
        let dir = try Self.makeTempDir("ReplayKeyIso")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()

        // Valid pre-0014 .m1 record (writerVersion == nil, clean raw fees)
        let validSource = TrainingRecord(
            id: nil, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_010, stockCode: "999003", stockName: "回放测试",
            startYear: 2026, startMonth: 1, totalCapital: 100_000, profit: 0,
            returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: Self.validFees, finalTick: 20
        ).withEpoch(id: active.id, revision: active.revision)
        let recId = try db.insertRecord(validSource, ops: [], drawings: [])

        // 1) Same-second same-recordId replacement: rk-old -> rk-new
        let sameSecond: Int64 = 1_700_000_555
        let replayOld = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 3, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: 1, replaySessionKey: "rk-old"
        )
        try db.saveReplay(replayOld)
        let replayNew = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 4, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: nil, writerVersion: 1, replaySessionKey: "rk-new"
        )
        try db.saveReplay(replayNew)

        // Old sidecar injection with same (recordId, startedAt) but nil or old replaySessionKey must NOT load onto rk-new
        try db.dbQueue.write { raw in
            let staleJSON = #"{"recordId":\#(recId),"startedAt":\#(sameSecond),"state":{"periodOrder":["3m"],"paneMode":{"kind":"dual"},"activePanel":"upper","singlePaneReturnSide":"upper"}}"#
            try raw.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [PendingPeriodStateSidecar.keyReplayState, staleJSON]
            )
        }
        let loadedNew = try #require(try db.loadReplay())
        #expect(loadedNew.replaySessionKey == "rk-new")
        #expect(loadedNew.writerVersion == 1)
        #expect(loadedNew.periodPaneState == nil)

        let slotInfo = try #require(try db.loadReplaySlotInfo())
        #expect(slotInfo.recordId == recId)
        #expect(slotInfo.startedAt == sameSecond)
        #expect(slotInfo.writerVersion == 1)
        #expect(slotInfo.replaySessionKey == "rk-new")

        // Old key / blank key / nil-legacy clearReplay(ifRecordId:) MUST NOT delete rk-new
        #expect(try db.clearReplay(ifReplaySessionKey: "rk-old") == false)
        #expect(try db.clearReplay(ifReplaySessionKey: "") == false)
        try db.clearReplay(ifRecordId: recId)
        #expect(try db.loadReplaySlotInfo()?.replaySessionKey == "rk-new")
        #expect(try db.clearReplay(ifReplaySessionKey: "rk-new") == true)
        #expect(try db.loadReplaySlotInfo() == nil)

        // 2) Pre-0014 pending_training Path A atomic CAS upgrade
        let buy = Self.makeBuyOp(tick: 1, price: 10.0, shares: 1_000, fees: Self.validFees)
        var pos = PositionManager()
        pos.buy(shares: 1_000, totalCost: buy.totalCost)
        let cashAfterBuy = 100_000.0 - buy.totalCost
        let preNormal = try PendingTraining(
            trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 5, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: cashAfterBuy, feeSnapshot: Self.validFees,
            tradeOperations: [buy], drawings: [Self.makeDrawing(id: "d-norm")],
            startedAt: 1_700_000_777, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-pre-up", drawingDefaultStyle: DrawingDefaultStyle(),
            periodPaneState: Self.paneState, writerVersion: nil
        ).withEpoch(id: active.id, revision: active.revision)
        try db.savePending(preNormal)

        let normDiag = try #require(try db.inspectPendingTrainingDiagnostic())
        let upgradedDD = DrawdownAccumulator(peakCapital: 110_000, maxDrawdown: 5_000)

        // Reject CAS mismatch & epoch/opening mismatch with zero mutation
        #expect(throws: AppError.self) {
            _ = try db.upgradePre0014V3PendingAtomically(
                expectedCasToken: PendingSlotCASToken(kind: .normal, sha256: String(repeating: "0", count: 64)),
                upgradedDrawdown: upgradedDD
            )
        }
        #expect(try db.loadPending()?.writerVersion == nil)

        let upgradedNormal = try db.upgradePre0014V3PendingAtomically(
            expectedCasToken: normDiag.casToken,
            upgradedDrawdown: upgradedDD
        )
        #expect(upgradedNormal.writerVersion == 1)
        #expect(upgradedNormal.drawdown == upgradedDD)
        #expect(upgradedNormal.sessionKey == "sk-pre-up")
        #expect(upgradedNormal.startedAt == 1_700_000_777)
        #expect(upgradedNormal.epochId == active.id)
        #expect(upgradedNormal.epochRevision == active.revision)
        #expect(upgradedNormal.drawings.map(\.id) == ["d-norm"])
        #expect(upgradedNormal.periodPaneState == Self.paneState)

        // 3) Pre-0014 pending_replay Path A atomic CAS upgrade: valid source vs negative raw source vs mismatch
        let preReplayValid = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 5, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: cashAfterBuy, feeSnapshot: Self.validFees,
            tradeOperations: [buy], drawings: [Self.makeDrawing(id: "d-rep")],
            startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            drawingDefaultStyle: DrawingDefaultStyle(), periodPaneState: Self.paneState,
            writerVersion: nil, replaySessionKey: nil
        )
        try db.saveReplay(preReplayValid)

        // Mismatch minCommissionEnabled -> rejected with zero mutation
        let mismatchedFees = FeeSnapshot(commissionRate: Self.validFees.commissionRate, minCommissionEnabled: false)
        let preReplayMismatch = try PendingReplay(
            recordId: recId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 5, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: mismatchedFees, tradeOperations: [], drawings: [],
            startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: nil, replaySessionKey: nil
        )
        try db.saveReplay(preReplayMismatch)
        let mismatchDiag = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(throws: AppError.self) {
            _ = try db.upgradePre0014V3ReplayAtomically(
                expectedCasToken: mismatchDiag.casToken,
                upgradedDrawdown: upgradedDD,
                newReplaySessionKey: "rk-should-fail"
            )
        }
        #expect(try db.loadReplay()?.writerVersion == nil)
        #expect(try db.loadReplay()?.replaySessionKey == nil)

        // Negative raw fee on source record (pre-0014 nil record) MUST block upgrade even if pending fee was sanitized 0.0!
        let negSourceId = try db.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_020, stockCode: "999003", stockName: "负费源",
                startYear: 2026, startMonth: 1, totalCapital: 100_000, profit: 0,
                returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: true), finalTick: 20
            ).withEpoch(id: active.id, revision: active.revision),
            ops: [], drawings: []
        )
        let cleanPendingOnNegSource = try PendingReplay(
            recordId: negSourceId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 2, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: true),
            tradeOperations: [], drawings: [], startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: nil, replaySessionKey: nil
        )
        try db.saveReplay(cleanPendingOnNegSource)
        let negSourceDiag = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(throws: AppError.self) {
            _ = try db.upgradePre0014V3ReplayAtomically(
                expectedCasToken: negSourceDiag.casToken,
                upgradedDrawdown: upgradedDD,
                newReplaySessionKey: "rk-neg-source-fail"
            )
        }
        #expect(try db.loadReplay()?.writerVersion == nil)

        // Valid upgrade succeeds atomically, rebinds ReplayEnvelope sidecar, preserves drawings & unrelated columns
        try db.saveReplay(preReplayValid)
        let validRepDiag = try #require(try db.inspectPendingReplayDiagnostic())
        let upgradedReplay = try db.upgradePre0014V3ReplayAtomically(
            expectedCasToken: validRepDiag.casToken,
            upgradedDrawdown: upgradedDD,
            newReplaySessionKey: "rk-upgraded-v1"
        )
        #expect(upgradedReplay.writerVersion == 1)
        #expect(upgradedReplay.replaySessionKey == "rk-upgraded-v1")
        #expect(upgradedReplay.drawdown == upgradedDD)
        #expect(upgradedReplay.drawings.map(\.id) == ["d-rep"])
        #expect(upgradedReplay.periodPaneState == Self.paneState)
        #expect(try db.loadReplaySlotInfo()?.replaySessionKey == "rk-upgraded-v1")

        // Stale nil/old replay sidecar cannot attach after upgrade; new sidecar IS bound to rk-upgraded-v1
        let sidecarRaw = try db.dbQueue.read { raw in
            try String.fetchOne(
                raw,
                sql: "SELECT value FROM settings WHERE key = ?",
                arguments: [PendingPeriodStateSidecar.keyReplayState]
            )
        }
        #expect(sidecarRaw?.contains("rk-upgraded-v1") == true)

        // 4) InMemory parity for same-second key isolation + atomic Path A upgrades
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memReplay = InMemoryPendingReplayRepository()
        ledger.attach(pending: memPending, replay: memReplay)
        let memEp = ledger.activeEpoch()

        let memValidRecId = try memRecs.insertRecord(
            validSource.withEpoch(id: memEp.id, revision: memEp.revision), ops: [], drawings: []
        )
        try memPending.savePending(preNormal.withEpoch(id: memEp.id, revision: memEp.revision))
        let memNormDiag = try #require(try memPending.inspectPendingTrainingDiagnostic())
        let memUpNorm = try memPending.upgradePre0014V3PendingAtomically(
            expectedCasToken: memNormDiag.casToken, upgradedDrawdown: upgradedDD
        )
        #expect(memUpNorm.writerVersion == 1)
        #expect(memUpNorm.drawdown == upgradedDD)
        #expect(memUpNorm.periodPaneState == Self.paneState)

        let memPreReplay = try PendingReplay(
            recordId: memValidRecId, trainingSetFilename: "m1_replay.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 5, upperPeriod: .m60, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: cashAfterBuy, feeSnapshot: Self.validFees,
            tradeOperations: [buy], drawings: [Self.makeDrawing(id: "d-mem-rep")],
            startedAt: sameSecond, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: Self.paneState, writerVersion: nil, replaySessionKey: nil
        )
        try memReplay.saveReplay(memPreReplay)
        let memRepDiag = try #require(try memReplay.inspectPendingReplayDiagnostic())
        let memUpRep = try memReplay.upgradePre0014V3ReplayAtomically(
            expectedCasToken: memRepDiag.casToken,
            upgradedDrawdown: upgradedDD,
            newReplaySessionKey: "rk-mem-upgraded"
        )
        #expect(memUpRep.writerVersion == 1)
        #expect(memUpRep.replaySessionKey == "rk-mem-upgraded")
        #expect(memUpRep.periodPaneState == Self.paneState)
        #expect(try memReplay.clearReplay(ifReplaySessionKey: "rk-wrong") == false)
        try memReplay.clearReplay(ifRecordId: memValidRecId)
        #expect(try memReplay.loadReplaySlotInfo()?.replaySessionKey == "rk-mem-upgraded")
        #expect(try memReplay.clearReplay(ifReplaySessionKey: "rk-mem-upgraded") == true)
        #expect(try memReplay.loadReplay() == nil)
    }

    private struct BarePendingTrainingStub: PendingTrainingRepository {
        func savePending(_ p: PendingTraining) throws {}
        func loadPending() throws -> PendingTraining? { nil }
        func clearPending() throws {}
    }

    private struct BarePendingReplayStub: PendingReplayRepository {
        func saveReplay(_ p: PendingReplay) throws {}
        func loadReplay() throws -> PendingReplay? { nil }
        func loadReplaySlotInfo() throws -> ReplaySlotInfo? { nil }
        func clearReplay() throws {}
        func clearReplay(ifRecordId recordId: Int64) throws {}
    }

    @Test("Default protocol extensions fail closed; upgradePre0014V3PendingAtomically rejects epoch and opening mismatch")
    func defaultExtensionsFailClosed_andNormalUpgradeRejectsEpochAndOpeningMismatch() throws {
        let normalStub = BarePendingTrainingStub()
        let replayStub = BarePendingReplayStub()
        let tokenNormal = PendingSlotCASToken(kind: .normal, sha256: String(repeating: "a", count: 64))
        let tokenReplay = PendingSlotCASToken(kind: .replay, sha256: String(repeating: "b", count: 64))

        #expect(throws: AppError.self) {
            _ = try normalStub.clearPending(ifCASToken: tokenNormal)
        }
        #expect(throws: AppError.self) {
            _ = try replayStub.clearReplay(ifReplaySessionKey: "rk-1")
        }
        #expect(throws: AppError.self) {
            _ = try replayStub.clearReplay(ifCASToken: tokenReplay)
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyIsoNormalMismatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let archivedEpoch = try db.activeEpoch()
        try db.resetCapital()
        let active = try db.activeEpoch()
        let dd = DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)

        let badEpochPending = try PendingTraining(
            trainingSetFilename: "m1.sqlite", trainingSetSchemaVersion: 3, globalTickIndex: 1,
            upperPeriod: .m60, lowerPeriod: .m1, positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_000, accumulatedCapital: 100_000, drawdown: dd,
            sessionKey: "sk-bad-ep", periodPaneState: Self.paneState, writerVersion: nil
        ).withEpoch(id: archivedEpoch.id, revision: archivedEpoch.revision)
        try db.savePending(badEpochPending)
        let epDiag = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(throws: AppError.self) {
            _ = try db.upgradePre0014V3PendingAtomically(expectedCasToken: epDiag.casToken, upgradedDrawdown: dd)
        }
        #expect(try db.loadPending()?.writerVersion == nil)

        let badOpeningPending = try PendingTraining(
            trainingSetFilename: "m1.sqlite", trainingSetSchemaVersion: 3, globalTickIndex: 1,
            upperPeriod: .m60, lowerPeriod: .m1, positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 90_000, feeSnapshot: Self.validFees, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_001, accumulatedCapital: 90_000, drawdown: dd,
            sessionKey: "sk-bad-open", periodPaneState: Self.paneState, writerVersion: nil
        ).withEpoch(id: active.id, revision: active.revision)
        try db.savePending(badOpeningPending)
        let openDiag = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(throws: AppError.self) {
            _ = try db.upgradePre0014V3PendingAtomically(expectedCasToken: openDiag.casToken, upgradedDrawdown: dd)
        }
        #expect(try db.loadPending()?.writerVersion == nil)
    }
}
