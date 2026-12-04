import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("P2a 零迁移三路径持久化：golden (2 锚) & wave (3 锚) finalize / pending / review 逐字段保真")
struct GoldenWavePersistenceRoundtripTests {

    private func makeFixtures() -> [DrawingObject] {
        [
            DrawingObject(
                id: "golden-seg-left",
                toolType: .golden,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 12, price: 24.5),
                    DrawingAnchor(period: .m60, candleIndex: 35, price: 38.75),
                ],
                isExtended: false,
                panelPosition: 0,
                revealTick: 0,
                period: .m60,
                lineSubType: .segment,
                lineStyle: .dash1,
                thickness: 2,
                colorToken: .orange,
                labelMode: .left,
                locked: false,
                text: "",
                fontSize: 14,
                textColorToken: .orange,
                textForm: .plain,
                tailAnchor: nil
            ),
            DrawingObject(
                id: "golden-ray-right",
                toolType: .golden,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 18, price: 42.10),
                    DrawingAnchor(period: .m60, candleIndex: 28, price: 29.80),
                ],
                isExtended: true,
                panelPosition: 0,
                revealTick: 0,
                period: .m60,
                lineSubType: .ray,
                lineStyle: .solid,
                thickness: 3,
                colorToken: .cyan,
                labelMode: .right,
                locked: true,
                text: "",
                fontSize: 16,
                textColorToken: .cyan,
                textForm: .plain,
                tailAnchor: nil
            ),
            DrawingObject(
                id: "wave-seg-left",
                toolType: .wave,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 5, price: 15.25),
                    DrawingAnchor(period: .m60, candleIndex: 14, price: 22.75),
                    DrawingAnchor(period: .m60, candleIndex: 21, price: 18.40),
                ],
                isExtended: false,
                panelPosition: 0,
                revealTick: 0,
                period: .m60,
                lineSubType: .segment,
                lineStyle: .solid,
                thickness: 1,
                colorToken: .blue,
                labelMode: .left,
                locked: false,
                text: "",
                fontSize: 14,
                textColorToken: .blue,
                textForm: .plain,
                tailAnchor: nil
            ),
            DrawingObject(
                id: "wave-ray-right",
                toolType: .wave,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 30, price: 55.00),
                    DrawingAnchor(period: .m60, candleIndex: 36, price: 44.50),
                    DrawingAnchor(period: .m60, candleIndex: 42, price: 48.20),
                ],
                isExtended: true,
                panelPosition: 0,
                revealTick: 0,
                period: .m60,
                lineSubType: .ray,
                lineStyle: .dash2,
                thickness: 2,
                colorToken: .purple,
                labelMode: .right,
                locked: true,
                text: "",
                fontSize: 18,
                textColorToken: .purple,
                textForm: .plain,
                tailAnchor: nil
            ),
        ]
    }

    private func assertRoundtripEqual(_ actual: DrawingObject?, expected: DrawingObject) throws {
        let got = try #require(actual)
        #expect(got.id == expected.id)
        #expect(got.toolType == expected.toolType)
        #expect(got.period == expected.period)
        #expect(got.lineSubType == expected.lineSubType)
        #expect(got.isExtended == expected.isExtended)
        #expect(got.lineStyle == expected.lineStyle)
        #expect(got.thickness == expected.thickness)
        #expect(got.colorToken == expected.colorToken)
        #expect(got.labelMode == expected.labelMode)
        #expect(got.locked == expected.locked)
        #expect(got.fontSize == expected.fontSize)
        #expect(got.textColorToken == expected.textColorToken)
        #expect(got.anchors.count == expected.anchors.count)
        for (g, e) in zip(got.anchors, expected.anchors) {
            #expect(g.period == e.period)
            #expect(g.candleIndex == e.candleIndex)
            #expect(g.price == e.price)
        }
    }

    @Test("零迁移合约与数据库版本：CONTRACT_VERSION == 1.17 且 PRAGMA user_version == 8")
    func zeroMigrationContractAndSchemaVersion() throws {
        #expect(CONTRACT_VERSION == "1.17")
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let queue = try DatabaseQueue(path: url.path)
        let uv: Int = try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        #expect(uv == 8)
    }

    @Test("finalize 路径：insertRecord / loadRecordBundle 黄金率 2 锚 + 波浪尺 3 锚往返逐字段保真")
    func finalizeRecordBundleRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        let items = makeFixtures()

        let record = TrainingRecord(
            id: nil,
            trainingSetFilename: "gw-set.zip",
            createdAt: 1_700_000_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2025,
            startMonth: 6,
            totalCapital: 100_000,
            profit: 1200,
            returnRate: 0.012,
            maxDrawdown: 0.01,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 120
        )
        let id = try db.insertRecord(record, ops: [], drawings: items)
        let (_, _, loadedDrawings) = try db.loadRecordBundle(id: id)
        for expected in items {
            try assertRoundtripEqual(loadedDrawings.first { $0.id == expected.id }, expected: expected)
        }
    }

    @Test("pending 路径：PendingTrainingRepositoryImpl & PendingReplayRepositoryImpl 逐字段往返保真")
    func pendingTrainingAndReplayRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        _ = try DefaultAppDB(dbPath: url)
        let queue = try DatabaseQueue(path: url.path)
        let items = makeFixtures()

        let pending = try PendingTraining(
            trainingSetFilename: "gw-pending.zip",
            globalTickIndex: 42,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data(),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: items,
            startedAt: 1_700_000_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial,
            sessionKey: "gw-session"
        )
        try queue.write { try PendingTrainingRepositoryImpl.savePending($0, pending: pending) }
        let loadedPending = try queue.read { try PendingTrainingRepositoryImpl.loadPending($0) }
        for expected in items {
            try assertRoundtripEqual(loadedPending?.drawings.first { $0.id == expected.id }, expected: expected)
        }

        let replay = try PendingReplay(
            recordId: 7,
            trainingSetFilename: "gw-replay.zip",
            globalTickIndex: 18,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data(),
            cashBalance: 98_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(drawings: items),
            startedAt: 1_700_000_001_000,
            accumulatedCapital: 100_000,
            drawdown: .initial
        )
        try queue.write { try PendingReplayRepositoryImpl.saveReplay($0, replay: replay) }
        let loadedReplay = try queue.read { try PendingReplayRepositoryImpl.loadReplay($0) }
        for expected in items {
            try assertRoundtripEqual(loadedReplay?.drawings.first { $0.id == expected.id }, expected: expected)
        }
    }

    @Test("review 路径：saveWorking / commitSaved / loadArchive 逐字段往返保真")
    func reviewArchiveRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        try db.insertMinimalRecord(id: 1)

        let engine = TrainingEngine.preview(mode: .review)
        let items = makeFixtures()
        for item in items {
            #expect(engine.appendReviewDrawing(item) == true)
        }

        try db.saveWorking(
            recordId: 1, stepTick: 5,
            lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
            hiddenOriginalIds: [], unknownTopLevel: []
        )
        let working = try #require(try db.loadArchive(recordId: 1))
        for expected in items {
            try assertRoundtripEqual(working.workingDrawings?.first { $0.id == expected.id }, expected: expected)
        }

        try db.commitSaved(
            recordId: 1,
            lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
            hiddenOriginalIds: [], unknownTopLevel: []
        )
        let saved = try #require(try db.loadArchive(recordId: 1))
        for expected in items {
            try assertRoundtripEqual(saved.savedDrawings?.first { $0.id == expected.id }, expected: expected)
        }
    }
}
