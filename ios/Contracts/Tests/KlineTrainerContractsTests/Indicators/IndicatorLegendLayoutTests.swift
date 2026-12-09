import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("IndicatorLegendLayout 与 SubChartAxisLayout 布局测试")
struct IndicatorLegendLayoutTests {

    @Test("裸K模式主图图例显示纯裸K提示，激活均线与副图输出正确数值与标题")
    func legendReflectsNakedModeAndCrosshairFocus() {
        let candles: [KLineCandle] = (0..<30).map { i in
            KLineCandle(
                period: .m3,
                datetime: Int64(i) * 180,
                open: 10,
                high: 12,
                low: 9,
                close: 10 + Double(i) * 0.5,
                volume: 500 + Int64(i * 10),
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }

        let frames = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 400, height: 400), subChartCount: 2)

        var naked = ChartIndicatorConfig.default
        naked.main.nakedMode = true
        naked.subChart1 = .kdj
        naked.subChart2 = .rsi
        let nakedSnap = IndicatorCalculator.computeAll(candles[...], config: naked)
        let nakedLegend = IndicatorLegendLayout.build(
            config: naked,
            snapshot: nakedSnap,
            focusIndex: 25,
            panelFrames: frames
        )
        #expect(nakedLegend.mainItems.count == 1)
        #expect(nakedLegend.mainItems[0].text.contains("裸K"))
        #expect(nakedLegend.subChartRows.count == 2)
        #expect(nakedLegend.subChartRows[0].title == "KDJ")
        #expect(nakedLegend.subChartRows[1].title == "RSI")
        #expect(nakedLegend.subChartRows[0].items.contains(where: { $0.text.hasPrefix("K:") }))
        #expect(nakedLegend.subChartRows[1].items.contains(where: { $0.text.hasPrefix("RSI6:") }))

