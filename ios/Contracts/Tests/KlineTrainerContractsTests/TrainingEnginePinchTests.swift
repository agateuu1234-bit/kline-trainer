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
        #expect(e.upperPanel.period == .m60 && e.upperPanel.visibleCount == 120)
        #expect(e.lowerPanel.period == .daily && e.lowerPanel.visibleCount == 45)

        e.switchPeriodCombo(direction: .toLarger)
        #expect(e.upperPanel.period == .daily && e.upperPanel.visibleCount == 45)
        #expect(e.lowerPanel.period == .weekly && e.lowerPanel.visibleCount == 20)

        // 3) 切回富数据周期：偏好根数恢复，无永久降级
        e.switchPeriodCombo(direction: .toSmaller)
        e.switchPeriodCombo(direction: .toSmaller)
        #expect(e.upperPanel.period == .m15 && e.upperPanel.visibleCount == 180)
        #expect(e.lowerPanel.period == .m60 && e.lowerPanel.visibleCount == 80)
    }
}
