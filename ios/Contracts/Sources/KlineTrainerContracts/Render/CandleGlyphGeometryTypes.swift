// Kline Trainer Swift Contracts — K 线 12 种形态纯几何数据结构与数组汇总接口
// 与流式布局生成器 CandleGlyphLayout 配对，供纯几何单测与轻量宿主视图直接消费。

import CoreGraphics
import Foundation

// MARK: - 纯几何原语

public struct CandleLineSegment: Equatable, Sendable {
    public let start: CGPoint
    public let end: CGPoint

    public init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }
}

public struct ClassicCandleGlyph: Equatable, Sendable {
    public let bodyRect: CGRect
    public let fullWick: CandleLineSegment?
    public let upperWick: CandleLineSegment?
    public let lowerWick: CandleLineSegment?
    public let isUp: Bool
    public let isHollow: Bool
    public let showsWick: Bool
}

public struct OHLCBarGlyph: Equatable, Sendable {
    public let spine: CandleLineSegment
    public let openTick: CandleLineSegment
    public let closeTick: CandleLineSegment
    public let lineWidth: CGFloat
    public let isUp: Bool
}

public struct WaterfallBlockGlyph: Equatable, Sendable {
    public let rect: CGRect
    public let isUp: Bool
}

public struct CapsuleGlyph: Equatable, Sendable {
    public let outerRect: CGRect
    public let innerRect: CGRect
    public let cornerRadius: CGFloat
    public let isUp: Bool
}

public struct DumbbellGlyph: Equatable, Sendable {
    public let spine: CandleLineSegment
    public let stem: CandleLineSegment
    public let stemLineWidth: CGFloat
    public let openCenter: CGPoint
    public let openRadius: CGFloat
    public let closeCenter: CGPoint
    public let closeRadius: CGFloat
    public let isUp: Bool
}

public struct EllipseBubbleGlyph: Equatable, Sendable {
    public let rect: CGRect
    public let isUp: Bool
}

public struct CylinderGlyph: Equatable, Sendable {
    public let rect: CGRect
    public let cornerRadius: CGFloat
    public let isUp: Bool
}

public struct StepRibbonItem: Equatable, Sendable {
    public let block: WaterfallBlockGlyph
    public let stepStart: CGPoint
    public let stepEnd: CGPoint
    public let startsNewRun: Bool
}

public struct StepRibbonLayout: Equatable, Sendable {
    public let blocks: [WaterfallBlockGlyph]
    public let stepRuns: [[CGPoint]]

    public var stepPoints: [CGPoint] {
        stepRuns.flatMap { $0 }
    }
}

// MARK: - 数组汇总接口（纯几何测试与轻量消费复用）

extension CandleGlyphLayout {
    public static func classicGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        style: CandleGlyphStyle
    ) -> [ClassicCandleGlyph] {
        var result: [ClassicCandleGlyph] = []
        result.reserveCapacity(candles.count)
        forEachClassicGlyph(for: candles, mapper: mapper, style: style) { result.append($0) }
        return result
    }

    public static func ohlcBarGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [OHLCBarGlyph] {
        var result: [OHLCBarGlyph] = []
        result.reserveCapacity(candles.count)
        forEachOHLCBarGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func waterfallBlockGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [WaterfallBlockGlyph] {
        var result: [WaterfallBlockGlyph] = []
        result.reserveCapacity(candles.count)
        forEachWaterfallBlockGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func capsuleGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [CapsuleGlyph] {
        var result: [CapsuleGlyph] = []
        result.reserveCapacity(candles.count)
        forEachCapsuleGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func dumbbellGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [DumbbellGlyph] {
        var result: [DumbbellGlyph] = []
        result.reserveCapacity(candles.count)
        forEachDumbbellGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func ellipseBubbleGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [EllipseBubbleGlyph] {
        var result: [EllipseBubbleGlyph] = []
        result.reserveCapacity(candles.count)
        forEachEllipseBubbleGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func cylinderGlyphs(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> [CylinderGlyph] {
        var result: [CylinderGlyph] = []
        result.reserveCapacity(candles.count)
        forEachCylinderGlyph(for: candles, mapper: mapper) { result.append($0) }
        return result
    }

    public static func stepRibbonLayout(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper
    ) -> StepRibbonLayout {
        var blocks: [WaterfallBlockGlyph] = []
        var stepRuns: [[CGPoint]] = []
        blocks.reserveCapacity(candles.count)

        forEachStepRibbonItem(for: candles, mapper: mapper) { item in
            blocks.append(item.block)
            if item.startsNewRun || stepRuns.isEmpty {
                stepRuns.append([item.stepStart, item.stepEnd])
            } else {
                stepRuns[stepRuns.count - 1].append(item.stepStart)
                stepRuns[stepRuns.count - 1].append(item.stepEnd)
            }
        }
        return StepRibbonLayout(blocks: blocks, stepRuns: stepRuns)
    }
}
