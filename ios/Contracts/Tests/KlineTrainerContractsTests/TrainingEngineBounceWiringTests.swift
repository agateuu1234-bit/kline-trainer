// W3-11-R1b-wire — bounce 实时接线测试（机制 A 分派 + 三 clamp + interruptDeceleration）
// Spec: docs/superpowers/specs/2026-06-16-w3-11-r1b-wire-design.md
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TrainingEngine bounce 接线", .serialized)
struct TrainingEngineBounceWiringTests {
    static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    /// 真实 init + initialTick 线程：count=200/tick=150 → mainW=800/step=10/base=71/maxOffset=710/bounceEdges=[.min, .max]。
    static func makeEngine(count: Int, tick: Int) -> (TrainingEngine, () -> [FakeFrameDriver]) {
        final class Box { var fakes: [FakeFrameDriver] = [] }
        let box = Box()
        let maxTick = count - 1
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: maxTick),
            allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10, count: count)),
            maxTick: maxTick,
            initialTick: tick,                                       // 覆盖 flow.initialTick(0) → 制造有滚动空间几何
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { onTick in
                let f = FakeFrameDriver(onTick: onTick); box.fakes.append(f); return f })
        e.recordRenderBounds(Self.bounds, panel: .upper)
        e.recordRenderBounds(Self.bounds, panel: .lower)
        return (e, { box.fakes })
    }

    @Test("drag 过双边 → 均阻尼跟手（最老边 >maxOffset 且被压缩，最新边 <0 且被压缩）")
    func dragPastEdgeRubberBands() {
        let (e, _) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges == [.min, .max])
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 999, renderBounds: Self.bounds, panel: .upper)
        #expect(e.upperPanel.offset > ob.maxOffset)                  // 最老边阻尼过界
        #expect(e.upperPanel.offset < ob.maxOffset + 999)            // 最老边被压缩
        e.applyPanOffset(deltaPixels: -(ob.maxOffset + 999 + 500), renderBounds: Self.bounds, panel: .upper)
        #expect(e.upperPanel.offset < 0)                             // 最新边对称阻尼过界
        #expect(e.upperPanel.offset > -500)                          // 最新边被压缩
    }

    // §六.4 机制 A 分派 killer：v>0 → bounce（offset 朝 maxOffset 越界过冲，M5）
    @Test("dispatch v>0 有空间 → bounce overscroll（offset 朝 maxOffset 移动并越界）M5")
    func dispatchPositiveBounces() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)   // 起于最老边
        e.endPan(velocity: 4000, renderBounds: Self.bounds, panel: .upper)                       // 强甩朝最老边
        var maxSeen = e.upperPanel.offset
        for _ in 0..<240 { _ = fakes().last?.fire(1.0 / 60.0); maxSeen = max(maxSeen, e.upperPanel.offset) }
        #expect(maxSeen > ob.maxOffset)                              // 越界过冲（证 bounce 非 plain，方向朝 max）
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1.0)       // settle 落 maxOffset
    }

    @Test("dispatch v<0 有滚动空间 → 右侧过冲 bounce（minSeen < 0 后弹回 0，0 未来泄露）")
    func dispatchNegativeDecel() throws {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.min))
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.candleStep * 2, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: -4000, renderBounds: Self.bounds, panel: .upper)
        var minSeen = e.upperPanel.offset
        let cs = try #require(e.allCandles[.m3])
        for _ in 0..<240 {
            _ = fakes().last?.fire(1.0 / 60.0)
            minSeen = min(minSeen, e.upperPanel.offset)
            let vp = RenderStateBuilder.makeViewport(
                panelState: e.upperPanel, candles: cs, tick: e.tick.globalTickIndex, bounds: Self.bounds)
            #expect(vp.startIndex + vp.visibleCount - 1 <= 150)
        }
        #expect(minSeen < 0)
        #expect(abs(e.upperPanel.offset) < 1e-6)
    }

    @Test("v<0 无滚动空间（upperBound==0, bounceEdges==[.min,.max]）→ 负向弹跳后回弹归 0，0 未来泄露")
    func c1NoScrollSpaceNegativeNoOverscroll() throws {
        let (e, fakes) = Self.makeEngine(count: 40, tick: 39)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.minOffset == 0 && ob.maxOffset == 0)
        #expect(ob.bounceEdges == [.min, .max])
        e.beginPan(panel: .upper)
        e.endPan(velocity: -4000, renderBounds: Self.bounds, panel: .upper)
        var minSeen = e.upperPanel.offset
        let cs = try #require(e.allCandles[.m3])
        for _ in 0..<240 {
            _ = fakes().last?.fire(1.0 / 60.0)
            minSeen = min(minSeen, e.upperPanel.offset)
            let vp = RenderStateBuilder.makeViewport(
                panelState: e.upperPanel, candles: cs, tick: e.tick.globalTickIndex, bounds: Self.bounds)
            #expect(vp.startIndex + vp.visibleCount - 1 <= 39)
        }
        #expect(minSeen < 0)
        #expect(abs(e.upperPanel.offset) < 1e-6)
    }

    // 无滚动空间 v>0 → 正向过冲后弹簧回 0（不 strand 正 offset）
    @Test("C1：v>0 无滚动空间（upperBound==0, bounceEdges==[.min,.max]）→ 正向弹跳后回弹归 0，不 strand")
    func c1NoScrollSpacePositiveNoStrand() {
        let (e, fakes) = Self.makeEngine(count: 40, tick: 39)   // count<=visibleCount → base=0 → upperBound=0 → [0,0]
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.minOffset == 0 && ob.maxOffset == 0)
        #expect(ob.bounceEdges == [.min, .max])
        e.beginPan(panel: .upper)
        e.endPan(velocity: 4000, renderBounds: Self.bounds, panel: .upper)   // 正速
        var maxSeen = e.upperPanel.offset
        for _ in 0..<240 {
            _ = fakes().last?.fire(1.0 / 60.0)
            maxSeen = max(maxSeen, e.upperPanel.offset)
        }
        #expect(maxSeen > 0)
        #expect(abs(e.upperPanel.offset) < 1e-6)                            // 不 strand 成正值
    }

    // §六.5 onUpdate clamp 类型对比（H3）：bounce floor 放 overscroll vs decel full 钳两边
    @Test("§六.5 onUpdate clamp 类型：bounce floor 越界 vs decel full 两边夹")
    func onUpdateClampTypeContrast() {
        let (e1, f1) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e1, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        e1.beginPan(panel: .upper)
        e1.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)
        e1.endPan(velocity: 6000, renderBounds: Self.bounds, panel: .upper)
        var bounceMax = e1.upperPanel.offset
        for _ in 0..<60 { _ = f1().last?.fire(1.0 / 60.0); bounceMax = max(bounceMax, e1.upperPanel.offset) }
        #expect(bounceMax > ob.maxOffset + 10)                       // floor：明确越界（不钳上界）

        let (e2, f2) = Self.makeEngine(count: 200, tick: 150)
        e2.beginPan(panel: .upper)
        e2.applyPanOffset(deltaPixels: ob.maxOffset * 0.3, renderBounds: Self.bounds, panel: .upper)
        e2.endPan(velocity: -6000, renderBounds: Self.bounds, panel: .upper)
        var minSeen = e2.upperPanel.offset
        for _ in 0..<240 {
            _ = f2().last?.fire(1.0 / 60.0)
            minSeen = min(minSeen, e2.upperPanel.offset)
        }
        #expect(minSeen < -10)                                       // bounce：负向越过 minOffset==0
        #expect(abs(e2.upperPanel.offset) < 1e-6)                    // 弹回最新边 0

        let (e3, f3) = Self.makeEngine(count: 40, tick: 39)          // 退化零宽 → bounceEdges==[] plain decel full clamp
        e3.beginPan(panel: .upper)
        e3.endPan(velocity: -6000, renderBounds: .zero, panel: .upper)
        for _ in 0..<120 { _ = f3().last?.fire(1.0 / 60.0) }
        #expect(e3.upperPanel.offset == 0)
    }

    @Test("右侧负 overscroll 中途 beginPan / cancelPan / autoTracking → 均平滑归 0")
    func rightOverscrollSettlementPathsNormalizeToZero() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        e.beginPan(panel: .upper)
        e.endPan(velocity: -5000, renderBounds: Self.bounds, panel: .upper)
        var sawNegative = false
        for _ in 0..<30 {
            _ = fakes().last?.fire(1.0 / 60.0)
            if e.upperPanel.offset < -5 { sawNegative = true; break }
        }
        #expect(sawNegative)
        e.beginPan(panel: .upper)
        #expect(abs(e.upperPanel.offset) < 1e-6)

        e.applyPanOffset(deltaPixels: -300, renderBounds: Self.bounds, panel: .upper)
        #expect(e.upperPanel.offset < 0)
        e.cancelPan(panel: .upper)
        #expect(abs(e.upperPanel.offset) < 1e-6)

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: -300, renderBounds: Self.bounds, panel: .upper)
        e.holdOrObserve(panel: .upper)
        #expect(abs(e.upperPanel.offset) < 1e-6)
        #expect(e.upperPanel.interactionMode == .autoTracking)
    }

    // §六.8 H3：re-grab 中途 overscroll → beginPan 归 maxOffset
    @Test("H3：bounce overscroll 中途 beginPan → offset 归 maxOffset（不 strand）")
    func interruptBeginPanNormalizes() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: 4000, renderBounds: Self.bounds, panel: .upper)
        var sawOverscroll = false
        for _ in 0..<30 { _ = fakes().last?.fire(1.0 / 60.0); if e.upperPanel.offset > ob.maxOffset { sawOverscroll = true; break } }
        #expect(sawOverscroll)                              // 确处于 overscroll 中
        e.beginPan(panel: .upper)                           // re-grab 打断
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1e-6)   // 归 maxOffset，不 strand
    }

    // §六.8 M2-new：bounce overscroll 中途 activateDrawingTool → snapshot offset 归 maxOffset（顺序不变量 killer）
    @Test("M2-new：overscroll 中途 activateDrawingTool → snap.frozen.offset==maxOffset（归一在算 range 前）")
    func activateDrawingDuringOverscrollNormalizes() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: 6000, renderBounds: Self.bounds, panel: .upper)
        var overscrolled = false
        for _ in 0..<30 { _ = fakes().last?.fire(1.0 / 60.0); if e.upperPanel.offset > ob.maxOffset + 5 { overscrolled = true; break } }
        #expect(overscrolled)                               // 确处于 overscroll（offset>maxOffset）
        e.armPanelForDrawing(.trend, panel: .upper)         // 中断 + 归一须在算 range（捕获 baseRev）前
        guard case .drawing(let snap) = e.upperPanel.interactionMode else { Issue.record("应进入 drawing"); return }
        #expect(abs(snap.frozen.offset - ob.maxOffset) < 1e-6)   // 归一后 offset（无归一则 frozen.offset>maxOffset）
        #expect(snap.frozen.offset <= ob.maxOffset + 1e-6)       // 绝非 overscrolled
    }

    // §六.8 stale 自纠正：动画 settle 后再 beginPan（isDecelerating==false）→ 不误钳一个当前合法 offset
    @Test("stale 自纠正：settle 后 beginPan 不误钳一个当前合法 offset")
    func interruptStaleSelfCorrect() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset * 0.5, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: -4000, renderBounds: Self.bounds, panel: .upper)   // decel 到 0、settle
        for _ in 0..<600 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(abs(e.upperPanel.offset) < 1e-6)
        e.beginPan(panel: .upper)                                     // 拖到合法中段
        e.applyPanOffset(deltaPixels: ob.maxOffset * 0.5, renderBounds: Self.bounds, panel: .upper)
        let mid = e.upperPanel.offset
        e.beginPan(panel: .upper)                                     // 无活跃动画 → 不应 clamp 改 mid
        #expect(abs(e.upperPanel.offset - mid) < 1e-6)
    }

    // codex branch-diff M1：resize 中途 bounce → recordRenderBounds stop+归一新几何（不 strand 持久 overscroll 间隙）
    @Test("resize 中途 bounce：bounds 变 → stop + 按新几何归一（offset 不 strand 过新 maxOffset）")
    func resizeMidBounceNormalizes() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: 6000, renderBounds: Self.bounds, panel: .upper)
        var overscrolled = false
        for _ in 0..<30 { _ = fakes().last?.fire(1.0 / 60.0); if e.upperPanel.offset > ob.maxOffset { overscrolled = true; break } }
        #expect(overscrolled)                               // 确处于 overscroll（offset>旧 maxOffset 710）
        // resize 到更小 bounds（新 maxOffset 更小）→ recordRenderBounds 触发 stop+归一
        let smaller = CGRect(x: 0, y: 0, width: 400, height: 600)
        let freshOb = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: smaller)
        #expect(freshOb.maxOffset < ob.maxOffset)           // 前提：新 max 更小（旧 settled offset 会 strand）
        e.recordRenderBounds(smaller, panel: .upper)
        #expect(e.upperPanel.offset >= freshOb.minOffset - 1e-6)
        #expect(e.upperPanel.offset <= freshOb.maxOffset + 1e-6)   // 不 strand 过新 maxOffset（归一新几何）
    }

    // codex R2-M1：drag 结束于旧最老边后（**无 animator**）resize → recordRenderBounds 仍归一（不 gate on isDecelerating）
    @Test("R2-M1：drag 停旧最老边（无 animator）后 resize → 归一新几何，不 strand")
    func resizeAfterSettleNormalizes() {
        let (e, _) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)   // drag 到旧最老边 710
        e.cancelPan(panel: .upper)                                                      // 结束 drag，**不启动惯性**（无 animator）
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1e-6)                         // offset 停在 710
        let smaller = CGRect(x: 0, y: 0, width: 400, height: 600)
        let freshOb = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: smaller)
        #expect(freshOb.maxOffset < ob.maxOffset)
        e.recordRenderBounds(smaller, panel: .upper)                                    // 无 animator 也须归一
        #expect(e.upperPanel.offset <= freshOb.maxOffset + 1e-6)                        // 归一新 max 355，不 strand
    }

    @Test("无滚动空间双边回弹中断：re-grab / cancelPan 均归一 0，且双面板联动无漂移")
    func zeroScrollRoomInterruptAndLinkageNormalizeToZero() {
        let (e, fakes) = Self.makeEngine(count: 40, tick: 39)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 300, renderBounds: Self.bounds, panel: .upper)
        #expect(e.upperPanel.offset > 0)
        #expect(abs(e.lowerPanel.offset) < 1e-6)
        e.cancelPan(panel: .upper)
        #expect(abs(e.upperPanel.offset) < 1e-6)
        #expect(abs(e.lowerPanel.offset) < 1e-6)

        e.beginPan(panel: .upper)
        e.endPan(velocity: -5000, renderBounds: Self.bounds, panel: .upper)
        var sawNeg = false
        for _ in 0..<30 {
            _ = fakes().last?.fire(1.0 / 60.0)
            if e.upperPanel.offset < -5 { sawNeg = true; break }
        }
        #expect(sawNeg)
        e.beginPan(panel: .upper)
        #expect(abs(e.upperPanel.offset) < 1e-6)
        #expect(abs(e.lowerPanel.offset) < 1e-6)
    }

    @Test("D1.6.2 horizontalFrictionProvider 控制横滑惯性滑行距离且不影响默认 0.94")
    func horizontalFrictionProviderScalesInertiaCoastDistance() {
        func runCoast(friction: CGFloat?) -> CGFloat {
            let (engine, fakes) = Self.makeEngine(count: 600, tick: 550)
            if let friction {
                engine.horizontalFrictionProvider = { friction }
            }
            engine.beginPan(panel: .upper)
            engine.applyPanOffset(deltaPixels: 20, renderBounds: Self.bounds, panel: .upper)
            engine.endPan(velocity: 1800, renderBounds: Self.bounds, panel: .upper)
            for _ in 0..<360 { _ = fakes().last?.fire(1.0 / 60.0) }
            return engine.upperPanel.offset
        }

        let defaultDist = runCoast(friction: nil)
        let baseDist = runCoast(friction: HorizontalInertiaPreset.baseline.friction)
        let silkyDist = runCoast(friction: HorizontalInertiaPreset.wenhuaSilky.friction)
        let ultraDist = runCoast(friction: HorizontalInertiaPreset.ultraGlide.friction)

        #expect(abs(defaultDist - baseDist) < 1e-6)
        #expect(silkyDist > baseDist * 3.0)
        #expect(ultraDist > silkyDist * 1.4)
    }

    @Test("D1.6.2 onHorizontalBoundaryBounce：拖拽越界与惯性触边各触发一次，深拖不连震且松手不重发")
    func horizontalBoundaryBounceFiresOncePerEdgeHit() {
        let (e, fakes) = Self.makeEngine(count: 200, tick: 150)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        var events: [(PanelId, TrainingEngine.HorizontalBoundaryEdge)] = []
        e.onHorizontalBoundaryBounce = { panel, edge in events.append((panel, edge)) }

        // 1. Drag across minOffset -> fires once; deeper drag stays silent; releasing overscroll does not double-fire.
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: -10, renderBounds: Self.bounds, panel: .upper)
        e.applyPanOffset(deltaPixels: -30, renderBounds: Self.bounds, panel: .upper)
        e.applyPanOffset(deltaPixels: -40, renderBounds: Self.bounds, panel: .upper)
        #expect(events.count == 1)
        #expect(events[0].0 == .upper && events[0].1 == .min)

        e.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)
        for _ in 0..<120 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(events.count == 1) // Spring settles back without re-triggering

        // 2. Drag back in bounds, then flick toward maxOffset -> fires once on crossing max edge.
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset - 30, renderBounds: Self.bounds, panel: .upper)
        #expect(events.count == 1)
        e.endPan(velocity: 3000, renderBounds: Self.bounds, panel: .upper)
        for _ in 0..<180 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(events.count == 2)
        #expect(events[1].0 == .upper && events[1].1 == .max)
    }
}
