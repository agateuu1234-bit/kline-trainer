// Kline Trainer Swift Contracts — K 线 7 种非柱状形态纯几何流式布局（平台无关）
// 本文件不 import UIKit：所有几何均在 host `swift test` 直接断言。

import CoreGraphics
import Foundation

// MARK: - 7 种非柱状形态纯几何原语

public struct ExtremeEnvelopeSample: Equatable, Sendable {
    public let centerX: CGFloat
    public let yHigh: CGFloat
    public let yLow: CGFloat
    public let yClose: CGFloat
    public let isUpFromPrevious: Bool
}

public struct ExtremeEnvelopeRun: Equatable, Sendable {
    public let samples: [ExtremeEnvelopeSample]
}

public struct OpenCloseRibbonSample: Equatable, Sendable {
    public let centerX: CGFloat
    public let yOpen: CGFloat
    public let yHigh: CGFloat
    public let yLow: CGFloat
    public let yClose: CGFloat
    public let isUp: Bool
    public let extremeDotRadius: CGFloat
}

public struct OpenCloseRibbonRun: Equatable, Sendable {
    public let samples: [OpenCloseRibbonSample]
}

public struct CloseLineExtremeDotSample: Equatable, Sendable {
    public let centerX: CGFloat
    public let yHigh: CGFloat
    public let yLow: CGFloat
    public let yClose: CGFloat
    public let isBarUp: Bool
    public let isUpFromPrevious: Bool
    public let dotRadius: CGFloat
}

public struct CloseLineExtremeDotRun: Equatable, Sendable {
    public let samples: [CloseLineExtremeDotSample]
}

public struct ECGPathBar: Equatable, Sendable {
    public let previousCloseEnd: CGPoint?
    public let openPoint: CGPoint
    public let firstExtremePoint: CGPoint
    public let secondExtremePoint: CGPoint
    public let closePoint: CGPoint
    public let isUp: Bool
}

public struct StatisticalErrorBarGlyph: Equatable, Sendable {
    public let spine: CandleLineSegment
    public let topCap: CandleLineSegment
    public let bottomCap: CandleLineSegment
    public let openCenter: CGPoint
    public let openRadius: CGFloat
    public let closeCenter: CGPoint
    public let diamondRadius: CGFloat
    public let isUp: Bool
}

public struct HorizontalDashGlyph: Equatable, Sendable {
    public let highDotCenter: CGPoint
    public let lowDotCenter: CGPoint
    public let dotRadius: CGFloat
    public let openDash: CandleLineSegment
    public let closeDash: CandleLineSegment
    public let closeLineWidth: CGFloat
    public let isUp: Bool
}

public struct DirectionalChevronGlyph: Equatable, Sendable {
    public let highDotCenter: CGPoint
    public let lowDotCenter: CGPoint
    public let dotRadius: CGFloat
    public let leftPoint: CGPoint
    public let tipPoint: CGPoint
    public let rightPoint: CGPoint
    public let lineWidth: CGFloat
    public let isUp: Bool
}

// MARK: - 7 种非柱状形态流式与数组布局

extension CandleGlyphLayout {
    public static func extremeEnvelopeRuns(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [ExtremeEnvelopeRun] {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return [] }
        var runs: [ExtremeEnvelopeRun] = []
        var current: [ExtremeEnvelopeSample] = []
        var prevClose: Double?

        for index in candles.indices {
            let c = candles[index]
            guard let m = mapFullCandle(c, index: index, mapper: mapper) else {
                if !current.isEmpty {
                    runs.append(ExtremeEnvelopeRun(samples: current))
                    current = []
                }
                prevClose = nil
                continue
            }
            let isUp = prevClose.map { c.close >= $0 } ?? m.isUp
            current.append(ExtremeEnvelopeSample(
                centerX: m.cx, yHigh: m.yHigh, yLow: m.yLow, yClose: m.yClose, isUpFromPrevious: isUp
            ))
            prevClose = c.close
        }
        if !current.isEmpty {
            runs.append(ExtremeEnvelopeRun(samples: current))
        }
        return runs
    }

