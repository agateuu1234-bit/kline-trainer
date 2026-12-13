// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md（D192–D196）

#if canImport(UIKit)
import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("P4 UIKit 集成：放大镜联动、磁吸命中/脱吸、排除规则与生命周期清理")
struct DrawingLoupeIntegrationTests {

    private static let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    private static func makeCandles(count: Int = 30) -> [KLineCandle] {
        (0..<count).map { i in
            let base = 100.0 + Double(i) * 1.2
            return KLineCandle(
                period: .m3,
                datetime: Int64(20260101 + i),
                open: base,
                high: base + 3.5,
                low: base - 2.5,
                close: base + 0.8,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
    }

    private static func makeMultiBarEngine() -> TrainingEngine {
        let candles = Self.makeCandles(count: 30)
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let engine = TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: 29),
            allCandles: [.m3: candles],
            maxTick: 29,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3
        )
        for _ in 0..<20 {
            engine.holdOrObserve(panel: .upper)
        }
        return engine
    }

    private static func seedRenderState() -> KLineRenderState {
        let seedEngine = Self.makeMultiBarEngine()
        seedEngine.recordRenderBounds(bounds, panel: .upper)
        let seedCoord = ChartContainerView(panel: .upper, engine: seedEngine).makeCoordinator()
        let seedView = KLineView(frame: bounds)
        seedCoord.attach(to: seedView)
        seedCoord.rebuildRenderState(bounds: bounds)
        return seedView.renderState
    }

    private static func makeRig(
        drawing: DrawingObject,
        mode: DrawingSession.DrawingSessionMode = .select,
        snapEnabled: Bool = true
    ) -> (engine: TrainingEngine, coordinator: ChartContainerView.Coordinator, view: KLineView, mapper: CoordinateMapper) {
        let engine = Self.makeMultiBarEngine()
        engine.injectDrawingsForTesting([drawing])
        engine.beginDrawingSession(tool: drawing.toolType)
        engine.drawingSession.setMode(mode)
        DrawingEditRouter.setSnapEnabled(snapEnabled, engine: engine)
        if mode == .draw {
            engine.drawingSession.setCommittedSelection(id: drawing.id, panel: .upper)
        } else {
            engine.drawingSession.setSelection(id: drawing.id, panel: .upper)
        }
        let coordinator = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let view = KLineView(frame: bounds)
        coordinator.attach(to: view)
        coordinator.rebuildRenderState(bounds: bounds)
        let mapper = CoordinateMapper(
            viewport: view.renderState.viewport,
            displayScale: view.traitCollection.displayScale
        )
        return (engine, coordinator, view, mapper)
    }

    @Test("节点拖动激活放大镜，靠近 K 线 high 时触发 snapMatch 并于 ended 归零")
    func nodeDragActivatesLoupeSnapsHighAndClearsOnEnded() throws {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let midOffset = candles.count / 2
        let targetOffset = min(candles.count - 1, midOffset + 2)
        let startCandle = candles[midOffset]
        let targetCandle = candles[targetOffset]
        let startIdxA0 = startIdx + midOffset
        let targetIdx = startIdx + targetOffset
        let midPrice = (startCandle.high + startCandle.low) * 0.5

        let trend = DrawingObject(
            id: "LOUPE-TREND",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: startIdxA0, price: midPrice),
                DrawingAnchor(period: .m3, candleIndex: max(0, startIdxA0 - 3), price: startCandle.low),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: trend)
        let p0 = CGPoint(x: mapper.indexToX(startIdxA0), y: mapper.priceToY(midPrice))
        coord.captureNodeDragCandidateForTesting(at: p0)
        #expect(coord.nodeDragCandidateForTesting != nil)

        let targetHighPt = CGPoint(x: mapper.indexToX(targetIdx), y: mapper.priceToY(targetCandle.high))
        let translation = CGPoint(x: targetHighPt.x - p0.x, y: targetHighPt.y - p0.y + 3.0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: translation, phase: .began)
            let loupeState = engine.drawingSession.activeLoupeState
            #expect(loupeState != nil)
            #expect(loupeState?.sourcePanel == .upper)
            #expect(loupeState?.snapMatch == DrawingSnapMatch(candleIndex: targetIdx, kind: .high, price: targetCandle.high))

