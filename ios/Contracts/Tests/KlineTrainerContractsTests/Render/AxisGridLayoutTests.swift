// Kline Trainer Swift Contracts — AxisGridLayout host tests（RFC #3 坐标轴/网格/周期标注）
// 平台无关：只 import CoreGraphics（host swift test 直跑，不需 Catalyst）。
import Foundation
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

private func mc(_ idx: Int, datetime: Int64, close: Double = 10, volume: Int64 = 100,
                period: Period = .m3, macdBar: Double? = nil) -> KLineCandle {
    KLineCandle(period: period, datetime: datetime,
                open: close, high: close + 1, low: close - 1, close: close,
                volume: volume, amount: nil, ma66: nil,
                bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: macdBar,
                globalIndex: idx, endGlobalIndex: idx)
}

private func makeCandles(count: Int, startDatetime: Int64 = 1735689600, stepSeconds: Int64 = 180,
                         period: Period = .m3, volume: Int64 = 100) -> [KLineCandle] {
    (0..<count).map { mc($0, datetime: startDatetime + Int64($0) * stepSeconds,
                         volume: volume, period: period) }
}

private func makeMapper(startIndex: Int = 0, visibleCount: Int = 10, candleStep: CGFloat = 10,
                        pixelShift: CGFloat = 0, displayScale: CGFloat = 2,
                        priceMin: Double = 0, priceMax: Double = 100,
                        frameWidth: CGFloat = 1000, frameHeight: CGFloat = 360) -> CoordinateMapper {
    let geom = ChartGeometry(candleStep: candleStep, candleWidth: candleStep * 0.7, gap: candleStep * 0.3)
    let vp = ChartViewport(startIndex: startIndex, visibleCount: visibleCount, pixelShift: pixelShift,
                           geometry: geom, priceRange: PriceRange(min: priceMin, max: priceMax),
                           mainChartFrame: CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight))
    return CoordinateMapper(viewport: vp, displayScale: displayScale)
}

@Suite("AxisGridLayout.priceTicks 价格刻度 nice-step")
struct PriceTicksTests {
    @Test("非整除区间 11.23..12.87 → {11.50,12.00,12.50}（step 0.5，≤6 档）")
    func niceStepNonInteger() {
        let m = makeMapper(priceMin: 11.23, priceMax: 12.87)
        let (labels, lines) = AxisGridLayout.priceTicks(mapper: m)
        #expect(labels.map(\.text) == ["11.50", "12.00", "12.50"])
        #expect(labels.count <= 6)
        #expect(lines.count == labels.count)   // 每档一条水平网格线
    }

    @Test("常态区间 10.05..10.95 → {10.20,10.40,10.60,10.80}（step 0.2，4 档）")
    func niceStepCommon() {
        let m = makeMapper(priceMin: 10.05, priceMax: 10.95)
        let (labels, _) = AxisGridLayout.priceTicks(mapper: m)
        #expect(labels.map(\.text) == ["10.20", "10.40", "10.60", "10.80"])
    }

    @Test("价格档 y == mapper.priceToY(value)（镜像，无第二套公式）")
    func mirrorsPriceToY() {
        let m = makeMapper(priceMin: 11.23, priceMax: 12.87)
        let (labels, lines) = AxisGridLayout.priceTicks(mapper: m)
        for (label, line) in zip(labels, lines) {
            let value = Double(label.text)!
            #expect(line.from.y == m.priceToY(value))
            #expect(line.from.x == m.viewport.mainChartFrame.minX)
            #expect(line.to.x == m.viewport.mainChartFrame.maxX)
            #expect(label.rect.minX == m.viewport.mainChartFrame.minX)   // RFC-B D1：左贴左缘
            #expect(label.rect.midY == m.priceToY(value))
        }
    }

