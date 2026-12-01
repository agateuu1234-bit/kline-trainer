import Testing
import Foundation
import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-5 §8 第 1/3 组举证：通道线（3 锚）与箱体（2 锚）三条持久化路径往返保真")
struct ChannelRectPersistenceRoundtripTests {

    private func makeChannelRay() -> DrawingObject {
        DrawingObject(
            id: "channel-ray-n8",
            toolType: .channel,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 10, price: 18.25),
                DrawingAnchor(period: .m60, candleIndex: 28, price: 22.50),
                DrawingAnchor(period: .m60, candleIndex: 16, price: 24.75),
            ],
            isExtended: true,
            panelPosition: 0,
            revealTick: 3,
            period: .m60,
            lineSubType: .ray,
            lineStyle: .dash3,
            thickness: 4,
            colorToken: .purple,
            labelMode: .hidden,
            locked: true
        )
    }

    private func makeRectSegment() -> DrawingObject {
        DrawingObject(
            id: "rect-seg-n8",
            toolType: .rect,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 12, price: 15.50),
                DrawingAnchor(period: .m60, candleIndex: 35, price: 21.00),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 5,
            period: .m60,
            lineSubType: .segment,
            lineStyle: .dash1,
            thickness: 2,
            colorToken: .blue,
            labelMode: .hidden,
            locked: false
        )
    }

    private func assertChannelRoundtrip(_ loaded: DrawingObject?) throws {
        let obj = try #require(loaded)
        #expect(obj.toolType == .channel)
        #expect(obj.lineSubType == .ray)
        #expect(obj.lineStyle == .dash3)
        #expect(obj.thickness == 4)
        #expect(obj.colorToken == .purple)
        #expect(obj.locked == true)
        #expect(obj.anchors.count == 3)
        #expect(obj.anchors[0].period == .m60 && obj.anchors[0].candleIndex == 10 && obj.anchors[0].price == 18.25)
        #expect(obj.anchors[1].period == .m60 && obj.anchors[1].candleIndex == 28 && obj.anchors[1].price == 22.50)
        #expect(obj.anchors[2].period == .m60 && obj.anchors[2].candleIndex == 16 && obj.anchors[2].price == 24.75)
    }

    private func assertRectRoundtrip(_ loaded: DrawingObject?) throws {
        let obj = try #require(loaded)
        #expect(obj.toolType == .rect)
        #expect(obj.lineSubType == .segment)
        #expect(obj.lineStyle == .dash1)
        #expect(obj.thickness == 2)
        #expect(obj.colorToken == .blue)
        #expect(obj.locked == false)
        #expect(obj.anchors.count == 2)
        #expect(obj.anchors[0].period == .m60 && obj.anchors[0].candleIndex == 12 && obj.anchors[0].price == 15.50)
        #expect(obj.anchors[1].period == .m60 && obj.anchors[1].candleIndex == 35 && obj.anchors[1].price == 21.00)
    }

    @Test("N8 / 第 1 组 & 第 3 组 ①a: finalize（drawings 关系表）通道线 3 锚与箱体 2 锚往返")
    func finalizeRecordRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        let ch = makeChannelRay()
        let rect = makeRectSegment()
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
        let id = try db.insertRecord(record, ops: [], drawings: [ch, rect])
        let bundle = try db.loadRecordBundle(id: id)
        try assertChannelRoundtrip(bundle.2.first { $0.toolType == .channel })
        try assertRectRoundtrip(bundle.2.first { $0.toolType == .rect })
    }

    @Test("N8 / 第 1 组 & 第 3 组 ①b: pending_training & pending_replay（JSON blob）通道线 3 锚与箱体 2 锚往返")
    func pendingTablesRoundtrip() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.makeMigrator().migrate(queue)
        let fee = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let dd = DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        let ch = makeChannelRay()
        let rect = makeRectSegment()

        let pending = try PendingTraining(
            trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: [ch, rect], startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, sessionKey: "k-p1c5", drawingDefaultStyle: nil
        )
        try queue.write { try PendingTrainingRepositoryImpl.savePending($0, pending: pending) }
        let loadedPending = try queue.read { try PendingTrainingRepositoryImpl.loadPending($0) }
        try assertChannelRoundtrip(loadedPending?.drawings.first { $0.toolType == .channel })
        try assertRectRoundtrip(loadedPending?.drawings.first { $0.toolType == .rect })

        let replay = try PendingReplay(
            recordId: 9, trainingSetFilename: "z.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data([1]),
            cashBalance: 90_000, feeSnapshot: fee, tradeOperations: [],
            drawings: [ch, rect], startedAt: 123, accumulatedCapital: 100_000,
            drawdown: dd, drawingDefaultStyle: nil
        )
        try queue.write { try PendingReplayRepositoryImpl.saveReplay($0, replay: replay) }
        let loadedReplay = try queue.read { try PendingReplayRepositoryImpl.loadReplay($0) }
        try assertChannelRoundtrip(loadedReplay?.drawings.first { $0.toolType == .channel })
        try assertRectRoundtrip(loadedReplay?.drawings.first { $0.toolType == .rect })
    }

    @Test("N8 / 第 3 组 ①c: appendReviewDrawing + review_archive 通道线 3 锚与箱体 2 锚往返")
    func reviewArchiveRoundtrip() throws {
        let url = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: url)
        try db.insertMinimalRecord(id: 1)

        let engine = TrainingEngine.preview(mode: .review)
        let ch = makeChannelRay()
        let rect = makeRectSegment()
        #expect(engine.appendReviewDrawing(ch) == true)
        #expect(engine.appendReviewDrawing(rect) == true)
        try db.saveWorking(recordId: 1, stepTick: 5, lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
                           hiddenOriginalIds: [], unknownTopLevel: [])
        try db.commitSaved(recordId: 1, lossy: LossyDrawingArray(drawings: engine.reviewDrawings),
                           hiddenOriginalIds: [], unknownTopLevel: [])

        let archive = try #require(try db.loadArchive(recordId: 1))
        try assertChannelRoundtrip(archive.savedDrawings?.first { $0.toolType == .channel })
        try assertRectRoundtrip(archive.savedDrawings?.first { $0.toolType == .rect })
    }
}
