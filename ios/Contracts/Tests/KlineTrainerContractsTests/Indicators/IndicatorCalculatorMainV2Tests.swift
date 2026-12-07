import Testing
import Foundation
@testable import KlineTrainerContracts

private func makeCandle(
    _ index: Int,
    period: Period = .m3,
    datetime: Int64? = nil,
    open: Double = 10,
    high: Double = 11,
    low: Double = 9,
    close: Double = 10,
    volume: Int64 = 100
) -> KLineCandle {
    KLineCandle(
        period: period,
        datetime: datetime ?? Int64(index) * 180,
        open: open,
        high: high,
        low: low,
        close: close,
        volume: volume,
        amount: nil,
        ma66: nil,
        bollUpper: nil,
        bollMid: nil,
        bollLower: nil,
        macdDiff: nil,
        macdDea: nil,
        macdBar: nil,
        globalIndex: index,
        endGlobalIndex: index
    )
}

@Suite("IndicatorCalculator 主图新增 10 指标精确公式与边界测试")
struct IndicatorCalculatorMainV2Tests {

    @Test("WMA(3)、TEMA(3)、HMA(4)、BBI(2,3,4,6) 手算数值精确匹配")
    func movingAverageVariantsAccuracy() {
        let closes = [10.0, 12.0, 14.0, 16.0, 18.0, 20.0, 22.0, 30.0]
        let bars = closes.enumerated().map { makeCandle($0.offset, close: $0.element) }

        // WMA(3): [nil, nil, 76/6, 88/6, 100/6, ...]
        let wma3 = IndicatorCalculator.wma(bars[...], period: 3)
        #expect(wma3[0] == nil && wma3[1] == nil)
        #expect(abs((wma3[2] ?? 0) - 76.0 / 6.0) < 1e-9)
        #expect(abs((wma3[3] ?? 0) - 88.0 / 6.0) < 1e-9)
        #expect(abs((wma3[4] ?? 0) - 100.0 / 6.0) < 1e-9)

        // TEMA(3): warmup to index 5, index 6 = 22.0 (linear), index 7 = 29.25
        let tema3 = IndicatorCalculator.tema(bars[...], period: 3)
        #expect(tema3[5] == nil)
        #expect(abs((tema3[6] ?? 0) - 22.0) < 1e-9)
        #expect(abs((tema3[7] ?? 0) - 29.25) < 1e-9)

        // HMA(4): [10, 12, 14, 16, 18, 22] -> index 3 nil, index 4 = 18.0, index 5 = 21.244444444444444
        let hmaBars = [10.0, 12.0, 14.0, 16.0, 18.0, 22.0].enumerated().map { makeCandle($0.offset, close: $0.element) }
        let hma4 = IndicatorCalculator.hma(hmaBars[...], period: 4)
        #expect(hma4[3] == nil)
        #expect(abs((hma4[4] ?? 0) - 18.0) < 1e-9)
        #expect(abs((hma4[5] ?? 0) - 63.73333333333333 / 3.0) < 1e-9)
        // HMA(1) degenerates to finite closes
        #expect(IndicatorCalculator.hma(hmaBars[...], period: 1) == [10.0, 12.0, 14.0, 16.0, 18.0, 22.0])

        // BBI(2,3,4,6) on [10,12,14,16,18,20] -> index 4 nil, index 5 = (19+18+17+15)/4 = 17.25
        let bbi = IndicatorCalculator.bbi(bars[0..<6], params: BBIConfig(isEnabled: true, p1: 2, p2: 3, p3: 4, p4: 6))
        #expect(bbi.values[4] == nil)
        #expect(abs((bbi.values[5] ?? 0) - 17.25) < 1e-9)
    }

