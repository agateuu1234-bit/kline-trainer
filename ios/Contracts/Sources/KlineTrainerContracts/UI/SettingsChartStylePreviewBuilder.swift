// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStylePreviewBuilder.swift
// 从 SettingsChartStyleView 拆出的确定性副图预览构造器，控制单文件行数与清晰度。

import CoreGraphics
import Foundation

extension SettingsChartStyleContent {

    static func buildPreviewVolumeSlot(
        base: [KLineCandle],
        frame: CGRect,
        viewport: ChartViewport
    ) -> SubChartRenderData {
        let maxVol = max(1.0, base.map { Double($0.volume) }.max() ?? 1.0) * 1.08
        let range = NonDegenerateRange.make(values: [], fallback: 0.0...maxVol)
        let mapper = IndicatorMapper(
            frame: frame, valueRange: range, geometry: viewport.geometry, viewport: viewport, displayScale: 2.0
        )
        let bars: [SubChartBarItem] = base.indices.map { idx in
            let c = base[idx]
            let v = Double(c.volume)
            let cx = mapper.indexToX(idx)
            let top = mapper.valueToY(v)
            let height = max(1.0, frame.maxY - top)
            let slot = snappedSlot(index: idx, viewport: viewport)
            let candleW = viewport.geometry.candleWidth
            return SubChartBarItem(
                rect: CGRect(x: cx - candleW * 0.5, y: frame.maxY - height, width: candleW, height: height),
                colorRole: c.close >= c.open ? .candleUp : .candleDown,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            )
        }
        return SubChartRenderData(
            slotIndex: 0,
            type: .vol,
            frame: frame,
            plotFrame: frame,
            valueRange: range,
            zeroLineY: nil,
            referenceLines: [],
            bars: bars,
            polylines: [],
            axisLabels: []
        )
    }

    static func buildPreviewMacdSlot(
        base: [KLineCandle],
        frame: CGRect,
        viewport: ChartViewport
    ) -> SubChartRenderData {
        let series = computePreviewMACD(closes: base.map(\.close))
        let allVals = series.dif + series.dea + series.bar + [0.0]
        let range = NonDegenerateRange.make(values: allVals, fallback: -0.5...0.5, paddingRatio: 0.1)
        let mapper = IndicatorMapper(
            frame: frame, valueRange: range, geometry: viewport.geometry, viewport: viewport, displayScale: 2.0
        )
        let zeroY = mapper.valueToY(0)
        let bars: [SubChartBarItem] = base.indices.map { idx in
            let v = series.bar[idx]
            let cx = mapper.indexToX(idx)
            let yVal = mapper.valueToY(v)
            let height = max(1.0, abs(yVal - zeroY))
            let y = v >= 0 ? min(yVal, zeroY - height) : zeroY
            let slot = snappedSlot(index: idx, viewport: viewport)
            return SubChartBarItem(
                rect: CGRect(x: cx - viewport.geometry.candleWidth * 0.5, y: y, width: viewport.geometry.candleWidth, height: height),
                colorRole: v >= 0 ? .macdBarPositive : .macdBarNegative,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            )
        }
        let difPts = base.indices.map { CGPoint(x: mapper.indexToX($0), y: mapper.valueToY(series.dif[$0])) }
        let deaPts = base.indices.map { CGPoint(x: mapper.indexToX($0), y: mapper.valueToY(series.dea[$0])) }
        let polylines = [
            SubChartPolyline(colorRole: .macdDIF, segments: difPts.count >= 2 ? [difPts] : [], lineWidth: 1.3),
            SubChartPolyline(colorRole: .macdDEA, segments: deaPts.count >= 2 ? [deaPts] : [], lineWidth: 1.3)
        ]
        return SubChartRenderData(
            slotIndex: 1,
            type: .macd,
            frame: frame,
            plotFrame: frame,
            valueRange: range,
            zeroLineY: zeroY,
            referenceLines: [],
            bars: bars,
            polylines: polylines,
            axisLabels: []
        )
    }

    private static func computePreviewMACD(closes: [Double]) -> (dif: [Double], dea: [Double], bar: [Double]) {
        guard let first = closes.first else { return ([], [], []) }
        var ema12 = first
        var ema26 = first
        var dea = 0.0
        let k12 = 2.0 / 13.0
        let k26 = 2.0 / 27.0
        let k9 = 2.0 / 10.0
        var difArr: [Double] = []
        var deaArr: [Double] = []
        var barArr: [Double] = []
        for idx in closes.indices {
            let c = closes[idx]
            ema12 = idx == 0 ? c : c * k12 + ema12 * (1.0 - k12)
            ema26 = idx == 0 ? c : c * k26 + ema26 * (1.0 - k26)
            let dif = ema12 - ema26
            dea = idx == 0 ? dif : dif * k9 + dea * (1.0 - k9)
            difArr.append(dif)
            deaArr.append(dea)
            barArr.append((dif - dea) * 2.0)
        }
        return (difArr, deaArr, barArr)
    }

    private static func snappedSlot(index: Int, viewport: ChartViewport) -> (minX: CGFloat, maxX: CGFloat) {
        let step = viewport.geometry.candleStep
        let scale: CGFloat = 2.0
        let rel = CGFloat(index - viewport.startIndex)
        let x0 = (((rel - 0.5) * step + viewport.pixelShift) * scale).rounded(.toNearestOrAwayFromZero) / scale
        let x1 = (((rel + 0.5) * step + viewport.pixelShift) * scale).rounded(.toNearestOrAwayFromZero) / scale
        return (x0, max(x0 + 0.5, x1))
    }
}
