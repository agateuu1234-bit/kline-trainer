import Testing
import Foundation
@testable import KlineTrainerContracts

@MainActor
@Suite("Coordinator 对 TrainingEngine 注入 chartIndicatorConfig 全流程覆盖")
struct CoordinatorIndicatorConfigSeedingTests {

    private static func makeCoord(customConfig: ChartIndicatorConfig) -> (TrainingSessionCoordinator, InMemoryRecordRepository) {
        let candles = TrainingSessionCoordinatorConstructionTests.validCandles(m3Count: 8)
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replay
            )
        )
        cache._seedForTesting([TrainingSessionCoordinatorConstructionTests.cachedFile(id: 1, filename: "set.sqlite")])
        var settingsVal = AppSettings.default
        settingsVal.chartIndicatorConfig = customConfig
        let dao = InMemorySettingsDAO()
        try? dao.saveSettings(settingsVal)
        let settingsStore = SettingsStore(settingsDAO: dao)
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: candles),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: replay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: dao,
            cache: cache,
            settings: settingsStore
        )
        return (coord, records)
    }

    @Test("startNewNormal / resumePending / replay / resumePendingReplay / review / resumePendingReview 全部注入配置")
    func allCoordinatorEntrypointsSeedIndicatorConfig() async throws {
        var custom = ChartIndicatorConfig.default
        custom.main.nakedMode = true
        custom.subChart1 = .kdj
        custom.subChart2 = .none

        // 1. startNewNormal
        let (coord1, records) = Self.makeCoord(customConfig: custom)
        let e1 = try await coord1.startNewNormalSession()
        #expect(e1.chartIndicatorConfig == custom)

        // 2. saveProgress + resumePending
        e1.holdOrObserve(panel: .upper)
        try await coord1.saveProgress(engine: e1)
        let resumed = try await coord1.resumePending()
        #expect(resumed?.chartIndicatorConfig == custom)

        // 插入一条已完成记录供 replay / review / resumePendingReplay / resumePendingReview 验证
        let rid = try records.insertRecord(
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
            drawings: []
        )

        // 3. replay
        await coord1.endSession()
        let replayEngine = try await coord1.replay(recordId: rid)
        #expect(replayEngine.chartIndicatorConfig == custom)

        // 4. resumePendingReplay
        replayEngine.holdOrObserve(panel: .upper)
        try await coord1.saveProgress(engine: replayEngine)
        await coord1.endSession()
        let resumedReplay = try await coord1.resumePendingReplay(recordId: rid)
        #expect(resumedReplay?.chartIndicatorConfig == custom)

        // 5. review + resumePendingReview
        let reviewEngine = try await coord1.review(recordId: rid)
        #expect(reviewEngine.chartIndicatorConfig == custom)
        let markerLine = DrawingObject(
            id: "line-1",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 0, price: 10.0)],
            isExtended: true,
            panelPosition: 0
        )
        reviewEngine.appendReviewDrawing(markerLine)
        try coord1.persistReviewWorkingIfChanged(engine: reviewEngine)
        await coord1.endSession()
        let resumedReview = try await coord1.resumePendingReview(recordId: rid)
        #expect(resumedReview?.chartIndicatorConfig == custom)
    }
}
