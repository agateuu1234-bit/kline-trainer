// Kline Trainer Swift Contracts — 副图 7 种形态纯几何布局引擎（平台无关）
// 本文件不 import UIKit：所有几何与边界退化均在 host `swift test` 直接断言。

import CoreGraphics
import Foundation

// MARK: - 纯几何原语

public struct SubChartBarSample: Equatable, Sendable {
    public let index: Int
    public let startsNewRun: Bool
    public let centerX: CGFloat
    public let slotMinX: CGFloat
    public let slotMaxX: CGFloat
    public let tipY: CGFloat
    public let baselineY: CGFloat
    public let isPositive: Bool
    public let magnitude: CGFloat
    public let colorRole: IndicatorColorRole

    public var slotWidth: CGFloat {
        max(0, slotMaxX - slotMinX)
    }
}

public struct SubChartGaplessRect: Equatable, Sendable {
    public let rect: CGRect
    public let colorRole: IndicatorColorRole
    public let alpha: Double
}

public struct SubChartStepSegment: Equatable, Sendable {
    public let prevTipY: CGFloat?
    public let startX: CGFloat
    public let endX: CGFloat
    public let tipY: CGFloat
    public let colorRole: IndicatorColorRole
}

public struct SubChartStepRun: Equatable, Sendable {
    public let polygonPoints: [CGPoint]
    public let positivePolygonPoints: [CGPoint]
    public let negativePolygonPoints: [CGPoint]
    public let segments: [SubChartStepSegment]
}

public struct SubChartMountainSegment: Equatable, Sendable {
    public let start: CGPoint
    public let end: CGPoint
    public let colorRole: IndicatorColorRole
}

public struct SubChartMountainRun: Equatable, Sendable {
    public let polygonPoints: [CGPoint]
    public let positivePolygonPoints: [CGPoint]
    public let negativePolygonPoints: [CGPoint]
    public let topSegments: [SubChartMountainSegment]
}

public struct SubChartSymWaveRun: Equatable, Sendable {
    public let unipolarBandPoints: [CGPoint]
    public let unipolarUpperSegments: [SubChartMountainSegment]
    public let unipolarLowerSegments: [SubChartMountainSegment]
    public let bipolarPositivePoints: [CGPoint]
    public let bipolarNegativePoints: [CGPoint]
    public let bipolarContourSegments: [SubChartMountainSegment]
}

public struct SubChartLollipopPin: Equatable, Sendable {
    public let stemStart: CGPoint
    public let stemEnd: CGPoint
    public let headCenter: CGPoint
    public let headRadius: CGFloat
    public let colorRole: IndicatorColorRole
}

// MARK: - 副图 7 种形态纯几何布局生成器

public enum SubChartBarLayout {
    public static func normalizedSamples(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartBarSample] {
        guard plotFrame.width.isFinite, plotFrame.height.isFinite,
              plotFrame.width > 0, plotFrame.height > 0, !bars.isEmpty else {
            return []
        }
        let scale = (displayScale.isFinite && displayScale > 0) ? displayScale : 2.0
        let minPx = 1.0 / scale
        let validBars = finiteBars(from: bars)
        guard !validBars.isEmpty else { return [] }

        let fallbackStep = inferFallbackStep(validBars: validBars)
        var samples: [SubChartBarSample] = []
        samples.reserveCapacity(validBars.count)
        var previousIndex: Int?

        for i in validBars.indices {
            let entry = validBars[i]
            let bar = entry.bar
            let barIndex = bar.barIndex ?? entry.offset
            let startsNewRun = previousIndex.map { barIndex - $0 != 1 } ?? true
            previousIndex = barIndex

            let bounds = resolvedSlotBounds(
                at: i, in: validBars, fallbackStep: fallbackStep, scale: scale, minPixel: minPx
            )
            let sample = buildSample(
                bar: bar,
                barIndex: barIndex,
                startsNewRun: startsNewRun,
                bounds: bounds,
                plotFrame: plotFrame,
                zeroLineY: zeroLineY
            )
            samples.append(sample)
        }
        return samples
    }

    public static func classicRects(from bars: [SubChartBarItem]) -> [SubChartGaplessRect] {
        bars.compactMap { bar in
            let r = bar.rect
            guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite,
                  r.width > 0, r.height > 0 else {
                return nil
            }
            return SubChartGaplessRect(rect: r, colorRole: bar.colorRole, alpha: 1.0)
        }
    }

