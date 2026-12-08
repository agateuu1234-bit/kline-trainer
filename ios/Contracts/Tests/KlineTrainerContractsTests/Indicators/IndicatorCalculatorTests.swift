import Testing
import Foundation
@testable import KlineTrainerContracts

private func candle(
    _ index: Int,
    open: Double = 10,
    high: Double = 11,
    low: Double = 9,
    close: Double = 10,
    volume: Int64 = 100
) -> KLineCandle {
    KLineCandle(
        period: .m3,
        datetime: Int64(index) * 180,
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

@Suite("IndicatorCalculator 技术指标公式与边界防护")
struct IndicatorCalculatorTests {

    @Test("空序列与单根暖机不足返回全 nil / 空数组")
    func emptyAndSingleCandle() {
        let empty: [KLineCandle] = []
        #expect(IndicatorCalculator.ma(empty[...], period: 5).isEmpty)
        #expect(IndicatorCalculator.ema(empty[...], period: 5).isEmpty)
        let emptyBoll = IndicatorCalculator.boll(empty[...], period: 20, multiplier: 2.0)
        #expect(emptyBoll.upper.isEmpty && emptyBoll.mid.isEmpty && emptyBoll.lower.isEmpty)
        let emptyMacd = IndicatorCalculator.macd(empty[...], params: .default)
        #expect(emptyMacd.dif.isEmpty && emptyMacd.dea.isEmpty && emptyMacd.bar.isEmpty)

        let one = [candle(0, close: 10)]
        #expect(IndicatorCalculator.ma(one[...], period: 5) == [nil])
        #expect(IndicatorCalculator.ma(one[...], period: 1) == [10])
        #expect(IndicatorCalculator.ema(one[...], period: 1) == [10])
        #expect(IndicatorCalculator.ema(one[...], period: 5) == [nil])
        #expect(IndicatorCalculator.boll(one[...], period: 20, multiplier: 2.0).mid == [nil])
        #expect(IndicatorCalculator.rsi(one[...], lines: [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0)])[0].values == [nil])
        #expect(IndicatorCalculator.atr(one[...], params: ATRParams(period: 14)).values == [nil])
    }

    @Test("MA 与 EMA 精确公式（含 SMA 起步与 alpha=2/(N+1)）")
    func maAndEmaAccuracy() {
        let closes = [10.0, 12.0, 14.0, 16.0, 18.0]
        let bars = closes.enumerated().map { candle($0.offset, close: $0.element) }

        let ma3 = IndicatorCalculator.ma(bars[...], period: 3)
        #expect(ma3.count == 5)
        #expect(ma3[0] == nil && ma3[1] == nil)
        #expect(abs((ma3[2] ?? 0) - 12.0) < 1e-9)
        #expect(abs((ma3[3] ?? 0) - 14.0) < 1e-9)
        #expect(abs((ma3[4] ?? 0) - 16.0) < 1e-9)

        let ema3 = IndicatorCalculator.ema(bars[...], period: 3)
        // alpha = 2 / 4 = 0.5; ema[2] = SMA(10,12,14) = 12; ema[3] = 0.5*16 + 0.5*12 = 14; ema[4] = 0.5*18 + 0.5*14 = 16
        #expect(ema3[0] == nil && ema3[1] == nil)
        #expect(abs((ema3[2] ?? 0) - 12.0) < 1e-9)
        #expect(abs((ema3[3] ?? 0) - 14.0) < 1e-9)
        #expect(abs((ema3[4] ?? 0) - 16.0) < 1e-9)

        let bars2 = [10.0, 10.0, 10.0, 14.0, 14.0].enumerated().map { candle($0.offset, close: $0.element) }
        let ema3b = IndicatorCalculator.ema(bars2[...], period: 3)
        #expect(abs((ema3b[2] ?? 0) - 10.0) < 1e-9)
        #expect(abs((ema3b[3] ?? 0) - 12.0) < 1e-9)
        #expect(abs((ema3b[4] ?? 0) - 13.0) < 1e-9)
    }

    @Test("BOLL 精确公式（ddof=0）与平盘零方差输出上下中轨相等")
    func bollAndFlatBand() {
        let flat = (0..<25).map { candle($0, high: 20, low: 20, close: 20) }
        let flatBoll = IndicatorCalculator.boll(flat[...], period: 20, multiplier: 2.0)
        #expect(flatBoll.mid[18] == nil)
        #expect(flatBoll.mid[19] == 20)
        #expect(flatBoll.upper[19] == 20)
        #expect(flatBoll.lower[19] == 20)

        let series = [10.0, 12.0, 14.0, 16.0].enumerated().map { candle($0.offset, close: $0.element) }
        let b2 = IndicatorCalculator.boll(series[...], period: 2, multiplier: 2.0)
        // [10, 12]: mean=11, std=1 -> upper=13, lower=9
        #expect(b2.mid[0] == nil)
        #expect(abs((b2.mid[1] ?? 0) - 11.0) < 1e-9)
        #expect(abs((b2.upper[1] ?? 0) - 13.0) < 1e-9)
        #expect(abs((b2.lower[1] ?? 0) - 9.0) < 1e-9)
    }

    @Test("MACD 统一标准 SMA 播种暖机：12/26/9 DIF 从 25、DEA/BAR 从 33")
    func macdStandardWarmup() {
        let bars = (0..<45).map { i in
            candle(i, close: 100.0 + Double(i) * 0.5 + sin(Double(i)) * 2.0)
        }
        let res = IndicatorCalculator.macd(bars[...], params: .default)
        #expect(res.dif[24] == nil)
        #expect(res.dif[25] != nil)
        #expect(res.dea[32] == nil)
        #expect(res.bar[32] == nil)
        #expect(res.dea[33] != nil)
        #expect(res.bar[33] != nil)
        if let dif = res.dif[35], let dea = res.dea[35], let bar = res.bar[35] {
            #expect(abs(bar - (dif - dea) * 2.0) < 1e-9)
        } else {
            Issue.record("index 35 MACD values expected non-nil")
        }
    }

    @Test("KDJ 与 WR 在高低同价平盘除零时返回安全中性值")
    func kdjAndWrZeroDivisionProtection() {
        let flat = (0..<15).map { candle($0, open: 50, high: 50, low: 50, close: 50) }
        let kdj = IndicatorCalculator.kdj(flat[...], params: .default)
        #expect(kdj.k[7] == nil)
        #expect(abs((kdj.k[8] ?? 0) - 50.0) < 1e-9)
        #expect(abs((kdj.d[8] ?? 0) - 50.0) < 1e-9)
        #expect(abs((kdj.j[8] ?? 0) - 50.0) < 1e-9)

        let wr = IndicatorCalculator.wr(flat[...], lines: [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0)])
        #expect(wr[0].values[4] == nil)
        #expect(abs((wr[0].values[5] ?? 0) - 50.0) < 1e-9)

        // 单调创新高序列 -> WR=(HHV-Close)/(HHV-LLV)*100 = 0
        let rising = (0..<12).map { i in
            candle(i, open: Double(10 + i), high: Double(11 + i), low: Double(9 + i), close: Double(11 + i))
        }
        let wrRise = IndicatorCalculator.wr(rising[...], lines: [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0)])
        #expect(abs((wrRise[0].values[5] ?? -999) - 0.0) < 1e-9)

        // 单调创新低序列 -> WR=(HHV-Close)/(HHV-LLV)*100 = 100
        let falling = (0..<12).map { i in
            candle(i, open: Double(100 - i), high: Double(101 - i), low: Double(99 - i), close: Double(99 - i))
        }
        let wrFall = IndicatorCalculator.wr(falling[...], lines: [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0)])
        #expect(abs((wrFall[0].values[5] ?? -999) - 100.0) < 1e-9)
    }

    @Test("RSI(单边涨=100/跌=0/平盘=50) 与 ATR(>=0) 与 OBV/VOL 零成交量防护")
    func rsiAtrObvAndVol() {
        let up = (0..<10).map { candle($0, close: 10.0 + Double($0)) }
        let down = (0..<10).map { candle($0, close: 30.0 - Double($0)) }
        let flat = (0..<10).map { candle($0, close: 10.0) }
        let line6 = [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0)]

        #expect(abs((IndicatorCalculator.rsi(up[...], lines: line6)[0].values[6] ?? -1) - 100.0) < 1e-9)
        #expect(abs((IndicatorCalculator.rsi(down[...], lines: line6)[0].values[6] ?? -1) - 0.0) < 1e-9)
        #expect(abs((IndicatorCalculator.rsi(flat[...], lines: line6)[0].values[6] ?? -1) - 50.0) < 1e-9)

        let bars = (0..<20).map { i in
            candle(i, open: 10, high: 12 + Double(i % 3), low: 8, close: 10 + Double(i % 4), volume: i % 2 == 0 ? 0 : 150)
        }
        let atr = IndicatorCalculator.atr(bars[...], params: ATRParams(period: 14))
        #expect(atr.values[12] == nil)
        #expect((atr.values[13] ?? -1) >= 0)

        let vol = IndicatorCalculator.vol(bars[...], params: .default)
        #expect(vol.volumes[0] == 0)
        #expect(vol.maLines.count == 2)
        #expect(vol.maLines[0].values[3] == nil)
        #expect(vol.maLines[0].values[4] != nil)

        let obv = IndicatorCalculator.obv(bars[...], params: OBVParams(maEnabled: true, maPeriod: 5))
        #expect(obv.values.count == 20)
        #expect(obv.values.allSatisfy { $0 != nil })
        #expect(obv.maValues?[3] == nil)
        #expect(obv.maValues?[4] != nil)
    }

    @Test("NaN/Inf 脏数值防护：输出不含 NaN 或 Inf")
    func nonFiniteValueGuard() {
        var dirty = (0..<30).map { candle($0, close: 10 + Double($0)) }
        dirty[15] = candle(15, open: .nan, high: .infinity, low: -.infinity, close: .nan, volume: 0)

        let snap = IndicatorCalculator.computeAll(dirty[...], config: .default)
        for series in snap.mainMA {
            #expect(series.values.allSatisfy { $0 == nil || $0!.isFinite })
        }
        if let boll = snap.boll {
            #expect(boll.upper.allSatisfy { $0 == nil || $0!.isFinite })
            #expect(boll.mid.allSatisfy { $0 == nil || $0!.isFinite })
            #expect(boll.lower.allSatisfy { $0 == nil || $0!.isFinite })
        }
        if case let .macd(macd) = snap.subChart2 {
            #expect(macd.dif.allSatisfy { $0 == nil || $0!.isFinite })
            #expect(macd.dea.allSatisfy { $0 == nil || $0!.isFinite })
            #expect(macd.bar.allSatisfy { $0 == nil || $0!.isFinite })
        } else {
            Issue.record("expected subChart2 macd")
        }
    }

    @Test("因果性 + lastCandleOverride 增量半根合成等价性")
    func causalLastCandleOverrideEquivalence() {
        let base: [KLineCandle] = (0..<40).map { i in
            candle(
                i,
                open: 20.0 + Double(i) * 0.2,
                high: 22.0 + Double(i) * 0.2,
                low: 19.0 + Double(i) * 0.2,
                close: 21.0 + Double(i) * 0.2,
                volume: 100 + Int64(i) * 5
            )
        }
        let staleTip = candle(40, open: 28, high: 29, low: 27, close: 28, volume: 100)
        let partialTip = candle(40, open: 28, high: 35, low: 27, close: 33, volume: 999)
        let raw = base + [staleTip]
        let full = base + [partialTip]

        var cfg = ChartIndicatorConfig.default
        cfg.main.emaLines[0].isEnabled = true
        cfg.subChart1 = .kdj
        cfg.subChart2 = .rsi

        let withOverride = IndicatorCalculator.computeAll(raw[...], config: cfg, lastCandleOverride: partialTip)
        let directFull = IndicatorCalculator.computeAll(full[...], config: cfg)

        #expect(withOverride == directFull)

        // 修改最后一根后，历史索引值保持不变（因果性）
        let updatedTip = candle(40, open: 28, high: 40, low: 25, close: 39, volume: 2000)
        let withUpdated = IndicatorCalculator.computeAll(raw[...], config: cfg, lastCandleOverride: updatedTip)
        #expect(Array(withUpdated.mainEMA[0].values.dropLast()) == Array(withOverride.mainEMA[0].values.dropLast()))
    }

    @Test("B2 收口：high < low 倒挂脏蜡烛将 RSV 与 WR 钳位到 [0, 100]")
    func invertedCandleClampsRSVAndWR() {
        let baseLowClose: [KLineCandle] = [
            candle(0, open: 10, high: 12, low: 9, close: 10),
            candle(1, open: 10, high: 11, low: 9, close: 10),
            candle(2, open: 8, high: 8, low: 10, close: 7) // high < low 且 close < range.low
        ]
        let line3 = [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 3, colorIndex: 0)]
        let wrLow = IndicatorCalculator.wr(baseLowClose[...], lines: line3)[0].values
        let kdjLow = IndicatorCalculator.kdj(baseLowClose[...], params: KDJParams(period: 3, kSmooth: 3, dSmooth: 3))
        #expect(wrLow[2] == 100.0)
        #expect(abs((kdjLow.k[2] ?? -1) - (2.0 / 3.0 * 50.0)) < 1e-9)

        let baseHighClose: [KLineCandle] = [
            candle(0, open: 10, high: 12, low: 9, close: 10),
            candle(1, open: 10, high: 11, low: 9, close: 10),
            candle(2, open: 14, high: 8, low: 10, close: 15) // high < low 且 close > range.high
        ]
        let wrHigh = IndicatorCalculator.wr(baseHighClose[...], lines: line3)[0].values
        let kdjHigh = IndicatorCalculator.kdj(baseHighClose[...], params: KDJParams(period: 3, kSmooth: 3, dSmooth: 3))
        #expect(wrHigh[2] == 0.0)
        let kdjHighActual: Double = kdjHigh.k[2] ?? -1
        let kdjHighExpected: Double = 2.0 / 3.0 * 50.0 + 100.0 / 3.0
        #expect(abs(kdjHighActual - kdjHighExpected) < 1e-9)
    }

    @Test("B2.6 computeAll 支持 0~4 副图并填充 PanelIndicatorSnapshot.subCharts")
    func computeAllFourSubCharts() {
        let candles: [KLineCandle] = (0..<40).map { idx in
            let offset = Double(idx)
            let dt = Int64(1_700_000_000) + Int64(idx) * 86_400
            let vol = Int64(10_000) + Int64(idx) * 500
            return KLineCandle(
                period: .daily,
                datetime: dt,
                open: 100.0 + offset,
                high: 104.0 + offset,
                low: 98.0 + offset,
                close: 102.0 + offset,
                volume: vol,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: idx, endGlobalIndex: idx
            )
        }
        let cfg = ChartIndicatorConfig(
            main: .default,
            subChartSlots: [
                SubChartSlotConfig(items: [.vol]),
                SubChartSlotConfig(items: [.macd]),
                SubChartSlotConfig(items: [.kdj]),
                SubChartSlotConfig(items: [.rsi])
            ],
            subChartParams: .default
        )
        let snap = IndicatorCalculator.computeAll(candles[0..<40], config: cfg)
        #expect(snap.subCharts.count == 4)
        #expect(snap.subChart1 != nil)
        #expect(snap.subChart2 != nil)
    }
}
