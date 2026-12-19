import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("TrainingEngine Versioned Ledger (.v3Versioned) & Pre-Mutation Safety")
struct TrainingEngineVersionedLedgerTests {

    private static let standardFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)

    private static func makeMultiPeriodCandles(closes: [Double]) -> [Period: [KLineCandle]] {
        let m1 = closes.enumerated().map { idx, close in
            KLineCandle(
                period: .m1,
                datetime: 1_700_000_000 + Int64(idx) * 60,
                open: close,
                high: close,
                low: close,
                close: close,
                volume: 100,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
        let last = closes.count - 1
        let m60 = [
            KLineCandle(
                period: .m60,
                datetime: m1[last].datetime,
                open: closes[0],
                high: closes[last],
                low: closes[0],
                close: closes[last],
                volume: 100,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: nil,
                endGlobalIndex: last
            )
        ]
        return [.m1: m1, .m60: m60]
    }

    private static func makeEngine(
        closes: [Double],
        cash: Double,
        capital: Double,
        position: PositionManager = .init(),
        fees: FeeSnapshot = standardFees,
        ledgerMode: LedgerSemanticMode = .v3Versioned,
        upper: Period = .m1,
        lower: Period = .m1
    ) throws -> TrainingEngine {
        try TrainingEngine.make(
            .normal(fees: fees, maxTick: closes.count - 1),
            allCandles: makeMultiPeriodCandles(closes: closes),
            initialCapital: capital,
            initialCashBalance: cash,
            initialPosition: position,
            initialUpperPeriod: upper,
            initialLowerPeriod: lower,
            ledgerMode: ledgerMode
        )
    }

    @Test("v3 pre-mutation rollback & overflow guards never trap or mutate on buy failure")
    func engine_preMutationRollbackAndOverflowGuards() throws {
        #expect(TradeCalculator.tierForFraction(.greatestFiniteMagnitude) == .tier5)
        #expect(TradeCalculator.tierForFraction(.infinity) == .tier1)
        #expect(TradeCalculator.tierForFraction(.nan) == .tier1)
        #expect(TradeCalculator.tierForFraction(-Double.greatestFiniteMagnitude) == .tier1)

        let overflowBuyEngine = try Self.makeEngine(
            closes: [.greatestFiniteMagnitude, 10.0], cash: 100_000.0, capital: 100_000.0, fees: Self.zeroFees
        )
        guard case .failure(.trade) = overflowBuyEngine.buy(panel: .upper, shares: 1500) else {
            Issue.record("expected buy failure on 1500 @ greatestFiniteMagnitude")
            return
        }
        #expect(overflowBuyEngine.position.shares == 0)
        #expect(overflowBuyEngine.cashBalance == 100_000.0)
        #expect(overflowBuyEngine.tick.globalTickIndex == 0)
        #expect(overflowBuyEngine.tradeOperations.isEmpty)
        #expect(overflowBuyEngine.markers.isEmpty)

        let invOverflowEngine = try Self.makeEngine(
            closes: [1e306, 1e306, 10.0], cash: 1.5e308, capital: 1.5e308, fees: Self.zeroFees
        )
        guard case .success = invOverflowEngine.buy(panel: .upper, shares: 100) else {
            Issue.record("first 100 @ 1e306 buy should succeed")
            return
        }
        let sharesAfterFirst = invOverflowEngine.position.shares
        let cashAfterFirst = invOverflowEngine.cashBalance
        let tickAfterFirst = invOverflowEngine.tick.globalTickIndex
        let opsAfterFirst = invOverflowEngine.tradeOperations.count
        guard case .failure(.trade) = invOverflowEngine.buy(panel: .upper, shares: 100) else {
            Issue.record("expected second 100 @ 1e306 buy to fail on totalInvested overflow")
            return
        }
        #expect(invOverflowEngine.position.shares == sharesAfterFirst)
        #expect(invOverflowEngine.cashBalance == cashAfterFirst)
        #expect(invOverflowEngine.tick.globalTickIndex == tickAfterFirst)
        #expect(invOverflowEngine.tradeOperations.count == opsAfterFirst)
    }

    @Test("v3 forceClose refuses negative cash atomically, handles C2/C5/C6 cleanly")
    func engine_v3ForceCloseAndBoundaryGuards() throws {
        let c2FailManual = try Self.makeEngine(
            closes: [0.01, 0.01], cash: 2.0, capital: 1_000.0,
            position: PositionManager(shares: 100, averageCost: 10.0, totalInvested: 1_000.0)
        )
        #expect(c2FailManual.forceCloseManually() == false)
        #expect(c2FailManual.lastForceCloseFailure == .negativeCashOnForceClose)
        #expect(c2FailManual.position.shares == 100)
        #expect(c2FailManual.cashBalance == 2.0)
        #expect(c2FailManual.tradeOperations.isEmpty)

        let c2FailAuto = try Self.makeEngine(
            closes: [0.01, 0.01], cash: 2.0, capital: 1_000.0,
            position: PositionManager(shares: 100, averageCost: 10.0, totalInvested: 1_000.0)
        )
        c2FailAuto.holdOrObserve(panel: .upper)
        #expect(c2FailAuto.tick.globalTickIndex == 1)
        #expect(c2FailAuto.lastForceCloseFailure == .negativeCashOnForceClose)
        #expect(c2FailAuto.position.shares == 100)

        let c2Pass = try Self.makeEngine(
            closes: [0.01, 0.01], cash: 10.0, capital: 1_000.0,
            position: PositionManager(shares: 100, averageCost: 10.0, totalInvested: 1_000.0)
        )
        #expect(c2Pass.forceCloseManually() == true)
        #expect(c2Pass.lastForceCloseFailure == nil)
        #expect(c2Pass.position.shares == 0)
        #expect(c2Pass.cashBalance == 10.0 + ((1.0 - 5.0) - (1.0 * 0.0005)))

        let midOverflow = try Self.makeEngine(closes: [10.0, 1e308, 10.0], cash: 100_000.0, capital: 100_000.0)
        guard case .success = midOverflow.buy(panel: .upper, shares: 1_000) else {
            Issue.record("expected initial buy to succeed")
            return
        }
        #expect(midOverflow.tick.globalTickIndex == 1)
        #expect(midOverflow.currentEquityValuation == .unavailable)
        #expect(midOverflow.drawdown.peakCapital.isFinite)
        midOverflow.holdOrObserve(panel: .upper)
        #expect(midOverflow.forceCloseManually() == true)

        let c5Engine = try Self.makeEngine(closes: [10.0, 10.0, 1e306], cash: 10_000.0, capital: 10_000.0)
        guard case .success = c5Engine.buy(panel: .upper, shares: 100),
              case .success = c5Engine.sell(panel: .upper, shares: 100) else {
            Issue.record("expected C5 buy & sell to succeed")
            return
        }
        #expect(c5Engine.position.shares == 0)
        #expect(c5Engine.currentEquityValuation == .finite(c5Engine.cashBalance))
        #expect(c5Engine.forceCloseManually() == true)
    }

    @Test("v3 multi-step drawdown equals single-step bit-for-bit")
    func multiStepDrawdownEquivalence() throws {
        let closes = [10.0, 20.0, 5.0, 12.0, 10.0]

        let singleStep = try Self.makeEngine(closes: closes, cash: 100_000.0, capital: 100_000.0, upper: .m1, lower: .m1)
        guard case .success = singleStep.buy(panel: .upper, shares: 1_000) else {
            Issue.record("single-step buy failed")
            return
        }
        singleStep.holdOrObserve(panel: .upper)
        singleStep.holdOrObserve(panel: .upper)
        singleStep.holdOrObserve(panel: .upper)
        #expect(singleStep.tick.globalTickIndex == 4)
        #expect(singleStep.position.shares == 0)

        let multiStep = try Self.makeEngine(closes: closes, cash: 100_000.0, capital: 100_000.0, upper: .m60, lower: .m1)
        guard case .success = multiStep.buy(panel: .upper, shares: 1_000) else {
            Issue.record("multi-step buy failed")
            return
        }
        #expect(multiStep.tick.globalTickIndex == 4)
        #expect(multiStep.position.shares == 0)
        #expect(multiStep.cashBalance == singleStep.cashBalance)
        #expect(multiStep.drawdown == singleStep.drawdown)
        #expect(multiStep.drawdown.peakCapital == 109_995.0)
        #expect(multiStep.drawdown.maxDrawdown == 15_000.0)
    }

    @Test("buildSettlementRecord emits writerVersion=1 and exact cash for v3, preserves nil for v2Legacy")
    func buildSettlementRecordVersioning() throws {
        let multiStep = try Self.makeEngine(
            closes: [10.0, 20.0, 5.0, 12.0, 10.0], cash: 100_000.0, capital: 100_000.0, upper: .m60, lower: .m1
        )
        guard case .success = multiStep.buy(panel: .upper, shares: 1_000) else {
            Issue.record("multi-step buy failed")
            return
        }
        let ledger = InMemoryAppLedger(initialCapital: 100_000.0)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let settingsDAO = InMemorySettingsDAO()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pending, pendingReplay: replay)
        )
        let coordinator = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(),
            recordRepo: records, pendingRepo: pending, pendingReplayRepo: replay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: settingsDAO, cache: cache, settings: SettingsStore(settingsDAO: settingsDAO)
        )
        let file = TrainingSetFile(
            id: 1, filename: "v3_set.sqlite", localURL: URL(fileURLWithPath: "/tmp/v3_set.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        let meta = TrainingSetMeta(
            stockCode: "999003", stockName: "测试V3", startDatetime: 1_700_000_000, endDatetime: 1_700_000_240
        )
        let rec = coordinator.buildSettlementRecord(engine: multiStep, file: file, meta: meta)
        #expect(rec.writerVersion == LedgerWriterVersion.v1ExactCash)
        #expect(rec.closingCash == LedgerNumericBounds.normalizedZero(multiStep.cashBalance))
        #expect(rec.profit == LedgerNumericBounds.normalizedZero(multiStep.cashBalance - 100_000.0))
        #expect(rec.returnRate == LedgerNumericBounds.normalizedZero(rec.profit / 100_000.0))
        #expect(rec.buyCount == 1)
        #expect(rec.sellCount == 1)

        let zeroDdEngine = try Self.makeEngine(closes: [10.0, 10.0], cash: 100_000.0, capital: 100_000.0)
        let zeroDdRec = coordinator.buildSettlementRecord(engine: zeroDdEngine, file: file, meta: meta)
        #expect(zeroDdRec.maxDrawdown.bitPattern == 0.0.bitPattern)

        let legacyEngine = try Self.makeEngine(
            closes: [10.0, 10.0], cash: 100_000.0, capital: 100_000.0, ledgerMode: .v2Legacy
        )
        let legacyFile = TrainingSetFile(
            id: 2, filename: "v2_set.sqlite", localURL: URL(fileURLWithPath: "/tmp/v2_set.sqlite"),
            schemaVersion: 2, lastAccessedAt: 1, downloadedAt: 1
        )
        let legacyRec = coordinator.buildSettlementRecord(engine: legacyEngine, file: legacyFile, meta: meta)
        #expect(legacyRec.closingCash == nil)
        #expect(legacyRec.writerVersion == nil)
    }
}