    public static func tightGaplessRects(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartGaplessRect] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        let alpha = zeroLineY == nil ? SubChartBarAlpha.tightUnipolar : SubChartBarAlpha.tightBipolar
        return samples.map { s in
            let height = max(1.0, abs(s.baselineY - s.tipY))
            let y: CGFloat
            if zeroLineY == nil {
                y = s.baselineY - height
            } else {
                y = s.isPositive ? min(s.tipY, s.baselineY - height) : s.baselineY
            }
            let rect = CGRect(x: s.slotMinX, y: y, width: max(0.5, s.slotWidth), height: height)
            return SubChartGaplessRect(rect: rect, colorRole: s.colorRole, alpha: alpha)
        }
    }

    public static func gaplessStepRuns(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartStepRun] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        return splitRuns(samples).map { run in
            makeStepRun(run, zeroLineY: zeroLineY)
        }
    }

    public static func continuousMountainRuns(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartMountainRun] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        return splitRuns(samples).map { run in
            makeMountainRun(run, zeroLineY: zeroLineY)
        }
    }

    public static func symmetricZeroWaveRuns(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartSymWaveRun] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        let maxMag = maxMagnitude(in: samples)
        let midY = plotFrame.midY
        let halfMax = plotFrame.height * 0.44
        return splitRuns(samples).map { run in
            makeSymWaveRun(run, zeroLineY: zeroLineY, midY: midY, halfMax: halfMax, maxMag: maxMag)
        }
    }

    public static func heatmapCells(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartGaplessRect] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        guard !samples.isEmpty else { return [] }
        let maxMag = maxMagnitude(in: samples)
        let stripH: CGFloat
        let y0: CGFloat
        if let zeroY = zeroLineY, zeroY.isFinite {
            stripH = min(18.0, plotFrame.height * 0.32)
            let clampedMin = plotFrame.minY
            let clampedMax = max(plotFrame.minY, plotFrame.maxY - stripH)
            y0 = min(max(zeroY - stripH * 0.5, clampedMin), clampedMax)
        } else {
            stripH = min(26.0, plotFrame.height * 0.52)
            y0 = plotFrame.minY + (plotFrame.height - stripH) * 0.5
        }

        return samples.map { s in
            let alpha: Double
            if zeroLineY != nil {
                let ratio = maxMag > 0 ? min(1.0, Double(s.magnitude) / (Double(maxMag) * 0.55)) : 0.0
                alpha = 0.12 + 0.72 * ratio
            } else {
                let ratio = maxMag > 0 ? min(1.0, Double(s.magnitude) / Double(maxMag)) : 0.0
                alpha = 0.14 + 0.82 * pow(ratio, 0.85)
            }
            let rect = CGRect(x: s.slotMinX, y: y0, width: max(0.5, s.slotWidth), height: max(1.0, stripH))
            return SubChartGaplessRect(rect: rect, colorRole: s.colorRole, alpha: alpha)
        }
    }

    public static func lollipopPins(
        bars: [SubChartBarItem],
        plotFrame: CGRect,
        zeroLineY: CGFloat?,
        displayScale: CGFloat = 2.0
    ) -> [SubChartLollipopPin] {
        let samples = normalizedSamples(bars: bars, plotFrame: plotFrame, zeroLineY: zeroLineY, displayScale: displayScale)
        let capRatio: CGFloat = zeroLineY == nil ? 0.20 : 0.18
        let maxR: CGFloat = zeroLineY == nil ? 2.6 : 2.3
        let minR: CGFloat = zeroLineY == nil ? 1.3 : 1.2
        return samples.map { s in
            let slotCap = max(0.7, s.slotWidth * 0.45)
            let radius = min(max(minR, min(maxR, s.slotWidth * capRatio)), slotCap)
            return SubChartLollipopPin(
                stemStart: CGPoint(x: s.centerX, y: s.baselineY),
                stemEnd: CGPoint(x: s.centerX, y: s.tipY),
                headCenter: CGPoint(x: s.centerX, y: s.tipY),
                headRadius: radius,
                colorRole: s.colorRole
            )
        }
    }
}

// MARK: - 内部几何辅助

private extension SubChartBarLayout {
    struct IndexedBar {
        let offset: Int
        let bar: SubChartBarItem
    }

    static func finiteBars(from bars: [SubChartBarItem]) -> [IndexedBar] {
        var out: [IndexedBar] = []
        out.reserveCapacity(bars.count)
        for (offset, bar) in bars.enumerated() {
            let r = bar.rect
            guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite,
                  r.width > 0, r.height > 0 else {
                continue
            }
            if let v = bar.numericValue, !v.isFinite { continue }
            out.append(IndexedBar(offset: offset, bar: bar))
        }
        return out
    }

