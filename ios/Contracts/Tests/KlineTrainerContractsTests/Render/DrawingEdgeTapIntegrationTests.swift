// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingEdgeTapIntegrationTests.swift
// UIKit/Catalyst 集成测试：验证主图顶边 12pt 容差桥接在真 Coordinator + KLineView + DrawingSession 链路下的行为与盾边界。

#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("DrawingEdgeTap × ChartContainerView 集成")
@MainActor
struct DrawingEdgeTapIntegrationTests {

    private let panelBounds = CGRect(x: 0, y: 0, width: 390, height: 280)

    private struct Rig {
        let engine: TrainingEngine
        let bridge: ChartDrawingTapBridge
        let upperC: ChartContainerView.Coordinator
        let lowerC: ChartContainerView.Coordinator
        let upperV: KLineView
        let lowerV: KLineView
    }

    private func makeRig() -> Rig {
        let engine = TrainingEngine.preview()
        let bridge = ChartDrawingTapBridge()
        let upperC = ChartContainerView(panel: .upper, engine: engine, drawingTapBridge: bridge).makeCoordinator()
        let lowerC = ChartContainerView(panel: .lower, engine: engine, drawingTapBridge: bridge).makeCoordinator()
        let upperV = KLineView(frame: panelBounds)
        let lowerV = KLineView(frame: panelBounds)
        upperC.attach(to: upperV)
        lowerC.attach(to: lowerV)
        upperC.sync(panel: .upper, engine: engine, view: upperV, drawingTapBridge: bridge)
        lowerC.sync(panel: .lower, engine: engine, view: lowerV, drawingTapBridge: bridge)
        upperC.rebuildRenderState(bounds: panelBounds)
        lowerC.rebuildRenderState(bounds: panelBounds)
        return Rig(engine: engine, bridge: bridge, upperC: upperC, lowerC: lowerC, upperV: upperV, lowerV: lowerV)
    }

    private func candleCenterX(in view: KLineView) -> CGFloat {
        let vp = view.renderState.viewport
        return CoordinateMapper(viewport: vp, displayScale: view.traitCollection.displayScale)
            .indexToX(vp.startIndex)
    }

    private func mapper(for view: KLineView) -> CoordinateMapper {
        CoordinateMapper(viewport: view.renderState.viewport, displayScale: view.traitCollection.displayScale)
    }

    @Test("上图底部 12pt 容差区点击在 .draw(.polyline) 下落下图 y=0 首锚")
    func lowerPanelTopEdgeDrawPlacesAnchorAtYZero() {
        let rig = makeRig()
        rig.engine.toggleDrawingMode()
        DrawingEditRouter.selectOrToggleTool(.polyline, engine: rig.engine)
        rig.engine.drawingSession.clearAllShields()

        let x = candleCenterX(in: rig.lowerV)
        let lowerMapper = mapper(for: rig.lowerV)
        // 安全带下方的有效绘图区顶边（桥接点 y=0 在 Coordinator 内钳位至此，避免落入图例安全带）
        let expectedY = rig.lowerV.renderState.viewport.mainChartFrame.minY
        let expectedPrice = lowerMapper.yToPrice(expectedY)

        rig.upperC.handleDrawingTapForTesting(at: CGPoint(x: x, y: panelBounds.maxY - 4))

        #expect(rig.engine.drawingSession.pendingAnchorPanel == .lower)
        #expect(rig.engine.drawingSession.pendingAnchors.count == 1)
        let anchorPrice = rig.engine.drawingSession.pendingAnchors[0].price
        #expect(abs(anchorPrice - expectedPrice) < 1e-9)
    }

    @Test("上图底部 12pt 容差区点击在 .select 下选中下图顶边线")
    func lowerPanelTopEdgeSelectHitsTopDrawing() {
        let rig = makeRig()
        rig.engine.toggleDrawingMode()
        rig.engine.drawingSession.clearAllShields()

        let x = candleCenterX(in: rig.lowerV)
        let plotTopY = rig.lowerV.renderState.viewport.mainChartFrame.minY
        rig.lowerC.handleDrawingTapForTesting(at: CGPoint(x: x, y: plotTopY + 2))
        #expect(rig.engine.drawings.count == 1)
        let targetID = rig.engine.drawings[0].id

        rig.engine.drawingSession.setMode(.select)
        rig.engine.drawingSession.clearSelection()
        #expect(rig.engine.drawingSession.selectedDrawingID == nil)

        rig.upperC.handleDrawingTapForTesting(at: CGPoint(x: x, y: panelBounds.maxY - 4))

        #expect(rig.engine.drawingSession.selectedDrawingID == targetID)
        #expect(rig.engine.drawingSession.selectedPanel == .lower)
    }

