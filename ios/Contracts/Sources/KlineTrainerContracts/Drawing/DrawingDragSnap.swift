// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md（D197）

import CoreGraphics
import Foundation

public enum DrawingSnapKind: String, CaseIterable, Equatable, Sendable {
    case high
    case low
    case open
    case close

    public var shortTag: String {
        switch self {
        case .high:  return "H"
        case .low:   return "L"
        case .open:  return "O"
        case .close: return "C"
        }
    }

    /// 同根 K 线等距破平局优先级：H > L > C > O
    public var tieBreakRank: Int {
        switch self {
        case .high:  return 0
        case .low:   return 1
        case .close: return 2
        case .open:  return 3
        }
    }
}

public struct DrawingSnapTargets: Equatable, Sendable {
    public var high: Bool
    public var low: Bool
    public var open: Bool
    public var close: Bool

    public static let all = DrawingSnapTargets(high: true, low: true, open: true, close: true)
    public static let none = DrawingSnapTargets(high: false, low: false, open: false, close: false)

    public init(high: Bool = true, low: Bool = true, open: Bool = true, close: Bool = true) {
        self.high = high
        self.low = low
        self.open = open
        self.close = close
    }

    public var isEmpty: Bool { !high && !low && !open && !close }

    public func contains(_ kind: DrawingSnapKind) -> Bool {
        switch kind {
        case .high:  return high
        case .low:   return low
        case .open:  return open
        case .close: return close
        }
    }

    public mutating func set(_ kind: DrawingSnapKind, enabled: Bool) {
        switch kind {
        case .high:  high = enabled
        case .low:   low = enabled
        case .open:  open = enabled
        case .close: close = enabled
        }
    }

    /// 按 H/L/O/C 固定顺序输出紧凑标签（如 "HL"、"OC"），供设置列表摘要展示。
    public var compactTag: String {
        var s = ""
        if high { s += "H" }
        if low { s += "L" }
        if open { s += "O" }
        if close { s += "C" }
        return s
    }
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
        String(format: "吸附 %@ %.2f", kind.shortTag, price)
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
    public static let minHorizontalSnapRadiusPt: CGFloat = 5.0
    public static let horizontalSnapStepRatio: CGFloat = 0.65
    public static let verticalDeadZonePt: CGFloat = 1.5
    public static let defaultLoupeMagnification: CGFloat = 2.2
    public static let loupeMagnificationRange: ClosedRange<CGFloat> = 1.5...3.5
    public static let loupeMagnificationStep: CGFloat = 0.1
    public static let loupeMagnification: CGFloat = defaultLoupeMagnification

    /// 将任意放大倍率归一化到 `[1.5, 3.5]` 的 `0.1` 步进档位；非有限值回落 `2.2`。
    public static func normalizedLoupeMagnification(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultLoupeMagnification }
        let clamped = min(max(value, loupeMagnificationRange.lowerBound), loupeMagnificationRange.upperBound)
        let stepped = (clamped * 10.0).rounded(.toNearestOrAwayFromZero) / 10.0
        guard stepped.isFinite else { return defaultLoupeMagnification }
        return min(max(stepped, loupeMagnificationRange.lowerBound), loupeMagnificationRange.upperBound)
    }

    /// 密集 K 线自适应横向吸附半径：保留纵向手感，同时横向收窄至单根步距的 0.65 倍（保底 5pt、上限 verticalThresholdPt），防止跨 5~6 根 K 线跳吸。
    public static func effectiveHorizontalSnapRadius(
        candleStep: CGFloat,
        verticalThresholdPt: CGFloat = snapRadiusPt
    ) -> CGFloat {
        guard candleStep.isFinite, candleStep > 0,
              verticalThresholdPt.isFinite, verticalThresholdPt > 0 else { return 0 }
        return min(verticalThresholdPt, max(candleStep * horizontalSnapStepRatio, minHorizontalSnapRadiusPt))
    }

    /// 垂直丝滑跟随：`|dy| <= 1.5pt` 微死区内归零保 D134d，越过死区从 0 连续线性起步。
    public static func smoothedVerticalTranslation(
        _ dy: CGFloat,
        deadZonePt: CGFloat = verticalDeadZonePt
    ) -> CGFloat {
        guard dy.isFinite, dy != 0 else { return 0 }
        guard deadZonePt.isFinite, deadZonePt > 0 else { return dy }
        if abs(dy) <= deadZonePt { return 0 }
        let shifted = dy > 0 ? (dy - deadZonePt) : (dy + deadZonePt)
        return shifted.isFinite ? shifted : 0
    }

    /// 无状态 2D 屏幕欧氏距离磁吸：扫描已揭示 `visibleCandles` 中已启用的 OHLC 价位，确定性破平局（距小 -> index小 -> H > L > C > O）。
    public static func nearestPriceSnap(
        targetPoint: CGPoint,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        mapper: CoordinateMapper,
        targets: DrawingSnapTargets = .all,
        thresholdPt: CGFloat = snapRadiusPt
    ) -> DrawingSnapMatch? {
        guard !targets.isEmpty,
              targetPoint.x.isFinite, targetPoint.y.isFinite,
              thresholdPt.isFinite, thresholdPt > 0,
              !visibleCandles.isEmpty,
              mapper.viewport.mainChartFrame.width > 0,
              mapper.viewport.mainChartFrame.height > 0,
              mapper.viewport.geometry.candleStep > 0 else {
            return nil
        }

        let priceSpan = mapper.viewport.priceRange.max - mapper.viewport.priceRange.min
        guard priceSpan.isFinite, priceSpan > 0 else { return nil }
        let horizontalThreshold = effectiveHorizontalSnapRadius(
            candleStep: mapper.viewport.geometry.candleStep,
            verticalThresholdPt: thresholdPt
        )
        guard horizontalThreshold > 0 else { return nil }

        var bestMatch: DrawingSnapMatch?
        var bestDistance: CGFloat = .infinity

        for (offset, candle) in visibleCandles.enumerated() {
            let candleIndex = startIndex + offset
            let x = mapper.indexToX(candleIndex)
            guard x.isFinite, abs(x - targetPoint.x) <= horizontalThreshold else { continue }

            let candidates: [(DrawingSnapKind, Double)] = [
                (.high, candle.high),
                (.low, candle.low),
                (.close, candle.close),
                (.open, candle.open)
            ]
            for (kind, price) in candidates where targets.contains(kind) {
                considerCandidate(
                    price: price, kind: kind, candleIndex: candleIndex, x: x,
                    targetPoint: targetPoint, mapper: mapper, thresholdPt: thresholdPt,
                    bestMatch: &bestMatch, bestDistance: &bestDistance
                )
            }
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
        return kind.tieBreakRank < current.kind.tieBreakRank
    }
}
