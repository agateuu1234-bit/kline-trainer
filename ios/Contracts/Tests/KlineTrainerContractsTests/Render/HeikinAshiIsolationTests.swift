import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("Heikin-Ashi 公式精度、缓存与严格隔离")
struct HeikinAshiIsolationTests {

    private static func makeCandle(
        index: Int,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Int64 = 1000
    ) -> KLineCandle {
        KLineCandle(
            period: .daily,
            datetime: Int64(1_770_000_000 + index * 86_400),
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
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

    @Test("Heikin-Ashi 递推公式精度与视口滚动不漂移")
    func heikinAshiPrecisionAndScrollInvariance() {
        let raw = [
            Self.makeCandle(index: 0, open: 10.0, high: 12.0, low: 9.0, close: 11.0),
            Self.makeCandle(index: 1, open: 11.0, high: 13.0, low: 10.5, close: 12.5),
            Self.makeCandle(index: 2, open: 12.5, high: 13.2, low: 11.8, close: 12.0)
        ]
        let ha = HeikinAshiTransform.candles(from: raw)
        #expect(ha.count == 3)

        // Bar 0: haClose = (10+12+9+11)/4 = 10.5, haOpen = (10+11)/2 = 10.5, haHigh = 12, haLow = 9
        #expect(abs(ha[0].close - 10.5) < 1e-12)
        #expect(abs(ha[0].open - 10.5) < 1e-12)
        #expect(abs(ha[0].high - 12.0) < 1e-12)
        #expect(abs(ha[0].low - 9.0) < 1e-12)

        // Bar 1: haClose = (11+13+10.5+12.5)/4 = 11.75, haOpen = (10.5+10.5)/2 = 10.5
        #expect(abs(ha[1].close - 11.75) < 1e-12)
        #expect(abs(ha[1].open - 10.5) < 1e-12)

        // Scroll invariance: slicing 1..<3 matches full[1..<3] and keeps startIndex == 1
        let sliced = HeikinAshiTransform.visibleSlice(from: raw[...], visibleRange: 1..<3)
        #expect(sliced.startIndex == 1)
        #expect(sliced.endIndex == 3)
        #expect(sliced[1] == ha[1])
        #expect(sliced[2] == ha[2])
    }

    @Test("Heikin-Ashi visibleSlice 支持非零 startIndex 切片与 partial tail 覆盖")
    func heikinAshiNonZeroStartSliceAndPartialOverride() {
        let base = (0..<7).map { idx in
            Self.makeCandle(
                index: idx,
                open: 10.0 + Double(idx) * 0.4,
                high: 11.2 + Double(idx) * 0.4,
                low: 9.6 + Double(idx) * 0.4,
                close: 10.5 + Double(idx) * 0.4
            )
        }
        let subSlice = base[2..<6]
        let overrideTail = Self.makeCandle(index: 5, open: 12.0, high: 14.0, low: 11.5, close: 13.8)
        var expectedInput = Array(subSlice)
        expectedInput[expectedInput.count - 1] = overrideTail
        let expectedHA = HeikinAshiTransform.candles(from: expectedInput)

        let sliced = HeikinAshiTransform.visibleSlice(
            from: subSlice,
            visibleRange: 3..<6,
            lastCandleOverride: overrideTail
        )
        #expect(sliced.startIndex == 3)
        #expect(sliced.endIndex == 6)
        #expect(sliced[3] == expectedHA[1])
        #expect(sliced[4] == expectedHA[2])
        #expect(sliced[5] == expectedHA[3])
    }

    @Test("HeikinAshiCache 增量推进、partial tail 局部隔离与复盘回退一致性")
    @MainActor
    func heikinAshiCacheIncrementalAndScrubConsistency() {
        let raw = (0..<8).map { idx in
            Self.makeCandle(
                index: idx,
                open: 20.0 + Double(idx) * 0.3,
                high: 21.0 + Double(idx) * 0.35,
                low: 19.5 + Double(idx) * 0.25,
                close: 20.6 + Double(idx) * (idx.isMultiple(of: 2) ? 0.4 : -0.15)
            )
        }
        let cache = HeikinAshiCache()
        let fullHA = HeikinAshiTransform.candles(from: raw)

        let step3 = cache.visibleSlice(
            for: .upper,
            period: .daily,
            candles: raw,
            currentIdx: 3,
            visibleRange: 1..<4
        )
        #expect(Array(step3) == Array(fullHA[1..<4]))

        // partial tail 在 currentIdx=6 且视口 1..<5 不含第 6 根时，不得污染已定格切片
        let partialTick6 = Self.makeCandle(index: 6, open: 25.0, high: 29.0, low: 24.0, close: 28.5)
        let offscreenView = cache.visibleSlice(
            for: .upper,
            period: .daily,
            candles: raw,
            currentIdx: 6,
            visibleRange: 1..<5,
            lastCandleOverride: partialTick6
        )
        #expect(Array(offscreenView) == Array(fullHA[1..<5]))

        // 视口包含 currentIdx=6 时实时反映 partial，并随后可无损回退到 currentIdx=2
        let liveView = cache.visibleSlice(
            for: .upper,
            period: .daily,
            candles: raw,
            currentIdx: 6,
            visibleRange: 4..<7,
            lastCandleOverride: partialTick6
        )
        var rawWithPartial = Array(raw[0...6])
        rawWithPartial[6] = partialTick6
        let expectedLive = HeikinAshiTransform.candles(from: rawWithPartial)
        #expect(liveView[6] == expectedLive[6])

        let scrubbed = cache.visibleSlice(
            for: .upper,
            period: .daily,
            candles: raw,
            currentIdx: 2,
            visibleRange: 0..<3
        )
        #expect(Array(scrubbed) == Array(fullHA[0..<3]))
    }

    @MainActor
    private static func makeIsolationEngine() -> TrainingEngine {
        func makeBar(_ p: Period, start: Int, end: Int, open: Double, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? end : start
            return KLineCandle(
                period: p, datetime: Int64(dtIdx) * 3600,
                open: open, high: max(open, close) + 0.4, low: min(open, close) - 0.3, close: close,
                volume: 1000, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: p == .m3 ? start : nil, endGlobalIndex: end
            )
        }
        let m3 = (0..<12).map { idx in
            let o = 10.0 + Double(idx) * 0.15
            return makeBar(.m3, start: idx, end: idx, open: o, close: o + 0.2)
        }
        let m60 = [
            makeBar(.m60, start: 0, end: 3, open: 10.0, close: 10.65),
            makeBar(.m60, start: 4, end: 7, open: 10.6, close: 11.25),
            makeBar(.m60, start: 8, end: 11, open: 11.2, close: 11.85)
        ]
        let daily = [makeBar(.daily, start: 0, end: 11, open: 10.0, close: 11.85)]
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let maxTick = 11
        return TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: maxTick),
            allCandles: [.m3: m3, .m60: m60, .daily: daily],
            maxTick: maxTick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m60
        )
    }

