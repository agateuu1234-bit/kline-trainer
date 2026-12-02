import Testing
import Foundation
import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-6 N12：折线 N = 2/3/7 三档零迁移三路径持久化往返逐锚保真")
struct PolylinePersistenceRoundtripTests {

    private func makePolyline(id: DrawingID, anchorCount: Int) -> DrawingObject {
        let anchors = (0..<anchorCount).map { i in
            DrawingAnchor(
                period: .m60,
                candleIndex: 10 + i * 7,
                price: 15.25 + Double(i) * 1.125 + (i.isMultiple(of: 2) ? 0.0 : -0.5)
            )
        }
        return DrawingObject(
            id: id,
            toolType: .polyline,
            anchors: anchors,
            isExtended: false,
            panelPosition: 0,
            revealTick: anchorCount,
            period: .m60,
            lineSubType: .segment,
            lineStyle: .dash2,
            thickness: 3,
            colorToken: .cyan,
            labelMode: .hidden
        )
    }

    private func assertPolylineRoundtrip(_ loaded: DrawingObject?, expected: DrawingObject) throws {
        let poly = try #require(loaded, "缺失折线持久化记录 id=\(expected.id)")
        #expect(poly.id == expected.id)
        #expect(poly.toolType == .polyline)
        #expect(poly.period == expected.period)
        #expect(poly.lineSubType == expected.lineSubType)
        #expect(poly.lineStyle == expected.lineStyle)
        #expect(poly.thickness == expected.thickness)
        #expect(poly.colorToken == expected.colorToken)
        #expect(poly.labelMode == .hidden)
        #expect(poly.anchors.count == expected.anchors.count)
        for (idx, expAnchor) in expected.anchors.enumerated() {
            #expect(poly.anchors[idx].period == expAnchor.period)
            #expect(poly.anchors[idx].candleIndex == expAnchor.candleIndex)
            #expect(abs(poly.anchors[idx].price - expAnchor.price) < 1e-9)
        }
    }

    @Test("N12 零迁移合约与数据库版本：CONTRACT_VERSION == 1.16 且 PRAGMA user_version == 8")
    func zeroMigrationVersionInvariants() throws {
        #expect(CONTRACT_VERSION == "1.16")
        let queue = try DatabaseQueue()
        try AppDBMigrations.makeMigrator().migrate(queue)
        let uv: Int = try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        #expect(uv == 8)
    }

    @Test("N12 ①a: finalize（drawings 关系表）折线 N = 2 / 3 / 7 往返逐锚一致")
    func finalizeRecordRoundtripN2N3N7() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        let items = [2, 3, 7].map { makePolyline(id: "poly-fin-\($0)", anchorCount: $0) }
        let record = TrainingRecord(
            id: nil,
            trainingSetFilename: "set.sqlite",
            createdAt: 1000,
            stockCode: "SH600000",
            stockName: "测试股",
            startYear: 2024,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 10
        )
        let id = try db.insertRecord(record, ops: [], drawings: items)
        let bundle = try db.loadRecordBundle(id: id)
        for expected in items {
            try assertPolylineRoundtrip(bundle.2.first { $0.id == expected.id }, expected: expected)
        }
    }

    @Test("N12 ①b: pending_training & pending_replay（JSON blob）折线 N = 2 / 3 / 7 往返逐锚一致")
    func pendingTablesRoundtripN2N3N7() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.makeMigrator().migrate(queue)
        let fee = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let dd = DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        let items = [2, 3, 7].map { makePolyline(id: "poly-pend-\($0)", anchorCount: $0) }

        let pending = try PendingTraining(
            trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: items, startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, sessionKey: "k-p1c6", drawingDefaultStyle: nil
        )
        try queue.write { try PendingTrainingRepositoryImpl.savePending($0, pending: pending) }
        let loadedPending = try queue.read { try PendingTrainingRepositoryImpl.loadPending($0) }
        for expected in items {
            try assertPolylineRoundtrip(loadedPending?.drawings.first { $0.id == expected.id }, expected: expected)
        }

        let replay = try PendingReplay(
            recordId: 9, trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: items, startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, drawingDefaultStyle: nil
        )
        try queue.write { try PendingReplayRepositoryImpl.saveReplay($0, replay: replay) }
        let loadedReplay = try queue.read { try PendingReplayRepositoryImpl.loadReplay($0) }
        for expected in items {
            try assertPolylineRoundtrip(loadedReplay?.drawings.first { $0.id == expected.id }, expected: expected)
        }
    }

    @Test("N12 ①c: appendReviewDrawing + review_archive 折线 N = 2 / 3 / 7 往返逐锚一致")
    func reviewArchiveRoundtripN2N3N7() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        try db.insertMinimalRecord(id: 1)

        let engine = TrainingEngine.preview(mode: .review)
        let items = [2, 3, 7].map { makePolyline(id: "poly-rev-\($0)", anchorCount: $0) }
        for item in items {
            #expect(engine.appendReviewDrawing(item) == true)
        }
        try db.saveWorking(recordId: 1, stepTick: 5, lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
                           hiddenOriginalIds: [], unknownTopLevel: [])
        let workingArchive = try #require(try db.loadArchive(recordId: 1))
        for expected in items {
            try assertPolylineRoundtrip(workingArchive.workingDrawings?.first { $0.id == expected.id }, expected: expected)
        }

        try db.commitSaved(recordId: 1, lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
                           hiddenOriginalIds: [], unknownTopLevel: [])
        let savedArchive = try #require(try db.loadArchive(recordId: 1))
        for expected in items {
            try assertPolylineRoundtrip(savedArchive.savedDrawings?.first { $0.id == expected.id }, expected: expected)
        }
    }
}
