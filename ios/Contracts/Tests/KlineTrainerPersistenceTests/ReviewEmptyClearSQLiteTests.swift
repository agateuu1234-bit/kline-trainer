import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

#if DEBUG
@MainActor
@Suite("D214: commitReview 删空原子清除（saved + working）vs hide-only / unknown 保真")
struct ReviewEmptyClearSQLiteTests {

    private let unknownDrawing = #"{"toolType":"__future__","z":1.0}"#

    private func makeFreshDB() throws -> (url: URL, db: DefaultAppDB) {
        let url = try AppDBFixture.makeFreshDB()
        let db = try DefaultAppDB(dbPath: url)
        try db.resetAllTrainingProgress(toCapital: 100_000)
        return (url, db)
    }

    private static func candles(m3Count: Int = 8) -> [Period: [KLineCandle]] {
        func c(_ p: Period, gi: Int, egi: Int, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? egi : gi
            return KLineCandle(
                period: p,
                datetime: 1 + Int64(dtIdx) * 180,
                open: 10,
                high: 11,
                low: 9,
                close: close,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: p == .m3 ? gi : nil,
                endGlobalIndex: egi
            )
        }
        let m3 = (0..<m3Count).map { c(.m3, gi: $0, egi: $0, close: 10 + Double($0) * 0.1) }
        let last = m3Count - 1
        let m60 = [
            c(.m60, gi: 0, egi: last / 2, close: 10.3),
            c(.m60, gi: last / 2 + 1, egi: last, close: 10.7),
        ]
        let daily = [c(.daily, gi: 0, egi: last, close: 10.7)]
        return [.m3: m3, .m60: m60, .daily: daily]
    }

