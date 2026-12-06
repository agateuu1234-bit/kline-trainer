import CoreGraphics
import Foundation

extension IndicatorRenderDataBuilder {

    /// 提取当前可见窗口内的主图叠加原始数值（全量 13 主图指标，绝不扫屏外蜡烛）。
    public static func collectVisibleMainOverlayValues(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        visibleIndices: Range<Int>
    ) -> [Double] {
        guard !config.main.nakedMode, !visibleIndices.isEmpty else { return [] }
        var values: [Double] = []
        for series in snapshot.mainMA + snapshot.mainEMA {
            appendFinite(series.values, in: visibleIndices, to: &values)
        }
        if let boll = snapshot.boll {
            appendFinite(boll.upper, in: visibleIndices, to: &values)
            appendFinite(boll.mid, in: visibleIndices, to: &values)
            appendFinite(boll.lower, in: visibleIndices, to: &values)
        }
        collectExtraMainOverlayValues(snapshot: snapshot, visibleIndices: visibleIndices, to: &values)
        return values
    }

    public static func buildMainOverlay(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        visibleIndices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat = 2.0
    ) -> MainChartOverlayData {
        let norm = config.normalized()
        guard !norm.main.nakedMode, !visibleIndices.isEmpty else { return .empty }
        let scale = max(1, displayScale)

        let maPolys = snapshot.mainMA.map { series in
            makeMainPolyline(
                label: "MA\(series.config.period)", style: series.config.lineStyle,
                values: series.values, indices: visibleIndices, mapper: mapper, displayScale: scale
            )
        }
        let emaPolys = snapshot.mainEMA.map { series in
            makeMainPolyline(
                label: "EMA\(series.config.period)", style: series.config.lineStyle,
                values: series.values, indices: visibleIndices, mapper: mapper, displayScale: scale
            )
        }
        let bollPolys = buildBOLLPolylines(
            boll: snapshot.boll, config: norm.main.boll, indices: visibleIndices, mapper: mapper, displayScale: scale
        )
        let extraPolys = buildExtraMainPolylines(
            snapshot: snapshot, indices: visibleIndices, mapper: mapper, displayScale: scale
        )
        let scatterGroups = buildSARScatterGroups(
            sar: snapshot.sar, indices: visibleIndices, mapper: mapper
        )
        let visibleValues = collectVisibleMainOverlayValues(
            snapshot: snapshot, config: norm, visibleIndices: visibleIndices
        )
        return MainChartOverlayData(
            maPolylines: maPolys,
            emaPolylines: emaPolys,
            bollPolylines: bollPolys,
            extraPolylines: extraPolys,
            scatterGroups: scatterGroups,
            allOverlayFiniteValues: visibleValues
        )
    }

    private static func collectExtraMainOverlayValues(
        snapshot: PanelIndicatorSnapshot,
        visibleIndices: Range<Int>,
        to values: inout [Double]
    ) {
        for series in snapshot.mainWMA + snapshot.mainTEMA + snapshot.mainHMA {
            appendFinite(series.values, in: visibleIndices, to: &values)
        }
        if let bbi = snapshot.bbi {
            appendFinite(bbi.values, in: visibleIndices, to: &values)
        }
        if let sar = snapshot.sar {
            for idx in visibleIndices where idx >= 0 && idx < sar.points.count {
                if let v = sar.points[idx].value, v.isFinite {
                    values.append(v)
                }
            }
        }
        if let st = snapshot.superTrend {
            appendFinite(st.values, in: visibleIndices, to: &values)
        }
        for band in [snapshot.kc, snapshot.dc, snapshot.env].compactMap({ $0 }) {
            appendFinite(band.upper, in: visibleIndices, to: &values)
            appendFinite(band.mid, in: visibleIndices, to: &values)
            appendFinite(band.lower, in: visibleIndices, to: &values)
        }
        if let vwap = snapshot.vwap {
            appendFinite(vwap.values, in: visibleIndices, to: &values)
        }
    }

    private static func buildBOLLPolylines(
        boll: BOLLIndicatorSeries?,
        config: BOLLConfig,
        indices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat
    ) -> [MainOverlayPolyline] {
        guard let boll else { return [] }
        return [
            makeMainPolyline(label: "UPPER", style: config.upperStyle,
                             values: boll.upper, indices: indices, mapper: mapper, displayScale: displayScale),
            makeMainPolyline(label: "MID", style: config.midStyle,
                             values: boll.mid, indices: indices, mapper: mapper, displayScale: displayScale),
            makeMainPolyline(label: "LOWER", style: config.lowerStyle,
                             values: boll.lower, indices: indices, mapper: mapper, displayScale: displayScale)
        ]
    }

