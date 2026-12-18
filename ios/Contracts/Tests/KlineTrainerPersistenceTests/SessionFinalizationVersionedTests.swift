import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("SessionFinalizationVersionedTests (GRDB + InMemory Parity)")
struct SessionFinalizationVersionedTests {

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)
    private static let standardFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeBuyOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot = zeroFees,
        createdAt: Int64 = 1_700_000_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount : rawCommission
        return TradeOperation(
            globalTick: tick, period: .m1, direction: .buy, price: price, shares: shares,
            positionTier: .tier5, commission: commission, stampDuty: 0.0,
            totalCost: notional + commission, createdAt: createdAt
        )
    }

    private static func makeSellOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot = zeroFees,
        createdAt: Int64 = 1_700_000_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount : rawCommission
        let stampDuty = notional * TradeCalculator.stampDutyRate
        return TradeOperation(
            globalTick: tick, period: .m1, direction: .sell, price: price, shares: shares,
            positionTier: .tier5, commission: commission, stampDuty: stampDuty,
            totalCost: (notional - commission) - stampDuty, createdAt: createdAt
        )
    }

    private static func makeV1Record(
        openingCapital: Double,
        closingCash: Double,
        maxDrawdown: Double = -0.5,
        buyCount: Int,
        sellCount: Int,
        fees: FeeSnapshot = zeroFees,
        finalTick: Int = 10,
        createdAt: Int64 = 1_700_000_100,
        epochId: Int64,
        epochRevision: Int64
    ) -> TrainingRecord {
        let normalizedClosing = LedgerNumericBounds.normalizedZero(closingCash)
        let profit = LedgerNumericBounds.normalizedZero(normalizedClosing - openingCapital)
        let returnRate = LedgerNumericBounds.normalizedZero(profit / openingCapital)
        return TrainingRecord(
            id: nil,
            trainingSetFilename: "999003.SZ_1774972800.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: createdAt,
            stockCode: "999003",
            stockName: "测试V3",
            startYear: 2026,
            startMonth: 1,
            totalCapital: openingCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: fees,
            finalTick: finalTick,
            closingCash: normalizedClosing,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeV1Pending(
        sessionKey: String,
        accumulatedCapital: Double,
        epochId: Int64,
        epochRevision: Int64
    ) throws -> PendingTraining {
        try PendingTraining(
            trainingSetFilename: "999003.SZ_1774972800.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: accumulatedCapital,
            feeSnapshot: zeroFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_000,
            accumulatedCapital: accumulatedCapital,
            drawdown: DrawdownAccumulator(peakCapital: accumulatedCapital, maxDrawdown: 0),
            sessionKey: sessionKey,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeDrawing(id: String) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m1, candleIndex: 1, price: 10.0)],
            isExtended: false,
            panelPosition: 0
        )
    }

    @Test("延迟提交后幂等重试：draw_uuid 碰撞重铸后 + 后续多局结算 + 切换/重置 Epoch + 无 pending 行时原请求重试精确通过且不回滚 settings.total_capital")
    func finalize_idempotentRetryAfterDrawUuidRemintSubsequentSettlementAndEpochSwitch() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalizationV1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("app.sqlite")
        let db = try DefaultAppDB(dbPath: dbURL)

        // 先插入一条含 collide-id 的历史 legacy 记录触发跨记录 draw_uuid 碰撞
        _ = try db.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "legacy.sqlite", trainingSetSchemaVersion: 2,
                createdAt: 1_699_000_000, stockCode: "600000", stockName: "浦发",
                startYear: 2020, startMonth: 1, totalCapital: 100_000, profit: 0,
                returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: Self.zeroFees, finalTick: 5
            ),
            ops: [],
            drawings: [Self.makeDrawing(id: "collide-uuid")]
        )

        try db.resetAllTrainingProgress(toCapital: 1e20)
        let ep2 = try db.activeEpoch()
        #expect(ep2.revision == 1)

        // C1: 1e20 -> 99.95, 含跨库与同批 draw_uuid 碰撞，且无预先 pending 行
        let ops = [
            Self.makeBuyOp(tick: 1, price: 1e14, shares: 1_000_000),
            Self.makeSellOp(tick: 2, price: 0.0001, shares: 1_000_000),
        ]
        let originalDrawings = [Self.makeDrawing(id: "collide-uuid"), Self.makeDrawing(id: "collide-uuid")]
        let v1Rec = Self.makeV1Record(
            openingCapital: 1e20,
            closingCash: 99.95,
            maxDrawdown: -0.99,
            buyCount: 1,
            sellCount: 1,
            finalTick: 5,
            epochId: ep2.id,
            epochRevision: ep2.revision
        )
        let sessionKey = "sk-c1-remint"
        let expectedDigest = try SettlementRequestFingerprint.digest(
            record: v1Rec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )

        let firstResult = try db.finalizeSession(
            record: v1Rec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )
        #expect(firstResult.totalCapital == 99.95)
        #expect(try db.activeBalance() == 99.95)

        let (persistedRec, persistedOps, persistedDrawings) = try db.loadRecordBundle(id: firstResult.id)
        #expect(persistedRec.closingCash == 99.95)
        #expect(persistedRec.writerVersion == 1)
        #expect(persistedRec.epochRevision == ep2.revision)
        #expect(persistedOps == ops)
        #expect(persistedDrawings.count == 2)
        #expect(persistedDrawings.allSatisfy { $0.id != "collide-uuid" })
        #expect(Set(persistedDrawings.map(\.id)).count == 2)

        let storedDigest = try db.dbQueue.read { raw in
            try String.fetchOne(
                raw,
                sql: "SELECT settlement_request_digest FROM training_records WHERE id = ?",
                arguments: [firstResult.id]
            )
        }
        #expect(storedDigest == expectedDigest)

        // 后续继续结算一局，再重置切换至新 Epoch (500_000)
        let zeroNext = Self.makeV1Record(
            openingCapital: 99.95,
            closingCash: 99.95,
            maxDrawdown: 0.0,
            buyCount: 0,
            sellCount: 0,
            finalTick: 3,
            createdAt: 1_700_000_200,
            epochId: ep2.id,
            epochRevision: ep2.revision
        )
        let nextRes = try db.finalizeSession(record: zeroNext, ops: [], drawings: [], sessionKey: "sk-c1-next")
        #expect(nextRes.totalCapital == 99.95)

        try db.resetAllTrainingProgress(toCapital: 500_000)
        #expect(try db.activeBalance() == 500_000)

        // 使用原始 pre-remint 请求对已归档的 sk-c1-remint 进行延迟幂等重试
        let retryRes = try db.finalizeSession(
            record: v1Rec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )
        #expect(retryRes.id == firstResult.id)
        #expect(retryRes.totalCapital == 500_000)
        #expect(try db.activeBalance() == 500_000)

        let receipt = try db.reconcileFinalizationReceipt(
            record: v1Rec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )
        #expect(receipt == .matched(recordId: firstResult.id, closingCash: 99.95, authoritativeTotalCapital: 500_000))

        // InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: 1e20)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let port = InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending)
        let memEp = ledger.activeEpoch()
        let memFirstRec = Self.makeV1Record(
            openingCapital: 1e20, closingCash: 99.95, maxDrawdown: -0.99,
            buyCount: 1, sellCount: 1, finalTick: 5,
            epochId: memEp.id, epochRevision: memEp.revision
        )
        let memFirst = try port.finalizeSession(
            record: memFirstRec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )
        #expect(memFirst.totalCapital == 99.95)
        try ledger.resetProgress(toCapital: 500_000, updateInitialCapital: false)
        let memRetry = try port.finalizeSession(
            record: memFirstRec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        )
        #expect(memRetry == (memFirst.id, 500_000))
        #expect(try port.reconcileFinalizationReceipt(
            record: memFirstRec, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
        ) == .matched(recordId: memFirst.id, closingCash: 99.95, authoritativeTotalCapital: 500_000))
    }

    @Test("同 key 身份失配与伪造流水拒绝：篡改字段/ops/drawings/writer/counts/未平仓/漂移/普通 insertRecord 一律写前拒绝")
    func finalize_sameKeyMismatchAndForgedLedgerRejectedBeforeWrites() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalizationReject-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()

        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecords = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecords, pending: memPending)
        let memActive = ledger.activeEpoch()

        let buy = Self.makeBuyOp(tick: 1, price: 10.0, shares: 1_000, fees: Self.standardFees)
        let sell = Self.makeSellOp(tick: 2, price: 12.0, shares: 1_000, fees: Self.standardFees)
        let expectedClosing = 100_000.0 - buy.totalCost + sell.totalCost
        let validDrawings = [Self.makeDrawing(id: "dr-1")]
        let baseRec = Self.makeV1Record(
            openingCapital: 100_000.0,
            closingCash: expectedClosing,
            maxDrawdown: -0.05,
            buyCount: 1,
            sellCount: 1,
            fees: Self.standardFees,
            finalTick: 5,
            epochId: active.id,
            epochRevision: active.revision
        )
        let memBaseRec = Self.makeV1Record(
            openingCapital: 100_000.0,
            closingCash: expectedClosing,
            maxDrawdown: -0.05,
            buyCount: 1,
            sellCount: 1,
            fees: Self.standardFees,
            finalTick: 5,
            epochId: memActive.id,
            epochRevision: memActive.revision
        )

        // 0) 公开普通 insertRecord 禁止写入 writerVersion == 1 绕过校验
        #expect(throws: AppError.self) {
            _ = try db.insertRecord(baseRec, ops: [buy, sell], drawings: validDrawings)
        }
        #expect(throws: AppError.self) {
            _ = try memRecords.insertRecord(memBaseRec, ops: [buy, sell], drawings: validDrawings)
        }
        #expect(try db.listRecords(limit: nil).isEmpty)
        #expect(try memRecords.listRecords(limit: nil).isEmpty)

        // 1) 新入账前伪造账本检验（保留余额 100_000 与 pending）
        let pendingCheck = try Self.makeV1Pending(
            sessionKey: "sk-forged", accumulatedCapital: 100_000, epochId: active.id, epochRevision: active.revision
        )
        try db.savePending(pendingCheck)
        // Task 3b 前 PendingTrainingRepositoryImpl.savePending 暂未写入 writer_version，测试显式补齐数据库 v1 身份
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET writer_version = 1 WHERE id = 1")
        }
        try memPending.savePending(try Self.makeV1Pending(
            sessionKey: "sk-forged", accumulatedCapital: 100_000, epochId: memActive.id, epochRevision: memActive.revision
        ))

        let forgedCases: [(TrainingRecord, [TradeOperation])] = [
            // 伪造 buyCount / sellCount
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, buyCount: 2, sellCount: 1, fees: Self.standardFees, epochId: active.id, epochRevision: active.revision), [buy, sell]),
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, buyCount: 0, sellCount: 2, fees: Self.standardFees, epochId: active.id, epochRevision: active.revision), [buy, sell]),
            // 未平仓 shares > 0
            (Self.makeV1Record(openingCapital: 100_000, closingCash: 100_000 - buy.totalCost, buyCount: 1, sellCount: 0, fees: Self.standardFees, epochId: active.id, epochRevision: active.revision), [buy]),
            // replayedCash != closingCash
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing + 0.01, buyCount: 1, sellCount: 1, fees: Self.standardFees, epochId: active.id, epochRevision: active.revision), [buy, sell]),
            // 1-ULP opening drift
            (Self.makeV1Record(openingCapital: (100_000.0).nextDown, closingCash: expectedClosing, buyCount: 1, sellCount: 1, fees: Self.standardFees, epochId: active.id, epochRevision: active.revision), [buy, sell]),
            // 负费率
            (Self.makeV1Record(openingCapital: 100_000, closingCash: 100_000, buyCount: 0, sellCount: 0, fees: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: false), epochId: active.id, epochRevision: active.revision), []),
            // 新建 nil .m1 严禁绕过
            (TrainingRecord(
                id: nil, trainingSetFilename: "999003.SZ_1774972800.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_100, stockCode: "999003", stockName: "测试",
                startYear: 2026, startMonth: 1, totalCapital: 100_000, profit: 0,
                returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: Self.zeroFees, finalTick: 5
            ).withEpoch(id: active.id, revision: active.revision), []),
        ]

        for (badRec, badOps) in forgedCases {
            #expect(throws: AppError.self) {
                _ = try db.finalizeSession(record: badRec, ops: badOps, drawings: validDrawings, sessionKey: "sk-forged")
            }
            let memBad = badRec.withEpoch(id: memActive.id, revision: memActive.revision)
            #expect(throws: AppError.self) {
                _ = try memPort.finalizeSession(record: memBad, ops: badOps, drawings: validDrawings, sessionKey: "sk-forged")
            }
        }
        #expect(try db.listRecords(limit: nil).isEmpty)
        #expect(try db.activeBalance() == 100_000)
        #expect(try db.loadPending()?.sessionKey == "sk-forged")
        #expect(try memRecords.listRecords(limit: nil).isEmpty)
        #expect(try ledger.activeBalance() == 100_000)
        #expect(try memPending.loadPending()?.sessionKey == "sk-forged")

        // 2) 合法入账后，同 key 任一字段/ops/drawings/writer 篡改必须拒绝且零改动
        let committed = try db.finalizeSession(
            record: baseRec, ops: [buy, sell], drawings: validDrawings, sessionKey: "sk-valid"
        )
        let memCommitted = try memPort.finalizeSession(
            record: memBaseRec, ops: [buy, sell], drawings: validDrawings, sessionKey: "sk-valid"
        )

        let tamperedVariants: [(TrainingRecord, [TradeOperation], [DrawingObject])] = [
            // closingCash 篡改
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing + 1.0, maxDrawdown: -0.05, buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 5, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            // writerVersion 篡改 (nil / 2)
            (TrainingRecord(
                id: nil, trainingSetFilename: baseRec.trainingSetFilename, trainingSetSchemaVersion: 3,
                createdAt: baseRec.createdAt, stockCode: baseRec.stockCode, stockName: baseRec.stockName,
                startYear: baseRec.startYear, startMonth: baseRec.startMonth,
                totalCapital: baseRec.totalCapital, profit: baseRec.profit, returnRate: baseRec.returnRate,
                maxDrawdown: baseRec.maxDrawdown, buyCount: 1, sellCount: 1,
                feeSnapshot: baseRec.feeSnapshot, finalTick: baseRec.finalTick,
                closingCash: nil, writerVersion: nil
            ).withEpoch(id: active.id, revision: active.revision), [buy, sell], validDrawings),
            (TrainingRecord(
                id: nil, trainingSetFilename: baseRec.trainingSetFilename, trainingSetSchemaVersion: 3,
                createdAt: baseRec.createdAt, stockCode: baseRec.stockCode, stockName: baseRec.stockName,
                startYear: baseRec.startYear, startMonth: baseRec.startMonth,
                totalCapital: baseRec.totalCapital, profit: baseRec.profit, returnRate: baseRec.returnRate,
                maxDrawdown: baseRec.maxDrawdown, buyCount: 1, sellCount: 1,
                feeSnapshot: baseRec.feeSnapshot, finalTick: baseRec.finalTick,
                closingCash: expectedClosing, writerVersion: 2
            ).withEpoch(id: active.id, revision: active.revision), [buy, sell], validDrawings),
            // finalTick 篡改
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.05, buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 6, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            // feeSnapshot 篡改
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.05, buyCount: 1, sellCount: 1, fees: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: true), finalTick: 5, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            // epochRevision 篡改
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.05, buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 5, epochId: active.id, epochRevision: active.revision + 1), [buy, sell], validDrawings),
            // createdAt / stockCode / stockName / filename / counts / maxDrawdown 篡改
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.05, buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 5, createdAt: 1_700_000_999, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.25, buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 5, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            (Self.makeV1Record(openingCapital: 100_000, closingCash: expectedClosing, maxDrawdown: -0.05, buyCount: 2, sellCount: 1, fees: Self.standardFees, finalTick: 5, epochId: active.id, epochRevision: active.revision), [buy, sell], validDrawings),
            (TrainingRecord(
                id: nil, trainingSetFilename: "tampered.sqlite", trainingSetSchemaVersion: 3,
                createdAt: baseRec.createdAt, stockCode: "600000", stockName: baseRec.stockName,
                startYear: baseRec.startYear, startMonth: baseRec.startMonth,
                totalCapital: baseRec.totalCapital, profit: baseRec.profit, returnRate: baseRec.returnRate,
                maxDrawdown: baseRec.maxDrawdown, buyCount: 1, sellCount: 1,
                feeSnapshot: baseRec.feeSnapshot, finalTick: baseRec.finalTick,
                closingCash: expectedClosing, writerVersion: LedgerWriterVersion.v1ExactCash
            ).withEpoch(id: active.id, revision: active.revision), [buy, sell], validDrawings),
            // ops 顺序/内容篡改
            (baseRec, [sell, buy], validDrawings),
            // drawings 原 id 或样式篡改
            (baseRec, [buy, sell], [Self.makeDrawing(id: "dr-tampered")]),
            (baseRec, [buy, sell], [DrawingObject(
                id: "dr-1", toolType: .horizontal,
                anchors: [DrawingAnchor(period: .m1, candleIndex: 1, price: 11.0)],
                isExtended: false, panelPosition: 0
            )]),
            (baseRec, [buy, sell], []),
        ]

        for (tamperedRec, tamperedOps, tamperedDrawings) in tamperedVariants {
            #expect(throws: AppError.self) {
                _ = try db.finalizeSession(
                    record: tamperedRec, ops: tamperedOps, drawings: tamperedDrawings, sessionKey: "sk-valid"
                )
            }
            #expect(try db.reconcileFinalizationReceipt(
                record: tamperedRec, ops: tamperedOps, drawings: tamperedDrawings, sessionKey: "sk-valid"
            ) == .mismatched)

            let memEpochRev: Int64? = tamperedRec.epochRevision.map {
                $0 == active.revision ? memActive.revision : memActive.revision + 1
            }
            let memTamperedRec = tamperedRec.withEpoch(id: memActive.id, revision: memEpochRev)
            #expect(throws: AppError.self) {
                _ = try memPort.finalizeSession(
                    record: memTamperedRec, ops: tamperedOps, drawings: tamperedDrawings, sessionKey: "sk-valid"
                )
            }
            #expect(try memPort.reconcileFinalizationReceipt(
                record: memTamperedRec, ops: tamperedOps, drawings: tamperedDrawings, sessionKey: "sk-valid"
            ) == .mismatched)
        }
        #expect(try db.activeBalance() == expectedClosing)
        #expect(try db.listRecords(limit: nil).count == 1)
        #expect(try db.loadRecordBundle(id: committed.id).0.closingCash == expectedClosing)
        #expect(try ledger.activeBalance() == expectedClosing)
        #expect(try memRecords.loadRecordBundle(id: memCommitted.id).0.closingCash == expectedClosing)
    }

    @Test("零交易直结：ops == [] 且无 pending 行，要求 closingCash == openingCapital、buyCount==0、sellCount==0 且 maxDrawdown == 0.0；伪造 ops == [] 且 closingCash = 0.0 或 buyCount=1 被拒")
    func finalize_zeroOpsWithoutPriorPending_requiresUnchangedOpeningAndRejectsZeroForging() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalizationZeroOp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()
        #expect(try db.loadPending() == nil)

        // 伪造 0 交易强置 closingCash == 0.0 / buyCount == 1 / maxDrawdown != 0 必须全拒
        let forgedZeroCash = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 0.0, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, finalTick: 3, epochId: active.id, epochRevision: active.revision
        )
        let forgedCount = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
            buyCount: 1, sellCount: 0, finalTick: 3, epochId: active.id, epochRevision: active.revision
        )
        let forgedDD = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: -0.1,
            buyCount: 0, sellCount: 0, finalTick: 3, epochId: active.id, epochRevision: active.revision
        )
        for forged in [forgedZeroCash, forgedCount, forgedDD] {
            #expect(throws: AppError.self) {
                _ = try db.finalizeSession(record: forged, ops: [], drawings: [], sessionKey: "sk-zero-bad")
            }
        }
        #expect(try db.listRecords(limit: nil).isEmpty)

        // 合法 0 交易无 pending 直结
        let validZero = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, finalTick: 3, epochId: active.id, epochRevision: active.revision
        )
        let res = try db.finalizeSession(record: validZero, ops: [], drawings: [], sessionKey: "sk-zero-ok")
        #expect(res.totalCapital == 100_000)
        #expect(try db.activeBalance() == 100_000)
        #expect(try db.loadRecordBundle(id: res.id).0.closingCash == 100_000)
    }

    @Test("合法有效亏损全亏清仓：真实卖出与费用 ops 精确归零至 closingCash == 0.0(shares==0) 并写入 settings.total_capital = 0.0")
    func finalize_validSellOpsToExactZeroClosingCash_updatesActiveBalanceToZero() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalizationZeroClose-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: Self.dbURL(in: dir))
        let opening = 8.0015
        let buy = Self.makeBuyOp(tick: 1, price: 0.01, shares: 100, fees: Self.standardFees)
        let sell = Self.makeSellOp(tick: 2, price: 0.03, shares: 100, fees: Self.standardFees)
        #expect(opening - buy.totalCost + sell.totalCost == 0.0)

        try db.resetAllTrainingProgress(toCapital: opening)
        let active = try db.activeEpoch()
        let rec = Self.makeV1Record(
            openingCapital: opening,
            closingCash: 0.0,
            maxDrawdown: -1.0,
            buyCount: 1,
            sellCount: 1,
            fees: Self.standardFees,
            finalTick: 3,
            epochId: active.id,
            epochRevision: active.revision
        )
        let res = try db.finalizeSession(record: rec, ops: [buy, sell], drawings: [], sessionKey: "sk-exact-zero")
        #expect(res.totalCapital == 0.0)
        #expect(try db.activeBalance() == 0.0)
        #expect(try db.loadSettings().totalCapital == 0.0)
        #expect(try db.loadRecordBundle(id: res.id).0.closingCash == 0.0)
        #expect(try db.reconcileFinalizationReceipt(
            record: rec, ops: [buy, sell], drawings: [], sessionKey: "sk-exact-zero"
        ) == .matched(recordId: res.id, closingCash: 0.0, authoritativeTotalCapital: 0.0))

        // InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: opening)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecs, pending: memPending)
        let memEp = ledger.activeEpoch()
        let memRec = Self.makeV1Record(
            openingCapital: opening, closingCash: 0.0, maxDrawdown: -1.0,
            buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 3,
            epochId: memEp.id, epochRevision: memEp.revision
        )
        let memRes = try memPort.finalizeSession(record: memRec, ops: [buy, sell], drawings: [], sessionKey: "sk-exact-zero")
        #expect(memRes.totalCapital == 0.0)
        #expect(try ledger.activeBalance() == 0.0)
        #expect(try memPort.reconcileFinalizationReceipt(
            record: memRec, ops: [buy, sell], drawings: [], sessionKey: "sk-exact-zero"
        ) == .matched(recordId: memRes.id, closingCash: 0.0, authoritativeTotalCapital: 0.0))
    }

    @Test("Contracts 收据核对端口 SessionReceiptReconciliationPort：absent 零写入零删槽、matched 含当前 active 0.0 余额与不泄哈希、mismatched、读库异常四态精确收敛")
    func reconcileFinalizationReceipt_fourOutcomesZeroWriteOnAbsentAndNoDigestLeak() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReceiptFourOutcomes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()
        try db.savePending(try Self.makeV1Pending(
            sessionKey: "sk-absent", accumulatedCapital: 100_000, epochId: active.id, epochRevision: active.revision
        ))

        let candidate = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, finalTick: 4, epochId: active.id, epochRevision: active.revision
        )

        // 1) .absent: 零写入、零删槽
        let absent = try db.reconcileFinalizationReceipt(
            record: candidate, ops: [], drawings: [], sessionKey: "sk-absent"
        )
        #expect(absent == .absent)
        #expect(try db.listRecords(limit: nil).isEmpty)
        #expect(try db.loadPending()?.sessionKey == "sk-absent")

        // 2) .matched (当前 active balance == 100_000 -> 随后某局精确归零到 0.0 时仍保持 100_000 closingCash / 0.0 authoritative)
        let settled = try db.finalizeSession(record: candidate, ops: [], drawings: [], sessionKey: "sk-absent")
        #expect(try db.reconcileFinalizationReceipt(
            record: candidate, ops: [], drawings: [], sessionKey: "sk-absent"
        ) == .matched(recordId: settled.id, closingCash: 100_000, authoritativeTotalCapital: 100_000))

        // 3) .mismatched
        let wrongCand = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, finalTick: 99, epochId: active.id, epochRevision: active.revision
        )
        #expect(try db.reconcileFinalizationReceipt(
            record: wrongCand, ops: [], drawings: [], sessionKey: "sk-absent"
        ) == .mismatched)

        // 3.5) legacy v2 收据核对（同 key 匹配旧语义，伪造 writerVersion=1 返回 .mismatched）
        let legacyCand = TrainingRecord(
            id: nil, trainingSetFilename: "legacy_v2.sqlite", trainingSetSchemaVersion: 2,
            createdAt: 1_700_000_050, stockCode: "600000", stockName: "浦发",
            startYear: 2024, startMonth: 1, totalCapital: 100_000, profit: 500, returnRate: 0.005,
            maxDrawdown: -0.01, buyCount: 0, sellCount: 0, feeSnapshot: Self.zeroFees, finalTick: 4
        ).withEpoch(id: active.id, revision: active.revision)
        let legacySettled = try db.finalizeSession(record: legacyCand, ops: [], drawings: [], sessionKey: "sk-v2-rec")
        #expect(try db.reconcileFinalizationReceipt(
            record: legacyCand, ops: [], drawings: [], sessionKey: "sk-v2-rec"
        ) == .matched(recordId: legacySettled.id, closingCash: 100_500, authoritativeTotalCapital: 100_500))
        #expect(try db.reconcileFinalizationReceipt(
            record: Self.makeV1Record(
                openingCapital: 100_000, closingCash: 100_500, maxDrawdown: -0.01,
                buyCount: 0, sellCount: 0, finalTick: 4, epochId: active.id, epochRevision: active.revision
            ), ops: [], drawings: [], sessionKey: "sk-v2-rec"
        ) == .mismatched)

        // 3.6) 后续将当前 active balance 精确归零至 0.0，再核对 sk-absent 仍精确返回 closingCash=100_000, authoritativeTotalCapital=0.0
        try db.resetAllTrainingProgress(toCapital: 8.0015)
        let zeroEp = try db.activeEpoch()
        let zBuy = Self.makeBuyOp(tick: 1, price: 0.01, shares: 100, fees: Self.standardFees)
        let zSell = Self.makeSellOp(tick: 2, price: 0.03, shares: 100, fees: Self.standardFees)
        let zRec = Self.makeV1Record(
            openingCapital: 8.0015, closingCash: 0.0, maxDrawdown: -1.0,
            buyCount: 1, sellCount: 1, fees: Self.standardFees, finalTick: 3,
            epochId: zeroEp.id, epochRevision: zeroEp.revision
        )
        _ = try db.finalizeSession(record: zRec, ops: [zBuy, zSell], drawings: [], sessionKey: "sk-make-zero")
        #expect(try db.activeBalance() == 0.0)
        #expect(try db.reconcileFinalizationReceipt(
            record: candidate, ops: [], drawings: [], sessionKey: "sk-absent"
        ) == .matched(recordId: settled.id, closingCash: 100_000, authoritativeTotalCapital: 0.0))

        // 4) readFailure (GRDB error + InMemory failNextReconcile)
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                DELETE FROM drawings;
                DELETE FROM trade_operations;
                DELETE FROM review_archive;
                DELETE FROM pending_replay;
                DELETE FROM training_records;
                DROP TABLE training_records;
                """)
        }
        #expect(throws: AppError.self) {
            _ = try db.reconcileFinalizationReceipt(
                record: candidate, ops: [], drawings: [], sessionKey: "sk-absent"
            )
        }

        // InMemory 4 态对等
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecs, pending: memPending)
        let memEp = ledger.activeEpoch()
        let memCand = Self.makeV1Record(
            openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, finalTick: 4, epochId: memEp.id, epochRevision: memEp.revision
        )
        #expect(try memPort.reconcileFinalizationReceipt(record: memCand, ops: [], drawings: [], sessionKey: "sk-mem") == .absent)
        let memRes = try memPort.finalizeSession(record: memCand, ops: [], drawings: [], sessionKey: "sk-mem")
        #expect(try memPort.reconcileFinalizationReceipt(record: memCand, ops: [], drawings: [], sessionKey: "sk-mem")
            == .matched(recordId: memRes.id, closingCash: 100_000, authoritativeTotalCapital: 100_000))
        #expect(try memPort.reconcileFinalizationReceipt(
            record: Self.makeV1Record(
                openingCapital: 100_000, closingCash: 100_000, maxDrawdown: 0.0,
                buyCount: 0, sellCount: 0, finalTick: 8, epochId: memEp.id, epochRevision: memEp.revision
            ), ops: [], drawings: [], sessionKey: "sk-mem"
        ) == .mismatched)
        memPort.failNextReconcile = .persistence(.ioError("reconcile-inject"))
        #expect(throws: AppError.persistence(.ioError("reconcile-inject"))) {
            _ = try memPort.reconcileFinalizationReceipt(record: memCand, ops: [], drawings: [], sessionKey: "sk-mem")
        }
    }

    @Test("迁移前 nil .m1 仅真实旧 pending 经离线 B3 镜像 + 零现金丢失门控通过，无槽/篡改/1e20 消去/负费率全拒")
    func finalize_pre0014NilM1Gate_requiresRawPendingAndB3MirrorAndZeroCashLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pre0014Gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        let driftedOpening = 100_000.0 + 5e-7
        try db.resetAllTrainingProgress(toCapital: driftedOpening)
        let active = try db.activeEpoch()

        let nilM1Record = TrainingRecord(
            id: nil, trainingSetFilename: "m1_legacy.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_200, stockCode: "999003", stockName: "历史M1",
            startYear: 2025, startMonth: 12,
            totalCapital: 100_000.0, profit: 0.0, returnRate: 0.0, maxDrawdown: 0.0,
            buyCount: 0, sellCount: 0, feeSnapshot: Self.zeroFees, finalTick: 5
        ).withEpoch(id: active.id, revision: active.revision)

        // 1) 缺少 pending 行 -> 严禁新建 nil .m1
        #expect(throws: AppError.self) {
            _ = try db.finalizeSession(record: nilM1Record, ops: [], drawings: [], sessionKey: "sk-nil-m1")
        }

        // 2) 真实 pre-0014 pending 存在但含原始负费率 -> 绝不靠 pre-3b sanitize 放行
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                INSERT OR REPLACE INTO pending_training
                  (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings, started_at, accumulated_capital,
                   cash_balance, drawdown, session_key, epoch_id, epoch_revision, writer_version)
                VALUES (1, 'm1_legacy.sqlite', 3, 2, '60m', '1m', ?, ?, '[]', '[]',
                        1700000000, 100000.0, 100000.0, '{"peakCapital":100000,"maxDrawdown":0}',
                        'sk-nil-m1', ?, ?, NULL)
                """, arguments: [
                    Data(#"{"shares":0,"averageCost":0,"totalInvested":0}"#.utf8).base64EncodedString(),
                    #"{"commissionRate":-0.001,"minCommissionEnabled":false}"#,
                    active.id,
                    active.revision,
                ])
        }
        #expect(throws: AppError.self) {
            _ = try db.finalizeSession(record: nilM1Record, ops: [], drawings: [], sessionKey: "sk-nil-m1")
        }

        // 3) 合法 pre-0014 pending（1e-6 容差漂移、零现金丢失、B3 镜像通过）-> 允许入账并写 NULL 版本列
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE pending_training SET fee_snapshot = '{"commissionRate":0,"minCommissionEnabled":false}' WHERE id = 1"#
            )
        }
        let okRes = try db.finalizeSession(record: nilM1Record, ops: [], drawings: [], sessionKey: "sk-nil-m1")
        #expect(okRes.totalCapital == driftedOpening)
        let loaded = try db.loadRecordBundle(id: okRes.id).0
        #expect(loaded.writerVersion == nil)
        #expect(loaded.closingCash == nil)
        #expect(loaded.epochRevision == nil)
        #expect(try db.loadPending() == nil)

        // 4) 大数消去 (1e20 -> 99.95) 即使有真实 pre-0014 pending 也必须被零现金丢失门控阻断
        try db.resetAllTrainingProgress(toCapital: 1e20)
        let ep1e20 = try db.activeEpoch()
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                INSERT OR REPLACE INTO pending_training
                  (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings, started_at, accumulated_capital,
                   cash_balance, drawdown, session_key, epoch_id, epoch_revision, writer_version)
                VALUES (1, 'm1_legacy.sqlite', 3, 2, '60m', '1m', ?, '{"commissionRate":0,"minCommissionEnabled":false}',
                        '[]', '[]', 1700000000, 1e20, 1e20, '{"peakCapital":1e20,"maxDrawdown":0}',
                        'sk-cancel', ?, ?, NULL)
                """, arguments: [
                    Data(#"{"shares":0,"averageCost":0,"totalInvested":0}"#.utf8).base64EncodedString(),
                    ep1e20.id,
                    ep1e20.revision,
                ])
        }
        let cancelOps = [
            Self.makeBuyOp(tick: 3, price: 1e14, shares: 1_000_000),
            Self.makeSellOp(tick: 4, price: 0.0001, shares: 1_000_000),
        ]
        let cancelRec = TrainingRecord(
            id: nil, trainingSetFilename: "m1_legacy.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_300, stockCode: "999003", stockName: "消去",
            startYear: 2025, startMonth: 12,
            totalCapital: 1e20, profit: 99.95 - 1e20, returnRate: (99.95 - 1e20) / 1e20,
            maxDrawdown: -0.99, buyCount: 1, sellCount: 1, feeSnapshot: Self.zeroFees, finalTick: 5
        ).withEpoch(id: ep1e20.id, revision: ep1e20.revision)
        #expect(throws: AppError.self) {
            _ = try db.finalizeSession(record: cancelRec, ops: cancelOps, drawings: [], sessionKey: "sk-cancel")
        }
        #expect(try db.loadPending()?.sessionKey == "sk-cancel")
        #expect(try db.activeBalance() == 1e20)

        // 5) InMemory parity for pre-0014 nil .m1 gate (missing/negative-fee/allowed/1e20-cancel)
        let memLedger = InMemoryAppLedger(initialCapital: driftedOpening)
        let memRecs = InMemoryRecordRepository(ledger: memLedger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: memLedger, records: memRecs, pending: memPending)
        let memEp = memLedger.activeEpoch()
        let memNilM1 = nilM1Record.withEpoch(id: memEp.id, revision: memEp.revision)
        #expect(throws: AppError.self) {
            _ = try memPort.finalizeSession(record: memNilM1, ops: [], drawings: [], sessionKey: "sk-nil-mem")
        }
        let rawPosData = Data(#"{"shares":0,"averageCost":0,"totalInvested":0}"#.utf8)
        let memBadPending = try PendingTraining(
            trainingSetFilename: "m1_legacy.sqlite", trainingSetSchemaVersion: 3, globalTickIndex: 2,
            upperPeriod: .m60, lowerPeriod: .m1, positionData: rawPosData, cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: false),
            tradeOperations: [], drawings: [], startedAt: 1_700_000_000, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-nil-mem", writerVersion: nil
        ).withEpoch(id: memEp.id, revision: memEp.revision)
        try memPending.savePending(memBadPending)
        #expect(throws: AppError.self) {
            _ = try memPort.finalizeSession(record: memNilM1, ops: [], drawings: [], sessionKey: "sk-nil-mem")
        }
        let memGoodPending = try PendingTraining(
            trainingSetFilename: "m1_legacy.sqlite", trainingSetSchemaVersion: 3, globalTickIndex: 2,
            upperPeriod: .m60, lowerPeriod: .m1, positionData: rawPosData, cashBalance: 100_000,
            feeSnapshot: Self.zeroFees, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_000, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-nil-mem", writerVersion: nil
        ).withEpoch(id: memEp.id, revision: memEp.revision)
        try memPending.savePending(memGoodPending)
        let memOk = try memPort.finalizeSession(record: memNilM1, ops: [], drawings: [], sessionKey: "sk-nil-mem")
        #expect(memOk.totalCapital == driftedOpening)
        let memLoaded = try memRecs.loadRecordBundle(id: memOk.id).0
        #expect(memLoaded.writerVersion == nil)
        #expect(memLoaded.closingCash == nil)
        #expect(memLoaded.epochRevision == nil)
        #expect(try memPending.loadPending() == nil)
    }

    private static func dbURL(in dir: URL) -> URL {
        dir.appendingPathComponent("app.sqlite")
    }
}
