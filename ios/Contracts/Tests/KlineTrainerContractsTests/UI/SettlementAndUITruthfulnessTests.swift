import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

@Suite("Task 5b — 结算与 UI 因果折叠、混合链精度、非有限降级与只读/强平真相保护")
@MainActor
struct SettlementAndUITruthfulnessTests {

    // MARK: - Helpers

    private final class StubFinalizationPort: SessionFinalizationPort, @unchecked Sendable {
        var finalizeHandler: ((TrainingRecord, [TradeOperation], [DrawingObject], String) throws -> (id: Int64, totalCapital: Double))?
        var reconcileHandler: ((TrainingRecord, [TradeOperation], [DrawingObject], String) throws -> FinalizationReceiptStatus)?
        var finalizeCallCount = 0
        var reconcileCallCount = 0

        func finalizeSession(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> (id: Int64, totalCapital: Double) {
            finalizeCallCount += 1
            guard let finalizeHandler else {
                throw AppError.persistence(.dbCorrupted)
            }
            return try finalizeHandler(record, ops, drawings, sessionKey)
        }

        func reconcileFinalizationReceipt(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> FinalizationReceiptStatus {
            reconcileCallCount += 1
            guard let reconcileHandler else {
                throw AppError.persistence(.dbCorrupted)
            }
            return try reconcileHandler(record, ops, drawings, sessionKey)
        }
    }

    private static func makeM1Candles(count: Int = 12, closeAtLast: Double = 10.0) -> [Period: [KLineCandle]] {
        let baseTS: Int64 = 1_735_781_460
        func candle(_ period: Period, gi: Int?, egi: Int, dt: Int64, close: Double) -> KLineCandle {
            KLineCandle(
                period: period,
                datetime: dt,
                open: close,
                high: close + 0.1,
                low: max(0.01, close - 0.1),
                close: close,
                volume: 1_000,
                amount: 10_000,
                ma66: close,
                bollUpper: close + 0.5,
                bollMid: close,
                bollLower: max(0.01, close - 0.5),
                macdDiff: 0,
                macdDea: 0,
                macdBar: 0,
                globalIndex: gi,
                endGlobalIndex: egi
            )
        }
        let m1 = (0..<count).map { idx in
            let close = idx == count - 1 ? closeAtLast : 0.01
            return candle(.m1, gi: idx, egi: idx, dt: baseTS + Int64(idx) * 60, close: close)
        }
        let m1Dts = m1.map(\.datetime)
        var result: [Period: [KLineCandle]] = [.m1: m1]
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 3)! where period != .m1 {
            var bars: [KLineCandle] = []
            var i = 0
            while i < m1.count {
                let pe = TrainingSetPeriodSemantics.periodEnd(datetime: m1[i].datetime, period: period)
                var j = i
                while j + 1 < m1.count,
                      TrainingSetPeriodSemantics.periodEnd(datetime: m1[j + 1].datetime, period: period) == pe {
                    j += 1
                }
                let dt = m1[i].datetime
                let egi = TrainingSetPeriodSemantics.derivedEndGlobalIndex(
                    datetime: dt, period: period, atomicDatetimes: m1Dts
                )
                bars.append(candle(period, gi: nil, egi: egi, dt: dt, close: m1[egi].close))
                i = j + 1
            }
            result[period] = bars
        }
        return result
    }