            coord.handleNodeDragForTesting(translation: translation, phase: .ended)
        }

        #expect(engine.drawingSession.activeLoupeState == nil)
        #expect(engine.drawings.first?.anchors[0] == DrawingAnchor(period: .m3, candleIndex: targetIdx, price: targetCandle.high))
    }

    @Test("周期线拖线触发放大镜垂直参考线且无价格磁吸，cancelled 清空放大镜")
    func cycleDragActivatesCycleLoupeAndClearsOnCancelled() {
        let state = Self.seedRenderState()
        let startIdx = state.viewport.startIndex

        let cyc = DrawingObject(
            id: "LOUPE-CYC",
            toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: startIdx + 2, price: 100),
                DrawingAnchor(period: .m3, candleIndex: startIdx + 6, price: 100),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: cyc)
        let secondPt = CGPoint(x: mapper.indexToX(startIdx + 6), y: mapper.viewport.mainChartFrame.midY)
        coord.captureNodeDragCandidateForTesting(at: secondPt)
        let capturedMode: DrawingSession.NodeDragMode? = coord.nodeDragCandidateForTesting?.mode
        #expect(capturedMode == DrawingSession.NodeDragMode.cycleSpacing)

        let step = mapper.viewport.geometry.candleStep
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: CGPoint(x: step * 2, y: 15), phase: .began)
            coord.handleNodeDragForTesting(translation: CGPoint(x: step * 2, y: 15), phase: .changed)
            let loupeState = engine.drawingSession.activeLoupeState
            #expect(loupeState != nil)
            #expect(loupeState?.showCycleVerticalGuide == true)
            #expect(loupeState?.snapMatch == nil)
            #expect(engine.drawingSession.nodeDragQuantizedCandleDelta == 2)

            coord.handleNodeDragForTesting(translation: CGPoint(x: step * 2, y: 15), phase: .cancelled)
        }

        #expect(engine.drawingSession.activeLoupeState == nil)
        #expect(engine.drawingSession.nodeDragQuantizedCandleDelta == nil)
    }

    @Test("斐波那契与文字标注气泡本体拖动不激活放大镜，文字尾巴尖触发放大镜")
    func fibAndTextBodyDoNotTriggerLoupeWhileTextTailDoes() throws {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let cMid = candles[candles.count / 2]
        let midPrice = (cMid.high + cMid.low) * 0.5

        // 1) 斐波那契
        let fib = DrawingObject(
            id: "LOUPE-FIB",
            toolType: .fib,
            anchors: [DrawingAnchor(period: .m3, candleIndex: startIdx + 3, price: midPrice)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )
        do {
            let (engine, coord, view, mapper) = Self.makeRig(drawing: fib)
            let x = mapper.indexToX(startIdx + 3)
            coord.captureNodeDragCandidateForTesting(at: CGPoint(x: x, y: mapper.viewport.mainChartFrame.midY))
            let fibMode: DrawingSession.NodeDragMode? = coord.nodeDragCandidateForTesting?.mode
            #expect(fibMode == DrawingSession.NodeDragMode.translateAll)
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: CGPoint(x: 20, y: 0), phase: .began)
                #expect(engine.drawingSession.nodeDragOwner != nil)
                #expect(engine.drawingSession.activeLoupeState == nil)
                coord.handleNodeDragForTesting(translation: CGPoint(x: 20, y: 0), phase: .cancelled)
            }
        }

        // 2) 文字标注气泡本体 vs 尾巴尖
        let textObj = DrawingObject(
            id: "LOUPE-TEXT",
            toolType: .text,
            anchors: [DrawingAnchor(period: .m3, candleIndex: startIdx + 4, price: midPrice)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            text: "标注内容",
            fontSize: 14,
            textColorToken: .orange,
            textForm: .borderFilled,
            tailAnchor: DrawingAnchor(period: .m3, candleIndex: startIdx + 10, price: cMid.low)
        )
        do {
            let (engine, coord, view, mapper) = Self.makeRig(drawing: textObj)
            let geom = try #require(TextTool.visibleGeometry(drawing: textObj, mapper: mapper))
            let bodyPoint = CGPoint(x: geom.bubbleRect.midX, y: geom.bubbleRect.midY)
            coord.captureNodeDragCandidateForTesting(at: bodyPoint)
            let bodyMode: DrawingSession.NodeDragMode? = coord.nodeDragCandidateForTesting?.mode
            #expect(bodyMode == DrawingSession.NodeDragMode.textTranslate)
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: CGPoint(x: 10, y: 10), phase: .began)
                #expect(engine.drawingSession.nodeDragOwner != nil)
                #expect(engine.drawingSession.activeLoupeState == nil)
                coord.handleNodeDragForTesting(translation: CGPoint(x: 10, y: 10), phase: .cancelled)
            }
        }

        do {
            let (engine, coord, view, mapper) = Self.makeRig(drawing: textObj)
            let tailPoint = CGPoint(x: mapper.indexToX(startIdx + 10), y: mapper.priceToY(cMid.low))
            coord.captureNodeDragCandidateForTesting(at: tailPoint)
            let tailMode: DrawingSession.NodeDragMode? = coord.nodeDragCandidateForTesting?.mode
            #expect(tailMode == DrawingSession.NodeDragMode.textTail)
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -15), phase: .began)
                #expect(engine.drawingSession.activeLoupeState != nil)
                #expect(engine.drawingSession.activeLoupeState?.draggingNodeIndex == DrawingNodeGeometry.textTailNodeIndex)
                coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -15), phase: .cancelled)
            }
        }
    }

    @Test("locked == true 拒拖且不弹出放大镜")
    func lockedDrawingRejectsDragAndNeverShowsLoupe() {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let midPrice = (candles[0].high + candles[0].low) * 0.5

        let lockedTrend = DrawingObject(
            id: "LOUPE-LOCKED",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: startIdx + 2, price: midPrice),
                DrawingAnchor(period: .m3, candleIndex: startIdx + 5, price: candles[0].low),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            locked: true
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: lockedTrend)
        let p0 = CGPoint(x: mapper.indexToX(startIdx + 2), y: mapper.priceToY(midPrice))
        coord.captureNodeDragCandidateForTesting(at: p0)
        #expect(coord.nodeDragCandidateForTesting == nil)
        #expect(coord.acceptNodeDragCandidateForTesting() == false)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: CGPoint(x: 15, y: 15), phase: .began)
        }
        #expect(engine.drawingSession.nodeDragOwner == nil)
        #expect(engine.drawingSession.activeLoupeState == nil)
    }

    @Test("DrawingLoupeContainerView 空状态保持隐藏，激活后可见并渲染非空像素")
    func loupeContainerHiddenWhenNilAndRendersWhenActive() throws {
        let container = DrawingLoupeContainerView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        #expect(container.isHidden == true)
        #expect(container.canvasView.isHidden == true)

        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let c = candles[candles.count / 2]

        let hline = DrawingObject(
            id: "LOUPE-RENDER",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: startIdx + 2, price: c.high)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: hline)
        let p0 = CGPoint(x: mapper.indexToX(startIdx + 2), y: mapper.priceToY(c.high))
        coord.captureNodeDragCandidateForTesting(at: p0)
        var loupeState: DrawingLoupeState?
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -5), phase: .began)
            loupeState = engine.drawingSession.activeLoupeState
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -5), phase: .cancelled)
        }
        let activeState = try #require(loupeState)

        let canvas = container.canvasView
        canvas.frame = DrawingLoupeLayout.loupeFrame(
            sourcePanel: activeState.sourcePanel,
            upperFrame: CGRect(x: 0, y: 0, width: 390, height: 300),
            lowerFrame: CGRect(x: 0, y: 300, width: 390, height: 300)
        )
        canvas.state = activeState
        canvas.isHidden = false
        container.isHidden = false

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format)
        let image = renderer.image { _ in
            canvas.draw(canvas.bounds)
        }
        let cgImage = try #require(image.cgImage)
        let data = try #require(cgImage.dataProvider?.data)
        let bytes = CFDataGetBytePtr(data)!
        let byteLen = CFDataGetLength(data)
        var nonZeroAlpha = 0
        for idx in stride(from: 3, to: byteLen, by: 4) where bytes[idx] > 0 {
            nonZeroAlpha += 1
        }
        #expect(nonZeroAlpha > 500)
    }

    @Test("P4.1：种子或局内修改 loupeMagnification = 2.8x 精确透传到 activeLoupeState.magnification")
    func loupeMagnificationPropagatesToActiveState() {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let c = candles[candles.count / 2]

        let hline = DrawingObject(
            id: "LOUPE-MAG",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: startIdx + 2, price: c.high)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: hline)
        engine.drawingSession.seedGlobalDefaults(DrawingGlobalDefaults(loupeMagnification: 2.8))
        #expect(engine.drawingSession.loupeMagnification == 2.8)

        let p0 = CGPoint(x: mapper.indexToX(startIdx + 2), y: mapper.priceToY(c.high))
        coord.captureNodeDragCandidateForTesting(at: p0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -6), phase: .began)
            #expect(engine.drawingSession.activeLoupeState?.magnification == 2.8)
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -6), phase: .cancelled)
        }

        #expect(DrawingEditRouter.setLoupeMagnification(3.2, engine: engine))
        coord.captureNodeDragCandidateForTesting(at: p0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -6), phase: .began)
            #expect(engine.drawingSession.activeLoupeState?.magnification == 3.2)
            coord.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -6), phase: .cancelled)
        }
    }

    @Test("P4.1：仅开收盘价 close 吸附命中「吸附 C」，全关或总关时 snapMatch == nil")
    func closeOnlyAndNoneSnapTargetsBehavior() {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let midOffset = candles.count / 2
        let targetOffset = min(candles.count - 1, midOffset + 2)
        let startCandle = candles[midOffset]
        let targetCandle = candles[targetOffset]
        let startIdxA0 = startIdx + midOffset
        let targetIdx = startIdx + targetOffset
        let midPrice = (startCandle.high + startCandle.low) * 0.5

        let trend = DrawingObject(
            id: "LOUPE-CLOSE-SNAP",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: startIdxA0, price: midPrice),
                DrawingAnchor(period: .m3, candleIndex: max(0, startIdxA0 - 3), price: startCandle.low)
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: trend)
        let p0 = CGPoint(x: mapper.indexToX(startIdxA0), y: mapper.priceToY(midPrice))
        let targetClosePt = CGPoint(x: mapper.indexToX(targetIdx), y: mapper.priceToY(targetCandle.close))
        let translationToClose = CGPoint(x: targetClosePt.x - p0.x, y: targetClosePt.y - p0.y + 3.0)

        #expect(DrawingEditRouter.setSnapTargets(
            DrawingSnapTargets(high: false, low: false, open: false, close: true),
            engine: engine
        ))
        coord.captureNodeDragCandidateForTesting(at: p0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .began)
            let match = engine.drawingSession.activeLoupeState?.snapMatch
            #expect(match == DrawingSnapMatch(candleIndex: targetIdx, kind: .close, price: targetCandle.close))
            #expect(match?.badgeText == String(format: "吸附 C %.2f", targetCandle.close))
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .cancelled)
        }

        // 4 个价位全关 -> 无吸附
        #expect(DrawingEditRouter.setSnapTargets(.none, engine: engine))
        coord.captureNodeDragCandidateForTesting(at: p0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .began)
            #expect(engine.drawingSession.activeLoupeState?.snapMatch == nil)
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .cancelled)
        }

        // 价位开启但总开关关 -> 无吸附
        #expect(DrawingEditRouter.setSnapTargets(.all, engine: engine))
        #expect(DrawingEditRouter.setSnapEnabled(false, engine: engine))
        coord.captureNodeDragCandidateForTesting(at: p0)
        withExtendedLifetime(view) {
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .began)
            #expect(engine.drawingSession.activeLoupeState?.snapMatch == nil)
            coord.handleNodeDragForTesting(translation: translationToClose, phase: .cancelled)
        }
    }

    @Test("P4.1：ChartContainerView 发布 previewSource 且 DrawingLoupePreviewView 渲染真实或兜底非空像素")
    func rebuildRenderStatePublishesPreviewSourceAndPreviewRendersPixels() throws {
        let engine = Self.makeMultiBarEngine()
        let coordinator = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let view = KLineView(frame: Self.bounds)
        coordinator.attach(to: view)
        coordinator.rebuildRenderState(bounds: Self.bounds)

        let source = try #require(engine.drawingSession.previewSource(for: .upper))
        #expect(!source.visibleCandles.isEmpty)

        let previewState = DrawingLoupeLayout.buildPreviewState(
            scheme: .dark,
            magnification: 3.0,
            sourceViewport: source.viewport,
            visibleCandles: source.visibleCandles,
            displayScale: source.displayScale
        )
        #expect(previewState.headerTitle == nil)
        #expect(previewState.trailingBadgeText == "3.0x")

        let previewView = DrawingLoupePreviewView(state: previewState)
        let canvas = DrawingLoupeCanvasView(frame: CGRect(x: 0, y: 0, width: 312, height: 114))
        canvas.state = previewView.state

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format)
        let image = renderer.image { _ in
            canvas.draw(canvas.bounds)
        }
        let cgImage = try #require(image.cgImage)
        let data = try #require(cgImage.dataProvider?.data)
        let bytes = CFDataGetBytePtr(data)!
        let byteLen = CFDataGetLength(data)
        var nonZeroAlpha = 0
        for idx in stride(from: 3, to: byteLen, by: 4) where bytes[idx] > 0 {
            nonZeroAlpha += 1
        }
        #expect(nonZeroAlpha > 500)
    }

    @Test("P4.1：390pt 屏宽下 6 键 DrawingBottomBar 不溢出、等高且不压缩")
    func bottomBarSixKeysFitWithin390Width() {
        let bar = DrawingBottomBar(
            typeRowExpanded: .constant(false),
            lockEnabled: true,
            lockIsOn: false,
            onToggleLock: {},
            deleteEnabled: true,
            onDelete: {},
            undoEnabled: true,
            onUndo: {},
            redoEnabled: true,
            onRedo: {},
            settingsEnabled: true,
            onToggleSettings: {}
        )

        let naturalHost = UIHostingController(rootView: bar.fixedSize(horizontal: true, vertical: false))
        naturalHost.view.setNeedsLayout()
        naturalHost.view.layoutIfNeeded()
        let naturalSize = naturalHost.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: BottomBarMetrics.height))
        #expect(naturalSize.width <= 390.0)
        #expect(naturalSize.height == BottomBarMetrics.height)

        let constrainedHost = UIHostingController(rootView: bar.frame(width: 390))
        constrainedHost.view.bounds = CGRect(x: 0, y: 0, width: 390, height: BottomBarMetrics.height)
        constrainedHost.view.setNeedsLayout()
        constrainedHost.view.layoutIfNeeded()
        let fittingSize = constrainedHost.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        #expect(fittingSize.width <= 390.0)
        #expect(fittingSize.height == BottomBarMetrics.height)

        let reviewBar = DrawingBottomBar(
            typeRowExpanded: .constant(false),
            lockEnabled: true,
            lockIsOn: false,
            onToggleLock: {},
            deleteEnabled: true,
            onDelete: {},
            undoEnabled: true,
            onUndo: {},
            redoEnabled: true,
            onRedo: {},
            showsHideKey: true,
            hideKeyShowsUnhide: false,
            hideTapEnabled: false,
            bulkHideMenuEnabled: true,
            hideAllOriginalsEnabled: true,
            restoreAllOriginalsEnabled: false,
            revealHiddenOriginalsEnabled: false,
            revealingHiddenOriginals: false,
            onToggleHide: {},
            onHideAllOriginals: {},
            onRestoreAllOriginals: {},
            onSetRevealingHiddenOriginals: { _ in },
            settingsEnabled: true,
            onToggleSettings: {}
        )
        let reviewNaturalHost = UIHostingController(rootView: reviewBar.fixedSize(horizontal: true, vertical: false))
        reviewNaturalHost.view.setNeedsLayout()
        reviewNaturalHost.view.layoutIfNeeded()
        let reviewNaturalSize = reviewNaturalHost.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: BottomBarMetrics.height))
        #expect(reviewNaturalSize.width <= 390.0)
        #expect(reviewNaturalSize.height == BottomBarMetrics.height)

        let reviewConstrainedHost = UIHostingController(rootView: reviewBar.frame(width: 390))
        reviewConstrainedHost.view.bounds = CGRect(x: 0, y: 0, width: 390, height: BottomBarMetrics.height)
        reviewConstrainedHost.view.setNeedsLayout()
        reviewConstrainedHost.view.layoutIfNeeded()
        let reviewFittingSize = reviewConstrainedHost.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        #expect(reviewFittingSize.width <= 390.0)
        #expect(reviewFittingSize.height == BottomBarMetrics.height)

        let revealingReviewBar = DrawingBottomBar(
            typeRowExpanded: .constant(false),
            lockEnabled: false,
            lockIsOn: false,
            onToggleLock: {},
            deleteEnabled: false,
            onDelete: {},
            undoEnabled: true,
            onUndo: {},
            redoEnabled: false,
            onRedo: {},
            showsHideKey: true,
            hideKeyShowsUnhide: true,
            hideTapEnabled: true,
            bulkHideMenuEnabled: true,
            hideAllOriginalsEnabled: false,
            restoreAllOriginalsEnabled: true,
            revealHiddenOriginalsEnabled: true,
            revealingHiddenOriginals: true,
            onToggleHide: {},
            onHideAllOriginals: {},
            onRestoreAllOriginals: {},
            onSetRevealingHiddenOriginals: { _ in },
            settingsEnabled: true,
            onToggleSettings: {}
        )
        let revealingNaturalHost = UIHostingController(rootView: revealingReviewBar.fixedSize(horizontal: true, vertical: false))
        revealingNaturalHost.view.setNeedsLayout()
        revealingNaturalHost.view.layoutIfNeeded()
        let revealingNaturalSize = revealingNaturalHost.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: BottomBarMetrics.height))
        #expect(revealingNaturalSize.width <= 390.0)
        #expect(revealingNaturalSize.height == BottomBarMetrics.height)
    }

    @Test("P4.1b：放大镜全幅十字星始终穿过被拖节点中心而非固定居中")
    func loupeCrosshairTracksDraggedRealNodeCenterPixels() throws {
        let startIdx = 18
        let candles = (0..<5).map { offset in
            KLineCandle(
                period: .m3,
                datetime: Int64(20260101 + offset),
                open: 109.0,
                high: 111.5,
                low: 108.0,
                close: 110.5,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: startIdx + offset,
                endGlobalIndex: startIdx + offset
            )
        }
        let srcVP = ChartViewport(
            startIndex: startIdx,
            visibleCount: 5,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 90.0, max: 130.0),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 260)
        )
        let trend = DrawingObject(
            id: "LOUPE-RETICLE-NODE",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 21, price: 111.5),
                DrawingAnchor(period: .m3, candleIndex: 22, price: 113.0)
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )
        let loupeState = DrawingLoupeState(
            sourcePanel: .upper,
            scheme: .dark,
            magnification: 2.2,
            sourceViewport: srcVP,
            visibleCandles: candles[...],
            drawings: [trend],
            draggingDrawingID: trend.id,
            draggingNodeIndex: 0,
            focalCandleIndex: 20.0,
            focalPrice: 110.0,
            snapMatch: DrawingSnapMatch(candleIndex: 21, kind: .high, price: 111.5),
            showCycleVerticalGuide: false,
            displayScale: 1.0
        )

        let canvas = DrawingLoupeCanvasView(frame: CGRect(x: 0, y: 0, width: 378, height: 137))
        canvas.state = loupeState

        let zoomed = try #require(
            DrawingLoupeLayout.zoomedMapper(
                sourceViewport: srcVP,
                focalCandleIndex: loupeState.focalCandleIndex,
                focalPrice: loupeState.focalPrice,
                loupeBounds: canvas.bounds,
                magnification: loupeState.magnification,
                displayScale: 1.0
            )
        )
        let nodePoint = CGPoint(x: zoomed.indexToX(21), y: zoomed.priceToY(111.5))
        #expect(abs(nodePoint.x - canvas.bounds.midX) > 15.0)
        #expect(abs(nodePoint.y - canvas.bounds.midY) > 15.0)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format)
        let image = renderer.image { _ in
            canvas.draw(canvas.bounds)
        }
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = cgImage.bytesPerRow
        let data = try #require(cgImage.dataProvider?.data)
        let bytes = CFDataGetBytePtr(data)!

        func isSnapGreenPixel(x: Int, y: Int) -> Bool {
            guard x >= 0, x < width, y >= 0, y < height else { return false }
            let offset = y * bytesPerRow + x * 4
            let b = Int(bytes[offset])
            let g = Int(bytes[offset + 1])
            let r = Int(bytes[offset + 2])
            return g > r + 35 && g > b + 35
        }

        let nodeY = Int(round(nodePoint.y))
        let nodeX = Int(round(nodePoint.x))
        let midY = Int(round(canvas.bounds.midY))
        let midX = Int(round(canvas.bounds.midX))

        let hasHorizontalAtNodeY = (nodeY - 1...nodeY + 1).contains { y in
            isSnapGreenPixel(x: 12, y: y)
        }
        let hasVerticalAtNodeX = (nodeX - 1...nodeX + 1).contains { x in
            isSnapGreenPixel(x: x, y: height - 8)
        }
        let hasHorizontalAtCenterMidY = (midY - 1...midY + 1).contains { y in
            isSnapGreenPixel(x: 12, y: y)
        }
        let hasVerticalAtCenterMidX = (midX - 1...midX + 1).contains { x in
            isSnapGreenPixel(x: x, y: height - 8)
        }

        #expect(hasHorizontalAtNodeY)
        #expect(hasVerticalAtNodeX)
        #expect(hasHorizontalAtCenterMidY == false)
        #expect(hasVerticalAtCenterMidX == false)
    }

    @Test("A1 Task 5：DrawingLoupeCanvasView 在草稿 pendingAnchors 拖动态渲染线段、◎ 与准星锁节点")
    func loupeCanvasRendersPendingPolylineAndLocksReticle() throws {
        let startIdx = 20
        let candles = (0..<5).map { offset in
            KLineCandle(
                period: .m3,
                datetime: Int64(1_700_000_000 + offset * 180),
                open: 109.0,
                high: 112.0,
                low: 108.0,
                close: 110.5,
                volume: 500,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: startIdx + offset,
                endGlobalIndex: startIdx + offset
            )
        }
        let srcVP = ChartViewport(
            startIndex: startIdx,
            visibleCount: 5,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 90.0, max: 130.0),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 260)
        )
        let pending = [
            DrawingAnchor(period: .m3, candleIndex: 20, price: 106.0),
            DrawingAnchor(period: .m3, candleIndex: 21, price: 111.5),
            DrawingAnchor(period: .m3, candleIndex: 23, price: 107.0)
        ]
        let state = DrawingLoupeState(
            sourcePanel: .upper,
            scheme: .dark,
            magnification: 2.2,
            sourceViewport: srcVP,
            visibleCandles: candles[...],
            drawings: [],
            draggingDrawingID: DrawingSession.polylineDraftPreviewID,
            draggingNodeIndex: 1,
            focalCandleIndex: 20.0,
            focalPrice: 110.0,
            snapMatch: DrawingSnapMatch(candleIndex: 21, kind: .high, price: 111.5),
            showCycleVerticalGuide: false,
            displayScale: 1.0,
            pendingAnchors: pending,
            pendingStyle: DrawingDefaultStyle()
        )
        let canvas = DrawingLoupeCanvasView(frame: CGRect(x: 0, y: 0, width: 378, height: 137))
        canvas.state = state
        let zoomed = try #require(
            DrawingLoupeLayout.zoomedMapper(
                sourceViewport: srcVP,
                focalCandleIndex: state.focalCandleIndex,
                focalPrice: state.focalPrice,
                loupeBounds: canvas.bounds,
                magnification: state.magnification,
                displayScale: 1.0
            )
        )
        let nodePt = CGPoint(x: zoomed.indexToX(21), y: zoomed.priceToY(111.5))

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format)
        let image = renderer.image { _ in canvas.draw(canvas.bounds) }
        let cgImage = try #require(image.cgImage)
        let data = try #require(cgImage.dataProvider?.data)
        let bytes = CFDataGetBytePtr(data)!
        let bpr = cgImage.bytesPerRow
        let w = cgImage.width, h = cgImage.height

        func isSnapGreen(x: Int, y: Int) -> Bool {
            guard x >= 0, x < w, y >= 0, y < h else { return false }
            let off = y * bpr + x * 4
            let b = Int(bytes[off]), g = Int(bytes[off + 1]), r = Int(bytes[off + 2])
            return g > r + 35 && g > b + 35
        }
        let ny = Int(round(nodePt.y)), nx = Int(round(nodePt.x))
        #expect((ny - 1...ny + 1).contains { isSnapGreen(x: 12, y: $0) })
        #expect((nx - 1...nx + 1).contains { isSnapGreen(x: $0, y: h - 8) })
    }

    @Test("D2a DrawingLoupeHostView 在 iPad 竖/横双屏与单屏间切换时精准对齐且不残留旧半区矩形")
    func padLoupeHostViewAllModesAndAxisTransitions() {
        let state = Self.seedRenderState()
        let session = DrawingSession()
        let loupeState = DrawingLoupeState(
            sourcePanel: .upper,
            scheme: .dark,
            magnification: 2.2,
            sourceViewport: state.viewport,
            visibleCandles: state.visibleCandles,
            drawings: [],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: Double(state.viewport.startIndex + 5),
            focalPrice: 110.0,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: 2.0,
            focalPointInPanel: CGPoint(x: 80, y: 120),
            topSafeInset: 28
        )

        let portraitUpper = CGRect(x: 0, y: 0, width: 768, height: 420)
        let portraitLower = CGRect(x: 0, y: 421, width: 768, height: 420)
        let host = DrawingLoupeHostView(
            session: session,
            upperFrame: portraitUpper,
            lowerFrame: portraitLower,
            paneMode: .dual,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        let coordinator = host.makeCoordinator()
        let container = DrawingLoupeContainerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 900))
        coordinator.containerView = container
        coordinator.session = session

        // 1. Portrait Dual -> fills opposite lower panel horizontally & vertically (6pt inset).
        coordinator.apply(loupeState)
        #expect(!container.isHidden)
        #expect(container.canvasView.frame == portraitLower.insetBy(dx: 6, dy: 6))

        // 2. Rotate to Landscape Dual -> fills opposite right panel cleanly.
        let landscapeLeft = CGRect(x: 0, y: 0, width: 511, height: 640)
        let landscapeRight = CGRect(x: 512, y: 0, width: 512, height: 640)
        coordinator.upperFrame = landscapeLeft
        coordinator.lowerFrame = landscapeRight
        coordinator.dualAxis = .horizontal
        coordinator.apply(loupeState)
        #expect(container.canvasView.frame == landscapeRight.insetBy(dx: 6, dy: 6))

        // 3. Rotate back to Portrait Dual -> must NOT keep left/right half frame.
        coordinator.upperFrame = portraitUpper
        coordinator.lowerFrame = portraitLower
        coordinator.dualAxis = .vertical
        coordinator.apply(loupeState)
        #expect(container.canvasView.frame == portraitLower.insetBy(dx: 6, dy: 6))

        // 4. Portrait Single -> full width x 1/3 height.
        let portraitSingle = CGRect(x: 0, y: 36, width: 768, height: 840)
        coordinator.paneMode = .single(.upper)
        coordinator.upperFrame = portraitSingle
        coordinator.lowerFrame = nil
        coordinator.apply(loupeState)
        #expect(container.canvasView.frame.width == portraitSingle.width - 12)
        #expect(container.canvasView.frame.height == floor(portraitSingle.height / 3.0))

        // 5. Landscape Single -> 1/3 width x full chart height.
        let landscapeSingle = CGRect(x: 0, y: 36, width: 1112, height: 640)
        container.frame = CGRect(x: 0, y: 0, width: 1112, height: 676)
        coordinator.dualAxis = .horizontal
        coordinator.upperFrame = landscapeSingle
        coordinator.apply(loupeState)
        #expect(container.canvasView.frame.width == floor(landscapeSingle.width / 3.0))
        #expect(container.canvasView.frame.height == landscapeSingle.height - 12)
    }

    private static func makePhoneTestLoupeState(
        from state: KLineRenderState,
        sourcePanel: PanelId,
        focalPoint: CGPoint = CGPoint(x: 80, y: 120)
    ) -> DrawingLoupeState {
        DrawingLoupeState(
            sourcePanel: sourcePanel,
            scheme: .dark,
            magnification: 2.2,
            sourceViewport: state.viewport,
            visibleCandles: state.visibleCandles,
            drawings: [],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: Double(state.viewport.startIndex + 5),
            focalPrice: 110.0,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: 2.0,
            focalPointInPanel: focalPoint,
            topSafeInset: 24
        )
    }

    @Test("iPhone 竖/横双周期 DrawingLoupeHostView 占满对侧全区域（主图+副图）且遵守紧凑横屏安全区")
    func phoneDualPaneLoupeHostFillsFullOppositePanelAndRespectsSafeInsets() {
        let state = Self.seedRenderState()
        let session = DrawingSession()
        let portraitUpper = CGRect(x: 0, y: 0, width: 390, height: 340)
        let portraitLower = CGRect(x: 0, y: 341, width: 390, height: 340)
        let host = DrawingLoupeHostView(
            session: session,
            upperFrame: portraitUpper,
            lowerFrame: portraitLower,
            paneMode: .dual,
            dualAxis: .vertical,
            deviceFamily: .phone
        )
        let coordinator = host.makeCoordinator()
        let container = DrawingLoupeContainerView(frame: CGRect(x: 0, y: 0, width: 390, height: 681))
        coordinator.containerView = container
        coordinator.session = session

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper))
        #expect(!container.isHidden && !container.canvasView.isHidden)
        #expect(container.canvasView.frame == portraitLower.insetBy(dx: 6, dy: 6))
        #expect(!container.canvasView.frame.intersects(portraitUpper))
        #expect(container.bounds.contains(container.canvasView.frame))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false, drawingModeActive: true, isLoupeActive: true,
            paneMode: .dual, dualPaneAxis: .vertical, deviceFamily: .phone
        ))

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .lower))
        #expect(container.canvasView.frame == portraitUpper.insetBy(dx: 6, dy: 6))
        #expect(!container.canvasView.frame.intersects(portraitLower))
        #expect(container.bounds.contains(container.canvasView.frame))

        let landscapeLeft = CGRect(x: 59, y: 0, width: 392, height: 320)
        let landscapeRight = CGRect(x: 452, y: 0, width: 392, height: 320)
        container.frame = CGRect(x: 0, y: 0, width: 844, height: 320)
        coordinator.dualAxis = .horizontal
        coordinator.horizontalLeadingInset = 59
        coordinator.horizontalTrailingInset = 0
        coordinator.upperFrame = landscapeLeft
        coordinator.lowerFrame = landscapeRight

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper))
        #expect(container.canvasView.frame == landscapeRight.insetBy(dx: 6, dy: 6))
        #expect(container.canvasView.frame.height == 308 && container.canvasView.frame.maxX <= 838)
        #expect(!container.canvasView.frame.intersects(landscapeLeft))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true, drawingModeActive: true, isLoupeActive: true,
            paneMode: .dual, dualPaneAxis: .horizontal, deviceFamily: .phone
        ))

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .lower))
        #expect(container.canvasView.frame == landscapeLeft.insetBy(dx: 6, dy: 6))
        #expect(container.canvasView.frame.minX == 65 && container.canvasView.frame.height == 308)
        #expect(!container.canvasView.frame.intersects(landscapeRight))

        // Dynamic Island 180-degree flip with stale pre-flip frames must stay inside trailing safe area.
        coordinator.horizontalLeadingInset = 0
        coordinator.horizontalTrailingInset = 59
        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper))
        #expect(container.canvasView.frame.minX >= 6 && container.canvasView.frame.maxX <= 844 - 59 - 6)
        #expect(container.canvasView.frame.height == 308)

        let portraitSingle = CGRect(x: 0, y: 0, width: 390, height: 600)
        container.frame = portraitSingle
        coordinator.paneMode = .single(.upper)
        coordinator.dualAxis = .vertical
        coordinator.horizontalLeadingInset = 0
        coordinator.horizontalTrailingInset = 0
        coordinator.upperFrame = portraitSingle
        coordinator.lowerFrame = nil
        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 90, y: 300)))
        #expect(container.canvasView.frame.size == CGSize(width: 378, height: 200))
        #expect(container.canvasView.frame.minX == 6)
        #expect(container.canvasView.frame.minY == 28)

        coordinator.apply(nil)
        #expect(container.isHidden && container.canvasView.isHidden)
        #expect(!DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true, drawingModeActive: true, isLoupeActive: false,
            paneMode: .dual, dualPaneAxis: .horizontal, deviceFamily: .phone
        ))
    }

    @Test("iPhone 竖/横单周期 DrawingLoupeHostView 全屏尺寸、自动避让、180°安全区翻转与样式面板压制恢复")
    func phoneSinglePaneLoupeHostFullSizeAvoidanceSafeAreaAndSuppression() {
        let state = Self.seedRenderState()
        let session = DrawingSession()
        let portraitContainer = CGRect(x: 0, y: 0, width: 390, height: 660)
        let portraitUpper = CGRect(x: 0, y: 30, width: 390, height: 630)
        let host = DrawingLoupeHostView(
            session: session,
            upperFrame: portraitUpper,
            lowerFrame: nil,
            paneMode: .single(.upper),
            dualAxis: .vertical,
            deviceFamily: .phone,
            singlePanePeriodBarHeight: 30
        )
        let coordinator = host.makeCoordinator()
        let container = DrawingLoupeContainerView(frame: portraitContainer)
        coordinator.containerView = container
        coordinator.session = session
        container.onBoundsChange = { [weak coordinator] in
            coordinator?.reapplyCurrentState()
        }

        // 1. iPhone 竖屏单周期：手指在上半区 -> 停靠底部全宽 x 1/3 高
        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 120, y: 120)))
        #expect(!container.isHidden && !container.canvasView.isHidden)
        #expect(container.canvasView.frame == CGRect(x: 6, y: 447, width: 378, height: 210))
        #expect(container.canvasView.frame.maxY == 657)

        // 20pt 垂直滞回死区内保持底部停靠；越过 midY + 20 切回顶部全宽并避开图例带
        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 120, y: 315 + 19)))
        #expect(container.canvasView.frame.maxY == 657)

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 120, y: 315 + 21)))
        #expect(container.canvasView.frame.minY == 58)
        #expect(container.canvasView.frame.size == CGSize(width: 378, height: 210))

        // 2. iPhone 紧凑横屏单周期：左半侧手指停靠右侧 1/3 宽 x 全高；右半侧手指停靠左侧
        let landscapeContainer = CGRect(x: 0, y: 0, width: 844, height: 320)
        let landscapeLeadingUpper = CGRect(x: 59, y: 24, width: 785, height: 296)
        container.frame = landscapeContainer
        coordinator.dualAxis = .horizontal
        coordinator.horizontalLeadingInset = 59
        coordinator.horizontalTrailingInset = 0
        coordinator.singlePanePeriodBarHeight = 24
        coordinator.upperFrame = landscapeLeadingUpper

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 100, y: 140)))
        #expect(container.canvasView.frame == CGRect(x: 577, y: 30, width: 261, height: 284))
        #expect(container.canvasView.frame.maxX == 838)

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 650, y: 140)))
        #expect(container.canvasView.frame == CGRect(x: 65, y: 30, width: 261, height: 284))

        // 3. 180° 灵动岛翻转（leading=0, trailing=59），即使残留旧 upperFrame 也不越过安全区或周期栏
        coordinator.horizontalLeadingInset = 0
        coordinator.horizontalTrailingInset = 59
        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 100, y: 140)))
        #expect(container.canvasView.frame.minX >= 6 && container.canvasView.frame.maxX <= 844 - 59 - 6)
        #expect(container.canvasView.frame.minY == 30)
        #expect(container.canvasView.frame.size == CGSize(width: 261, height: 284))

        coordinator.apply(Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 650, y: 140)))
        #expect(container.canvasView.frame.minX == 6)
        #expect(container.canvasView.frame.maxX <= 844 - 59 - 6)
        #expect(container.canvasView.frame.minY == 30)
        #expect(container.canvasView.frame.size == CGSize(width: 261, height: 284))

        // 4. 90° 旋回竖屏且 upperFrame 仍残留横屏几何时，container bounds 变化通过 onBoundsChange 重算为竖屏全宽 x 1/3 高
        let activeUpperFinger = Self.makePhoneTestLoupeState(from: state, sourcePanel: .upper, focalPoint: CGPoint(x: 120, y: 120))
        session.setActiveLoupeState(activeUpperFinger)
        coordinator.dualAxis = .vertical
        coordinator.horizontalLeadingInset = 0
        coordinator.horizontalTrailingInset = 0
        coordinator.singlePanePeriodBarHeight = 30
        container.frame = portraitContainer
        container.setNeedsLayout()
        container.layoutIfNeeded()
        #expect(container.canvasView.frame == CGRect(x: 6, y: 447, width: 378, height: 210))
        #expect(container.bounds.contains(container.canvasView.frame))

        // 5. 放大镜激活期样式面板被 shouldSuppressForLoupe 压制且清盾；松手后恢复且无下面板残盾
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false, drawingModeActive: true, isLoupeActive: true,
            paneMode: .single(.upper), dualPaneAxis: .vertical, deviceFamily: .phone
        ))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true, drawingModeActive: true, isLoupeActive: true,
            paneMode: .single(.upper), dualPaneAxis: .horizontal, deviceFamily: .phone
        ))
        let styleOverlayFrame = CGRect(x: 8, y: 38, width: 374, height: 48)
        #expect(DrawingShieldGeometry.resolveStyleShields(
            paneMode: .single(.upper),
            stylePanelVisible: false,
            overlayFrame: styleOverlayFrame,
            upperFrame: portraitUpper,
            lowerFrame: nil
        ) == .clearAll)

        session.setActiveLoupeState(nil)
        coordinator.apply(nil)
        #expect(container.isHidden && container.canvasView.isHidden)
        #expect(!DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false, drawingModeActive: true, isLoupeActive: false,
            paneMode: .single(.upper), dualPaneAxis: .vertical, deviceFamily: .phone
        ))
        if case .resolved(let upperShield, let lowerShield) = DrawingShieldGeometry.resolveStyleShields(
            paneMode: .single(.upper),
            stylePanelVisible: true,
            overlayFrame: styleOverlayFrame,
            upperFrame: portraitUpper,
            lowerFrame: nil
        ) {
            #expect(upperShield != .unshielded)
            #expect(lowerShield == .unshielded)
        } else {
            Issue.record("松手恢复后单周期样式面板盾应准确恢复到 .upper 且零 .lower 残盾")
        }
    }

    @Test("D2a 折线选择态拖动节点时：按下/拖动中不触发自动躲避置 .pending，抬手正常落盘并触发躲避")
    func polylineSelectNodeDragSurvivesAutoDodgeOnTouchDown() throws {
        let state = Self.seedRenderState()
        let candles = Array(state.visibleCandles)
        let startIdx = state.viewport.startIndex
        let a0Idx = startIdx + 3
        let a1Idx = startIdx + 7
        let a2Idx = startIdx + 12
        let targetIdx = startIdx + 14
        let a0Price = candles[3].low
        let a1Price = candles[7].high
        let a2Price = (candles[12].high + candles[12].low) * 0.5
        let targetPrice = candles[14].high

        let polyline = DrawingObject(
            id: "POLYLINE-SELECT-DRAG",
            toolType: .polyline,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: a0Idx, price: a0Price),
                DrawingAnchor(period: .m3, candleIndex: a1Idx, price: a1Price),
                DrawingAnchor(period: .m3, candleIndex: a2Idx, price: a2Price),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )

        let (engine, coord, view, mapper) = Self.makeRig(drawing: polyline, mode: .select, snapEnabled: true)
        var touchNotifyCount = 0
        var lastPanelSize: CGSize?
        var simulatedSinglePanePosition: DrawingStylePanelPosition = .bottom
        coord.onDrawingTouchPoint = { touchPanel, point, panelSize in
            touchNotifyCount += 1
            lastPanelSize = panelSize
            simulatedSinglePanePosition = DrawingStylePanelLayout.resolvedVerticalDockPosition(
                drawingModeActive: engine.drawingSession.drawingModeActive,
                touch: VerticalDockTouchContext(
                    panel: touchPanel,
                    touchYInPanel: point.y,
                    panelHeight: panelSize.height,
                    paneMode: .single(touchPanel),
                    dualPaneAxis: .vertical
                ),
                currentPosition: simulatedSinglePanePosition
            )
            // Simulate TrainingView flipping style panel position and entering .pending before SwiftUI re-layout.
            engine.drawingSession.setStylePanelVisible(true)
        }

        let p2 = CGPoint(x: mapper.indexToX(a2Idx), y: mapper.priceToY(a2Price))
        let targetPt = CGPoint(x: mapper.indexToX(targetIdx), y: mapper.priceToY(targetPrice))
        let translation = CGPoint(x: targetPt.x - p2.x, y: targetPt.y - p2.y)

        withExtendedLifetime(view) {
            // Simulate touch down via arbiter + view hooks.
            coord.arbiterForTesting.onSingleTouchDown?(p2)
            view.onTouchDown?(p2)
            #expect(touchNotifyCount == 0, "Touch-down must stay read-only and never trigger auto-dodge .pending")
            #expect(simulatedSinglePanePosition == .bottom)
            #expect(coord.acceptNodeDragCandidateForTesting())

            coord.handleNodeDragForTesting(translation: .zero, phase: .began)
            #expect(touchNotifyCount == 0)

            coord.handleNodeDragForTesting(translation: translation, phase: .changed)
            #expect(touchNotifyCount == 0, "120Hz drag frames must not trigger SwiftUI auto-dodge invalidations")
            #expect(engine.drawingSession.nodeDragOwner != nil)

            coord.handleNodeDragForTesting(translation: translation, phase: .ended)
            #expect(touchNotifyCount == 1, "Completed drag notifies auto-dodge once after commit")
            #expect(lastPanelSize == view.bounds.size)

            // Post-commit tap in the lower half of the main plot moves single-pane position .bottom -> .top.
            engine.drawingSession.setShield(.unshielded, panel: .upper)
            let lowerHalfY = mapper.viewport.mainChartFrame.maxY - 2
            #expect(lowerHalfY > view.bounds.height * 0.5 + 24)
            #expect(lowerHalfY <= mapper.viewport.mainChartFrame.maxY)
            coord.handleDrawingTapForTesting(at: CGPoint(x: mapper.indexToX(a0Idx), y: lowerHalfY))
            #expect(touchNotifyCount == 2)
            #expect(simulatedSinglePanePosition == .top)
        }

        #expect(engine.drawingSession.nodeDragOwner == nil)
        let committed = try #require(engine.drawings.first)
        #expect(committed.anchors[2].candleIndex == targetIdx)
        #expect(committed.anchors[2].price == targetPrice)
    }

    @Test("D2a 双屏跨轴旧几何兜底与 Container bounds 变化自动重算放大镜区域（不互换半屏）")
    func dualPaneHostResistsStaleCrossAxisFramesAndRelayoutsOnBoundsChange() {
        let state = Self.seedRenderState()
        let session = DrawingSession()

        func makeLoupeState(sourcePanel: PanelId) -> DrawingLoupeState {
            DrawingLoupeState(
                sourcePanel: sourcePanel,
                scheme: .dark,
                magnification: 2.2,
                sourceViewport: state.viewport,
                visibleCandles: state.visibleCandles,
                drawings: [],
                draggingDrawingID: nil,
                draggingNodeIndex: nil,
                focalCandleIndex: Double(state.viewport.startIndex + 5),
                focalPrice: 110.0,
                snapMatch: nil,
                showCycleVerticalGuide: false,
                displayScale: 2.0,
                focalPointInPanel: CGPoint(x: 80, y: 120),
                topSafeInset: 28
            )
        }

        let host = DrawingLoupeHostView(
            session: session,
            upperFrame: CGRect(x: 0, y: 0, width: 372, height: 960),
            lowerFrame: CGRect(x: 373, y: 0, width: 371, height: 960),
            paneMode: .dual,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        let coordinator = host.makeCoordinator()
        let container = DrawingLoupeContainerView(frame: CGRect(x: 0, y: 0, width: 744, height: 960))
        coordinator.containerView = container
        coordinator.session = session
        container.onBoundsChange = { [weak coordinator] in
            coordinator?.reapplyCurrentState()
        }

        // 1. Portrait vertical dual-pane with stale left/right upperFrame/lowerFrame -> must still fill full bottom/top halves.
        coordinator.apply(makeLoupeState(sourcePanel: .upper))
        #expect(!container.isHidden)
        #expect(container.canvasView.frame.minY > 480)
        #expect(container.canvasView.frame.width == CGFloat(744 - 12))

        coordinator.apply(makeLoupeState(sourcePanel: .lower))
        #expect(!container.isHidden)
        #expect(container.canvasView.frame.maxY < 480)
        #expect(container.canvasView.frame.width == CGFloat(744 - 12))

        // 2. Landscape horizontal dual-pane with stale top/bottom upperFrame/lowerFrame -> must still fill full right/left halves.
        coordinator.dualAxis = .horizontal
        coordinator.upperFrame = CGRect(x: 0, y: 0, width: 1133, height: 299.5)
        coordinator.lowerFrame = CGRect(x: 0, y: 300.5, width: 1133, height: 299.5)
        container.frame = CGRect(x: 0, y: 0, width: 1133, height: 600)
        container.setNeedsLayout()
        container.layoutIfNeeded()

        coordinator.apply(makeLoupeState(sourcePanel: .upper))
        #expect(container.canvasView.frame.minX > 566)
        #expect(container.canvasView.frame.height == CGFloat(600 - 12))

        coordinator.apply(makeLoupeState(sourcePanel: .lower))
        #expect(container.canvasView.frame.maxX < 567)
        #expect(container.canvasView.frame.height == CGFloat(600 - 12))

        // 3. Active loupe on container resize -> layoutSubviews triggers reapplyCurrentState automatically.
        let activeState = makeLoupeState(sourcePanel: .upper)
        session.setActiveLoupeState(activeState)
        container.frame = CGRect(x: 0, y: 0, width: 980, height: 540)
        container.setNeedsLayout()
        container.layoutIfNeeded()
        #expect(container.canvasView.frame.minX > 490)
        #expect(container.canvasView.frame.height == CGFloat(540 - 12))
        session.setActiveLoupeState(nil)
    }

    @Test("R2 ChartGestureArbiter .guarded 拦截 17pt 微滑防误切并保留微滑点恢复、允许 85pt 释放切周期且水平平移无阻")
    func arbiterGuardedPolicyProtectsMicroSlipRecoveryAndAllowsDeliberateSwipe() {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let arbiter = ChartGestureArbiter()
        arbiter.attach(to: view)
        arbiter.drawingMode = true
        arbiter.verticalPeriodSwipePolicyProvider = { .guarded }
        arbiter.isInteractiveVerticalDragEnabled = { true }
        arbiter.isMidStrokeVerticalSwipeEnabled = { true }

        var swipes: [SwipeDirection] = []
        var drags: [VerticalDragEmission] = []
        var taps: [CGPoint] = []
        var pans: [(CGFloat, GesturePhase)] = []
        arbiter.onVerticalSwipe = { swipes.append($0) }
        arbiter.onVerticalDrag = { drags.append($0) }
        arbiter.onTap = { taps.append($0) }
        arbiter.onPan = { delta, _, phase in pans.append((delta, phase)) }

        // 1. 17pt fast vertical micro-slip -> zero swipe/drag, recovers tap via PR #282 micro-slip rule.
        let origin1 = CGPoint(x: 150, y: 200)
        arbiter.handleSinglePanForTesting(phase: .began, location: origin1, translation: .zero, velocityX: 0, velocityY: 0)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 150, y: 183), translation: CGPoint(x: 0, y: -17), velocityX: 0, velocityY: -450)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 150, y: 183), translation: CGPoint(x: 0, y: -17), velocityX: 0, velocityY: -450)
        #expect(swipes.isEmpty)
        #expect(drags.isEmpty)
        #expect(taps == [origin1])

        // 2. Deliberate 85pt vertical swipe -> suppressed mid-stroke, emits .up on .ended only.
        let origin2 = CGPoint(x: 150, y: 300)
        arbiter.handleSinglePanForTesting(phase: .began, location: origin2, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 160, y: 215), translation: CGPoint(x: 10, y: -85), velocityX: 0, velocityY: -300)
        #expect(swipes.isEmpty)
        #expect(drags.isEmpty)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 160, y: 215), translation: CGPoint(x: 10, y: -85), velocityX: 0, velocityY: -300)
        #expect(swipes == [.up])
        #expect(drags.isEmpty)

        // 3. Horizontal pan emits normal pan deltas unblocked.
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 120, y: 200), translation: CGPoint(x: 30, y: 0), velocityX: 300, velocityY: 0)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 180, y: 200), translation: CGPoint(x: 90, y: 0), velocityX: 350, velocityY: 0)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 180, y: 200), translation: CGPoint(x: 90, y: 0), velocityX: 350, velocityY: 0)
        #expect(pans.contains { $0.0 == 60 && $0.1 == .changed })

        // 4. Supersede during vertical movement under .guarded emits zero .cancelled verticalDrag.
        arbiter.handleSinglePanForTesting(phase: .began, location: origin2, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 150, y: 250), translation: CGPoint(x: 0, y: -50))
        arbiter.crosshairMode = true
        #expect(drags.isEmpty)
    }

    @Test("R2 Coordinator 绑定 verticalPeriodSwipePolicyProvider：画线态返回 .guarded、非画线态返回 .standard，且 onRequestPeriodSwitch 可拦截草稿期竖滑")
    func coordinatorWiresPolicyProviderAndDraftPeriodSwitchInterception() throws {
        let engine = try TrainingEnginePeriodPaneTests.makeEngine(
            order: [.m3, .m15, .m60, .daily],
            paneMode: .dual,
            upper: .m15,
            lower: .m60
        )
        let view = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let coordinator = ChartContainerView.Coordinator(panel: .upper, engine: engine)
        coordinator.attach(to: view)

        var interceptedTargets: [(PeriodDirection, SwipeDirection?, CGFloat)] = []
        var allowSwitch = true
        coordinator.sync(
            panel: .upper,
            engine: engine,
            view: view,
            drawingCallbacks: ChartDrawingInteractionCallbacks(
                onRequestPeriodSwitch: { direction, swipe, velocityY in
                    interceptedTargets.append((direction, swipe, velocityY))
                    if !allowSwitch { return false }
                    return DrawingEditRouter.hasUnfinishedDraft(engine: engine)
                }
            )
        )

        let arbiter = coordinator.arbiterForTesting
        #expect(arbiter.verticalPeriodSwipePolicyProvider?() == .standard)

        // 进入折线画线态并落两个草稿点
        engine.beginDrawingSession(tool: .polyline)
        coordinator.sync(
            panel: .upper,
            engine: engine,
            view: view,
            drawingCallbacks: ChartDrawingInteractionCallbacks(
                onRequestPeriodSwitch: { direction, swipe, velocityY in
                    interceptedTargets.append((direction, swipe, velocityY))
                    if !allowSwitch { return false }
                    return DrawingEditRouter.hasUnfinishedDraft(engine: engine)
                }
            )
        )
        #expect(arbiter.verticalPeriodSwipePolicyProvider?() == .guarded)

        let p = engine.upperPanel.period
        engine.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 100), panel: .upper)
        engine.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 110), panel: .upper)
        let periodBefore = engine.upperPanel.period
        let anchorsBefore = engine.drawingSession.pendingAnchors.count

        // 17pt 微滑在 .guarded 下被拦截：既不触发 onRequestPeriodSwitch，也不清草稿
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 150, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 150, y: 183), translation: CGPoint(x: 0, y: -17), velocityX: 0, velocityY: -450)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 150, y: 183), translation: CGPoint(x: 0, y: -17), velocityX: 0, velocityY: -450)
        #expect(interceptedTargets.isEmpty)
        #expect(engine.upperPanel.period == periodBefore)
        #expect(engine.drawingSession.pendingAnchors.count == anchorsBefore)

        // 85pt 大幅向下竖滑（.down → .toSmaller）进入 onRequestPeriodSwitch 并被草稿拦截：周期与草稿点原封不动
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 150, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 150, y: 285), translation: CGPoint(x: 0, y: 85), velocityX: 0, velocityY: 300)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 150, y: 285), translation: CGPoint(x: 0, y: 85), velocityX: 0, velocityY: 300)
        #expect(interceptedTargets.count == 1)
        #expect(interceptedTargets.first?.0 == .toSmaller)
        #expect(interceptedTargets.first?.1 == .down)
        #expect(engine.upperPanel.period == periodBefore)
        #expect(engine.drawingSession.pendingAnchors.count == anchorsBefore)

        // 放行重放（如用户确认「放弃并切换」或「完成并切换」）后，周期正常切换
        allowSwitch = false
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 150, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 150, y: 285), translation: CGPoint(x: 0, y: 85), velocityX: 0, velocityY: 300)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 150, y: 285), translation: CGPoint(x: 0, y: 85), velocityX: 0, velocityY: 300)
        #expect(engine.upperPanel.period != periodBefore)

        // 退出画线模式恢复 .standard
        engine.endDrawingSessionIfActive()
        #expect(arbiter.verticalPeriodSwipePolicyProvider?() == .standard)
    }
}
#endif
