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

    // MARK: - Vertical deadzone (1.5pt) & continuous smooth follow

    @Test("垂直微死区 1.5pt 与连续线性跟随 / 非有限输入")
    func smoothedVerticalTranslationDeadZoneAndContinuousFollow() {
        #expect(DrawingDragSnap.verticalDeadZonePt == 1.5)
        #expect(DrawingDragSnap.smoothedVerticalTranslation(0) == 0)
        #expect(DrawingDragSnap.smoothedVerticalTranslation(1.5) == 0)
        #expect(DrawingDragSnap.smoothedVerticalTranslation(-1.5) == 0)
        #expect(abs(DrawingDragSnap.smoothedVerticalTranslation(1.51) - 0.01) < 1e-6)
        #expect(abs(DrawingDragSnap.smoothedVerticalTranslation(-1.51) + 0.01) < 1e-6)
        #expect(abs(DrawingDragSnap.smoothedVerticalTranslation(10.0) - 8.5) < 1e-6)
        #expect(abs(DrawingDragSnap.smoothedVerticalTranslation(-10.0) + 8.5) < 1e-6)
        #expect(DrawingDragSnap.smoothedVerticalTranslation(.nan) == 0)
        #expect(DrawingDragSnap.smoothedVerticalTranslation(.infinity) == 0)
    }

    @Test("放大镜倍率归一化与 DrawingSnapTargets 组合语义")
    func magnificationNormalizationAndSnapTargets() {
        #expect(DrawingDragSnap.defaultLoupeMagnification == 2.2)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(.nan) == 2.2)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(.infinity) == 2.2)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(0) == 1.5)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(1.49) == 1.5)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(3.51) == 3.5)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(2.24) == 2.2)
        #expect(DrawingDragSnap.normalizedLoupeMagnification(2.26) == 2.3)

        var targets = DrawingSnapTargets.all
        #expect(targets.compactTag == "HLOC")
        #expect(!targets.isEmpty)
        targets.set(.low, enabled: false)
        targets.set(.open, enabled: false)
        #expect(targets.compactTag == "HC")
        #expect(targets.contains(.high))
        #expect(!targets.contains(.low))
        #expect(DrawingSnapTargets.none.isEmpty)
        #expect(DrawingSnapTargets.none.compactTag == "")
    }

    // MARK: - Stateless OHLC snap

    @Test("OHLC 磁吸按独立开关命中 H/L/O/C、脱吸后再吸、四项全关不吸与徽章文案")
    func ohlcSnapEnabledTargetsAndBadges() {
        let m = Self.mapper()
        let c15 = makeCandle(index: 15, open: 16.0, high: 21.0, low: 13.0, close: 18.5)
        let candles = [
            makeCandle(index: 14, open: 15.0, high: 19.0, low: 11.0, close: 16.0),
            c15,
            makeCandle(index: 16, open: 17.0, high: 22.0, low: 14.0, close: 18.0)
        ][...]
        let startIdx = 14
        let cx = m.indexToX(15)
        let cyHigh = m.priceToY(21.0)
        let cyOpen = m.priceToY(16.0)
        let cyClose = m.priceToY(18.5)
        let cyLow = m.priceToY(13.0)

        // Within 12pt of candle 15 high -> hits high and formats badge
        let hit = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx + 6.0, y: cyHigh + 8.0), // dist = 10 <= 12
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(hit == DrawingSnapMatch(candleIndex: 15, kind: .high, price: 21.0))
        #expect(hit?.badgeText == "吸附 H 21.00")

        // Moving past 12pt releases cleanly; returning <= 12pt re-snaps
        let miss = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx + 9.0, y: cyHigh + 9.0), // hypot = 12.73 > 12
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(miss == nil)
        let rehit = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx, y: cyHigh - 12.0), // exact 12pt boundary
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m
        )
        #expect(rehit == DrawingSnapMatch(candleIndex: 15, kind: .high, price: 21.0))

        // Open and Close snap when enabled
        let openHit = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx, y: cyOpen),
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m,
            targets: .all
        )
        #expect(openHit == DrawingSnapMatch(candleIndex: 15, kind: .open, price: 16.0))
        #expect(openHit?.badgeText == "吸附 O 16.00")

        let closeHit = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx, y: cyClose),
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m,
            targets: DrawingSnapTargets(high: false, low: false, open: false, close: true)
        )
        #expect(closeHit == DrawingSnapMatch(candleIndex: 15, kind: .close, price: 18.5))
        #expect(closeHit?.badgeText == "吸附 C 18.50")

        // Low skipped when low == false, none skips everything
        let lowMasked = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx, y: cyLow),
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m,
            targets: DrawingSnapTargets(high: true, low: false, open: false, close: false)
        )
        #expect(lowMasked == nil)
        #expect(DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: cx, y: cyHigh),
            visibleCandles: candles,
            startIndex: startIdx,
            mapper: m,
            targets: .none
        ) == nil)
    }

    @Test("OHLC 磁吸确定性破平局：等距先取低 candleIndex，同柱等距严格遵循 H > L > C > O")
    func deterministicTieBreak() {
        let m = Self.mapper(candleStep: 10, pixelShift: 0, startIndex: 0, visibleCount: 10,
                            frame: CGRect(x: 0, y: 0, width: 100, height: 200),
                            priceMin: 10.0, priceMax: 20.0, displayScale: 2.0)
        // Flat doji candle: H == L == C == O == 15.0
        let flatCandle = [makeCandle(index: 2, open: 15, high: 15, low: 15, close: 15)][...]
        let pt = CGPoint(x: m.indexToX(2), y: m.priceToY(15.0))

        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: pt, visibleCandles: flatCandle, startIndex: 2, mapper: m, targets: .all)?.kind == .high)
        #expect(DrawingDragSnap.nearestPriceSnap(
            targetPoint: pt, visibleCandles: flatCandle, startIndex: 2, mapper: m,
            targets: DrawingSnapTargets(high: false, low: true, open: true, close: true)
        )?.kind == .low)
        #expect(DrawingDragSnap.nearestPriceSnap(
            targetPoint: pt, visibleCandles: flatCandle, startIndex: 2, mapper: m,
            targets: DrawingSnapTargets(high: false, low: false, open: true, close: true)
        )?.kind == .close)
        #expect(DrawingDragSnap.nearestPriceSnap(
            targetPoint: pt, visibleCandles: flatCandle, startIndex: 2, mapper: m,
            targets: DrawingSnapTargets(high: false, low: false, open: true, close: false)
        )?.kind == .open)

        // At index 1 (x=10) and index 2 (x=20), midX = 15 (dist=5 each). Both high=18 -> index 1 wins.
        let pair = [
            makeCandle(index: 1, high: 18.0, low: 11.0),
            makeCandle(index: 2, high: 18.0, low: 11.0)
        ][...]
        let crossBar = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: 15.0, y: m.priceToY(18.0)),
            visibleCandles: pair,
            startIndex: 1,
            mapper: m
        )
        #expect(crossBar == DrawingSnapMatch(candleIndex: 1, kind: .high, price: 18.0))
    }

    @Test("OHLC 磁吸防御边界：空切片、非有限坐标、无效阈值、零画布返回 nil")
    func snapFailClosedBounds() {
        let m = Self.mapper()
        let candles = sampleCandles()
        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: CGPoint(x: 100, y: 100), visibleCandles: candles[..<candles.startIndex], startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: CGPoint(x: CGFloat.nan, y: 100), visibleCandles: candles, startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: CGPoint(x: 100, y: CGFloat.infinity), visibleCandles: candles, startIndex: 10, mapper: m) == nil)
        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: CGPoint(x: 100, y: 100), visibleCandles: candles, startIndex: 10, mapper: m, thresholdPt: 0) == nil)

        let zeroMapper = Self.mapper(frame: CGRect(x: 0, y: 0, width: 0, height: 300))
        #expect(DrawingDragSnap.nearestPriceSnap(targetPoint: CGPoint(x: 0, y: 100), visibleCandles: candles, startIndex: 10, mapper: zeroMapper) == nil)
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

    @Test("垂直 1.5pt 微死区 + 连续线性跟随，死区逐位不动，越过死区无跳格且无往返漂移（D134d）")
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

        // Zero translation -> exact original anchor & clean D134d
        let zero = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: .zero,
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true, snapTargets: .all
        )
        if case .single(let aZero)? = zero?.payload {
            #expect(aZero.price == basePrice)
            #expect(aZero.candleIndex == 15)
        } else {
            Issue.record("Expected .single payload at zero translation")
        }

        // Micro dead zone |dy| <= 1.5 -> bitwise unchanged price & no snap
        let dead = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 0, y: -1.5),
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true, snapTargets: .all
        )
        #expect(dead?.snapMatch == nil)
        if case .single(let aDead)? = dead?.payload {
            #expect(aDead.price == basePrice)
        } else {
            Issue.record("Expected .single payload in dead zone")
        }

        // Smooth continuous follow beyond 1.5pt: dy = -6.0 -> effectiveY = -4.5
        let smooth = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 4.0, y: -6.0),
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: false
        )
        let expectedDelta = DrawingNodeDrag.anchorDelta(translation: CGPoint(x: 4.0, y: -4.5), mapper: m)!.price
        if case .single(let aSmooth)? = smooth?.payload {
            #expect(aSmooth.price == basePrice + expectedDelta)
            #expect(aSmooth.candleIndex == 15) // anchor quantized horizontally (D137)
        } else {
            Issue.record("Expected .single payload for smooth step")
        }
        // Unsnapped loupe focus follows horizontally in continuous floating point: 15.0 + 4/10 = 15.4
        #expect(abs((smooth?.loupeFocus?.focalCandleIndex ?? 0) - 15.4) < 1e-6)
    }

    @Test("snapEnabled == true 但 snapTargets == .none 时不触发吸附，且局内不改变 snapEnabled")
    func emptyTargetsPreventsSnapWhenMasterOn() {
        let m = Self.mapper()
        let c15 = makeCandle(index: 15, open: 16.0, high: 21.0, low: 13.0, close: 15.5)
        let candles = [makeCandle(index: 14), c15, makeCandle(index: 16)][...]
        let base = DrawingAnchor(period: .daily, candleIndex: 15, price: 20.5)
        let end = DrawingAnchor(period: .daily, candleIndex: 20, price: 14.0)
        let drawing = Self.makeDrawing(toolType: .trend, anchors: [base, end])
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: drawing.id, anchorIndex: 0,
            grabPoint: CGPoint(x: m.indexToX(15), y: m.priceToY(20.5)),
            mode: .singleAnchor
        )
        let dy = m.priceToY(21.0) - m.priceToY(20.5) // likely > 1.5pt? Wait span 15 over 300 -> 1pt = 0.05 price, 0.5 price = 10pt
        let resolved = DrawingNodeDrag.resolvePayload(
            drawing: drawing, owner: owner,
            translation: CGPoint(x: 0, y: dy),
            mapper: m, tool: TrendLineTool(),
            visibleCandles: candles, startIndex: 14,
            snapEnabled: true, snapTargets: .none
        )
        #expect(resolved?.snapMatch == nil)
    }

    @Test("密集 K 线自适应横向吸附半径：4.3pt 密度只吸邻近 K 线，宽间距放宽至 12pt，磁吸期间镜头仍保持连续跟手")
    func denseCandleAdaptiveHorizontalRadiusAndContinuousCamera() {
        #expect(DrawingDragSnap.effectiveHorizontalSnapRadius(candleStep: 4.3) == 5.0)
        #expect(abs(DrawingDragSnap.effectiveHorizontalSnapRadius(candleStep: 12.0) - 7.8) < 1e-6)
        #expect(DrawingDragSnap.effectiveHorizontalSnapRadius(candleStep: 24.0) == 12.0)
        #expect(DrawingDragSnap.effectiveHorizontalSnapRadius(candleStep: 0) == 0)

        let denseMapper = Self.mapper(
            candleStep: 4.3, pixelShift: 0, startIndex: 0, visibleCount: 80,
            frame: CGRect(x: 0, y: 0, width: 350, height: 225),
            priceMin: 10.0, priceMax: 25.0, displayScale: 2.0
        )
        let candles = [
            makeCandle(index: 12, open: 15, high: 20.0, low: 12, close: 16)
        ][...]
        // At dense 4.3pt spacing, dx = 6.0pt misses (> 5.0pt horizontal threshold, though < 12pt vertical circle)
        let denseMiss = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: denseMapper.indexToX(12) - 6.0, y: denseMapper.priceToY(20.0)),
            visibleCandles: candles, startIndex: 12, mapper: denseMapper
        )
        #expect(denseMiss == nil)
        // Within 5.0pt (dx = 4.5pt) -> hits index 12 cleanly
        let denseHit = DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: denseMapper.indexToX(12) - 4.5, y: denseMapper.priceToY(20.0)),
            visibleCandles: candles, startIndex: 12, mapper: denseMapper
        )
        #expect(denseHit == DrawingSnapMatch(candleIndex: 12, kind: .high, price: 20.0))

        // On wide chart (candleStep = 24), dx = 10pt <= 12pt still hits
        let wideMapper = Self.mapper(
            candleStep: 24.0, pixelShift: 0, startIndex: 10, visibleCount: 14,
            frame: CGRect(x: 0, y: 0, width: 350, height: 225),
            priceMin: 10.0, priceMax: 25.0, displayScale: 2.0
        )
        let wideCandles = [makeCandle(index: 12, open: 15, high: 20.0, low: 12, close: 16)][...]
        #expect(DrawingDragSnap.nearestPriceSnap(
            targetPoint: CGPoint(x: wideMapper.indexToX(12) - 10.0, y: wideMapper.priceToY(20.0)),
            visibleCandles: wideCandles, startIndex: 12, mapper: wideMapper
        )?.candleIndex == 12)

        // When snapped, payload snaps to exact candle/price while loupeFocus camera stays continuously on finger
        let base = DrawingAnchor(period: .daily, candleIndex: 12, price: 18.0)
        let other = DrawingAnchor(period: .daily, candleIndex: 20, price: 14.0)
        let trend = Self.makeDrawing(toolType: .trend, anchors: [base, other])
        let baseX = denseMapper.indexToX(12)
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: trend.id, anchorIndex: 0,
            grabPoint: CGPoint(x: baseX, y: denseMapper.priceToY(18.0)),
            mode: .singleAnchor
        )
        let dy = denseMapper.priceToY(20.0) - denseMapper.priceToY(18.0) - 2.0 // slightly above snap price in screen Y
        let resolved = DrawingNodeDrag.resolvePayload(
            drawing: trend, owner: owner,
            translation: CGPoint(x: -1.8, y: dy), // dx = -1.8pt (< 5.0pt horizontal threshold)
            mapper: denseMapper, tool: TrendLineTool(),
            visibleCandles: wideCandles, startIndex: 12, snapEnabled: true, snapTargets: .all
        )
        #expect(resolved?.snapMatch == DrawingSnapMatch(candleIndex: 12, kind: .high, price: 20.0))
        if case .single(let snappedAnchor)? = resolved?.payload {
            #expect(snappedAnchor.candleIndex == 12)
            #expect(snappedAnchor.price == 20.0)
        } else {
            Issue.record("Expected snapped .single payload")
        }
        // Camera focalCandleIndex follows finger continuously (not hard-jumped to 12.0), and focalPrice != 20.0
        let expectedFocalIndex = Double((baseX - 1.8) / 4.3)
        #expect(abs((resolved?.loupeFocus?.focalCandleIndex ?? 0) - expectedFocalIndex) < 1e-6)
        #expect((resolved?.loupeFocus?.focalPrice ?? 20.0) != 20.0)
    }

    @Test(".horizontal 工具只吸价格且 focalIndex 随 grabPoint；镜头跟随连续价位、节点落到吸附价；D137 兜底")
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
        let smoothedY = DrawingDragSnap.smoothedVerticalTranslation(dy)
        let continuousPrice = 20.6 + DrawingNodeDrag.anchorDelta(translation: CGPoint(x: 0, y: smoothedY), mapper: m)!.price
        #expect(abs((resolved?.loupeFocus?.focalCandleIndex ?? 0) - 18.0) < 1e-6)
        #expect(abs((resolved?.loupeFocus?.focalPrice ?? 0) - continuousPrice) < 1e-9)
    }

    @Test(".timeRulerHorizontal 连续跟随 + H/L 磁吸（拒与另一端同柱）+ 焦点连续跟手、节点同步吸附价位")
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
        let smoothedY = DrawingDragSnap.smoothedVerticalTranslation(dyToHigh17)
        let continuousPrice = 18.0 + DrawingNodeDrag.anchorDelta(translation: CGPoint(x: dxTo17, y: smoothedY), mapper: m)!.price
        #expect(abs((snapped?.loupeFocus?.focalCandleIndex ?? 0) - 17.0) < 1e-6)
        #expect(abs((snapped?.loupeFocus?.focalPrice ?? 0) - continuousPrice) < 1e-9)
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

        // 3. .cycle triggers loupe & continuous horizontal focal tracking (no OHLC snap)
        let cycleDrawing = Self.makeDrawing(toolType: .cycle, anchors: [a0, a1])
        let cycleOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: cycleDrawing.id, anchorIndex: 1,
            grabPoint: CGPoint(x: m.indexToX(20), y: m.priceToY(16.0)),
            mode: .cycleSpacing
        )
        let cycleRes = DrawingNodeDrag.resolvePayload(
            drawing: cycleDrawing, owner: cycleOwner,
            translation: CGPoint(x: 16, y: -10),
            mapper: m, tool: CycleLineTool(),
            visibleCandles: candles, startIndex: 10, snapEnabled: true
        )
        #expect(cycleRes?.snapMatch == nil)
        #expect(cycleRes?.quantizedCandleDelta == 2)
        #expect(abs((cycleRes?.loupeFocus?.focalCandleIndex ?? 0) - 21.6) < 1e-6)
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

    @Test("A1 Task 3：resolvePendingPayload 联动 P4.1 1.5pt 死区、OHLC 磁吸且不继承 .horizontal grabPoint 分支")
    func resolvePendingPayloadDeadzoneSnapAndNoHorizontalFork() {
        let m = Self.mapper()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 15, price: 18.0)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 20, price: 19.0)
        let snapCandle = KLineCandle(
            period: .m60, datetime: 16 * 3600,
            open: 18.5, high: 21.5, low: 17.5, close: 19.5,
            volume: 1000, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 16, endGlobalIndex: 16
        )

        // 1. 1.5pt 垂直死区内：压制磁吸，返回平滑原价格 + 连续 focalCandleIndex（基于 base.candleIndex 而非 grabPoint.x）
        let micro = DrawingNodeDrag.resolvePendingPayload(
            anchors: [a0], anchorIndex: 0,
            translation: CGPoint(x: 10, y: 1.0),
            mapper: m, visibleCandles: [snapCandle][...], startIndex: 16, snapEnabled: true
        )
        #expect(micro?.snapMatch == nil)
        #expect(micro?.payload == .polylineDraft(original: a0, current: DrawingAnchor(period: .m60, candleIndex: 16, price: 18.0)))
        #expect(abs((micro?.loupeFocus?.focalCandleIndex ?? 0) - 16.0) < 1e-6)

        // 2. 较大纵向位移且 snapEnabled == true：磁吸至 16 号 K 线 high = 21.5
        let dyHigh = m.priceToY(21.5) - m.priceToY(18.0)
        let dxOneBar = m.indexToX(16) - m.indexToX(15)
        let snapped = DrawingNodeDrag.resolvePendingPayload(
            anchors: [a0, a1], anchorIndex: 0,
            translation: CGPoint(x: dxOneBar, y: dyHigh),
            mapper: m, visibleCandles: [snapCandle][...], startIndex: 16, snapEnabled: true
        )
        #expect(snapped?.snapMatch == DrawingSnapMatch(candleIndex: 16, kind: .high, price: 21.5))
        let expectedSnapped = DrawingAnchor(period: .m60, candleIndex: 16, price: 21.5)
        #expect(snapped?.payload == .polylineDraft(original: a0, current: expectedSnapped))
        #expect(snapped?.loupeFocus?.draggingNodeIndex == 0)
    }
}
