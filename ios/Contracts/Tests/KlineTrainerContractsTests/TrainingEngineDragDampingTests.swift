// TrainingEngineDragDampingTests.swift（新文件头）
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TrainingEngine drag 跟手橡皮筋阻尼（R1b-drag）", .serialized)
struct TrainingEngineDragDampingTests {
    static let bounds = TrainingEngineBounceWiringTests.bounds
    static func makeEngine() -> (TrainingEngine, () -> [FakeFrameDriver]) {
        TrainingEngineBounceWiringTests.makeEngine(count: 200, tick: 150)
    }

    @Test("dragRaw 生命周期：beginPan seed=offset / endPan·cancelPan 清 / 两面板独立")
    func dragRawLifecycle() {
        let (e, _) = Self.makeEngine()
        #expect(e.debug_dragRawFor(.upper) == nil)
        e.beginPan(panel: .upper)
        #expect(e.debug_dragRawFor(.upper) == e.upperPanel.offset)   // seed=归一后 offset
        #expect(e.debug_dragRawFor(.lower) == nil)                   // 面板独立
        e.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)
        #expect(e.debug_dragRawFor(.upper) == nil)                   // endPan 清
        e.beginPan(panel: .lower)
        e.cancelPan(panel: .lower)
        #expect(e.debug_dragRawFor(.lower) == nil)                   // cancelPan 清
    }

    @Test("过最老边阻尼：offset=maxOffset+damp 且 maxOffset<offset<raw（D2 killer）")
    func dragPastEdgeDamps() {
        let (e, _) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(ob.bounceEdges.contains(.max))
        let raw = ob.maxOffset + 600
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: raw, renderBounds: Self.bounds, panel: .upper)   // 从 0 一帧推到 raw
        let mainW: CGFloat = 800
        let expected = ob.maxOffset + RubberBand.damp(over: 600, dimension: mainW)
        #expect(abs(e.upperPanel.offset - expected) < 1e-6)
        #expect(e.upperPanel.offset > ob.maxOffset)            // 确实过界
        #expect(e.upperPanel.offset < raw)                     // 确实被压缩（非 vacuous）
    }

    @Test("反拖解绕：过界后回拉 → 连续单调降回 maxOffset 再 1:1（raw 累加器正确）")
    func reverseDragUnwinds() {
        let (e, _) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        for _ in 0..<6 { e.applyPanOffset(deltaPixels: 100, renderBounds: Self.bounds, panel: .upper) }  // raw=600（<maxOffset 710，仍界内 1:1）
        #expect(abs(e.upperPanel.offset - 600) < 1e-6)         // 界内 1:1
        for _ in 0..<3 { e.applyPanOffset(deltaPixels: 100, renderBounds: Self.bounds, panel: .upper) }  // raw=900 > 710 → 阻尼
        let overOffset = e.upperPanel.offset
        #expect(overOffset > ob.maxOffset)
        var prev = overOffset
        for _ in 0..<3 { e.applyPanOffset(deltaPixels: -100, renderBounds: Self.bounds, panel: .upper); #expect(e.upperPanel.offset < prev); prev = e.upperPanel.offset }  // 单调降
        #expect(e.upperPanel.offset <= ob.maxOffset + 1e-6)    // 回到界内
    }

    @Test("界内 1:1 回归：[0,maxOffset] 内 drag 与硬钳逐字等价")
    func inBoundsLinear() {
        let (e, _) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset * 0.5, renderBounds: Self.bounds, panel: .upper)
        #expect(abs(e.upperPanel.offset - ob.maxOffset * 0.5) < 1e-6)   // 1:1
    }

    @Test("最新边对称阻尼：负向拖过 0 按 RubberBand 压缩，反拉可连续回到界内")
    func newestEdgeSymmetricRubberBandAndUnwind() {
        let (e, _) = Self.makeEngine()
        let mainW: CGFloat = 800
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: -500, renderBounds: Self.bounds, panel: .upper)
        let expected = -RubberBand.damp(over: 500, dimension: mainW)
        #expect(abs(e.upperPanel.offset - expected) < 1e-6)
        #expect(e.upperPanel.offset < 0 && e.upperPanel.offset > -500)
        e.applyPanOffset(deltaPixels: 700, renderBounds: Self.bounds, panel: .upper)
        #expect(abs(e.upperPanel.offset - 200) < 1e-6)
    }

    @Test("endPan 从右侧负 overscroll 松手(v=0) 与内向甩(v>0) → 均弹回 0 且不过冲进 2px")
    func endPanFromRightOverscrollSpringsBackToZero() {
        let (e1, f1) = Self.makeEngine()
        e1.beginPan(panel: .upper)
        e1.applyPanOffset(deltaPixels: -600, renderBounds: Self.bounds, panel: .upper)
        #expect(e1.upperPanel.offset < 0)
        e1.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)
        for _ in 0..<300 { _ = f1().last?.fire(1.0 / 60.0) }
        #expect(abs(e1.upperPanel.offset) < 1e-6)

        let (e2, f2) = Self.makeEngine()
        e2.beginPan(panel: .upper)
        e2.applyPanOffset(deltaPixels: -600, renderBounds: Self.bounds, panel: .upper)
        e2.endPan(velocity: 2000, renderBounds: Self.bounds, panel: .upper)
        var maxSeen = e2.upperPanel.offset
        for _ in 0..<300 {
            _ = f2().last?.fire(1.0 / 60.0)
            maxSeen = max(maxSeen, e2.upperPanel.offset)
        }
        #expect(abs(e2.upperPanel.offset) < 1e-6)
        #expect(maxSeen <= 2.0)
    }

    @Test("无滚动空间双边橡皮筋回弹：upperBound==0 时左右拖动按 RubberBand 阻尼并回弹归 0，退化零宽仍硬钳 0")
    func noScrollRoomHardClamp() {
        let (e, fakes) = TrainingEngineBounceWiringTests.makeEngine(count: 5, tick: 0)   // count≤visibleCount → upperBound==0
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        let mainW: CGFloat = 800
        #expect(ob.minOffset == 0 && ob.maxOffset == 0)
        #expect(ob.bounceEdges == [.min, .max])

        // 1) 正向（向右/历史方向）拖动 → RubberBand 正向阻尼（非僵死 0）
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 500, renderBounds: Self.bounds, panel: .upper)
        let expectedPos = RubberBand.damp(over: 500, dimension: mainW)
        #expect(abs(e.upperPanel.offset - expectedPos) < 1e-6)
        #expect(e.upperPanel.offset > 0 && e.upperPanel.offset < 500)

        // 2) 连续反拖越过 0 到负向（向左/最新方向）→ RubberBand 负向对称阻尼，无死区
        e.applyPanOffset(deltaPixels: -1000, renderBounds: Self.bounds, panel: .upper)
        let expectedNeg = -RubberBand.damp(over: 500, dimension: mainW)
        #expect(abs(e.upperPanel.offset - expectedNeg) < 1e-6)
        #expect(e.upperPanel.offset < 0 && e.upperPanel.offset > -500)

        // 3) 松手后弹簧平稳归 0
        e.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)
        for _ in 0..<300 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(abs(e.upperPanel.offset) < 1e-6)

        // 4) 退化零宽几何 → bounceEdges==[] 且硬钳 0
        let emptyOb = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: .zero)
        #expect(emptyOb.bounceEdges.isEmpty)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 500, renderBounds: .zero, panel: .upper)
        #expect(e.upperPanel.offset == 0)
        e.applyPanOffset(deltaPixels: -500, renderBounds: .zero, panel: .upper)
        #expect(e.upperPanel.offset == 0)
    }

    @Test("endPan 从 overscroll 慢松手（v=0）→ 启动弹簧回 maxOffset（非 no-op strand）D3 killer")
    func endPanFromOverscrollZeroVelocitySprings() {
        let (e, fakes) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 600, renderBounds: Self.bounds, panel: .upper)  // 拖到 overscroll
        #expect(e.upperPanel.offset > ob.maxOffset)
        e.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)            // 慢松手
        for _ in 0..<300 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1.0)                     // 弹回 maxOffset（非 strand 在界外）
    }

    @Test("endPan 从 overscroll 内向甩（v<0）→ 弹回 maxOffset 不过冲/不下穿")
    func endPanFromOverscrollInwardVelocitySprings() {
        let (e, fakes) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 600, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: -2000, renderBounds: Self.bounds, panel: .upper)       // 内向甩
        var minSeen = e.upperPanel.offset
        for _ in 0..<300 { _ = fakes().last?.fire(1.0 / 60.0); minSeen = min(minSeen, e.upperPanel.offset) }
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1.0)                    // 落 maxOffset
        #expect(minSeen >= ob.maxOffset - 2.0)                                    // 临界阻尼不显著下穿（容 settle 容差）
    }

    @Test("对照回归：界内 offset<maxOffset + v=0 endPan → 不弹（R1b-wire 既有）")
    func endPanInBoundsZeroVelocityNoSpring() {
        let (e, fakes) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset * 0.5, renderBounds: Self.bounds, panel: .upper)
        let before = e.upperPanel.offset
        e.endPan(velocity: 0, renderBounds: Self.bounds, panel: .upper)
        for _ in 0..<60 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(abs(e.upperPanel.offset - before) < 1e-6)                         // 不动（v=0 界内不弹）
    }

    @Test("cancel-于-overscroll（E4）：drag 过界后 cancelPan → 归一 maxOffset、dragRaw==nil")
    func cancelAtOverscrollNormalizes() {
        let (e, _) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 600, renderBounds: Self.bounds, panel: .upper)  // 越界
        #expect(e.upperPanel.offset > ob.maxOffset)
        e.cancelPan(panel: .upper)                                  // 两指接管/drawing 截获
        #expect(abs(e.upperPanel.offset - ob.maxOffset) < 1e-6)    // 归一 maxOffset（无残留越界间隙）
        #expect(e.debug_dragRawFor(.upper) == nil)
    }

    @Test("resize 中途 active drag（E5）：bounds 变 → offset 归新几何 + dragRaw 重同步")
    func resizeMidDragResyncsDragRaw() {
        let (e, _) = Self.makeEngine()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset, renderBounds: Self.bounds, panel: .upper)   // 到最老边 710
        let narrow = CGRect(x: 0, y: 0, width: 400, height: 600)                                 // 窗口变窄 → 新几何
        e.recordRenderBounds(narrow, panel: .upper)
        let nb = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: narrow)
        #expect(e.upperPanel.offset <= nb.maxOffset + 1e-6)        // offset 归新 [0,newMax]
        #expect(e.debug_dragRawFor(.upper) == e.upperPanel.offset) // dragRaw 重同步=归一后 offset
        // 续拖一帧不应基于 stale raw 跳变（delta 0 → offset 不变）
        let after = e.upperPanel.offset
        e.applyPanOffset(deltaPixels: 0, renderBounds: narrow, panel: .upper)
        #expect(abs(e.upperPanel.offset - after) < 1e-6)
    }

    @Test("属性测试：任意负 offset × tick × 缩放下，双屏视口末根严格 ≤ currentIdx（0 未来 K 线泄露）")
    func propertyRightOverscrollZeroFutureLeakageAcrossTicksAndZooms() throws {
        let closes = Array(repeating: 10.0, count: 200)
        let allCandles = TrainingEngineActionsTests.m3Candles(closes)
        let ticks = [0, 15, 79, 80, 120, 150, 199]
        let zooms = [20, 40, 80, 160]
        let negOffsets: [CGFloat] = [-1, -25, -180, -600]
        let cs = try #require(allCandles[.m3])
        for t in ticks {
            let e = TrainingEngine(
                flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 199),
                allCandles: allCandles, maxTick: 199, initialTick: t,
                initialCapital: 100_000, initialCashBalance: 100_000,
                initialUpperPeriod: .m3, initialLowerPeriod: .m3,
                decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
            e.recordRenderBounds(Self.bounds, panel: .upper)
            e.recordRenderBounds(Self.bounds, panel: .lower)
            e.beginPan(panel: .upper)
            e.applyPanOffset(deltaPixels: -500, renderBounds: Self.bounds, panel: .upper)
            #expect(e.lowerPanel.offset >= 0)
            for vc in zooms {
                for neg in negOffsets {
                    let ps = PanelViewState(period: .m3, interactionMode: .freeScrolling, visibleCount: vc, offset: neg, revision: 0)
                    let vp = RenderStateBuilder.makeViewport(panelState: ps, candles: cs, tick: t, bounds: Self.bounds)
                    #expect(vp.startIndex + vp.visibleCount - 1 <= t)
                }
            }
        }
    }
}