    @Test("退化区间（全零价格 min==max==0）→ 空刻度、不 trap（防 log10(0) 回归）")
    func degenerateRangeEmpty() {
        let m = makeMapper(priceMin: 0, priceMax: 0)
        let (labels, lines) = AxisGridLayout.priceTicks(mapper: m)
        #expect(labels.isEmpty)
        #expect(lines.isEmpty)
    }

    @Test("极窄正区间 10.001..10.002 → 价格刻度非空、≤6 档（细端阶梯保证非空；非空性回归）")
    func ultraNarrowNonEmpty() {
        let m = makeMapper(priceMin: 10.001, priceMax: 10.002)
        let (labels, _) = AxisGridLayout.priceTicks(mapper: m)
        #expect(!labels.isEmpty)
        #expect(labels.count <= 6)
        #expect(Set(labels.map(\.text)).count == labels.count)   // 子分步长不得塌缩成重复标签
    }

    @Test("低价 0.01 平盘（±8% 与直传浮点噪声）刻度有界可读，不输出 18 位小数或重复零串")
    func flatLowPriceTicksBoundedAndSensible() {
        let flatCandles = [
            KLineCandle(period: .daily, datetime: 1_735_689_600,
                        open: 0.01, high: 0.01, low: 0.01, close: 0.01,
                        volume: 100, amount: nil, ma66: 0.009999999999999998,
                        bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: nil, endGlobalIndex: 0)
        ]
        let flatRange = PriceRange.calculate(
            from: flatCandles[...],
            overlayValues: [0.009999999999999998, 0.010000000000000002],
            maxOverlayExpansionRatio: PriceRange.defaultMainOverlayExpansionRatio
        )
        let flatMapper = makeMapper(priceMin: flatRange.min, priceMax: flatRange.max, frameWidth: 375, frameHeight: 200)
        let (flatLabels, _) = AxisGridLayout.priceTicks(mapper: flatMapper)
        #expect(flatLabels.map(\.text) == ["0.0095", "0.0100", "0.0105"])
        for l in flatLabels {
            #expect(l.text.count <= 8)
        }

        // 若外部直接传入 ULP 噪声区间，也不得输出超长 0.009999999999999998 或重复相同刻度
        let ulpMapper = makeMapper(
            priceMin: 0.009999999999999998,
            priceMax: 0.010000000000000002,
            frameWidth: 375,
            frameHeight: 200
        )
        let (ulpLabels, ulpLines) = AxisGridLayout.priceTicks(mapper: ulpMapper)
        #expect(ulpLabels.map(\.text) == ["0.01"])
        #expect(ulpLines.count == 1)

        // 极端有效高价（如 1e306）也必须有界且有限，不输出 300 位数字
        let extremeMapper = makeMapper(priceMin: 0, priceMax: 1.14e306, frameWidth: 375, frameHeight: 200)
        let (extremeLabels, _) = AxisGridLayout.priceTicks(mapper: extremeMapper)
        #expect(!extremeLabels.isEmpty)
        for l in extremeLabels {
            #expect(l.text.count <= 12)
        }
    }

