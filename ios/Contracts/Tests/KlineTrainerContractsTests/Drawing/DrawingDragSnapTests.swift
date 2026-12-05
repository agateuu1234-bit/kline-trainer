// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDragSnapTests.swift
// Spec: docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md (D192)
import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P4 拖动量化与 K 线高低点磁吸（D192）")
struct DrawingDragSnapTests {

    private func makeCandle(index: Int, open: Double = 15.0, high: Double = 18.0,
                                   low: Double = 12.0, close: Double = 16.0) -> KLineCandle {
        KLineCandle(
            period: .daily,
            datetime: Int64(20260101 + index),
            open: open,
            high: high,
            low: low,
            close: close,
            volume: 1000,
            amount: nil,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: index,
            endGlobalIndex: index
        )
    }

    private static func mapper(candleStep: CGFloat = 10.0, pixelShift: CGFloat = 5.0,
                               startIndex: Int = 10, visibleCount: Int = 30,
                               frame: CGRect = CGRect(x: 0, y: 0, width: 320, height: 300),
                               priceMin: Double = 10.0, priceMax: Double = 25.0,
                               displayScale: CGFloat = 2.0) -> CoordinateMapper {
        let geo = ChartGeometry(candleStep: candleStep, candleWidth: candleStep * 0.7, gap: candleStep * 0.3)
        let vp = ChartViewport(startIndex: startIndex, visibleCount: visibleCount,
                               pixelShift: pixelShift, geometry: geo,
                               priceRange: PriceRange(min: priceMin, max: priceMax),
                               mainChartFrame: frame)
        return CoordinateMapper(viewport: vp, displayScale: displayScale)
    }

    private func sampleCandles(startIndex: Int = 10, count: Int = 30) -> ArraySlice<KLineCandle> {
        let arr = (0..<count).map { offset in
            let i = startIndex + offset
            return makeCandle(index: i, open: 15.0, high: 20.0 + Double(offset % 3),
                              low: 12.0 - Double(offset % 2), close: 17.0)
        }
        return arr[...] // Synthetic slice starting at offset 0 while startIndex == 10
    }

    private static func makeDrawing(toolType: DrawingToolType, anchors: [DrawingAnchor],
                                    lineSubType: LineSubType = .segment,
                                    locked: Bool = false,
                                    textForm: TextForm = .borderTransparent,
                                    tailAnchor: DrawingAnchor? = nil) -> DrawingObject {
        DrawingObject(
            id: "draw-1",
            toolType: toolType,
            anchors: anchors,
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .daily,
            lineSubType: lineSubType,
            lineStyle: .solid,
            thickness: 2,
            colorToken: .blue,
            labelMode: .show,
            locked: locked,
            text: textForm == .plain ? "" : "note",
            fontSize: 12,
            textColorToken: .blue,
            textForm: textForm,
            tailAnchor: tailAnchor
        )
    }

    // MARK: - Vertical 5pt quantization

    @Test("垂直量化：0/死区/5pt步进/非有限输入")
    func verticalQuantizationSteps() {
        #expect(DrawingDragSnap.quantizeVerticalTranslation(0) == 0)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(2.49) == 0)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(-2.49) == 0)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(2.5) == 5)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(-2.5) == -5)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(7.4) == 5)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(7.6) == 10)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(.nan) == 0)
        #expect(DrawingDragSnap.quantizeVerticalTranslation(.infinity) == 0)
    }

    // MARK: - Stateless H/L snap

    @Test("H/L 磁吸命中、脱吸后再吸、不吸 open/close、合成切片 startIndex 偏移与徽章文案")
    func highLowSnapRadiusAndBadge() {
        let m = Self.mapper()
        let c15 = makeCandle(index: 15, open: 16.0, high: 21.0, low: 13.0, close: 15.5)
        let candles = [
            makeCandle(index: 14, open: 15.0, high: 19.0, low: 11.0, close: 16.0),
            c15,
            makeCandle(index: 16, open: 17.0, high: 22.0, low: 14.0, close: 18.0)
        ][...]
        let startIdx = 14
        let cx = m.indexToX(15)
        let cyHigh = m.priceToY(21.0)
        let cyOpen = m.priceToY(16.0)

        // Within 12pt of candle 15 high -> hits high and formats badge
        let hit = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: cx + 6.0, y: cyHigh + 8.0), // dist = 10 <= 12
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(hit == DrawingSnapMatch(candleIndex: 15, kind: .high, price: 21.0))
        #expect(hit?.badgeText == "吸附 H 21.00")

