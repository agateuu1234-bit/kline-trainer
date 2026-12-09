// 顺位 3 engine applyPinch 编排测试（设计 D6）
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite struct TrainingEnginePinchTests {

    static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    /// 复用 InteractionTests 夹具风格：单 .m3 双面板 + fake 减速驱动 + 已记录渲染 bounds。
    static func engine(closes: [Double] = Array(repeating: 10, count: 200))
        -> (TrainingEngine, () -> [FakeFrameDriver]) {
        final class Box { var fakes: [FakeFrameDriver] = [] }
        let box = Box()
        let maxTick = closes.count - 1
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
                             maxTick: maxTick),
            allCandles: TrainingEngineActionsTests.m3Candles(closes),
            maxTick: maxTick,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { onTick in
                let f = FakeFrameDriver(onTick: onTick); box.fakes.append(f); return f
            })
        e.recordRenderBounds(Self.bounds, panel: .upper)
        e.recordRenderBounds(Self.bounds, panel: .lower)
        return (e, { box.fakes })
    }

    @Test("init seed：双面板 visibleCount == 80（D5，不再是 0）")
    func initSeedsEighty() {
        let (e, _) = Self.engine()
        #expect(e.upperPanel.visibleCount == 80)
        #expect(e.lowerPanel.visibleCount == 80)
    }

    @Test("began 停本面板减速（同 beginPan 先例）")
    func beganStopsDeceleration() {
        let (e, fakes) = Self.engine()
        e.beginPan(panel: .upper)
        e.endPan(velocity: 1000, panel: .upper)
        #expect(fakes()[0].isInvalidated == false)
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        #expect(fakes()[0].isInvalidated == true)
    }

    @Test("autoTracking 缩放：scale=2 → visibleCount 40，offset 恒 0，mode 不变（裁决 A 右锚）")
    func autoTrackingZoom() {
        let (e, _) = Self.engine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
        #expect(e.upperPanel.offset == 0)
        #expect(e.upperPanel.interactionMode == .autoTracking)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .ended, panel: .upper)
    }

    @Test("scaleAtBegan 归一（R1-L1）：began 于 1.02 → changed 1.02 无变化（effectiveScale=1）")
    func normalizationKillsDeadZone() {
        let (e, _) = Self.engine()
        let r0 = e.upperPanel.revision
        e.applyPinch(scale: 1.02, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 1.02, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 80)
        #expect(e.upperPanel.revision == r0)       // target==current → 跳过派发，不 bump
        // 继续张开到 2.04 → effectiveScale=2 → 40
        e.applyPinch(scale: 2.04, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
    }

    @Test("非有限/非正 scale → guard return 真无操作（R2-L1：不派发、状态零改动）")
    func nonFiniteScaleNoOp() {
        let (e, _) = Self.engine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        let before = e.upperPanel
        e.applyPinch(scale: .nan, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: .infinity, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: 0, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: -1, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel == before)
    }

    @Test("bounds 未记录 → changed no-op（防御）")
    func zeroBoundsNoOp() {
        // fixture 已记录双面板 bounds → 此测试独立构造从未 recordRenderBounds 的 engine
        let maxTick = 199
        let e2 = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
                             maxTick: maxTick),
            allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10, count: 200)),
            maxTick: maxTick,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e2.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        let before = e2.upperPanel
        e2.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        #expect(e2.upperPanel == before)
    }

    @Test("self-heal（D6）：changed 先于 began → 以当前值+当前 scale 补 seed，首拍无跳变")
    func selfHealOnMissingBegan() {
        let (e, _) = Self.engine()
        e.applyPinch(scale: 1.7, focusX: 400, phase: .changed, panel: .upper)   // 无 began
        #expect(e.upperPanel.visibleCount == 80)        // effectiveScale=1 → 不变
        e.applyPinch(scale: 3.4, focusX: 400, phase: .changed, panel: .upper)   // 相对 1.7 翻倍
        #expect(e.upperPanel.visibleCount == 40)
        e.applyPinch(scale: 3.4, focusX: 400, phase: .ended, panel: .upper)
    }

    @Test("ended/cancelled 清 base：下一次 changed 重新 self-heal 不串味")
    func endedClearsBase() {
        let (e, _) = Self.engine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)   // → 40
        e.applyPinch(scale: 2.0, focusX: 400, phase: .ended, panel: .upper)
        // 新手势：changed-only，scale=2.0 起步 → self-heal base=(40, 2.0) → effectiveScale=1 → 40 不变
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
    }

    @Test("per-panel 隔离：upper 缩放不影响 lower")
    func perPanelIsolation() {
        let (e, _) = Self.engine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
        #expect(e.lowerPanel.visibleCount == 80)
    }

    @Test("freeScrolling focus 落未来/右侧外（currentIdx==0）→ 退化为右对齐 reveal-pin（禁前窥，spec C1' + B1）")
    func freeScrollingFocusOnFuturePinsToRevealedEdge() {
        let (e, _) = Self.engine()
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 15, panel: .upper)     // freeScrolling offset=15
        let candles = e.allCandles[.m3]!
        let tick = e.tick.globalTickIndex                    // ==0 → currentIdx==0
        let fx: CGFloat = 405                                // 左侧空白区，不产生未来揭示
        let vpBefore = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles,
                                                       tick: tick, bounds: Self.bounds)
        let step80 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 80)
        let leftMargin80 = RenderStateBuilder.leftMargin(candleStep: step80)
        #expect(vpBefore.startIndex == 0)                    // reveal：upperBound=max(0,−79)=0，右对齐基线 + 弹性 offset=15
        #expect(abs(vpBefore.pixelShift - (leftMargin80 + 79 * step80 + 15)) < 1e-6)
        e.applyPinch(scale: 1.0, focusX: fx, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: fx, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
        let vpAfter = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles,
                                                      tick: tick, bounds: Self.bounds)
        let step40 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 40)
        let leftMargin40 = RenderStateBuilder.leftMargin(candleStep: step40)
        #expect(vpAfter.startIndex == 0)                     // reveal：缩放后仍右对齐锚定在右安全边线（scrollShift==0）
        #expect(abs(vpAfter.pixelShift - (leftMargin40 + 39 * step40)) < 1e-6)
        #expect(e.upperPanel.interactionMode == .freeScrolling)   // 不切 mode
    }

    @Test("revision 单调：每次生效 changed bump 一次；目标不变跳过不 bump")
    func revisionMonotone() {
        let (e, _) = Self.engine()
        let r0 = e.upperPanel.revision
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        #expect(e.upperPanel.revision == r0 + 1)
        e.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)   // target 不变
        #expect(e.upperPanel.revision == r0 + 1)
        e.applyPinch(scale: 2.1, focusX: 400, phase: .changed, panel: .upper)   // 80/2.1→38
        #expect(e.upperPanel.revision == r0 + 2)
    }

    @Test("freeScrolling focus 端到端（mid-tick，focus 落已揭示 candle）→ 缩放前后连续索引不变 + 离散不变")
    func freeScrollingFocusInvariantMidTickRevealedCandle() {
        // mid-tick engine（initialTick=150 ∈ 0...199，currentIdx=150，非饱和 startIndex=70）：
        // focus 落已揭示 candle（uBefore=110.5 ≤ 150）→ reveal 下 focus 不变量仍成立（经 engine 编排路径）。
        let maxTick = 199
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
                             maxTick: maxTick),
            allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10, count: 200)),
            maxTick: maxTick,
            initialTick: 150,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e.recordRenderBounds(Self.bounds, panel: .upper)
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 15, panel: .upper)     // freeScrolling offset=15
        let candles = e.allCandles[.m3]!
        let tick = e.tick.globalTickIndex
        let vpBefore = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles,
                                                       tick: tick, bounds: Self.bounds)
        let mB = CoordinateMapper(viewport: vpBefore, displayScale: 1)
        let fx = CGFloat(110 - vpBefore.startIndex) * vpBefore.geometry.candleStep + vpBefore.pixelShift
        let uBefore = CGFloat(vpBefore.startIndex) + (fx - vpBefore.pixelShift) / vpBefore.geometry.candleStep
        e.applyPinch(scale: 1.0, focusX: fx, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: fx, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 40)
        let vpAfter = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles,
                                                      tick: tick, bounds: Self.bounds)
        let uAfter = CGFloat(vpAfter.startIndex) + (fx - vpAfter.pixelShift) / vpAfter.geometry.candleStep
        #expect(abs(uAfter - uBefore) < 1e-9)                // focus 落已揭示 candle，invariant 成立
        let mA = CoordinateMapper(viewport: vpAfter, displayScale: 1)
        #expect(mB.nearestIndex(forX: fx) == 110)
        #expect(mA.nearestIndex(forX: fx) == 110)
        #expect(mB.xToIndex(fx) == mA.xToIndex(fx))
        #expect(e.upperPanel.interactionMode == .freeScrolling)
    }

    @Test("B1：10 根少根数周期从 80 放大到 20 后仍右对齐、无滚动空间且禁前窥")
    func fewBarTenCandlesZoomInRemainsRightAligned() {
        let width: CGFloat = 840
        let bounds = CGRect(x: 0, y: 0, width: width, height: 600)
        let closes = Array(repeating: 10.0, count: 10)
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 9),
            allCandles: TrainingEngineActionsTests.m3Candles(closes),
            maxTick: 9, initialTick: 9,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e.recordRenderBounds(bounds, panel: .upper)
        e.beginPan(panel: .upper)
        e.applyPinch(scale: 1.0, focusX: 750, phase: .began, panel: .upper)
        e.applyPinch(scale: 4.0, focusX: 750, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 20)

        let candles = e.allCandles[.m3]!
        let vp = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles, tick: 9, bounds: bounds)
        let mapper = CoordinateMapper(viewport: vp, displayScale: 2)
        let newRightMargin = RenderStateBuilder.rightMargin(mainFrameWidth: width, targetVisibleCount: 20)
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds)
        #expect(vp.startIndex == 0 && vp.visibleCount == 10)
        #expect(abs(mapper.indexToX(9) - (width - newRightMargin)) <= 0.5 + 1e-6)
        #expect(ob.minOffset == 0 && ob.maxOffset == 0)
        #expect(ob.bounceEdges == [.min, .max])
    }

    @Test("B1：30 根周期从 80 放大到 20 自动解锁历史滑动且焦点 K 线对齐")
    func thirtyCandlesZoomInUnlocksScroll() {
        let width: CGFloat = 840
        let bounds = CGRect(x: 0, y: 0, width: width, height: 600)
        let closes = Array(repeating: 10.0, count: 30)
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 29),
            allCandles: TrainingEngineActionsTests.m3Candles(closes),
            maxTick: 29, initialTick: 29,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e.recordRenderBounds(bounds, panel: .upper)
        let obBefore = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds)
        #expect(obBefore.minOffset == 0 && obBefore.maxOffset == 0)

        e.beginPan(panel: .upper) // freeScrolling
        let candles = e.allCandles[.m3]!
        let vpBefore = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles, tick: 29, bounds: bounds)
        let fx = CGFloat(20 - vpBefore.startIndex) * vpBefore.geometry.candleStep + vpBefore.pixelShift
        e.applyPinch(scale: 1.0, focusX: fx, phase: .began, panel: .upper)
        e.applyPinch(scale: 4.0, focusX: fx, phase: .changed, panel: .upper)
        #expect(e.upperPanel.visibleCount == 20)

        let newStep = RenderStateBuilder.candleStep(mainFrameWidth: width, targetVisibleCount: 20)
        let core = RenderStateBuilder.geometryCore(mainFrameWidth: width, rawVisible: 20, candleCount: 30, currentIdx: 29)
        let obAfter = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds)
        #expect(core.upperBound == 10)
        #expect(obAfter.maxOffset == RenderStateBuilder.roundTripEdge(integer: 10, step: newStep))
        #expect(obAfter.maxOffset > 0)
        #expect(obAfter.bounceEdges == [.min, .max])

        let vpAfter = RenderStateBuilder.makeViewport(panelState: e.upperPanel, candles: candles, tick: 29, bounds: bounds)
        let uAfter = CGFloat(vpAfter.startIndex) + (fx - vpAfter.pixelShift) / vpAfter.geometry.candleStep
        #expect(abs(uAfter - 20.0) < 1e-6)
        #expect(CoordinateMapper(viewport: vpAfter, displayScale: 1).nearestIndex(forX: fx) == 20)
    }

    @Test("D1.5：无滚动空间拖过界起手捏合自动归一；有滚动空间最老边放大/最新边缩小均钳回目标区间")
    func pinchClampsAgainstTargetZoomBoundsOnBothEdges() {
        // 1) 无滚动空间（tick == 0）：拖入弹性越界后直接起手捏合，.began 自动归一且缩小早退不滞留越界
        let (eZero, _) = TrainingEnginePinchTests.engine()
        eZero.beginPan(panel: .upper)
        eZero.applyPanOffset(deltaPixels: 15, renderBounds: Self.bounds, panel: .upper)
        #expect(eZero.upperPanel.offset > 0)
        eZero.applyPinch(scale: 1.0, focusX: 100, phase: .began, panel: .upper)
        #expect(eZero.upperPanel.offset == 0)
        eZero.applyPinch(scale: 0.5, focusX: 100, phase: .changed, panel: .upper)
        let newObZero = RenderStateBuilder.offsetBounds(engine: eZero, panel: .upper, bounds: Self.bounds)
        #expect(eZero.upperPanel.offset >= newObZero.minOffset - 1e-6)
        #expect(eZero.upperPanel.offset <= newObZero.maxOffset + 1e-6)

        // 2) 有滚动空间（tick == 150, 200 bars）：最老边放大（80->40）与最新边缩小（80->151）均钳在目标区间内
        func makeMidEngine() -> TrainingEngine {
            let maxTick = 199
            let e = TrainingEngine(
                flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: maxTick),
                allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10, count: 200)),
                maxTick: maxTick, initialTick: 150,
                initialCapital: 100_000, initialCashBalance: 100_000,
                initialUpperPeriod: .m3, initialLowerPeriod: .m3,
                decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
            e.recordRenderBounds(Self.bounds, panel: .upper)
            e.recordRenderBounds(Self.bounds, panel: .lower)
            return e
        }

        let eOld = makeMidEngine()
        let obOld = RenderStateBuilder.offsetBounds(engine: eOld, panel: .upper, bounds: Self.bounds)
        eOld.beginPan(panel: .upper)
        eOld.applyPanOffset(deltaPixels: obOld.maxOffset, renderBounds: Self.bounds, panel: .upper)
        eOld.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        eOld.applyPinch(scale: 2.0, focusX: 400, phase: .changed, panel: .upper)
        let newObOld = RenderStateBuilder.offsetBounds(engine: eOld, panel: .upper, bounds: Self.bounds)
        #expect(eOld.upperPanel.visibleCount == 40)
        #expect(eOld.upperPanel.offset >= newObOld.minOffset - 1e-6)
        #expect(eOld.upperPanel.offset <= newObOld.maxOffset + 1e-6)

        let eNew = makeMidEngine()
        eNew.beginPan(panel: .upper)
        eNew.applyPanOffset(deltaPixels: 15, renderBounds: Self.bounds, panel: .upper)
        eNew.applyPinch(scale: 1.0, focusX: 100, phase: .began, panel: .upper)
        eNew.applyPinch(scale: 0.5, focusX: 100, phase: .changed, panel: .upper)
        let newObNew = RenderStateBuilder.offsetBounds(engine: eNew, panel: .upper, bounds: Self.bounds)
        #expect(eNew.upperPanel.visibleCount == 151)
        #expect(eNew.upperPanel.offset >= newObNew.minOffset - 1e-6)
        #expect(eNew.upperPanel.offset <= newObNew.maxOffset + 1e-6)
    }

    @Test("动态缩小上限：已揭示 60 根的周期捏拢缩小时停在 60（消除左侧大空白），初始不足 20 根停在 20")
    func pinchZoomOutClampsToRevealedCountForPeriod() {
        let closes60 = Array(repeating: 10.0, count: 60)
        let e60 = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 59),
            allCandles: TrainingEngineActionsTests.m3Candles(closes60),
            maxTick: 59, initialTick: 59,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e60.recordRenderBounds(Self.bounds, panel: .upper)
        // 先放大到 30 根，再大幅捏拢缩小：应停在 60（而非 240）
        e60.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e60.applyPinch(scale: 80.0 / 30.0, focusX: 400, phase: .changed, panel: .upper)
        e60.applyPinch(scale: 80.0 / 30.0, focusX: 400, phase: .ended, panel: .upper)
        #expect(e60.upperPanel.visibleCount == 30)

        e60.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e60.applyPinch(scale: 0.1, focusX: 400, phase: .changed, panel: .upper)
        #expect(e60.upperPanel.visibleCount == 60)

        let vp = RenderStateBuilder.makeViewport(
            panelState: e60.upperPanel, candles: e60.allCandles[.m3]!, tick: 59, bounds: Self.bounds
        )
        #expect(vp.startIndex == 0 && vp.visibleCount == 60)
        #expect(abs(vp.pixelShift - RenderStateBuilder.leftMargin(candleStep: vp.geometry.candleStep)) < 1e-6)

        // 仅揭示 12 根时，允许缩小的动态上限最低保留到 20（防止寥寥几根被强行铺成巨柱）
        let e12 = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 11),
            allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10.0, count: 12)),
            maxTick: 11, initialTick: 11,
            initialCapital: 100_000, initialCashBalance: 100_000,
            initialUpperPeriod: .m3, initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) })
        e12.recordRenderBounds(Self.bounds, panel: .upper)
        e12.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e12.applyPinch(scale: 4.0, focusX: 400, phase: .changed, panel: .upper)
        e12.applyPinch(scale: 4.0, focusX: 400, phase: .ended, panel: .upper)
        #expect(e12.upperPanel.visibleCount == 20)
        e12.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e12.applyPinch(scale: 0.1, focusX: 400, phase: .changed, panel: .upper)
        #expect(e12.upperPanel.visibleCount == 20)
    }

    @Test("切周期视野协调：切到短周期按已揭示根数收紧消除左侧空白，切回长周期恢复用户偏好根数")
    func periodSwitchClampsVisibleCountToShortPeriodAndRestoresOnReturn() {
        func makeSeries(period: Period, count: Int) -> [KLineCandle] {
            (0..<count).map { i in
                let startTick = (i * 239) / count
                let endTick = (i == count - 1) ? 239 : (((i + 1) * 239) / count)
                return KLineCandle(
                    period: period, datetime: Int64(endTick) * 180, open: 10, high: 11, low: 9, close: 10,
                    volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: startTick, endGlobalIndex: endTick
                )
            }
        }
        let m3 = (0..<240).map { i in
            KLineCandle(period: .m3, datetime: Int64(i) * 180, open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        let m15 = makeSeries(period: .m15, count: 240)
        let m60 = makeSeries(period: .m60, count: 120)
        let daily = makeSeries(period: .daily, count: 45)
        let weekly = makeSeries(period: .weekly, count: 12)
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 239),
            allCandles: [.m3: m3, .m15: m15, .m60: m60, .daily: daily, .weekly: weekly],
            maxTick: 239,
            initialTick: 239,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m60,
            initialSessionPeriodOrder: [.m15, .m60, .daily, .weekly],
            initialPaneMode: .dual,
            initialActivePanel: .upper,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
        e.recordRenderBounds(Self.bounds, panel: .upper)
        e.recordRenderBounds(Self.bounds, panel: .lower)

        // 1) 在长周期 .m15 上将 upper 缩小到 180
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 80.0 / 180.0, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: 80.0 / 180.0, focusX: 400, phase: .ended, panel: .upper)
        #expect(e.upperPanel.visibleCount == 180)

        // 2) 竖滑切大周期：(.m15, .m60) → (.m60, .daily) → (.daily, .weekly)
        e.switchPeriodCombo(direction: .toLarger)
        // 原下盘 .m60 上移到上盘，保留自身在切换前的 visibleCount == 80（按周期记住缩放）
        #expect(e.upperPanel.period == .m60 && e.upperPanel.visibleCount == 80)
        #expect(e.lowerPanel.period == .daily && e.lowerPanel.visibleCount == 45)

        e.switchPeriodCombo(direction: .toLarger)
        #expect(e.upperPanel.period == .daily && e.upperPanel.visibleCount == 45)
        #expect(e.lowerPanel.period == .weekly && e.lowerPanel.visibleCount == 20)

        // 3) 切回富数据周期：.m15 恢复先前的 180 根偏好，.m60 保持 80，无永久降级
        e.switchPeriodCombo(direction: .toSmaller)
        e.switchPeriodCombo(direction: .toSmaller)
        #expect(e.upperPanel.period == .m15 && e.upperPanel.visibleCount == 180)
        #expect(e.lowerPanel.period == .m60 && e.lowerPanel.visibleCount == 80)
    }

    /// 多周期双屏连续性测试夹具：每个周期提供充足 K 线与可选非对称上/下盘 bounds。
    private static func continuityEngine(
        m3Count: Int = 480,
        m15Count: Int = 240,
        m60Count: Int = 180,
        dailyCount: Int = 120,
        weeklyCount: Int = 90,
        upperBounds: CGRect = Self.bounds,
        lowerBounds: CGRect = Self.bounds
    ) -> TrainingEngine {
        func makeSeries(period: Period, count: Int) -> [KLineCandle] {
            (0..<count).map { i in
                let startTick = (i * (m3Count - 1)) / count
                let endTick = (i == count - 1) ? (m3Count - 1) : (((i + 1) * (m3Count - 1)) / count)
                return KLineCandle(
                    period: period, datetime: Int64(endTick) * 180,
                    open: 10, high: 11, low: 9, close: 10 + Double(i) * 0.05,
                    volume: 100, amount: nil, ma66: nil,
                    bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: startTick, endGlobalIndex: endTick
                )
            }
        }
        let m3 = (0..<m3Count).map { i in
            KLineCandle(
                period: .m3, datetime: Int64(i) * 180,
                open: 10, high: 11, low: 9, close: 10 + Double(i) * 0.05,
                volume: 100, amount: nil, ma66: nil,
                bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i, endGlobalIndex: i
            )
        }
        let e = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: m3Count - 1),
            allCandles: [
                .m3: m3,
                .m15: makeSeries(period: .m15, count: m15Count),
                .m60: makeSeries(period: .m60, count: m60Count),
                .daily: makeSeries(period: .daily, count: dailyCount),
                .weekly: makeSeries(period: .weekly, count: weeklyCount)
            ],
            maxTick: m3Count - 1,
            initialTick: m3Count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m60,
            initialSessionPeriodOrder: [.m15, .m60, .daily, .weekly],
            initialPaneMode: .dual,
            initialActivePanel: .upper,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
        e.recordRenderBounds(upperBounds, panel: .upper)
        e.recordRenderBounds(lowerBounds, panel: .lower)
        return e
    }

    @Test("双屏留屏连续性 1：autoTracking 下各周期独立记忆缩放根数并随留屏周期迁移")
    func dualAutoTrackingPreservesPerPeriodZoomAcrossSwipes() {
        let e = Self.continuityEngine()
        // 上盘 .m15 缩放到 140，下盘 .m60 缩放到 48
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 80.0 / 140.0, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: 80.0 / 140.0, focusX: 400, phase: .ended, panel: .upper)
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .lower)
        e.applyPinch(scale: 80.0 / 48.0, focusX: 400, phase: .changed, panel: .lower)
        e.applyPinch(scale: 80.0 / 48.0, focusX: 400, phase: .ended, panel: .lower)
        #expect(e.upperPanel.visibleCount == 140)
        #expect(e.lowerPanel.visibleCount == 48)

        // 上滑 (.m15, .m60) → (.m60, .daily)：.m60 移至上盘保持 48，.daily 用默认 80
        e.switchPeriodCombo(direction: .toLarger)
        #expect(e.upperPanel.period == .m60)
        #expect(e.upperPanel.visibleCount == 48)
        #expect(e.upperPanel.offset == 0)
        #expect(e.upperPanel.interactionMode == .autoTracking)
        #expect(e.lowerPanel.period == .daily)
        #expect(e.lowerPanel.visibleCount == RenderStateBuilder.defaultVisibleCount)

        // 下滑回 (.m15, .m60)：.m60 移回下盘仍保持 48，.m15 恢复记忆的 140
        e.switchPeriodCombo(direction: .toSmaller)
        #expect(e.upperPanel.period == .m15)
        #expect(e.upperPanel.visibleCount == 140)
        #expect(e.lowerPanel.period == .m60)
        #expect(e.lowerPanel.visibleCount == 48)
    }

    @Test("双屏留屏连续性 2：freeScrolling 向上滑（旧下盘→新上盘）保留缩放/偏移且新下盘按 PanLinkage 对齐")
    func dualFreeScrollingSwipeUpPreservesLowerViewportAndAlignsEnteringLower() {
        let e = Self.continuityEngine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .lower)
        e.applyPinch(scale: 80.0 / 42.0, focusX: 400, phase: .changed, panel: .lower)
        e.applyPinch(scale: 80.0 / 42.0, focusX: 400, phase: .ended, panel: .lower)

        e.beginPan(panel: .lower)
        e.applyPanOffset(deltaPixels: 220, renderBounds: Self.bounds, panel: .lower)
        e.endPan(velocity: 0, panel: .lower)

        let savedVisible = e.lowerPanel.visibleCount
        let savedOffset = e.lowerPanel.offset
        #expect(savedVisible == 42)
        #expect(savedOffset > 0)
        #expect(e.lowerPanel.interactionMode == .freeScrolling)

        e.switchPeriodCombo(direction: .toLarger)

        #expect(e.upperPanel.period == .m60)
        #expect(e.upperPanel.visibleCount == savedVisible)
        #expect(abs(e.upperPanel.offset - savedOffset) < 1e-6)
        #expect(e.upperPanel.interactionMode == .freeScrolling)

        #expect(e.lowerPanel.period == .daily)
        #expect(e.lowerPanel.interactionMode == .freeScrolling)

        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: e.allCandles)?.candles ?? []
        let upperEnd = PanLinkage.rightEdgeCoverageEnd(
            offset: e.upperPanel.offset,
            candles: e.allCandles[.m60] ?? [],
            atomic: atomic,
            rawVisible: e.upperPanel.visibleCount,
            bounds: Self.bounds,
            tick: e.tick.globalTickIndex
        )
        let expectedLowerOffset = upperEnd.map {
            PanLinkage.followerOffset(
                targetCoverageEnd: $0,
                candles: e.allCandles[.daily] ?? [],
                atomic: atomic,
                rawVisible: e.lowerPanel.visibleCount,
                bounds: Self.bounds,
                tick: e.tick.globalTickIndex
            )
        }
        #expect(expectedLowerOffset != nil)
        if let expectedLowerOffset {
            #expect(abs(e.lowerPanel.offset - expectedLowerOffset) < 1e-4)
        }
    }

    @Test("双屏留屏连续性 3：freeScrolling 向下滑（旧上盘→新下盘）保留缩放/偏移且新上盘按 PanLinkage 对齐")
    func dualFreeScrollingSwipeDownPreservesUpperViewportAndAlignsEnteringUpper() {
        let e = Self.continuityEngine()
        e.switchPeriodCombo(direction: .toLarger) // (.m60, .daily)
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .upper)
        e.applyPinch(scale: 80.0 / 50.0, focusX: 400, phase: .changed, panel: .upper)
        e.applyPinch(scale: 80.0 / 50.0, focusX: 400, phase: .ended, panel: .upper)

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 240, renderBounds: Self.bounds, panel: .upper)
        e.endPan(velocity: 0, panel: .upper)

        let savedVisible = e.upperPanel.visibleCount
        let savedOffset = e.upperPanel.offset
        #expect(savedVisible == 50)
        #expect(savedOffset > 0)

        e.switchPeriodCombo(direction: .toSmaller) // (.m15, .m60)

        #expect(e.lowerPanel.period == .m60)
        #expect(e.lowerPanel.visibleCount == savedVisible)
        #expect(abs(e.lowerPanel.offset - savedOffset) < 1e-6)
        #expect(e.lowerPanel.interactionMode == .freeScrolling)

        #expect(e.upperPanel.period == .m15)
        #expect(e.upperPanel.interactionMode == .freeScrolling)
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: e.allCandles)?.candles ?? []
        let lowerEnd = PanLinkage.rightEdgeCoverageEnd(
            offset: e.lowerPanel.offset,
            candles: e.allCandles[.m60] ?? [],
            atomic: atomic,
            rawVisible: e.lowerPanel.visibleCount,
            bounds: Self.bounds,
            tick: e.tick.globalTickIndex
        )
        let expectedUpperOffset = lowerEnd.map {
            PanLinkage.followerOffset(
                targetCoverageEnd: $0,
                candles: e.allCandles[.m15] ?? [],
                atomic: atomic,
                rawVisible: e.upperPanel.visibleCount,
                bounds: Self.bounds,
                tick: e.tick.globalTickIndex
            )
        }
        #expect(expectedUpperOffset != nil)
        if let expectedUpperOffset {
            #expect(abs(e.upperPanel.offset - expectedUpperOffset) < 1e-4)
        }
    }

    @Test("双屏留屏连续性 4：水平回弹越界中途触发竖滑切换时将留屏偏移安全钳回目标边界")
    func dualSwipeMidHorizontalOverscrollClampsSurvivingOffsetToBounds() {
        let e = Self.continuityEngine()
        e.beginPan(panel: .lower)
        let lowerBounds = RenderStateBuilder.offsetBounds(engine: e, panel: .lower, bounds: Self.bounds)
        // 故意拖至超过 maxOffset（处于橡皮筋越界态且未 endPan）
        e.applyPanOffset(deltaPixels: lowerBounds.maxOffset + 500, renderBounds: Self.bounds, panel: .lower)
        #expect(e.lowerPanel.offset > lowerBounds.maxOffset)

        e.switchPeriodCombo(direction: .toLarger)

        let destBounds = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: Self.bounds)
        #expect(e.upperPanel.period == .m60)
        #expect(e.upperPanel.interactionMode == .freeScrolling)
        #expect(e.upperPanel.offset > 0)
        #expect(e.upperPanel.offset <= destBounds.maxOffset + 1e-6)
        #expect(e.upperPanel.offset >= destBounds.minOffset - 1e-6)
        let enteringBounds = RenderStateBuilder.offsetBounds(engine: e, panel: .lower, bounds: Self.bounds)
        #expect(e.lowerPanel.offset <= enteringBounds.maxOffset + 1e-6)
        #expect(e.lowerPanel.offset >= enteringBounds.minOffset - 1e-6)
    }

    @Test("双屏留屏连续性 5：非对称上/下盘渲染尺寸下迁移后偏移自动按新槽位 bounds 安全归一")
    func dualAsymmetricPanelBoundsNormalizesSurvivingOffset() {
        let narrowUpper = CGRect(x: 0, y: 0, width: 390, height: 220)
        let wideLower = CGRect(x: 0, y: 0, width: 760, height: 320)
        let e = Self.continuityEngine(upperBounds: narrowUpper, lowerBounds: wideLower)

        e.beginPan(panel: .lower)
        let preBounds = RenderStateBuilder.offsetBounds(engine: e, panel: .lower, bounds: wideLower)
        e.applyPanOffset(deltaPixels: preBounds.maxOffset, renderBounds: wideLower, panel: .lower)
        e.endPan(velocity: 0, panel: .lower)

        e.switchPeriodCombo(direction: .toLarger)

        let postUpperBounds = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: narrowUpper)
        #expect(e.upperPanel.period == .m60)
        #expect(e.upperPanel.interactionMode == .freeScrolling)
        #expect(e.upperPanel.offset > 0)
        #expect(e.upperPanel.offset >= postUpperBounds.minOffset - 1e-6)
        #expect(e.upperPanel.offset <= postUpperBounds.maxOffset + 1e-6)
    }

    @Test("双屏留屏连续性 6：画线模式下历史平移+自定义缩放切周期保留留屏视口并重筑对称 DrawingSnapshot")
    func dualDrawingModePreservesSurvivingViewportAndRearmsSymmetricDrawingSnapshots() {
        let e = Self.continuityEngine()
        e.applyPinch(scale: 1.0, focusX: 400, phase: .began, panel: .lower)
        e.applyPinch(scale: 80.0 / 45.0, focusX: 400, phase: .changed, panel: .lower)
        e.applyPinch(scale: 80.0 / 45.0, focusX: 400, phase: .ended, panel: .lower)

        e.beginPan(panel: .lower)
        e.applyPanOffset(deltaPixels: 180, renderBounds: Self.bounds, panel: .lower)
        e.endPan(velocity: 0, panel: .lower)

        let savedVisible = e.lowerPanel.visibleCount
        let savedOffset = e.lowerPanel.offset
        e.beginDrawingSession(tool: .trend)
        #expect(e.drawingSession.drawingModeActive == true)

        e.switchPeriodCombo(direction: .toLarger)

        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.upperPanel.period == .m60)
        #expect(e.upperPanel.visibleCount == savedVisible)
        #expect(abs(e.upperPanel.offset - savedOffset) < 1e-6)
        guard case .drawing(let upperSnap) = e.upperPanel.interactionMode else {
            Issue.record("upperPanel should remain in .drawing after period switch")
            return
        }
        guard case .drawing = e.lowerPanel.interactionMode else {
            Issue.record("lowerPanel should remain in .drawing after period switch")
            return
        }
        #expect(upperSnap.frozen.period == .m60)
        #expect(upperSnap.frozen.visibleCount == savedVisible)
        #expect(abs(upperSnap.frozen.offset - savedOffset) < 1e-6)
    }
}