    @Test("极大有限 1e308 / greatestFiniteMagnitude 与极微非零价 0.0001 / 1e-8 / 1e-20 刻度有限可读且不退化为 0.00")
    func giant1e308AndTinyNonZeroPriceTicksAreFiniteAndNonZero() {
        // 1) 1e308 平盘经 PriceRange.calculate 展开后可正常生成有限刻度
        let hugeRange = PriceRange.calculate(from: [mc(0, datetime: 1_735_689_600, close: 1e308, period: .m1)][...].map {
            KLineCandle(period: .m1, datetime: $0.datetime, open: 1e308, high: 1e308, low: 1e308, close: 1e308,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0)
        }[...])
        let hugeMapper = makeMapper(priceMin: hugeRange.min, priceMax: hugeRange.max, frameWidth: 375, frameHeight: 200)
        let (hugeLabels, _) = AxisGridLayout.priceTicks(mapper: hugeMapper)
        #expect(!hugeLabels.isEmpty)
        for l in hugeLabels {
            #expect(l.text.contains("e+"))
            #expect(!l.text.lowercased().contains("inf"))
            #expect(!l.text.lowercased().contains("nan"))
        }

        // 2) 直传 1e308 相邻窄区间（无 overflow）
        let adjHugeMapper = makeMapper(priceMin: 1e308, priceMax: (1e308 as Double).nextUp, frameWidth: 375, frameHeight: 200)
        let (adjLabels, adjLines) = AxisGridLayout.priceTicks(mapper: adjHugeMapper)
        #expect(adjLabels.count == 1 && adjLines.count == 1)
        #expect(adjLabels[0].text.contains("e+"))
        #expect(!adjLabels[0].text.lowercased().contains("inf"))

        // 3) Double.greatestFiniteMagnitude 展开与直传大跨越不无限循环也不返回 inf
        let maxFiniteRange = PriceRange.calculate(from: [
            KLineCandle(period: .m1, datetime: 1_735_689_600,
                        open: Double.greatestFiniteMagnitude, high: Double.greatestFiniteMagnitude,
                        low: Double.greatestFiniteMagnitude, close: Double.greatestFiniteMagnitude,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0)
        ][...])
        let maxFiniteMapper = makeMapper(priceMin: maxFiniteRange.min, priceMax: maxFiniteRange.max, frameWidth: 375, frameHeight: 200)
        let (maxLabels, _) = AxisGridLayout.priceTicks(mapper: maxFiniteMapper)
        #expect(!maxLabels.isEmpty)
        for l in maxLabels {
            #expect(!l.text.lowercased().contains("inf"))
        }

        let spanOverflowMapper = makeMapper(
            priceMin: -Double.greatestFiniteMagnitude,
            priceMax: Double.greatestFiniteMagnitude,
            frameWidth: 375,
            frameHeight: 200
        )
        let (spanOverflowLabels, spanOverflowLines) = AxisGridLayout.priceTicks(mapper: spanOverflowMapper)
        #expect(spanOverflowLabels.isEmpty && spanOverflowLines.isEmpty)

        // 4) 极微非零价 0.0001 / 1e-8 / 1e-20 不得失真显示为 "0.00"
        let tiny0001Range = PriceRange.calculate(from: [
            KLineCandle(period: .m1, datetime: 1_735_689_600, open: 0.0001, high: 0.0001, low: 0.0001, close: 0.0001,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0)
        ][...])
        let tiny0001Mapper = makeMapper(priceMin: tiny0001Range.min, priceMax: tiny0001Range.max, frameWidth: 375, frameHeight: 200)
        let (tiny0001Labels, _) = AxisGridLayout.priceTicks(mapper: tiny0001Mapper)
        #expect(!tiny0001Labels.isEmpty)
        #expect(tiny0001Labels.allSatisfy { $0.text != "0.00" && $0.text.contains("e-") })
        #expect(Set(tiny0001Labels.map(\.text)).count == tiny0001Labels.count)

        let nanoMapper = makeMapper(priceMin: 9.0e-9, priceMax: 1.1e-8, frameWidth: 375, frameHeight: 200)
        let (nanoLabels, _) = AxisGridLayout.priceTicks(mapper: nanoMapper)
        #expect(!nanoLabels.isEmpty)
        #expect(nanoLabels.allSatisfy { $0.text != "0.00" && $0.text.contains("e-") })

        let subPicoMapper = makeMapper(priceMin: 1.0e-20, priceMax: 1.0e-20.nextUp, frameWidth: 375, frameHeight: 200)
        let (subPicoLabels, _) = AxisGridLayout.priceTicks(mapper: subPicoMapper)
        #expect(subPicoLabels.count == 1)
        #expect(subPicoLabels[0].text != "0.00" && subPicoLabels[0].text.contains("e-"))
    }

