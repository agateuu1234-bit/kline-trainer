// ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift
// Spec: docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md §4.5.2 (V9)
// 平台无关纯逻辑：coverageEnd↔offset 跨周期换算的红绿覆盖（host 直跑）。
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("PanLinkage routing")
struct PanLinkageTests {
    static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    static let rawVisible = 80

    private static func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
        var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        return Int64(TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps)!.timeIntervalSince1970)
    }

    private func m3Series(_ count: Int, startDT: Int64 = 1_700_000_000) -> [KLineCandle] {
        (0..<count).map { i in
            KLineCandle(period: .m3, datetime: startDT + Int64(i) * 180,
                        open: 10, high: 11, low: 9, close: 10, volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: i, endGlobalIndex: i)
        }
    }

    private func closeAggSeries(period: Period, from m3: [KLineCandle], groupSize: Int) -> [KLineCandle] {
        stride(from: groupSize - 1, to: m3.count, by: groupSize).map { end in
            KLineCandle(period: period, datetime: m3[end].datetime,
                        open: 10, high: 11, low: 9, close: 10, volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: nil, endGlobalIndex: end)
        }
    }

    // MARK: - 同周期 round-trip

    @Test("同周期 round-trip：offset → coverageEnd → offset 还原（whole-candle 粒度）")
    func sameRoundTrip() throws {
        let c = m3Series(200)
        let tick = 150
        let step = RenderStateBuilder.candleStep(mainFrameWidth: Self.bounds.width, targetVisibleCount: Self.rawVisible)
        let offset = 30 * step
        let cov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: offset, candles: c, m3: c, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        let back = PanLinkage.followerOffset(
            targetCoverageEnd: cov, candles: c, m3: c, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        )
        #expect(abs(back - offset) < 1e-6)
    }

    // MARK: - offset=0 对齐

    @Test("offset=0 → 右缘 coverageEnd == 当前 candle coverageEnd；followerOffset 还原 0")
    func zeroAligns() throws {
        let c = m3Series(200)
        let tick = 150
        let curIdx = RenderStateBuilder.currentCandleIndex(candles: c, tick: tick, m3: c)
        let cov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: 0, candles: c, m3: c, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        #expect(cov == TrainingSetPeriodSemantics.coverageEnd(candle: c[curIdx], m3: c))
        let off = PanLinkage.followerOffset(
            targetCoverageEnd: cov, candles: c, m3: c, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        )
        #expect(off == 0)
    }

    // MARK: - 跨周期

    @Test("跨周期：follower offset 使其右缘 coverageEnd ≥ leader 右缘（候选粒度内）")
    func crossPeriodReprojects() throws {
        let upper = m3Series(800)
        let lower = closeAggSeries(period: .m15, from: upper, groupSize: 4)
        let tick = 400
        let leaderCov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: 250, candles: upper, m3: upper, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        let fOff = PanLinkage.followerOffset(
            targetCoverageEnd: leaderCov, candles: lower, m3: upper, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        )
        let fCov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: fOff, candles: lower, m3: upper, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        #expect(fCov >= leaderCov)
        #expect(fCov - leaderCov < 4 * 180)
        #expect(fOff > 0)
    }

    // MARK: - clamp 两端

    @Test("M1：targetCoverageEnd 落 follower 当前右缘 → wholeShift=0 → clamp 0")
    func clampNewEnd() {
        let m3 = m3Series(800)
        let lower = closeAggSeries(period: .m15, from: m3, groupSize: 4)
        let off = PanLinkage.followerOffset(
            targetCoverageEnd: m3[399].datetime, candles: lower, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 399
        )
        #expect(off == 0)
    }

    @Test("M1：targetCoverageEnd 远早于可见 → clamp maxOffset")
    func clampOldEnd() {
        let m3 = m3Series(800)
        let lower = closeAggSeries(period: .m15, from: m3, groupSize: 4)
        let curIdx = RenderStateBuilder.currentCandleIndex(candles: lower, tick: 399, m3: m3)
        let ob = RenderStateBuilder.offsetBounds(
            mainFrameWidth: 800, rawVisible: Self.rawVisible, candleCount: lower.count, currentIdx: curIdx
        )
        #expect(ob.maxOffset > 0)
        let off = PanLinkage.followerOffset(
            targetCoverageEnd: m3[3].datetime, candles: lower, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 399
        )
        #expect(off == ob.maxOffset)
    }

    // MARK: - FP 非整除 step

    @Test("FP：非整除 step（1000/21）round-trip 不漂")
    func fpNonDivisible() throws {
        let c = m3Series(120)
        let w = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let cov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: 200, candles: c, m3: c, rawVisible: 21, bounds: w, tick: 100
        ))
        let back = PanLinkage.followerOffset(
            targetCoverageEnd: cov, candles: c, m3: c, rawVisible: 21, bounds: w, tick: 100
        )
        #expect(abs(back - 200) < 1000.0 / 21.0 + 1e-6)
    }

    // MARK: - 退化

    @Test("空 candles → rightEdgeCoverageEnd nil / followerOffset 0（不 crash）")
    func emptyDegenerate() {
        #expect(PanLinkage.rightEdgeCoverageEnd(offset: 100, candles: [], m3: [], rawVisible: 80, bounds: Self.bounds, tick: 10) == nil)
        #expect(PanLinkage.followerOffset(targetCoverageEnd: 100, candles: [], m3: [], rawVisible: 80, bounds: Self.bounds, tick: 10) == 0)
    }

    // MARK: - V9 新增覆盖语义边界

    @Test("V9: 大量 0 桶轴前历史同周期 round-trip 精确还原、跨月日历覆盖不塌缩")
    func preAxisZeroBucketRoundTripDoesNotCollapse() throws {
        let m3 = m3Series(120, startDT: Self.ts(2026, 3, 2, 9, 33))
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let baseMonth = Date(timeIntervalSince1970: TimeInterval(Self.ts(2026, 3, 1)))
        // 90 根轴前历史月线（2018-09..2026-02，endGlobalIndex 全为 0）+ 1 根在轴月线（2026-03）
        var months: [KLineCandle] = (-90..<0).map { offset in
            let dt = Int64(cal.date(byAdding: .month, value: offset, to: baseMonth)!.timeIntervalSince1970)
            return KLineCandle(period: .monthly, datetime: dt, open: 10, high: 11, low: 9, close: 10,
                               volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                               macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 0)
        }
        months.append(KLineCandle(period: .monthly, datetime: Self.ts(2026, 3, 1), open: 10, high: 11, low: 9, close: 10,
                                  volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                                  macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 119))
        // 向左拖 5 个整根进轴前历史（5 * step），月线右缘落在某个 0 桶老历史月上
        let step = RenderStateBuilder.candleStep(mainFrameWidth: Self.bounds.width, targetVisibleCount: Self.rawVisible)
        let offset: CGFloat = 5 * step
        let cov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: offset, candles: months, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 60
        ))
        // 必须精确区分各轴前月份的 periodEnd（不会因 endGlobalIndex==0 塌缩到同一天）
        let back = PanLinkage.followerOffset(
            targetCoverageEnd: cov, candles: months, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 60
        )
        #expect(abs(back - offset) < 1e-6)
    }

    @Test("V9: 15m → 60m >= 下界非对齐点与超边界夹取（未来 clamp 0、早于最老 clamp maxOffset）")
    func m15ToM60LowerBoundAndOutOfBoundsClamp() throws {
        let m3 = m3Series(1600)
        let m15 = closeAggSeries(period: .m15, from: m3, groupSize: 2)
        let m60 = closeAggSeries(period: .m60, from: m3, groupSize: 8)
        let tick = 1599
        // m15 拖 5 根（50pt）→ 右缘落在一根 60m 中途，followerOffset 用 >= 找到包含它的 60m
        let leaderCov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: 50, candles: m15, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        let fOff = PanLinkage.followerOffset(
            targetCoverageEnd: leaderCov, candles: m60, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        )
        let fCov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: fOff, candles: m60, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ))
        #expect(fOff > 0)
        #expect(fCov >= leaderCov)
        #expect(fCov - leaderCov < 8 * 180)
        // 超未来 clamp 0
        #expect(PanLinkage.followerOffset(
            targetCoverageEnd: m3[tick].datetime + 86_400, candles: m15, m3: m3,
            rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ) == 0)
        // 早于最老 clamp maxOffset
        let ob = RenderStateBuilder.offsetBounds(
            mainFrameWidth: 800, rawVisible: Self.rawVisible, candleCount: m15.count,
            currentIdx: RenderStateBuilder.currentCandleIndex(candles: m15, tick: tick, m3: m3)
        )
        #expect(PanLinkage.followerOffset(
            targetCoverageEnd: 0, candles: m15, m3: m3,
            rawVisible: Self.rawVisible, bounds: Self.bounds, tick: tick
        ) == ob.maxOffset)
    }

    @Test("V9: 周洞处停留洞前周线 w0、leader 尚未开盘时返回 nil（不退化 epoch 0）")
    func weeklyHoleAlignsW0AndUnstartedLeaderReturnsNil() throws {
        let m3 = [
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 2, 9, 33), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 9, 9, 33), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 1, endGlobalIndex: 1),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 16, 9, 33), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 2, endGlobalIndex: 2),
        ]
        let weeklyWithHole = [
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 2), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 0),
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 16), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 2),
        ]
        // tick=1 落入 3/9 周洞 → rightEdgeCoverageEnd 停在 w0(3/2) 的 coverageEnd（= m3[0].datetime）
        let holeCov = try #require(PanLinkage.rightEdgeCoverageEnd(
            offset: 0, candles: weeklyWithHole, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 1
        ))
        #expect(holeCov == m3[0].datetime)

        // leader 只含未来日线（tick=0 在 3/2，尚未覆盖）→ 必返 nil，绝不返 epoch 0
        let futureDaily = [
            KLineCandle(period: .daily, datetime: Self.ts(2026, 3, 16), open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 2),
        ]
        #expect(PanLinkage.rightEdgeCoverageEnd(
            offset: 0, candles: futureDaily, m3: m3, rawVisible: Self.rawVisible, bounds: Self.bounds, tick: 0
        ) == nil)
    }
}
