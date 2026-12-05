// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md（D194）

import CoreGraphics
import Foundation

public struct DrawingLoupeState: Equatable, Sendable {
    public let sourcePanel: PanelId
    public let scheme: AppColorScheme
    public let magnification: CGFloat
    public let sourceViewport: ChartViewport
    public let visibleCandles: ArraySlice<KLineCandle>
    public let drawings: [DrawingObject]
    public let draggingDrawingID: DrawingID?
    public let draggingNodeIndex: Int?
    public let focalCandleIndex: Double
    public let focalPrice: Double
    public let snapMatch: DrawingSnapMatch?
    public let showCycleVerticalGuide: Bool
    public let displayScale: CGFloat
    public let timeRulerDays: [DrawingID: Int]
    public let headerTitle: String
    public let trailingBadgeText: String?

    public init(
        sourcePanel: PanelId,
        scheme: AppColorScheme,
        magnification: CGFloat,
        sourceViewport: ChartViewport,
        visibleCandles: ArraySlice<KLineCandle>,
        drawings: [DrawingObject],
        draggingDrawingID: DrawingID?,
        draggingNodeIndex: Int?,
        focalCandleIndex: Double,
        focalPrice: Double,
        snapMatch: DrawingSnapMatch?,
        showCycleVerticalGuide: Bool,
        displayScale: CGFloat,
        timeRulerDays: [DrawingID: Int] = [:],
        headerTitle: String = "局部放大",
        trailingBadgeText: String? = nil
    ) {
        self.sourcePanel = sourcePanel
        self.scheme = scheme
        self.magnification = magnification
        self.sourceViewport = sourceViewport
        self.visibleCandles = visibleCandles
        self.drawings = drawings
        self.draggingDrawingID = draggingDrawingID
        self.draggingNodeIndex = draggingNodeIndex
        self.focalCandleIndex = focalCandleIndex
        self.focalPrice = focalPrice
        self.snapMatch = snapMatch
        self.showCycleVerticalGuide = showCycleVerticalGuide
        self.displayScale = displayScale
        self.timeRulerDays = timeRulerDays
        self.headerTitle = headerTitle
        self.trailingBadgeText = trailingBadgeText
    }
}

public enum DrawingLoupeLayout {
    public static let horizontalInset: CGFloat = 6.0
    public static let topInset: CGFloat = 16.0
    public static let bottomInset: CGFloat = 3.0
    public static let cornerRadius: CGFloat = 12.0
    public static let visualHorizontalGridStepPt: CGFloat = 24.0

    /// 对面板定位几何：上面板拖动 -> 下面板贴底半高；下面板拖动 -> 上面板贴顶半高；任意退化尺寸 fail-closed 返回 .zero。
    public static func loupeFrame(
        sourcePanel: PanelId,
        upperFrame: CGRect,
        lowerFrame: CGRect
    ) -> CGRect {
        let targetFrame: CGRect
        let outerVerticalInset: CGFloat
        let placeAtBottom: Bool

        switch sourcePanel {
        case .upper:
            targetFrame = lowerFrame
            outerVerticalInset = bottomInset
            placeAtBottom = true
        case .lower:
            targetFrame = upperFrame
            outerVerticalInset = topInset
            placeAtBottom = false
        }

        guard targetFrame.minX.isFinite, targetFrame.minY.isFinite,
              targetFrame.width.isFinite, targetFrame.height.isFinite,
              targetFrame.width > horizontalInset * 2
        else { return .zero }

        let width = targetFrame.width - horizontalInset * 2
        let height = floor(targetFrame.height * 0.5) - outerVerticalInset
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return .zero }

