import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("RenderStateBuilder 动态指标装配、缓存命中与 0/1/2 副图压缩")
struct RenderStateBuilderIndicatorTests {

    private static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    private static func makeCandles(
        period: Period = .m3,
        count: Int = 200,
        legacyExtremeOverlay: Bool = false,
        offScreenSpikeAt: Int? = nil
    ) -> [KLineCandle] {
        (0..<count).map { i in
            let isSpike = (i == offScreenSpikeAt)
            let close = isSpike ? 5000.0 : (100.0 + sin(Double(i) * 0.2) * 2.0)
            let high = isSpike ? 5005.0 : (close + 1.0)
            let low = isSpike ? 4995.0 : (close - 1.0)
            return KLineCandle(
                period: period,
                datetime: Int64(i) * 180,
                open: close,
                high: high,
                low: low,
                close: close,
                volume: 1000 + Int64(i),
                amount: nil,
                ma66: legacyExtremeOverlay ? 9999.0 : nil,
                bollUpper: legacyExtremeOverlay ? 9999.0 : nil,
                bollMid: legacyExtremeOverlay ? 5000.0 : nil,
                bollLower: legacyExtremeOverlay ? 1.0 : nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
    }

    private static func makeEngine(candles: [KLineCandle], tick: Int = 180) -> TrainingEngine {
        TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candles.count - 1),
            allCandles: [.m3: candles],
            maxTick: candles.count - 1,
            initialTick: tick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
    }

    @Test("对称压缩：subChart1=.none 且 subChart2=.kdj 自动向上折叠为 75%/25% 1副图")
    func subChartCompactionZeroOneTwo() {
        let engine = Self.makeEngine(candles: Self.makeCandles())

        // 0 副图 -> 100% 主图
        var cfg0 = ChartIndicatorConfig.default
        cfg0.subChart1 = .none
        cfg0.subChart2 = .none
        engine.chartIndicatorConfig = cfg0
        let rs0 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs0.frames.mainChart.height == 600)
        #expect(rs0.frames.volumeChart.height == 0)
        #expect(rs0.frames.macdChart.height == 0)
        #expect(abs(rs0.frames.macdChart.maxY - Self.bounds.maxY) < 1e-6)
        #expect(rs0.subCharts.isEmpty)

        // subChart1 == .none && subChart2 == .kdj -> 1 副图 75%/25% 落在 volumeChart 区域
        var cfg1 = ChartIndicatorConfig.default
        cfg1.subChart1 = .none
        cfg1.subChart2 = .kdj
        engine.chartIndicatorConfig = cfg1
        let rs1 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(abs(rs1.frames.mainChart.height - 450) < 1e-6)
        #expect(abs(rs1.frames.volumeChart.height - 150) < 1e-6)
        #expect(rs1.frames.macdChart.height == 0)
        #expect(abs(rs1.frames.macdChart.maxY - Self.bounds.maxY) < 1e-6)
        #expect(rs1.subCharts.count == 1)
        #expect(rs1.subCharts[0].type == .kdj)
        #expect(rs1.subCharts[0].frame == rs1.frames.volumeChart)

        // 2 副图 -> 60%/15%/25%
        var cfg2 = ChartIndicatorConfig.default
        cfg2.subChart1 = .rsi
        cfg2.subChart2 = .wr
        engine.chartIndicatorConfig = cfg2
        let rs2 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs2.subCharts.count == 2)
        #expect(rs2.subCharts.map(\.type) == [.rsi, .wr])
        #expect(abs(rs2.frames.mainChart.height - 360) < 1e-6)
    }

    @Test("裸K模式（含非 partial 历史路径）彻底清除遗留 candle.ma66/bollUpper 撑高且 mainOverlayData==.empty")
    func nakedModeNonPartialIgnoresLegacyFields() {
        let engine = Self.makeEngine(candles: Self.makeCandles(legacyExtremeOverlay: true))
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = true
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs.mainOverlayData == .empty)
        #expect(rs.viewport.priceRange.max < 120.0)
        #expect(rs.viewport.priceRange.min > 80.0)
        #expect(rs.indicatorLegend?.mainItems.first?.text == "裸K")
    }

    @Test("屏外历史极值 MA/BOLL 不撑爆当前可见视口 PriceRange")
    func offScreenSpikeIsolatedFromVisiblePriceRange() {
        let engine = Self.makeEngine(candles: Self.makeCandles(count: 200, offScreenSpikeAt: 20), tick: 199)
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = false
        cfg.main.maLines[0].isEnabled = true // MA5
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs.viewport.startIndex > 50)
        #expect(rs.viewport.priceRange.max < 130.0)
    }

    @Test("PanelIndicatorCache 同帧命中且随配置与 partial 更新立即失效重算")
    func indicatorCacheHitAndInvalidation() {
        let m3 = Self.makeCandles(count: 100)
        let m15 = (0..<25).map { i in
            KLineCandle(
                period: .m15,
                datetime: m3[i * 4 + 3].datetime,
                open: 100,
                high: 102,
                low: 98,
                close: 101,
                volume: 4000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: nil,
                endGlobalIndex: i * 4 + 3
            )
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 99),
            allCandles: [.m3: m3, .m15: m15],
            maxTick: 99,
            initialTick: 80,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )

        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheMissCount == 1)
        #expect(engine.indicatorCache.cacheHitCount == 0)

        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheHitCount == 1)

        engine.chartIndicatorConfig.subChart1 = .atr
        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheMissCount == 2)
    }
}
