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
    public let headerTitle: String?
    public let trailingBadgeText: String?
    public let pendingAnchors: [DrawingAnchor]?
    public let pendingStyle: DrawingDefaultStyle?
    public let mainOverlayData: MainChartOverlayData?
    public let ghostDrawingIDs: Set<DrawingID>
    public let focalPointInPanel: CGPoint?
    public let topSafeInset: CGFloat
    public let candleGlyphStyle: CandleGlyphStyle
    public let visualCandles: ArraySlice<KLineCandle>?
    public let chartSkin: AppChartSkin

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
        headerTitle: String? = nil,
        trailingBadgeText: String? = nil,
        pendingAnchors: [DrawingAnchor]? = nil,
        pendingStyle: DrawingDefaultStyle? = nil,
        mainOverlayData: MainChartOverlayData? = nil,
        ghostDrawingIDs: Set<DrawingID> = [],
        focalPointInPanel: CGPoint? = nil,
        topSafeInset: CGFloat = 24,
        candleGlyphStyle: CandleGlyphStyle = .default,
        visualCandles: ArraySlice<KLineCandle>? = nil,
        chartSkin: AppChartSkin = .default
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
        self.pendingAnchors = pendingAnchors
        self.pendingStyle = pendingStyle
        self.mainOverlayData = mainOverlayData
        self.ghostDrawingIDs = ghostDrawingIDs
        self.focalPointInPanel = focalPointInPanel
        self.topSafeInset = topSafeInset
        self.candleGlyphStyle = candleGlyphStyle
        self.visualCandles = visualCandles
        self.chartSkin = chartSkin
    }
}

public enum DrawingLoupeLayout {
    public static let horizontalInset: CGFloat = 6.0
    public static let topInset: CGFloat = 16.0
    public static let bottomInset: CGFloat = 3.0
    public static let cornerRadius: CGFloat = 12.0
    public static let visualHorizontalGridStepPt: CGFloat = 24.0

    /// 校验上下/左右双屏面板几何是否与当前布局轴 `dualAxis` 一致（防旋转切换瞬间跨轴残留）。
    public static func areDualPanelFramesConsistent(
        upperFrame: CGRect,
        lowerFrame: CGRect,
        dualAxis: DualPaneLayoutAxis
    ) -> Bool {
        guard isPositiveFinite(upperFrame), isPositiveFinite(lowerFrame) else {
            return false
        }
        let tolerance: CGFloat = 2.0
        switch dualAxis {
        case .vertical:
            return upperFrame.midY < lowerFrame.midY
                && upperFrame.maxY <= lowerFrame.minY + tolerance
                && abs(upperFrame.minX - lowerFrame.minX) <= tolerance
                && abs(upperFrame.width - lowerFrame.width) <= tolerance
        case .horizontal:
            return upperFrame.midX < lowerFrame.midX
                && upperFrame.maxX <= lowerFrame.minX + tolerance
                && abs(upperFrame.minY - lowerFrame.minY) <= tolerance
                && abs(upperFrame.height - lowerFrame.height) <= tolerance
        }
    }