        let x = targetFrame.minX + horizontalInset
        let y = placeAtBottom
            ? (targetFrame.maxY - outerVerticalInset - height)
            : (targetFrame.minY + outerVerticalInset)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 构造放大镜局部 2.2x `CoordinateMapper`，将 `(focalCandleIndex, focalPrice)` 精确映射至 `loupeBounds` 中心。
    public static func zoomedMapper(
        sourceViewport: ChartViewport,
        focalCandleIndex: Double,
        focalPrice: Double,
        loupeBounds: CGRect,
        magnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
        displayScale: CGFloat
    ) -> CoordinateMapper? {
        guard focalCandleIndex.isFinite, focalPrice.isFinite,
              magnification.isFinite, magnification > 0,
              displayScale.isFinite, displayScale > 0,
              loupeBounds.width.isFinite, loupeBounds.height.isFinite,
              loupeBounds.width > 0, loupeBounds.height > 0,
              sourceViewport.geometry.candleStep.isFinite,
              sourceViewport.geometry.candleStep > 0
        else { return nil }

        let srcSpan = sourceViewport.priceRange.max - sourceViewport.priceRange.min
        guard srcSpan.isFinite, srcSpan > 0 else { return nil }

        let srcGeo = sourceViewport.geometry
        let zoomedStep = srcGeo.candleStep * magnification
        let zoomedGeo = ChartGeometry(
            candleStep: zoomedStep,
            candleWidth: srcGeo.candleWidth * magnification,
            gap: srcGeo.gap * magnification
        )

        let pixelShift = loupeBounds.midX
            - CGFloat(focalCandleIndex - Double(sourceViewport.startIndex)) * zoomedStep
        guard pixelShift.isFinite else { return nil }

        let halfPriceSpan = (srcSpan / Double(magnification)) * 0.5
        let zoomedRange = PriceRange(min: focalPrice - halfPriceSpan, max: focalPrice + halfPriceSpan)
        let vp = ChartViewport(
            startIndex: sourceViewport.startIndex,
            visibleCount: sourceViewport.visibleCount,
            pixelShift: pixelShift,
            geometry: zoomedGeo,
            priceRange: zoomedRange,
            mainChartFrame: loupeBounds
        )
        return CoordinateMapper(viewport: vp, displayScale: displayScale)
    }