    @Test("D1.6.1: Compact 91pt landscape main chart emits non-overlapping price ticks while >= 136pt keeps up to 6")
    func compactLandscapeMainChartPriceTicksAvoidOverlap() {
        for (lo, hi) in [(10.0, 11.2), (99.1, 104.8), (123.0, 135.0)] {
            let compactMapper = makeMapper(priceMin: lo, priceMax: hi, frameWidth: 793, frameHeight: 91)
            let (compactLabels, _) = AxisGridLayout.priceTicks(mapper: compactMapper)
            #expect(compactLabels.count >= 2)
            for idx in compactLabels.indices {
                for jdx in (idx + 1)..<compactLabels.count {
                    #expect(!compactLabels[idx].rect.intersects(compactLabels[jdx].rect))
                    #expect(abs(compactLabels[idx].rect.minY - compactLabels[jdx].rect.minY) >= 16)
                }
            }
        }

        let tallMapper = makeMapper(priceMin: 10.0, priceMax: 15.0, frameWidth: 793, frameHeight: 136)
        let (tallLabels, _) = AxisGridLayout.priceTicks(mapper: tallMapper)
        #expect(tallLabels.count >= 4 && tallLabels.count <= 6)
    }
}

private func makeFrames(width: CGFloat = 1000, height: CGFloat = 600) -> ChartPanelFrames {
    ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: width, height: height))
}

@Suite("AxisGridLayout.timeTicks 时间刻度 + 垂直网格")
struct TimeTicksTests {
    @Test("首条垂直线 x == indexToX(candles.startIndex)，≠ indexToX(0)（防 slice-relative 索引陷阱）")
    func absoluteIndexNotSliceRelative() {
        // startIndex=5：indexToX(5)=0（左缘），indexToX(0)=-50（错位），两者可区分。
        let m = makeMapper(startIndex: 5, visibleCount: 10, candleStep: 10)
        let c = makeCandles(count: 15)[5..<15]
        let (labels, lines) = AxisGridLayout.timeTicks(mapper: m, candles: c, period: .m3, frames: makeFrames())
        #expect(lines.first!.from.x == m.indexToX(c.startIndex))   // == indexToX(5) == 0
        #expect(lines.first!.from.x != m.indexToX(0))              // ≠ -50（错位陷阱）
        #expect(labels.count == lines.count)
    }

    @Test("垂直线贯穿三区（mainChart.minY .. macdChart.maxY）")
    func verticalSpansAllFrames() {
        let f = makeFrames()
        let m = makeMapper(visibleCount: 10)
        let c = makeCandles(count: 10)[0..<10]
        let (_, lines) = AxisGridLayout.timeTicks(mapper: m, candles: c, period: .m3, frames: f)
        for line in lines {
            #expect(line.from.y == f.mainChart.minY)
            #expect(line.to.y == f.macdChart.maxY)
        }
    }

    @Test("六周期日期格式分支（UTC+8 / en_US_POSIX）")
    func periodDateFormats() {
        let f = makeFrames()
        // 2025-01-02 09:30 北京（datetime=1735781400）
        func firstLabel(_ p: Period) -> String {
            let c = makeCandles(count: 1, startDatetime: 1735781400, period: p)[0..<1]
            let m = makeMapper(visibleCount: 1)
            return AxisGridLayout.timeTicks(mapper: m, candles: c, period: p, frames: f).labels.first!.text
        }
        #expect(firstLabel(.m3)    == "01-02 09:30")
        #expect(firstLabel(.m60)   == "01-02 09:30")
        #expect(firstLabel(.daily) == "2025-01-02")
        #expect(firstLabel(.weekly) == "2025-01-02")
        #expect(firstLabel(.monthly) == "2025-01")
    }

