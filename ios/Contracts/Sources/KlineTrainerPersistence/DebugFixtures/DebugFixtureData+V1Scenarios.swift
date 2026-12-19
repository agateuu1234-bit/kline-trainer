// ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData+V1Scenarios.swift
// Task 5b: Schema 3 (.m1) + writerVersion=1 synthetic debug scenarios (KLINE_LEDGER_SCENARIO).

#if DEBUG

import Foundation
import KlineTrainerContracts

extension DebugFixtureData {
    public enum LedgerScenario: String, Sendable {
        case v1HealthyResume
        case v1CorruptDualSlots
        case v1UnableToForceClose
        case v1BlockedReceiptRecheck
        case v1DisplayOverflow
    }

    public static func makeV1Scenario(_ scenario: LedgerScenario) -> Seed {
        let filename = "debug-v1-\(scenario.rawValue).sqlite"
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let tz = TrainingSetPeriodSemantics.shanghaiTimeZone
        let beforeMonths = 32
        let afterMonths = 10
        let totalMonths = beforeMonths + afterMonths
        let m1PerMonth = 60

        var m1Rows: [CandleRow] = []
        var m1Dts: [Int64] = []
        m1Rows.reserveCapacity(totalMonths * m1PerMonth)
        m1Dts.reserveCapacity(totalMonths * m1PerMonth)

        let overflowTick = beforeMonths * m1PerMonth + 5
        let uniformPrice = (scenario == .v1UnableToForceClose) ? 0.01 : nil
        for monthOffset in 0..<totalMonths {
            var baseComps = DateComponents(year: 2021, month: 1, day: 4, hour: 9, minute: 31, second: 0)
            baseComps.timeZone = tz
            let anchorDay = cal.date(from: baseComps)!
            let monthDate = cal.date(byAdding: .month, value: monthOffset, to: anchorDay)!
            let wd = cal.component(.weekday, from: monthDate)
            let tradeDay = (wd == 1)
                ? cal.date(byAdding: .day, value: 1, to: monthDate)!
                : (wd == 7 ? cal.date(byAdding: .day, value: 2, to: monthDate)! : monthDate)
            var startComps = cal.dateComponents([.year, .month, .day], from: tradeDay)
            startComps.timeZone = tz; startComps.hour = 9; startComps.minute = 31; startComps.second = 0
            let dayStartTS = Int64(cal.date(from: startComps)!.timeIntervalSince1970)
            for m in 0..<m1PerMonth {
                let gi = m1Rows.count
                let dt = dayStartTS + Int64(m) * 60
                let isOverflowCandle = (scenario == .v1DisplayOverflow && gi == overflowTick)
                let price = isOverflowCandle ? 1e306 : (uniformPrice ?? (10.0 + Double((gi % 20)) * 0.05))
                let low = isOverflowCandle ? 10.0 : (uniformPrice != nil ? price : max(0.01, price - 0.04))
                let high = isOverflowCandle ? 1e306 : (uniformPrice != nil ? price : price + 0.04)
                m1Dts.append(dt)
                m1Rows.append(CandleRow(
                    datetime: dt,
                    open: price,
                    high: high,
                    low: low,
                    close: price,
                    volume: 1_000,
                    ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: gi,
                    endGlobalIndex: gi
                ))
            }
        }

        let startIndex = beforeMonths * m1PerMonth
        func aggregateCloseSpan(_ span: Int) -> [CandleRow] {
            var rows: [CandleRow] = []
            var s = 0
            while s < m1Rows.count {
                let e = min(s + span - 1, m1Rows.count - 1)
                let slice = m1Rows[s...e]
                rows.append(CandleRow(
                    datetime: m1Rows[e].datetime,
                    open: slice.first!.open,
                    high: slice.map(\.high).max()!,
                    low: slice.map(\.low).min()!,
                    close: slice.last!.close,
                    volume: slice.map(\.volume).reduce(0, +),
                    ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: nil,
                    endGlobalIndex: e
                ))
                s += span
            }
            return rows
        }

        func aggregateCalendarPeriod(_ period: Period) -> [CandleRow] {
            var rows: [CandleRow] = []
            var i = 0
            while i < m1Rows.count {
                let pe = TrainingSetPeriodSemantics.periodEnd(datetime: m1Rows[i].datetime, period: period)
                var j = i
                while j + 1 < m1Rows.count,
                      TrainingSetPeriodSemantics.periodEnd(datetime: m1Rows[j + 1].datetime, period: period) == pe {
                    j += 1
                }
                let slice = m1Rows[i...j]
                let rep = Date(timeIntervalSince1970: TimeInterval(m1Rows[i].datetime))
                let dt: Int64
                if period == .monthly {
                    var c = cal.dateComponents([.year, .month], from: rep)
                    c.timeZone = tz; c.day = 1; c.hour = 0; c.minute = 0; c.second = 0
                    dt = Int64(cal.date(from: c)!.timeIntervalSince1970)
                } else {
                    dt = Int64(cal.startOfDay(for: rep).timeIntervalSince1970)
                }
                rows.append(CandleRow(
                    datetime: dt,
                    open: slice.first!.open,
                    high: slice.map(\.high).max()!,
                    low: slice.map(\.low).min()!,
                    close: slice.last!.close,
                    volume: slice.map(\.volume).reduce(0, +),
                    ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: nil,
                    endGlobalIndex: TrainingSetPeriodSemantics.derivedEndGlobalIndex(
                        datetime: dt, period: period, atomicDatetimes: m1Dts
                    )
                ))
                i = j + 1
            }
            return rows
        }

        let candles: [PeriodCandles] = [
            PeriodCandles(period: .m1, rows: m1Rows),
            PeriodCandles(period: .m3, rows: aggregateCloseSpan(3)),
            PeriodCandles(period: .m5, rows: aggregateCloseSpan(5)),
            PeriodCandles(period: .m15, rows: aggregateCloseSpan(15)),
            PeriodCandles(period: .m30, rows: aggregateCloseSpan(30)),
            PeriodCandles(period: .m60, rows: aggregateCloseSpan(60)),
            PeriodCandles(period: .daily, rows: aggregateCalendarPeriod(.daily)),
            PeriodCandles(period: .weekly, rows: aggregateCalendarPeriod(.weekly)),
            PeriodCandles(period: .monthly, rows: aggregateCalendarPeriod(.monthly)),
        ]

        let meta = TrainingSetMeta(
            stockCode: "900001",
            stockName: "合成测试标",
            startDatetime: m1Rows[startIndex].datetime,
            endDatetime: m1Rows.last!.datetime
        )
        let (recYear, recMonth) = TrainingSetPeriodSemantics.startYearMonth(from: meta.startDatetime)
        let totalTicks = m1Rows.count - 1

        switch scenario {
        case .v1UnableToForceClose:
            let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
            let buyTick = max(startIndex, totalTicks - 2)
            let buyCost = 100.0 * 0.01
            let buyComm = TradeCalculator.minCommissionAmount
            let buyTotal = buyCost + buyComm
            let pos = PositionManager(shares: 100, averageCost: buyTotal / 100.0, totalInvested: buyTotal)
            let posData = (try? JSONEncoder().encode(pos)) ?? Data()
            let buyOp = TradeOperation(
                globalTick: buyTick, period: .m60, direction: .buy,
                price: 0.01, shares: 100, positionTier: .tier1,
                commission: buyComm, stampDuty: 0, totalCost: buyTotal, createdAt: baseEpoch
            )
            let openingCapital = 8.0
            let cashLeft = openingCapital - buyTotal
            let pending = PendingTraining(
                trainingSetFilename: filename,
                trainingSetSchemaVersion: 3,
                globalTickIndex: max(startIndex, totalTicks - 1),
                upperPeriod: .m60,
                lowerPeriod: .daily,
                positionData: posData,
                cashBalance: cashLeft,
                feeSnapshot: fees,
                tradeOperations: [buyOp],
                lossy: LossyDrawingArray(elements: []),
                startedAt: baseEpoch,
                accumulatedCapital: openingCapital,
                drawdown: DrawdownAccumulator(peakCapital: openingCapital, maxDrawdown: buyComm),
                sessionKey: "debug-v1-unable-fc",
                writerVersion: LedgerWriterVersion.v1ExactCash
            )
            let settings = AppSettings(
                commissionRate: 0.0001, minCommissionEnabled: true,
                totalCapital: openingCapital, displayMode: .system, initialCapital: openingCapital
            )
            return Seed(
                trainingSetFilename: filename, schemaVersion: 3, meta: meta, candles: candles,
                records: [], recordOps: [], pending: pending, settings: settings
            )

        case .v1DisplayOverflow:
            let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
            let openingCapital = 10_000.0
            let buyTick = startIndex + 2
            let buyPrice = m1Rows[buyTick].close
            let shares = 200
            let buyNotional = Double(shares) * buyPrice
            let buyComm = fees.minCommissionEnabled
                ? max(buyNotional * fees.commissionRate, TradeCalculator.minCommissionAmount)
                : buyNotional * fees.commissionRate
            let buyTotal = buyNotional + buyComm
            let cashAfterBuy = openingCapital - buyTotal
            let pos = PositionManager(shares: shares, averageCost: buyTotal / Double(shares), totalInvested: buyTotal)
            let buyOp = TradeOperation(
                globalTick: buyTick, period: .m1, direction: .buy,
                price: buyPrice, shares: shares, positionTier: .tier1,
                commission: buyComm, stampDuty: 0, totalCost: buyTotal, createdAt: baseEpoch
            )
            var drawdown = DrawdownAccumulator(peakCapital: openingCapital, maxDrawdown: 0)
            drawdown.update(currentCapital: openingCapital - buyComm)
            for tau in (buyTick + 1)...overflowTick {
                if case .finite(let equity) = LedgerKernel.valuation(
                    cash: cashAfterBuy,
                    shares: shares,
                    markPrice: m1Rows[tau].close
                ) {
                    drawdown.update(currentCapital: equity)
                }
            }
            let pending = PendingTraining(
                trainingSetFilename: filename,
                trainingSetSchemaVersion: 3,
                globalTickIndex: overflowTick,
                upperPeriod: .m60,
                lowerPeriod: .daily,
                positionData: (try? JSONEncoder().encode(pos)) ?? Data(),
                cashBalance: cashAfterBuy,
                feeSnapshot: fees,
                tradeOperations: [buyOp],
                lossy: LossyDrawingArray(elements: []),
                startedAt: baseEpoch,
                accumulatedCapital: openingCapital,
                drawdown: drawdown,
                sessionKey: "debug-v1-v1DisplayOverflow",
                writerVersion: LedgerWriterVersion.v1ExactCash
            )
            let settings = AppSettings(
                commissionRate: 0.0001, minCommissionEnabled: true,
                totalCapital: openingCapital, displayMode: .system, initialCapital: openingCapital
            )
            return Seed(
                trainingSetFilename: filename, schemaVersion: 3, meta: meta, candles: candles,
                records: [], recordOps: [], pending: pending, settings: settings
            )

        case .v1HealthyResume, .v1CorruptDualSlots, .v1BlockedReceiptRecheck:
            let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false)
            let buyTick = startIndex + 2
            let sellTick = startIndex + 10
            let buyPrice = m1Rows[buyTick].close
            let sellPrice = m1Rows[sellTick].close
            let shares = 1_000
            let buyNotional = Double(shares) * buyPrice
            let buyComm = buyNotional * fees.commissionRate
            let buyTotal = buyNotional + buyComm
            let sellNotional = Double(shares) * sellPrice
            let sellComm = sellNotional * fees.commissionRate
            let sellStamp = sellNotional * TradeCalculator.stampDutyRate
            let sellProceeds = (sellNotional - sellComm) - sellStamp
            let closing = 100_000.0 - buyTotal + sellProceeds
            let profit = LedgerNumericBounds.normalizedZero(closing - 100_000.0)
            let returnRate = LedgerNumericBounds.normalizedZero(profit / 100_000.0)
            let ops = [
                TradeOperation(globalTick: buyTick, period: .m1, direction: .buy, price: buyPrice, shares: shares,
                               positionTier: .tier1, commission: buyComm, stampDuty: 0, totalCost: buyTotal, createdAt: baseEpoch),
                TradeOperation(globalTick: sellTick, period: .m1, direction: .sell, price: sellPrice, shares: shares,
                               positionTier: .tier1, commission: sellComm, stampDuty: sellStamp, totalCost: sellProceeds, createdAt: baseEpoch + 60),
            ]
            let m1Candles = m1Rows.map { row in
                KLineCandle(
                    period: .m1,
                    datetime: row.datetime,
                    open: row.open,
                    high: row.high,
                    low: row.low,
                    close: row.close,
                    volume: Int64(row.volume),
                    amount: nil,
                    ma66: row.ma66,
                    bollUpper: row.bollUpper,
                    bollMid: row.bollMid,
                    bollLower: row.bollLower,
                    macdDiff: row.macdDiff,
                    macdDea: row.macdDea,
                    macdBar: row.macdBar,
                    globalIndex: row.globalIndex,
                    endGlobalIndex: row.endGlobalIndex
                )
            }
            let tickRange = LedgerTickRange(startTick: startIndex, cutoffTick: totalTicks, maxTick: totalTicks)
            guard case .success(let replayed) = LedgerKernel.evaluateAtomicTickSchedule(
                openingCapital: 100_000.0,
                feeSnapshot: fees,
                ops: ops,
                allCandles: [.m1: m1Candles],
                tickRange: tickRange,
                mode: .v3Versioned
            ) else {
                preconditionFailure("DebugFixtureData.makeV1Scenario(\(scenario.rawValue)) invalid v1 ledger schedule")
            }
            let maxDrawdown = replayed.drawdown.peakCapital > 0
                ? LedgerNumericBounds.normalizedZero(-(replayed.drawdown.maxDrawdown / replayed.drawdown.peakCapital))
                : 0.0
            let rec = TrainingRecord(
                id: nil, trainingSetFilename: filename, trainingSetSchemaVersion: 3,
                createdAt: baseEpoch + 60, stockCode: "900001", stockName: "合成测试标",
                startYear: recYear, startMonth: recMonth,
                totalCapital: 100_000, profit: profit, returnRate: returnRate,
                maxDrawdown: maxDrawdown, buyCount: 1, sellCount: 1, feeSnapshot: fees, finalTick: totalTicks,
                closingCash: closing, writerVersion: LedgerWriterVersion.v1ExactCash
            ).withEpoch(id: 1, revision: 1)
            let pending = PendingTraining(
                trainingSetFilename: filename, trainingSetSchemaVersion: 3,
                globalTickIndex: startIndex + 5, upperPeriod: .m60, lowerPeriod: .daily,
                positionData: (try? JSONEncoder().encode(PositionManager())) ?? Data(),
                cashBalance: closing, feeSnapshot: fees, tradeOperations: [],
                lossy: LossyDrawingArray(elements: []),
                startedAt: baseEpoch + 120, accumulatedCapital: closing,
                drawdown: DrawdownAccumulator(peakCapital: closing, maxDrawdown: 0),
                sessionKey: "debug-v1-\(scenario.rawValue)",
                writerVersion: LedgerWriterVersion.v1ExactCash
            )
            let settings = AppSettings(
                commissionRate: 0.0001, minCommissionEnabled: false,
                totalCapital: closing, displayMode: .system, initialCapital: 100_000
            )
            return Seed(
                trainingSetFilename: filename, schemaVersion: 3, meta: meta, candles: candles,
                records: [rec], recordOps: [ops], pending: pending, settings: settings
            )
        }
    }
}
#endif