    public static func openCloseRibbonRuns(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [OpenCloseRibbonRun] {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return [] }
        let dotR = max(0.9, min(1.5, metrics.step * 0.12))
        var runs: [OpenCloseRibbonRun] = []
        var current: [OpenCloseRibbonSample] = []

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else {
                if !current.isEmpty {
                    runs.append(OpenCloseRibbonRun(samples: current))
                    current = []
                }
                continue
            }
            current.append(OpenCloseRibbonSample(
                centerX: m.cx,
                yOpen: m.yOpen,
                yHigh: m.yHigh,
                yLow: m.yLow,
                yClose: m.yClose,
                isUp: m.isUp,
                extremeDotRadius: dotR
            ))
        }
        if !current.isEmpty {
            runs.append(OpenCloseRibbonRun(samples: current))
        }
        return runs
    }

    public static func closeLineExtremeDotRuns(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [CloseLineExtremeDotRun] {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return [] }
        let dotR = max(1.2, min(2.2, metrics.step * 0.16))
        var runs: [CloseLineExtremeDotRun] = []
        var current: [CloseLineExtremeDotSample] = []
        var prevClose: Double?

        for index in candles.indices {
            let c = candles[index]
            guard let m = mapFullCandle(c, index: index, mapper: mapper) else {
                if !current.isEmpty {
                    runs.append(CloseLineExtremeDotRun(samples: current))
                    current = []
                }
                prevClose = nil
                continue
            }
            let isUpFromPrev = prevClose.map { c.close >= $0 } ?? m.isUp
            current.append(CloseLineExtremeDotSample(
                centerX: m.cx,
                yHigh: m.yHigh,
                yLow: m.yLow,
                yClose: m.yClose,
                isBarUp: m.isUp,
                isUpFromPrevious: isUpFromPrev,
                dotRadius: dotR
            ))
            prevClose = c.close
        }
        if !current.isEmpty {
            runs.append(CloseLineExtremeDotRun(samples: current))
        }
        return runs
    }

    public static func forEachECGPathBar(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (ECGPathBar) -> Void
    ) {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return }
        let dx = max(0.35, metrics.step * 0.28)
        var previousCloseEnd: CGPoint?

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else {
                previousCloseEnd = nil
                continue
            }
            let openPt = CGPoint(x: m.cx - dx, y: m.yOpen)
            let firstEx = CGPoint(x: m.cx - dx * 0.35, y: m.isUp ? m.yLow : m.yHigh)
            let secondEx = CGPoint(x: m.cx + dx * 0.35, y: m.isUp ? m.yHigh : m.yLow)
            let closePt = CGPoint(x: m.cx + dx, y: m.yClose)
            body(ECGPathBar(
                previousCloseEnd: previousCloseEnd,
                openPoint: openPt,
                firstExtremePoint: firstEx,
                secondExtremePoint: secondEx,
                closePoint: closePt,
                isUp: m.isUp
            ))
            previousCloseEnd = closePt
        }
    }

    public static func ecgPathBars(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [ECGPathBar] {
        var result: [ECGPathBar] = []
        result.reserveCapacity(candles.count)
        forEachECGPathBar(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func forEachStatisticalErrorBarGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (StatisticalErrorBarGlyph) -> Void
    ) {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return }
        let maxHalf = max(0.6, metrics.step * 0.45)
        let capHalf = min(max(1.2, min(4.0, metrics.step * 0.26)), maxHalf)
        let diaRadius = min(max(1.6, min(3.6, metrics.step * 0.24)), maxHalf)
        let openRadius = max(0.9, diaRadius * 0.55)

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else { continue }
            let yTop = min(m.yHigh, m.yLow)
            let yBot = max(m.yHigh, m.yLow)
            body(StatisticalErrorBarGlyph(
                spine: CandleLineSegment(start: CGPoint(x: m.cx, y: yTop), end: CGPoint(x: m.cx, y: yBot)),
                topCap: CandleLineSegment(start: CGPoint(x: m.cx - capHalf, y: yTop), end: CGPoint(x: m.cx + capHalf, y: yTop)),
                bottomCap: CandleLineSegment(start: CGPoint(x: m.cx - capHalf, y: yBot), end: CGPoint(x: m.cx + capHalf, y: yBot)),
                openCenter: CGPoint(x: m.cx, y: m.yOpen),
                openRadius: openRadius,
                closeCenter: CGPoint(x: m.cx, y: m.yClose),
                diamondRadius: diaRadius,
                isUp: m.isUp
            ))
        }
    }

    public static func statisticalErrorBarGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [StatisticalErrorBarGlyph] {
        var result: [StatisticalErrorBarGlyph] = []
        result.reserveCapacity(candles.count)
        forEachStatisticalErrorBarGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func forEachHorizontalDashGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (HorizontalDashGlyph) -> Void
    ) {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return }
        let maxHalf = max(0.6, metrics.step * 0.45)
        let halfW = min(max(1.5, metrics.step * 0.36), maxHalf)
        let openW = min(halfW * 0.7, max(1.0, metrics.step * 0.22))
        let dotR = max(0.8, min(1.4, metrics.step * 0.1))
        let closeLineW = max(2.0, min(3.2, metrics.step * 0.25))

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else { continue }
            body(HorizontalDashGlyph(
                highDotCenter: CGPoint(x: m.cx, y: m.yHigh),
                lowDotCenter: CGPoint(x: m.cx, y: m.yLow),
                dotRadius: dotR,
                openDash: CandleLineSegment(start: CGPoint(x: m.cx - openW, y: m.yOpen), end: CGPoint(x: m.cx + openW, y: m.yOpen)),
                closeDash: CandleLineSegment(start: CGPoint(x: m.cx - halfW, y: m.yClose), end: CGPoint(x: m.cx + halfW, y: m.yClose)),
                closeLineWidth: closeLineW,
                isUp: m.isUp
            ))
        }
    }

    public static func horizontalDashGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [HorizontalDashGlyph] {
        var result: [HorizontalDashGlyph] = []
        result.reserveCapacity(candles.count)
        forEachHorizontalDashGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func forEachDirectionalChevronGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (DirectionalChevronGlyph) -> Void
    ) {
        guard let metrics = validatedMetrics(candles: candles, mapper: mapper) else { return }
        let maxHalf = max(0.6, metrics.step * 0.45)
        let szBase = min(max(1.8, min(4.8, metrics.step * 0.34)), maxHalf)
        let dotR = max(0.8, min(1.3, metrics.step * 0.1))
        var maxBody = 0.001
        for c in candles where c.open.isFinite && c.high.isFinite && c.low.isFinite && c.close.isFinite {
            maxBody = max(maxBody, abs(c.close - c.open))
        }

        for index in candles.indices {
            let c = candles[index]
            guard let m = mapFullCandle(c, index: index, mapper: mapper) else { continue }
            let amp = 0.55 + 0.55 * min(1.0, abs(c.close - c.open) / (maxBody * 0.7))
            let sz = szBase * CGFloat(amp)
            let midY = (m.yOpen + m.yClose) * 0.5
            let dySide = m.isUp ? sz * 0.45 : -sz * 0.45
            let dyTip = m.isUp ? -sz * 0.55 : sz * 0.55
            body(DirectionalChevronGlyph(
                highDotCenter: CGPoint(x: m.cx, y: m.yHigh),
                lowDotCenter: CGPoint(x: m.cx, y: m.yLow),
                dotRadius: dotR,
                leftPoint: CGPoint(x: m.cx - sz, y: midY + dySide),
                tipPoint: CGPoint(x: m.cx, y: midY + dyTip),
                rightPoint: CGPoint(x: m.cx + sz, y: midY + dySide),
                lineWidth: max(1.3, sz * 0.42),
                isUp: m.isUp
            ))
        }
    }

    public static func directionalChevronGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [DirectionalChevronGlyph] {
        var result: [DirectionalChevronGlyph] = []
        result.reserveCapacity(candles.count)
        forEachDirectionalChevronGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }
}
