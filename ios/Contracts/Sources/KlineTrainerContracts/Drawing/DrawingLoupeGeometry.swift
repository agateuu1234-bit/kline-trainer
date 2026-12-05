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
    public let draggingDrawingID: DrawingID
    public let draggingNodeIndex: Int?
    public let focalCandleIndex: Double
    public let focalPrice: Double
    public let snapMatch: DrawingSnapMatch?
    public let showCycleVerticalGuide: Bool
    public let displayScale: CGFloat
    public let timeRulerDays: [DrawingID: Int]

    public init(
        sourcePanel: PanelId,
        scheme: AppColorScheme,
        magnification: CGFloat,
        sourceViewport: ChartViewport,
        visibleCandles: ArraySlice<KLineCandle>,
        drawings: [DrawingObject],
        draggingDrawingID: DrawingID,
        draggingNodeIndex: Int?,
        focalCandleIndex: Double,
        focalPrice: Double,
        snapMatch: DrawingSnapMatch?,
        showCycleVerticalGuide: Bool,
        displayScale: CGFloat,
        timeRulerDays: [DrawingID: Int] = [:]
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
    }
}

public enum DrawingLoupeLayout {
    public static let horizontalInset: CGFloat = 6.0
    public static let topInset: CGFloat = 16.0
    public static let bottomInset: CGFloat = 3.0
    public static let cornerRadius: CGFloat = 12.0

    public static func verticalGridStepPt(
        magnification: CGFloat = DrawingDragSnap.loupeMagnification
    ) -> CGFloat {
        DrawingDragSnap.verticalGridStepPt * magnification
    }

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
        magnification: CGFloat = DrawingDragSnap.loupeMagnification,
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
        displayScale: CGFloat,
        timeRulerDays: [DrawingID: Int] = [:]
    ) -> DrawingLoupeState? {
        guard let focus = resolved.loupeFocus else { return nil }
        let previewDrawing = applyPayload(resolved.payload, anchorIndex: anchorIndex, to: draggingDrawing)
        var merged = baseDrawings.map { $0.id == previewDrawing.id ? previewDrawing : $0 }
        if !merged.contains(where: { $0.id == previewDrawing.id }) {
            merged.append(previewDrawing)
        }
        return DrawingLoupeState(
            sourcePanel: sourcePanel,
            scheme: scheme,
            magnification: DrawingDragSnap.loupeMagnification,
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