    private static func buildExtraMainPolylines(
        snapshot: PanelIndicatorSnapshot,
        indices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat
    ) -> [MainOverlayPolyline] {
        var polylines: [MainOverlayPolyline] = []
        for series in snapshot.mainWMA {
            polylines.append(makeMainPolyline(
                label: "WMA\(series.config.period)", style: series.config.lineStyle,
                values: series.values, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        for series in snapshot.mainTEMA {
            polylines.append(makeMainPolyline(
                label: "TEMA\(series.config.period)", style: series.config.lineStyle,
                values: series.values, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        for series in snapshot.mainHMA {
            polylines.append(makeMainPolyline(
                label: "HMA\(series.config.period)", style: series.config.lineStyle,
                values: series.values, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        if let bbi = snapshot.bbi {
            polylines.append(makeMainPolyline(
                label: "BBI", style: bbi.lineStyle,
                values: bbi.values, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        if let st = snapshot.superTrend {
            polylines.append(contentsOf: buildSuperTrendPolylines(
                series: st, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        appendBandPolylines(prefix: "KC", band: snapshot.kc, indices: indices,
                            mapper: mapper, displayScale: displayScale, to: &polylines)
        appendBandPolylines(prefix: "DC", band: snapshot.dc, indices: indices,
                            mapper: mapper, displayScale: displayScale, to: &polylines)
        appendBandPolylines(prefix: "ENV", band: snapshot.env, indices: indices,
                            mapper: mapper, displayScale: displayScale, to: &polylines)
        if let vwap = snapshot.vwap {
            polylines.append(makeMainPolyline(
                label: "VWAP", style: vwap.lineStyle,
                values: vwap.values, indices: indices, mapper: mapper, displayScale: displayScale
            ))
        }
        return polylines
    }

    private static func appendBandPolylines(
        prefix: String,
        band: StyledBandSeries?,
        indices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat,
        to polylines: inout [MainOverlayPolyline]
    ) {
        guard let band else { return }
        polylines.append(makeMainPolyline(
            label: "\(prefix)_UPPER", style: band.upperStyle,
            values: band.upper, indices: indices, mapper: mapper, displayScale: displayScale
        ))
        polylines.append(makeMainPolyline(
            label: "\(prefix)_MID", style: band.midStyle,
            values: band.mid, indices: indices, mapper: mapper, displayScale: displayScale
        ))
        polylines.append(makeMainPolyline(
            label: "\(prefix)_LOWER", style: band.lowerStyle,
            values: band.lower, indices: indices, mapper: mapper, displayScale: displayScale
        ))
    }

    private static func buildSuperTrendPolylines(
        series: SuperTrendIndicatorSeries,
        indices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat
    ) -> [MainOverlayPolyline] {
        var result: [MainOverlayPolyline] = []
        let upSegs = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in
                guard idx >= 0, idx < series.values.count, idx < series.isBullish.count else { return nil }
                return series.isBullish[idx] ? series.values[idx] : nil
            },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.priceToY($0) }
        )
        if !upSegs.isEmpty {
            result.append(MainOverlayPolyline(
                label: "SuperTrend+",
                colorRole: series.upStyle.resolvedColorRole,
                segments: upSegs,
                lineWidthPt: series.upStyle.lineWidth.lineWidthPt,
                dashPattern: series.upStyle.dashStyle.dashPattern(displayScale: displayScale, lineWidthPt: series.upStyle.lineWidth.lineWidthPt)
            ))
        }
        let downSegs = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in
                guard idx >= 0, idx < series.values.count, idx < series.isBullish.count else { return nil }
                return !series.isBullish[idx] ? series.values[idx] : nil
            },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.priceToY($0) }
        )
        if !downSegs.isEmpty {
            result.append(MainOverlayPolyline(
                label: "SuperTrend-",
                colorRole: series.downStyle.resolvedColorRole,
                segments: downSegs,
                lineWidthPt: series.downStyle.lineWidth.lineWidthPt,
                dashPattern: series.downStyle.dashStyle.dashPattern(displayScale: displayScale, lineWidthPt: series.downStyle.lineWidth.lineWidthPt)
            ))
        }
        return result
    }

    private static func buildSARScatterGroups(
        sar: SARIndicatorSeries?,
        indices: Range<Int>,
        mapper: CoordinateMapper
    ) -> [MainOverlayScatterGroup] {
        guard let sar else { return [] }
        let bullishRole = sar.pointStyle.resolvedColorRole(isBullish: true)
        let bearishRole = sar.pointStyle.resolvedColorRole(isBullish: false)
        var points: [MainOverlayScatterPoint] = []
        for idx in indices where idx >= 0 && idx < sar.points.count {
            let pt = sar.points[idx]
            guard let value = pt.value, value.isFinite else { continue }
            let cx = mapper.indexToX(idx)
            let cy = mapper.priceToY(value)
            guard cx.isFinite, cy.isFinite else { continue }
            let role = pt.isBullish ? bullishRole : bearishRole
            points.append(MainOverlayScatterPoint(center: CGPoint(x: cx, y: cy), colorRole: role))
        }
        guard !points.isEmpty else { return [] }
        return [MainOverlayScatterGroup(label: "SAR", points: points, radiusPt: sar.pointStyle.sizeTier.radiusPt)]
    }
}