    /// 校验 SwiftUI 上报的双屏面板几何是否与当前 `dualAxis` 与安全区容器尺寸一致；
    /// 若在旋转切换瞬间残留跨轴旧半区矩形、越过横屏安全区或缺失测量值，按 `containerBounds` 安全区与当前 `dualAxis` 确定性切分。
    public static func resolvedDualPanelFrames(
        upperFrame: CGRect?,
        lowerFrame: CGRect?,
        containerBounds: CGRect,
        dualAxis: DualPaneLayoutAxis,
        horizontalLeadingInset: CGFloat = 0,
        horizontalTrailingInset: CGFloat = 0,
        dividerThickness: CGFloat = 1
    ) -> (upper: CGRect, lower: CGRect)? {
        let hasValidContainer = isPositiveFinite(containerBounds)
        let leading = nonNegativeFinite(horizontalLeadingInset)
        let trailing = nonNegativeFinite(horizontalTrailingInset)
        let divider = nonNegativeFinite(dividerThickness)
        let availW = containerBounds.width - leading - trailing
        let baseX = containerBounds.minX + leading
        let baseY = containerBounds.minY

        if let upper = upperFrame,
           let lower = lowerFrame,
           areDualPanelFramesConsistent(upperFrame: upper, lowerFrame: lower, dualAxis: dualAxis) {
            if !hasValidContainer {
                return (upper, lower)
            }
            if availW > 0 {
                let safeBounds = CGRect(x: baseX, y: baseY, width: availW, height: containerBounds.height)
                let paddedBounds = safeBounds.insetBy(dx: -2, dy: -2)
                if paddedBounds.contains(upper), paddedBounds.contains(lower) {
                    return (upper, lower)
                }
            }
        }

        guard hasValidContainer else { return nil }
        return synthesizedDualPanelFrames(
            baseX: baseX,
            baseY: baseY,
            availW: availW,
            availH: containerBounds.height,
            divider: divider,
            dualAxis: dualAxis
        )
    }

    private static func nonNegativeFinite(_ value: CGFloat) -> CGFloat {
        (value.isFinite && value > 0) ? value : 0
    }

    private static func synthesizedDualPanelFrames(
        baseX: CGFloat,
        baseY: CGFloat,
        availW: CGFloat,
        availH: CGFloat,
        divider: CGFloat,
        dualAxis: DualPaneLayoutAxis
    ) -> (upper: CGRect, lower: CGRect)? {
        switch dualAxis {
        case .vertical:
            guard availW > 0, availH > divider else { return nil }
            let halfH = (availH - divider) * 0.5
            guard halfH > 0 else { return nil }
            return (
                CGRect(x: baseX, y: baseY, width: availW, height: halfH),
                CGRect(x: baseX, y: baseY + halfH + divider, width: availW, height: halfH)
            )
        case .horizontal:
            guard availW > divider, availH > 0 else { return nil }
            let halfW = (availW - divider) * 0.5
            guard halfW > 0 else { return nil }
            return (
                CGRect(x: baseX, y: baseY, width: halfW, height: availH),
                CGRect(x: baseX + halfW + divider, y: baseY, width: halfW, height: availH)
            )
        }
    }

