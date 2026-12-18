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
        let db = try DefaultAppDB(dbPath: url)
        try db.resetAllTrainingProgress(toCapital: 100_000)
        return (url, db)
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
        let cache = InMemoryCacheManager(pendingOwnerVerifier: appDB)
        cache._seedForTesting([TrainingSetFile(id: 1, filename: "set.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
            schemaVersion: 2, lastAccessedAt: 1, downloadedAt: 1)])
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
        defaults.snapTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        defaults.loupeMagnification = 2.9
        defaults.continuousDrawingEnabled = false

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
        #expect(session.snapTargets == custom.snapTargets)
        #expect(session.loupeMagnification == custom.loupeMagnification)
        #expect(session.continuousDrawingEnabled == custom.continuousDrawingEnabled)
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
        #expect(session.continuousDrawingEnabled == true)

        session.seedGlobalDefaults(custom)
        assertSessionMatchesCustom(session, custom)

        session.setSnapEnabled(true)
        #expect(session.snapEnabled == true)
        session.setContinuousDrawingEnabled(true)
        #expect(session.continuousDrawingEnabled == true)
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

    @Test("断点续局统一应用最新全局默认：resumePending 与 resumePendingReplay 覆盖旧局单槽 defaultStyle，同时保留已画线")
    func resumeNormalAndReplayApplyUpdatedGlobalDefaultsAcrossAllElevenToolsAndSnap() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let settings = SettingsStore(settingsDAO: db)

        var staleSessionStyle = DrawingDefaultStyle()
        staleSessionStyle.lineSubType = .straight
        staleSessionStyle.lineStyle = .dash3
        staleSessionStyle.thickness = 5
        staleSessionStyle.colorToken = .yellow
        staleSessionStyle.labelMode = .left

        let existingLine = DrawingObject(
            id: "existing-h-line",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 0, price: 10.2)],
            isExtended: false,
            panelPosition: 0,
            lineSubType: staleSessionStyle.lineSubType,
            lineStyle: staleSessionStyle.lineStyle,
            thickness: staleSessionStyle.thickness,
            colorToken: staleSessionStyle.colorToken,
            labelMode: staleSessionStyle.labelMode
        )

        let updatedCustom = makeCustomGlobalDefaults()

        // Normal 续局：退出时保存了旧单槽样式与已画线 -> 随后修改全局设置 -> 恢复训练后 11 工具与吸附均按最新全局生效，已画线样式不动
        let c1 = makeCoordinator(db: db, settings: settings)
        let normalEngine = try await c1.startNewNormalSession()
        #expect(normalEngine.appendDrawing(existingLine))
        normalEngine.drawingSession.setDefaultStyle(staleSessionStyle)
        try await c1.saveProgress(engine: normalEngine)
        await c1.endSession()
        #expect(try db.loadPending()?.drawingDefaultStyle == staleSessionStyle)

        try await settings.update { $0.drawingGlobalDefaults = updatedCustom }

        let c2 = makeCoordinator(db: db, settings: settings)
        let resumedNormal = try #require(try await c2.resumePending())
        assertSessionMatchesCustom(resumedNormal.drawingSession, updatedCustom)
        #expect(resumedNormal.drawings.first(where: { $0.id == existingLine.id }) == existingLine)
        await c2.endSession()

        // Replay 续局：同理覆盖旧单槽样式、保留已画线，且仍不触发 clean-skip 误漏/误写
        let recordId = try seedFinishedRecord(db: db)
        let c3 = makeCoordinator(db: db, settings: settings)
        let replayEngine = try await c3.replay(recordId: recordId)
        #expect(replayEngine.appendDrawing(existingLine))
        replayEngine.drawingSession.setDefaultStyle(staleSessionStyle)
        try await c3.saveProgress(engine: replayEngine)
        await c3.endSession()
        #expect(try db.loadReplay()?.drawingDefaultStyle == staleSessionStyle)

        let c4 = makeCoordinator(db: db, settings: settings)
        let resumedReplay = try #require(try await c4.resumePendingReplay(recordId: recordId))
        assertSessionMatchesCustom(resumedReplay.drawingSession, updatedCustom)
        #expect(resumedReplay.drawings.first(where: { $0.id == existingLine.id }) == existingLine)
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
        #expect(DrawingEditRouter.setSnapEnabled(true, engine: firstEngine))
        #expect(DrawingEditRouter.setSnapTargets(.none, engine: firstEngine))
        #expect(DrawingEditRouter.setLoupeMagnification(3.4, engine: firstEngine))
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(true, engine: firstEngine))
        #expect(firstEngine.drawingSession.snapEnabled == true)
        #expect(firstEngine.drawingSession.snapTargets == .none)
        #expect(firstEngine.drawingSession.loupeMagnification == 3.4)
        #expect(firstEngine.drawingSession.continuousDrawingEnabled == true)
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
