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

    @Test("对面板位置计算：上拖下置（bottom=3）、下拖上置（top=16）、全宽内缩 6pt、半高与 fail-closed")
    func crossPanelLoupeFrame() {
        let upper = CGRect(x: 0, y: 0, width: 390, height: 300)
        let lower = CGRect(x: 0, y: 301, width: 390, height: 280)

        let whenDraggingUpper = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper, upperFrame: upper, lowerFrame: lower
        )
        #expect(whenDraggingUpper.minX == 6)
        #expect(whenDraggingUpper.width == 378)
        #expect(whenDraggingUpper.height == 137) // floor(280 * 0.5) - 3
        #expect(whenDraggingUpper.maxY == lower.maxY - 3)

        let whenDraggingLower = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .lower, upperFrame: upper, lowerFrame: lower
        )
        #expect(whenDraggingLower.minX == 6)
        #expect(whenDraggingLower.width == 378)
        #expect(whenDraggingLower.minY == upper.minY + 16)
        #expect(whenDraggingLower.height == 134) // floor(300 * 0.5) - 16

        #expect(DrawingLoupeLayout.loupeFrame(sourcePanel: .upper, upperFrame: upper, lowerFrame: .zero) == .zero)
        #expect(DrawingLoupeLayout.loupeFrame(sourcePanel: .lower, upperFrame: CGRect(x: 0, y: 0, width: 12, height: 100), lowerFrame: lower) == .zero)
        #expect(DrawingLoupeLayout.loupeFrame(sourcePanel: .upper, upperFrame: upper, lowerFrame: CGRect(x: 0, y: 0, width: 200, height: 4)) == .zero)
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
            #expect(abs(span - (32.0 - 10.0) / 2.2) < 1e-9)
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
    }

    // MARK: - DrawingSession Snap Hook & Cleanup Lifecycle

    @Test("DrawingSession 吸附默认开启、P6 init 注入、observer token 隔离与退场清理无残留")
    func sessionSnapInitObserverAndCleanup() {
        let defaultSession = DrawingSession()
        #expect(defaultSession.snapEnabled == true)

        let disabledDefault = DrawingSession(snapEnabled: false)
        #expect(disabledDefault.snapEnabled == false)

        let engine = makeEngine()
        let session = engine.drawingSession
        session.activate(tool: .trend)
        let vp = makeViewport()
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
        session.setActiveLoupeState(dummyState)
        #expect(session.activeLoupeState == dummyState)
        #expect(observedByNew.last == dummyState)

        // endNodeDrag clears activeLoupeState and quantized delta
        session.endNodeDrag()
        #expect(session.activeLoupeState == nil)
        #expect(session.nodeDragQuantizedCandleDelta == nil)

        // deactivate clears loupe state
        session.setActiveLoupeState(dummyState)
        session.deactivate()
        #expect(session.activeLoupeState == nil)

        // discardPendingAnchors clears loupe state
        session.activate(tool: .trend)
        session.setActiveLoupeState(dummyState)
        session.discardPendingAnchors()
        #expect(session.activeLoupeState == nil)

        // Period switch restores session and keeps loupe nil
        session.beginNodeDrag(owner, payload: payload)
        session.setActiveLoupeState(dummyState)
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(session.activeLoupeState == nil)
        #expect(session.nodeDragOwner == nil)
    }

    @Test("DrawingEditRouter 吸附开关门控：未选中线可用，非画线或拖动中禁用")
    func routerSnapToggleGate() {
        let engine = makeEngine()
        // Inactive drawing mode -> disabled
        #expect(DrawingEditRouter.snapToggleEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.setSnapEnabled(false, engine: engine) == false)

        // Active drawing mode with NO selection (lockButtonEnabled == false) -> snap toggle STILL enabled
        engine.drawingSession.activate(tool: .trend)
        #expect(DrawingEditRouter.lockButtonEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.snapToggleEnabled(engine: engine) == true)
        #expect(DrawingEditRouter.setSnapEnabled(false, engine: engine) == true)
        #expect(engine.drawingSession.snapEnabled == false)

        // In-flight node drag -> blocks snap toggle (D135d)
        let owner = DrawingSession.NodeDragOwner(panel: .upper, drawingID: "d1", anchorIndex: 0, grabPoint: .zero)
        let payload = DrawingSession.NodeDragPayload.single(DrawingAnchor(period: .m3, candleIndex: 15, price: 16.0))
        engine.drawingSession.beginNodeDrag(owner, payload: payload)
        #expect(DrawingEditRouter.snapToggleEnabled(engine: engine) == false)
        #expect(DrawingEditRouter.setSnapEnabled(true, engine: engine) == false)
        #expect(engine.drawingSession.snapEnabled == false)
        engine.drawingSession.endNodeDrag()
    }
}