    @Test("Heikin-Ashi 隔离：撮合买/卖价与指标副图严格采用真实 OHLC")
    @MainActor
    func heikinAshiExecutionAndIndicatorIsolation() throws {
        let engine = Self.makeIsolationEngine()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        engine.candleGlyphStyle = .heikinAshi

        let rawTickCandles = try #require(engine.allCandles[.m3])
        let tick = engine.tick.globalTickIndex
        let rawClose = rawTickCandles[tick].close
        let haOfM3 = HeikinAshiTransform.candles(from: rawTickCandles)
        #expect(abs(engine.currentPrice - rawClose) < 1e-12)
        #expect(abs(haOfM3[tick].close - rawClose) > 1e-4)

        let buyResult = engine.buy(panel: .upper, shares: 100)
        guard case .success(let buyOp) = buyResult else {
            Issue.record("Expected buy to succeed with .heikinAshi visual style active, got: \(buyResult)")
            return
        }
        #expect(abs(buyOp.price - rawClose) < 1e-12)

        // buy 会自动推进 1 tick，紧接卖出验证卖出撮合价仍严格为新 tick 的真实 close
        let sellTick = engine.tick.globalTickIndex
        let rawSellClose = rawTickCandles[sellTick].close
        #expect(abs(haOfM3[sellTick].close - rawSellClose) > 1e-4)
        let sellResult = engine.sell(panel: .upper, shares: 100)
        guard case .success(let sellOp) = sellResult else {
            Issue.record("Expected sell to succeed with .heikinAshi visual style active, got: \(sellResult)")
            return
        }
        #expect(abs(sellOp.price - rawSellClose) < 1e-12)

        let bounds = CGRect(x: 0, y: 0, width: 640, height: 420)
        let rsHA = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        engine.candleGlyphStyle = .allSolid
        let rsSolid = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        engine.candleGlyphStyle = .heikinAshi

        #expect(rsHA.candleGlyphStyle == .heikinAshi)
        #expect(Array(rsHA.visibleCandles) == Array(rsSolid.visibleCandles))
        #expect(rsHA.mainOverlayData == rsSolid.mainOverlayData)
        #expect(rsHA.subCharts == rsSolid.subCharts)
    }