    private func makeCoordinator(_ appDB: DefaultAppDB) -> TrainingSessionCoordinator {
        let cache = InMemoryCacheManager(pendingOwnerVerifier: appDB)
        cache._seedForTesting([
            TrainingSetFile(
                id: 1,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 2,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        return TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: Self.candles()),
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: SettingsStore(settingsDAO: appDB)
        )
    }

    private func makeRecord(_ appDB: DefaultAppDB) throws -> Int64 {
        try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: "set.sqlite",
                createdAt: 1,
                stockCode: "000001",
                stockName: "股",
                startYear: 2020,
                startMonth: 1,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: -0.03,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: false),
                finalTick: 7
            ),
            ops: [],
            drawings: [
                DrawingObject(
                    id: "O1",
                    toolType: .horizontal,
                    anchors: [DrawingAnchor(period: .m3, candleIndex: 1, price: 10)],
                    isExtended: false,
                    panelPosition: 0
                )
            ]
        )
    }

    @Test("严格为空时 commitReview 调用 clearArchive 同时清除 saved「已复盘」与 working「复盘中」")
    func commitReview_strictEmpty_clearsBothSavedAndWorkingAtomically() async throws {
        let (url, appDB) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rid = try makeRecord(appDB)

        let line = DrawingObject(
            id: "REV-1",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 2, price: 10.5)],
            isExtended: false,
            panelPosition: 0
        )
        try appDB.commitSaved(recordId: rid, lossy: LossyDrawingArray(drawings: [line]), hiddenOriginalIds: ["O1"], unknownTopLevel: [])
        try appDB.saveWorking(recordId: rid, stepTick: 2, lossy: LossyDrawingArray(drawings: [line]), hiddenOriginalIds: [], unknownTopLevel: [])
        #expect(try appDB.reviewMarker(recordId: rid) == .inProgress)

        let coord = makeCoordinator(appDB)
        let engine = try #require(try await coord.resumePendingReview(recordId: rid))
        engine.setReviewDrawingsForTesting([])
        engine.setReviewLossy(LossyDrawingArray(elements: []), hiddenIds: [], unknownTopLevel: [])

        try coord.commitReview(engine: engine)

        #expect(try appDB.loadArchive(recordId: rid) == nil)
        #expect(try appDB.reviewMarker(recordId: rid) == .none)
        #expect(try appDB.loadMarkers()[rid] == nil)
    }

    @Test("hide-only 存档 commitReview 走 commitSaved，绝不误清「已复盘」")
    func commitReview_hideOnly_persistsSavedAndDoesNotClear() async throws {
        let (url, appDB) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rid = try makeRecord(appDB)

        let coord = makeCoordinator(appDB)
        let engine = try await coord.review(recordId: rid)
        engine.setReviewDrawingsForTesting([])
        engine.setReviewLossy(LossyDrawingArray(elements: []), hiddenIds: ["O1"], unknownTopLevel: [])

        try coord.commitReview(engine: engine)

        let archive = try #require(try appDB.loadArchive(recordId: rid))
        #expect(archive.savedDrawings == [])
        #expect(archive.savedHiddenIds == ["O1"])
        #expect(try appDB.reviewMarker(recordId: rid) == .saved)
    }

    @Test("含 unknownRaw 的空已知画线存档 commitReview 保留「已复盘」与未知条字节")
    func commitReview_unknownRawPresent_doesNotClear() async throws {
        let (url, appDB) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rid = try makeRecord(appDB)

        let wrapper = #"{"drawings":[\#(unknownDrawing)],"hiddenIds":[]}"#
        try await appDB.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO review_archive (record_id, saved_drawings, updated_at) VALUES (?, ?, 0)",
                arguments: [rid, wrapper]
            )
        }

        let coord = makeCoordinator(appDB)
        let engine = try await coord.review(recordId: rid)
        #expect(engine.reviewDrawings.isEmpty)
        #expect(!engine.loadedReviewLossy.unknownRaw.isEmpty)

        try coord.commitReview(engine: engine)

        #expect(try appDB.reviewMarker(recordId: rid) == .saved)
        let col: String = try await appDB.dbQueue.read {
            try Row.fetchOne($0, sql: "SELECT saved_drawings FROM review_archive WHERE record_id = ?", arguments: [rid])!["saved_drawings"]
        }
        #expect(col.contains("__future__"))
    }

    @Test("含 unknownTopLevel 的空已知画线存档 commitReview 保留「已复盘」与未知顶层键")
    func commitReview_unknownTopLevelPresent_doesNotClear() async throws {
        let (url, appDB) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rid = try makeRecord(appDB)

        let wrapper = #"{"drawings":[],"hiddenIds":[],"futureTop":{"k":42}}"#
        try await appDB.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO review_archive (record_id, saved_drawings, updated_at) VALUES (?, ?, 0)",
                arguments: [rid, wrapper]
            )
        }

        let coord = makeCoordinator(appDB)
        let engine = try await coord.review(recordId: rid)
        #expect(engine.reviewDrawings.isEmpty)
        #expect(!engine.loadedReviewUnknownTopLevel.isEmpty)

        try coord.commitReview(engine: engine)

        #expect(try appDB.reviewMarker(recordId: rid) == .saved)
        let col: String = try await appDB.dbQueue.read {
            try Row.fetchOne($0, sql: "SELECT saved_drawings FROM review_archive WHERE record_id = ?", arguments: [rid])!["saved_drawings"]
        }
        #expect(col.contains(#""futureTop":{"k":42}"#))
    }

    @Test("P5.1: 跨周期全藏 hide-only 判脏、working/saved 落盘恢复，UI-only 虚影不判脏，恢复全部原线后删空清除")
    func bulkHideOnly_persistsAcrossPeriodsAndClearsWhenRestored() async throws {
        let (url, appDB) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rid = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: "set.sqlite",
                createdAt: 1,
                stockCode: "000001",
                stockName: "股",
                startYear: 2020,
                startMonth: 1,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: -0.03,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: false),
                finalTick: 7
            ),
            ops: [],
            drawings: [
                DrawingObject(
                    id: "O_M3",
                    toolType: .horizontal,
                    anchors: [DrawingAnchor(period: .m3, candleIndex: 1, price: 10)],
                    isExtended: false,
                    panelPosition: 0,
                    period: .m3
                ),
                DrawingObject(
                    id: "O_DAILY",
                    toolType: .horizontal,
                    anchors: [DrawingAnchor(period: .daily, candleIndex: 0, price: 10.5)],
                    isExtended: false,
                    panelPosition: 1,
                    period: .daily
                )
            ]
        )

        let coord = makeCoordinator(appDB)
        let engine = try await coord.review(recordId: rid)
        engine.toggleDrawingMode()
        #expect(coord.reviewNetChanged() == false)
        #expect(DrawingEditRouter.hideAllReviewOriginals(engine: engine) == true)
        #expect(engine.loadedReviewHiddenIds == ["O_M3", "O_DAILY"])
        #expect(coord.reviewNetChanged() == true)
        try coord.persistReviewWorkingIfChanged(engine: engine)
        #expect(try appDB.reviewMarker(recordId: rid) == .inProgress)

        try coord.commitReview(engine: engine)
        let savedArchive = try #require(try appDB.loadArchive(recordId: rid))
        #expect(savedArchive.savedDrawings == [])
        #expect(savedArchive.savedHiddenIds == ["O_M3", "O_DAILY"])
        #expect(try appDB.reviewMarker(recordId: rid) == .saved)

        let reopened = try await coord.review(recordId: rid)
        reopened.toggleDrawingMode()
        #expect(reopened.loadedReviewHiddenIds == ["O_M3", "O_DAILY"])
        #expect(coord.reviewNetChanged() == false)
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: reopened)
        #expect(reopened.drawingSession.revealingHiddenOriginals == true)
        #expect(coord.reviewNetChanged() == false)

        #expect(DrawingEditRouter.restoreAllReviewOriginals(engine: reopened) == true)
        #expect(reopened.loadedReviewHiddenIds.isEmpty)
        #expect(reopened.drawingSession.revealingHiddenOriginals == false)
        #expect(coord.reviewNetChanged() == true)
        try coord.commitReview(engine: reopened)
        #expect(try appDB.loadArchive(recordId: rid) == nil)
        #expect(try appDB.reviewMarker(recordId: rid) == .none)
    }
}
#endif