    static func inferFallbackStep(validBars: [IndexedBar]) -> CGFloat {
        if validBars.count >= 2 {
            let step = validBars[1].bar.rect.midX - validBars[0].bar.rect.midX
            if step.isFinite, step > 0 { return step }
        }
        return max(1.0, validBars[0].bar.rect.width / 0.7)
    }

    static func resolvedSlotBounds(
        at idx: Int,
        in validBars: [IndexedBar],
        fallbackStep: CGFloat,
        scale: CGFloat,
        minPixel: CGFloat
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let bar = validBars[idx].bar
        if let minX = bar.slotMinX, let maxX = bar.slotMaxX,
           minX.isFinite, maxX.isFinite, maxX > minX {
            return (minX, maxX)
        }
        let cx = bar.rect.midX
        let half = fallbackStep * 0.5
        let raw0 = (idx > 0) ? (validBars[idx - 1].bar.rect.midX + cx) * 0.5 : (cx - half)
        let raw1 = (idx + 1 < validBars.count) ? (cx + validBars[idx + 1].bar.rect.midX) * 0.5 : (cx + half)
        let x0 = (raw0 * scale).rounded(.toNearestOrAwayFromZero) / scale
        let x1 = (raw1 * scale).rounded(.toNearestOrAwayFromZero) / scale
        return (x0, max(x0 + minPixel, x1))
    }

    static func buildSample(
        bar: SubChartBarItem,
        barIndex: Int,
        startsNewRun: Bool,
        bounds: (minX: CGFloat, maxX: CGFloat),
        plotFrame: CGRect,
        zeroLineY: CGFloat?
    ) -> SubChartBarSample {
        let baselineY = (zeroLineY != nil && zeroLineY?.isFinite == true) ? (zeroLineY ?? plotFrame.maxY) : plotFrame.maxY
        let isPositive: Bool
        if let zeroY = zeroLineY, zeroY.isFinite {
            if let num = bar.numericValue {
                isPositive = num >= 0
            } else {
                isPositive = bar.rect.midY <= zeroY
            }
        } else {
            isPositive = bar.colorRole == .candleUp || bar.colorRole == .macdBarPositive
        }

        let tipY: CGFloat
        if let num = bar.numericValue, num == 0 {
            tipY = baselineY
        } else if zeroLineY != nil {
            tipY = isPositive ? bar.rect.minY : bar.rect.maxY
        } else {
            tipY = bar.rect.minY
        }

        return SubChartBarSample(
            index: barIndex,
            startsNewRun: startsNewRun,
            centerX: bar.rect.midX,
            slotMinX: bounds.minX,
            slotMaxX: bounds.maxX,
            tipY: tipY,
            baselineY: baselineY,
            isPositive: isPositive,
            magnitude: abs(baselineY - tipY),
            colorRole: bar.colorRole
        )
    }

