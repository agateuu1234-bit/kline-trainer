// ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md（D194）

#if canImport(UIKit)
import CoreGraphics
import SwiftUI
import UIKit

/// 对面板局部放大镜 UIKit 画布：纯展示，不拦截任何手势。
final class DrawingLoupeCanvasView: UIView {
    var state: DrawingLoupeState? {
        didSet {
            if oldValue != state {
                let effective = state.map { $0.chartSkin.effectiveColorScheme(for: $0.scheme) }
                layer.shadowOpacity = (effective == .dark) ? 0.45 : 0.18
                setNeedsDisplay()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        clipsToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: DrawingLoupeLayout.cornerRadius
        ).cgPath
    }

    override func draw(_ rect: CGRect) {
        guard let state,
              let ctx = UIGraphicsGetCurrentContext(),
              bounds.width > 0,
              bounds.height > 0 else {
            return
        }

        let scheme = state.chartSkin.effectiveColorScheme(for: state.scheme)
        let palette = UIChartPalette.palette(for: scheme, skin: state.chartSkin)
        let cornerRadius = DrawingLoupeLayout.cornerRadius
        let roundedPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius)

        let rawScale = state.displayScale > 0 ? state.displayScale : traitCollection.displayScale
        let displayScale = rawScale > 0 ? rawScale : 2.0

        ctx.saveGState()
        roundedPath.addClip()

        palette.background.setFill()
        ctx.fill(bounds)

        if let zoomedMapper = DrawingLoupeLayout.zoomedMapper(
            sourceViewport: state.sourceViewport,
            focalCandleIndex: state.focalCandleIndex,
            focalPrice: state.focalPrice,
            loupeBounds: bounds,
            magnification: state.magnification,
            displayScale: displayScale
        ) {
            drawMagnifiedGrid(ctx: ctx, mapper: zoomedMapper, state: state, palette: palette)
            KLineView.drawCandles(
                ctx: ctx,
                mapper: zoomedMapper,
                candles: state.visualCandles ?? state.visibleCandles,
                palette: palette,
                style: state.candleGlyphStyle
            )
            if let overlay = state.mainOverlayData {
                let zoomedOverlay = DrawingLoupeLayout.reprojectMainOverlay(
                    overlay, from: state.sourceViewport, to: zoomedMapper)
                KLineView.drawMainOverlays(
                    ctx: ctx,
                    overlayData: zoomedOverlay,
                    scheme: scheme,
                    skin: state.chartSkin,
                    scale: displayScale
                )
            } else {
                KLineView.drawMA66(ctx: ctx, mapper: zoomedMapper, candles: state.visibleCandles, palette: palette)
                KLineView.drawBOLL(ctx: ctx, mapper: zoomedMapper, candles: state.visibleCandles, palette: palette)
            }

            let draggingDrawing = state.draggingDrawingID.flatMap { id in
                state.drawings.last(where: { $0.id == id })
            }
            let period = draggingDrawing?.period ?? state.drawings.first?.period ?? .m60
            if !state.drawings.isEmpty {
                KLineView.drawDrawings(
                    ctx: ctx,
                    mapper: zoomedMapper,
                    drawings: state.drawings,
                    period: period,
                    scheme: scheme,
                    skin: state.chartSkin,
                    selectedDrawingID: state.draggingDrawingID,
                    timeRulerDays: state.timeRulerDays,
                    nodelessDragPreview: nil,
                    ghostDrawingIDs: state.ghostDrawingIDs,
                    tools: KLineView.drawingTools
                )
            }
            if let pendingAnchors = state.pendingAnchors, !pendingAnchors.isEmpty {
                let pendingStyle = state.pendingStyle ?? DrawingDefaultStyle()
                KLineView.drawPendingElements(
                    ctx: ctx,
                    mapper: zoomedMapper,
                    pendingAnchors: pendingAnchors,
                    scheme: scheme,
                    skin: state.chartSkin,
                    colorToken: pendingStyle.colorToken,
                    thickness: pendingStyle.thickness,
                    lineStyle: pendingStyle.lineStyle,
                    selectedNodeIndex: nil,
                    includeNodes: false
                )
            }

            drawFocusOverlay(
                ctx: ctx,
                mapper: zoomedMapper,
                state: state,
                draggingDrawing: draggingDrawing,
                palette: palette
            )
        }

        drawHeaderPills(ctx: ctx, state: state, palette: palette)
        ctx.restoreGState()

        if state.snapMatch != nil {
            palette.snapAccent.withAlphaComponent(0.95).setStroke()
            roundedPath.lineWidth = 1.5
        } else {
            palette.gridLine.withAlphaComponent(scheme == .dark ? 0.9 : 0.7).setStroke()
            roundedPath.lineWidth = 1.0
        }
        roundedPath.stroke()
    }