    @Test("Heikin-Ashi 隔离：十字光标读数、画线吸附与放大镜同步均保留真实 OHLC")
    @MainActor
    func heikinAshiCrosshairSnapAndLoupeIsolation() throws {
        let engine = TrainingEngine.preview()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        engine.candleGlyphStyle = .heikinAshi

        let bounds = CGRect(x: 0, y: 0, width: 640, height: 420)
        let rsHA = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        let visual = try #require(rsHA.visualCandles)
        #expect(visual.count == rsHA.visibleCandles.count)
        let firstIdx = rsHA.visibleCandles.startIndex
        #expect(rsHA.visibleCandles[firstIdx].close != visual[firstIdx].close)

        let sidebar = CrosshairSidebarContent.make(
            candle: rsHA.visibleCandles[firstIdx],
            previousClose: nil,
            cursorPrice: rsHA.visibleCandles[firstIdx].close,
            snappedX: 100,
            mainChartMidX: 320
        )
        #expect(sidebar.cursorPriceText == String(format: "%.2f", rsHA.visibleCandles[firstIdx].close))
        #expect(sidebar.rows.first(where: { $0.label == "收" })?.value == String(format: "%.2f", rsHA.visibleCandles[firstIdx].close))

        let mapper = CoordinateMapper(viewport: rsHA.viewport, displayScale: 2.0)
        let targetPt = CGPoint(x: mapper.indexToX(firstIdx), y: mapper.priceToY(rsHA.visibleCandles[firstIdx].high))
        let snap = DrawingDragSnap.nearestPriceSnap(
            targetPoint: targetPt,
            visibleCandles: rsHA.visibleCandles,
            startIndex: firstIdx,
            mapper: mapper,
            targets: .all
        )
        #expect(snap?.price == rsHA.visibleCandles[firstIdx].high)

        let loupeDrawing = DrawingObject(
            id: "HA-LOUPE", toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: firstIdx, price: rsHA.visibleCandles[firstIdx].high),
                DrawingAnchor(period: .m3, candleIndex: firstIdx + 1, price: rsHA.visibleCandles[firstIdx + 1].low)
            ],
            isExtended: false, panelPosition: 0, period: .m3
        )
        let loupeFocus = DrawingLoupeFocus(
            focalCandleIndex: Double(firstIdx), focalPrice: rsHA.visibleCandles[firstIdx].high, draggingNodeIndex: 0
        )
        let loupeState = DrawingLoupeLayout.buildState(
            sourcePanel: .upper,
            scheme: .dark,
            sourceViewport: rsHA.viewport,
            visibleCandles: rsHA.visibleCandles,
            baseDrawings: [loupeDrawing],
            draggingDrawing: loupeDrawing,
            anchorIndex: 0,
            resolved: ResolvedNodeDrag(payload: .single(loupeDrawing.anchors[0]), snapMatch: nil, loupeFocus: loupeFocus),
            displayScale: 2.0,
            candleGlyphStyle: rsHA.candleGlyphStyle,
            visualCandles: rsHA.visualCandles
        )
        #expect(loupeState?.candleGlyphStyle == CandleGlyphStyle.heikinAshi)
        #expect(Array(loupeState?.visibleCandles ?? []) == Array(rsHA.visibleCandles))
        #expect(Array(loupeState?.visualCandles ?? []) == Array(visual))
    }

    @Test("HeikinAshiCache 坏点全字段重置语义与同首根替换序列防误复用")
    @MainActor
    func heikinAshiCacheInvalidBarResetAndReplacementSeries() {
        var raw = (0..<6).map { idx in
            Self.makeCandle(
                index: idx,
                open: 10.0 + Double(idx),
                high: 11.0 + Double(idx),
                low: 9.5 + Double(idx),
                close: 10.6 + Double(idx)
            )
        }
        // 仅 high 为 NaN，open/close 保持有限：必须触发透传并重置下一根 HA 递推
        raw[2] = Self.makeCandle(index: 2, open: 12.0, high: .nan, low: 11.5, close: 12.6)
        let expectedHA = HeikinAshiTransform.candles(from: raw)
        let cache = HeikinAshiCache()

        _ = cache.visibleSlice(for: .upper, period: .daily, candles: raw, currentIdx: 2, visibleRange: 0..<3)
        let stagedAfterInvalid = cache.visibleSlice(for: .upper, period: .daily, candles: raw, currentIdx: 4, visibleRange: 0..<5)
        #expect(Array(stagedAfterInvalid[0...1]) == Array(expectedHA[0...1]))
        #expect(stagedAfterInvalid[2].high.isNaN && expectedHA[2].high.isNaN)
        #expect(Array(stagedAfterInvalid[3...4]) == Array(expectedHA[3...4]))

        let partialAfterInvalid = Self.makeCandle(index: 3, open: 15.0, high: 17.0, low: 14.0, close: 16.0)
        let partialSlice = cache.visibleSlice(
            for: .upper, period: .daily, candles: raw,
            currentIdx: 3, visibleRange: 0..<4, lastCandleOverride: partialAfterInvalid
        )
        #expect(abs(partialSlice[3].open - 15.5) < 1e-12)
        #expect(abs(partialSlice[3].close - 15.5) < 1e-12)

        // 同长度/同首根时间/同首根收盘，但第 4 根变化：缓存不得命中旧序列化结果
        var replacement = raw
        replacement[4] = Self.makeCandle(index: 4, open: 30.0, high: 32.0, low: 29.0, close: 31.5)
        let expectedReplacement = HeikinAshiTransform.candles(from: replacement)
        let refreshed = cache.visibleSlice(for: .upper, period: .daily, candles: replacement, currentIdx: 5, visibleRange: 3..<6)
        #expect(Array(refreshed) == Array(expectedReplacement[3..<6]))
    }

    @Test("HeikinAshiCache 推进与局部 partial 重绘零历史前缀拷贝")
    @MainActor
    func heikinAshiCacheNoPrefixCopyOnTickAndPartialRedraw() {
        let raw = (0..<2_000).map { idx in
            Self.makeCandle(
                index: idx,
                open: 10.0 + Double(idx) * 0.01,
                high: 10.5 + Double(idx) * 0.01,
                low: 9.8 + Double(idx) * 0.01,
                close: 10.2 + Double(idx) * 0.01
            )
        }
        let cache = HeikinAshiCache()
        let priorSlice = cache.visibleSlice(for: .upper, period: .daily, candles: raw, currentIdx: 1998, visibleRange: 1948..<1999)
        let nextSlice = cache.visibleSlice(for: .upper, period: .daily, candles: raw, currentIdx: 1999, visibleRange: 1949..<2000)

        let priorAddr = priorSlice.withUnsafeBufferPointer(\.baseAddress)
        let nextAddr = nextSlice.withUnsafeBufferPointer(\.baseAddress)
        #expect(priorAddr != nil)
        #expect(nextAddr == priorAddr?.advanced(by: 1))

        let liveTail = Self.makeCandle(index: 1999, open: 30.0, high: 31.0, low: 29.5, close: 30.8)
        let liveSlice = cache.visibleSlice(
            for: .upper, period: .daily, candles: raw,
            currentIdx: 1999, visibleRange: 1950..<2000, lastCandleOverride: liveTail
        )
        #expect(liveSlice.startIndex == 1950 && liveSlice.endIndex == 2000)
        #expect(liveSlice.capacity < 200)

        let liveRedraw = cache.visibleSlice(
            for: .upper, period: .daily, candles: raw,
            currentIdx: 1999, visibleRange: 1950..<2000, lastCandleOverride: liveTail
        )
        #expect(liveRedraw.withUnsafeBufferPointer(\.baseAddress) == liveSlice.withUnsafeBufferPointer(\.baseAddress))
    }

    @Test("极端有限极大值附近 HA 平均不溢出且整序列与局部 partial 一致")
    @MainActor
    func heikinAshiExtremeFiniteValuesOverflowSafeParity() {
        let base = Double.greatestFiniteMagnitude * 0.8
        let raw = [
            Self.makeCandle(index: 0, open: base, high: base * 1.05, low: base * 0.95, close: base * 1.02),
            Self.makeCandle(index: 1, open: base * 1.01, high: base * 1.08, low: base * 0.96, close: base * 1.04),
            Self.makeCandle(index: 2, open: base * 1.02, high: base * 1.09, low: base * 0.97, close: base * 1.06)
        ]
        let fullHA = HeikinAshiTransform.candles(from: raw)
        #expect(fullHA.allSatisfy { $0.open.isFinite && $0.high.isFinite && $0.low.isFinite && $0.close.isFinite })

        let cache = HeikinAshiCache()
        let cachedPartial = cache.visibleSlice(
            for: .upper, period: .daily, candles: raw,
            currentIdx: 2, visibleRange: 0..<3, lastCandleOverride: raw[2]
        )
        #expect(Array(cachedPartial) == fullHA)
    }
}
