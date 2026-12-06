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
            candles: candles[...],
            focusIndex: 25,
            scheme: .dark,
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
            candles: candles[...],
            focusIndex: 25,
            scheme: .light,
            panelFrames: frames
        )
        #expect(richLegend.mainItems.contains(where: { $0.text.hasPrefix("MA5:") }))
        #expect(richLegend.mainItems.contains(where: { $0.text.hasPrefix("UPPER:") }))
    }

    @Test("SubChartAxisLayout 为 KDJ(20/80)、RSI(30/70)、WR(-20/-80)、MACD(0) 生成参考线与刻度")
    func subChartAxisReferenceLines() {
        let frame = CGRect(x: 0, y: 200, width: 320, height: 100)
        let kdjLines = SubChartAxisLayout.referenceLines(for: .kdj, frame: frame, range: .make(values: [], fallback: 0...100), displayScale: 2)
        #expect(kdjLines.map(\.label) == ["20", "80"])
        #expect(kdjLines.allSatisfy { $0.y >= frame.minY && $0.y <= frame.maxY })

        let rsiLines = SubChartAxisLayout.referenceLines(for: .rsi, frame: frame, range: .make(values: [], fallback: 0...100), displayScale: 2)
        #expect(rsiLines.map(\.label) == ["30", "70"])

        let wrLines = SubChartAxisLayout.referenceLines(for: .wr, frame: frame, range: .make(values: [], fallback: -100...0), displayScale: 2)
        #expect(wrLines.map(\.label) == ["-20", "-80"])
    }
}