    private static func makeV1Record(
        id: Int64,
        createdAt: Int64,
        totalCapital: Double,
        closingCash: Double,
        epochId: Int64 = 1,
        epochRevision: Int64 = 1
    ) -> TrainingRecord {
        let profit = LedgerNumericBounds.normalizedZero(closingCash - totalCapital)
        let rate = LedgerNumericBounds.normalizedZero(profit / totalCapital)
        return TrainingRecord(
            id: id,
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: createdAt,
            stockCode: "000001",
            stockName: "平安银行",
            startYear: 2025,
            startMonth: 1,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: rate,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 10,
            closingCash: closingCash,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeV2Record(
        id: Int64?,
        createdAt: Int64,
        totalCapital: Double,
        profit: Double,
        epochId: Int64 = 1,
        returnRate: Double? = nil,
        maxDrawdown: Double = -0.02
    ) -> TrainingRecord {
        TrainingRecord(
            id: id,
            trainingSetFilename: "000001_202501.sqlite",
            trainingSetSchemaVersion: 2,
            createdAt: createdAt,
            stockCode: "000001",
            stockName: "平安银行",
            startYear: 2025,
            startMonth: 1,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate ?? (totalCapital > 0 ? profit / totalCapital : 0),
            maxDrawdown: maxDrawdown,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 10
        ).withEpoch(id: epochId, revision: nil)
    }

    // MARK: - 1. 时钟回拨（因果 id ASC vs 展示 createdAt DESC）& resolvedClosingCash

    @Test("时钟回拨：Home/Archive 展示保持 createdAt DESC，而 Sparkline 与 Analytics 资金曲线按 id ASC 因果折叠并读取 resolvedClosingCash")
    func clockBackward_displayOrderUnchanged_causalCurveFoldsByIdASC() {
        // id=1 在时钟正常时刻 2_000 成交并盈利（100 -> 150）；
        // id=2 因系统时钟回拨发生在 createdAt=1_000（比 id=1 更早），从 150 盈亏至 200。
        let r1 = Self.makeV1Record(id: 1, createdAt: 2_000, totalCapital: 100, closingCash: 150)
        let r2 = Self.makeV1Record(id: 2, createdAt: 1_000, totalCapital: 150, closingCash: 200)
        let records = [r2, r1] // 输入乱序，含时钟回拨

        let home = HomeContent(
            statistics: (totalCount: 2, winCount: 2, currentCapital: 200),
            configuredCapital: 200,
            records: records,
            sessionContext: HomeSessionContext(
                hasPending: false,
                hasCachedSets: true,
                replaySlotRecordId: nil,
                reviewMarkers: [:]
            ),
            options: HomeContentOptions(initialCapital: 100, isBalanceAvailable: true)
        )
        // 列表按 (createdAt DESC, id DESC) → id=1 (createdAt=2000) 在前，id=2 (createdAt=1000) 在后
        #expect(home.rows.map(\.id) == [1, 2])

        // 因果曲线 Sparkline 按 id ASC 折叠：0(100) -> id1(150) -> id2(200)（非 createdAt ASC 的 100->200->150）
        let sparkPoints = HomeSparkline.buildValues(from: records)
        #expect(sparkPoints == [100, 150, 200])

        // Analytics 同样按 id ASC 因果折叠：endpoint 200，净收益 +100
        let analytics = AnalyticsContent.build(
            records: records,
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100, authoritativeBalance: 200)
        )
        #expect(analytics.equityPoints.last?.settledCapitalText == "¥ 200")
        #expect(analytics.overview.totalProfitText == "¥ 100")
        #expect(analytics.overview.totalProfitSign == .positive)

        // EpochArchive 列表同样保持 createdAt DESC
        let sessions = EpochArchiveContent.buildSessions(records: records)
        #expect(sessions.map(\.id) == [1, 2])
    }

    // MARK: - 2. 连续含 v1 混合链（100 -> 1e20 -> 99.95）与旧段不连续保留

    @Test("连续含 v1 混合链 100->1e20->99.95 净收益为终值减期初（-0.05），不因超大数相消变 0；不连续旧段保持分段语义")
    func continuousMixedV1Chain_preservesExactDeltaAndLegacyDiscontinuities() {
        let e1 = Self.makeV1Record(id: 1, createdAt: 1_000, totalCapital: 100.0, closingCash: 1e20, epochId: 1)
        let e2 = Self.makeV1Record(id: 2, createdAt: 2_000, totalCapital: 1e20, closingCash: 99.95, epochId: 1)

        // Analytics（未传 authoritativeBalance 时仍用 finalClosing - epochInitial = 99.95 - 100 = -0.05）
        let analytics = AnalyticsContent.build(
            records: [e1, e2],
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100.0, authoritativeBalance: nil)
        )
        #expect(analytics.equityPoints.map(\.settledCapitalText) == ["¥ 100,000,000,000,000,000,000", "¥ 100"])
        #expect(analytics.overview.totalProfitSign == .negative)
        #expect(analytics.overview.cumReturnRateText == "0.05%")
        #expect(analytics.overview.cumReturnSign == .negative)

        // EpochArchive 完结周期汇总同样按 finalClosing - epochInitial = -0.05 算出 -0.05%
        let closedEpoch = TrainingEpoch(
            id: 1,
            epochNumber: 1,
            initialCapital: 100.0,
            startedAt: 500,
            status: .archived,
            details: TrainingEpochDetails(endedAt: 3_000, revision: 1)
        )
        let summaries = EpochArchiveContent.buildSummaries(epochs: [closedEpoch], records: [e1, e2])
        #expect(summaries.count == 1)
        #expect(summaries[0].profitSign == .negative)
        #expect(summaries[0].returnRateText == "0.05%")

        // 含不连续段的纯 legacy v2 记录（50_000 +5_000 -> 重置跳变 20_000 +2_000）应保留两段真实 profit 和 7_000，不被虚假拉成末减初 -28_000
        let v2a = Self.makeV2Record(id: 10, createdAt: 1_000, totalCapital: 50_000, profit: 5_000, epochId: 2)
        let v2b = Self.makeV2Record(id: 11, createdAt: 2_000, totalCapital: 20_000, profit: 2_000, epochId: 2)
        let legacyAnalytics = AnalyticsContent.build(
            records: [v2a, v2b],
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 50_000, authoritativeBalance: nil)
        )
        #expect(legacyAnalytics.overview.totalProfitText == "¥ 7,000")
        #expect(legacyAnalytics.overview.totalProfitSign == .positive)
    }