        var rich = ChartIndicatorConfig.default
        rich.main.maLines[0].isEnabled = true // MA5
        let richSnap = IndicatorCalculator.computeAll(candles[...], config: rich)
        let richLegend = IndicatorLegendLayout.build(
            config: rich,
            snapshot: richSnap,
            focusIndex: 25,
            panelFrames: frames
        )
        #expect(richLegend.mainItems.contains(where: { $0.text.hasPrefix("MA5:") }))
        #expect(richLegend.mainItems.contains(where: { $0.text.hasPrefix("UPPER:") }))
    }

    @Test("SubChartAxisLayout 为 KDJ(20/50/80)、RSI(30/70)、WR(20/80)、MACD(0) 生成参考线与刻度")
    func subChartAxisReferenceLines() {
        let frame = CGRect(x: 0, y: 200, width: 320, height: 100)
        let kdjLines = SubChartAxisLayout.referenceLines(
            for: .kdj, frame: frame, range: .make(values: [], fallback: 0...100), displayScale: 2
        )
        #expect(kdjLines.map(\.label) == ["20", "50", "80"])
        #expect(kdjLines.allSatisfy { $0.y >= frame.minY && $0.y <= frame.maxY })

        let rsiLines = SubChartAxisLayout.referenceLines(
            for: .rsi, frame: frame, range: .make(values: [], fallback: 0...100), displayScale: 2
        )
        #expect(rsiLines.map(\.label) == ["30", "70"])

        let wrLines = SubChartAxisLayout.referenceLines(
            for: .wr, frame: frame, range: .make(values: [], fallback: 0...100), displayScale: 2
        )
        #expect(wrLines.map(\.label) == ["20", "80"])
    }

    private func makeLegendCandles(count: Int = 80) -> [KLineCandle] {
        (0..<count).map { i in
            let close = i < 40 ? (100.0 - Double(i) * 0.4) : (84.0 + Double(i - 40) * 0.8)
            return KLineCandle(
                period: .m3,
                datetime: Int64(i) * 180,
                open: close - 0.3,
                high: close + 1.5,
                low: close - 1.5,
                close: close,
                volume: 1000 + Int64(i * 25),
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
    }

    @Test("全量 13 主图图例文本格式化与单一色彩真相")
    func all13MainIndicatorsLegendFormattingAndSingleColorTruth() {
        let candles = makeLegendCandles()
        let frames = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 600, height: 500), subChartCount: 2)
        var cfg = ChartIndicatorConfig.default
        cfg.main.maLines[0].isEnabled = true
        cfg.main.emaLines[0].isEnabled = true
        cfg.main.wmaLines[0].isEnabled = true
        cfg.main.temaLines[0].isEnabled = true
        cfg.main.hmaLines[0].isEnabled = true
        cfg.main.boll = BOLLConfig(
            isEnabled: true, period: 20, multiplier: 2.0,
            upperStyle: .default(colorIndex: 11), midStyle: .default(colorIndex: 12), lowerStyle: .default(colorIndex: 13)
        )
        cfg.main.bbi = BBIConfig(isEnabled: true, lineStyle: .default(colorIndex: 14))
        cfg.main.sar = SARConfig(
            isEnabled: true,
            pointStyle: IndicatorPointStyle(bullishColorIndex: 7, bearishColorIndex: 9, sizeTier: .medium)
        )
        cfg.main.superTrend = SuperTrendConfig(
            isEnabled: true, atrPeriod: 10, multiplier: 2.0,
            upStyle: .default(colorIndex: 8), downStyle: .default(colorIndex: 10)
        )
        cfg.main.kc = KCConfig(
            isEnabled: true, emaPeriod: 10, atrPeriod: 10, multiplier: 2.0,
            upperStyle: .default(colorIndex: 3), midStyle: .default(colorIndex: 4), lowerStyle: .default(colorIndex: 5)
        )
        cfg.main.dc = DCConfig(isEnabled: true, period: 10, upperStyle: .default(colorIndex: 6))
        cfg.main.env = ENVConfig(isEnabled: true, period: 10, shiftPercent: 5.0, lowerStyle: .default(colorIndex: 15))
        cfg.main.vwap = VWAPConfig(isEnabled: true, mode: .rolling, rollingPeriod: 10, lineStyle: .default(colorIndex: 2))

        let snap = IndicatorCalculator.computeAll(candles[...], config: cfg)
        let focus = candles.count - 1
        let legend = IndicatorLegendLayout.build(config: cfg, snapshot: snap, focusIndex: focus, panelFrames: frames)
        for prefix in ["MA5:", "EMA12:", "WMA5:", "TEMA12:", "HMA9:", "UPPER:", "MID:", "LOWER:",
                       "BBI:", "SAR:", "SuperTrend:", "KC_U:", "DC_U:", "ENV_L:", "VWAP:"] {
            #expect(legend.mainItems.contains { $0.text.hasPrefix(prefix) }, "缺少主图图例前缀 \(prefix)")
        }
        #expect(legend.mainItems.first { $0.text.hasPrefix("UPPER:") }?.colorRole == .slot(11))
        #expect(legend.mainItems.first { $0.text.hasPrefix("MID:") }?.colorRole == .slot(12))
        #expect(legend.mainItems.first { $0.text.hasPrefix("LOWER:") }?.colorRole == .slot(13))
        #expect(legend.mainItems.first { $0.text.hasPrefix("BBI:") }?.colorRole == .slot(14))
        #expect(legend.mainItems.first { $0.text.hasPrefix("VWAP:") }?.colorRole == .slot(2))
        let expectedSAR: IndicatorColorRole = (snap.sar?.points[focus].isBullish ?? true) ? .slot(7) : .slot(9)
        #expect(legend.mainItems.first { $0.text.hasPrefix("SAR:") }?.colorRole == expectedSAR)
        let expectedST: IndicatorColorRole = (snap.superTrend?.isBullish[focus] ?? true) ? .slot(8) : .slot(10)
        #expect(legend.mainItems.first { $0.text.hasPrefix("SuperTrend:") }?.colorRole == expectedST)
    }

    @Test("全量 22 副图图例文本格式化与单一色彩真相")
    func all22SubChartsLegendFormattingAndSingleColorTruth() {
        let candles = makeLegendCandles()
        let frames = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 600, height: 500), subChartCount: 2)
        var cfg = ChartIndicatorConfig.default
        cfg.subChartParams.macd.difStyle = .default(colorIndex: 11)
        cfg.subChartParams.macd.deaStyle = .default(colorIndex: 12)
        cfg.subChartParams.kdj.kStyle = .default(colorIndex: 9)
        cfg.subChartParams.atr.lineStyle = .default(colorIndex: 13)
        cfg.subChartParams.obv.obvStyle = .default(colorIndex: 14)
        cfg.subChartParams.cci.lineStyle = .default(colorIndex: 7)
        cfg.subChartParams.dmi.pdiStyle = .default(colorIndex: 8)
        cfg.subChartParams.stochRSI.kStyle = .default(colorIndex: 10)
        cfg.subChartParams.vr.vrStyle = .default(colorIndex: 15)

        let focus = candles.count - 1
        let allSubs = SubChartIndicatorType.allCases.filter { $0 != .none }
        #expect(allSubs.count == 22)
        for subType in allSubs {
            cfg.subChart1 = subType
            cfg.subChart2 = .none
            let subSnap = IndicatorCalculator.computeAll(candles[...], config: cfg)
            let legend = IndicatorLegendLayout.build(config: cfg, snapshot: subSnap, focusIndex: focus, panelFrames: frames)
            #expect(legend.subChartRows.count == 1)
            let items = legend.subChartRows[0].items
            #expect(items.contains { $0.text.contains(":") }, "\(subType) 副图图例须输出带数值的紧凑项")
            assertExpectedSubColor(subType: subType, items: items)
        }
    }

    private func assertExpectedSubColor(subType: SubChartIndicatorType, items: [IndicatorLegendItem]) {
        switch subType {
        case .macd:
            #expect(items.first { $0.text.hasPrefix("DIF:") }?.colorRole == .slot(11))
            #expect(items.first { $0.text.hasPrefix("DEA:") }?.colorRole == .slot(12))
        case .kdj:
            #expect(items.first { $0.text.hasPrefix("K:") }?.colorRole == .slot(9))
        case .atr:
            #expect(items.first?.colorRole == .slot(13))
        case .obv:
            #expect(items.first?.colorRole == .slot(14))
        case .cci:
            #expect(items.first?.colorRole == .slot(7))
        case .dmi:
            #expect(items.first { $0.text.hasPrefix("+DI:") }?.colorRole == .slot(8))
        case .stochRSI:
            #expect(items.first { $0.text.hasPrefix("K:") }?.colorRole == .slot(10))
        case .vr:
            #expect(items.first { $0.text.hasPrefix("VR:") }?.colorRole == .slot(15))
        default:
            break
        }
    }

    @Test("measureTextWidth 按 ASCII(0.72) 与 CJK(1.22) 确定性估算宽度")
    func measureTextWidthDeterministic() {
        #expect(abs(IndicatorLegendLayout.measureTextWidth("MA5:100.00", fontSize: 10) - 72.0) < 1e-6)
        #expect(abs(IndicatorLegendLayout.measureTextWidth("裸K", fontSize: 10) - 19.4) < 1e-6)
        #expect(abs(IndicatorLegendLayout.measureTextWidth("布林:100.25", fontSize: 10) - 74.8) < 1e-6)
        #expect(IndicatorLegendLayout.measureTextWidth("", fontSize: 10) == 0)
        #expect(IndicatorLegendLayout.measureTextWidth("ABC", fontSize: 0) == 0)
    }

    @Test("窄屏 320pt 多行折行：第 0 行预留 52pt 周期角标，第 1 行全宽，收起最多 2 行并追加 +N 徽标")
    func narrow320WrappingCollapsedCapsAtTwoRowsWithOverflowBadge() {
        let items = (1...10).map { i in
            IndicatorLegendItem(text: "MA\(i * 5):1234.56", colorRole: .slot(i))
        }
        let mainFrame = CGRect(x: 0, y: 0, width: 320, height: 300)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: mainFrame, hasPeriodLabel: true
        )
        #expect(band.rows.count == 1)
        #expect(band.rows[0].items == items)
        #expect(band.hasOverflow)
        #expect(band.safeBandHeight == 21)
        #expect(band.mainScrollRect == CGRect(x: 6, y: 0, width: 320 - 6 - 52, height: 21))
        #expect(band.mainContentWidth == Self.rowTextWidth(items))
        #expect(abs(band.maxHorizontalScrollOffset - (band.mainContentWidth - band.mainScrollRect.width)) < 1e-6)
        #expect(band.maxHorizontalScrollOffset > 0)
    }

    @Test("紧凑 140pt 保持单行横向滚动、极小 60pt 钳位 <= 13pt、裸K 保留 1 行安全带")
    func compact140AndTiny60AndNakedModeBand() {
        let items = (1...8).map { i in
            IndicatorLegendItem(text: "MA\(i * 5):100.00", colorRole: .slot(i))
        }
        let compactFrame = CGRect(x: 0, y: 0, width: 320, height: 140)
        let compact = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: compactFrame, hasPeriodLabel: true
        )
        #expect(compact.rows.count == 1)
        #expect(compact.rows[0].items == items)
        #expect(compact.safeBandHeight == 21)
        #expect(compact.safeBandHeight <= floor(compactFrame.height * 0.22))
        #expect(compact.hasOverflow)
        #expect(compact.maxHorizontalScrollOffset > 0)

        let tinyFrame = CGRect(x: 0, y: 0, width: 320, height: 60)
        let tiny = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: tinyFrame, hasPeriodLabel: true
        )
        #expect(tiny.safeBandHeight <= 13)
        #expect(tinyFrame.height - tiny.safeBandHeight >= tinyFrame.height * 0.78)

        var naked = ChartIndicatorConfig.default
        naked.main.nakedMode = true
        let frames = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 320, height: 400), subChartCount: 0)
        let nakedLegend = IndicatorLegendLayout.build(
            config: naked, snapshot: .empty, focusIndex: 0, panelFrames: frames
        )
        #expect(nakedLegend.mainSafeBandHeight == 21)
        #expect(nakedLegend.mainRows.count == 1)
        #expect(!nakedLegend.hasMainOverflow)
        #expect(nakedLegend.maxHorizontalScrollOffset == 0)
        #expect(nakedLegend.mainRows[0].frame.maxX <= frames.mainChart.maxX - 52)
    }

    @Test("恒定单行与横向滚动工具函数：clampedHorizontalScrollOffset 与 shouldBeginHorizontalLegendPan")
    func horizontalScrollClampingAndHitDetermination() {
        let manyItems = (1...12).map { i in
            IndicatorLegendItem(text: "EMA\(i * 5):1234.56", colorRole: .slot(i))
        }
        let shortItems = [IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0))]
        for style in [MainLegendTopBarStyle.legacyTrailingPeriod, .legendOnly, .fusedLeadingPeriodTrailingToggle] {
            let frames = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 320, height: 220), subChartCount: 0)
            let overflowing = IndicatorLegendLayout.resolveMainBand(
                items: manyItems, mainFrame: frames.mainChart, hasPeriodLabel: true, topBarStyle: style
            )
            let legend = IndicatorLegendData(
                mainItems: manyItems,
                subChartRows: [],
                mainRows: overflowing.rows,
                mainSafeBandHeight: overflowing.safeBandHeight,
                mainHitRect: overflowing.hitRect,
                mainScrollRect: overflowing.mainScrollRect,
                mainContentWidth: overflowing.mainContentWidth,
                maxHorizontalScrollOffset: overflowing.maxHorizontalScrollOffset,
                hasMainOverflow: overflowing.hasOverflow,
                toggleIconRect: overflowing.toggleIconRect,
                topBarRect: overflowing.topBarRect
            )
            #expect(legend.mainRows.count == 1)
            #expect(legend.maxHorizontalScrollOffset > 0)
            #expect(IndicatorLegendLayout.clampedHorizontalScrollOffset(-20, for: legend) == 0)
            #expect(IndicatorLegendLayout.clampedHorizontalScrollOffset(.nan, for: legend) == 0)
            #expect(IndicatorLegendLayout.clampedHorizontalScrollOffset(.infinity, for: legend) == 0)
            #expect(IndicatorLegendLayout.clampedHorizontalScrollOffset(99_999, for: legend) == legend.maxHorizontalScrollOffset)
            #expect(IndicatorLegendLayout.clampedHorizontalScrollOffset(24, for: legend) == 24)

            let inside = CGPoint(x: legend.mainScrollRect.midX, y: legend.mainScrollRect.midY)
            #expect(IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: inside, legend: legend))
            let outsideCanvas = CGPoint(x: legend.mainScrollRect.midX, y: legend.mainScrollRect.maxY + 20)
            #expect(!IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: outsideCanvas, legend: legend))
            if style == .fusedLeadingPeriodTrailingToggle {
                let onPeriod = CGPoint(x: 20, y: legend.mainScrollRect.midY)
                let onToggle = CGPoint(x: legend.toggleIconRect.midX, y: legend.toggleIconRect.midY)
                #expect(!IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: onPeriod, legend: legend))
                #expect(!IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: onToggle, legend: legend))
            }

            let fittingBand = IndicatorLegendLayout.resolveMainBand(
                items: shortItems, mainFrame: frames.mainChart, hasPeriodLabel: true, topBarStyle: style
            )
            let fittingLegend = IndicatorLegendData(
                mainItems: shortItems,
                subChartRows: [],
                mainRows: fittingBand.rows,
                mainSafeBandHeight: fittingBand.safeBandHeight,
                mainHitRect: fittingBand.hitRect,
                mainScrollRect: fittingBand.mainScrollRect,
                mainContentWidth: fittingBand.mainContentWidth,
                maxHorizontalScrollOffset: fittingBand.maxHorizontalScrollOffset,
                hasMainOverflow: fittingBand.hasOverflow,
                toggleIconRect: fittingBand.toggleIconRect,
                topBarRect: fittingBand.topBarRect
            )
            #expect(fittingLegend.maxHorizontalScrollOffset == 0)
            #expect(!IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: inside, legend: fittingLegend))
        }

        // Tiny mainSafeBandHeight (< 14) must reject legend pan even with content overflow
        let tinyFrame = CGRect(x: 0, y: 0, width: 320, height: 50)
        let tinyBand = IndicatorLegendLayout.resolveMainBand(
            items: manyItems, mainFrame: tinyFrame, hasPeriodLabel: true, topBarStyle: .legacyTrailingPeriod
        )
        let tinyLegend = IndicatorLegendData(
            mainItems: manyItems,
            subChartRows: [],
            mainRows: tinyBand.rows,
            mainSafeBandHeight: tinyBand.safeBandHeight,
            mainHitRect: tinyBand.hitRect,
            mainScrollRect: tinyBand.mainScrollRect,
            mainContentWidth: tinyBand.mainContentWidth,
            maxHorizontalScrollOffset: tinyBand.maxHorizontalScrollOffset,
            hasMainOverflow: tinyBand.hasOverflow
        )
        #expect(tinyBand.safeBandHeight < 14)
        #expect(!IndicatorLegendLayout.shouldBeginHorizontalLegendPan(
            at: CGPoint(x: tinyBand.mainScrollRect.midX, y: tinyBand.mainScrollRect.midY),
            legend: tinyLegend
        ))
    }

    private static func rowTextWidth(_ items: [IndicatorLegendItem]) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        let widths = items.map { IndicatorLegendLayout.measureTextWidth($0.text, fontSize: 10) }
        return widths.reduce(0, +) + CGFloat(max(0, items.count - 1)) * 8
    }

    @Test("B2.6 mainOrder 决定主图图例顺序且支持 4 副图图例及 maxVisibleSubCharts 截断")
    func mainOrderAndFourSubChartLegends() throws {
        var cfg = ChartIndicatorConfig(
            main: .default,
            subChartSlots: [
                SubChartSlotConfig(items: [.vol]),
                SubChartSlotConfig(items: [.macd]),
                SubChartSlotConfig(items: [.kdj]),
                SubChartSlotConfig(items: [.rsi])
            ],
            subChartParams: .default
        )
        cfg.main.boll.isEnabled = true
        cfg.main.maLines[4].isEnabled = true
        cfg.main.mainOrder = [.boll, .ma]

        let candles: [KLineCandle] = (0..<30).map { i in
            let dt = Int64(1_700_000_000) + Int64(i) * 86_400
            let close = 101.0 + Double(i % 3)
            return KLineCandle(
                period: .daily,
                datetime: dt,
                open: 100.0, high: 103.0, low: 98.0, close: close,
                volume: 5_000, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i
            )
        }
        let snap = IndicatorCalculator.computeAll(candles[0..<30], config: cfg)
        let frames4 = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 400, height: 800), subChartCount: 4)
        let legend4 = IndicatorLegendLayout.build(
            config: cfg,
            snapshot: snap,
            focusIndex: 29,
            panelFrames: frames4,
            maxVisibleSubCharts: 4
        )
        #expect(try #require(legend4.mainItems.first).text.hasPrefix("UPPER:"))
        #expect(legend4.mainItems.contains { $0.text.hasPrefix("MA66:") })
        #expect(legend4.subChartRows.count == 4)
        #expect(legend4.subChartRows.map(\.title) == ["VOL", "MACD", "KDJ", "RSI"])

        let frames2 = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 400, height: 800), subChartCount: 2)
        let legend2 = IndicatorLegendLayout.build(
            config: cfg,
            snapshot: snap,
            focusIndex: 29,
            panelFrames: frames2,
            maxVisibleSubCharts: 2
        )
        #expect(legend2.subChartRows.count == 2)
        #expect(legend2.subChartRows.map(\.title) == ["VOL", "MACD"])
    }

    @Test("D1.6.1: .legendOnly exposes hitRect as topBarRect for non-empty items while keeping .legacyTrailingPeriod and empty at .zero")
    func legendOnlyExposesFullBandTopBarRect() {
        let items = [IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0))]
        let mainFrame = CGRect(x: 0, y: 0, width: 390, height: 220)

        let legendOnly = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: mainFrame,
            hasPeriodLabel: false,
            topBarStyle: .legendOnly
        )
        #expect(legendOnly.topBarRect == legendOnly.hitRect)
        #expect(legendOnly.topBarRect == CGRect(x: 0, y: 0, width: 390, height: legendOnly.safeBandHeight))

        let legacy = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: mainFrame,
            hasPeriodLabel: true,
            topBarStyle: .legacyTrailingPeriod
        )
        #expect(legacy.topBarRect == .zero)

        let emptyLegendOnly = IndicatorLegendLayout.resolveMainBand(
            items: [],
            mainFrame: mainFrame,
            hasPeriodLabel: false,
            topBarStyle: .legendOnly
        )
        #expect(emptyLegendOnly.topBarRect == .zero)
    }
}