    @Test("任一面板命中屏蔽生效时顶边容差转发 fail-closed 拦截")
    func shieldBlocksForwardedLowerPanelTap() {
        let rig = makeRig()
        rig.engine.toggleDrawingMode()
        DrawingEditRouter.selectOrToggleTool(.polyline, engine: rig.engine)

        let x = candleCenterX(in: rig.lowerV)
        let tapPoint = CGPoint(x: x, y: panelBounds.maxY - 4)

        // (a) 上面板自身底带被遮挡
        rig.engine.drawingSession.setShield(.rect(CGRect(x: 0, y: 260, width: 390, height: 20)), panel: .upper)
        rig.engine.drawingSession.setShield(.unshielded, panel: .lower)
        rig.upperC.handleDrawingTapForTesting(at: tapPoint)
        #expect(rig.engine.drawingSession.pendingAnchors.isEmpty)
        #expect(rig.engine.drawingSession.pendingAnchorPanel == nil)

        // (b) 上面板无盾，但下面板顶带被遮挡
        rig.engine.drawingSession.setShield(.unshielded, panel: .upper)
        rig.engine.drawingSession.setShield(.rect(CGRect(x: 0, y: 0, width: 390, height: 20)), panel: .lower)
        rig.upperC.handleDrawingTapForTesting(at: tapPoint)
        #expect(rig.engine.drawingSession.pendingAnchors.isEmpty)
        #expect(rig.engine.drawingSession.pendingAnchorPanel == nil)
    }

    @Test("topBar 桥接转发到上图 y=0：受盾与 drawingModeActive 约束")
    func upperPanelTopBarBridgeHonorsModeAndShield() {
        let rig = makeRig()
        rig.engine.toggleDrawingMode()
        DrawingEditRouter.selectOrToggleTool(.polyline, engine: rig.engine)
        rig.engine.drawingSession.clearAllShields()

        let x = candleCenterX(in: rig.upperV)
        let expectedY = rig.upperV.renderState.viewport.mainChartFrame.minY
        let expectedPrice = mapper(for: rig.upperV).yToPrice(expectedY)

        // 1. 被上图顶带盾挡住
        rig.engine.drawingSession.setShield(.rect(CGRect(x: 0, y: 0, width: 390, height: 20)), panel: .upper)
        rig.bridge.forwardTap(to: .upper, point: CGPoint(x: x, y: 0))
        #expect(rig.engine.drawingSession.pendingAnchors.isEmpty)

        // 2. 清盾后正常落锚于上图 y=0
        rig.engine.drawingSession.clearAllShields()
        rig.bridge.forwardTap(to: .upper, point: CGPoint(x: x, y: 0))
        #expect(rig.engine.drawingSession.pendingAnchorPanel == .upper)
        #expect(rig.engine.drawingSession.pendingAnchors.count == 1)
        #expect(abs(rig.engine.drawingSession.pendingAnchors[0].price - expectedPrice) < 1e-9)

        // 3. 退出画线模式后桥接为 no-op
        rig.engine.toggleDrawingMode()
        #expect(rig.engine.drawingSession.drawingModeActive == false)
        rig.bridge.forwardTap(to: .upper, point: CGPoint(x: x, y: 0))
        #expect(rig.engine.drawingSession.pendingAnchors.isEmpty)
        #expect(rig.engine.drawings.isEmpty)
    }

    @Test("上图容差带以上的 MACD 区域点击不转发给下图")
    func nonSlopMacdTapDoesNotForwardToLowerPanel() {
        let rig = makeRig()
        rig.engine.toggleDrawingMode()
        DrawingEditRouter.selectOrToggleTool(.polyline, engine: rig.engine)
        rig.engine.drawingSession.clearAllShields()

        let x = candleCenterX(in: rig.upperV)
        let macdPoint = CGPoint(x: x, y: panelBounds.maxY - 30)
        #expect(!rig.upperV.renderState.viewport.mainChartFrame.contains(macdPoint))

        rig.upperC.handleDrawingTapForTesting(at: macdPoint)

        #expect(rig.engine.drawingSession.pendingAnchorPanel == nil)
        #expect(rig.engine.drawingSession.pendingAnchors.isEmpty)
        #expect(rig.engine.drawings.isEmpty)
    }
}
#endif