    // MARK: - 3. Non-finite / 溢出百分比 / 不可用金额展示 "—" 与 Replay 保留 totalCapital

    @Test("不可用或非有限/溢出数值统一渲染 — ，普通结算读取 resolvedClosingCash 而 Replay 保留 totalCapital")
    func nonFiniteAndOverflow_displayDash_andSettlementUsesResolvedClosingCash() {
        // v1 normal record：totalCapital=1e20, closingCash=99.95, profit=99.95-1e20 -> resolvedClosingCash=99.95
        let normalV1 = Self.makeV1Record(id: 1, createdAt: 1_000, totalCapital: 1e20, closingCash: 99.95)
        let settlement = SettlementContent(record: normalV1)
        #expect(settlement.totalCapital == "¥ 99.95")

        // Replay record keeps totalCapital (no v1 closingCash enforcement)
        let replayRecNoId = Self.makeV2Record(id: nil, createdAt: 2_000, totalCapital: 10_000, profit: 500)
        let replaySettlement = SettlementContent(record: replayRecNoId)
        #expect(replaySettlement.totalCapital == "¥ 10,000.00")

        // 百分比乘法溢出 (Double.greatestFiniteMagnitude / 10 * 100 = inf) → 渲染 "—"
        let overflowRateRec = Self.makeV2Record(
            id: 3,
            createdAt: 3_000,
            totalCapital: 100,
            profit: 10,
            returnRate: Double.greatestFiniteMagnitude / 10.0,
            maxDrawdown: -(Double.greatestFiniteMagnitude / 10.0)
        )
        let overflowSettlement = SettlementContent(record: overflowRateRec)
        #expect(overflowSettlement.returnRate == "—")
        #expect(overflowSettlement.maxDrawdown == "—")

        // AnalyticsFormatting 非有限 / 溢出渲染 "—"
        #expect(AnalyticsFormatting.formatUnsignedPercent(.nan) == "—")
        #expect(AnalyticsFormatting.formatUnsignedPercent(Double.greatestFiniteMagnitude / 10.0) == "—")
        #expect(AnalyticsFormatting.formatUnsignedRoundedCurrency(.infinity) == "—")

        // TrainingTopBarContent 非有限 / 溢出渲染 "—"
        let topBar = TrainingTopBarContent(
            totalCapital: .infinity,
            initialCapital: 100_000,
            averageCost: .nan,
            shares: 0,
            returnRate: Double.greatestFiniteMagnitude / 10.0,
            positionTier: 0,
            stockName: "测试",
            stockCode: "000001"
        )
        #expect(topBar.totalCapital == "—")
        #expect(topBar.holdingCostPerShare == "—")
        #expect(topBar.returnRate == "—")
        #expect(topBar.sessionPnLPercent == "—")
        #expect(topBar.sessionPnLAmount == "—")

        // HistoryActionContent 非有限渲染 "—"
        let badHistoryRec = Self.makeV2Record(
            id: 4,
            createdAt: 4_000,
            totalCapital: .nan,
            profit: .nan,
            returnRate: Double.greatestFiniteMagnitude / 10.0,
            maxDrawdown: -.infinity
        )
        let histContent = HistoryActionContent(record: badHistoryRec)
        #expect(histContent.profitText == "—")
        #expect(histContent.maxDrawdownText == "—")

        // EpochArchiveContent 非有限行渲染 "—"
        let badArchiveRows = EpochArchiveContent.buildSessions(records: [badHistoryRec])
        #expect(badArchiveRows.count == 1)
        #expect(badArchiveRows[0].settledCapitalText == "—")
        #expect(badArchiveRows[0].profitAndRateText == "—")
    }