    static func splitRuns(_ samples: [SubChartBarSample]) -> [[SubChartBarSample]] {
        var runs: [[SubChartBarSample]] = []
        var current: [SubChartBarSample] = []
        for s in samples {
            if s.startsNewRun && !current.isEmpty {
                runs.append(current)
                current = []
            }
            current.append(s)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func maxMagnitude(in samples: [SubChartBarSample]) -> CGFloat {
        samples.reduce(CGFloat(0)) { max($0, $1.magnitude) }
    }

    static func makeStepRun(_ run: [SubChartBarSample], zeroLineY: CGFloat?) -> SubChartStepRun {
        let base = run[0].baselineY
        var fullPoly: [CGPoint] = [CGPoint(x: run[0].slotMinX, y: base)]
        var posPoly: [CGPoint] = [CGPoint(x: run[0].slotMinX, y: base)]
        var negPoly: [CGPoint] = [CGPoint(x: run[0].slotMinX, y: base)]
        var segments: [SubChartStepSegment] = []

        for idx in run.indices {
            let s = run[idx]
            fullPoly.append(CGPoint(x: s.slotMinX, y: s.tipY))
            fullPoly.append(CGPoint(x: s.slotMaxX, y: s.tipY))
            if zeroLineY != nil {
                let posY = min(base, s.tipY)
                let negY = max(base, s.tipY)
                posPoly.append(CGPoint(x: s.slotMinX, y: posY))
                posPoly.append(CGPoint(x: s.slotMaxX, y: posY))
                negPoly.append(CGPoint(x: s.slotMinX, y: negY))
                negPoly.append(CGPoint(x: s.slotMaxX, y: negY))
            }
            let prevY = idx > 0 ? run[idx - 1].tipY : nil
            segments.append(SubChartStepSegment(
                prevTipY: prevY,
                startX: s.slotMinX,
                endX: s.slotMaxX,
                tipY: s.tipY,
                colorRole: s.colorRole
            ))
        }
        let endX = run[run.count - 1].slotMaxX
        fullPoly.append(CGPoint(x: endX, y: base))
        if zeroLineY != nil {
            posPoly.append(CGPoint(x: endX, y: base))
            negPoly.append(CGPoint(x: endX, y: base))
        }
        return SubChartStepRun(
            polygonPoints: fullPoly,
            positivePolygonPoints: zeroLineY != nil ? posPoly : [],
            negativePolygonPoints: zeroLineY != nil ? negPoly : [],
            segments: segments
        )
    }

    static func makeMountainRun(_ run: [SubChartBarSample], zeroLineY: CGFloat?) -> SubChartMountainRun {
        let base = run[0].baselineY
        var fullPoly: [CGPoint] = [CGPoint(x: run[0].centerX, y: base)]
        var posPoly: [CGPoint] = [CGPoint(x: run[0].centerX, y: base)]
        var negPoly: [CGPoint] = [CGPoint(x: run[0].centerX, y: base)]
        var topSegs: [SubChartMountainSegment] = []

        for idx in run.indices {
            let s = run[idx]
            fullPoly.append(CGPoint(x: s.centerX, y: s.tipY))
            if zeroLineY != nil {
                posPoly.append(CGPoint(x: s.centerX, y: min(base, s.tipY)))
                negPoly.append(CGPoint(x: s.centerX, y: max(base, s.tipY)))
            }
            if idx > 0 {
                let prev = run[idx - 1]
                topSegs.append(SubChartMountainSegment(
                    start: CGPoint(x: prev.centerX, y: prev.tipY),
                    end: CGPoint(x: s.centerX, y: s.tipY),
                    colorRole: s.colorRole
                ))
            }
        }
        let lastX = run[run.count - 1].centerX
        fullPoly.append(CGPoint(x: lastX, y: base))
        if zeroLineY != nil {
            posPoly.append(CGPoint(x: lastX, y: base))
            negPoly.append(CGPoint(x: lastX, y: base))
        }
        return SubChartMountainRun(
            polygonPoints: fullPoly,
            positivePolygonPoints: zeroLineY != nil ? posPoly : [],
            negativePolygonPoints: zeroLineY != nil ? negPoly : [],
            topSegments: topSegs
        )
    }

    static func makeSymWaveRun(
        _ run: [SubChartBarSample],
        zeroLineY: CGFloat?,
        midY: CGFloat,
        halfMax: CGFloat,
        maxMag: CGFloat
    ) -> SubChartSymWaveRun {
        if zeroLineY != nil {
            let mountain = makeMountainRun(run, zeroLineY: zeroLineY)
            return SubChartSymWaveRun(
                unipolarBandPoints: [],
                unipolarUpperSegments: [],
                unipolarLowerSegments: [],
                bipolarPositivePoints: mountain.positivePolygonPoints,
                bipolarNegativePoints: mountain.negativePolygonPoints,
                bipolarContourSegments: mountain.topSegments
            )
        }
        let amps: [CGFloat] = run.map { s in
            maxMag > 0 ? (s.magnitude / maxMag) * halfMax : 0
        }
        var band: [CGPoint] = []
        band.reserveCapacity(run.count * 2)
        for idx in run.indices {
            band.append(CGPoint(x: run[idx].centerX, y: midY - amps[idx]))
        }
        for idx in run.indices.reversed() {
            band.append(CGPoint(x: run[idx].centerX, y: midY + amps[idx]))
        }
        var upperSegs: [SubChartMountainSegment] = []
        var lowerSegs: [SubChartMountainSegment] = []
        for idx in 1..<run.count {
            let p = run[idx - 1]
            let c = run[idx]
            upperSegs.append(SubChartMountainSegment(
                start: CGPoint(x: p.centerX, y: midY - amps[idx - 1]),
                end: CGPoint(x: c.centerX, y: midY - amps[idx]),
                colorRole: c.colorRole
            ))
            lowerSegs.append(SubChartMountainSegment(
                start: CGPoint(x: p.centerX, y: midY + amps[idx - 1]),
                end: CGPoint(x: c.centerX, y: midY + amps[idx]),
                colorRole: c.colorRole
            ))
        }
        return SubChartSymWaveRun(
            unipolarBandPoints: band,
            unipolarUpperSegments: upperSegs,
            unipolarLowerSegments: lowerSegs,
            bipolarPositivePoints: [],
            bipolarNegativePoints: [],
            bipolarContourSegments: []
        )
    }
}