    @Test("n=1 → 单刻度（索引集去重为 {startIndex}）；n=2 → 两刻度")
    func dedupSmallN() {
        let f = makeFrames()
        let m1 = makeMapper(startIndex: 3, visibleCount: 1)
        let c1 = makeCandles(count: 4)[3..<4]
        #expect(AxisGridLayout.timeTicks(mapper: m1, candles: c1, period: .m3, frames: f).labels.count == 1)
        let m2 = makeMapper(startIndex: 0, visibleCount: 2)
        let c2 = makeCandles(count: 2)[0..<2]
        #expect(AxisGridLayout.timeTicks(mapper: m2, candles: c2, period: .m3, frames: f).labels.count == 2)
    }

    @Test("B1：少根数右对齐时垂直网格线跟随可见 K 线且落在左右安全留白内")
    func rightAlignedFewBarTimeTicksAlignToCandlesWithinSafeMargins() {
        let cs = makeCandles(count: 10)
        let slice = cs[0..<10]
        let bounds = CGRect(x: 0, y: 0, width: 840, height: 600)
        let f = ChartPanelFrames.split(in: bounds)
        let ps = PanelViewState(period: .m3, interactionMode: .autoTracking,
                                visibleCount: 80, offset: 0, revision: 0)
        let vp = RenderStateBuilder.makeViewport(panelState: ps, candles: cs, tick: 9, bounds: bounds)
        let mapper = CoordinateMapper(viewport: vp, displayScale: 2)
        let (labels, lines) = AxisGridLayout.timeTicks(mapper: mapper, candles: slice, period: .m3, frames: f)
        #expect(!lines.isEmpty)
        #expect(labels.count == lines.count)
        let step = RenderStateBuilder.candleStep(mainFrameWidth: bounds.width, targetVisibleCount: 80)
        let rightMargin = RenderStateBuilder.rightMargin(mainFrameWidth: bounds.width, targetVisibleCount: 80)
        let halfPixel = 0.5 / mapper.displayScale
        let minAllowed = 0.5 * step
        let maxAllowed = bounds.width - rightMargin
        #expect(abs(mapper.indexToX(9) - maxAllowed) <= halfPixel + 1e-6)
        for line in lines {
            #expect(line.from.x >= mapper.indexToX(0) - 1e-6)
            #expect(line.from.x >= minAllowed - 1e-6)
            #expect(line.from.x <= maxAllowed + halfPixel + 1e-6)
        }
    }

    @Test("SE 窄屏时间刻度绘制过滤按实测文字宽度跳过重叠并保持安全间距")
    func narrowSETimeLabelOverlapFilteringMaintainsSpacing() {
        let cs = makeCandles(count: 25, period: .daily)
        let slice = cs[0..<25]
        let bounds = CGRect(x: 0, y: 0, width: 375, height: 240)
        let f = ChartPanelFrames.split(in: bounds)
        let ps = PanelViewState(period: .daily, interactionMode: .autoTracking,
                                visibleCount: 80, offset: 0, revision: 0)
        let vp = RenderStateBuilder.makeViewport(panelState: ps, candles: cs, tick: 24, bounds: bounds)
        let mapper = CoordinateMapper(viewport: vp, displayScale: 2)
        let (labels, _) = AxisGridLayout.timeTicks(mapper: mapper, candles: slice, period: .daily, frames: f)
        #expect(labels.count == 4)

        let measuredWidths = Array(repeating: CGFloat(64), count: labels.count)
        let filtered = AxisGridLayout.filterDrawnTimeLabels(
            labels,
            measuredWidths: measuredWidths,
            boundsMinX: bounds.minX,
            boundsMaxX: bounds.maxX,
            minSpacing: 8
        )
        #expect(!filtered.isEmpty)
        #expect(filtered.count < labels.count)
        for pair in zip(filtered, filtered.dropFirst()) {
            #expect(pair.1.rect.minX - pair.0.rect.maxX >= 8 - 1e-6)
        }
        for label in filtered {
            #expect(label.rect.minX >= bounds.minX - 1e-6)
            #expect(label.rect.maxX <= bounds.maxX + 1e-6)
        }
    }
}