        // Moving past 12pt releases cleanly; returning <= 12pt re-snaps
        let miss = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: cx + 9.0, y: cyHigh + 9.0), // hypot = 12.73 > 12
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(miss == nil)
        let rehit = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: cx, y: cyHigh - 12.0), // exact 12pt boundary
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(rehit == DrawingSnapMatch(candleIndex: 15, kind: .high, price: 21.0))

        // Point directly on open (far from both high 21 and low 13) must NOT snap to open/close
        let openMiss = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: cx, y: cyOpen),
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(openMiss == nil)
    }

    @Test("H/L 磁吸确定性破平局：等距先取低 candleIndex，同柱等距 .high 优先于 .low")
    func deterministicTieBreak() {
        let m = Self.mapper(candleStep: 10, pixelShift: 0, startIndex: 0, visibleCount: 10,
                            frame: CGRect(x: 0, y: 0, width: 100, height: 200),
                            priceMin: 10.0, priceMax: 20.0, displayScale: 2.0)
        // Candle 2: high 15, low 15 -> high wins at exact same price
        let flatCandle = [makeCandle(index: 2, open: 15, high: 15, low: 15, close: 15)][...]
        let sameBar = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: m.indexToX(2), y: m.priceToY(15.0)),
            visibleCandles: flatCandle,
            startIndex: 2,
            mapper: m
        )
        #expect(sameBar?.kind == .high)

        // Candles 1 and 3 equidistant in X around x = 20, same high price 18.0 -> index 1 wins
        let symmetric = [
            makeCandle(index: 1, high: 18.0, low: 11.0),
            makeCandle(index: 3, high: 18.0, low: 11.0)
        ]
        // Pass candle 1 at startIndex 1 and candle 3 at index 2? No, place candle 1 and 2 with equidistant setup:
        // At index 1 (x=10) and index 2 (x=20), midX = 15 (dist=5 each). Both high=18 -> index 1 wins.
        let pair = [
            makeCandle(index: 1, high: 18.0, low: 11.0),
            makeCandle(index: 2, high: 18.0, low: 11.0)
        ][...]
        let crossBar = DrawingDragSnap.nearestHighLowSnap(
            targetPoint: CGPoint(x: 15.0, y: m.priceToY(18.0)),
            visibleCandles: pair,
            startIndex: 1,
            mapper: m
        )
        #expect(crossBar == DrawingSnapMatch(candleIndex: 1, kind: .high, price: 18.0))
        _ = symmetric
    }

    @Test("H/L 磁吸防御边界：空切片、非有限坐标、无效阈值、零画布返回 nil")
    func snapFailClosedBounds() {
        let m = Self.mapper()
        let candles = sampleCandles()
        #expect(DrawingDragSnap.nearestHighLowSnap(targetPoint: CGPoint(x: 100, y: 100), visibleCandles: candles[..<candles.startIndex], startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestHighLowSnap(targetPoint: CGPoint(x: CGFloat.nan, y: 100), visibleCandles: candles, startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestHighLowSnap(targetPoint: CGPoint(x: 100, y: CGFloat.infinity), visibleCandles: candles, startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestHighLowSnap(targetPoint: CGPoint(x: 100, y: 100), visibleCandles: candles, startIndex: 10, mapper: m, thresholdPt: 0) == nil)

        let zeroMapper = Self.mapper(frame: CGRect(x: 0, y: 0, width: 0, height: 300))
        #expect(DrawingDragSnap.nearestHighLowSnap(targetPoint: CGPoint(x: 0, y: 100), visibleCandles: candles, startIndex: 10, mapper: zeroMapper) == nil)
    }

    // MARK: - resolvePayload across modes & D134d / D137

    @Test("纯横拖 translation.y == 0 即使开启磁吸且邻近 H/L 也保持 price 逐位不变（D134d）")
    func pureHorizontalDragPreservesBitwisePriceDespiteNearbySnap() {
        let m = Self.mapper()
        let precisePrice = 20.123456
        let c15 = makeCandle(index: 15, open: 16, high: 20.15, low: 12, close: 17)
        let candles = [makeCandle(index: 14), c15, makeCandle(index: 16)][...]
        let base = DrawingAnchor(period: .daily, candleIndex: 14, price: precisePrice)
        let end = DrawingAnchor(period: .daily, candleIndex: 20, price: 14.0)
        let drawing = Self.makeDrawing(toolType: .trend, anchors: [base, end])
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: drawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(14), y: m.priceToY(precisePrice)),
            mode: .singleAnchor
        )

        let resolved = DrawingNodeDrag.resolvePayload(
            drawing: drawing,
            owner: owner,
            translation: CGPoint(x: 10.0, y: 0), // horizontal shift onto candle 15 whose high is <1pt away
            mapper: m,
            tool: TrendLineTool(),
            visibleCandles: candles,
            startIndex: 14,
            snapEnabled: true
        )
        #expect(resolved?.snapMatch == nil)
        if case .single(let next)? = resolved?.payload {
            #expect(next.candleIndex == 15)
            #expect(next.price == precisePrice) // bitwise untouched!
        } else {
            Issue.record("Expected .single payload")
        }
    }

    @Test("垂直 5pt 量化：死区不动，跨格按 5pt 线性步进，无往返漂移")
    func verticalQuantizedStepIsLinearWithoutRoundtripDrift() {
        let m = Self.mapper()
        let candles = sampleCandles()
        let basePrice = 16.234567
        let base = DrawingAnchor(period: .daily, candleIndex: 15, price: basePrice)
        let end = DrawingAnchor(period: .daily, candleIndex: 22, price: 14.0)
        let drawing = Self.makeDrawing(toolType: .trend, anchors: [base, end])
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: drawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(15), y: m.priceToY(basePrice)),
            mode: .singleAnchor
        )

        // Dead zone |dy| < 2.5 -> bitwise unchanged price
        let dead = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 0, y: -1.8),
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: false
        )
        if case .single(let aDead)? = dead?.payload {
            #expect(aDead.price == basePrice)
        } else {
            Issue.record("Expected .single payload in dead zone")
        }

        // Cross 5pt step at dy = -6.0 -> quantized to -5.0
        let step5 = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 0, y: -6.0),
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: false
        )
        let expectedDelta = DrawingNodeDrag.anchorDelta(translation: CGPoint(x: 0, y: -5.0), mapper: m)!.price
        if case .single(let a5)? = step5?.payload {
            #expect(a5.price == basePrice + expectedDelta)
        } else {
            Issue.record("Expected .single payload for 5pt step")
        }
    }

    @Test(".horizontal 工具只吸价格且 focalIndex 随 grabPoint；节点出界时受 D137 兜底")
    func horizontalSnapPriceOnlyAndD137Fallback() {
        let m = Self.mapper()
        let candles = [
            makeCandle(index: 15, high: 21.0, low: 12.0),
            makeCandle(index: 16, high: 20.0, low: 12.0),
            makeCandle(index: 17, high: 20.0, low: 12.0),
            makeCandle(index: 18, high: 22.0, low: 13.0)
        ][...]
        let anchor = DrawingAnchor(period: .daily, candleIndex: 15, price: 20.6)
        let drawing = Self.makeDrawing(toolType: .horizontal, anchors: [anchor], lineSubType: .straight)
        // Grab near candle 18 horizontally even though anchor.candleIndex == 15
        let grabX = m.indexToX(18)
        let grabY = m.priceToY(20.6)
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: drawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: grabX, y: grabY),
            mode: .singleAnchor
        )
        // Move vertically toward candle 18's high (y = priceToY(22.0)) while grabbing at candle 18's x
        let targetY = m.priceToY(22.0)
        let dy = targetY - grabY
        let resolved = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 0, y: dy),
            mapper: m, tool: HorizontalLineTool(),
            visibleCandles: candles, startIndex: 15, snapEnabled: true
        )
        #expect(resolved?.snapMatch == DrawingSnapMatch(candleIndex: 18, kind: .high, price: 22.0))
        if case .single(let next)? = resolved?.payload {
            #expect(next.price == 22.0)
            #expect(next.candleIndex == 15) // anchorDelta.index == 0 -> preserves candleIndex
        } else {
            Issue.record("Expected .single payload for horizontal snap")
        }
        #expect(resolved?.loupeFocus?.focalCandleIndex == 18.0)
        #expect(resolved?.loupeFocus?.focalPrice == 22.0)
    }

    @Test(".timeRulerHorizontal 5pt 量化 + H/L 磁吸（拒与另一端同柱）+ 焦点锁定移动端点与同步价位")
    func timeRulerQuantizeSnapAndFocalPoint() {
        let m = Self.mapper()
        let candles = [
            makeCandle(index: 15, high: 21.0, low: 12.0),
            makeCandle(index: 16, high: 20.0, low: 12.0),
            makeCandle(index: 17, high: 22.5, low: 13.0)
        ][...]
        let a0 = DrawingAnchor(period: .daily, candleIndex: 15, price: 18.0)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 16, price: 18.0)
        let drawing = Self.makeDrawing(toolType: .timeRuler, anchors: [a0, a1])
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: drawing.id, anchorIndex: 1,
            grabPoint: CGPoint(x: m.indexToX(16), y: m.priceToY(18.0)),
            mode: .timeRulerHorizontal
        )
        let dyToHigh17 = m.priceToY(22.5) - m.priceToY(18.0)
        let dxTo17 = m.indexToX(17) - m.indexToX(16)
        let snapped = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: dxTo17, y: dyToHigh17),
            mapper: m, tool: TimeRulerTool(),
            visibleCandles: candles, startIndex: 15, snapEnabled: true
        )
        #expect(snapped?.snapMatch == DrawingSnapMatch(candleIndex: 17, kind: .high, price: 22.5))
        if case .all(let anchors)? = snapped?.payload {
            #expect(anchors[0].candleIndex == 15)
            #expect(anchors[1].candleIndex == 17)
            #expect(anchors[0].price == 22.5)
            #expect(anchors[1].price == 22.5)
        } else {
            Issue.record("Expected .all payload for timeRuler")
        }
        #expect(snapped?.loupeFocus?.focalCandleIndex == 17.0)
        #expect(snapped?.loupeFocus?.focalPrice == 22.5)
    }

    @Test("全工具放大镜边界：9 节点工具 & .cycle 触发；.fib & .textTranslate 不触发；translation == .zero 合法聚焦")
    func triggerMatrixAllTools() {
        let m = Self.mapper()
        let candles = sampleCandles()
        let a0 = DrawingAnchor(period: .daily, candleIndex: 15, price: 18.0)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 20, price: 14.0)
        let a2 = DrawingAnchor(period: .daily, candleIndex: 24, price: 19.0)

        // 1. .textTail triggers loupe & snap
        let tailCandle = makeCandle(index: 16, high: 21.5, low: 12.0)
        let textDrawing = Self.makeDrawing(toolType: .text, anchors: [a0], textForm: .borderTransparent,
                                           tailAnchor: DrawingAnchor(period: .daily, candleIndex: 16, price: 18.0))
        let tailOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: textDrawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(16), y: m.priceToY(18.0)),
            mode: .textTail
        )
        let dyTail = m.priceToY(21.5) - m.priceToY(18.0)
        let textTailRes = DrawingNodeDrag.resolvePayload(
            drawing: textDrawing, owner: tailOwner,
            translation: CGPoint(x: 0, y: dyTail),
            mapper: m, tool: TextTool(),
            visibleCandles: [tailCandle][...], startIndex: 16, snapEnabled: true
        )
        #expect(textTailRes?.loupeFocus != nil)
        #expect(textTailRes?.snapMatch == DrawingSnapMatch(candleIndex: 16, kind: .high, price: 21.5))

        // 2. .textTranslate does NOT trigger loupe or snap
        let bodyOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: textDrawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(15), y: m.priceToY(18.0)),
            mode: .textTranslate
        )
        let bodyRes = DrawingNodeDrag.resolvePayload(
            drawing: textDrawing, owner: bodyOwner,
            translation: CGPoint(x: 10, y: -12),
            mapper: m, tool: TextTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true
        )
        #expect(bodyRes?.snapMatch == nil)
        #expect(bodyRes?.loupeFocus == nil)

        // 3. .cycle triggers loupe & horizontal quantization only (no H/L snap)
        let cycleDrawing = Self.makeDrawing(toolType: .cycle, anchors: [a0, a1])
        let cycleOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: cycleDrawing.id, anchorIndex: 1,
            grabPoint: CGPoint(x: m.indexToX(20), y: m.priceToY(16.0)),
            mode: .cycleSpacing
        )
        let cycleRes = DrawingNodeDrag.resolvePayload(
            drawing: cycleDrawing, owner: cycleOwner,
            translation: CGPoint(x: 20, y: -10),
            mapper: m, tool: CycleLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true
        )
        #expect(cycleRes?.snapMatch == nil)
        #expect(cycleRes?.quantizedCandleDelta == 2)
        #expect(cycleRes?.loupeFocus?.showCycleVerticalGuide == true)
        #expect(cycleRes?.loupeFocus?.focalPrice == 17.5) // (10 + 25) * 0.5

        // 4. .fib NEVER triggers loupe or snap
        let fibDrawing = Self.makeDrawing(toolType: .fib, anchors: [a0])
        let fibOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: fibDrawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(15), y: m.priceToY(16.0)),
            mode: .translateAll
        )
        let fibRes = DrawingNodeDrag.resolvePayload(
            drawing: fibDrawing, owner: fibOwner,
            translation: CGPoint(x: 20, y: -10),
            mapper: m, tool: FibonacciTimeTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true
        )
        #expect(fibRes?.snapMatch == nil)
        #expect(fibRes?.quantizedCandleDelta == nil)
        #expect(fibRes?.loupeFocus == nil)

        // 5. Remaining singleAnchor tools trigger loupe on translation == .zero
        let multi = Self.makeDrawing(toolType: .wave, anchors: [a0, a1, a2])
        let waveOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: multi.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(15), y: m.priceToY(18.0)),
            mode: .singleAnchor
        )
        let waveZero = DrawingNodeDrag.resolvePayload(
            drawing: multi, owner: waveOwner,
            translation: .zero, mapper: m, tool: WaveRulerTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true
        )
        #expect(waveZero?.snapMatch == nil)
        #expect(waveZero?.loupeFocus?.focalCandleIndex == 15.0)
        #expect(waveZero?.loupeFocus?.focalPrice == 18.0)
    }
}