    private static func isPositiveFinite(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite
            && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    /// 双周期放大镜对侧面板定位几何（iPhone 与 iPad/桌面端统一）：
    /// - 竖屏（`.vertical`）与横屏（`.horizontal`）均占满对侧完整周期区域（含主图与副图），四周保留 `horizontalInset`（6pt）卡片留白。
    /// - `dualAxis` 与 `deviceFamily` 参数保留以维持公有 API 源码兼容。
    /// - 任意非有限值或宽/高 `<= horizontalInset * 2` 的退化尺寸 fail-closed 返回 `.zero`。
    public static func loupeFrame(
        sourcePanel: PanelId,
        upperFrame: CGRect,
        lowerFrame: CGRect,
        dualAxis _: DualPaneLayoutAxis = .vertical,
        deviceFamily _: AppDeviceFamily = .phone
    ) -> CGRect {
        guard sourcePanel == .upper || sourcePanel == .lower else { return .zero }
        let targetFrame: CGRect = (sourcePanel == .upper) ? lowerFrame : upperFrame
        let inset = horizontalInset
        guard targetFrame.minX.isFinite, targetFrame.minY.isFinite,
              targetFrame.size.width.isFinite, targetFrame.size.height.isFinite,
              targetFrame.size.width > inset * 2,
              targetFrame.size.height > inset * 2
        else { return .zero }

        let x = targetFrame.minX + inset
        let y = targetFrame.minY + inset
        let width = targetFrame.width - inset * 2
        let height = targetFrame.height - inset * 2
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
            return .zero
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    public static func focalPointInPanel(
        sourceViewport: ChartViewport,
        focalCandleIndex: Double,
        focalPrice: Double,
        displayScale: CGFloat
    ) -> CGPoint? {
        guard focalCandleIndex.isFinite, focalPrice.isFinite,
              displayScale.isFinite, displayScale > 0,
              sourceViewport.geometry.candleStep.isFinite,
              sourceViewport.geometry.candleStep > 0,
              sourceViewport.pixelShift.isFinite else {
            return nil
        }
        let x = sourceViewport.pixelShift
            + CGFloat(focalCandleIndex - Double(sourceViewport.startIndex)) * sourceViewport.geometry.candleStep
        let y = CoordinateMapper(viewport: sourceViewport, displayScale: displayScale).priceToY(focalPrice)
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// 构造放大镜局部 `CoordinateMapper`，将 `(focalCandleIndex, focalPrice)` 精确映射至 `loupeBounds` 中心，保持横纵真实等比放大。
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
              sourceViewport.mainChartFrame.height.isFinite,
              sourceViewport.mainChartFrame.height > 0,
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

        let heightRatio = Double(loupeBounds.height / sourceViewport.mainChartFrame.height)
        let halfPriceSpan = (srcSpan * heightRatio / Double(magnification)) * 0.5
        guard halfPriceSpan.isFinite, halfPriceSpan > 0 else { return nil }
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

    /// 计算放大镜全幅十字准星的交点坐标：
    /// - 拖动态存在与 `draggingNodeIndex` 匹配的 `.real` 节点时，锁定到该节点中心；
    /// - 预览态或无匹配真实节点时，回落至 `loupeBounds` 中心 `(midX, midY)`。
    @MainActor
    public static func reticleCenter(
        marks: [DrawingNodeGeometry.NodeMark],
        draggingNodeIndex: Int?,
        loupeBounds: CGRect
    ) -> CGPoint {
        if let draggingNodeIndex {
            for mark in marks {
                if case let .real(index, point) = mark,
                   index == draggingNodeIndex,
                   point.x.isFinite,
                   point.y.isFinite {
                    return point
                }
            }
        }
        return CGPoint(x: loupeBounds.midX, y: loupeBounds.midY)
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
        timeRulerDays: [DrawingID: Int] = [:],
        mainOverlayData: MainChartOverlayData? = nil,
        ghostDrawingIDs: Set<DrawingID> = [],
        topSafeInset: CGFloat = 24,
        candleGlyphStyle: CandleGlyphStyle = .default,
        visualCandles: ArraySlice<KLineCandle>? = nil,
        chartSkin: AppChartSkin = .default
    ) -> DrawingLoupeState? {
        guard let focus = resolved.loupeFocus else { return nil }
        let previewDrawing = applyPayload(resolved.payload, anchorIndex: anchorIndex, to: draggingDrawing)
        var merged = baseDrawings.map { $0.id == previewDrawing.id ? previewDrawing : $0 }
        if !merged.contains(where: { $0.id == previewDrawing.id }) {
            merged.append(previewDrawing)
        }
        let normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)
        let focalPoint = focalPointInPanel(
            sourceViewport: sourceViewport,
            focalCandleIndex: focus.focalCandleIndex,
            focalPrice: focus.focalPrice,
            displayScale: displayScale
        )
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
            timeRulerDays: timeRulerDays,
            mainOverlayData: mainOverlayData,
            ghostDrawingIDs: ghostDrawingIDs,
            focalPointInPanel: focalPoint,
            topSafeInset: topSafeInset,
            candleGlyphStyle: candleGlyphStyle,
            visualCandles: visualCandles,
            chartSkin: chartSkin
        )
    }

    /// A1：为折线草稿节点拖动构建放大镜状态快照（单锚/多锚共用，实时叠加 `.polylineDraft` 预览锚）。
    public static func buildPendingPolylineState(
        sourcePanel: PanelId,
        scheme: AppColorScheme,
        sourceViewport: ChartViewport,
        visibleCandles: ArraySlice<KLineCandle>,
        baseDrawings: [DrawingObject],
        basePendingAnchors: [DrawingAnchor],
        pendingStyle: DrawingDefaultStyle,
        anchorIndex: Int,
        resolved: ResolvedNodeDrag,
        magnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
        displayScale: CGFloat,
        timeRulerDays: [DrawingID: Int] = [:],
        mainOverlayData: MainChartOverlayData? = nil,
        ghostDrawingIDs: Set<DrawingID> = [],
        topSafeInset: CGFloat = 24,
        candleGlyphStyle: CandleGlyphStyle = .default,
        visualCandles: ArraySlice<KLineCandle>? = nil,
        chartSkin: AppChartSkin = .default
    ) -> DrawingLoupeState? {
        guard let focus = resolved.loupeFocus,
              basePendingAnchors.indices.contains(anchorIndex) else { return nil }
        var updatedAnchors = basePendingAnchors
        if case .polylineDraft(_, let currentAnchor) = resolved.payload {
            updatedAnchors[anchorIndex] = currentAnchor
        }
        let normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)
        let focalPoint = focalPointInPanel(
            sourceViewport: sourceViewport,
            focalCandleIndex: focus.focalCandleIndex,
            focalPrice: focus.focalPrice,
            displayScale: displayScale
        )
        return DrawingLoupeState(
            sourcePanel: sourcePanel,
            scheme: scheme,
            magnification: normalizedMag,
            sourceViewport: sourceViewport,
            visibleCandles: visibleCandles,
            drawings: baseDrawings,
            draggingDrawingID: DrawingSession.polylineDraftPreviewID,
            draggingNodeIndex: focus.draggingNodeIndex,
            focalCandleIndex: focus.focalCandleIndex,
            focalPrice: focus.focalPrice,
            snapMatch: resolved.snapMatch,
            showCycleVerticalGuide: false,
            displayScale: displayScale,
            timeRulerDays: timeRulerDays,
            pendingAnchors: updatedAnchors,
            pendingStyle: pendingStyle,
            mainOverlayData: mainOverlayData,
            ghostDrawingIDs: ghostDrawingIDs,
            focalPointInPanel: focalPoint,
            topSafeInset: topSafeInset,
            candleGlyphStyle: candleGlyphStyle,
            visualCandles: visualCandles,
            chartSkin: chartSkin
        )
    }