private func makeIndicatorMapper(frame: CGRect, values: [Double],
                                 candleStep: CGFloat = 10, displayScale: CGFloat = 2) -> IndicatorMapper {
    let geom = ChartGeometry(candleStep: candleStep, candleWidth: candleStep * 0.7, gap: candleStep * 0.3)
    let vp = ChartViewport(startIndex: 0, visibleCount: 10, pixelShift: 0, geometry: geom,
                           priceRange: PriceRange(min: 0, max: 100), mainChartFrame: frame)
    return IndicatorMapper(frame: frame, valueRange: NonDegenerateRange.make(values: values),
                           geometry: geom, viewport: vp, displayScale: displayScale)
}

@Suite("AxisGridLayout 量图/MACD 标签")
struct VolumeMacdTests {
    @Test("formatVolume 万/亿分支")
    func volumeFormat() {
        #expect(AxisGridLayout.formatVolume(9999) == "9999")
        #expect(AxisGridLayout.formatVolume(10_000) == "1.0万")
        #expect(AxisGridLayout.formatVolume(150_000_000) == "1.5亿")
    }

    @Test("量图：标签在 valueToY(maxVolume)，y 略低于 frame 顶（2% padding）")
    func volumeMaxLine() {
        let frame = makeFrames().volumeChart
        let candles = [mc(0, datetime: 1, volume: 5000), mc(1, datetime: 2, volume: 20000)][0..<2]
        // mapper 的 valueRange 必须由同一组 volume 构造（含 0 下界，镜像 RenderStateBuilder）。
        let vm = makeIndicatorMapper(frame: frame, values: [0] + candles.map { Double($0.volume) })
        let result = AxisGridLayout.volumeAxis(volumeMapper: vm, candles: candles)
        #expect(result != nil)
        #expect(result!.gridLine.from.y == vm.valueToY(20000))   // 镜像 valueToY
        #expect(result!.label.text == "2.0万")
        #expect(result!.gridLine.from.y > frame.minY)            // 略低于顶边（2% padding）
    }

    @Test("MACD：0 在区间 → 线/标签在 valueToY(0)；0 不在区间 → nil")
    func macdZeroBranches() {
        let frame = makeFrames().macdChart
        let inRange = makeIndicatorMapper(frame: frame, values: [-0.5, 0.5])
        let r = AxisGridLayout.macdZero(macdMapper: inRange)
        #expect(r != nil)
        #expect(r!.gridLine.from.y == inRange.valueToY(0))
        #expect(r!.label.text == "0")
        // [1.0,2.0]+2% padding → [0.98,2.02]，0 不在区间 → nil
        let outRange = makeIndicatorMapper(frame: frame, values: [1.0, 2.0])
        #expect(AxisGridLayout.macdZero(macdMapper: outRange) == nil)
    }
}

@Suite("AxisGridLayout.periodLabel 周期角标")
struct PeriodLabelTests {
    @Test("六周期文字映射")
    func periodTexts() {
        let f = makeFrames()
        func txt(_ p: Period) -> String { AxisGridLayout.periodLabel(period: p, frames: f).text }
        #expect(txt(.m3) == "3分")
        #expect(txt(.m15) == "15分")
        #expect(txt(.m60) == "60分")
        #expect(txt(.daily) == "日")
        #expect(txt(.weekly) == "周")
        #expect(txt(.monthly) == "月")
    }

    @Test("角标定位右上角（RFC-B D1：mainChart 右上，mainChart 内）")
    func cornerPlacement() {
        let f = makeFrames()
        let label = AxisGridLayout.periodLabel(period: .m60, frames: f)
        #expect(label.rect.minX >= f.mainChart.minX)
        #expect(label.rect.minY >= f.mainChart.minY)
        #expect(label.rect.maxY <= f.mainChart.maxY)
    }
}

