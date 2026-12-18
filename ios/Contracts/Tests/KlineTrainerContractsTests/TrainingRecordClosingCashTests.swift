import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("TrainingRecord resolvedClosingCash, LedgerNumericBounds & Codable compatibility")
struct TrainingRecordClosingCashTests {

    private static func makeV1Record(
        schemaVersion: Int = 3,
        totalCapital: Double = 1e20,
        profit: Double = 99.95 - 1e20,
        returnRate: Double = (99.95 - 1e20) / 1e20,
        maxDrawdown: Double = -0.5,
        closingCash: Double? = 99.95,
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash,
        epochRevision: Int64? = 1
    ) -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "999003.SZ_1774972800.sqlite",
            trainingSetSchemaVersion: schemaVersion,
            createdAt: 1_700_000_000,
            stockCode: "999003",
            stockName: "测试V3",
            startYear: 2026,
            startMonth: 1,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false),
            finalTick: 10,
            closingCash: closingCash,
            writerVersion: writerVersion
        ).withEpoch(id: 1, revision: epochRevision)
    }

    @Test("resolvedClosingCash：v1 精确返回 closingCash(1e20 -> 99.95)，legacy 返回 max(0, totalCapital+profit)，半残/漂移/越界抛 .dbCorrupted")
    func resolvedClosingCash_enforcesStrictPairedInvariants() throws {
        // v1 exact cash C1 case: 1e20 -> 99.95 (would cancel to 0.0 under totalCapital + profit)
        let v1Record = Self.makeV1Record()
        #expect(try v1Record.resolvedClosingCash() == 99.95)

        // v1 -0.0 closingCash normalized to +0.0
        let v1Zero = Self.makeV1Record(
            totalCapital: 100.0,
            profit: -100.0,
            returnRate: -1.0,
            maxDrawdown: -1.0,
            closingCash: -0.0
        )
        let resolvedZero = try v1Zero.resolvedClosingCash()
        #expect(resolvedZero.bitPattern == 0.0.bitPattern)

        // Legacy v2 & pre-0014 v3 records
        let legacyPositive = Self.makeV1Record(
            schemaVersion: 2,
            totalCapital: 100_000.0,
            profit: 1_234.5,
            returnRate: 0.012345,
            maxDrawdown: -0.05,
            closingCash: nil,
            writerVersion: nil,
            epochRevision: nil
        )
        #expect(try legacyPositive.resolvedClosingCash() == 101_234.5)

        let legacyNegativeClamped = Self.makeV1Record(
            schemaVersion: 3,
            totalCapital: 100_000.0,
            profit: -120_000.0,
            returnRate: -1.2,
            maxDrawdown: -1.0,
            closingCash: nil,
            writerVersion: nil,
            epochRevision: nil
        )
        #expect(try legacyNegativeClamped.resolvedClosingCash() == 0.0)

        let legacyOverflow = Self.makeV1Record(
            schemaVersion: 2,
            totalCapital: .greatestFiniteMagnitude,
            profit: .greatestFiniteMagnitude,
            returnRate: 1.0,
            maxDrawdown: 0.0,
            closingCash: nil,
            writerVersion: nil,
            epochRevision: nil
        )
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try legacyOverflow.resolvedClosingCash()
        }

        // Invalid / half-paired / drifted / out-of-bounds cases
        let invalidRecords: [TrainingRecord] = [
            Self.makeV1Record(closingCash: 99.95, writerVersion: nil),
            Self.makeV1Record(closingCash: nil, writerVersion: 1),
            Self.makeV1Record(writerVersion: 2),
            Self.makeV1Record(schemaVersion: 2),
            Self.makeV1Record(epochRevision: nil),
            Self.makeV1Record(epochRevision: 0),
            Self.makeV1Record(totalCapital: 100.0, profit: -100.01, returnRate: -1.0001, closingCash: -0.01),
            Self.makeV1Record(closingCash: .infinity),
            Self.makeV1Record(closingCash: .nan),
            Self.makeV1Record(totalCapital: 0.0, profit: 99.95, returnRate: 0.0),
            Self.makeV1Record(profit: (99.95 - 1e20).nextUp),
            Self.makeV1Record(returnRate: ((99.95 - 1e20) / 1e20).nextDown),
            Self.makeV1Record(maxDrawdown: 0.01),
            Self.makeV1Record(maxDrawdown: -1.0001),
            Self.makeV1Record(maxDrawdown: .nan),
        ]
        for bad in invalidRecords {
            #expect(throws: AppError.persistence(.dbCorrupted)) {
                _ = try bad.resolvedClosingCash()
            }
        }
    }

    @Test("Codable 兼容性：旧快照无 closingCash/writerVersion/replaySessionKey 时正常解码为 nil，新字段往返无损")
    func codableBackwardCompatibility_decodesLegacySnapshots() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // 1) TrainingRecord without closingCash / writerVersion
        let legacyRecordJSON = """
        {
            "id": 7,
            "trainingSetFilename": "a.sqlite",
            "trainingSetSchemaVersion": 3,
            "createdAt": 1700000000,
            "stockCode": "600519",
            "stockName": "贵州茅台",
            "startYear": 2024,
            "startMonth": 1,
            "totalCapital": 100000.0,
            "profit": 500.0,
            "returnRate": 0.005,
            "maxDrawdown": -0.02,
            "buyCount": 1,
            "sellCount": 1,
            "feeSnapshot": {"commissionRate": 0.0001, "minCommissionEnabled": true},
            "finalTick": 20
        }
        """.data(using: .utf8)!
        let decodedLegacyRecord = try decoder.decode(TrainingRecord.self, from: legacyRecordJSON)
        #expect(decodedLegacyRecord.closingCash == nil)
        #expect(decodedLegacyRecord.writerVersion == nil)

        let v1Record = Self.makeV1Record()
        let roundtrippedRecord = try decoder.decode(TrainingRecord.self, from: try encoder.encode(v1Record))
        #expect(roundtrippedRecord == v1Record)
        #expect(roundtrippedRecord.closingCash == 99.95)
        #expect(roundtrippedRecord.writerVersion == 1)

        // 2) PendingTraining without writerVersion -> nil, with writerVersion -> 1
        let legacyPending = try PendingTraining(
            trainingSetFilename: "a.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x01]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-1"
        )
        let legacyPendingData = try encoder.encode(legacyPending)
        var pendingDict = try JSONSerialization.jsonObject(with: legacyPendingData) as! [String: Any]
        pendingDict.removeValue(forKey: "writerVersion")
        let strippedPendingData = try JSONSerialization.data(withJSONObject: pendingDict)
        let decodedLegacyPending = try decoder.decode(PendingTraining.self, from: strippedPendingData)
        #expect(decodedLegacyPending.writerVersion == nil)

        let v1Pending = try PendingTraining(
            trainingSetFilename: "a.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x01]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-1",
            writerVersion: 1
        )
        let roundtrippedPending = try decoder.decode(PendingTraining.self, from: try encoder.encode(v1Pending))
        #expect(roundtrippedPending == v1Pending)
        #expect(roundtrippedPending.writerVersion == 1)

        // 3) PendingReplay without writerVersion / replaySessionKey -> nil, with both -> roundtrip
        let legacyReplay = try PendingReplay(
            recordId: 9,
            trainingSetFilename: "a.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x01]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
        let legacyReplayData = try encoder.encode(legacyReplay)
        var replayDict = try JSONSerialization.jsonObject(with: legacyReplayData) as! [String: Any]
        replayDict.removeValue(forKey: "writerVersion")
        replayDict.removeValue(forKey: "replaySessionKey")
        let strippedReplayData = try JSONSerialization.data(withJSONObject: replayDict)
        let decodedLegacyReplay = try decoder.decode(PendingReplay.self, from: strippedReplayData)
        #expect(decodedLegacyReplay.writerVersion == nil)
        #expect(decodedLegacyReplay.replaySessionKey == nil)

        let v1Replay = try PendingReplay(
            recordId: 9,
            trainingSetFilename: "a.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x01]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            writerVersion: 1,
            replaySessionKey: "rsk-1"
        )
        let roundtrippedReplay = try decoder.decode(PendingReplay.self, from: try encoder.encode(v1Replay))
        #expect(roundtrippedReplay == v1Replay)
        #expect(roundtrippedReplay.writerVersion == 1)
        #expect(roundtrippedReplay.replaySessionKey == "rsk-1")

        // 4) LedgerNumericBounds & ReplaySlotInfo
        #expect(LedgerNumericBounds.normalizedZero(-0.0).bitPattern == 0.0.bitPattern)
        #expect(LedgerNumericBounds.exactOpeningCapitalMatches(100_000.0, expected: 100_000.0))
        #expect(!LedgerNumericBounds.exactOpeningCapitalMatches((100_000.0).nextDown, expected: 100_000.0))
        #expect(!LedgerNumericBounds.exactOpeningCapitalMatches(100_000.0 + 5e-7, expected: 100_000.0))
        #expect(!LedgerNumericBounds.exactOpeningCapitalMatches(0.0, expected: 0.0))

        let defaultSlot = ReplaySlotInfo(recordId: 1, trainingSetFilename: "a.sqlite")
        #expect(defaultSlot.writerVersion == nil)
        #expect(defaultSlot.startedAt == 0)
        #expect(defaultSlot.replaySessionKey == nil)
        let v1Slot = ReplaySlotInfo(
            recordId: 1,
            trainingSetFilename: "a.sqlite",
            trainingSetSchemaVersion: 3,
            writerVersion: 1,
            startedAt: 1_700_000_000,
            replaySessionKey: "rsk-1"
        )
        #expect(v1Slot.writerVersion == 1)
        #expect(v1Slot.startedAt == 1_700_000_000)
        #expect(v1Slot.replaySessionKey == "rsk-1")
    }
}
