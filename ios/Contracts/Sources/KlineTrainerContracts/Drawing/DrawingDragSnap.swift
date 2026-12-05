// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md（D192）

import CoreGraphics
import Foundation

public enum DrawingSnapKind: String, Equatable, Sendable {
    case high
    case low
}

public struct DrawingSnapMatch: Equatable, Sendable {
    public let candleIndex: Int
    public let kind: DrawingSnapKind
    public let price: Double

    public init(candleIndex: Int, kind: DrawingSnapKind, price: Double) {
        self.candleIndex = candleIndex
        self.kind = kind
        self.price = price
    }

    public var badgeText: String {
        let tag = (kind == .high) ? "H" : "L"
        return String(format: "吸附 %@ %.2f", tag, price)
    }
}

public struct DrawingLoupeFocus: Equatable, Sendable {
    public let focalCandleIndex: Double
    public let focalPrice: Double
    public let draggingNodeIndex: Int?
    public let showCycleVerticalGuide: Bool

    public init(
        focalCandleIndex: Double,
        focalPrice: Double,
        draggingNodeIndex: Int?,
        showCycleVerticalGuide: Bool = false
    ) {
        self.focalCandleIndex = focalCandleIndex
        self.focalPrice = focalPrice
        self.draggingNodeIndex = draggingNodeIndex
        self.showCycleVerticalGuide = showCycleVerticalGuide
    }
}

public struct ResolvedNodeDrag: Equatable, Sendable {
    public let payload: DrawingSession.NodeDragPayload
    public let snapMatch: DrawingSnapMatch?
    public let quantizedCandleDelta: Int?
    public let loupeFocus: DrawingLoupeFocus?

    public init(
        payload: DrawingSession.NodeDragPayload,
        snapMatch: DrawingSnapMatch? = nil,
        quantizedCandleDelta: Int? = nil,
        loupeFocus: DrawingLoupeFocus? = nil
    ) {
        self.payload = payload
        self.snapMatch = snapMatch
        self.quantizedCandleDelta = quantizedCandleDelta
        self.loupeFocus = loupeFocus
    }
}

public enum DrawingDragSnap {
    public static let snapRadiusPt: CGFloat = 12.0
    public static let verticalGridStepPt: CGFloat = 5.0
    public static let loupeMagnification: CGFloat = 2.2

    /// 垂直屏幕位移按等距步进（默认 5pt）预先量化；零与非有限输入返回 0，确保 D134d 零偏移与死区逐位幂等。
    public static func quantizeVerticalTranslation(
        _ dy: CGFloat,
        stepPt: CGFloat = verticalGridStepPt
    ) -> CGFloat {
        guard dy.isFinite, dy != 0 else { return 0 }
        guard stepPt.isFinite, stepPt > 0 else { return dy }
        let rounded = (dy / stepPt).rounded(.toNearestOrAwayFromZero) * stepPt
        return rounded.isFinite ? rounded : 0
    }

    /// 无状态 2D 屏幕欧氏距离磁吸：仅匹配已揭示 `visibleCandles` 的 `high`/`low`，确定性破平局（距小 -> index小 -> .high）。
    public static func nearestHighLowSnap(
        targetPoint: CGPoint,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        mapper: CoordinateMapper,
        thresholdPt: CGFloat = snapRadiusPt
    ) -> DrawingSnapMatch? {
        guard targetPoint.x.isFinite, targetPoint.y.isFinite,
              thresholdPt.isFinite, thresholdPt > 0,
              !visibleCandles.isEmpty,
              mapper.viewport.mainChartFrame.width > 0,
              mapper.viewport.mainChartFrame.height > 0,
              mapper.viewport.geometry.candleStep > 0 else {
            return nil
        }

        let priceSpan = mapper.viewport.priceRange.max - mapper.viewport.priceRange.min
        guard priceSpan.isFinite, priceSpan > 0 else { return nil }

        var bestMatch: DrawingSnapMatch?
        var bestDistance: CGFloat = .infinity

        for (offset, candle) in visibleCandles.enumerated() {
            let candleIndex = startIndex + offset
            let x = mapper.indexToX(candleIndex)
            guard x.isFinite else { continue }

            considerCandidate(
                price: candle.high, kind: .high, candleIndex: candleIndex, x: x,
                targetPoint: targetPoint, mapper: mapper, thresholdPt: thresholdPt,
                bestMatch: &bestMatch, bestDistance: &bestDistance
            )
            considerCandidate(
                price: candle.low, kind: .low, candleIndex: candleIndex, x: x,
                targetPoint: targetPoint, mapper: mapper, thresholdPt: thresholdPt,
                bestMatch: &bestMatch, bestDistance: &bestDistance
            )
        }

        return bestMatch
    }

    private static func considerCandidate(
        price: Double,
        kind: DrawingSnapKind,
        candleIndex: Int,
        x: CGFloat,
        targetPoint: CGPoint,
        mapper: CoordinateMapper,
        thresholdPt: CGFloat,
        bestMatch: inout DrawingSnapMatch?,
        bestDistance: inout CGFloat
    ) {
        guard price.isFinite else { return }
        let y = mapper.priceToY(price)
        guard y.isFinite else { return }
        let dist = hypot(x - targetPoint.x, y - targetPoint.y)
        guard dist.isFinite, dist <= thresholdPt else { return }

        if isBetterCandidate(
            distance: dist, candleIndex: candleIndex, kind: kind,
            than: bestMatch, bestDistance: bestDistance
        ) {
            bestDistance = dist
            bestMatch = DrawingSnapMatch(candleIndex: candleIndex, kind: kind, price: price)
        }
    }

    private static func isBetterCandidate(
        distance: CGFloat,
        candleIndex: Int,
        kind: DrawingSnapKind,
        than current: DrawingSnapMatch?,
        bestDistance: CGFloat
    ) -> Bool {
        guard let current else { return true }
        if distance < bestDistance { return true }
        if distance > bestDistance { return false }
        if candleIndex != current.candleIndex { return candleIndex < current.candleIndex }
        return kind == .high && current.kind == .low
    }
}
