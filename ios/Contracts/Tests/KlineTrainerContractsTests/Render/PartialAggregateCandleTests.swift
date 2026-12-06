// 聚合感知 reveal 合成纯函数 host 测
import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("PartialAggregateCandle.synthesize")
struct PartialAggregateCandleTests {

    /// m3 工厂：第 i 根 datetime=i*180、endGlobalIndex==globalIndex==i、OHLC 可控。
    static func m3(_ count: Int,
                   highs: [Int: Double] = [:], lows: [Int: Double] = [:],
                   closes: [Int: Double] = [:], vols: [Int: Int64] = [:]) -> [KLineCandle] {
        (0..<count).map { i in
            // 字段先 hoist 到 typed local（避免 dict-coalescing + 算术挤爆 Swift 类型检查器，opus plan-R1-H）
            let h: Double = highs[i] ?? (Double(i) + 1)
            let lo: Double = lows[i] ?? (Double(i) - 1)
            let cl: Double = closes[i] ?? (Double(i) + 0.5)
            let v: Int64 = vols[i] ?? 100
            return KLineCandle(period: .m3, datetime: Int64(i) * 180,
                               open: Double(i), high: h, low: lo, close: cl, volume: v,
                               amount: 999, ma66: 1, bollUpper: 1, bollMid: 1, bollLower: 1,
                               macdDiff: 1, macdDea: 1, macdBar: 1, globalIndex: i, endGlobalIndex: i)
        }
    }

    /// 聚合根（含未来的 vendor 整根；合成应忽略其 OHLC/指标）。datetime 对齐某根 m3 的 datetime。
    static func agg(period: Period, datetime: Int64, endGlobalIndex: Int) -> KLineCandle {
        KLineCandle(period: period, datetime: datetime,
                    open: 9999, high: 9999, low: -9999, close: 9999, volume: 999_999,
                    amount: 999, ma66: 8, bollUpper: 8, bollMid: 8, bollLower: 8,
                    macdDiff: 8, macdDea: 8, macdBar: 8, globalIndex: nil, endGlobalIndex: endGlobalIndex)
    }