    public static func buildState(
        sourcePanel: PanelId,
        scheme: AppColorScheme,
        sourceViewport: ChartViewport,
        visibleCandles: ArraySlice<KLineCandle>,
        baseDrawings: [DrawingObject],
        draggingDrawing: DrawingObject,
        anchorIndex: Int,
        resolved: ResolvedNodeDrag,
        magnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
        displayScale: CGFloat,
        timeRulerDays: [DrawingID: Int] = [:]
    ) -> DrawingLoupeState? {
        guard let focus = resolved.loupeFocus else { return nil }
        let previewDrawing = applyPayload(resolved.payload, anchorIndex: anchorIndex, to: draggingDrawing)
        var merged = baseDrawings.map { $0.id == previewDrawing.id ? previewDrawing : $0 }
        if !merged.contains(where: { $0.id == previewDrawing.id }) {
            merged.append(previewDrawing)
        }
        let normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)
        return DrawingLoupeState(
            sourcePanel: sourcePanel,
            scheme: scheme,
            magnification: normalizedMag,
            sourceViewport: sourceViewport,
            visibleCandles: visibleCandles,
            drawings: merged,
            draggingDrawingID: previewDrawing.id,
            draggingNodeIndex: focus.draggingNodeIndex,
            focalCandleIndex: focus.focalCandleIndex,
            focalPrice: focus.focalPrice,
            snapMatch: resolved.snapMatch,
            showCycleVerticalGuide: focus.showCycleVerticalGuide,
            displayScale: displayScale,
            timeRulerDays: timeRulerDays
        )
    }

    /// P4.1（D198.1）：构造实时放大倍率预览快照；当无有效真实主图上下文时自动回退 16 根确定性示例蜡烛。
    public static func buildPreviewState(
        scheme: AppColorScheme,
        magnification: CGFloat,
        sourceViewport: ChartViewport?,
        visibleCandles: ArraySlice<KLineCandle>?,
        displayScale: CGFloat
    ) -> DrawingLoupeState {
        let normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)
        let safeScale = (displayScale.isFinite && displayScale > 0) ? displayScale : 2.0
        let badge = String(format: "%.1fx", normalizedMag)

        if let vp = sourceViewport,
           let candles = visibleCandles,
           !candles.isEmpty,
           vp.geometry.candleStep.isFinite, vp.geometry.candleStep > 0,
           vp.priceRange.min.isFinite, vp.priceRange.max.isFinite,
           vp.priceRange.max > vp.priceRange.min {
            let focusOffset = min(candles.count - 1, max(0, candles.count - 3))
            let sliceIndex = candles.index(candles.startIndex, offsetBy: focusOffset)
            let candle = candles[sliceIndex]
            let midPrice = (candle.high + candle.low) * 0.5
            if midPrice.isFinite {
                return DrawingLoupeState(
                    sourcePanel: .upper,
                    scheme: scheme,
                    magnification: normalizedMag,
                    sourceViewport: vp,
                    visibleCandles: candles,
                    drawings: [],
                    draggingDrawingID: nil,
                    draggingNodeIndex: nil,
                    focalCandleIndex: Double(vp.startIndex + focusOffset),
                    focalPrice: midPrice,
                    snapMatch: nil,
                    showCycleVerticalGuide: false,
                    displayScale: safeScale,
                    headerTitle: "放大预览",
                    trailingBadgeText: badge
                )
            }
        }

        let fallback = previewFallbackCandles
        let minLow = fallback.map(\.low).min() ?? 98.0
        let maxHigh = fallback.map(\.high).max() ?? 108.0
        let pad = max((maxHigh - minLow) * 0.12, 0.5)
        let fallbackViewport = ChartViewport(
            startIndex: 0,
            visibleCount: fallback.count,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 12, candleWidth: 8.4, gap: 3.6),
            priceRange: PriceRange(min: minLow - pad, max: maxHigh + pad),
            mainChartFrame: CGRect(x: 0, y: 0, width: 320, height: 180)
        )
        let focusCandle = fallback[11]
        return DrawingLoupeState(
            sourcePanel: .upper,
            scheme: scheme,
            magnification: normalizedMag,
            sourceViewport: fallbackViewport,
            visibleCandles: fallback[...],
            drawings: [],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: 11.0,
            focalPrice: (focusCandle.high + focusCandle.low) * 0.5,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: safeScale,
            headerTitle: "放大预览",
            trailingBadgeText: badge
        )
    }

    private static let previewFallbackCandles: [KLineCandle] = {
        let ohlc: [(Double, Double, Double, Double)] = [
            (100.2, 101.5, 99.6, 101.0),
            (101.0, 102.2, 100.4, 101.8),
            (101.8, 102.0, 100.5, 100.9),
            (100.9, 101.6, 99.8, 100.3),
            (100.3, 102.4, 100.0, 102.1),
            (102.1, 103.5, 101.7, 103.0),
            (103.0, 103.8, 102.2, 102.5),
            (102.5, 104.1, 102.1, 103.9),
            (103.9, 105.0, 103.3, 104.6),
            (104.6, 104.9, 103.0, 103.4),
            (103.4, 104.5, 102.8, 104.2),
            (104.2, 106.0, 103.6, 105.4),
            (105.4, 106.4, 104.8, 105.1),
            (105.1, 105.9, 104.3, 105.7),
            (105.7, 107.1, 105.2, 106.6),
            (106.6, 107.4, 105.8, 106.2)
        ]
        return ohlc.enumerated().map { idx, tuple in
            KLineCandle(
                period: .m3,
                datetime: Int64(1_700_000_000 + idx * 180),
                open: tuple.0,
                high: tuple.1,
                low: tuple.2,
                close: tuple.3,
                volume: 1_000 + Int64(idx * 50),
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
    }()

    // 兄弟构造拷贝助手位于 DrawingNodeDrag.candidateWithAnchors / candidateWithTail（遵守不改 DrawingObject 契约）。
    private static func applyPayload(
        _ payload: DrawingSession.NodeDragPayload,
        anchorIndex: Int,
        to d: DrawingObject
    ) -> DrawingObject {
        let anchors: [DrawingAnchor]
        var tailAnchor = d.tailAnchor
        switch payload {
        case .single(let current):
            guard d.anchors.indices.contains(anchorIndex) else { return d }
            var copy = d.anchors
            copy[anchorIndex] = current
            anchors = copy
        case .all(let nextAnchors):
            guard nextAnchors.count == d.anchors.count else { return d }
            anchors = nextAnchors
        case .textGeometry(let nextAnchor, let nextTail):
            guard d.toolType == .text else { return d }
            anchors = [nextAnchor]
            tailAnchor = nextTail
        }
        return DrawingObject(
            id: d.id, toolType: d.toolType, anchors: anchors,
            isExtended: d.isExtended, panelPosition: d.panelPosition,
            revealTick: d.revealTick, period: d.period,
            lineSubType: d.lineSubType, lineStyle: d.lineStyle,
            thickness: d.thickness, colorToken: d.colorToken,
            labelMode: d.labelMode, locked: d.locked,
            text: d.text, fontSize: d.fontSize,
            textColorToken: d.textColorToken, textForm: d.textForm,
            tailAnchor: tailAnchor
        )
    }
}
