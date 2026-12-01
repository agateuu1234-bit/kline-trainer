import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-4：RenderStateBuilder pendingAnchors 与 pendingStyle 装配（D147）")
struct RenderStatePendingAnchorsTests {

    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    @Test("visiblePendingAnchors 在 .draw + 同面板 + 同周期返回 pending，其余状态均返空")
    func visiblePendingAnchorsFiltering() {
        let e = TrainingEngine.preview()
        e.beginDrawingSession(tool: .trend)
        let upperP = e.upperPanel.period
        let a0 = DrawingAnchor(period: upperP, candleIndex: 0, price: 10.5)
        e.drawingSession.addAnchor(a0, panel: .upper)

        #expect(RenderStateBuilder.visiblePendingAnchors(engine: e, panel: .upper) == [a0])
        #expect(RenderStateBuilder.visiblePendingAnchors(engine: e, panel: .lower).isEmpty)

        // .select 态返回空
        e.drawingSession.setMode(.select)
        #expect(RenderStateBuilder.visiblePendingAnchors(engine: e, panel: .upper).isEmpty)

        // 切回 .draw + 重新落异周期锚 → 异周期不渲染（D31 防护）
        e.drawingSession.setMode(.draw)
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 0, price: 10.2), panel: .upper)
        #expect(RenderStateBuilder.visiblePendingAnchors(engine: e, panel: .upper).isEmpty)

        // 会话关闭返回空
        e.toggleDrawingMode()
        #expect(RenderStateBuilder.visiblePendingAnchors(engine: e, panel: .upper).isEmpty)
    }

    @Test("RenderStateBuilder.make 在有 pending 时带入投影后的 pendingStyle，无 pending 时退回默认样式")
    func makePopulatesPendingAnchorsAndProjectedStyle() {
        let e = TrainingEngine.preview()
        e.beginDrawingSession(tool: .trend)
        var canonical = DrawingDefaultStyle()
        canonical.lineSubType = .segment
        canonical.labelMode = .right
        canonical.thickness = 4
        canonical.colorToken = .cyan
        e.drawingSession.setDefaultStyle(canonical)

        // 空 pending → .empty / 默认 DrawingDefaultStyle
        let beforeState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(beforeState.pendingAnchors.isEmpty)
        #expect(beforeState.pendingStyle == DrawingDefaultStyle())

        // 有 pending → 按 .trend 投影（.segment 保全，.labelMode 归 .hidden）
        let a0 = DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 10.5)
        e.drawingSession.addAnchor(a0, panel: .upper)
        let duringState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(duringState.pendingAnchors == [a0])
        #expect(duringState.pendingStyle == canonical.sanitized(for: .trend))
        #expect(duringState.pendingStyle.lineSubType == .segment)
        #expect(duringState.pendingStyle.labelMode == .hidden)
        #expect(duringState.pendingStyle.thickness == 4)
        #expect(duringState.pendingStyle.colorToken == .cyan)

        // 另一个面板无 pending
        let lowerState = RenderStateBuilder.make(engine: e, panel: .lower, bounds: bounds)
        #expect(lowerState.pendingAnchors.isEmpty)
        #expect(lowerState.pendingStyle == DrawingDefaultStyle())
    }
}
