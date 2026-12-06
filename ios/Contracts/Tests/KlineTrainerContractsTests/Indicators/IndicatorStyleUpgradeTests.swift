import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("看盘指标自定义色值、7 线宽与 6 线型全链路测试")
struct IndicatorStyleUpgradeTests {

    private static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    private static func makeCandles(count: Int = 120) -> [KLineCandle] {
        (0..<count).map { idx in
            let wave = Double(idx / 15 % 2 == 0 ? 1 : -1)
            let base = 100.0 + Double(idx) * 0.35 + wave * 1.8
            return KLineCandle(
                period: .m3,
                datetime: Int64(idx) * 180,
                open: base - 0.3,
                high: base + 1.4,
                low: base - 1.2,
                close: base + 0.4,
                volume: 1000 + Int64(idx * 10),
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
    }

    private static func makeEngine(candles: [KLineCandle]) -> TrainingEngine {
        TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candles.count - 1),
            allCandles: [.m3: candles],
            maxTick: candles.count - 1,
            initialTick: candles.count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
    }

    @Test("自定义 Hex 色值、7 档线宽与 6 档线型在 ChartIndicatorConfig 中无损 Codable 往返")
    func customHexWidthsAndDashesRoundTrip() {
        var config = ChartIndicatorConfig.default
        config.main.maLines[0].isEnabled = true
        config.main.maLines[0].customColorHex = " #ff6600 "
        config.main.maLines[0].lineWidth = .extraThin
        config.main.maLines[0].dashStyle = .dashDotDot

        config.main.boll.isEnabled = true
        config.main.boll.upperStyle = IndicatorLineStyle(
            colorIndex: 1,
            customColorHex: "00cc88",
            lineWidth: .heavy,
            dashStyle: .longDashed
        )
        config.main.sar.isEnabled = true
        config.main.sar.pointStyle = IndicatorPointStyle(
            bullishColorIndex: 7,
            bearishColorIndex: 5,
            bullishCustomColorHex: "ee2244",
            bearishCustomColorHex: "#119977",
            sizeTier: .large
        )
        config.subChartParams.macd.difStyle = IndicatorLineStyle(
            colorIndex: 0,
            customColorHex: "#aa33ff",
            lineWidth: .thick,
            dashStyle: .dashDot
        )

        let json = config.encodeJSONString()
        #expect(json != nil)

        let decoded = ChartIndicatorConfig.decodeTolerant(from: json)
        #expect(decoded.main.maLines[0].customColorHex == "#FF6600")
        #expect(decoded.main.maLines[0].lineWidth == .extraThin)
        #expect(decoded.main.maLines[0].dashStyle == .dashDotDot)
        #expect(decoded.main.boll.upperStyle.customColorHex == "#00CC88")
        #expect(decoded.main.boll.upperStyle.lineWidth == .heavy)
        #expect(decoded.main.boll.upperStyle.dashStyle == .longDashed)
        #expect(decoded.main.sar.pointStyle.bullishCustomColorHex == "#EE2244")
        #expect(decoded.main.sar.pointStyle.bearishCustomColorHex == "#119977")
        #expect(decoded.subChartParams.macd.difStyle.customColorHex == "#AA33FF")
        #expect(decoded.subChartParams.macd.difStyle.lineWidth == .thick)
        #expect(decoded.subChartParams.macd.difStyle.dashStyle == .dashDot)
    }

    @Test("旧版无 customColorHex 字段与越界线宽/线型可安全容错解码")
    func legacyAndInvalidStyleFieldsDecodeSafely() {
        let legacyJSON = """
        {
          "main": {
            "nakedMode": false,
            "maLines": [{"slotIndex":0,"isEnabled":true,"period":5,"colorIndex":2,"lineWidth":2,"dashStyle":"dashed"}],
            "superTrend": {
              "isEnabled": true,
              "upStyle": {"colorIndex": 1, "customColorHex": "bad-hex", "lineWidth": 99, "dashStyle": "zigzag"}
            }
          }
        }
        """
        let decoded = ChartIndicatorConfig.decodeTolerant(from: legacyJSON)
        #expect(decoded.main.maLines[0].customColorHex == nil)
        #expect(decoded.main.maLines[0].lineWidth == .standard)
        #expect(decoded.main.maLines[0].dashStyle == .dashed)
        #expect(decoded.main.superTrend.upStyle.customColorHex == nil)
        #expect(decoded.main.superTrend.upStyle.lineWidth == SuperTrendConfig.default.upStyle.lineWidth)
        #expect(decoded.main.superTrend.upStyle.dashStyle == SuperTrendConfig.default.upStyle.dashStyle)
    }

    @Test("RenderStateBuilder 主图、副图与图例均解析 customColorHex 为 IndicatorColorRole.custom")
    func renderStateAndLegendResolveCustomColors() {
        let candles = Self.makeCandles()
        let engine = Self.makeEngine(candles: candles)

        var config = ChartIndicatorConfig.default
        config.main.maLines[4].customColorHex = "#12AB56"
        config.main.maLines[4].lineWidth = .heavy
        config.main.maLines[4].dashStyle = .dashDot
        config.main.boll.upperStyle.customColorHex = "#0099FF"
        config.main.sar.isEnabled = true
        config.main.sar.pointStyle.bullishCustomColorHex = "#FF1122"
        config.main.sar.pointStyle.bearishCustomColorHex = "#22CC66"
        config.subChart1 = .none
        config.subChart2 = .macd
        config.subChartParams.macd.difStyle.customColorHex = "#8844FF"
        config.subChartParams.macd.difStyle.lineWidth = .extraThin
        config.subChartParams.macd.difStyle.dashStyle = .dashDotDot
        engine.chartIndicatorConfig = config

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)

        let maColor = IndicatorColorPalette.parseHex("#12AB56")!
        let maLine = rs.mainOverlayData?.maPolylines.first
        #expect(maLine?.colorRole == .custom(maColor))
        #expect(maLine?.lineWidthPt == 4.0)
        #expect(maLine?.dashPattern == [7, 6, 1.5, 6])

        let upperColor = IndicatorColorPalette.parseHex("#0099FF")!
        #expect(rs.mainOverlayData?.bollPolylines.first?.colorRole == .custom(upperColor))

        let sarPoints = rs.mainOverlayData?.scatterGroups.first?.points ?? []
        #expect(!sarPoints.isEmpty)
        let allowedSARCodes = [
            IndicatorColorRole.custom(IndicatorColorPalette.parseHex("#FF1122")!),
            IndicatorColorRole.custom(IndicatorColorPalette.parseHex("#22CC66")!)
        ]
        #expect(sarPoints.allSatisfy { allowedSARCodes.contains($0.colorRole) })

        let difColor = IndicatorColorPalette.parseHex("#8844FF")!
        let difLine = rs.subCharts.first?.polylines.first
        #expect(difLine?.colorRole == .custom(difColor))
        #expect(difLine?.lineWidth == 0.75)
        #expect(difLine?.dashPattern == [7, 2.5, 1.5, 2.5, 1.5, 3])

        let legend = rs.indicatorLegend
        #expect(legend?.mainItems.contains { $0.colorRole == .custom(maColor) } == true)
        let subItems = legend?.subChartRows.first?.items ?? []
        #expect(subItems.contains { $0.colorRole == .custom(difColor) })
    }

