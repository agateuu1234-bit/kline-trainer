import CoreGraphics
import Foundation

extension IndicatorRenderDataBuilder {

    static func computeSubChartRange(
        series: SubChartComputedSeries,
        indices: Range<Int>
    ) -> NonDegenerateRange {
        if let core = computeCoreSubChartRange(series: series, indices: indices) {
            return core
        }
        if let trendOsc = computeTrendOscillatorRange(series: series, indices: indices) {
            return trendOsc
        }
        if let momOsc = computeMomentumOscillatorRange(series: series, indices: indices) {
            return momOsc
        }
        return computeEnergyRange(series: series, indices: indices)
    }

    private static func computeCoreSubChartRange(
        series: SubChartComputedSeries,
        indices: Range<Int>
    ) -> NonDegenerateRange? {
        var bucket: [Double] = []
        switch series {
        case .vol(let vol):
            appendFinite(vol.volumes, in: indices, to: &bucket)
            appendFiniteArrays(vol.maLines.map(\.values), in: indices, to: &bucket)
            let upper = Swift.max(1.0, (bucket.max() ?? 1.0) * 1.05)
            return NonDegenerateRange.make(values: [], fallback: 0.0...upper)
        case .macd(let macd):
            appendFiniteArrays([macd.dif, macd.dea, macd.bar], in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket + [0.0], fallback: -1.0...1.0)
        case .kdj(let kdj):
            appendFiniteArrays([kdj.k, kdj.d, kdj.j], in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket + [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.04)
        case .rsi, .wr:
            return NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)
        case .atr(let atr):
            appendFinite(atr.values, in: indices, to: &bucket)
            let upper = Swift.max(1e-4, (bucket.max() ?? 1.0) * 1.05)
            return NonDegenerateRange.make(values: [], fallback: 0.0...upper)
        case .obv(let obv):
            appendFiniteArrays([obv.values, obv.maValues ?? []], in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket, fallback: 0.0...1.0)
        default:
            return nil
        }
    }