    private func drawMagnifiedGrid(
        ctx: CGContext,
        mapper: CoordinateMapper,
        state: DrawingLoupeState,
        palette: UIChartPalette
    ) {
        let stepY = DrawingLoupeLayout.visualHorizontalGridStepPt
        guard stepY > 0 else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        let effective = state.chartSkin.effectiveColorScheme(for: state.scheme)
        palette.gridLine.withAlphaComponent(effective == .dark ? 0.22 : 0.28).setStroke()
        ctx.setLineWidth(1.0 / mapper.displayScale)

        let midY = bounds.midY
        ctx.move(to: CGPoint(x: bounds.minX, y: midY))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: midY))

        var k = 1
        while midY - CGFloat(k) * stepY >= bounds.minY || midY + CGFloat(k) * stepY <= bounds.maxY {
            let upY = midY - CGFloat(k) * stepY
            if upY >= bounds.minY {
                ctx.move(to: CGPoint(x: bounds.minX, y: upY))
                ctx.addLine(to: CGPoint(x: bounds.maxX, y: upY))
            }
            let downY = midY + CGFloat(k) * stepY
            if downY <= bounds.maxY {
                ctx.move(to: CGPoint(x: bounds.minX, y: downY))
                ctx.addLine(to: CGPoint(x: bounds.maxX, y: downY))
            }
            k += 1
        }

        for offset in 0..<state.visibleCandles.count {
            let x = mapper.indexToX(state.sourceViewport.startIndex + offset)
            if x >= bounds.minX && x <= bounds.maxX {
                ctx.move(to: CGPoint(x: x, y: bounds.minY))
                ctx.addLine(to: CGPoint(x: x, y: bounds.maxY))
            }
        }
        ctx.strokePath()
    }

    private func drawFocusOverlay(
        ctx: CGContext,
        mapper: CoordinateMapper,
        state: DrawingLoupeState,
        draggingDrawing: DrawingObject?,
        palette: UIChartPalette
    ) {
        if state.showCycleVerticalGuide {
            let guideX = bounds.midX
            ctx.saveGState()
            palette.text.withAlphaComponent(0.75).setStroke()
            ctx.setLineWidth(1.25)
            ctx.move(to: CGPoint(x: guideX, y: bounds.minY))
            ctx.addLine(to: CGPoint(x: guideX, y: bounds.maxY))
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        let marks: [DrawingNodeGeometry.NodeMark]
        let nodeDiameter: CGFloat?
        if let pendingAnchors = state.pendingAnchors,
           !pendingAnchors.isEmpty,
           state.draggingDrawingID == DrawingSession.polylineDraftPreviewID {
            marks = DrawingPendingGeometry.elements(anchors: pendingAnchors, mapper: mapper).marks
            let thickness = (state.pendingStyle ?? DrawingDefaultStyle()).thickness
            nodeDiameter = DrawingNodeGeometry.visualDiameter(forThickness: thickness)
        } else if let draggingDrawing, let tool = KLineView.drawingTools[draggingDrawing.toolType] {
            marks = DrawingNodeGeometry.marks(
                for: draggingDrawing,
                mapper: mapper,
                isVisible: tool.isVisible(drawing: draggingDrawing, mapper: mapper),
                maxAnchors: tool.requiredAnchors.upperBound
            )
            nodeDiameter = DrawingNodeGeometry.visualDiameter(forThickness: draggingDrawing.thickness)
        } else {
            marks = []
            nodeDiameter = nil
        }

        let reticleCenter = DrawingLoupeLayout.reticleCenter(
            marks: marks,
            draggingNodeIndex: state.draggingNodeIndex,
            loupeBounds: bounds
        )

        ctx.saveGState()
        let reticleColor = (state.snapMatch != nil)
            ? palette.snapAccent.withAlphaComponent(0.85)
            : palette.text.withAlphaComponent(0.45)
        reticleColor.setStroke()
        ctx.setLineWidth(state.snapMatch != nil ? 1.25 : 1.0)

        ctx.move(to: CGPoint(x: bounds.minX, y: reticleCenter.y))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: reticleCenter.y))
        ctx.move(to: CGPoint(x: reticleCenter.x, y: bounds.minY))
        ctx.addLine(to: CGPoint(x: reticleCenter.x, y: bounds.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        if let nodeDiameter, !marks.isEmpty {
            DrawingNodeRenderer.draw(
                ctx: ctx,
                marks: marks,
                scheme: state.chartSkin.effectiveColorScheme(for: state.scheme),
                clipTo: bounds,
                diameter: nodeDiameter,
                selectedNodeIndex: state.draggingNodeIndex
            )
        }
    }

    private func drawHeaderPills(ctx: CGContext, state: DrawingLoupeState, palette: UIChartPalette) {
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let titleBg = palette.background.withAlphaComponent(0.84)
        let titleFg = palette.text.withAlphaComponent(0.85)
        if let title = state.headerTitle, !title.isEmpty {
            drawPill(
                text: title,
                origin: CGPoint(x: 8, y: 8),
                alignRight: false,
                backgroundColor: titleBg,
                textColor: titleFg
            )
        }

        if let match = state.snapMatch {
            drawPill(
                text: match.badgeText,
                origin: CGPoint(x: bounds.maxX - 8, y: 8),
                alignRight: true,
                backgroundColor: palette.snapAccent.withAlphaComponent(0.92),
                textColor: state.chartSkin == .grafana ? palette.background : .white
            )
        } else if let trailingBadgeText = state.trailingBadgeText {
            drawPill(
                text: trailingBadgeText,
                origin: CGPoint(x: bounds.maxX - 8, y: 8),
                alignRight: true,
                backgroundColor: titleBg,
                textColor: titleFg
            )
        }
    }

    private func drawPill(
        text: String,
        origin: CGPoint,
        alignRight: Bool,
        backgroundColor: UIColor,
        textColor: UIColor
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: textColor
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 7
        let padY: CGFloat = 3
        let pillWidth = textSize.width + padX * 2
        let pillHeight = textSize.height + padY * 2
        let pillX = alignRight ? (origin.x - pillWidth) : origin.x
        let pillRect = CGRect(x: pillX, y: origin.y, width: pillWidth, height: pillHeight)
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: pillHeight * 0.5)
        backgroundColor.setFill()
        pillPath.fill()
        (text as NSString).draw(at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY), withAttributes: attrs)
    }
}

