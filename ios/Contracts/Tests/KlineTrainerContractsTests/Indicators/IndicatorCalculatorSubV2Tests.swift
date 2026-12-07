import Testing
import Foundation
@testable import KlineTrainerContracts

private func makeSubCandle(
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

@Suite("IndicatorCalculator 副图新增 15 指标精确公式与边界测试")
struct IndicatorCalculatorSubV2Tests {

    @Test("CCI(3)、BIAS(3,6)、DMA(2,4,2)、TRIX(3,2)、MTM(3,2)、ROC(3,2) 手算数值精确匹配")
    func oscillatorsBasicAccuracy() {
        let cciBars = [
            makeSubCandle(0, high: 12, low: 6, close: 9),
            makeSubCandle(1, high: 15, low: 9, close: 12),
            makeSubCandle(2, high: 18, low: 12, close: 15),
            makeSubCandle(3, high: 12, low: 6, close: 9),
            makeSubCandle(4, high: 12, low: 6, close: 12)
        ]
        let cci = IndicatorCalculator.cci(cciBars[...], params: CCIParams(period: 3))
        #expect(cci.values[0] == nil && cci.values[1] == nil)
        #expect(abs((cci.values[2] ?? -999) - 100.0) < 1e-9)
        #expect(abs((cci.values[3] ?? -999) - (-100.0)) < 1e-9)
        #expect(abs((cci.values[4] ?? -999) - (-400.0 / 11.0)) < 1e-9)

        let biasBars = [10.0, 12.0, 14.0, 16.0, 18.0, 20.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let biasParams = BIASParams(lines: [
            MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 3, colorIndex: 0),
            MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 6, colorIndex: 1),
            MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 24, colorIndex: 2)
        ])
        let bias = IndicatorCalculator.bias(biasBars[...], params: biasParams)
        #expect(bias.lines.count == 2)
        #expect(bias.lines[0].values[1] == nil)
        #expect(abs((bias.lines[0].values[2] ?? -999) - 50.0 / 3.0) < 1e-9)
        #expect(abs((bias.lines[0].values[5] ?? -999) - 100.0 / 9.0) < 1e-9)
        #expect(bias.lines[1].values[4] == nil)
        #expect(abs((bias.lines[1].values[5] ?? -999) - 100.0 / 3.0) < 1e-9)

        let dmaBars = [10.0, 12.0, 14.0, 16.0, 22.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let dma = IndicatorCalculator.dma(dmaBars[...], params: DMAParams(shortPeriod: 2, longPeriod: 4, signalPeriod: 2))
        #expect(dma.dif[2] == nil && dma.ama[3] == nil)
        #expect(abs((dma.dif[3] ?? -999) - 2.0) < 1e-9)
        #expect(abs((dma.dif[4] ?? -999) - 3.0) < 1e-9)
        #expect(abs((dma.ama[4] ?? -999) - 2.5) < 1e-9)

        let trixBars = [10.0, 12.0, 14.0, 16.0, 18.0, 20.0, 22.0, 24.0, 26.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let trix = IndicatorCalculator.trix(trixBars[...], params: TRIXParams(period: 3, signalPeriod: 2))
        #expect(trix.trix[6] == nil && trix.trma[7] == nil)
        #expect(abs((trix.trix[7] ?? -999) - 12.5) < 1e-9)
        #expect(abs((trix.trix[8] ?? -999) - 100.0 / 9.0) < 1e-9)
        #expect(abs((trix.trma[8] ?? -999) - 425.0 / 36.0) < 1e-9)

        let momBars = [10.0, 12.0, 14.0, 15.0, 18.0, 28.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let mtm = IndicatorCalculator.mtm(momBars[...], params: MTMParams(period: 3, maPeriod: 2))
        #expect(mtm.mtm[2] == nil && mtm.ma[3] == nil)
        #expect(abs((mtm.mtm[3] ?? -999) - 5.0) < 1e-9)
        #expect(abs((mtm.mtm[4] ?? -999) - 6.0) < 1e-9)
        #expect(abs((mtm.ma[4] ?? -999) - 5.5) < 1e-9)

        let roc = IndicatorCalculator.roc(momBars[...], params: ROCParams(period: 3, maPeriod: 2))
        #expect(roc.roc[2] == nil && roc.ma[3] == nil)
        #expect(abs((roc.roc[3] ?? -999) - 50.0) < 1e-9)
        #expect(abs((roc.roc[4] ?? -999) - 50.0) < 1e-9)
        #expect(abs((roc.roc[5] ?? -999) - 100.0) < 1e-9)
        #expect(abs((roc.ma[5] ?? -999) - 75.0) < 1e-9)
    }

    @Test("DMI(3,3) Wilder SMMA ADX/ADXR 与 StochRSI(3,3,2,2) 手算验证")
    func dmiAndStochRSIAccuracy() {
        let dmiBars = [
            makeSubCandle(0, high: 10, low: 8, close: 9),
            makeSubCandle(1, high: 12, low: 9, close: 11),
            makeSubCandle(2, high: 14, low: 11, close: 13),
            makeSubCandle(3, high: 16, low: 13, close: 15),
            makeSubCandle(4, high: 15, low: 10, close: 11),
            makeSubCandle(5, high: 14, low: 11, close: 13),
            makeSubCandle(6, high: 14, low: 11, close: 13),
            makeSubCandle(7, high: 14, low: 11, close: 13),
            makeSubCandle(8, high: 14, low: 11, close: 13)
        ]
        let dmi = IndicatorCalculator.dmi(dmiBars[...], params: DMIParams(diPeriod: 3, adxPeriod: 3))
        #expect(dmi.pdi[2] == nil && dmi.mdi[2] == nil)
        #expect(abs((dmi.pdi[3] ?? -999) - 200.0 / 3.0) < 1e-9)
        #expect(abs((dmi.mdi[3] ?? -999) - 0.0) < 1e-9)
        #expect(abs((dmi.pdi[4] ?? -999) - 400.0 / 11.0) < 1e-9)
        #expect(abs((dmi.mdi[4] ?? -999) - 300.0 / 11.0) < 1e-9)
        #expect(dmi.adx[4] == nil)
        #expect(abs((dmi.adx[5] ?? -999) - 300.0 / 7.0) < 1e-9)
        #expect(abs((dmi.adx[6] ?? -999) - 100.0 / 3.0) < 1e-9)
        #expect(abs((dmi.adx[8] ?? -999) - 4300.0 / 189.0) < 1e-9)
        #expect(dmi.adxr[7] == nil)
        #expect(abs((dmi.adxr[8] ?? -999) - 6200.0 / 189.0) < 1e-9)

        let stochBars = [10.0, 12.0, 14.0, 16.0, 14.0, 16.0, 18.0, 15.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let srsi = IndicatorCalculator.stochRSI(
            stochBars[...],
            params: StochRSIParams(rsiPeriod: 3, stochPeriod: 3, kSmooth: 2, dSmooth: 2)
        )
        #expect(srsi.k[5] == nil && srsi.d[6] == nil)
        #expect(abs((srsi.k[6] ?? -999) - 200.0 / 3.0) < 1e-9)
        #expect(abs((srsi.k[7] ?? -999) - 50.0) < 1e-9)
        #expect(abs((srsi.d[7] ?? -999) - 175.0 / 3.0) < 1e-9)
    }

    @Test("VR(3,2)、MFI(3)、CMF(3)、PSY(4,2) 手算精确匹配")
    func volumeAndFlowAccuracy() {
        let vrBars = [
            makeSubCandle(0, close: 10, volume: 100),
            makeSubCandle(1, close: 11, volume: 200),
            makeSubCandle(2, close: 11, volume: 100),
            makeSubCandle(3, close: 9, volume: 150),
            makeSubCandle(4, close: 12, volume: 300)
        ]
        let vr = IndicatorCalculator.vr(vrBars[...], params: VRParams(period: 3, maPeriod: 2))
        #expect(vr.vr[2] == nil && vr.ma[3] == nil)
        #expect(abs((vr.vr[3] ?? -999) - 125.0) < 1e-9)
        #expect(abs((vr.vr[4] ?? -999) - 175.0) < 1e-9)
        #expect(abs((vr.ma[4] ?? -999) - 150.0) < 1e-9)

        let mfiBars = [
            makeSubCandle(0, high: 11, low: 9, close: 10, volume: 100),
            makeSubCandle(1, high: 13, low: 11, close: 12, volume: 100),
            makeSubCandle(2, high: 12, low: 10, close: 11, volume: 200),
            makeSubCandle(3, high: 15, low: 13, close: 14, volume: 100)
        ]
        let mfi = IndicatorCalculator.mfi(mfiBars[...], params: MFIParams(period: 3))
        #expect(mfi.values[2] == nil)
        #expect(abs((mfi.values[3] ?? -999) - 325.0 / 6.0) < 1e-9)

        let cmfBars = [
            makeSubCandle(0, high: 12, low: 8, close: 12, volume: 100),
            makeSubCandle(1, high: 12, low: 8, close: 10, volume: 200),
            makeSubCandle(2, high: 12, low: 8, close: 9, volume: 100),
            makeSubCandle(3, high: 12, low: 8, close: 8, volume: 200)
        ]
        let cmf = IndicatorCalculator.cmf(cmfBars[...], params: CMFParams(period: 3))
        #expect(cmf.values[1] == nil)
        #expect(abs((cmf.values[2] ?? -999) - 0.125) < 1e-9)
        #expect(abs((cmf.values[3] ?? -999) - (-0.5)) < 1e-9)

        let psyBars = [10.0, 9.0, 10.0, 12.0, 13.0, 14.0].enumerated().map {
            makeSubCandle($0.offset, close: $0.element)
        }
        let psy = IndicatorCalculator.psy(psyBars[...], params: PSYParams(period: 4, maPeriod: 2))
        #expect(psy.psy[3] == nil && psy.ma[4] == nil)
        #expect(abs((psy.psy[4] ?? -999) - 75.0) < 1e-9)
        #expect(abs((psy.psy[5] ?? -999) - 100.0) < 1e-9)
        #expect(abs((psy.ma[5] ?? -999) - 87.5) < 1e-9)
    }

    @Test("ARBR(3)、CR(3,2,3,4)、EMV(3,2) 手算精确匹配")
    func sentimentAndEMVAccuracy() {
        let arbrBars = [
            makeSubCandle(0, open: 10, high: 13, low: 9, close: 11),
            makeSubCandle(1, open: 11, high: 14, low: 10, close: 12),
            makeSubCandle(2, open: 12, high: 14, low: 10, close: 13),
            makeSubCandle(3, open: 13, high: 15, low: 11, close: 14)
        ]
        let arbr = IndicatorCalculator.arbr(arbrBars[...], params: ARBRParams(period: 3))
        #expect(arbr.ar[1] == nil && arbr.br[2] == nil)
        #expect(abs((arbr.ar[2] ?? -999) - 200.0) < 1e-9)
        #expect(abs((arbr.ar[3] ?? -999) - 140.0) < 1e-9)
        #expect(abs((arbr.br[3] ?? -999) - 140.0) < 1e-9)

        let crBars = [
            makeSubCandle(0, high: 12, low: 8, close: 10),
            makeSubCandle(1, high: 13, low: 9, close: 11),
            makeSubCandle(2, high: 15, low: 9, close: 12),
            makeSubCandle(3, high: 14, low: 10, close: 12),
            makeSubCandle(4, high: 16, low: 10, close: 13),
            makeSubCandle(5, high: 15, low: 11, close: 13),
            makeSubCandle(6, high: 16, low: 12, close: 14)
        ]
        let cr = IndicatorCalculator.cr(crBars[...], params: CRParams(period: 3, ma1Period: 2, ma2Period: 3, ma3Period: 4))
        #expect(cr.cr[2] == nil && cr.ma1[3] == nil && cr.ma2[4] == nil && cr.ma3[5] == nil)
        #expect(abs((cr.cr[3] ?? -999) - 180.0) < 1e-9)
        #expect(abs((cr.cr[4] ?? -999) - 500.0 / 3.0) < 1e-9)
        #expect(abs((cr.cr[5] ?? -999) - 400.0 / 3.0) < 1e-9)
        #expect(abs((cr.cr[6] ?? -999) - 180.0) < 1e-9)
        #expect(abs((cr.ma1[4] ?? -999) - 520.0 / 3.0) < 1e-9)
        #expect(abs((cr.ma2[5] ?? -999) - 160.0) < 1e-9)
        #expect(abs((cr.ma3[6] ?? -999) - 165.0) < 1e-9)

        let emvBars = [
            makeSubCandle(0, high: 12, low: 8, close: 10, volume: 10_000),
            makeSubCandle(1, high: 14, low: 10, close: 12, volume: 20_000),
            makeSubCandle(2, high: 16, low: 12, close: 14, volume: 20_000),
            makeSubCandle(3, high: 19, low: 15, close: 17, volume: 40_000),
            makeSubCandle(4, high: 21, low: 19, close: 20, volume: 10_000)
        ]
        let emv = IndicatorCalculator.emv(emvBars[...], params: EMVParams(period: 3, maPeriod: 2))
        #expect(emv.emv[2] == nil && emv.ma[3] == nil)
        #expect(abs((emv.emv[3] ?? -999) - 11.0 / 3.0) < 1e-9)
        #expect(abs((emv.emv[4] ?? -999) - 13.0 / 3.0) < 1e-9)
        #expect(abs((emv.ma[4] ?? -999) - 4.0) < 1e-9)
    }

    @Test("零成交量/全涨 VR 400 钳位/平盘除零/独立 nil/脏值 NaN 负量与半根增量因果性")
    func hostileBoundariesAndCausalOverride() {
        // 1. 全零成交量: VR/CMF/EMV -> nil; MFI -> 50.0 (全平或无资金差)
        let zeroVol = (0..<5).map { i in
            makeSubCandle(i, open: 10, high: 12, low: 8, close: 10 + Double(i), volume: 0)
        }
        #expect(IndicatorCalculator.vr(zeroVol[...], params: VRParams(period: 3, maPeriod: 2)).vr.allSatisfy { $0 == nil })
        #expect(IndicatorCalculator.cmf(zeroVol[...], params: CMFParams(period: 3)).values.allSatisfy { $0 == nil })
        #expect(IndicatorCalculator.emv(zeroVol[...], params: EMVParams(period: 3, maPeriod: 2)).emv.allSatisfy { $0 == nil })
        let zeroVolMFI = IndicatorCalculator.mfi(zeroVol[...], params: MFIParams(period: 3))
        #expect(abs((zeroVolMFI.values[3] ?? -1) - 50.0) < 1e-9)

        // 2. VR 有量全涨 -> 钳位 400.0; MFI 有量全涨 -> 100.0
        let allUp = (0..<5).map { i in
            makeSubCandle(i, high: 12 + Double(i), low: 8 + Double(i), close: 10 + Double(i), volume: 500)
        }
        let vrUp = IndicatorCalculator.vr(allUp[...], params: VRParams(period: 3, maPeriod: 2))
        #expect(abs((vrUp.vr[3] ?? -1) - 400.0) < 1e-9)
        let mfiUp = IndicatorCalculator.mfi(allUp[...], params: MFIParams(period: 3))
        #expect(abs((mfiUp.values[3] ?? -1) - 100.0) < 1e-9)

        // 3. 平盘 high == low: CCI -> 0.0, CMF -> 0.0, DMI -> 0.0, EMV -> nil
        let flat = (0..<6).map { i in
            makeSubCandle(i, open: 20, high: 20, low: 20, close: 20, volume: 100)
        }
        #expect(abs((IndicatorCalculator.cci(flat[...], params: CCIParams(period: 3)).values[2] ?? -1) - 0.0) < 1e-9)
        #expect(abs((IndicatorCalculator.cmf(flat[...], params: CMFParams(period: 3)).values[2] ?? -1) - 0.0) < 1e-9)
        let flatDMI = IndicatorCalculator.dmi(flat[...], params: DMIParams(diPeriod: 3, adxPeriod: 2))
        #expect(abs((flatDMI.pdi[3] ?? -1) - 0.0) < 1e-9 && abs((flatDMI.adx[4] ?? -1) - 0.0) < 1e-9)
        #expect(IndicatorCalculator.emv(flat[...], params: EMVParams(period: 3, maPeriod: 2)).emv.allSatisfy { $0 == nil })

        // 4. ARBR 独立分母 <= 1e-12 仅令对应线输出 nil 而不污染另一条线
        let arNilBars = [
            makeSubCandle(0, open: 10, high: 12, low: 10, close: 11),
            makeSubCandle(1, open: 10, high: 12, low: 10, close: 11),
            makeSubCandle(2, open: 10, high: 12, low: 10, close: 11),
            makeSubCandle(3, open: 10, high: 12, low: 10, close: 11)
        ]
        let arbrSplit = IndicatorCalculator.arbr(arNilBars[...], params: ARBRParams(period: 3))
        #expect(arbrSplit.ar[3] == nil)
        #expect(arbrSplit.br[3] != nil)

        // 5. NaN / Inf / 负成交量 / 短序列安全与恢复
    }

    @Test("NaN/Inf/负量/短序列安全与 lastCandleOverride 因果等价性")
    func dirtyRecoveryAndCausalOverride() {
        let short = [makeSubCandle(0), makeSubCandle(1)]
        #expect(IndicatorCalculator.cci(short[...], params: CCIParams(period: 5)).values == [nil, nil])
        #expect(IndicatorCalculator.dmi(short[...], params: DMIParams(diPeriod: 5, adxPeriod: 3)).adxr == [nil, nil])

        var dirty = (0..<12).map { i in
            makeSubCandle(i, open: 10 + Double(i), high: 13 + Double(i), low: 8 + Double(i), close: 11 + Double(i), volume: 10_000)
        }
        dirty[4] = makeSubCandle(4, open: .nan, high: .infinity, low: -.infinity, close: .nan, volume: -50)
        dirty[5] = makeSubCandle(5, open: 15, high: 18, low: 13, close: 16, volume: -10)
        let dirtyExpectFinite: [[Double?]] = [
            IndicatorCalculator.cci(dirty[...], params: CCIParams(period: 3)).values,
            IndicatorCalculator.dmi(dirty[...], params: DMIParams(diPeriod: 3, adxPeriod: 2)).adx,
            IndicatorCalculator.bias(dirty[...], params: .default).lines.flatMap(\.values),
            IndicatorCalculator.dma(dirty[...], params: DMAParams(shortPeriod: 2, longPeriod: 3, signalPeriod: 2)).ama,
            IndicatorCalculator.trix(dirty[...], params: TRIXParams(period: 2, signalPeriod: 2)).trma,
            IndicatorCalculator.mtm(dirty[...], params: MTMParams(period: 2, maPeriod: 2)).ma,
            IndicatorCalculator.roc(dirty[...], params: ROCParams(period: 2, maPeriod: 2)).ma,
            IndicatorCalculator.stochRSI(dirty[...], params: StochRSIParams(rsiPeriod: 2, stochPeriod: 2, kSmooth: 2, dSmooth: 2)).d,
            IndicatorCalculator.vr(dirty[...], params: VRParams(period: 3, maPeriod: 2)).vr,
            IndicatorCalculator.mfi(dirty[...], params: MFIParams(period: 3)).values,
            IndicatorCalculator.cmf(dirty[...], params: CMFParams(period: 3)).values,
            IndicatorCalculator.psy(dirty[...], params: PSYParams(period: 3, maPeriod: 2)).psy,
            IndicatorCalculator.arbr(dirty[...], params: ARBRParams(period: 3)).br,
            IndicatorCalculator.cr(dirty[...], params: CRParams(period: 3, ma1Period: 2, ma2Period: 2, ma3Period: 2)).ma1,
            IndicatorCalculator.emv(dirty[...], params: EMVParams(period: 3, maPeriod: 2)).emv
        ]
        for series in dirtyExpectFinite {
            #expect(series.allSatisfy { $0.map(\.isFinite) ?? true })
        }

        // lastCandleOverride 因果等价性
        let base = (0..<10).map { i in
            makeSubCandle(
                i, open: 10 + Double(i), high: 13 + Double(i),
                low: 9 + Double(i), close: 11 + Double(i), volume: 20_000 + Int64(i) * 1000
            )
        }
        let overrideTip = makeSubCandle(9, open: 19, high: 28, low: 18, close: 26, volume: 80_000)
        let full = Array(base.dropLast()) + [overrideTip]
        #expect(
            IndicatorCalculator.cci(base[...], params: CCIParams(period: 3), lastCandleOverride: overrideTip)
                == IndicatorCalculator.cci(full[...], params: CCIParams(period: 3))
        )
        #expect(
            IndicatorCalculator.dmi(base[...], params: DMIParams(diPeriod: 3, adxPeriod: 2), lastCandleOverride: overrideTip)
                == IndicatorCalculator.dmi(full[...], params: DMIParams(diPeriod: 3, adxPeriod: 2))
        )
        let srsiParams = StochRSIParams(rsiPeriod: 3, stochPeriod: 3, kSmooth: 2, dSmooth: 2)
        #expect(
            IndicatorCalculator.stochRSI(base[...], params: srsiParams, lastCandleOverride: overrideTip)
                == IndicatorCalculator.stochRSI(full[...], params: srsiParams)
        )
        #expect(
            IndicatorCalculator.vr(base[...], params: VRParams(period: 3, maPeriod: 2), lastCandleOverride: overrideTip)
                == IndicatorCalculator.vr(full[...], params: VRParams(period: 3, maPeriod: 2))
        )
        #expect(
            IndicatorCalculator.emv(base[...], params: EMVParams(period: 3, maPeriod: 2), lastCandleOverride: overrideTip)
                == IndicatorCalculator.emv(full[...], params: EMVParams(period: 3, maPeriod: 2))
        )
        let origVR = IndicatorCalculator.vr(base[...], params: VRParams(period: 3, maPeriod: 2))
        let ovrVR = IndicatorCalculator.vr(base[...], params: VRParams(period: 3, maPeriod: 2), lastCandleOverride: overrideTip)
        #expect(Array(origVR.vr.dropLast()) == Array(ovrVR.vr.dropLast()))
    }

    @Test("PanelIndicatorCache 当 partialCandle 仅 open 变化时触发缓存未命中并更新 ARBR.ar")
    func panelIndicatorCacheInvalidatesWhenPartialOpenChanges() throws {
        let bars = (0..<6).map { i in
            makeSubCandle(i, open: 10 + Double(i), high: 15 + Double(i), low: 8 + Double(i), close: 12 + Double(i), volume: 1000)
        }
        var cfg = ChartIndicatorConfig.default
        cfg.subChart1 = .arbr
        cfg.subChart2 = .none
        cfg.subChartParams.arbr = ARBRParams(period: 3)

        let cache = PanelIndicatorCache()
        let tip1 = makeSubCandle(5, open: 14.0, high: 20.0, low: 13.0, close: 17.0, volume: 1000)
        let tip2 = makeSubCandle(5, open: 16.0, high: 20.0, low: 13.0, close: 17.0, volume: 1000)

        let snap1 = cache.snapshot(for: .upper, period: .m3, currentIdx: 5, candles: bars[...], config: cfg, lastCandleOverride: tip1)
        let snap2 = cache.snapshot(for: .upper, period: .m3, currentIdx: 5, candles: bars[...], config: cfg, lastCandleOverride: tip2)

        #expect(cache.cacheMissCount == 2)
        #expect(cache.cacheHitCount == 0)
        let ar1: Double?
        let ar2: Double?
        if case .arbr(let s1) = snap1.subChart1 { ar1 = s1.ar[5] } else { ar1 = nil }
        if case .arbr(let s2) = snap2.subChart1 { ar2 = s2.ar[5] } else { ar2 = nil }
        #expect(try #require(ar1) != #require(ar2))
    }
}
