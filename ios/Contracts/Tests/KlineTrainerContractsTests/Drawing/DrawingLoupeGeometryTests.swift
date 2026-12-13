// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md (D193, D194)
import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P4 放大镜几何映射、会话状态与吸附门控（D193/D194）")
struct DrawingLoupeGeometryTests {

    private func makeCandle(period: Period, index: Int) -> KLineCandle {
        KLineCandle(
            period: period,
            datetime: Int64(20260101 + index),
            open: 14.0, high: 18.0, low: 11.0, close: 15.0,
            volume: 100, amount: nil, ma66: nil,
            bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil,
            globalIndex: index, endGlobalIndex: index
        )
    }

    private func makeEngine() -> TrainingEngine {
        let m3 = (0..<30).map { makeCandle(period: .m3, index: $0) }
        let m15 = (0..<10).map { makeCandle(period: .m15, index: $0) }
        let m60 = (0..<10).map { makeCandle(period: .m60, index: $0) }
        return TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 29),
            allCandles: [.m3: m3, .m15: m15, .m60: m60],
            maxTick: 29,
            initialTick: 20,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m15
        )
    }

    private func makeViewport() -> ChartViewport {
        let geo = ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3)
        return ChartViewport(
            startIndex: 10,
            visibleCount: 30,
            pixelShift: 5,
            geometry: geo,
            priceRange: PriceRange(min: 10.0, max: 32.0),
            mainChartFrame: CGRect(x: 0, y: 0, width: 320, height: 240)
        )
    }

    // MARK: - Loupe Frame Cross-Panel Placement

    @Test("竖屏双周期对面板位置计算：iPhone 上拖占满下面板、下拖占满上面板（四周 6pt 留白）与边界退化 fail-closed")
    func crossPanelLoupeFrame() {
        let upper = CGRect(x: 0, y: 0, width: 390, height: 300)
        let lower = CGRect(x: 0, y: 301, width: 390, height: 280)

        let whenDraggingUpper = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper, upperFrame: upper, lowerFrame: lower
        )
        #expect(whenDraggingUpper == lower.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(whenDraggingUpper.minX == 6)
        #expect(whenDraggingUpper.minY == 307)
        #expect(whenDraggingUpper.width == 378)
        #expect(whenDraggingUpper.height == 268) // 280 - 6 * 2
        #expect(whenDraggingUpper.maxY == lower.maxY - 6)
        #expect(!whenDraggingUpper.intersects(upper))

        let whenDraggingLower = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower, upperFrame: upper, lowerFrame: lower
        )
        #expect(whenDraggingLower == upper.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(whenDraggingLower.minX == 6)
        #expect(whenDraggingLower.minY == 6)
        #expect(whenDraggingLower.width == 378)
        #expect(whenDraggingLower.height == 288) // 300 - 6 * 2
        #expect(whenDraggingLower.maxY == upper.maxY - 6)
        #expect(!whenDraggingLower.intersects(lower))

        let degenerateFrames: [CGRect] = [
            .zero,
            CGRect(x: 0, y: 0, width: 12, height: 100),
            CGRect(x: 0, y: 0, width: 100, height: 12),
            CGRect(x: 0, y: 0, width: 200, height: 4),
            CGRect(x: 0, y: 0, width: -100, height: 200),
            CGRect(x: CGFloat.nan, y: 0, width: 200, height: 200),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 200),
            .null
        ]
        for badFrame in degenerateFrames {
            #expect(DrawingLoupeLayout.loupeFrame(sourcePanel: .upper, upperFrame: upper, lowerFrame: badFrame) == .zero)
            #expect(DrawingLoupeLayout.loupeFrame(sourcePanel: .lower, upperFrame: badFrame, lowerFrame: lower) == .zero)
        }
    }

    @Test("横屏左右双周期位置计算：iPhone 左拖占满右面板、右拖占满左面板（四周 6pt 留白）且不相交、异常输入 fail-closed")
    func horizontalDualPaneCrossPanelLoupeFrame() {
        let leftFrame = CGRect(x: 0, y: 0, width: 366, height: 280)
        let rightFrame = CGRect(x: 367, y: 0, width: 367, height: 280)

        let whenDraggingLeft = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal
        )
        #expect(whenDraggingLeft == rightFrame.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(whenDraggingLeft.minX == 373)
        #expect(whenDraggingLeft.minY == 6)
        #expect(whenDraggingLeft.width == 355)
        #expect(whenDraggingLeft.height == 268)
        #expect(whenDraggingLeft.intersects(leftFrame) == false)
        #expect(rightFrame.contains(whenDraggingLeft))

        let whenDraggingRight = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal
        )
        #expect(whenDraggingRight == leftFrame.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(whenDraggingRight.minX == 6)
        #expect(whenDraggingRight.minY == 6)
        #expect(whenDraggingRight.width == 354)
        #expect(whenDraggingRight.height == 268)
        #expect(whenDraggingRight.intersects(rightFrame) == false)
        #expect(leftFrame.contains(whenDraggingRight))

        for badRect in [
            CGRect(x: 367, y: 0, width: 12, height: 280),
            CGRect(x: 367, y: 0, width: 367, height: 12),
            CGRect(x: 367, y: 0, width: 367, height: 10)
        ] {
            #expect(DrawingLoupeLayout.loupeFrame(
                sourcePanel: .upper,
                upperFrame: leftFrame,
                lowerFrame: badRect,
                dualAxis: .horizontal
            ) == .zero)
        }
        #expect(DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: CGRect(x: CGFloat.nan, y: 0, width: 366, height: 280),
            lowerFrame: rightFrame,
            dualAxis: .horizontal
        ) == .zero)
    }

    @Test("D2a 竖屏双屏全端（iPad 与 iPhone 一致）位置计算：上拖占满下面板、下拖占满上面板（四周 6pt 留白）")
    func padPortraitDualPaneFullOppositePanelLoupeFrame() {
        let upper = CGRect(x: 0, y: 0, width: 744, height: 480)
        let lower = CGRect(x: 0, y: 481, width: 744, height: 480)

        let whenDraggingUpper = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: upper,
            lowerFrame: lower,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        #expect(whenDraggingUpper == lower.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(!whenDraggingUpper.intersects(upper))

        let phoneDraggingUpper = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: upper,
            lowerFrame: lower,
            dualAxis: .vertical,
            deviceFamily: .phone
        )
        #expect(phoneDraggingUpper == whenDraggingUpper)

        let whenDraggingLower = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: upper,
            lowerFrame: lower,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        #expect(whenDraggingLower == upper.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(!whenDraggingLower.intersects(lower))

        let phoneDraggingLower = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: upper,
            lowerFrame: lower,
            dualAxis: .vertical,
            deviceFamily: .phone
        )
        #expect(phoneDraggingLower == whenDraggingLower)

        // Degenerate dimensions still fail-closed.
        #expect(DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: upper,
            lowerFrame: CGRect(x: 0, y: 481, width: 744, height: 8),
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        ) == .zero)
        #expect(DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: upper,
            lowerFrame: CGRect(x: 0, y: 481, width: 744, height: 8),
            dualAxis: .vertical,
            deviceFamily: .phone
        ) == .zero)
    }

    @Test("D2a 横屏左右双屏全端（iPad 与 iPhone 一致）位置计算：左拖占满右面板、右拖占满左面板（四周 6pt 留白）")
    func padHorizontalDualPaneFullOppositePanelLoupeFrame() {
        let leftFrame = CGRect(x: 0, y: 0, width: 511, height: 680)
        let rightFrame = CGRect(x: 512, y: 0, width: 512, height: 680)

        let whenDraggingLeft = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        )
        #expect(whenDraggingLeft == rightFrame.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(!whenDraggingLeft.intersects(leftFrame))

        let phoneDraggingLeft = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal,
            deviceFamily: .phone
        )
        #expect(phoneDraggingLeft == whenDraggingLeft)

        let whenDraggingRight = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        )
        #expect(whenDraggingRight == leftFrame.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(!whenDraggingRight.intersects(rightFrame))

        let phoneDraggingRight = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: leftFrame,
            lowerFrame: rightFrame,
            dualAxis: .horizontal,
            deviceFamily: .phone
        )
        #expect(phoneDraggingRight == whenDraggingRight)

        // Degenerate bounds still fail-closed.
        #expect(DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: leftFrame,
            lowerFrame: CGRect(x: 512, y: 0, width: 512, height: 10),
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        ) == .zero)

        // iPhone horizontal dual-pane matches iPad full opposite panel (6pt inset on all sides).
        let phoneLeft = CGRect(x: 0, y: 0, width: 366, height: 280)
        let phoneRight = CGRect(x: 367, y: 0, width: 367, height: 280)
        let phoneHorizontal = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: phoneLeft,
            lowerFrame: phoneRight,
            dualAxis: .horizontal,
            deviceFamily: .phone
        )
        #expect(phoneHorizontal == phoneRight.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
        #expect(phoneHorizontal == DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: phoneLeft,
            lowerFrame: phoneRight,
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        ))
    }

    // MARK: - 2.2x Zoomed Mapper Centering

    @Test("2.2x 放大视口映射：被拖焦点精确居中于 (midX, midY)，非有限或退化输入 fail-closed")
    func zoomedMapperCenteringAndBounds() {
        let srcVP = makeViewport()
        let bounds = CGRect(x: 0, y: 0, width: 378, height: 137)
        let zoomed = DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP,
            focalCandleIndex: 22.0,
            focalPrice: 19.5,
            loupeBounds: bounds,
            magnification: DrawingDragSnap.loupeMagnification,
            displayScale: 2.0
        )
        #expect(zoomed != nil)
        if let zoomed {
            #expect(abs(zoomed.viewport.geometry.candleStep - 22.0) < 1e-6)
            let span = zoomed.viewport.priceRange.max - zoomed.viewport.priceRange.min
            let expectedSpan = (32.0 - 10.0) * Double(bounds.height / srcVP.mainChartFrame.height) / 2.2
            #expect(abs(span - expectedSpan) < 1e-9)
            // Verify true 1:1 vertical pixel magnification matches horizontal 2.2x
            let mainPxPerPrice = Double(srcVP.mainChartFrame.height) / (32.0 - 10.0)
            let loupePxPerPrice = Double(bounds.height) / span
            #expect(abs((loupePxPerPrice / mainPxPerPrice) - 2.2) < 1e-9)
            #expect(abs(zoomed.indexToX(22) - bounds.midX) <= 1.0)
            #expect(abs(zoomed.priceToY(19.5) - bounds.midY) <= 1.0)
        }

        // Fail-closed guards
        #expect(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP, focalCandleIndex: .nan, focalPrice: 19.5,
            loupeBounds: bounds, magnification: 2.2, displayScale: 2.0
        ) == nil)
        #expect(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP, focalCandleIndex: 22.0, focalPrice: 19.5,
            loupeBounds: .zero, magnification: 2.2, displayScale: 2.0
        ) == nil)
        #expect(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP, focalCandleIndex: 22.0, focalPrice: 19.5,
            loupeBounds: bounds, magnification: 0, displayScale: 2.0
        ) == nil)
        let zeroHeightVP = ChartViewport(
            startIndex: srcVP.startIndex, visibleCount: srcVP.visibleCount, pixelShift: srcVP.pixelShift,
            geometry: srcVP.geometry, priceRange: srcVP.priceRange,
            mainChartFrame: CGRect(x: 0, y: 0, width: 320, height: 0)
        )
        #expect(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: zeroHeightVP, focalCandleIndex: 22.0, focalPrice: 19.5,
            loupeBounds: bounds, magnification: 2.2, displayScale: 2.0
        ) == nil)
        #expect(DrawingLoupeLayout.visualHorizontalGridStepPt == 24.0)

        // Dynamic magnification buildState & buildPreviewState
        let dummyResolved = ResolvedNodeDrag(
            payload: .single(DrawingAnchor(period: .m3, candleIndex: 20, price: 15.0)),
            snapMatch: nil,
            loupeFocus: DrawingLoupeFocus(focalCandleIndex: 20.0, focalPrice: 15.0, draggingNodeIndex: 0)
        )
        let dummyDrawing = DrawingObject(
            id: "d-mag",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 20, price: 15.0),
                DrawingAnchor(period: .m3, candleIndex: 25, price: 19.0)
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m3
        )
        let state = DrawingLoupeLayout.buildState(
            sourcePanel: .upper,
            scheme: .dark,
            sourceViewport: srcVP,
            visibleCandles: [],
            baseDrawings: [dummyDrawing],
            draggingDrawing: dummyDrawing,
            anchorIndex: 0,
            resolved: dummyResolved,
            magnification: 3.14,
            displayScale: 2.0
        )
        #expect(state?.magnification == 3.1)
        #expect(state?.headerTitle == nil)
        #expect(state?.trailingBadgeText == nil)

        if let s = state,
           let m31 = DrawingLoupeLayout.zoomedMapper(
               sourceViewport: s.sourceViewport,
               focalCandleIndex: s.focalCandleIndex,
               focalPrice: s.focalPrice,
               loupeBounds: bounds,
               magnification: s.magnification,
               displayScale: s.displayScale
           ) {
            #expect(abs(m31.viewport.geometry.candleStep - 31.0) < 1e-6)
        } else {
            Issue.record("Expected buildState and zoomedMapper with magnification 3.1")
        }

        // buildPreviewState: valid real candles vs fallback 16 candles
        let realCandles = (10..<20).map { makeCandle(period: .m3, index: $0) }[...]
        let livePreview = DrawingLoupeLayout.buildPreviewState(
            scheme: .light,
            magnification: 3.1,
            sourceViewport: srcVP,
            visibleCandles: realCandles,
            displayScale: 2.0
        )
        #expect(livePreview.headerTitle == nil)
        #expect(livePreview.trailingBadgeText == "3.1x")
        #expect(livePreview.draggingDrawingID == nil)
        #expect(livePreview.drawings.isEmpty)
        #expect(livePreview.snapMatch == nil)
        #expect(livePreview.focalCandleIndex == 17.0) // startIndex(10) + count(10) - 3

        let fallbackPreview = DrawingLoupeLayout.buildPreviewState(
            scheme: .dark,
            magnification: 9.0, // clamped & normalized to 3.5
            sourceViewport: nil,
            visibleCandles: nil,
            displayScale: 2.0
        )
        #expect(fallbackPreview.headerTitle == nil)
        #expect(fallbackPreview.trailingBadgeText == "3.5x")
        #expect(fallbackPreview.draggingDrawingID == nil)
        #expect(fallbackPreview.visibleCandles.count == 80)
        #expect(fallbackPreview.focalCandleIndex == 58.0)
        #expect(abs(fallbackPreview.sourceViewport.geometry.candleStep - (350.0 / 80.0)) < 1e-6)
    }

    // MARK: - DrawingSession Snap Hook & Cleanup Lifecycle

    @Test("DrawingSession 吸附/OHLC/倍率默认、P6 init 注入、observer token 隔离与退场/切周期清理无残留")
    func sessionSnapInitObserverAndCleanup() {
        let defaultSession = DrawingSession()
        #expect(defaultSession.snapEnabled == true)
        #expect(defaultSession.snapTargets == .all)
        #expect(defaultSession.loupeMagnification == 2.2)

        let customTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        let customSession = DrawingSession(snapEnabled: false, snapTargets: customTargets, loupeMagnification: 9.0)
        #expect(customSession.snapEnabled == false)
        #expect(customSession.snapTargets == customTargets)
        #expect(customSession.loupeMagnification == 3.5)

        let engine = makeEngine()
        let session = engine.drawingSession
        session.setLoupeMagnification(1.0)
        #expect(session.loupeMagnification == 1.5)
        session.activate(tool: .trend)
        let vp = makeViewport()
        let preview = DrawingSession.LoupePreviewSource(viewport: vp, visibleCandles: [], displayScale: 2.0)
        session.setPreviewSource(preview, panel: .lower)
        #expect(session.previewSource(for: .upper) == preview) // upper empty -> fallback to lower

        let dummyState = DrawingLoupeState(
            sourcePanel: .upper,
            scheme: .dark,
            magnification: 2.2,
            sourceViewport: vp,
            visibleCandles: [],
            drawings: [],
            draggingDrawingID: "d1",
            draggingNodeIndex: 0,
            focalCandleIndex: 15,
            focalPrice: 16.0,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: 2.0
        )

        var observedByNew: [DrawingLoupeState?] = []
        let token1 = UUID()
        let token2 = UUID()
        session.setLoupeObserver(token: token1) { _ in }
        session.setLoupeObserver(token: token2) { observedByNew.append($0) }
        // Stale dismantle with token1 must not unregister token2
        session.clearLoupeObserver(token: token1)

        let owner = DrawingSession.NodeDragOwner(panel: .upper, drawingID: "d1", anchorIndex: 0, grabPoint: .zero)
        let payload = DrawingSession.NodeDragPayload.single(DrawingAnchor(period: .m3, candleIndex: 15, price: 16.0))
        session.beginNodeDrag(owner, payload: payload)
        session.setNodeDragQuantizedCandleDelta(2)
        #expect(!session.isLoupeActive)
        session.setActiveLoupeState(dummyState)
        #expect(session.activeLoupeState == dummyState)
        #expect(session.isLoupeActive)
        #expect(observedByNew.last == dummyState)

        // endNodeDrag clears activeLoupeState and quantized delta
        session.endNodeDrag()
        #expect(session.activeLoupeState == nil)
        #expect(!session.isLoupeActive)
        #expect(session.nodeDragQuantizedCandleDelta == nil)

        // deactivate clears loupe state and previewSources
        session.setPreviewSource(preview, panel: .upper)
        session.setActiveLoupeState(dummyState)
        session.deactivate()
        #expect(session.activeLoupeState == nil)
        #expect(session.previewSource(for: .upper) == nil)

        // discardPendingAnchors clears loupe state
        session.activate(tool: .trend)
        session.setActiveLoupeState(dummyState)
        session.discardPendingAnchors()
        #expect(session.activeLoupeState == nil)

        // Period switch restores session and clears loupe + previewSources
        session.setPreviewSource(preview, panel: .upper)
        session.beginNodeDrag(owner, payload: payload)
        session.setActiveLoupeState(dummyState)
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(session.activeLoupeState == nil)
        #expect(session.nodeDragOwner == nil)
        #expect(session.previewSource(for: .upper) == nil)
    }

    @Test("DrawingEditRouter 画线设置门控：未选中线可用，非画线或拖动中禁用（含 targets 与倍率）")
    func routerSnapToggleGate() {
        let engine = makeEngine()
        // Inactive drawing mode -> disabled
        #expect(DrawingEditRouter.drawingSettingsEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.setSnapEnabled(false, engine: engine) == false)
        #expect(DrawingEditRouter.setSnapTargets(.none, engine: engine) == false)
        #expect(DrawingEditRouter.setLoupeMagnification(3.0, engine: engine) == false)

        // Active drawing mode with NO selection (lockButtonEnabled == false) -> settings STILL enabled
        engine.drawingSession.activate(tool: .trend)
        #expect(DrawingEditRouter.lockButtonEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.drawingSettingsEnabled(engine: engine) == true)
        #expect(DrawingEditRouter.setSnapEnabled(false, engine: engine) == true)
        #expect(engine.drawingSession.snapEnabled == false)
        let onlyOC = DrawingSnapTargets(high: false, low: false, open: true, close: true)
        #expect(DrawingEditRouter.setSnapTargets(onlyOC, engine: engine) == true)
        #expect(engine.drawingSession.snapTargets == onlyOC)
        #expect(DrawingEditRouter.setLoupeMagnification(2.94, engine: engine) == true)
        #expect(engine.drawingSession.loupeMagnification == 2.9)

        // In-flight node drag -> blocks all settings writes (D135d)
        let owner = DrawingSession.NodeDragOwner(panel: .upper, drawingID: "d1", anchorIndex: 0, grabPoint: .zero)
        let payload = DrawingSession.NodeDragPayload.single(DrawingAnchor(period: .m3, candleIndex: 15, price: 16.0))
        engine.drawingSession.beginNodeDrag(owner, payload: payload)
        #expect(DrawingEditRouter.drawingSettingsEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.setSnapEnabled(true, engine: engine) == false)
        #expect(DrawingEditRouter.setSnapTargets(.all, engine: engine) == false)
        #expect(DrawingEditRouter.setLoupeMagnification(1.6, engine: engine) == false)
        #expect(engine.drawingSession.snapEnabled == false)
        #expect(engine.drawingSession.snapTargets == onlyOC)
        #expect(engine.drawingSession.loupeMagnification == 2.9)
        engine.drawingSession.endNodeDrag()
    }

    @Test("DrawingLoupeLayout.reticleCenter：拖动态锁到被拖 .real 节点中心，预览/无匹配回落视口中心")
    func reticleCenterFollowsDraggedRealNodeOrFallsBackToBoundsMid() {
        let loupeBounds = CGRect(x: 0, y: 0, width: 378, height: 137)
        let marks: [DrawingNodeGeometry.NodeMark] = [
            .real(index: 0, at: CGPoint(x: 120, y: 40)),
            .proxy(index: 1, at: CGPoint(x: 0, y: 50), pointingLeft: true),
            .real(index: 1, at: CGPoint(x: 215.5, y: 48.5))
        ]
        let matched = DrawingLoupeLayout.reticleCenter(
            marks: marks,
            draggingNodeIndex: 1,
            loupeBounds: loupeBounds
        )
        #expect(matched == CGPoint(x: 215.5, y: 48.5))

        let previewFallback = DrawingLoupeLayout.reticleCenter(
            marks: marks,
            draggingNodeIndex: nil,
            loupeBounds: loupeBounds
        )
        #expect(previewFallback == CGPoint(x: loupeBounds.midX, y: loupeBounds.midY))

        let proxyOnlyFallback = DrawingLoupeLayout.reticleCenter(
            marks: [.proxy(index: 0, at: CGPoint(x: 0, y: 50), pointingLeft: true)],
            draggingNodeIndex: 0,
            loupeBounds: loupeBounds
        )
        #expect(proxyOnlyFallback == CGPoint(x: loupeBounds.midX, y: loupeBounds.midY))

        let nonFiniteFallback = DrawingLoupeLayout.reticleCenter(
            marks: [.real(index: 0, at: CGPoint(x: CGFloat.nan, y: 50))],
            draggingNodeIndex: 0,
            loupeBounds: loupeBounds
        )
        #expect(nonFiniteFallback == CGPoint(x: loupeBounds.midX, y: loupeBounds.midY))
    }

    @Test("DrawingLoupeView 源码守卫：无多余绿圈 strokeEllipse，渲染贯穿边界的全幅十字准星")
    func loupeViewCrosshairAndNoExtraRingGuard() throws {
        let loupeURL = contractsDirForGuards.appendingPathComponent("Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift")
        let raw = try String(contentsOfFile: loupeURL.path, encoding: .utf8)
        #expect(!raw.contains("strokeEllipse"))
        #expect(!raw.contains("let arm:"))
        #expect(raw.contains("DrawingLoupeLayout.reticleCenter("))
        #expect(raw.contains("CGPoint(x: bounds.minX, y: reticleCenter.y)"))
        #expect(raw.contains("CGPoint(x: bounds.maxX, y: reticleCenter.y)"))
        #expect(raw.contains("CGPoint(x: reticleCenter.x, y: bounds.minY)"))
        #expect(raw.contains("CGPoint(x: reticleCenter.x, y: bounds.maxY)"))
    }

    @Test("A1 Task 5：buildPendingPolylineState 对单锚与多锚草稿生成放大镜快照并锁定准星")
    func buildPendingPolylineStateSingleAndMultiAnchor() throws {
        let vp = makeViewport()
        let candles = (10..<40).map { makeCandle(period: .m3, index: $0) }
        let a0 = DrawingAnchor(period: .m3, candleIndex: 15, price: 15.0)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 20, price: 17.0)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 25, price: 14.0)
        let movedA1 = DrawingAnchor(period: .m3, candleIndex: 21, price: 18.0)

        let resolvedSingle = ResolvedNodeDrag(
            payload: .polylineDraft(original: a0, current: DrawingAnchor(period: .m3, candleIndex: 16, price: 16.0)),
            snapMatch: nil,
            loupeFocus: DrawingLoupeFocus(focalCandleIndex: 16.2, focalPrice: 16.0, draggingNodeIndex: 0)
        )
        let singleState = try #require(
            DrawingLoupeLayout.buildPendingPolylineState(
                sourcePanel: .upper,
                scheme: .dark,
                sourceViewport: vp,
                visibleCandles: candles[...],
                baseDrawings: [],
                basePendingAnchors: [a0],
                pendingStyle: DrawingDefaultStyle(),
                anchorIndex: 0,
                resolved: resolvedSingle,
                displayScale: 2.0
            )
        )
        #expect(singleState.draggingDrawingID == DrawingSession.polylineDraftPreviewID)
        #expect(singleState.draggingNodeIndex == 0)
        #expect(singleState.pendingAnchors == [DrawingAnchor(period: .m3, candleIndex: 16, price: 16.0)])
        #expect(singleState.focalCandleIndex == 16.2)

        let resolvedMid = ResolvedNodeDrag(
            payload: .polylineDraft(original: a1, current: movedA1),
            snapMatch: DrawingSnapMatch(candleIndex: 21, kind: .high, price: 18.0),
            loupeFocus: DrawingLoupeFocus(focalCandleIndex: 20.4, focalPrice: 16.8, draggingNodeIndex: 1)
        )
        let multiState = try #require(
            DrawingLoupeLayout.buildPendingPolylineState(
                sourcePanel: .upper,
                scheme: .light,
                sourceViewport: vp,
                visibleCandles: candles[...],
                baseDrawings: [],
                basePendingAnchors: [a0, a1, a2],
                pendingStyle: DrawingDefaultStyle(),
                anchorIndex: 1,
                resolved: resolvedMid,
                displayScale: 2.0
            )
        )
        #expect(multiState.pendingAnchors == [a0, movedA1, a2])
        #expect(multiState.draggingNodeIndex == 1)
        #expect(multiState.snapMatch == DrawingSnapMatch(candleIndex: 21, kind: .high, price: 18.0))

        let loupeBounds = CGRect(x: 0, y: 0, width: 378, height: 137)
        let zoomed = try #require(
            DrawingLoupeLayout.zoomedMapper(
                sourceViewport: vp,
                focalCandleIndex: multiState.focalCandleIndex,
                focalPrice: multiState.focalPrice,
                loupeBounds: loupeBounds,
                magnification: multiState.magnification,
                displayScale: 2.0
            )
        )
        let marks = DrawingPendingGeometry.elements(anchors: multiState.pendingAnchors ?? [], mapper: zoomed).marks
        let reticle = DrawingLoupeLayout.reticleCenter(marks: marks, draggingNodeIndex: 1, loupeBounds: loupeBounds)
        #expect(reticle == CGPoint(x: zoomed.indexToX(21), y: zoomed.priceToY(18.0)))
    }

    @Test("B2：0/1/2 副图高度变化驱动放大镜 zoomedMapper 且传播 mainOverlayData")
    func dynamicHeightAndMainOverlayPropagation() throws {
        let candles = (0..<30).map { i in
            KLineCandle(
                period: .m3, datetime: Int64(i) * 180,
                open: 10, high: 12, low: 8, close: 10 + Double(i) * 0.2,
                volume: 100, amount: nil, ma66: 999,
                bollUpper: 999, bollMid: 500, bollLower: 1,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i, endGlobalIndex: i
            )
        }
        let container = CGRect(x: 0, y: 0, width: 400, height: 600)
        let frames0 = ChartPanelFrames.split(in: container, subChartCount: 0)
        let frames2 = ChartPanelFrames.split(in: container, subChartCount: 2)
        let geom = ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3)
        let range = PriceRange.calculate(from: candles[...], overlayValues: [])

        let vp0 = ChartViewport(startIndex: 0, visibleCount: 30, pixelShift: 0, geometry: geom, priceRange: range, mainChartFrame: frames0.mainChart)
        let vp2 = ChartViewport(startIndex: 0, visibleCount: 30, pixelShift: 0, geometry: geom, priceRange: range, mainChartFrame: frames2.mainChart)
        let loupeBounds = CGRect(x: 0, y: 0, width: 200, height: 120)

        let zm0 = try #require(DrawingLoupeLayout.zoomedMapper(sourceViewport: vp0, focalCandleIndex: 15, focalPrice: 11, loupeBounds: loupeBounds, magnification: 2.0, displayScale: 2.0))
        let zm2 = try #require(DrawingLoupeLayout.zoomedMapper(sourceViewport: vp2, focalCandleIndex: 15, focalPrice: 11, loupeBounds: loupeBounds, magnification: 2.0, displayScale: 2.0))
        // 0 副图 mainH=600 比 2 副图 mainH=360 拥有更大 px/price，相同 2.0 价差在放大镜下占更多像素
        #expect(abs(zm0.priceToY(12) - zm0.priceToY(10)) > abs(zm2.priceToY(12) - zm2.priceToY(10)))

        let overlay = MainChartOverlayData(
            maPolylines: [MainOverlayPolyline(label: "MA5", colorRole: .slot(0), segments: [[CGPoint(x: 100, y: 200), CGPoint(x: 110, y: 190)]])],
            emaPolylines: [],
            bollPolylines: [],
            allOverlayFiniteValues: []
        )
        let nakedState = DrawingLoupeLayout.buildPreviewState(
            scheme: .dark, magnification: 2.0, sourceViewport: vp0,
            visibleCandles: candles[...], displayScale: 2.0, mainOverlayData: .empty
        )
        #expect(nakedState.mainOverlayData == .empty)

        let overlayState = DrawingLoupeLayout.buildPreviewState(
            scheme: .dark, magnification: 2.0, sourceViewport: vp0,
            visibleCandles: candles[...], displayScale: 2.0, mainOverlayData: overlay
        )
        #expect(overlayState.mainOverlayData?.maPolylines.count == 1)
    }

    @Test("reprojectMainOverlay 重投影 extraPolylines（保留 lineWidthPt 与 dashPattern）及 SAR 散点（保留 radiusPt）")
    func reprojectMainOverlayPreservesExtrasAndScatterGroups() throws {
        let vp = makeViewport()
        let srcMapper = CoordinateMapper(viewport: vp, displayScale: 2.0)
        let loupeBounds = CGRect(x: 0, y: 0, width: 378, height: 137)
        let zoomed = try #require(
            DrawingLoupeLayout.zoomedMapper(
                sourceViewport: vp,
                focalCandleIndex: 20,
                focalPrice: 18,
                loupeBounds: loupeBounds,
                magnification: 2.5,
                displayScale: 2.0
            )
        )
        let p0 = CGPoint(x: srcMapper.indexToX(18), y: srcMapper.priceToY(16))
        let p1 = CGPoint(x: srcMapper.indexToX(22), y: srcMapper.priceToY(20))
        let sarPt = CGPoint(x: srcMapper.indexToX(20), y: srcMapper.priceToY(17))

        let overlay = MainChartOverlayData(
            maPolylines: [
                MainOverlayPolyline(
                    label: "MA5", colorRole: .slot(0), segments: [[p0, p1]], lineWidthPt: 2.0, dashPattern: [1.5, 3.0]
                )
            ],
            emaPolylines: [],
            bollPolylines: [],
            extraPolylines: [
                MainOverlayPolyline(
                    label: "SuperTrend+", colorRole: .slot(9), segments: [[p0, p1]], lineWidthPt: 2.5, dashPattern: [4.0, 4.0]
                )
            ],
            scatterGroups: [
                MainOverlayScatterGroup(
                    label: "SAR",
                    points: [MainOverlayScatterPoint(center: sarPt, colorRole: .slot(7))],
                    radiusPt: 3.0
                )
            ],
            allOverlayFiniteValues: [16, 17, 20]
        )

        let reprojected = DrawingLoupeLayout.reprojectMainOverlay(overlay, from: vp, to: zoomed)
        #expect(reprojected.maPolylines.count == 1)
        let mappedMA = try #require(reprojected.maPolylines.first)
        #expect(mappedMA.lineWidthPt == 2.0)
        #expect(reprojected.extraPolylines.count == 1)
        let extra = try #require(reprojected.extraPolylines.first)
        #expect(extra.lineWidthPt == 2.5)
        #expect(extra.dashPattern == [4.0, 4.0])
        #expect(abs(extra.segments[0][0].x - zoomed.indexToX(18)) <= 1.0)
        #expect(abs(extra.segments[0][0].y - zoomed.priceToY(16)) <= 1.0)
        #expect(abs(extra.segments[0][1].x - zoomed.indexToX(22)) <= 1.0)
        #expect(abs(extra.segments[0][1].y - zoomed.priceToY(20)) <= 1.0)

        #expect(reprojected.scatterGroups.count == 1)
        let group = try #require(reprojected.scatterGroups.first)
        #expect(group.radiusPt == 3.0)
        #expect(group.points.count == 1)
        #expect(group.points[0].colorRole == .slot(7))
        #expect(abs(group.points[0].center.x - zoomed.indexToX(20)) <= 1.0)
        #expect(abs(group.points[0].center.y - zoomed.priceToY(17)) <= 1.0)
    }

    // MARK: - Dual-Pane Frame Consistency & Rotation Fallback

    @Test("resolvedDualPanelFrames：跨轴旧半区矩形与 Split View 缩容回退、安全区与 fail-closed")
    func resolvedDualPanelFramesGuardsCrossAxisAndSplitView() throws {
        let portraitContainer = CGRect(x: 0, y: 0, width: 744, height: 960)
        let portraitUpper = CGRect(x: 0, y: 0, width: 744, height: 479.5)
        let portraitLower = CGRect(x: 0, y: 480.5, width: 744, height: 479.5)

        // 1. Valid vertical frames in portrait container -> kept verbatim.
        let validVertical = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: portraitUpper,
                lowerFrame: portraitLower,
                containerBounds: portraitContainer,
                dualAxis: .vertical
            )
        )
        #expect(validVertical.upper == portraitUpper)
        #expect(validVertical.lower == portraitLower)

        let landscapeContainer = CGRect(x: 0, y: 0, width: 1133, height: 600)
        let landscapeLeft = CGRect(x: 0, y: 0, width: 566, height: 600)
        let landscapeRight = CGRect(x: 567, y: 0, width: 566, height: 600)

        // 2. Valid horizontal frames in landscape container -> kept verbatim.
        let validHorizontal = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: landscapeLeft,
                lowerFrame: landscapeRight,
                containerBounds: landscapeContainer,
                dualAxis: .horizontal
            )
        )
        #expect(validHorizontal.upper == landscapeLeft)
        #expect(validHorizontal.lower == landscapeRight)

        // 3. Stale landscape (left/right) frames passed while dualAxis == .vertical -> rejected and synthesized top/bottom.
        let staleLeft = CGRect(x: 0, y: 0, width: 372, height: 960)
        let staleRight = CGRect(x: 373, y: 0, width: 371, height: 960)
        let recoveredPortrait = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: staleLeft,
                lowerFrame: staleRight,
                containerBounds: portraitContainer,
                dualAxis: .vertical
            )
        )
        #expect(recoveredPortrait.upper.midY < recoveredPortrait.lower.midY)
        #expect(recoveredPortrait.upper.width == portraitContainer.width)
        #expect(recoveredPortrait.lower.width == portraitContainer.width)
        let padUpperDragLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: recoveredPortrait.upper,
            lowerFrame: recoveredPortrait.lower,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        #expect(padUpperDragLoupe.minY >= recoveredPortrait.lower.minY)
        #expect(padUpperDragLoupe.width == portraitContainer.width - DrawingLoupeLayout.horizontalInset * 2)
        let padLowerDragLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: recoveredPortrait.upper,
            lowerFrame: recoveredPortrait.lower,
            dualAxis: .vertical,
            deviceFamily: .padOrDesktop
        )
        #expect(padLowerDragLoupe.maxY <= recoveredPortrait.upper.maxY)

        // 4. Stale portrait (top/bottom) frames passed while dualAxis == .horizontal -> rejected and synthesized left/right.
        let staleTop = CGRect(x: 0, y: 0, width: 1133, height: 299.5)
        let staleBottom = CGRect(x: 0, y: 300.5, width: 1133, height: 299.5)
        let recoveredLandscape = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: staleTop,
                lowerFrame: staleBottom,
                containerBounds: landscapeContainer,
                dualAxis: .horizontal
            )
        )
        #expect(recoveredLandscape.upper.midX < recoveredLandscape.lower.midX)
        #expect(recoveredLandscape.upper.height == landscapeContainer.height)
        #expect(recoveredLandscape.lower.height == landscapeContainer.height)
        let padLeftDragLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: recoveredLandscape.upper,
            lowerFrame: recoveredLandscape.lower,
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        )
        #expect(padLeftDragLoupe.minX >= recoveredLandscape.lower.minX)
        let padRightDragLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower,
            upperFrame: recoveredLandscape.upper,
            lowerFrame: recoveredLandscape.lower,
            dualAxis: .horizontal,
            deviceFamily: .padOrDesktop
        )
        #expect(padRightDragLoupe.maxX <= recoveredLandscape.upper.maxX)

        // 5. Same-axis oversized stale frames after Split View shrink -> falls back to current containerBounds.
        let splitBounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let splitRecovered = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: portraitUpper,
                lowerFrame: portraitLower,
                containerBounds: splitBounds,
                dualAxis: .vertical
            )
        )
        #expect(splitRecovered.upper.width == 420)
        #expect(splitRecovered.lower.maxY == 600)

        // 6. Horizontal safe insets + stale flipped inset guard + nil frames fallback + degenerate container fail-closed.
        let insetRecovered = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: nil,
                lowerFrame: nil,
                containerBounds: CGRect(x: 0, y: 0, width: 844, height: 320),
                dualAxis: .horizontal,
                horizontalLeadingInset: 50,
                horizontalTrailingInset: 34
            )
        )
        #expect(insetRecovered.upper.minX == 50)
        #expect(insetRecovered.lower.maxX == 810)

        let stalePreFlipLeft = CGRect(x: 59, y: 0, width: 392, height: 320)
        let stalePreFlipRight = CGRect(x: 452, y: 0, width: 392, height: 320)
        let flippedLandscape = try #require(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: stalePreFlipLeft,
                lowerFrame: stalePreFlipRight,
                containerBounds: CGRect(x: 0, y: 0, width: 844, height: 320),
                dualAxis: .horizontal,
                horizontalLeadingInset: 0,
                horizontalTrailingInset: 59
            )
        )
        #expect(flippedLandscape.upper.minX == 0)
        #expect(flippedLandscape.lower.maxX == 785)
        let flippedUpperDragLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: flippedLandscape.upper,
            lowerFrame: flippedLandscape.lower,
            dualAxis: .horizontal,
            deviceFamily: .phone
        )
        #expect(flippedUpperDragLoupe.minX >= 6)
        #expect(flippedUpperDragLoupe.maxX <= 844 - 59 - 6)
        #expect(
            flippedUpperDragLoupe == flippedLandscape.lower.insetBy(
                dx: DrawingLoupeLayout.horizontalInset,
                dy: DrawingLoupeLayout.horizontalInset
            )
        )

        #expect(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: nil,
                lowerFrame: nil,
                containerBounds: .zero,
                dualAxis: .vertical
            ) == nil
        )
        #expect(
            DrawingLoupeLayout.resolvedDualPanelFrames(
                upperFrame: staleLeft,
                lowerFrame: staleRight,
                containerBounds: .zero,
                dualAxis: .vertical
            ) == nil
        )
    }
}