/// 不参与 SwiftUI body 高频重排的放大镜宿主容器：通过 `UUID` token 订阅 `DrawingSession.loupeObserver`。
final class DrawingLoupeContainerView: UIView {
    let canvasView = DrawingLoupeCanvasView()
    var onBoundsChange: (() -> Void)?
    private var lastLayoutBounds: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isHidden = true
        canvasView.isHidden = true
        addSubview(canvasView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastLayoutBounds else { return }
        lastLayoutBounds = bounds
        onBoundsChange?()
    }
}

struct DrawingLoupeHostView: UIViewRepresentable {
    let session: DrawingSession
    let upperFrame: CGRect?
    let lowerFrame: CGRect?
    var paneMode: PaneDisplayMode = .dual
    var dualAxis: DualPaneLayoutAxis = .vertical
    var deviceFamily: AppDeviceFamily = .phone
    var horizontalLeadingInset: CGFloat = 0
    var horizontalTrailingInset: CGFloat = 0
    var singlePanePeriodBarHeight: CGFloat = 0
    var containerOrientation: MultiGridOrientation? = nil
    var handedness: LandscapeHandedness = .rightHanded
    var zoomedPanelFrame: CGRect? = nil

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            upperFrame: upperFrame,
            lowerFrame: lowerFrame,
            paneMode: paneMode,
            dualAxis: dualAxis,
            deviceFamily: deviceFamily,
            horizontalLeadingInset: horizontalLeadingInset,
            horizontalTrailingInset: horizontalTrailingInset
        )
        coordinator.singlePanePeriodBarHeight = singlePanePeriodBarHeight
        coordinator.containerOrientation = containerOrientation
        coordinator.handedness = handedness
        coordinator.zoomedPanelFrame = zoomedPanelFrame
        return coordinator
    }

    func makeUIView(context: Context) -> DrawingLoupeContainerView {
        let container = DrawingLoupeContainerView()
        let coordinator = context.coordinator
        coordinator.containerView = container
        coordinator.session = session
        coordinator.upperFrame = upperFrame
        coordinator.lowerFrame = lowerFrame
        coordinator.paneMode = paneMode
        coordinator.dualAxis = dualAxis
        coordinator.deviceFamily = deviceFamily
        coordinator.horizontalLeadingInset = horizontalLeadingInset
        coordinator.horizontalTrailingInset = horizontalTrailingInset
        coordinator.singlePanePeriodBarHeight = singlePanePeriodBarHeight
        coordinator.containerOrientation = containerOrientation
        coordinator.handedness = handedness
        coordinator.zoomedPanelFrame = zoomedPanelFrame
        container.onBoundsChange = { [weak coordinator] in
            coordinator?.reapplyCurrentState()
        }
        session.setLoupeObserver(token: coordinator.token) { [weak coordinator] state in
            MainActor.assumeIsolated {
                coordinator?.apply(state)
            }
        }
        coordinator.apply(session.activeLoupeState)
        return container
    }

    func updateUIView(_ uiView: DrawingLoupeContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.containerView = uiView
        coordinator.upperFrame = upperFrame
        coordinator.lowerFrame = lowerFrame
        coordinator.paneMode = paneMode
        coordinator.dualAxis = dualAxis
        coordinator.deviceFamily = deviceFamily
        coordinator.horizontalLeadingInset = horizontalLeadingInset
        coordinator.horizontalTrailingInset = horizontalTrailingInset
        coordinator.singlePanePeriodBarHeight = singlePanePeriodBarHeight
        coordinator.containerOrientation = containerOrientation
        coordinator.handedness = handedness
        coordinator.zoomedPanelFrame = zoomedPanelFrame
        uiView.onBoundsChange = { [weak coordinator] in
            coordinator?.reapplyCurrentState()
        }
        coordinator.apply(session.activeLoupeState)
    }

    static func dismantleUIView(_ uiView: DrawingLoupeContainerView, coordinator: Coordinator) {
        uiView.onBoundsChange = nil
        coordinator.session?.clearLoupeObserver(token: coordinator.token)
        coordinator.session = nil
        coordinator.containerView = nil
    }

    @MainActor
    final class Coordinator {
        let token = UUID()
        weak var session: DrawingSession?
        weak var containerView: DrawingLoupeContainerView?
        var upperFrame: CGRect?
        var lowerFrame: CGRect?
        var paneMode: PaneDisplayMode
        var dualAxis: DualPaneLayoutAxis
        var deviceFamily: AppDeviceFamily
        var horizontalLeadingInset: CGFloat
        var horizontalTrailingInset: CGFloat
        var singlePanePeriodBarHeight: CGFloat = 0
        var containerOrientation: MultiGridOrientation? = nil
        var handedness: LandscapeHandedness = .rightHanded
        var zoomedPanelFrame: CGRect? = nil
        var previousSinglePaneCorner: LoupeCorner?

        init(
            upperFrame: CGRect?,
            lowerFrame: CGRect?,
            paneMode: PaneDisplayMode = .dual,
            dualAxis: DualPaneLayoutAxis = .vertical,
            deviceFamily: AppDeviceFamily = .phone,
            horizontalLeadingInset: CGFloat = 0,
            horizontalTrailingInset: CGFloat = 0
        ) {
            self.upperFrame = upperFrame
            self.lowerFrame = lowerFrame
            self.paneMode = paneMode
            self.dualAxis = dualAxis
            self.deviceFamily = deviceFamily
            self.horizontalLeadingInset = horizontalLeadingInset
            self.horizontalTrailingInset = horizontalTrailingInset
        }

        func reapplyCurrentState() {
            apply(session?.activeLoupeState)
        }

        func apply(_ state: DrawingLoupeState?) {
            guard let container = containerView else { return }
            guard let state,
                  let frame = resolvedLoupeFrame(for: state, in: container),
                  frame != .zero else {
                previousSinglePaneCorner = nil
                hideLoupe(in: container)
                return
            }
            container.isHidden = false
            container.canvasView.isHidden = false
            if container.canvasView.frame != frame {
                container.canvasView.frame = frame
            }
            container.canvasView.state = state
            container.canvasView.setNeedsDisplay()
        }

        private func hideLoupe(in container: DrawingLoupeContainerView) {
            container.canvasView.state = nil
            container.canvasView.isHidden = true
            container.isHidden = true
        }

        func resolvedLoupeFrame(for state: DrawingLoupeState, in container: DrawingLoupeContainerView) -> CGRect? {
            switch paneMode {
            case .dual:
                previousSinglePaneCorner = nil
                guard let panels = DrawingLoupeLayout.resolvedDualPanelFrames(
                    upperFrame: upperFrame, lowerFrame: lowerFrame, containerBounds: container.bounds,
                    dualAxis: dualAxis, horizontalLeadingInset: horizontalLeadingInset,
                    horizontalTrailingInset: horizontalTrailingInset
                ) else { return nil }
                return DrawingLoupeLayout.loupeFrame(
                    sourcePanel: state.sourcePanel, upperFrame: panels.upper,
                    lowerFrame: panels.lower, dualAxis: dualAxis, deviceFamily: deviceFamily
                )
            case .single(let visiblePanel):
                guard state.sourcePanel == visiblePanel else { return nil }
                let candidatePanelFrame: CGRect?
                if visiblePanel == .upper {
                    candidatePanelFrame = upperFrame
                } else if visiblePanel == .lower {
                    candidatePanelFrame = lowerFrame
                } else {
                    candidatePanelFrame = zoomedPanelFrame
                }
                guard let visibleFrame = DrawingLoupeLayout.resolvedSinglePanelFrame(
                    panelFrame: candidatePanelFrame,
                    containerBounds: container.bounds,
                    horizontalLeadingInset: horizontalLeadingInset,
                    horizontalTrailingInset: horizontalTrailingInset,
                    topBarHeight: singlePanePeriodBarHeight
                ) else { return nil }
                let resolved = DrawingLoupeLayout.singlePaneLoupeFrame(
                    panelFrame: visibleFrame, fingerPointInPanel: state.focalPointInPanel,
                    topSafeInset: state.topSafeInset, previousCorner: previousSinglePaneCorner, deviceFamily: deviceFamily
                )
                previousSinglePaneCorner = resolved.corner
                return resolved.frame
            case .multiGrid(let template):
                guard let resolved = DrawingLoupeLayout.multiGridLoupeResolution(
                    template: template,
                    sourcePanel: state.sourcePanel,
                    containerBounds: container.bounds,
                    containerOrientation: containerOrientation,
                    handedness: handedness,
                    fingerPointInPanel: state.focalPointInPanel,
                    previousCorner: previousSinglePaneCorner,
                    topSafeInset: state.topSafeInset,
                    horizontalLeadingInset: horizontalLeadingInset,
                    horizontalTrailingInset: horizontalTrailingInset
                ) else {
                    previousSinglePaneCorner = nil
                    return nil
                }
                previousSinglePaneCorner = resolved.corner
                return resolved.frame
            }
        }
    }
}

/// P4.1（D198.2）：设置面板实时放大倍率预览容器，复用 `DrawingLoupeCanvasView` 渲染真实或示例 K 线。
struct DrawingLoupePreviewView: UIViewRepresentable {
    let state: DrawingLoupeState

    func makeUIView(context: Context) -> DrawingLoupeCanvasView {
        let view = DrawingLoupeCanvasView()
        view.isUserInteractionEnabled = false
        view.state = state
        return view
    }

    func updateUIView(_ uiView: DrawingLoupeCanvasView, context: Context) {
        uiView.state = state
    }
}
#endif