    private static func computeTrendOscillatorRange(
        series: SubChartComputedSeries,
        indices: Range<Int>
    ) -> NonDegenerateRange? {
        var bucket: [Double] = []
        switch series {
        case .cci(let cci):
            appendFinite(cci.values, in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket + [-100.0, 100.0], fallback: -110.0...110.0, paddingRatio: 0.05)
        case .dmi(let dmi):
            for arr in [dmi.pdi, dmi.mdi, dmi.adx, dmi.adxr] { appendFinite(arr, in: indices, to: &bucket) }
            guard !bucket.isEmpty else { return NonDegenerateRange.make(values: [], fallback: 0.0...100.0) }
            return NonDegenerateRange.make(values: bucket + [0.0, 20.0], fallback: 0.0...100.0, paddingRatio: 0.05)
        case .bias(let bias):
            for line in bias.lines { appendFinite(line.values, in: indices, to: &bucket) }
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -5.0...5.0)
        case .dma(let dma):
            appendFinite(dma.dif, in: indices, to: &bucket)
            appendFinite(dma.ama, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -1.0...1.0)
        default:
            return nil
        }
    }

    private static func computeMomentumOscillatorRange(
        series: SubChartComputedSeries,
        indices: Range<Int>
    ) -> NonDegenerateRange? {
        var bucket: [Double] = []
        switch series {
        case .trix(let trix):
            appendFinite(trix.trix, in: indices, to: &bucket)
            appendFinite(trix.trma, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -1.0...1.0)
        case .mtm(let mtm):
            appendFinite(mtm.mtm, in: indices, to: &bucket)
            appendFinite(mtm.ma, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -1.0...1.0)
        case .roc(let roc):
            appendFinite(roc.roc, in: indices, to: &bucket)
            appendFinite(roc.ma, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -5.0...5.0)
        case .stochRSI:
            return NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)
        default:
            return nil
        }
    }

    private static func computeEnergyRange(
        series: SubChartComputedSeries,
        indices: Range<Int>
    ) -> NonDegenerateRange {
        var bucket: [Double] = []
        switch series {
        case .vr(let vr):
            appendFinite(vr.vr, in: indices, to: &bucket)
            appendFinite(vr.ma, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 100.0, fallback: 50.0...150.0)
        case .mfi, .psy:
            return NonDegenerateRange.make(values: [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.05)
        case .cmf(let cmf):
            appendFinite(cmf.values, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -1.0...1.0)
        case .arbr(let arbr):
            appendFinite(arbr.ar, in: indices, to: &bucket)
            appendFinite(arbr.br, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 100.0, fallback: 50.0...150.0)
        case .cr(let cr):
            for arr in [cr.cr, cr.ma1, cr.ma2, cr.ma3] { appendFinite(arr, in: indices, to: &bucket) }
            return rangeWithAnchor(bucket, anchor: 100.0, fallback: 50.0...150.0)
        case .emv(let emv):
            appendFinite(emv.emv, in: indices, to: &bucket)
            appendFinite(emv.ma, in: indices, to: &bucket)
            return rangeWithAnchor(bucket, anchor: 0.0, fallback: -1.0...1.0)
        default:
            return NonDegenerateRange.make(values: [], fallback: 0.0...1.0)
        }
    }

    static func buildSubChartShapes(
        series: SubChartComputedSeries,
        params: SubChartIndicatorParams,
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> ([SubChartBarItem], [SubChartPolyline], CGFloat?) {
        switch series {
        case .vol(let vol):
            let bars = buildVolBars(vol.volumes, candles: candles, indices: indices, mapper: mapper, displayScale: displayScale)
            let lines = vol.maLines.map { line in
                makeSubPolyline(style: line.config.lineStyle, values: line.values,
                                indices: indices, mapper: mapper, displayScale: displayScale)
            }
            return (bars, lines, nil)
        case .macd(let macd):
            let zeroY = mapper.valueToY(0)
            let bars = buildMacdBars(macd.bar, indices: indices, mapper: mapper, zeroY: zeroY, displayScale: displayScale)
            let lines = [
                makeSubPolyline(style: params.macd.difStyle, values: macd.dif,
                                indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: params.macd.deaStyle, values: macd.dea,
                                indices: indices, mapper: mapper, displayScale: displayScale)
            ]
            return (bars, lines, zeroY)
        case .kdj(let kdj):
            return ([], [
                makeSubPolyline(style: params.kdj.kStyle, values: kdj.k, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: params.kdj.dStyle, values: kdj.d, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: params.kdj.jStyle, values: kdj.j, indices: indices, mapper: mapper, displayScale: displayScale)
            ], nil)
        case .rsi(let lines), .wr(let lines):
            return ([], lines.map { line in
                makeSubPolyline(style: line.config.lineStyle, values: line.values,
                                indices: indices, mapper: mapper, displayScale: displayScale)
            }, nil)
        case .atr(let atr):
            return ([], [makeSubPolyline(style: params.atr.lineStyle, values: atr.values,
                                         indices: indices, mapper: mapper, displayScale: displayScale)], nil)
        case .obv(let obv):
            var polys = [makeSubPolyline(style: params.obv.obvStyle, values: obv.values,
                                         indices: indices, mapper: mapper, displayScale: displayScale)]
            if let ma = obv.maValues {
                polys.append(makeSubPolyline(style: params.obv.maStyle, values: ma,
                                             indices: indices, mapper: mapper, displayScale: displayScale))
            }
            return ([], polys, nil)
        default:
            let polylines = buildOscillatorPolylines(series: series, indices: indices, mapper: mapper, displayScale: displayScale)
                ?? buildEnergyPolylines(series: series, indices: indices, mapper: mapper, displayScale: displayScale)
            return ([], polylines, nil)
        }
    }

    private static func snappedSlotBounds(
        index: Int,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let step = mapper.geometry.candleStep
        let scale = (displayScale.isFinite && displayScale > 0) ? displayScale : 2.0
        let rel = CGFloat(index - mapper.viewport.startIndex)
        let raw0 = (rel - 0.5) * step + mapper.viewport.pixelShift
        let raw1 = (rel + 0.5) * step + mapper.viewport.pixelShift
        let x0 = (raw0 * scale).rounded(.toNearestOrAwayFromZero) / scale
        let x1 = (raw1 * scale).rounded(.toNearestOrAwayFromZero) / scale
        let minPx = 1.0 / scale
        return (x0, max(x0 + minPx, x1))
    }

    private static func buildVolBars(
        _ volumes: [Double?],
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> [SubChartBarItem] {
        let width = mapper.geometry.candleWidth
        let minBar = IndicatorRenderDataBuilder.subChartMinBarHeightPt
        let baseline = mapper.frame.maxY
        var bars: [SubChartBarItem] = []
        for idx in indices where candles.indices.contains(idx) {
            guard idx >= 0, idx < volumes.count, let v = volumes[idx], v.isFinite else { continue }
            let cx = mapper.indexToX(idx)
            let top = mapper.valueToY(v)
            let height = max(baseline - top, minBar)
            let role: IndicatorColorRole = candles[idx].close >= candles[idx].open ? .candleUp : .candleDown
            let rect = CGRect(x: cx - width / 2, y: baseline - height, width: width, height: height)
            let slot = snappedSlotBounds(index: idx, mapper: mapper, displayScale: displayScale)
            bars.append(SubChartBarItem(
                rect: rect,
                colorRole: role,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            ))
        }
        return bars
    }

    private static func buildMacdBars(
        _ barValues: [Double?],
        indices: Range<Int>,
        mapper: IndicatorMapper,
        zeroY: CGFloat,
        displayScale: CGFloat
    ) -> [SubChartBarItem] {
        let width = mapper.geometry.candleWidth
        let minBar = IndicatorRenderDataBuilder.subChartMinBarHeightPt
        var bars: [SubChartBarItem] = []
        for idx in indices {
            guard idx >= 0, idx < barValues.count, let v = barValues[idx], v.isFinite else { continue }
            let cx = mapper.indexToX(idx)
            let yVal = mapper.valueToY(v)
            let rawTop = v >= 0 ? yVal : zeroY
            let height = max(abs(yVal - zeroY), minBar)
            let y = v >= 0 ? min(rawTop, zeroY - height) : zeroY
            let role: IndicatorColorRole = v >= 0 ? .macdBarPositive : .macdBarNegative
            let slot = snappedSlotBounds(index: idx, mapper: mapper, displayScale: displayScale)
            bars.append(SubChartBarItem(
                rect: CGRect(x: cx - width / 2, y: y, width: width, height: height),
                colorRole: role,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            ))
        }
        return bars
    }

    private static func buildOscillatorPolylines(
        series: SubChartComputedSeries,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> [SubChartPolyline]? {
        switch series {
        case .cci(let cci):
            return [makeSubPolyline(style: cci.lineStyle, values: cci.values,
                                    indices: indices, mapper: mapper, displayScale: displayScale)]
        case .dmi(let dmi):
            return [
                makeSubPolyline(style: dmi.pdiStyle, values: dmi.pdi, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: dmi.mdiStyle, values: dmi.mdi, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: dmi.adxStyle, values: dmi.adx, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: dmi.adxrStyle, values: dmi.adxr, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .bias(let bias):
            return bias.lines.map { line in
                makeSubPolyline(style: line.config.lineStyle, values: line.values,
                                indices: indices, mapper: mapper, displayScale: displayScale)
            }
        case .dma(let dma):
            return [
                makeSubPolyline(style: dma.difStyle, values: dma.dif, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: dma.amaStyle, values: dma.ama, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .trix(let trix):
            return [
                makeSubPolyline(style: trix.trixStyle, values: trix.trix, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: trix.trmaStyle, values: trix.trma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .mtm(let mtm):
            return [
                makeSubPolyline(style: mtm.mtmStyle, values: mtm.mtm, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: mtm.maStyle, values: mtm.ma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .roc(let roc):
            return [
                makeSubPolyline(style: roc.rocStyle, values: roc.roc, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: roc.maStyle, values: roc.ma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .stochRSI(let stoch):
            return [
                makeSubPolyline(style: stoch.kStyle, values: stoch.k, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: stoch.dStyle, values: stoch.d, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        default:
            return nil
        }
    }

    private static func buildEnergyPolylines(
        series: SubChartComputedSeries,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> [SubChartPolyline] {
        switch series {
        case .vr(let vr):
            return [
                makeSubPolyline(style: vr.vrStyle, values: vr.vr, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: vr.maStyle, values: vr.ma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .mfi(let mfi):
            return [makeSubPolyline(style: mfi.lineStyle, values: mfi.values,
                                    indices: indices, mapper: mapper, displayScale: displayScale)]
        case .cmf(let cmf):
            return [makeSubPolyline(style: cmf.lineStyle, values: cmf.values,
                                    indices: indices, mapper: mapper, displayScale: displayScale)]
        case .psy(let psy):
            return [
                makeSubPolyline(style: psy.psyStyle, values: psy.psy, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: psy.maStyle, values: psy.ma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .arbr(let arbr):
            return [
                makeSubPolyline(style: arbr.arStyle, values: arbr.ar, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: arbr.brStyle, values: arbr.br, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .cr(let cr):
            return [
                makeSubPolyline(style: cr.crStyle, values: cr.cr, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: cr.ma1Style, values: cr.ma1, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: cr.ma2Style, values: cr.ma2, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: cr.ma3Style, values: cr.ma3, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        case .emv(let emv):
            return [
                makeSubPolyline(style: emv.emvStyle, values: emv.emv, indices: indices, mapper: mapper, displayScale: displayScale),
                makeSubPolyline(style: emv.maStyle, values: emv.ma, indices: indices, mapper: mapper, displayScale: displayScale)
            ]
        default:
            return []
        }
    }

    private static func appendFiniteArrays(
        _ arrays: [[Double?]],
        in indices: Range<Int>,
        to bucket: inout [Double]
    ) {
        for arr in arrays {
            appendFinite(arr, in: indices, to: &bucket)
        }
    }

    private static func rangeWithAnchor(
        _ bucket: [Double],
        anchor: Double,
        fallback: ClosedRange<Double>
    ) -> NonDegenerateRange {
        guard !bucket.isEmpty else {
            return NonDegenerateRange.make(values: [], fallback: fallback)
        }
        return NonDegenerateRange.make(values: bucket + [anchor], fallback: fallback, paddingRatio: 0.05)
    }
}