    // MARK: - 4. Blocked Uncertain / Mismatched Receipt UI & 只读核对 / 安全放弃

    @Test("不确定回执与失配回执只读阻塞交易/画线/推进/自动保存；仅只读核对或显式放弃可离开且不造假成功")
    func blockedReconciliationUI_protectsMutations_andRecoversOnlyAfterProof() async throws {
        let candles = Self.makeM1Candles(count: 8, closeAtLast: 10.0)
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let stubPort = StubFinalizationPort()
        let cache = InMemoryCacheManager(pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pending))
        let file = TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        cache._seedForTesting([file])
        let settingsDAO = AppRouterTests.CapitalDAO(capital: 100_000)
        let settings = SettingsStore(settingsDAO: settingsDAO)
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: candles, schemaVersion: 3),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: stubPort,
            settingsDAO: settingsDAO,
            cache: cache,
            settings: settings
        )

        let engine = try await coord.startNewNormalSession()
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coord)
        while !lifecycle.isAtEnd {
            engine.holdOrObserve(panel: .upper)
        }

        // 1) finalize 遇到读取失败（且对账亦读失败） → 进入 .readFailure 阻塞
        stubPort.finalizeHandler = { _, _, _, _ in throw AppError.persistence(.dbCorrupted) }
        stubPort.reconcileHandler = { _, _, _, _ in throw AppError.persistence(.dbCorrupted) }
        await #expect(throws: AppError.self) {
            _ = try await lifecycle.finalizeForSettlement()
        }
        #expect(lifecycle.isFinalizeBlockedPendingReconciliation == true)
        #expect(lifecycle.canMutateActiveSession == false)
        if case .readFailure = coord.finalizeReconciliationOutcome {} else {
            Issue.record("期望处于 .readFailure 阻断态")
        }

        // 自动保存被阻塞，不覆盖 pending
        let saveCountBefore = pending.saveCount
        try? await coord.saveProgress(engine: engine)
        #expect(pending.saveCount == saveCountBefore)

        // 2) 只读核对查得 .absent → 核实后解锁编辑（回到 .idle）
        stubPort.reconcileHandler = { _, _, _, _ in .absent }
        let absentRecheck = try await lifecycle.recheckPendingFinalizeReceipt()
        #expect(absentRecheck == nil)
        #expect(coord.finalizeReconciliationOutcome == .idle)
        #expect(lifecycle.isFinalizeBlockedPendingReconciliation == false)
        #expect(lifecycle.canMutateActiveSession == true)

        // 3) 再次触发 .mismatched → 持续阻塞直到显式放弃且不篡改周期资金
        stubPort.reconcileHandler = { _, _, _, _ in .mismatched }
        await #expect(throws: AppError.self) {
            _ = try await lifecycle.finalizeForSettlement()
        }
        #expect(lifecycle.isFinalizeBlockedPendingReconciliation == true)
        #expect(lifecycle.canMutateActiveSession == false)
        #expect(coord.finalizeReconciliationOutcome == FinalizeReconciliationOutcome.mismatched)

        // 显式放弃本局：安全离开、清理 pending、不动周期资金
        try await lifecycle.discard()
        #expect(ledger.authoritativeBalance == 100_000)
        #expect(try pending.loadPending() == nil)
        #expect(coord.activeEngine == nil)
    }

    // MARK: - 5. 无法强平（100@0.01 余 2）→ 保活持仓现金 + 只读复盘查看 + 显式放弃 + 导航保源

    @Test("无法完成强平结算（100@0.01 余 2）：抑制虚假结算、保留实盘持仓现金、支持只读查看（不写假记录）与无损放弃/返回")
    func unableToForceClose_preservesLivePosition_opensReadOnlyViewWithoutFakeHistory_andDiscardsCleanly() async throws {
        // 构造恰好 100 股 @ 0.01，现金 2.0，最低佣金开启，使强平卖出费 5.0 > 2.0
        let candles = Self.makeM1Candles(count: 6, closeAtLast: 0.01)
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let ledger = InMemoryAppLedger(initialCapital: 8.0)
        let active = ledger.activeEpoch()
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let port = InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending)
        let cache = InMemoryCacheManager(pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pending))
        cache._seedForTesting([TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )])
        let pos = PositionManager(shares: 100, averageCost: 0.06, totalInvested: 6.0)
        let buyOp = TradeOperation(
            globalTick: 0, period: .m60, direction: .buy,
            price: 0.01, shares: 100, positionTier: .tier1,
            commission: 5.0, stampDuty: 0, totalCost: 6.0, createdAt: 1_735_781_460
        )
        try pending.savePending(PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: 2.0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [buyOp],
            drawings: [],
            startedAt: 1_735_781_460,
            accumulatedCapital: 8.0,
            drawdown: DrawdownAccumulator(peakCapital: 8.0, maxDrawdown: 5.0),
            sessionKey: "unable-fc-1",
            writerVersion: 1
        ).withEpoch(id: active.id, revision: active.revision))

        let settingsDAO = AppRouterTests.CapitalDAO(capital: 8.0)
        let settings = SettingsStore(settingsDAO: settingsDAO)
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: candles, schemaVersion: 3),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port,
            settingsDAO: settingsDAO,
            cache: cache,
            settings: settings
        )

        let engine = try #require(try await coord.resumePending())
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coord)

        // 推进至终盘：触发无法强平，但保留实时持仓与现金且禁止 autoFinalize 报假结算错
        while !lifecycle.isAtEnd {
            engine.holdOrObserve(panel: .upper)
        }
        #expect(lifecycle.isUnableToForceClose == true)
        #expect(lifecycle.shouldAutoFinalize(didFinalize: false) == false)
        #expect(engine.position.shares == 100)
        #expect(engine.cashBalance == 2.0)

        // 打开当前实盘的只读查看：禁止变异、不生成假历史、不推进周期账本
        lifecycle.enterReadOnlyUnableToForceCloseView()
        #expect(lifecycle.isReadOnlyUnableToForceCloseView == true)
        #expect(lifecycle.canMutateActiveSession == false)
        #expect(try records.listRecords(limit: nil).isEmpty)
        #expect(ledger.authoritativeBalance == 8.0)

        // 导航返回保留待恢复原档（不生成假记录、不改周期资金）
        try await lifecycle.back()
        #expect(try pending.loadPending()?.sessionKey == "unable-fc-1")
        #expect(try records.listRecords(limit: nil).isEmpty)
        #expect(ledger.authoritativeBalance == 8.0)

        // 重新恢复（不手调 forceCloseManually）：直接派生无法强平诊断、无变异、可再次保存或显式放弃
        let engine2 = try #require(try await coord.resumePending())
        let lifecycle2 = TrainingSessionLifecycle(engine: engine2, coordinator: coord)
        #expect(lifecycle2.isReadOnlyUnableToForceCloseView == false)
        #expect(lifecycle2.isUnableToForceClose == true)
        #expect(lifecycle2.shouldAutoFinalize(didFinalize: false) == false)
        #expect(lifecycle2.resolveAutoEnd(didFinalize: false) == .unableToForceClose)
        #expect(engine2.position.shares == 100)
        #expect(engine2.cashBalance == 2.0)
        #expect(engine2.tradeOperations.count == 1)
        try await lifecycle2.discard()
        #expect(try pending.loadPending() == nil)
        #expect(ledger.authoritativeBalance == 8.0)
        #expect(try records.listRecords(limit: nil).isEmpty)
    }

    @Test("resumed v1 Normal terminal open position closes once and deduplicates")
    func resumedV1NormalTerminalOpen_closesOnceAndDeduplicates() async throws {
        let candles = Self.makeM1Candles(count: 6, closeAtLast: 10.0)
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let file = TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        let ledgerOpen = InMemoryAppLedger(initialCapital: 1_010.0)
        let recordsOpen = InMemoryRecordRepository(ledger: ledgerOpen)
        let pendingOpen = InMemoryPendingTrainingRepository()
        let openFinalization = InMemorySessionFinalizationPort(ledger: ledgerOpen, records: recordsOpen, pending: pendingOpen)
        let cacheOpen = InMemoryCacheManager(pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingOpen))
        cacheOpen._seedForTesting([file])
        let settingsOpenDAO = AppRouterTests.CapitalDAO(capital: 1_010.0)
        let settingsOpen = SettingsStore(settingsDAO: settingsOpenDAO)
        ledgerOpen.attach(pending: pendingOpen, settingsDAO: settingsOpenDAO)
        let openEpoch = ledgerOpen.activeEpoch()
        let openBuyComm = 5.0
        let openBuyTotal = 100.0 * 0.01 + openBuyComm
        let openPos = PositionManager(shares: 100, averageCost: openBuyTotal / 100.0, totalInvested: openBuyTotal)
        let openBuy = TradeOperation(
            globalTick: 0, period: .m1, direction: .buy,
            price: 0.01, shares: 100, positionTier: .tier1,
            commission: openBuyComm, stampDuty: 0, totalCost: openBuyTotal, createdAt: 1_735_781_460
        )
        try pendingOpen.savePending(PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(openPos),
            cashBalance: 1_010.0 - openBuyTotal,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [openBuy],
            drawings: [],
            startedAt: 1_735_781_460,
            accumulatedCapital: 1_010.0,
            drawdown: DrawdownAccumulator(peakCapital: 2_004.0, maxDrawdown: 5.0),
            sessionKey: "valid-open-term",
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: openEpoch.id, revision: openEpoch.revision))
        let coordOpen = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: candles, schemaVersion: 3),
            recordRepo: recordsOpen,
            pendingRepo: pendingOpen,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: openFinalization,
            settingsDAO: settingsOpenDAO,
            cache: cacheOpen,
            settings: settingsOpen
        )
        let validEngine = try #require(try await coordOpen.resumePending())
        let validLifecycle = TrainingSessionLifecycle(engine: validEngine, coordinator: coordOpen)
        #expect(validLifecycle.isUnableToForceClose == false)
        #expect(validLifecycle.resolveAutoEnd(didFinalize: false) == .finalize)
        #expect(validEngine.position.shares == 0)
        #expect(validEngine.tradeOperations.count == 2)
        #expect(validLifecycle.resolveAutoEnd(didFinalize: true) == .none)
        #expect(validEngine.tradeOperations.count == 2)
        let settledId = try #require(try await validLifecycle.finalizeForSettlement())
        #expect(settledId > 0)
        #expect(try recordsOpen.listRecords(limit: nil).count == 1)
    }

    @Test("resumed v1 Replay unableToForceClose + ReadOnly + Review suppression")
    func resumedV1ReplayUnableToForceClose_andReviewSuppressions() async throws {
        let candles = Self.makeM1Candles(count: 6, closeAtLast: 10.0)
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let file = TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        let ledger = InMemoryAppLedger(initialCapital: 8.0)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let replayRepo = InMemoryPendingReplayRepository()
        let replayFinalization = InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending)
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replayRepo
            )
        )
        cache._seedForTesting([file])
        let settingsDAO = AppRouterTests.CapitalDAO(capital: 8.0)
        let settings = SettingsStore(settingsDAO: settingsDAO)
        ledger.attach(pending: pending, replay: replayRepo, settingsDAO: settingsDAO)

        let unablePos = PositionManager(shares: 100, averageCost: 0.06, totalInvested: 6.0)
        let lowCandles = Self.makeM1Candles(count: 6, closeAtLast: 0.01)
        let unableBuy = TradeOperation(
            globalTick: 0, period: .m1, direction: .buy,
            price: 0.01, shares: 100, positionTier: .tier1,
            commission: 5.0, stampDuty: 0, totalCost: 6.0, createdAt: 1_735_781_460
        )
        let lowEpoch = ledger.activeEpoch()
        let lowRecord = TrainingRecord(
            id: nil, trainingSetFilename: "000001_202501_m1.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_735_781_460, stockCode: "000001", stockName: "平安银行",
            startYear: 2025, startMonth: 1, totalCapital: 8.0, profit: 0.0, returnRate: 0.0,
            maxDrawdown: 0.0, buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 5, closingCash: 8.0, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: lowEpoch.id, revision: lowEpoch.revision)
        let (insertedLowId, _) = try replayFinalization.finalizeSession(
            record: lowRecord, ops: [], drawings: [], sessionKey: "seed-low-source"
        )
        try replayRepo.saveReplay(
            PendingReplay(
                recordId: insertedLowId,
                trainingSetFilename: "000001_202501_m1.sqlite",
                trainingSetSchemaVersion: 3,
                globalTickIndex: 5,
                upperPeriod: .m60,
                lowerPeriod: .daily,
                positionData: try JSONEncoder().encode(unablePos),
                cashBalance: 2.0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
                tradeOperations: [unableBuy],
                drawings: [],
                startedAt: 1_735_781_500,
                accumulatedCapital: 8.0,
                drawdown: DrawdownAccumulator(peakCapital: 8.0, maxDrawdown: 5.0),
                writerVersion: LedgerWriterVersion.v1ExactCash,
                replaySessionKey: "replay-unable-fc"
            )
        )
        let coordReplay = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: lowCandles, schemaVersion: 3),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: replayRepo,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: replayFinalization,
            settingsDAO: settingsDAO,
            cache: cache,
            settings: settings
        )
        let replayEngine = try #require(try await coordReplay.resumePendingReplay(recordId: insertedLowId))
        let replayLifecycle = TrainingSessionLifecycle(engine: replayEngine, coordinator: coordReplay)
        #expect(replayLifecycle.isUnableToForceClose == true)
        #expect(replayLifecycle.resolveAutoEnd(didFinalize: false) == .unableToForceClose)
        #expect(replayEngine.position.shares == 100)
        #expect(replayEngine.cashBalance == 2.0)

        replayLifecycle.enterReadOnlyUnableToForceCloseView()
        #expect(replayLifecycle.resolveAutoEnd(didFinalize: false) == .none)
        await coordReplay.endSession()
        #expect(coordReplay.isReadOnlyUnableToForceCloseView == false)

        let reviewEngine = try await coordReplay.review(recordId: insertedLowId)
        reviewEngine.jumpToEnd()
        let reviewLifecycle = TrainingSessionLifecycle(engine: reviewEngine, coordinator: coordReplay)
        #expect(reviewLifecycle.resolveAutoEnd(didFinalize: false) == .none)
        _ = candles
    }

    @Test("resumed v1 zero-op terminal finalizes without synthetic trades")
    func resumedV1ZeroOpTerminal_finalizesWithoutTrades() async throws {
        let candles = Self.makeM1Candles(count: 6, closeAtLast: 10.0)
        let meta = TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000)
        let file = TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        let ledgerZero = InMemoryAppLedger(initialCapital: 1_010.0)
        let recordsZero = InMemoryRecordRepository(ledger: ledgerZero)
        let pendingZero = InMemoryPendingTrainingRepository()
        let zeroFinalization = InMemorySessionFinalizationPort(ledger: ledgerZero, records: recordsZero, pending: pendingZero)
        let cacheZero = InMemoryCacheManager(pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingZero))
        cacheZero._seedForTesting([file])
        let settingsZeroDAO = AppRouterTests.CapitalDAO(capital: 1_010.0)
        let settingsZero = SettingsStore(settingsDAO: settingsZeroDAO)
        ledgerZero.attach(pending: pendingZero, settingsDAO: settingsZeroDAO)
        let zeroEpoch = ledgerZero.activeEpoch()
        try pendingZero.savePending(PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: zeroEpoch.initialCapital,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_735_781_460,
            accumulatedCapital: zeroEpoch.initialCapital,
            drawdown: DrawdownAccumulator(peakCapital: zeroEpoch.initialCapital, maxDrawdown: 0),
            sessionKey: "zero-op-term",
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: zeroEpoch.id, revision: zeroEpoch.revision))
        let coordZero = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: candles, schemaVersion: 3),
            recordRepo: recordsZero,
            pendingRepo: pendingZero,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: zeroFinalization,
            settingsDAO: settingsZeroDAO,
            cache: cacheZero,
            settings: settingsZero
        )
        let zeroEngine = try #require(try await coordZero.resumePending())
        let zeroLifecycle = TrainingSessionLifecycle(engine: zeroEngine, coordinator: coordZero)
        #expect(zeroLifecycle.isUnableToForceClose == false)
        #expect(zeroLifecycle.resolveAutoEnd(didFinalize: false) == .finalize)
        #expect(zeroEngine.tradeOperations.isEmpty)
        #expect(zeroLifecycle.resolveAutoEnd(didFinalize: true) == .none)
        let zeroRecId = try #require(try await zeroLifecycle.finalizeForSettlement())
        #expect(zeroRecId > 0)
        #expect(try recordsZero.listRecords(limit: nil).count == 1)
    }

    #if canImport(UIKit)
    @Test("UIKit 集成：TrainingView 恢复 maxTick 无法强平态无需预调 forceCloseManually，onAppear 自动路由恢复卡且零误报")
    func uikitTrainingView_hostsBlockedReconciliationAndUnableToForceClose() async throws {
        let candles = Self.makeM1Candles(count: 6, closeAtLast: 0.01)
        let ledger = InMemoryAppLedger(initialCapital: 8.0)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let port = StubFinalizationPort()
        let cache = InMemoryCacheManager(pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pending))
        cache._seedForTesting([TrainingSetFile(
            id: 1, filename: "000001_202501_m1.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/000001_202501_m1.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )])
        let pos = PositionManager(shares: 100, averageCost: 0.06, totalInvested: 6.0)
        let buyOp = TradeOperation(
            globalTick: 0, period: .m60, direction: .buy,
            price: 0.01, shares: 100, positionTier: .tier1,
            commission: 5.0, stampDuty: 0, totalCost: 6.0, createdAt: 1_735_781_460
        )
        let active = ledger.activeEpoch()
        try pending.savePending(PendingTraining(
            trainingSetFilename: "000001_202501_m1.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: 2.0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            tradeOperations: [buyOp],
            drawings: [],
            startedAt: 1_735_781_460,
            accumulatedCapital: 8.0,
            drawdown: DrawdownAccumulator(peakCapital: 8.0, maxDrawdown: 5.0),
            sessionKey: "ui-fc-1",
            writerVersion: 1
        ).withEpoch(id: active.id, revision: active.revision))
        let settingsDAO = AppRouterTests.CapitalDAO(capital: 8.0)
        let settings = SettingsStore(settingsDAO: settingsDAO)
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(
                meta: TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1_735_781_460, endDatetime: 1_735_785_000),
                candles: candles,
                schemaVersion: 3
            ),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port,
            settingsDAO: settingsDAO,
            cache: cache,
            settings: settings
        )
        let engine = try #require(try await coord.resumePending())
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coord)
        #expect(lifecycle.isUnableToForceClose == true)

        let view = TrainingView(
            lifecycle: lifecycle,
            onExit: {},
            onSessionEnded: { _ in },
            onReplaySettlement: { _ in }
        )
        let appearOutcome = view.applyAppearAutoEndForTesting()
        #expect(appearOutcome == .unableToForceClose)
        #expect(engine.position.shares == 100)
        #expect(engine.cashBalance == 2.0)
        // Duplicate appear call is guarded and returns .none
        #expect(view.applyAppearAutoEndForTesting() == .none)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        #expect(host.view.bounds.height == 844)

        lifecycle.enterReadOnlyUnableToForceCloseView()
        let hostReadOnly = UIHostingController(rootView: view)
        hostReadOnly.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        hostReadOnly.view.layoutIfNeeded()
        #expect(hostReadOnly.view.bounds.height == 667)
    }
    #endif
}