@Suite("AxisGridLayout 价轴移左 + 周期移右上（RFC-B D1）")
struct RfcBPlacementTests {
    @Test("价格标签贴左缘（RFC-B D1：左贴左缘）")
    func priceLabels_anchoredLeft() {
        let mapper = makeMapper(priceMin: 11.23, priceMax: 12.87)
        let (labels, _) = AxisGridLayout.priceTicks(mapper: mapper)
        let frame = mapper.viewport.mainChartFrame
        #expect(!labels.isEmpty)
        for l in labels { #expect(abs(l.rect.minX - frame.minX) < 0.5) }
    }

    @Test("周期角标贴右上（RFC-B D1：maxX - pad - w，容差 0.5）")
    func periodLabel_anchoredTopRight() {
        let frames = makeFrames()
        let l = AxisGridLayout.periodLabel(period: .m60, frames: frames)
        #expect(abs(l.rect.maxX - (frames.mainChart.maxX - 4)) < 0.5)
    }
}

@Suite("AxisGridLayout.resolve 组装")
struct AxisGridResolveTests {
    @Test("空切片 → nil")
    func emptyCandlesNil() {
        let m = makeMapper(visibleCount: 0)
        let f = makeFrames()
        let vm = makeIndicatorMapper(frame: f.volumeChart, values: [0, 1])
        let mm = makeIndicatorMapper(frame: f.macdChart, values: [-1, 1])
        #expect(AxisGridLayout.resolve(mapper: m, volumeMapper: vm, macdMapper: mm,
                                       candles: makeCandles(count: 0)[0..<0], period: .m3, frames: f) == nil)
    }

    @Test("非空 → 组装各部件；gridLines = 价格 + 时间 + 量 + macd 合并")
    func assembles() {
        let f = makeFrames()
        let m = makeMapper(visibleCount: 10, priceMin: 11.23, priceMax: 12.87)
        let vm = makeIndicatorMapper(frame: f.volumeChart, values: [0, 100])
        let mm = makeIndicatorMapper(frame: f.macdChart, values: [-0.5, 0.5])
        let c = makeCandles(count: 10, volume: 100)[0..<10]
        let r = AxisGridLayout.resolve(mapper: m, volumeMapper: vm, macdMapper: mm,
                                       candles: c, period: .m60, frames: f)
        #expect(r != nil)
        guard let r else { return }
        let price = AxisGridLayout.priceTicks(mapper: m)
        let time = AxisGridLayout.timeTicks(mapper: m, candles: c, period: .m60, frames: f)
        #expect(r.priceLabels == price.labels)
        #expect(r.timeLabels == time.labels)
        #expect(r.periodLabel.text == "60分")
        #expect(r.volumeLabel != nil)
        #expect(r.macdZeroLabel != nil)
        // gridLines 合并计数 = 价格 + 时间 + 量(1) + macd(1)
        #expect(r.gridLines.count == price.gridLines.count + time.gridLines.count + 2)
    }

    @Test("v3 新增周期标签（1分/5分/30分）与 Asia/Shanghai 夏令时时间刻度")
    func newPeriodLabelsAndShanghaiDST() {
        let frames = makeFrames()
        #expect(AxisGridLayout.periodLabel(period: .m1, frames: frames).text == "1分")
        #expect(AxisGridLayout.periodLabel(period: .m5, frames: frames).text == "5分")
        #expect(AxisGridLayout.periodLabel(period: .m30, frames: frames).text == "30分")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let dt = Int64(cal.date(from: DateComponents(year: 1990, month: 7, day: 1, hour: 10, minute: 30))!.timeIntervalSince1970)
        for p: Period in [.m1, .m5, .m30] {
            let candles = [mc(0, datetime: dt, period: p)][0..<1]
            let (labels, _) = AxisGridLayout.timeTicks(
                mapper: makeMapper(visibleCount: 1),
                candles: candles,
                period: p,
                frames: frames
            )
            #expect(labels.first?.text == "07-01 10:30")
        }
    }
}