    @Test("全 7 档线宽（含 4.0pt）在 .round 线帽光栅化下，5 种非实线型仍保留可见透明间隙")
    func nonSolidDashStylesPreserveVisibleGapsUnderRoundCapAcrossAllWidths() throws {
        let widthPxPerPt: [(CGFloat, Int, Int)] = [
            (1.0, 240, 24),
            (2.0, 480, 48),
            (2.5, 600, 60),
            (3.0, 720, 72)
        ]
        let nonSolid = IndicatorLineDashStyle.allCases.filter { $0 != .solid }
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for (scale, widthPx, heightPx) in widthPxPerPt {
            for width in IndicatorLineWidth.allCases {
                for style in nonSolid {
                    let pattern = try #require(style.dashPattern(displayScale: scale, lineWidthPt: width.lineWidthPt))
                    if width.lineWidthPt > 1.5 {
                        for idx in pattern.indices where !idx.isMultiple(of: 2) {
                            #expect(
                                pattern[idx] >= width.lineWidthPt + 2.0 - 1e-9,
                                "style=\(style) width=\(width.lineWidthPt) scale=\(scale) gap=\(pattern[idx]) 低于最小补偿间隙"
                            )
                        }
                    }
                    let ctx = try #require(CGContext(
                        data: nil,
                        width: widthPx,
                        height: heightPx,
                        bitsPerComponent: 8,
                        bytesPerRow: widthPx * 4,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ))
                    ctx.scaleBy(x: scale, y: scale)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.setLineWidth(width.lineWidthPt)
                    ctx.setLineDash(phase: 0, lengths: pattern)
                    ctx.move(to: CGPoint(x: 8, y: 12))
                    ctx.addLine(to: CGPoint(x: 232, y: 12))
                    ctx.strokePath()

                    let rawData = try #require(ctx.data)
                    let bytes = rawData.bindMemory(to: UInt8.self, capacity: widthPx * heightPx * 4)
                    let startX = Int(12 * scale)
                    let endX = Int(228 * scale)

                    var hasPainted = false
                    var hasClearGap = false
                    for xPx in startX..<endX {
                        var columnMaxAlpha: UInt8 = 0
                        for yPx in 0..<heightPx {
                            let alpha = bytes[(yPx * widthPx + xPx) * 4 + 3]
                            if alpha > columnMaxAlpha {
                                columnMaxAlpha = alpha
                            }
                        }
                        if columnMaxAlpha > 60 {
                            hasPainted = true
                        } else if columnMaxAlpha == 0 {
                            hasClearGap = true
                        }
                    }
                    #expect(hasPainted, "style=\(style) width=\(width.lineWidthPt) scale=\(scale) 未绘制出像素")
                    #expect(hasClearGap, "style=\(style) width=\(width.lineWidthPt) scale=\(scale) 在 .round 线帽下粘连成实线")
                }
            }
        }
    }

    @Test("4.0pt 极粗线宽下主图与副图渲染管线均按线宽扩展点线与双点划线间隙")
    func renderDataPropagatesWidthAwareDashPatternAtHeavyWidth() {
        let candles = Self.makeCandles()
        let engine = Self.makeEngine(candles: candles)

        var config = ChartIndicatorConfig.default
        config.main.maLines[0].isEnabled = true
        config.main.maLines[0].lineWidth = .heavy
        config.main.maLines[0].dashStyle = .dotted
        config.subChart1 = .macd
        config.subChart2 = .none
        config.subChartParams.macd.difStyle.lineWidth = .heavy
        config.subChartParams.macd.difStyle.dashStyle = .dashDotDot
        engine.chartIndicatorConfig = config

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        let maDash = rs.mainOverlayData?.maPolylines.first?.dashPattern ?? []
        #expect(!maDash.isEmpty)
        for idx in maDash.indices where !idx.isMultiple(of: 2) {
            #expect(maDash[idx] >= 6.0)
        }

        let difDash = rs.subCharts.first?.polylines.first?.dashPattern ?? []
        #expect(difDash.count == 6)
        for idx in difDash.indices where !idx.isMultiple(of: 2) {
            #expect(difDash[idx] >= 6.0)
        }
    }
}
