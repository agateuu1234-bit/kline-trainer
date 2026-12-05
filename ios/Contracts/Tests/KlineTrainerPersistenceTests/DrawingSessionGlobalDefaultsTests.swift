// DrawingSessionGlobalDefaultsTests.swift
// 画线 P6 Task 3：验证 DrawingSession 增量扩展、5 大对局入口全局默认注入、
// Replay clean-skip 回归、续局方案 A 兼容与局内修改不回写全局不变量。
import Foundation
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

#if DEBUG
@MainActor
@Suite("P6：DrawingSession 全局默认注入与不回写不变量")
struct DrawingSessionGlobalDefaultsTests {

    private func makeFreshDB() throws -> (url: URL, db: DefaultAppDB) {
        let url = try AppDBFixture.makeFreshDB()
        return (url, try DefaultAppDB(dbPath: url))
    }

    private static func candles(m3Count: Int = 8) -> [Period: [KLineCandle]] {
        func c(_ p: Period, gi: Int, egi: Int, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? egi : gi
            return KLineCandle(period: p, datetime: 1 + Int64(dtIdx) * 180, open: 10, high: 11, low: 9,
                               close: close, volume: 1000, amount: nil, ma66: nil,
                               bollUpper: nil, bollMid: nil, bollLower: nil,
                               macdDiff: nil, macdDea: nil, macdBar: nil,
                               globalIndex: p == .m3 ? gi : nil, endGlobalIndex: egi)
        }
        let m3 = (0..<m3Count).map { c(.m3, gi: $0, egi: $0, close: 10 + Double($0) * 0.1) }
        let last = m3Count - 1
        let m60 = [c(.m60, gi: 0, egi: last / 2, close: 10.3),
                   c(.m60, gi: last / 2 + 1, egi: last, close: 10.7)]
        let daily = [c(.daily, gi: 0, egi: last, close: 10.7)]
        return [.m3: m3, .m60: m60, .daily: daily]
    }

