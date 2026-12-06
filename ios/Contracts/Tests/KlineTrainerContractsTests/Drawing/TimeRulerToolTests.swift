// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TimeRulerToolTests.swift
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("TimeRulerTool & TimeRulerMetrics（P2b 时间尺）")
@MainActor
struct TimeRulerToolTests {
    private static func mapper(startIndex: Int = 0,
                               visibleCount: Int = 80,
                               priceRange: PriceRange = PriceRange(min: 100, max: 200),
                               frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 360)) -> CoordinateMapper {
        let step = frame.width > 0 && visibleCount > 0 ? frame.width / CGFloat(visibleCount) : 0
        return CoordinateMapper(
            viewport: ChartViewport(
                startIndex: startIndex,
                visibleCount: visibleCount,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: step, candleWidth: step * 0.7, gap: step * 0.3),
                priceRange: priceRange,
                mainChartFrame: frame
            ),
            displayScale: 2.0
        )
    }

    private func makeRuler(a0: Int, a1: Int,
                           price0: Double = 150,
                           price1: Double = 150,
                           period: Period = .daily,
                           colorToken: DrawingColorToken = .red) -> DrawingObject {
        DrawingObject(
            toolType: .timeRuler,
            anchors: [
                DrawingAnchor(period: period, candleIndex: a0, price: price0),
                DrawingAnchor(period: period, candleIndex: a1, price: price1),
            ],
            isExtended: false,
            panelPosition: 0,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 2,
            colorToken: colorToken,
            labelMode: .hidden
        )
    }

    private func candle(period: Period, timestamp: Int64) -> KLineCandle {
        KLineCandle(
            period: period,
            datetime: timestamp,
            open: 10, high: 11, low: 9, close: 10,
            volume: 100, amount: nil, ma66: nil,
            bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil,
            globalIndex: nil, endGlobalIndex: 0
        )
    }

    private static func shanghaiEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Int64 {
        var comps = DateComponents()
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        let date = TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps)!
        return Int64(date.timeIntervalSince1970)
    }

    @Test("TimeRulerMetrics：含端点根数 N、上海时区实日历天数、日内保底 1 天、6 周期越界回退与文案格式")
    func metricsCalculations() {
        let a0 = DrawingAnchor(period: .daily, candleIndex: 2, price: 150)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 6, price: 150)
        #expect(TimeRulerMetrics.barCount(anchor0: a0, anchor1: a1) == 5)
        #expect(TimeRulerMetrics.barCount(anchor0: a1, anchor1: a0) == 5)
        #expect(TimeRulerMetrics.formattedText(bars: 5, days: 3) == "5 根 ≈ 3 天")

        // 实日历天数（含跨周末：2026-12-04 周五 → 2026-12-07 周一 = 3 天）
        let candles = [
            candle(period: .daily, timestamp: Self.shanghaiEpoch(2026, 12, 3, 15, 0)),  // idx 0
            candle(period: .daily, timestamp: Self.shanghaiEpoch(2026, 12, 4, 15, 0)),  // idx 1 (周五)
            candle(period: .daily, timestamp: Self.shanghaiEpoch(2026, 12, 7, 15, 0)),  // idx 2 (周一)
            candle(period: .daily, timestamp: Self.shanghaiEpoch(2026, 12, 7, 15, 30)), // idx 3 (同日)
        ]
        let weekendRuler = makeRuler(a0: 1, a1: 2)
        #expect(TimeRulerMetrics.estimatedDays(drawing: weekendRuler, period: .daily, candles: candles) == 3)

        // 反向拖拽同样为 abs(dayDiff)
        let revWeekendRuler = makeRuler(a0: 2, a1: 1)
        #expect(TimeRulerMetrics.estimatedDays(drawing: revWeekendRuler, period: .daily, candles: candles) == 3)

        // 日内同天保底 1 天（不出现 ≈ 0 天）
        let intraday = makeRuler(a0: 2, a1: 3, period: .m15)
        #expect(TimeRulerMetrics.estimatedDays(drawing: intraday, period: .m15, candles: candles) == 1)

        // 同根退化 N < 2 → nil
        let sameBar = makeRuler(a0: 1, a1: 1)
        #expect(TimeRulerMetrics.estimatedDays(drawing: sameBar, period: .daily, candles: candles) == nil)

        // 任一索引越界 → 6 周期固定系数回退（全部 >= 1）
        #expect(TimeRulerMetrics.fallbackDays(bars: 80, period: .m3) == 1)
        #expect(TimeRulerMetrics.fallbackDays(bars: 160, period: .m3) == 3) // 160/80*1.4 = 2.8 -> 3
        #expect(TimeRulerMetrics.fallbackDays(bars: 32, period: .m15) == 3) // 32/16*1.4 = 2.8 -> 3
        #expect(TimeRulerMetrics.fallbackDays(bars: 8, period: .m60) == 3)  // 8/4*1.4 = 2.8 -> 3
        #expect(TimeRulerMetrics.fallbackDays(bars: 5, period: .daily) == 7) // 5*1.4 = 7
        #expect(TimeRulerMetrics.fallbackDays(bars: 3, period: .weekly) == 21)
        #expect(TimeRulerMetrics.fallbackDays(bars: 2, period: .monthly) == 60)
        #expect(TimeRulerMetrics.estimatedDays(drawing: makeRuler(a0: 1, a1: 5, period: .daily), period: .daily, candles: candles) == 7)
    }

    @Test("TimeRulerMetrics.labelRect：居中上方贴线、顶边溢出翻下方、极窄/极矮 fail-closed")
    func labelPlacementRules() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        let geomMid = TimeRulerGeometry(y: 100, clippedMinX: 120, clippedMaxX: 280, startTickX: 120, endTickX: 280, barCount: 10)
        let sz = CGSize(width: 80, height: 16)
        let above = TimeRulerMetrics.labelRect(geometry: geomMid, textSize: sz, mainChartFrame: frame)!
        #expect(above.maxY == 98)
        #expect(above.midX == 200)

        // 顶边溢出改放下方
        let geomTop = TimeRulerGeometry(y: 8, clippedMinX: 120, clippedMaxX: 280, startTickX: 120, endTickX: 280, barCount: 10)
        let below = TimeRulerMetrics.labelRect(geometry: geomTop, textSize: sz, mainChartFrame: frame)!
        #expect(below.minY == 10)

        // 极矮框（20pt）横尺在中腰（y=10），上下都放不下 16pt 字高 → fail-closed nil
        let tinyFrame = CGRect(x: 0, y: 0, width: 400, height: 20)
        let geomTiny = TimeRulerGeometry(y: 10, clippedMinX: 100, clippedMaxX: 200, startTickX: 100, endTickX: 200, barCount: 5)
        #expect(TimeRulerMetrics.labelRect(geometry: geomTiny, textSize: sz, mainChartFrame: tinyFrame) == nil)
    }

    @Test("TimeRulerTool：同根 fail-closed、双向等高几何裁剪与 hitTest（横线 + 两端竖标）")
    func geometryAndHitTest() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // step=10
        let tool = TimeRulerTool()
        #expect(TimeRulerTool.type == .timeRuler)
        #expect(tool.requiredAnchors == 2...2)

        // 同根 fail-closed
        let sameIdx = makeRuler(a0: 15, a1: 15)
        #expect(TimeRulerTool.visibleGeometry(drawing: sameIdx, mapper: m) == nil)
        #expect(tool.isVisible(drawing: sameIdx, mapper: m) == false)

        // 价格出界 fail-closed
        let offPrice = makeRuler(a0: 10, a1: 20, price0: 250, price1: 250)
        #expect(TimeRulerTool.visibleGeometry(drawing: offPrice, mapper: m) == nil)

        // 左锚出左界 (-10..30)：左竖标 nil，右竖标在 300
        let clipped = makeRuler(a0: -10, a1: 30, price0: 150, price1: 150)
        let cg = try #require(TimeRulerTool.visibleGeometry(drawing: clipped, mapper: m))
        #expect(cg.clippedMinX == 0 && cg.clippedMaxX == 300)
        #expect(cg.startTickX == nil && cg.endTickX == 300)
        #expect(cg.barCount == 41)

        // 标准双向均入框：横线中点 + 两端竖标均命中
        let d = makeRuler(a0: 20, a1: 40, price0: 150, price1: 150)
        let g = try #require(TimeRulerTool.visibleGeometry(drawing: d, mapper: m))
        #expect(tool.hitTest(point: CGPoint(x: (g.clippedMinX + g.clippedMaxX) / 2, y: g.y), mapper: m, drawing: d) == true)
        #expect(tool.hitTest(point: CGPoint(x: g.clippedMinX, y: g.y + 7), mapper: m, drawing: d) == true)
        #expect(tool.hitTest(point: CGPoint(x: g.clippedMaxX, y: g.y - 7), mapper: m, drawing: d) == true)
        #expect(tool.hitTest(point: CGPoint(x: (g.clippedMinX + g.clippedMaxX) / 2, y: g.y + 20), mapper: m, drawing: d) == false)
    }

    @Test("D108：TimeRulerTool 选中态绝不变蓝（isSelected 保持原色像素）")
    func renderSelectedNeverBlue() {
        let w = 200, h = 120
        let m = Self.mapper(startIndex: 0, visibleCount: 20, frame: CGRect(x: 0, y: 0, width: w, height: h))
        let tool = TimeRulerTool()
        let dRed = makeRuler(a0: 4, a1: 14, price0: 150, price1: 150, colorToken: .red)

        func renderPixels(isSelected: Bool) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            tool.render(ctx: ctx, mapper: m, drawing: dRed, scheme: .light, isSelected: isSelected)
            return data
        }

        let p0 = renderPixels(isSelected: false)
        let p1 = renderPixels(isSelected: true)
        #expect(p0 == p1)
        let xMid = Int(m.indexToX(9).rounded())
        let yMid = Int(m.priceToY(150).rounded())
        let idx = (yMid * w + xMid) * 4
        #expect(p1[idx + 3] > 0 && p1[idx] >= p1[idx + 2])
    }

    @Test("TimeRulerMetrics：.m1/.m5/.m30 越界回退天数换算（240 / 48 / 8 根/天 × 1.4）")
    func fallbackDays_newPeriods() {
        // n=1200 (.m1) -> 1200/240*1.4 = 7; n=240 (.m5) -> 240/48*1.4 = 7; n=40 (.m30) -> 40/8*1.4 = 7
        #expect(TimeRulerMetrics.estimatedDays(drawing: makeRuler(a0: 0, a1: 1199, period: .m1), period: .m1, candles: []) == 7)
        #expect(TimeRulerMetrics.estimatedDays(drawing: makeRuler(a0: 0, a1: 239, period: .m5), period: .m5, candles: []) == 7)
        #expect(TimeRulerMetrics.estimatedDays(drawing: makeRuler(a0: 0, a1: 39, period: .m30), period: .m30, candles: []) == 7)
    }
}