    @Test("DC(3)、KC(3,3,2.0)、ENV(3,5.0,SMA/EMA) 三轨手算验证")
    func channelBandsAccuracy() {
        let dcBars = [
            makeCandle(0, high: 12, low: 9, close: 10),
            makeCandle(1, high: 15, low: 10, close: 12),
            makeCandle(2, high: 14, low: 8, close: 11),
            makeCandle(3, high: 13, low: 11, close: 12),
            makeCandle(4, high: 16, low: 12, close: 15)
        ]
        let dc = IndicatorCalculator.dc(dcBars[...], params: DCConfig(isEnabled: true, period: 3))
        #expect(dc.upper[1] == nil && dc.mid[1] == nil && dc.lower[1] == nil)
        #expect(abs((dc.upper[2] ?? 0) - 15.0) < 1e-9)
        #expect(abs((dc.lower[2] ?? 0) - 8.0) < 1e-9)
        #expect(abs((dc.mid[2] ?? 0) - 11.5) < 1e-9)
        #expect(abs((dc.upper[4] ?? 0) - 16.0) < 1e-9)
        #expect(abs((dc.lower[4] ?? 0) - 8.0) < 1e-9)
        #expect(abs((dc.mid[4] ?? 0) - 12.0) < 1e-9)

        let kcBars = [
            makeCandle(0, open: 10, high: 12, low: 8, close: 10),
            makeCandle(1, open: 12, high: 14, low: 10, close: 12),
            makeCandle(2, open: 14, high: 16, low: 12, close: 14),
            makeCandle(3, open: 16, high: 20, low: 14, close: 16)
        ]
        let kc = IndicatorCalculator.kc(kcBars[...], params: KCConfig(isEnabled: true, emaPeriod: 3, atrPeriod: 3, multiplier: 2.0))
        #expect(kc.mid[1] == nil && kc.upper[1] == nil && kc.lower[1] == nil)
        #expect(abs((kc.mid[2] ?? 0) - 12.0) < 1e-9)
        #expect(abs((kc.upper[2] ?? 0) - 20.0) < 1e-9)
        #expect(abs((kc.lower[2] ?? 0) - 4.0) < 1e-9)
        #expect(abs((kc.mid[3] ?? 0) - 14.0) < 1e-9)
        #expect(abs((kc.upper[3] ?? 0) - (14.0 + 28.0 / 3.0)) < 1e-9)
        #expect(abs((kc.lower[3] ?? 0) - (14.0 - 28.0 / 3.0)) < 1e-9)

        let envSMABars = [10.0, 12.0, 14.0, 16.0].enumerated().map { makeCandle($0.offset, close: $0.element) }
        let envSMA = IndicatorCalculator.env(envSMABars[...], params: ENVConfig(isEnabled: true, period: 3, shiftPercent: 5.0, useEMA: false))
        #expect(envSMA.mid[1] == nil)
        #expect(abs((envSMA.mid[2] ?? 0) - 12.0) < 1e-9)
        #expect(abs((envSMA.upper[2] ?? 0) - 12.6) < 1e-9)
        #expect(abs((envSMA.lower[2] ?? 0) - 11.4) < 1e-9)

        let envEMABars = [10.0, 10.0, 10.0, 14.0].enumerated().map { makeCandle($0.offset, close: $0.element) }
        let envEMA = IndicatorCalculator.env(envEMABars[...], params: ENVConfig(isEnabled: true, period: 3, shiftPercent: 5.0, useEMA: true))
        #expect(abs((envEMA.mid[3] ?? 0) - 12.0) < 1e-9)
        #expect(abs((envEMA.upper[3] ?? 0) - 12.6) < 1e-9)
        #expect(abs((envEMA.lower[3] ?? 0) - 11.4) < 1e-9)
    }

    @Test("SuperTrend(3,2.0) 粘滞轨约束与多空方向切换精确验证")
    func superTrendStickyBandsAndFlips() {
        let bars = [
            makeCandle(0, high: 12, low: 8, close: 10),
            makeCandle(1, high: 14, low: 10, close: 12),
            makeCandle(2, high: 16, low: 12, close: 15),
            makeCandle(3, high: 14, low: 10, close: 11),
            makeCandle(4, high: 10, low: 4, close: 5),
            makeCandle(5, high: 20, low: 12, close: 19)
        ]
        let st = IndicatorCalculator.superTrend(bars[...], params: SuperTrendConfig(isEnabled: true, atrPeriod: 3, multiplier: 2.0))
        #expect(st.values[0] == nil && st.values[1] == nil)
        #expect(st.isBullish[2] == true)
        #expect(abs((st.values[2] ?? 0) - 6.0) < 1e-9)
        // idx 3: finalLower sticky at 6.0 even though basicLower = 3.333
        #expect(st.isBullish[3] == true)
        #expect(abs((st.values[3] ?? 0) - 6.0) < 1e-9)
        // idx 4: close=5 < 6.0 flips bearish, value = finalUpper = 157/9
        #expect(st.isBullish[4] == false)
        #expect(abs((st.values[4] ?? 0) - 157.0 / 9.0) < 1e-9)
        // idx 5: close=19 > 157/9 flips bullish, value = basicLower = -26/27
        #expect(st.isBullish[5] == true)
        #expect(abs((st.values[5] ?? 0) - (-26.0 / 27.0)) < 1e-9)
    }

