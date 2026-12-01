import Testing
import Foundation
import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("N10：趋势线三条持久化路径往返（finalize / pending / review）")
struct TrendLinePersistenceRoundtripTests {

    private func makeTrendSegment() -> DrawingObject {
        DrawingObject(
            id: "trend-seg-n10",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 12, price: 18.25),
                DrawingAnchor(period: .m60, candleIndex: 27, price: 21.75),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 4,
            period: .m60,
            lineSubType: .segment,
            lineStyle: .dash2,
            thickness: 3,
            colorToken: .cyan,
            labelMode: .hidden,
            locked: false
        )
    }

    private func assertTrendRoundtrip(_ loaded: DrawingObject?) throws {
        let obj = try #require(loaded)
        #expect(obj.toolType == .trend)
        #expect(obj.lineSubType == .segment)
        #expect(obj.anchors.count == 2)
        #expect(obj.anchors[0].period == .m60)
        #expect(obj.anchors[0].candleIndex == 12)
        #expect(obj.anchors[0].price == 18.25)
        #expect(obj.anchors[1].period == .m60)
        #expect(obj.anchors[1].candleIndex == 27)
        #expect(obj.anchors[1].price == 21.75)
    }

    @Test("N10a: finalize（drawings 关系表）往返")
    func finalizeRecordRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        let trend = makeTrendSegment()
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
        let id = try db.insertRecord(record, ops: [], drawings: [trend])
        let bundle = try db.loadRecordBundle(id: id)
        try assertTrendRoundtrip(bundle.2.first)
    }

    @Test("N10b: pending_training & pending_replay（JSON blob）双表往返")
    func pendingTablesRoundtrip() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.makeMigrator().migrate(queue)
        let fee = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let dd = DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        let trend = makeTrendSegment()

        let pending = try PendingTraining(
            trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: [trend], startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, sessionKey: "k-n10", drawingDefaultStyle: nil
        )
        try queue.write { try PendingTrainingRepositoryImpl.savePending($0, pending: pending) }
        let loadedPending = try queue.read { try PendingTrainingRepositoryImpl.loadPending($0) }
        try assertTrendRoundtrip(loadedPending?.drawings.first)

        let replay = try PendingReplay(
            recordId: 9, trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: [trend], startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, drawingDefaultStyle: nil
        )
        try queue.write { try PendingReplayRepositoryImpl.saveReplay($0, replay: replay) }
        let loadedReplay = try queue.read { try PendingReplayRepositoryImpl.loadReplay($0) }
        try assertTrendRoundtrip(loadedReplay?.drawings.first)
    }

    @Test("N10c: appendReviewDrawing + review_archive 往返")
    func reviewArchiveRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        try db.insertMinimalRecord(id: 1)

        let engine = TrainingEngine.preview(mode: .review)
        let trend = makeTrendSegment()
        #expect(engine.appendReviewDrawing(trend) == true)
        try db.saveWorking(recordId: 1, stepTick: 5, lossy: LossyDrawingArray(drawings: engine.reviewDrawings))
        try db.commitSaved(recordId: 1, lossy: LossyDrawingArray(drawings: engine.reviewDrawings))

        let archive = try #require(try db.loadArchive(recordId: 1))
        try assertTrendRoundtrip(archive.savedDrawings?.first)
    }
}