    private func makeCoordinator(db appDB: DefaultAppDB, settings: SettingsStore) -> TrainingSessionCoordinator {
        let cache = InMemoryCacheManager()
        cache._seedForTesting([TrainingSetFile(id: 1, filename: "set.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
            schemaVersion: 1, lastAccessedAt: 1, downloadedAt: 1)])
        return TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: Self.candles()),
            recordRepo: appDB, pendingRepo: appDB,
            pendingReplayRepo: appDB, reviewArchiveRepo: appDB,
            finalization: appDB, settingsDAO: appDB, cache: cache,
            settings: settings)
    }

    private func seedFinishedRecord(db appDB: DefaultAppDB) throws -> Int64 {
        try appDB.insertRecord(TrainingRecord(
            id: nil, trainingSetFilename: "set.sqlite", createdAt: 1,
            stockCode: "000001", stockName: "股", startYear: 2020, startMonth: 1,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: -0.03,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: false),
            finalTick: 7), ops: [], drawings: [])
    }

    private func makeCustomGlobalDefaults() -> DrawingGlobalDefaults {
        var defaults = DrawingGlobalDefaults.default
        defaults.snapEnabled = false

        var h = DrawingDefaultStyle()
        h.lineSubType = .ray
        h.lineStyle = .dash2
        h.thickness = 3
        h.colorToken = .cyan
        h.labelMode = .right
        defaults.setStyle(h, for: .horizontal)

        var trend = DrawingDefaultStyle()
        trend.lineSubType = .segment
        trend.lineStyle = .dash1
        trend.thickness = 2
        trend.colorToken = .blue
        defaults.setStyle(trend, for: .trend)

        var golden = DrawingDefaultStyle()
        golden.lineSubType = .segment
        golden.lineStyle = .dash4
        golden.thickness = 4
        golden.colorToken = .purple
        golden.labelMode = .left
        defaults.setStyle(golden, for: .golden)

        defaults.setTextStyle(DrawingTextDefaultStyle(fontSize: 21, textColorToken: .green, textForm: .plain))
        return defaults
    }

    private func assertSessionMatchesCustom(_ session: DrawingSession, _ custom: DrawingGlobalDefaults) {
        #expect(session.snapEnabled == false)
        #expect(session.textDefaultStyle == custom.textStyle)
        #expect(session.defaultStyle == custom.style(for: .horizontal))

        session.activate(tool: .horizontal)
        #expect(session.defaultStyle == custom.style(for: .horizontal))
        session.activate(tool: .trend)
        #expect(session.defaultStyle == custom.style(for: .trend))
        session.activate(tool: .golden)
        #expect(session.defaultStyle == custom.style(for: .golden))
        session.deactivate()
    }

    @Test("DrawingSession.seedGlobalDefaults 与 setSnapEnabled 直接生效且支持多工具各自默认")
    func drawingSessionUnitSeedAndSnapToggle() {
        let custom = makeCustomGlobalDefaults()
        let session = DrawingSession()
        #expect(session.snapEnabled == true)

        session.seedGlobalDefaults(custom)
        assertSessionMatchesCustom(session, custom)

        session.setSnapEnabled(true)
        #expect(session.snapEnabled == true)
    }

    @Test("4 个非续局入口（startNewNormalSession / replay / review / resumePendingReview）均注入全局默认")
    func allFreshAndReviewEntryPointsSeedGlobalDefaults() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let custom = makeCustomGlobalDefaults()
        let settings = SettingsStore(settingsDAO: db)
        try await settings.update { $0.drawingGlobalDefaults = custom }

        let coordinator = makeCoordinator(db: db, settings: settings)
        let recordId = try seedFinishedRecord(db: db)

        let normalEngine = try await coordinator.startNewNormalSession()
        assertSessionMatchesCustom(normalEngine.drawingSession, custom)
        await coordinator.endSession()

        let replayEngine = try await coordinator.replay(recordId: recordId)
        assertSessionMatchesCustom(replayEngine.drawingSession, custom)
        await coordinator.endSession()

        let reviewEngine = try await coordinator.review(recordId: recordId)
        assertSessionMatchesCustom(reviewEngine.drawingSession, custom)
        await coordinator.endSession()

        // 构造 inProgress 复盘存档后再验证 resumePendingReview
        let markerLine = DrawingObject(
            id: "line-1", toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 0, price: 10.0)],
            isExtended: true, panelPosition: 0
        )
        try db.saveWorking(recordId: recordId, working: ReviewWorking(
            stepTick: 3,
            lossy: try LossyDrawingArray(drawings: [markerLine]),
            hiddenOriginalIds: [],
            unknownTopLevel: []
        ))
        let resumedReview = try #require(try await coordinator.resumePendingReview(recordId: recordId))
        assertSessionMatchesCustom(resumedReview.drawingSession, custom)
        await coordinator.endSession()
    }

    @Test("Replay clean-skip 回归：自定义非出厂水平线全局默认后开新 Replay 未操作不触发脏落盘")
    func freshReplayWithNonFactoryHorizontalGlobalDefaultCleanSkips() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let custom = makeCustomGlobalDefaults()
        let settings = SettingsStore(settingsDAO: db)
        try await settings.update { $0.drawingGlobalDefaults = custom }

        let coordinator = makeCoordinator(db: db, settings: settings)
        let recordId = try seedFinishedRecord(db: db)
        let engine = try await coordinator.replay(recordId: recordId)

        #expect(engine.drawingSession.defaultStyle == custom.style(for: .horizontal))
        try await coordinator.saveProgress(engine: engine)
        #expect(try db.loadReplay() == nil)
    }

    @Test("续局方案 A：resumePending 与 resumePendingReplay 保留单槽 defaultStyle，同时补齐全局其余工具、文字默认与吸附")
    func resumeNormalAndReplayPreserveSessionDefaultAndSeedRemainingGlobalDefaults() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let custom = makeCustomGlobalDefaults()
        let settings = SettingsStore(settingsDAO: db)
        try await settings.update { $0.drawingGlobalDefaults = custom }

        var sessionSavedStyle = DrawingDefaultStyle()
        sessionSavedStyle.lineSubType = .straight
        sessionSavedStyle.lineStyle = .dash3
        sessionSavedStyle.thickness = 5
        sessionSavedStyle.colorToken = .yellow
        sessionSavedStyle.labelMode = .left

        // Normal 续局验证
        let c1 = makeCoordinator(db: db, settings: settings)
        let normalEngine = try await c1.startNewNormalSession()
        normalEngine.drawingSession.setDefaultStyle(sessionSavedStyle)
        try await c1.saveProgress(engine: normalEngine)
        await c1.endSession()

        let c2 = makeCoordinator(db: db, settings: settings)
        let resumedNormal = try #require(try await c2.resumePending())
        #expect(resumedNormal.drawingSession.defaultStyle == sessionSavedStyle)
        #expect(resumedNormal.drawingSession.snapEnabled == false)
        #expect(resumedNormal.drawingSession.textDefaultStyle == custom.textStyle)
        resumedNormal.drawingSession.activate(tool: .trend)
        #expect(resumedNormal.drawingSession.defaultStyle == custom.style(for: .trend))
        await c2.endSession()

        // Replay 续局验证
        let recordId = try seedFinishedRecord(db: db)
        let c3 = makeCoordinator(db: db, settings: settings)
        let replayEngine = try await c3.replay(recordId: recordId)
        replayEngine.drawingSession.setDefaultStyle(sessionSavedStyle)
        try await c3.saveProgress(engine: replayEngine)
        await c3.endSession()

        let c4 = makeCoordinator(db: db, settings: settings)
        let resumedReplay = try #require(try await c4.resumePendingReplay(recordId: recordId))
        #expect(resumedReplay.drawingSession.defaultStyle == sessionSavedStyle)
        #expect(resumedReplay.drawingSession.snapEnabled == false)
        #expect(resumedReplay.drawingSession.textDefaultStyle == custom.textStyle)
        resumedReplay.drawingSession.activate(tool: .golden)
        #expect(resumedReplay.drawingSession.defaultStyle == custom.style(for: .golden))
        await c4.endSession()
    }

    @Test("局内修改绝不回写全局默认不变量：下一新局仍使用主页 SettingsStore 配置")
    func inSessionMutationsNeverWriteBackToGlobalDefaults() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let custom = makeCustomGlobalDefaults()
        let settings = SettingsStore(settingsDAO: db)
        try await settings.update { $0.drawingGlobalDefaults = custom }

        let coordinator = makeCoordinator(db: db, settings: settings)
        let firstEngine = try await coordinator.startNewNormalSession()

        var overridden = DrawingDefaultStyle()
        overridden.colorToken = .red
        overridden.thickness = 5
        firstEngine.drawingSession.activate(tool: .trend)
        firstEngine.drawingSession.setDefaultStyle(overridden, for: .trend)
        firstEngine.drawingSession.setTextDefaultStyle(
            DrawingTextDefaultStyle(fontSize: 10, textColorToken: .red, textForm: .borderFilled)
        )
        firstEngine.drawingSession.setSnapEnabled(true)
        try await coordinator.saveProgress(engine: firstEngine)
        await coordinator.endSession()

        #expect(settings.settings.drawingGlobalDefaults == custom)
        #expect(try db.loadSettings().drawingGlobalDefaults == custom)

        let secondEngine = try await coordinator.startNewNormalSession()
        assertSessionMatchesCustom(secondEngine.drawingSession, custom)
        await coordinator.endSession()
    }
}
#endif