    @Test("SAR 平盘起手多头、i==1 钳制、反转切换与脏蜡烛安全")
    func sarFlatTieClampReversalAndDirtySafety() {
        // 平盘 close[1] == close[0] 判多头，且 SAR[1] = min(SAR_raw, low[0])
        let tieBars = [
            makeCandle(0, high: 12, low: 9, close: 10),
            makeCandle(1, high: 15, low: 10, close: 10)
        ]
        let tieSAR = IndicatorCalculator.sar(tieBars[...], params: SARConfig(isEnabled: true, afStep: 0.02, afMax: 0.20))
        #expect(tieSAR.points[0].value == nil)
        #expect(tieSAR.points[1].isBullish == true)
        #expect(abs((tieSAR.points[1].value ?? 0) - 9.0) < 1e-9)

        // 当 high[1] < low[0] 且平盘时，min(SAR_raw, low[0]) 取 SAR_raw=14.96，低点 11 <= 14.96 触发空头反转 SAR=13.0
        let gapTieBars = [
            makeCandle(0, high: 20, low: 15, close: 16),
            makeCandle(1, high: 13, low: 11, close: 16)
        ]
        let gapSAR = IndicatorCalculator.sar(gapTieBars[...], params: SARConfig(isEnabled: true, afStep: 0.02, afMax: 0.20))
        #expect(gapSAR.points[1].isBullish == false)
        #expect(abs((gapSAR.points[1].value ?? 0) - 13.0) < 1e-9)

        // 空头起手并在 high[i] >= SAR_i 时反转为多头
        let bearToBullBars = [
            makeCandle(0, high: 20, low: 18, close: 19),
            makeCandle(1, high: 18, low: 16, close: 17),
            makeCandle(2, high: 21, low: 17, close: 20)
        ]
        let bearSAR = IndicatorCalculator.sar(bearToBullBars[...], params: SARConfig(isEnabled: true, afStep: 0.02, afMax: 0.20))
        #expect(bearSAR.points[1].isBullish == false && abs((bearSAR.points[1].value ?? 0) - 20.0) < 1e-9)
        #expect(bearSAR.points[2].isBullish == true && abs((bearSAR.points[2].value ?? 0) - 16.0) < 1e-9)

        // 多头推进并在 low[i] <= SAR_i 时反转为空头
        let revBars = [
            makeCandle(0, high: 12, low: 10, close: 11),
            makeCandle(1, high: 14, low: 11, close: 13),
            makeCandle(2, high: 16, low: 12, close: 15),
            makeCandle(3, high: 15, low: 9, close: 9.5)
        ]
        let revSAR = IndicatorCalculator.sar(revBars[...], params: SARConfig(isEnabled: true, afStep: 0.02, afMax: 0.20))
        #expect(revSAR.points[1].isBullish == true && abs((revSAR.points[1].value ?? 0) - 10.0) < 1e-9)
        #expect(revSAR.points[2].isBullish == true && abs((revSAR.points[2].value ?? 0) - 10.0) < 1e-9)
        #expect(revSAR.points[3].isBullish == false && abs((revSAR.points[3].value ?? 0) - 16.0) < 1e-9)

        // 脏 NaN 与 high < low 倒挂蜡烛防护
        let dirtyBars = [
            makeCandle(0, high: 12, low: 10, close: 11),
            makeCandle(1, high: 9, low: 14, close: 12), // high < low
            makeCandle(2, high: .nan, low: .infinity, close: .nan),
            makeCandle(3, high: 15, low: 11, close: 14),
            makeCandle(4, high: 17, low: 13, close: 16)
        ]
        let dirtySAR = IndicatorCalculator.sar(dirtyBars[...], params: .default)
        #expect(dirtySAR.points[2].value == nil)
        #expect(dirtySAR.points.allSatisfy { $0.value == nil || $0.value!.isFinite })
    }