    /// P4.1（D198.1）：构造实时放大倍率预览快照；无有效主图上下文时回退 80 根确定性示例蜡烛（对齐训练局默认密度）。
    public static func buildPreviewState(
        scheme: AppColorScheme,
        magnification: CGFloat,
        sourceViewport: ChartViewport?,
        visibleCandles: ArraySlice<KLineCandle>?,
        displayScale: CGFloat,
        mainOverlayData: MainChartOverlayData? = nil,
        chartSkin: AppChartSkin = .default
    ) -> DrawingLoupeState {
        let normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)
        let safeScale = (displayScale.isFinite && displayScale > 0) ? displayScale : 2.0
        let badge = String(format: "%.1fx", normalizedMag)

        if let vp = sourceViewport,
           let candles = visibleCandles,
           !candles.isEmpty,
           vp.geometry.candleStep.isFinite, vp.geometry.candleStep > 0,
           vp.mainChartFrame.height.isFinite, vp.mainChartFrame.height > 0,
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
                    headerTitle: nil,
                    trailingBadgeText: badge,
                    mainOverlayData: mainOverlayData,
                    chartSkin: chartSkin
                )
            }
        }

        let fallback = previewFallbackCandles
        let minLow = fallback.map(\.low).min() ?? 98.0
        let maxHigh = fallback.map(\.high).max() ?? 108.0
        let pad = max((maxHigh - minLow) * 0.08, 0.5)
        let fallbackWidth: CGFloat = 350.0
        let step = fallbackWidth / CGFloat(fallback.count)
        let fallbackViewport = ChartViewport(
            startIndex: 0,
            visibleCount: fallback.count,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: step, candleWidth: step * 0.7, gap: step * 0.3),
            priceRange: PriceRange(min: minLow - pad, max: maxHigh + pad),
            mainChartFrame: CGRect(x: 0, y: 0, width: fallbackWidth, height: 225)
        )
        let focusCandle = fallback[58]
        return DrawingLoupeState(
            sourcePanel: .upper,
            scheme: scheme,
            magnification: normalizedMag,
            sourceViewport: fallbackViewport,
            visibleCandles: fallback[...],
            drawings: [],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: 58.0,
            focalPrice: (focusCandle.high + focusCandle.low) * 0.5,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: safeScale,
            headerTitle: nil,
            trailingBadgeText: badge,
            mainOverlayData: mainOverlayData,
            chartSkin: chartSkin
        )
    }

    public static func reprojectMainOverlay(
        _ overlay: MainChartOverlayData,
        from sourceViewport: ChartViewport,
        to zoomedMapper: CoordinateMapper
    ) -> MainChartOverlayData {
        let sourceStep = sourceViewport.geometry.candleStep
        let sourceHeight = sourceViewport.mainChartFrame.height
        let zoomedStep = zoomedMapper.viewport.geometry.candleStep
        guard sourceStep > 0, sourceHeight > 0, zoomedStep.isFinite,
              sourceViewport.priceRange.max > sourceViewport.priceRange.min else { return .empty }
        let sourceMapper = CoordinateMapper(viewport: sourceViewport, displayScale: zoomedMapper.displayScale)
        func mapPoint(_ pt: CGPoint) -> CGPoint {
            let dx = (pt.x - sourceViewport.pixelShift) / sourceStep
            let price = sourceMapper.yToPrice(pt.y)
            return CGPoint(
                x: dx * zoomedStep + zoomedMapper.viewport.pixelShift,
                y: zoomedMapper.priceToY(price)
            )
        }
        func mapLine(_ line: MainOverlayPolyline) -> MainOverlayPolyline {
            let mappedSegments = line.segments.map { seg in
                seg.filter { $0.x.isFinite && $0.y.isFinite }.map(mapPoint)
            }
            return MainOverlayPolyline(
                label: line.label,
                colorRole: line.colorRole,
                segments: mappedSegments,
                lineWidthPt: line.lineWidthPt,
                dashPattern: line.dashPattern
            )
        }
        func mapScatterGroup(_ group: MainOverlayScatterGroup) -> MainOverlayScatterGroup {
            let mappedPoints = group.points.compactMap { pt -> MainOverlayScatterPoint? in
                guard pt.center.x.isFinite, pt.center.y.isFinite else { return nil }
                return MainOverlayScatterPoint(center: mapPoint(pt.center), colorRole: pt.colorRole)
            }
            return MainOverlayScatterGroup(label: group.label, points: mappedPoints, radiusPt: group.radiusPt)
        }
        return MainChartOverlayData(
            maPolylines: overlay.maPolylines.map(mapLine),
            emaPolylines: overlay.emaPolylines.map(mapLine),
            bollPolylines: overlay.bollPolylines.map(mapLine),
            extraPolylines: overlay.extraPolylines.map(mapLine),
            scatterGroups: overlay.scatterGroups.map(mapScatterGroup),
            allOverlayFiniteValues: overlay.allOverlayFiniteValues
        )
    }

    private static let previewFallbackCandles: [KLineCandle] = {
        var arr: [KLineCandle] = []
        arr.reserveCapacity(80)
        var prevClose = 100.0
        for idx in 0..<80 {
            let x = Double(idx)
            let wave = sin(x * 0.27) * 1.4 + cos(x * 0.13) * 0.8 + (x / 80.0) * 4.5
            let open = prevClose
            let target = 100.0 + wave
            let close = open + (target - open) * 0.65 + sin(x * 1.9) * 0.45
            let high = max(open, close) + 0.35 + abs(sin(x * 2.3)) * 0.65
            let low = min(open, close) - 0.35 - abs(cos(x * 1.7)) * 0.6
            arr.append(
                KLineCandle(
                    period: .m3,
                    datetime: Int64(1_700_000_000 + idx * 180),
                    open: open,
                    high: high,
                    low: low,
                    close: close,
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
            )
            prevClose = close
        }
        return arr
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
        case .polylineDraft:
            return d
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
