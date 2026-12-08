// Wave 3 顺位 3 Pinch 缩放纯数学测试
// Design: docs/superpowers/specs/2026-06-13-wave3-pr3-pinch-zoom-design.md D3/D4
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("PinchZoomModel 纯函数")
struct PinchZoomModelTests {

    // MARK: targetVisibleCount（D4：target = clamp(round(base / effectiveScale), 20, 240)）

    @Test("恒等：effectiveScale=1 → base 不变")
    func identityScale() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 1.0) == 80)
    }

    @Test("放大：scale=2（张开）→ 根数减半")
    func zoomInHalves() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 2.0) == 40)
    }

    @Test("缩小：scale=0.5（捏拢）→ 根数翻倍")
    func zoomOutDoubles() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 0.5) == 160)
    }

    @Test("clamp 上界：240")
    func clampMax() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 0.25) == 240)  // 320 → 240
    }

    @Test("clamp 下界：20")
    func clampMin() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 8.0) == 20)    // 10 → 20
    }

    @Test("round 取整：80/1.05 = 76.19… → 76")
    func roundsToNearest() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 1.05) == 76)
    }

    @Test("单调：scale 升 → target 非严格降")
    func monotoneInScale() {
        let scales: [CGFloat] = [0.2, 0.5, 0.8, 1.0, 1.3, 2.0, 4.0, 10.0]
        let targets = scales.map { PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: $0) }
        for i in 1..<targets.count { #expect(targets[i] <= targets[i - 1]) }
    }

    @Test("极小正 scale：clamp 兜底不溢出（0 附近防御，R3-L1 模型层合法用例）")
    func tinyPositiveScaleClamps() {
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 1e-9) == 240)
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 1e9) == 20)
    }

    @Test("动态缩小上限：effectiveMaxVisibleCount 钳在 [20, 240]")
    func dynamicMaxVisibleCountByRevealed() {
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 1) == 20)
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 19) == 20)
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 20) == 20)
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 60) == 60)
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 240) == 240)
        #expect(PinchZoomModel.effectiveMaxVisibleCount(revealedCount: 500) == 240)

        // 传入 revealedCount 时，从 30 缩小最多停在 60；若 base=80 且 revealedCount=60 则不反向弹回且允许放大
        #expect(PinchZoomModel.targetVisibleCount(base: 30, effectiveScale: 0.1, revealedCount: 60) == 60)
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 0.5, revealedCount: 60) == 80)
        #expect(PinchZoomModel.targetVisibleCount(base: 80, effectiveScale: 2.0, revealedCount: 60) == 40)
    }

    // MARK: rezoomOffset（D3 + B1：offset′ = (fx − newLeftMargin) − (u_before − cIdx + N′−1)·newStep）

    /// 非饱和 freeScrolling 视口构造：统一切经 RenderStateBuilder.candleStep / leftMargin
    static func viewport(startIndex: Int, pixelShift: CGFloat, step: CGFloat, visibleCount: Int = 80) -> ChartViewport {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 360)
        return ChartViewport(startIndex: startIndex, visibleCount: visibleCount, pixelShift: pixelShift,
                             geometry: ChartGeometry(candleStep: step, candleWidth: step * 0.7,
                                                     gap: step * 0.3),
                             priceRange: PriceRange(min: 9, max: 11),
                             mainChartFrame: frame)
    }

    @Test("右安全线焦点（fx=W−rightMarginOld, offset=0）→ 补偿 rightMarginNew−rightMarginOld 保持 focus 不动（autoTracking 另由 engine 置 0）")
    func rightEdgeFocusYieldsZero() {
        let step80 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 80)
        let leftMargin80 = RenderStateBuilder.leftMargin(candleStep: step80)
        let rightMargin80 = RenderStateBuilder.rightMargin(mainFrameWidth: 800, targetVisibleCount: 80)
        let rightMargin40 = RenderStateBuilder.rightMargin(mainFrameWidth: 800, targetVisibleCount: 40)
        let vp = Self.viewport(startIndex: 71, pixelShift: leftMargin80, step: step80)
        let fx = 800 - rightMargin80
        let o = PinchZoomModel.rezoomOffset(viewport: vp, currentIdx: 150,
                                            focusX: fx, newCount: 40, mainWidth: 800)
        #expect(abs(o - (rightMargin40 - rightMargin80)) < 1e-9)
    }

    @Test("中点放大（fx=400, 80→40）→ 精确满足 leftMargin 扣减与 uAfter == uBefore")
    func midFocusZoomIn() {
        let step80 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 80)
        let leftMargin80 = RenderStateBuilder.leftMargin(candleStep: step80)
        let step40 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 40)
        let leftMargin40 = RenderStateBuilder.leftMargin(candleStep: step40)
        let vp = Self.viewport(startIndex: 71, pixelShift: leftMargin80, step: step80)
        let uBefore = 71 + (400 - leftMargin80) / step80
        let expected = (400 - leftMargin40) - (uBefore - 150 + 39) * step40
        let o = PinchZoomModel.rezoomOffset(viewport: vp, currentIdx: 150,
                                            focusX: 400, newCount: 40, mainWidth: 800)
        #expect(abs(o - expected) < 1e-9)
    }

    @Test("offset≠0 起点缩小（offset=15, 80→160）→ 精确保持 uBefore")
    func nonzeroOffsetZoomOut() {
        let step80 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 80)
        let leftMargin80 = RenderStateBuilder.leftMargin(candleStep: step80)
        let step160 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 160)
        let leftMargin160 = RenderStateBuilder.leftMargin(candleStep: step160)
        // offset=15 → wholeShift=1, startIndex=70, pixelShift=leftMargin80 + (15 - step80)
        let vp = Self.viewport(startIndex: 70, pixelShift: leftMargin80 + 15 - step80, step: step80)
        let uBefore = 70 + (400 - vp.pixelShift) / step80
        let expected = (400 - leftMargin160) - (uBefore - 150 + 159) * step160
        let o = PinchZoomModel.rezoomOffset(viewport: vp, currentIdx: 150,
                                            focusX: 400, newCount: 160, mainWidth: 800)
        #expect(abs(o - expected) < 1e-9)
    }

    @Test("N′=N 恒等（非饱和视口 + B1 留白）→ offset′ == 存量 offset")
    func identityCountKeepsOffset() {
        let step80 = RenderStateBuilder.candleStep(mainFrameWidth: 800, targetVisibleCount: 80)
        let leftMargin80 = RenderStateBuilder.leftMargin(candleStep: step80)
        let vp = Self.viewport(startIndex: 70, pixelShift: leftMargin80 + 15 - step80, step: step80)
        let o = PinchZoomModel.rezoomOffset(viewport: vp, currentIdx: 150,
                                            focusX: 400, newCount: 80, mainWidth: 800)
        #expect(abs(o - 15) < 1e-9)
    }

    // 注：端到端 makeViewport focus 不变量测试（endToEndFocusInvariant）放 Task 2（依赖去硬编码后
    // makeViewport honor visibleCount；放此处 Task 1 时 makeViewport 仍恒 80 分母 → 必 FAIL，破 TDD 绿门，Plan-R2 PR2-01）。

    @Test("B1：rezoomOffset 扣减水平左缘基线并保持多宽度/多倍率下 uBefore 不变")
    func rezoomOffset_preservesFocusWithSafeMargin() {
        let cs = (0..<200).map { i in
            KLineCandle(period: .m3, datetime: Int64(i) * 60, open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        for width in [CGFloat(840), 800, 390] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 600)
            let oldStep = RenderStateBuilder.candleStep(mainFrameWidth: width, targetVisibleCount: 80)
            let beforeState = PanelViewState(period: .m3, interactionMode: .freeScrolling,
                                             visibleCount: 80, offset: 30 * oldStep, revision: 0)
            let vpBefore = RenderStateBuilder.makeViewport(panelState: beforeState, candles: cs, tick: 150, bounds: bounds)
            let fx = width * 0.7
            let uBefore = CGFloat(vpBefore.startIndex) + (fx - vpBefore.pixelShift) / vpBefore.geometry.candleStep
            for newCount in [40, 20, 120] {
                let obAfter = RenderStateBuilder.offsetBounds(
                    mainFrameWidth: width, rawVisible: newCount, candleCount: cs.count, currentIdx: 150)
                let newOffset = PinchZoomModel.rezoomOffset(
                    viewport: vpBefore, currentIdx: 150, focusX: fx, newCount: newCount, mainWidth: width)
                #expect(newOffset > obAfter.minOffset && newOffset < obAfter.maxOffset) // 前置：非饱和区间
                let afterState = PanelViewState(period: .m3, interactionMode: .freeScrolling,
                                                visibleCount: newCount, offset: newOffset, revision: 0)
                let vpAfter = RenderStateBuilder.makeViewport(panelState: afterState, candles: cs, tick: 150, bounds: bounds)
                let uAfter = CGFloat(vpAfter.startIndex) + (fx - vpAfter.pixelShift) / vpAfter.geometry.candleStep
                #expect(abs(uAfter - uBefore) < 1e-6)
            }
        }
    }

    @Test("B1：N'==N 在内段、最新边 pin、最老边 pin 三种起始状态精确恒等")
    func identityCount_exactAtInteriorNewestAndOldestPins() {
        let cs = (0..<200).map { i in
            KLineCandle(period: .m3, datetime: Int64(i) * 60, open: 10, high: 11, low: 9, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        let width: CGFloat = 800
        let bounds = CGRect(x: 0, y: 0, width: width, height: 600)
        let ob = RenderStateBuilder.offsetBounds(mainFrameWidth: width, rawVisible: 80,
                                                 candleCount: cs.count, currentIdx: 150)
        for startOffset in [CGFloat(25), 0, ob.maxOffset] {
            let state = PanelViewState(period: .m3, interactionMode: .freeScrolling,
                                       visibleCount: 80, offset: startOffset, revision: 0)
            let vp = RenderStateBuilder.makeViewport(panelState: state, candles: cs, tick: 150, bounds: bounds)
            let o = PinchZoomModel.rezoomOffset(viewport: vp, currentIdx: 150,
                                                focusX: width * 0.5, newCount: 80, mainWidth: width)
            #expect(abs(o - startOffset) < 1e-6)
        }
    }
}