    @Test("多 m3：open=首 / high=max / low=min / close=末 / volume=sum；指标+amount nil；endGlobalIndex=tick")
    func multiM3() throws {
        let series = Self.m3(12, highs: [1: 50], lows: [2: -50], closes: [2: 7.7], vols: [0: 10, 1: 20, 2: 30])
        let a = Self.agg(period: .m60, datetime: 3 * 180, endGlobalIndex: 3)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, previousCandle: nil, m3: series, tick: 2))
        #expect(s.open == 0)
        #expect(s.high == 50)
        #expect(s.low == -50)
        #expect(s.close == 7.7)
        #expect(s.volume == 60)
        #expect(s.endGlobalIndex == 2)
        #expect(s.period == .m60)
        #expect(s.datetime == 3 * 180)
        #expect(s.amount == nil)
        #expect(s.ma66 == nil && s.bollUpper == nil && s.bollMid == nil && s.bollLower == nil)
        #expect(s.macdDiff == nil && s.macdDea == nil && s.macdBar == nil)
        #expect(s.globalIndex == nil)
    }

    @Test("单 m3（start==tick）：成分仅 1 根")
    func singleM3() throws {
        let series = Self.m3(12)
        let prev = Self.agg(period: .m60, datetime: 3 * 180, endGlobalIndex: 3)
        let a = Self.agg(period: .m60, datetime: 7 * 180, endGlobalIndex: 7)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, previousCandle: prev, m3: series, tick: 4))
        #expect(s.open == 4)
        #expect(s.close == 4.5)
        #expect(s.volume == 100)
        #expect(s.endGlobalIndex == 4)
        #expect(s.datetime == 7 * 180)
    }

    @Test("datetime 定位 start：predecessor endGlobalIndex clamp 到 0 不影响（R1-H1 killer）")
    func datetimeStartImmuneToClampedPredecessor() throws {
        let series = Self.m3(12, highs: [0: 77])
        let prev = Self.agg(period: .m60, datetime: -360, endGlobalIndex: 0)
        let a = Self.agg(period: .m60, datetime: 3 * 180, endGlobalIndex: 3)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, previousCandle: prev, m3: series, tick: 1))
        #expect(s.open == 0)
        #expect(s.high == 77)
    }

    @Test("聚合 open datetime 早于 m3[0]（pre-window）→ start clamp 到 0")
    func aggOpenBeforeFirstM3() throws {
        let series = Self.m3(12)
        let a = Self.agg(period: .daily, datetime: -1000, endGlobalIndex: 5)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, m3: series, tick: 3))
        #expect(s.open == 0)
        #expect(s.endGlobalIndex == 3)
    }

    @Test("trigger 下 rawStart ≤ tick（clamp 无操作，正常路径）")
    func startWithinTick() throws {
        let series = Self.m3(12)
        let prev = Self.agg(period: .m60, datetime: 7 * 180, endGlobalIndex: 7)
        let a = Self.agg(period: .m60, datetime: 11 * 180, endGlobalIndex: 11)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, previousCandle: prev, m3: series, tick: 9))
        #expect(s.open == 8)
        #expect(s.endGlobalIndex == 9)
    }

    @Test("容损 fail-safe（codex R1-H）：聚合 datetime 越界（> m3[tick]）→ start clamp 到 tick，单根合成不崩不泄漏")
    func malformedAggregateDatetimeClampsNoTrap() throws {
        // 损坏/恶意数据：聚合 datetime 远超所有已揭示 m3 → rawStart > tick（partitioningIndex==count）。
        // clamp 到 tick → 单根 m3[tick] 合成：渲染期不 trap、成分 ⊆ 已揭示（不泄漏未来）。
        let series = Self.m3(12)              // datetimes 0..11*180=1980
        let a = Self.agg(period: .m60, datetime: 999_999, endGlobalIndex: 7)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, m3: series, tick: 5))
        #expect(s.open == 5)                   // clamp start=5 → 单根 m3[5]
        #expect(s.high == 6)                    // m3[5].high（仅已揭示，非未来）
        #expect(s.close == 5.5)                 // m3[5].close
        #expect(s.endGlobalIndex == 5)          // == tick
        #expect(s.datetime == 5 * 180)          // 已揭示 m3[5].datetime（非 vendor 999_999；codex R2-H sanitize）
    }

    @Test("容损 fail-safe（codex R2-H）：巨量 m3 volume 累加饱和到 Int64.max 不 trap")
    func volumeOverflowSaturates() throws {
        let series = Self.m3(4, vols: [0: Int64.max, 1: 100])   // 损坏数据：单根近上限
        let a = Self.agg(period: .m60, datetime: 3 * 180, endGlobalIndex: 3)
        let s = try #require(PartialAggregateCandle.synthesize(original: a, m3: series, tick: 1))  // 成分 m3[0,1]
        #expect(s.volume == .max)              // Int64.max + 100 饱和到 .max，不 trap
    }

    @Test("V8 收盘标注: 15m/60m 跨午休/跨夜只收 (prev.datetime, original.datetime] 且完成前后 datetime 连续不跳")
    func closeLabelCrossLunchAndCrossDay() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func ts(_ d: Int, _ hh: Int, _ mm: Int) -> Int64 {
            let comps = DateComponents(timeZone: cal.timeZone, year: 2026, month: 4, day: d, hour: hh, minute: mm)
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }
        // Day 1: 11:27(0), 11:30(1) | 午休 | 13:03(2), 13:06(3) | 跨夜 Day 2: 09:33(4), 09:36(5)
        let dts = [ts(1, 11, 27), ts(1, 11, 30), ts(1, 13, 3), ts(1, 13, 6), ts(2, 9, 33), ts(2, 9, 36)]
        let series = dts.enumerated().map { i, dt in
            KLineCandle(period: .m3, datetime: dt, open: Double(10 + i), high: Double(20 + i),
                        low: Double(5 + i), close: Double(11 + i), volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        let prev = Self.agg(period: .m15, datetime: ts(1, 11, 27), endGlobalIndex: 0)
        let crossLunch = Self.agg(period: .m15, datetime: ts(1, 13, 6), endGlobalIndex: 3)
        // tick=1 刚到 11:30（跨午休中段未完成）→ 只收 11:30(1)，不偷看 13:03/13:06，datetime 保持收盘 ts(1,13,6)
        let partial = try #require(PartialAggregateCandle.synthesize(original: crossLunch, previousCandle: prev, m3: series, tick: 1))
        #expect(partial.open == 11)
        #expect(partial.close == 12)
        #expect(partial.datetime == crossLunch.datetime)
        #expect(partial.endGlobalIndex == 1)

        // 跨夜 60m：前驱 13:06(end=3)，本根收盘 ts(2, 9, 36)(end=5)，在 tick=4(09:33) 只收 m3[4]
        let prev60 = Self.agg(period: .m60, datetime: ts(1, 13, 6), endGlobalIndex: 3)
        let crossDay60 = Self.agg(period: .m60, datetime: ts(2, 9, 36), endGlobalIndex: 5)
        let partialDay = try #require(PartialAggregateCandle.synthesize(original: crossDay60, previousCandle: prev60, m3: series, tick: 4))
        #expect(partialDay.open == 14)
        #expect(partialDay.high == 24)
        #expect(partialDay.datetime == crossDay60.datetime)
        #expect(partialDay.endGlobalIndex == 4)
    }

    @Test("V8 容损: 收盘标签与声明 endGlobalIndex 矛盾或 rawStart > tick 时 fail-close 退回单根 m3[tick]")
    func inconsistentCloseLabelFailClosesToM3Tick() throws {
        let series = Self.m3(10)
        // 1) original.datetime < m3[endGlobalIndex].datetime（晚标或早标错位）
        let badEarlier = Self.agg(period: .m60, datetime: 2 * 180, endGlobalIndex: 5)
        let s1 = try #require(PartialAggregateCandle.synthesize(original: badEarlier, previousCandle: nil, m3: series, tick: 3))
        #expect(s1.open == 3 && s1.close == 3.5 && s1.datetime == 3 * 180 && s1.endGlobalIndex == 3)

        // 2) original.datetime >= m3[endGlobalIndex + 1].datetime（落入下一 m3 区间）
        let badLater = Self.agg(period: .m60, datetime: 6 * 180, endGlobalIndex: 5)
        let s2 = try #require(PartialAggregateCandle.synthesize(original: badLater, previousCandle: nil, m3: series, tick: 3))
        #expect(s2.open == 3 && s2.close == 3.5 && s2.datetime == 3 * 180 && s2.endGlobalIndex == 3)

        // 3) rawStart > tick（前驱已超过 tick，尚未开始的闭合桶 → 返 nil）
        let futurePrev = Self.agg(period: .m15, datetime: 6 * 180, endGlobalIndex: 6)
        let validFuture = Self.agg(period: .m15, datetime: 8 * 180, endGlobalIndex: 8)
        #expect(PartialAggregateCandle.synthesize(original: validFuture, previousCandle: futurePrev, m3: series, tick: 3) == nil)

        // 4) 未开始的日历桶（original.datetime > atomic[tick].datetime → 返 nil，不 clamp 到 m3[tick]）
        let futureDaily = Self.agg(period: .daily, datetime: 5 * 180, endGlobalIndex: 5)
        #expect(PartialAggregateCandle.synthesize(original: futureDaily, previousCandle: nil, m3: series, tick: 3) == nil)
    }

    @Test("v3 atomic 门控与异常输入保护：nil/empty/越界/未揭示原子根返 nil，非有限指标净化，1m 聚合 5m 无前窥")
    func atomicNilGatesAndOneMinuteAggregation() throws {
        let agg = Self.agg(period: .m5, datetime: 4 * 60, endGlobalIndex: 4)
        #expect(PartialAggregateCandle.synthesize(original: agg, atomic: nil, tick: 0) == nil)
        #expect(PartialAggregateCandle.synthesize(original: agg, atomic: [], tick: 0) == nil)

        let m1: [KLineCandle] = (0..<5).map { (i: Int) -> KLineCandle in
            let highVal: Double = (i == 4) ? 999.0 : Double(11 + i)
            let closeVal: Double = 10.5 + Double(i)
            return KLineCandle(
                period: .m1,
                datetime: Int64(i) * 60,
                open: Double(10 + i),
                high: highVal,
                low: Double(9 + i),
                close: closeVal,
                volume: 100,
                amount: .nan,
                ma66: .infinity,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
        #expect(PartialAggregateCandle.synthesize(original: agg, atomic: m1, tick: -1) == nil)
        #expect(PartialAggregateCandle.synthesize(original: agg, atomic: m1, tick: 5) == nil)

        let badEnd = Self.agg(period: .m5, datetime: 4 * 60, endGlobalIndex: -1)
        #expect(PartialAggregateCandle.synthesize(original: badEnd, atomic: m1, tick: 2) == nil)

        // Unrevealed atomic bar itself must not leak when endGlobalIndex > tick
        #expect(PartialAggregateCandle.synthesize(original: m1[4], atomic: m1, tick: 2) == nil)
        let revealedAtomic = try #require(PartialAggregateCandle.synthesize(original: m1[2], atomic: m1, tick: 2))
        #expect(revealedAtomic.amount == nil && revealedAtomic.ma66 == nil)

        // Partial 5m built only from m1[0...2] excludes m1[4]'s future high 999
        let partial5m = try #require(PartialAggregateCandle.synthesize(original: agg, previousCandle: nil, atomic: m1, tick: 2))
        #expect(partial5m.period == .m5)
        #expect(partial5m.open == 10)
        #expect(partial5m.high == 13)
        #expect(partial5m.low == 9)
        #expect(partial5m.close == 12.5)
        #expect(partial5m.volume == 300)
        #expect(partial5m.endGlobalIndex == 2)
    }
}
