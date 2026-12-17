import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("IntradayRenderBuilderTests")
struct IntradayRenderBuilderTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let defaultBounds = CGRect(x: 0, y: 0, width: 390, height: 320)

    private static func shanghaiTimestamp(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
        var comps = DateComponents()
        comps.calendar = TrainingSetPeriodSemantics.shanghaiCalendar
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        let date = TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
        return Int64(date.timeIntervalSince1970)
    }

    private static func makeCandle(
        period: Period,
        datetime: Int64,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Int64,
        amount: Double? = nil,
        globalIndex: Int,
        endGlobalIndex: Int? = nil
    ) -> KLineCandle {
        KLineCandle(
            period: period,
            datetime: datetime,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            amount: amount,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: globalIndex,
            endGlobalIndex: endGlobalIndex ?? globalIndex
        )
    }

    private static func tradingTimesM1() -> [(Int, Int)] {
        var slots: [(Int, Int)] = []
        for offset in 0..<120 {
            let totalMinutes = 9 * 60 + 31 + offset
            slots.append((totalMinutes / 60, totalMinutes % 60))
        }
        for offset in 0..<120 {
            let totalMinutes = 13 * 60 + 1 + offset
            slots.append((totalMinutes / 60, totalMinutes % 60))
        }
        return slots
    }

    private static func buildMultiDay1mDataset(
        days: [(Int, Int, Int)],
        basePrice: Double = 100.0
    ) -> [Period: [KLineCandle]] {
        var m1: [KLineCandle] = []
        var m5: [KLineCandle] = []
        var daily: [KLineCandle] = []
        let times = tradingTimesM1()

        for (dayIdx, tuple) in days.enumerated() {
            let (year, month, day) = tuple
            let dayStart = m1.count
            for (slotIdx, pair) in times.enumerated() {
                let price = basePrice + Double(dayIdx) * 2.0 + Double(slotIdx) * 0.01
                let vol = Int64(1_000 + slotIdx * 10)
                let amt = price * Double(vol)
                m1.append(
                    makeCandle(
                        period: .m1,
                        datetime: shanghaiTimestamp(year, month, day, pair.0, pair.1),
                        open: price - 0.05,
                        high: price + 0.1,
                        low: price - 0.1,
                        close: price,
                        volume: vol,
                        amount: amt,
                        globalIndex: m1.count
                    )
                )
            }
            let dayEnd = m1.count - 1
            for chunkStart in stride(from: dayStart, to: dayEnd + 1, by: 5) {
                let chunkEnd = min(dayEnd, chunkStart + 4)
                let first = m1[chunkStart]
                let last = m1[chunkEnd]
                m5.append(
                    makeCandle(
                        period: .m5,
                        datetime: last.datetime,
                        open: first.open,
                        high: m1[chunkStart...chunkEnd].map(\.high).max() ?? last.high,
                        low: m1[chunkStart...chunkEnd].map(\.low).min() ?? last.low,
                        close: last.close,
                        volume: m1[chunkStart...chunkEnd].reduce(0) { $0 + $1.volume },
                        amount: nil,
                        globalIndex: first.globalIndex ?? chunkStart,
                        endGlobalIndex: last.globalIndex ?? chunkEnd
                    )
                )
            }
            let dayFirst = m1[dayStart]
            let dayLast = m1[dayEnd]
            daily.append(
                makeCandle(
                    period: .daily,
                    datetime: shanghaiTimestamp(year, month, day, 0, 0),
                    open: dayFirst.open,
                    high: m1[dayStart...dayEnd].map(\.high).max() ?? dayLast.high,
                    low: m1[dayStart...dayEnd].map(\.low).min() ?? dayLast.low,
                    close: dayLast.close,
                    volume: m1[dayStart...dayEnd].reduce(0) { $0 + $1.volume },
                    amount: nil,
                    globalIndex: dayStart,
                    endGlobalIndex: dayEnd
                )
            )
        }
        return [.m1: m1, .m5: m5, .daily: daily]
    }

    @Test("Zero future leakage: builder never accesses bars beyond current tick")
    func zeroFutureLeakageBeyondTick() throws {
        let candles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4)])
        let dayTwoStartTick = 240
        let partialTick = dayTwoStartTick + 14 // 15 revealed bars on day 2
        var tampered = candles
        var m1 = try #require(tampered[.m1])
        m1[partialTick + 1] = Self.makeCandle(
            period: .m1,
            datetime: m1[partialTick + 1].datetime,
            open: 999.0,
            high: 999.0,
            low: 1.0,
            close: 999.0,
            volume: 999_999_999,
            amount: 999_999_999 * 999.0,
            globalIndex: partialTick + 1
        )
        tampered[.m1] = m1

        let cleanState = try #require(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: candles, tick: partialTick, bounds: Self.defaultBounds)
        )
        let poisonedState = try #require(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: tampered, tick: partialTick, bounds: Self.defaultBounds)
        )
        #expect(cleanState == poisonedState)
        #expect(cleanState.points.count == 15)
        #expect(cleanState.points.allSatisfy { $0.globalTick <= partialTick })
        #expect(cleanState.points.last?.globalTick == partialTick)

        // Regression: an in-range array subscript whose endGlobalIndex > tick must also be excluded from both plot and sync.
        let m1FutureEnd = [
            Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 31),
                open: 100.0, high: 101.0, low: 99.0, close: 100.5,
                volume: 500, globalIndex: 0, endGlobalIndex: 0
            ),
            Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 32),
                open: 100.5, high: 102.0, low: 100.0, close: 101.8,
                volume: 800, globalIndex: 1, endGlobalIndex: 10
            )
        ]
        let syncFromFuture = CrosshairSyncState(
            sourcePanel: .lower,
            sourcePeriod: .m1,
            sourceCandle: m1FutureEnd[1],
            sourceIndex: 1
        )
        let prefixGuarded = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: [.m1: m1FutureEnd],
                tick: 5,
                bounds: Self.defaultBounds,
                crosshairInput: CrosshairRenderInput(primaryPoint: nil, syncedTarget: nil, syncedState: syncFromFuture)
            )
        )
        #expect(prefixGuarded.points.count == 1)
        #expect(prefixGuarded.points[0].globalTick == 0)
        #expect(prefixGuarded.syncedPointIndex == nil)

        let firstFutureOnly = [
            Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 31),
                open: 100.0, high: 101.0, low: 99.0, close: 100.5,
                volume: 500, globalIndex: 0, endGlobalIndex: 10
            )
        ]
        #expect(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: [.m1: firstFutureOnly], tick: 0, bounds: Self.defaultBounds) == nil
        )
    }

    @Test("Empty base period early intraday still renders valid intraday state")
    @MainActor
    func emptyBasePeriodStillRendersIntradayState() throws {
        var allCandles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4)])
        let m1 = try #require(allCandles[.m1])
        // Monthly bar starts only on day 2 (globalIndex >= 240); at initialTick = 0, revealed monthly bars are empty.
        allCandles[.monthly] = [
            Self.makeCandle(
                period: .monthly,
                datetime: m1[240].datetime,
                open: 100.0,
                high: 102.0,
                low: 99.0,
                close: 101.0,
                volume: 10_000,
                globalIndex: 240,
                endGlobalIndex: m1.count - 1
            )
        ]

        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 479),
            allCandles: allCandles,
            initialTick: 0,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .monthly,
            initialLowerPeriod: .daily,
            initialSessionPeriodOrder: [.m1, .m5, .daily, .monthly],
            initialPaneMode: .dual
        )
        // Confirm base monthly chart would have zero revealed candles at tick 0.
        let klineFallback = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(klineFallback.visibleCandles.isEmpty)

        engine.setIntradayMode(.oneDay, for: .upper)
        let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        let intraday = try #require(state.intradayState)
        #expect(!intraday.points.isEmpty)
        #expect(intraday.atomicPeriod == .m1)
    }

    @Test("Morning lunch break, afternoon, missing slots, and 5-day grouping map accurately")
    func lunchBreakGapsAndFiveDayGrouping() throws {
        var m1: [KLineCandle] = []
        let days = [(2025, 3, 3), (2025, 3, 4), (2025, 3, 5), (2025, 3, 6), (2025, 3, 7), (2025, 3, 10)]
        for (idx, d) in days.enumerated() {
            let morningPrice = 50.0 + Double(idx)
            let afternoonPrice = morningPrice + 0.5
            m1.append(Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(d.0, d.1, d.2, 9, 31),
                open: morningPrice,
                high: morningPrice + 0.2,
                low: morningPrice - 0.2,
                close: morningPrice,
                volume: 500,
                amount: morningPrice * 500.0,
                globalIndex: m1.count
            ))
            m1.append(Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(d.0, d.1, d.2, 13, 1),
                open: afternoonPrice,
                high: afternoonPrice + 0.2,
                low: afternoonPrice - 0.2,
                close: afternoonPrice,
                volume: 700,
                amount: afternoonPrice * 700.0,
                globalIndex: m1.count
            ))
        }
        let allCandles: [Period: [KLineCandle]] = [.m1: m1]
        let tick = m1.count - 1

        let oneDay = try #require(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: allCandles, tick: tick, bounds: Self.defaultBounds)
        )
        #expect(oneDay.days.count == 1)
        #expect(oneDay.days[0].dateLabel == "03-10")
        #expect(oneDay.totalSlots == 240)
        #expect(oneDay.points.count == 2)
        #expect(oneDay.points[0].slotIndex == 0)
        #expect(oneDay.points[1].slotIndex == 120)
        #expect(oneDay.timeAxisTicks.map(\.text) == ["09:30", "11:30/13:00", "15:00"])

        let fiveDay = try #require(
            IntradayRenderBuilder.build(mode: .fiveDay, allCandles: allCandles, tick: tick, bounds: Self.defaultBounds)
        )
        #expect(fiveDay.days.count == 5)
        #expect(fiveDay.days.map(\.dateLabel) == ["03-04", "03-05", "03-06", "03-07", "03-10"])
        #expect(fiveDay.totalSlots == 1200)
        #expect(fiveDay.points.count == 10)
        #expect(fiveDay.days[0].dividerX == nil)
        #expect(fiveDay.days[1...].allSatisfy { $0.dividerX != nil })
        #expect(fiveDay.timeAxisTicks.map(\.text) == ["03-04", "03-05", "03-06", "03-07", "03-10"])
        // Previous close for 5-day window starting on day index 1 (03-04) resolves from preceding day (03-03) close = 50.5
        #expect(abs(fiveDay.previousClose - 50.5) < 1e-6)
    }

    @Test("Symmetric Y axis ticks, compact 3-tick mode, and exact vs fallback VWAP math")
    func symmetricAxisAndVwapCalculation() throws {
        let prevDaily = Self.makeCandle(
            period: .daily,
            datetime: Self.shanghaiTimestamp(2025, 3, 2, 0, 0),
            open: 99.0,
            high: 101.0,
            low: 98.5,
            close: 100.0,
            volume: 10_000,
            globalIndex: -1,
            endGlobalIndex: -1
        )
        let bar0 = Self.makeCandle(
            period: .m1,
            datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 31),
            open: 100.5,
            high: 103.0,
            low: 100.0,
            close: 101.0,
            volume: 100,
            amount: 10_200.0, // barAvg = 102.0 inside [100, 103]
            globalIndex: 0
        )
        let bar1 = Self.makeCandle(
            period: .m1,
            datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 32),
            open: 101.0,
            high: 106.0,
            low: 102.0,
            close: 104.0, // H+L+C/3 = 104.0, delta +4.0 (+4.00%)
            volume: 200,
            amount: nil,
            globalIndex: 1
        )
        let allCandles: [Period: [KLineCandle]] = [.m1: [bar0, bar1], .daily: [prevDaily]]

        let fullState = try #require(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: allCandles, tick: 1, bounds: Self.defaultBounds)
        )
        #expect(fullState.priceAxisTicks.count == 5)
        // maxDev = 4.0 * 1.05 = 4.20 -> +/-4.20%
        #expect(fullState.priceAxisTicks.map(\.percentText) == ["+4.20%", "+2.10%", "0.00%", "-2.10%", "-4.20%"])
        #expect(fullState.priceAxisTicks.map(\.priceText) == ["104.20", "102.10", "100.00", "97.90", "95.80"])
        #expect(abs(fullState.points[0].vwap - 102.0) < 1e-6)
        #expect(abs(fullState.points[1].vwap - (31_000.0 / 300.0)) < 1e-6)

        // Compact multi-grid height (< 110pt plot) uses 3 price ticks.
        let compactBounds = CGRect(x: 0, y: 0, width: 180, height: 120)
        let compactState = try #require(
            IntradayRenderBuilder.build(mode: .oneDay, allCandles: allCandles, tick: 1, bounds: compactBounds)
        )
        #expect(compactState.priceAxisTicks.count == 3)
        #expect(compactState.priceAxisTicks.map(\.percentText) == ["+4.20%", "0.00%", "-4.20%"])

        #expect(fullState.volumeBars.map(\.direction) == [1, 1])
        #expect(fullState.maxVolume == 200)
        #expect(fullState.volumeBars.allSatisfy { $0.topY >= fullState.volumePlotFrame.minY - 0.5 && $0.bottomY <= fullState.volumePlotFrame.maxY + 0.5 })
    }

    @Test("3m atomic period uses 80 slots/day and markers strictly respect tick boundary and price anchor")
    func m3AtomicSlotsAndMarkersProjection() throws {
        var m3: [KLineCandle] = []
        m3.append(Self.makeCandle(
            period: .m3,
            datetime: Self.shanghaiTimestamp(2025, 3, 3, 9, 33),
            open: 10.0, high: 10.2, low: 9.8, close: 10.1,
            volume: 1000, globalIndex: 0
        ))
        m3.append(Self.makeCandle(
            period: .m3,
            datetime: Self.shanghaiTimestamp(2025, 3, 3, 15, 0),
            open: 10.1, high: 10.3, low: 10.0, close: 10.2,
            volume: 1200, globalIndex: 1
        ))
        let prevDaily = Self.makeCandle(
            period: .daily,
            datetime: Self.shanghaiTimestamp(2025, 3, 2, 0, 0),
            open: 9.9, high: 10.1, low: 9.8, close: 10.0,
            volume: 5000, globalIndex: 0
        )
        let markers: [TradeMarker] = [
            TradeMarker(globalTick: 0, price: 10.05, direction: .buy),
            TradeMarker(globalTick: 1, price: 10.2, direction: .sell)
        ]

        let stateAt0 = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: [.m3: m3, .daily: [prevDaily]],
                tick: 0,
                bounds: Self.defaultBounds,
                markers: markers
            )
        )
        #expect(stateAt0.atomicPeriod == .m3)
        #expect(stateAt0.totalSlots == 80)
        #expect(stateAt0.markers.count == 1)
        #expect(stateAt0.markers[0].globalTick == 0)
        // Marker price 10.05 > previousClose 10.00 -> anchored above baselineY (smaller Y in UIKit coords)
        #expect(stateAt0.markers[0].y < stateAt0.baselineY)
        #expect(stateAt0.markers[0].y >= stateAt0.mainPlotFrame.minY)
        let baselineMarker = TradeMarker(globalTick: 0, price: 10.00, direction: .buy)
        let stateAtBaseline = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: [.m3: m3, .daily: [prevDaily]],
                tick: 0,
                bounds: Self.defaultBounds,
                markers: [baselineMarker]
            )
        )
        #expect(abs(stateAtBaseline.markers[0].y - stateAtBaseline.baselineY) < 0.01)

        var m1SevenDays: [KLineCandle] = []
        for dayOffset in 0..<7 {
            let day = 3 + dayOffset
            m1SevenDays.append(Self.makeCandle(
                period: .m1,
                datetime: Self.shanghaiTimestamp(2025, 3, day, 9, 31),
                open: 20.0, high: 20.5, low: 19.5, close: 20.2,
                volume: 1000, globalIndex: dayOffset
            ))
        }
        let earlyWindowMarker = TradeMarker(globalTick: 0, price: 20.1, direction: .buy)
        let inWindowMarker = TradeMarker(globalTick: 4, price: 20.2, direction: .sell)
        let fiveDayState = try #require(
            IntradayRenderBuilder.build(
                mode: .fiveDay,
                allCandles: [.m1: m1SevenDays],
                tick: 6,
                bounds: Self.defaultBounds,
                markers: [earlyWindowMarker, inWindowMarker]
            )
        )
        #expect(fiveDayState.markers.map(\.globalTick) == [4])
    }

    @Test("Crosshair snap and bidirectional CrosshairTimeAlignment sync with K-line panels")
    func crosshairSnapAndBidirectionalSync() throws {
        let allCandles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4), (2025, 3, 5)])
        let m1 = try #require(allCandles[.m1])
        let daily = try #require(allCandles[.daily])
        let tick = m1.count - 1
        let day3MidIndex = 240 * 2 + 60
        let day3MidCandle = m1[day3MidIndex]

        let oneDayState = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: allCandles,
                tick: tick,
                bounds: Self.defaultBounds
            )
        )
        // Out-of-window sync from Day 1 returns nil in 1-day view showing Day 3.
        let day1Sync = CrosshairSyncState(sourcePanel: .lower, sourcePeriod: .m1, sourceCandle: m1[10], sourceIndex: 10)
        let outOfWindowBuilt = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: allCandles,
                tick: tick,
                bounds: Self.defaultBounds,
                crosshairInput: CrosshairRenderInput(primaryPoint: nil, syncedTarget: nil, syncedState: day1Sync)
            )
        )
        #expect(outOfWindowBuilt.syncedPointIndex == nil)
        #expect(outOfWindowBuilt.syncedCrosshairX == nil)

        // Sync from Daily candle (endGlobalIndex on Day 3) aligns to Day 3 intraday bar.
        let dailySync = CrosshairSyncState(sourcePanel: .lower, sourcePeriod: .daily, sourceCandle: daily[2], sourceIndex: 2)
        let syncedOneDayBuilt = try #require(
            IntradayRenderBuilder.build(
                mode: .oneDay,
                allCandles: allCandles,
                tick: tick,
                bounds: Self.defaultBounds,
                crosshairInput: CrosshairRenderInput(primaryPoint: nil, syncedTarget: nil, syncedState: dailySync)
            )
        )
        let syncedIdx = try #require(syncedOneDayBuilt.syncedPointIndex)
        #expect(syncedOneDayBuilt.points[syncedIdx].globalTick == daily[2].endGlobalIndex)

        // Reverse alignment: Intraday point on Day 3 -> Daily index 2 via CrosshairTimeAlignment.
        let intradayPointIdx = try #require(IntradayRenderBuilder.snappedPointIndex(at: oneDayState.points[60].x, in: oneDayState))
        #expect(intradayPointIdx == 60)
        let alignedToDaily = try #require(
            CrosshairTimeAlignment.align(
                sourcePeriod: .m1,
                sourceCandle: day3MidCandle,
                sourceIndex: day3MidIndex,
                targetPeriod: .daily,
                revealedTargetCandles: daily[...]
            )
        )
        #expect(alignedToDaily.snappedIndex == 2)
    }

    @Test("Stealth skins have zero red/green leakage, inkPaper uses dashed VWAP, and sanitizer masks copy")
    func stealthSkinTokensAndDisplayTextSanitizer() {
        let stealthSkins: [AppChartSkin] = [.biReport, .grafana, .inkPaper]
        for skin in stealthSkins {
            for scheme in [AppColorScheme.dark, .light] {
                let palette = AppPalette.palette(for: scheme, skin: skin)
                let up = palette.skinTokens.intraday.volumeUp
                let down = palette.skinTokens.intraday.volumeDown
                // Neither up nor down color may look like pure trading red or pure trading green.
                #expect(!(up.red > 0.7 && up.green < 0.35 && up.blue < 0.35))
                #expect(!(down.green > 0.7 && down.red < 0.35 && down.blue < 0.35))
                if skin == .inkPaper {
                    #expect(palette.skinTokens.intraday.averageLineDashed == true)
                }
            }
            let neutral = DisplayTextSanitizer(skin: skin, mode: .neutralTerms)
            let leakedTerms = ["分时", "均价", "成交量", "现价", "画线"]
            let sanitizedOutputs = [
                neutral.intradayShortLabel(for: .oneDay),
                neutral.intradayShortLabel(for: .fiveDay),
                neutral.intradayFullLabel(for: .oneDay),
                neutral.intradayFullLabel(for: .fiveDay),
                neutral.intradaySectionTitle,
                neutral.intradayKLineOptionTitle,
                neutral.intradayPriceLabel,
                neutral.intradayVwapLabel,
                neutral.intradayDrawingDisabledToast
            ]
            for output in sanitizedOutputs {
                for term in leakedTerms {
                    #expect(!output.contains(term), "Stealth neutral output '\(output)' leaked '\(term)'")
                }
            }
        }
    }

    @Test("TrainingEngine atomic stepping and intraday mode invalidation across all period paths")
    @MainActor
    func engineSteppingAndPeriodInvalidation() throws {
        let candles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4)])
        var multiCandles = candles
        for p in PeriodPaneConfig.allPeriodsSmallToLarge where multiCandles[p] == nil {
            multiCandles[p] = candles[.m5]
        }

        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 479),
            allCandles: multiCandles,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m60,
            initialLowerPeriod: .daily,
            initialSessionPeriodOrder: PeriodPaneConfig.commonPreset,
            initialPaneMode: .dual,
            initialActivePanel: .upper
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        engine.recordRenderBounds(Self.defaultBounds, panel: .lower)

        // Upper panel in intraday steps by 1 atomic (m1) tick instead of daily 240 steps.
        engine.setIntradayMode(.oneDay, for: .upper)
        let startTick = engine.tick.globalTickIndex
        engine.holdOrObserve(panel: .upper)
        #expect(engine.tick.globalTickIndex == startTick + 1)
        let buyRes = engine.buy(panel: .upper, shares: 100)
        #expect((try? buyRes.get()) != nil)
        #expect(engine.tick.globalTickIndex == startTick + 2)
        let sellRes = engine.sell(panel: .upper, shares: 100)
        #expect((try? sellRes.get()) != nil)
        #expect(engine.tick.globalTickIndex == startTick + 3)

        // Dual swipe clears both panels' intraday modes.
        engine.setIntradayMode(.fiveDay, for: .lower)
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.intradayMode(of: .upper) == .off)
        #expect(engine.intradayMode(of: .lower) == .off)

        // Quick sheet reorder & reset clear intraday modes.
        engine.setIntradayMode(.oneDay, for: .upper)
        engine.applySessionPeriodOrder([Period.m1, Period.m5, Period.daily])
        #expect(engine.intradayMode(of: .upper) == .off)

        engine.setIntradayMode(.oneDay, for: .upper)
        engine.resetSessionPeriodOrderToGlobal(.default)
        #expect(engine.intradayMode(of: .upper) == .off)

        // Single-pane selection exits intraday even when selecting the already-stored period.
        _ = engine.togglePaneMode(for: .upper)
        guard case .single(let visiblePanel) = engine.paneMode else {
            Issue.record("Expected single pane")
            return
        }
        let storedPeriod = engine.period(of: visiblePanel)
        engine.setIntradayMode(.oneDay, for: visiblePanel)
        #expect(engine.canSelectSinglePanePeriod(storedPeriod))
        engine.selectSinglePanePeriod(storedPeriod)
        #expect(engine.intradayMode(of: visiblePanel) == .off)

        // Multi-grid zoom preserves zoomed panel's intraday mode across temporary zoom & restore.
        let layout2x2 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1024, height: 768),
            isCompactHorizontalSizeClass: false,
            config: MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x2),
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: PeriodPaneConfig.default.defaultPaneMode,
            preferredWindowStart: 0
        )
        engine.applyPadGridLayout(layout2x2)
        engine.setIntradayMode(.fiveDay, for: .upper)
        _ = engine.togglePaneMode(for: .upper) // temporary zoom to single(.upper)
        #expect(engine.intradayMode(of: .upper) == .fiveDay)
        _ = engine.togglePaneMode(for: .upper) // restore 2x2
        #expect(engine.intradayMode(of: .upper) == .fiveDay)

        // Stepping multi-grid window clears intraday modes on changed slots; pad grid relayout clears intraday modes.
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.intradayMode(of: .upper) == .off)
        engine.setIntradayMode(.oneDay, for: .upper)
        engine.applyPadGridLayout(layout2x2)
        #expect(engine.intradayMode(of: .upper) == .off)

        // Review stepForward also steps by atomic period when panel is in intraday mode.
        let reviewRecord = TrainingRecord(
            id: 1,
            trainingSetFilename: "preview.sqlite",
            createdAt: 0,
            stockCode: "000001",
            stockName: "预览股",
            startYear: 2025,
            startMonth: 3,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: Self.fees,
            finalTick: 479
        )
        let reviewEngine = try TrainingEngine.make(
            .review(record: reviewRecord, startTick: 0),
            allCandles: multiCandles,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m5,
            initialSessionPeriodOrder: PeriodPaneConfig.commonPreset,
            initialPaneMode: .dual,
            initialActivePanel: .upper
        )
        reviewEngine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        reviewEngine.setIntradayMode(.oneDay, for: .upper)
        let revBefore = reviewEngine.tick.globalTickIndex
        reviewEngine.stepReviewForward(panel: .upper)
        #expect(reviewEngine.tick.globalTickIndex == revBefore + 1)
    }

    @Test("Keyboard shortcut policy maps 't' and Shift+'T' to toggleIntradayMode with conflict guards")
    func keyboardShortcutToggleIntraday() {
        let normal = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .dual,
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("t"), modifiers: [], context: normal)
                == .toggleIntradayMode
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("T"), modifiers: [.shift], context: normal)
                == .toggleIntradayMode
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("t"), modifiers: [.command], context: normal)
                == nil
        )
        let textEditing = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .dual,
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: true,
            hasBlockingModalOrAlert: false
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("t"), modifiers: [], context: textEditing)
                == nil
        )
    }
}