    @Test("VWAP 日内跨 Asia/Shanghai 零点重置、日线退化滚动、零成交量防护与半根增量因果性")
    func vwapSessionResetRollingZeroVolumeAndOverride() throws {
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let d1a = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: 23, minute: 54)))
        let d1b = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: 23, minute: 57)))
        let d2a = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 16, hour: 0, minute: 0)))

        let m3Bars = [
            makeCandle(0, period: .m3, datetime: Int64(d1a.timeIntervalSince1970), high: 12, low: 9, close: 9, volume: 100),
            makeCandle(1, period: .m3, datetime: Int64(d1b.timeIntervalSince1970), high: 15, low: 12, close: 12, volume: 300),
            makeCandle(2, period: .m3, datetime: Int64(d2a.timeIntervalSince1970), high: 22, low: 19, close: 19, volume: 200)
        ]
        let sessionVWAP = IndicatorCalculator.vwap(m3Bars[...], params: VWAPConfig(isEnabled: true, mode: .sessionDaily, rollingPeriod: 2))
        #expect(abs((sessionVWAP.values[0] ?? 0) - 10.0) < 1e-9)
        #expect(abs((sessionVWAP.values[1] ?? 0) - 12.25) < 1e-9)
        // 跨上海零点后重置为当日典型价 20.0
        #expect(abs((sessionVWAP.values[2] ?? 0) - 20.0) < 1e-9)

        // 日线即使 mode == .sessionDaily 也退化为滚动 rollingPeriod=2
        let day1 = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: 0, minute: 0)))
        let day2 = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 16, hour: 0, minute: 0)))
        let day3 = try #require(cal.date(from: DateComponents(year: 2025, month: 1, day: 17, hour: 0, minute: 0)))
        let dailyBars = [
            makeCandle(0, period: .daily, datetime: Int64(day1.timeIntervalSince1970), high: 12, low: 9, close: 9, volume: 100),
            makeCandle(1, period: .daily, datetime: Int64(day2.timeIntervalSince1970), high: 15, low: 12, close: 12, volume: 300),
            makeCandle(2, period: .daily, datetime: Int64(day3.timeIntervalSince1970), high: 22, low: 19, close: 19, volume: 200)
        ]
        let dailyVWAP = IndicatorCalculator.vwap(dailyBars[...], params: VWAPConfig(isEnabled: true, mode: .sessionDaily, rollingPeriod: 2))
        #expect(dailyVWAP.values[0] == nil)
        #expect(abs((dailyVWAP.values[1] ?? 0) - 12.25) < 1e-9)
        let dailyActual2: Double = dailyVWAP.values[2] ?? 0
        let dailyExpected2: Double = (13.0 * 300.0 + 20.0 * 200.0) / 500.0
        #expect(abs(dailyActual2 - dailyExpected2) < 1e-9)

        // 零成交量窗口返回 nil，不除零
        let zeroVol = [
            makeCandle(0, period: .m3, datetime: Int64(d1a.timeIntervalSince1970), high: 12, low: 9, close: 10, volume: 0),
            makeCandle(1, period: .m3, datetime: Int64(d1b.timeIntervalSince1970), high: 13, low: 10, close: 11, volume: 0)
        ]
        let zeroSession = IndicatorCalculator.vwap(zeroVol[...], params: VWAPConfig(isEnabled: true, mode: .sessionDaily, rollingPeriod: 2))
        let zeroRolling = IndicatorCalculator.vwap(zeroVol[...], params: VWAPConfig(isEnabled: true, mode: .rolling, rollingPeriod: 2))
        #expect(zeroSession.values == [nil, nil])
        #expect(zeroRolling.values == [nil, nil])

        // lastCandleOverride 因果性验证（全 10 个主图新增指标 + computeAll）
        let overrideBar = makeCandle(2, period: .m3, datetime: Int64(d2a.timeIntervalSince1970), high: 30, low: 24, close: 27, volume: 500)
        let fullBars = Array(m3Bars.dropLast()) + [overrideBar]
        var cfg = ChartIndicatorConfig.default
        cfg.main.wmaLines[0].isEnabled = true
        cfg.main.wmaLines[0].period = 2
        cfg.main.temaLines[0].isEnabled = true
        cfg.main.temaLines[0].period = 2
        cfg.main.hmaLines[0].isEnabled = true
        cfg.main.hmaLines[0].period = 2
        cfg.main.bbi = BBIConfig(isEnabled: true, p1: 1, p2: 2, p3: 2, p4: 3)
        cfg.main.sar.isEnabled = true
        cfg.main.superTrend = SuperTrendConfig(isEnabled: true, atrPeriod: 2, multiplier: 2.0)
        cfg.main.kc = KCConfig(isEnabled: true, emaPeriod: 2, atrPeriod: 2, multiplier: 2.0)
        cfg.main.dc = DCConfig(isEnabled: true, period: 2)
        cfg.main.env = ENVConfig(isEnabled: true, period: 2, shiftPercent: 5.0, useEMA: false)
        cfg.main.vwap = VWAPConfig(isEnabled: true, mode: .sessionDaily, rollingPeriod: 2)

        let snapOverride = IndicatorCalculator.computeAll(m3Bars[...], config: cfg, lastCandleOverride: overrideBar)
        let snapFull = IndicatorCalculator.computeAll(fullBars[...], config: cfg)
        let snapOriginal = IndicatorCalculator.computeAll(m3Bars[...], config: cfg)
        #expect(snapOverride == snapFull)
        #expect(snapOverride.vwap?.values.dropLast().elementsEqual(snapOriginal.vwap?.values.dropLast() ?? []) == true)
        #expect(snapOverride.vwap?.values.last != snapOriginal.vwap?.values.last)
        #expect(snapOverride.mainWMA.count == 1 && snapOverride.mainTEMA.count == 1 && snapOverride.mainHMA.count == 1)
        #expect(snapOverride.bbi != nil && snapOverride.sar != nil && snapOverride.superTrend != nil)
        #expect(snapOverride.kc != nil && snapOverride.dc != nil && snapOverride.env != nil && snapOverride.vwap != nil)

        // nakedMode 屏蔽全部主图叠加输出
        cfg.main.nakedMode = true
        let nakedSnap = IndicatorCalculator.computeAll(m3Bars[...], config: cfg)
        #expect(nakedSnap.mainWMA.isEmpty && nakedSnap.mainTEMA.isEmpty && nakedSnap.mainHMA.isEmpty)
        #expect(nakedSnap.bbi == nil && nakedSnap.sar == nil && nakedSnap.superTrend == nil)
        #expect(nakedSnap.kc == nil && nakedSnap.dc == nil && nakedSnap.env == nil && nakedSnap.vwap == nil)

        // 保留 5 参便利构造向后兼容
        let compat = PanelIndicatorSnapshot(mainMA: [], mainEMA: [], boll: nil, subChart1: nil, subChart2: nil)
        #expect(compat == .empty)
    }

    @Test("VWAP 同日单根溢出贡献不污染当日后续有效 K 线累积")
    func vwapOverflowBarDoesNotPoisonRestOfShanghaiDay() throws {
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let t0 = try #require(cal.date(from: DateComponents(year: 2025, month: 2, day: 10, hour: 9, minute: 33)))
        let t1 = try #require(cal.date(from: DateComponents(year: 2025, month: 2, day: 10, hour: 9, minute: 36)))
        let t2 = try #require(cal.date(from: DateComponents(year: 2025, month: 2, day: 10, hour: 9, minute: 39)))

        let bars = [
            makeCandle(0, period: .m3, datetime: Int64(t0.timeIntervalSince1970), high: 12, low: 9, close: 9, volume: 100),
            makeCandle(1, period: .m3, datetime: Int64(t1.timeIntervalSince1970), high: 1e307, low: 1e307, close: 1e307, volume: 1000),
            makeCandle(2, period: .m3, datetime: Int64(t2.timeIntervalSince1970), high: 22, low: 19, close: 19, volume: 100)
        ]
        let vwap = IndicatorCalculator.vwap(bars[...], params: VWAPConfig(isEnabled: true, mode: .sessionDaily, rollingPeriod: 2))
        #expect(vwap.values[0].map(\.isFinite) == true)
        #expect(abs((vwap.values[0] ?? 0) - 10.0) < 1e-9)
        #expect(vwap.values[1] == nil)
        #expect(vwap.values[2].map(\.isFinite) == true)
        #expect(abs((vwap.values[2] ?? 0) - 15.0) < 1e-9)

        let rolling = IndicatorCalculator.vwap(bars[...], params: VWAPConfig(isEnabled: true, mode: .rolling, rollingPeriod: 2))
        #expect(rolling.values[0] == nil)
        #expect(rolling.values[1] == nil)
        #expect(rolling.values[2].map(\.isFinite) == true)
        #expect(abs((rolling.values[2] ?? 0) - 20.0) < 1e-9)
    }
}
