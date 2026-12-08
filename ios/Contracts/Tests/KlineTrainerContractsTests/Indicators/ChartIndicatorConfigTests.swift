import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("ChartIndicatorConfig 模型、规范化与容错解码")
struct ChartIndicatorConfigTests {

    @Test("默认值兼容老体验：MA66 与 BOLL(20, 2.0) 开启，6/6 均线槽位，VOL + MACD 双副图")
    func defaultValuesAndLegacyCompatibility() {
        let cfg = ChartIndicatorConfig.default
        #expect(cfg.main.nakedMode == false)
        #expect(cfg.main.maLines.count == 6)
        #expect(cfg.main.emaLines.count == 6)
        #expect(cfg.main.maLines.map(\.period) == [5, 10, 20, 60, 66, 120])
        #expect(cfg.main.maLines.map(\.isEnabled) == [false, false, false, false, true, false])
        #expect(cfg.main.emaLines.map(\.period) == [12, 26, 50, 100, 144, 200])
        #expect(cfg.main.emaLines.allSatisfy { !$0.isEnabled })
        #expect(cfg.main.boll == BOLLConfig(isEnabled: true, period: 20, multiplier: 2.0))
        #expect(cfg.subChart1 == .vol)
        #expect(cfg.subChart2 == .macd)
        #expect(cfg.activeSubCharts == [.vol, .macd])
        #expect(cfg.subChartCount == 2)
        #expect(cfg.subChartParams.macd == MACDParams(fast: 12, slow: 26, signal: 9))
        #expect(cfg.subChartParams.kdj == KDJParams(period: 9, kSmooth: 3, dSmooth: 3))
        #expect(cfg.subChartParams.rsi.lines.map(\.period) == [6, 12, 24])
        #expect(cfg.subChartParams.wr.lines.map(\.period) == [6, 10])
        #expect(cfg.subChartParams.atr == ATRParams(period: 14))
        #expect(cfg.subChartParams.obv == OBVParams(maEnabled: true, maPeriod: 30))
    }

    @Test("裸 K 模式有效叠加全部清空但保留原勾选")
    func nakedModePreservesSelections() {
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = true
        #expect(cfg.main.effectiveMALines.isEmpty)
        #expect(cfg.main.effectiveEMALines.isEmpty)
        #expect(cfg.main.effectiveBoll == nil)
        #expect(cfg.main.maLines[4].isEnabled == true)
        #expect(cfg.main.boll.isEnabled == true)
    }

    @Test("normalized() 幂等且正确夹取越界、NaN、槽位缺失/多余及 MACD fast >= slow")
    func normalizationAndIdempotence() {
        var raw = ChartIndicatorConfig(
            main: MainChartIndicatorConfig(
                nakedMode: false,
                maLines: [
                    MovingAverageLineConfig(slotIndex: 9, isEnabled: true, period: 0, colorIndex: -3),
                    MovingAverageLineConfig(slotIndex: 5, isEnabled: true, period: 999, colorIndex: 13)
                ],
                emaLines: (0..<9).map {
                    MovingAverageLineConfig(slotIndex: $0, isEnabled: $0 == 0, period: -5 + $0, colorIndex: $0)
                },
                boll: BOLLConfig(isEnabled: true, period: 1, multiplier: .nan)
            ),
            subChart1: .none,
            subChart2: .kdj,
            subChartParams: SubChartIndicatorParams(
                vol: VOLParams(maLines: []),
                macd: MACDParams(fast: 499, slow: 100, signal: 0),
                kdj: KDJParams(period: 0, kSmooth: 999, dSmooth: -1),
                rsi: RSIParams(lines: [MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 0, colorIndex: 0)]),
                wr: WRParams(lines: []),
                atr: ATRParams(period: 999),
                obv: OBVParams(maEnabled: false, maPeriod: 0)
            )
        )
        let norm1 = raw.normalized()
        let norm2 = norm1.normalized()
        #expect(norm1 == norm2)
        #expect(norm1.main.maLines.count == 6)
        #expect(norm1.main.maLines[0].slotIndex == 0)
        #expect(norm1.main.maLines[0].period == 1)
        #expect(norm1.main.maLines[0].colorIndex == 13)
        #expect(norm1.main.maLines[1].period == 500)
        #expect(norm1.main.maLines[1].colorIndex == 13)
        #expect(norm1.main.maLines[4].period == 66) // 补齐默认
        #expect(norm1.main.emaLines.count == 6)
        #expect(norm1.main.boll.period == 2)
        #expect(norm1.main.boll.multiplier == 2.0)
        #expect(norm1.activeSubCharts == [.kdj])
        #expect(norm1.subChartCount == 1)
        #expect(norm1.subChartParams.macd.fast == 499)
        #expect(norm1.subChartParams.macd.slow == 500)
        #expect(norm1.subChartParams.macd.signal == 1)
        #expect(norm1.subChartParams.kdj == KDJParams(period: 1, kSmooth: 100, dSmooth: 1))
        #expect(norm1.subChartParams.atr.period == 500)
        #expect(norm1.subChartParams.obv == OBVParams(maEnabled: false, maPeriod: 1))

        raw.main.boll.multiplier = 2.345
        #expect(raw.normalized().main.boll.multiplier == 2.35)
        raw.main.boll.multiplier = 9.9
        #expect(raw.normalized().main.boll.multiplier == 5.0)
    }

    @Test("decodeTolerant 容错矩阵：空串/坏JSON/未知枚举/布尔混入数字/局部字段损坏")
    func tolerantDecodeMatrix() {
        #expect(ChartIndicatorConfig.decodeTolerant(from: nil) == .default)
        #expect(ChartIndicatorConfig.decodeTolerant(from: "   ") == .default)
        #expect(ChartIndicatorConfig.decodeTolerant(from: "{bad json") == .default)
        #expect(ChartIndicatorConfig.decodeTolerant(from: "[1,2,3]") == .default)

        // 部分损坏：subChart1=unknown, maLines[0] period=true (bool!), maLines[1] valid period=13, boll.multiplier="nan"
        let partialCorruptJSON = """
        {
          "subChart1": "unknown_indicator",
          "subChart2": "rsi",
          "main": {
            "nakedMode": true,
            "maLines": [
              {"slotIndex": 0, "isEnabled": true, "period": true, "colorIndex": 0},
              {"slotIndex": 1, "isEnabled": true, "period": 13, "colorIndex": 1},
              "garbage_slot"
            ],
            "boll": {
              "isEnabled": false,
              "period": 30,
              "multiplier": "invalid"
            }
          },
          "subChartParams": {
            "macd": {"fast": 5, "slow": 3, "signal": true},
            "atr": {"period": 21}
          }
        }
        """
        let decoded = ChartIndicatorConfig.decodeTolerant(from: partialCorruptJSON)
        #expect(decoded.subChart1 == .vol) // 未知枚举回落默认 .vol
        #expect(decoded.subChart2 == .rsi) // 合法保留
        #expect(decoded.main.nakedMode == true)
        #expect(decoded.main.maLines[0].isEnabled == true)
        #expect(decoded.main.maLines[0].period == 5) // bool 混淆数字被拒绝，仅 period 回落默认 5
        #expect(decoded.main.maLines[1].period == 13)
        #expect(decoded.main.maLines[1].isEnabled == true)
        #expect(decoded.main.maLines[2].period == 20) // garbage 槽位回落默认
        #expect(decoded.main.boll.isEnabled == false)
        #expect(decoded.main.boll.period == 30)
        #expect(decoded.main.boll.multiplier == 2.0) // 字符串回落默认
        #expect(decoded.subChartParams.macd.fast == 5)
        #expect(decoded.subChartParams.macd.slow == 6) // fast=5, raw slow=3 被夹取至 (fast + 1)...500 => 6
        #expect(decoded.subChartParams.macd.signal == 9) // bool 混淆数字回落默认
        #expect(decoded.subChartParams.atr.period == 21)
    }

    @Test("encodeJSONString 与 decodeTolerant 无损往返及摘要文案")
    func jsonRoundTripAndSummaries() throws {
        var cfg = ChartIndicatorConfig.default
        cfg.main.maLines[0].isEnabled = true
        cfg.main.maLines[0].period = 8
        cfg.subChart1 = .kdj
        cfg.subChart2 = .none
        let encoded = try #require(cfg.encodeJSONString())
        let decoded = ChartIndicatorConfig.decodeTolerant(from: encoded)
        #expect(decoded == cfg.normalized())
        #expect(decoded.layoutRatioSummary() == "1副图: 75%主图 + 25%副图")
        #expect(decoded.settingsRowSummary().contains("MA8"))

        var zeroSub = ChartIndicatorConfig.default
        zeroSub.main.nakedMode = true
        zeroSub.subChart1 = .none
        zeroSub.subChart2 = .none
        #expect(zeroSub.settingsRowSummary() == "纯裸K · 0副图")
        #expect(zeroSub.layoutRatioSummary() == "0副图: 100%主图")
    }

    @Test("B2 存量 JSON 无损迁移：保留 MA66/colorIndex/副图槽位并补全 v2 默认样式与新指标")
    func legacyB2JSONLosslessMigration() {
        let legacyB2JSON = """
        {
          "subChart1": "macd",
          "subChart2": "kdj",
          "main": {
            "nakedMode": false,
            "maLines": [
              {"slotIndex": 0, "isEnabled": false, "period": 5, "colorIndex": 0},
              {"slotIndex": 1, "isEnabled": false, "period": 10, "colorIndex": 1},
              {"slotIndex": 2, "isEnabled": false, "period": 20, "colorIndex": 2},
              {"slotIndex": 3, "isEnabled": false, "period": 60, "colorIndex": 3},
              {"slotIndex": 4, "isEnabled": true, "period": 66, "colorIndex": 4},
              {"slotIndex": 5, "isEnabled": false, "period": 120, "colorIndex": 5}
            ],
            "emaLines": [
              {"slotIndex": 0, "isEnabled": true, "period": 15, "colorIndex": 5}
            ],
            "boll": {
              "isEnabled": true,
              "period": 21,
              "multiplier": 2.5
            }
          },
          "subChartParams": {
            "macd": {"fast": 8, "slow": 17, "signal": 9}
          }
        }
        """

        let decoded = ChartIndicatorConfig.decodeTolerant(from: legacyB2JSON)
        #expect(decoded.subChart1 == .macd)
        #expect(decoded.subChart2 == .kdj)
        #expect(decoded.main.maLines[4].isEnabled == true)
        #expect(decoded.main.maLines[4].period == 66)
        #expect(decoded.main.maLines[4].colorIndex == 4)
        #expect(decoded.main.maLines[4].lineWidth == .standard)
        #expect(decoded.main.maLines[4].dashStyle == .solid)
        #expect(decoded.main.emaLines[0].isEnabled == true)
        #expect(decoded.main.emaLines[0].period == 15)
        #expect(decoded.main.emaLines[0].colorIndex == 5)
        #expect(decoded.main.boll.period == 21)
        #expect(decoded.main.boll.multiplier == 2.5)
        #expect(decoded.main.boll.upperStyle == IndicatorLineStyle.default(colorIndex: 4, lineWidth: .standard, dashStyle: .dashed))
        #expect(decoded.main.boll.midStyle == IndicatorLineStyle.default(colorIndex: 1, lineWidth: .standard, dashStyle: .solid))
        #expect(decoded.main.boll.lowerStyle == IndicatorLineStyle.default(colorIndex: 2, lineWidth: .standard, dashStyle: .dashed))
        #expect(decoded.main.wmaLines == MainChartIndicatorConfig.defaultWMASlots)
        #expect(decoded.main.temaLines == MainChartIndicatorConfig.defaultTEMASlots)
        #expect(decoded.main.hmaLines == MainChartIndicatorConfig.defaultHMASlots)
        #expect(decoded.main.bbi == .default)
        #expect(decoded.main.sar == .default)
        #expect(decoded.main.superTrend == .default)
        #expect(decoded.main.kc == .default)
        #expect(decoded.main.dc == .default)
        #expect(decoded.main.env == .default)
        #expect(decoded.main.vwap == .default)
        #expect(decoded.subChartParams.macd.fast == 8)
        #expect(decoded.subChartParams.macd.slow == 17)
        #expect(decoded.subChartParams.macd.difStyle == IndicatorLineStyle.default(colorIndex: 6))
        #expect(decoded.subChartParams.macd.deaStyle == IndicatorLineStyle.default(colorIndex: 0))
        #expect(decoded.subChartParams.cci == .default)
        #expect(decoded.subChartParams.dmi == .default)
        #expect(decoded.subChartParams.emv == .default)
    }

    @Test("局部字段损坏容错恢复：不破坏相邻有效字段与 v2 样式")
    func partialCorruptionRecoveryPreservesSiblings() {
        let json = """
        {
          "subChart1": "cci",
          "subChart2": "unknown_sub_v99",
          "main": {
            "maLines": [
              {"slotIndex": 0, "isEnabled": true, "period": 7, "colorIndex": 14, "lineWidth": 99, "dashStyle": "dotted"}
            ],
            "boll": {
              "isEnabled": true,
              "period": 25,
              "multiplier": "NaN",
              "upperStyle": {"colorIndex": "bad", "lineWidth": 4, "dashStyle": "solid"}
            },
            "sar": {
              "isEnabled": true,
              "afStep": "NaN",
              "afMax": 0.25,
              "pointStyle": {"bullishColorIndex": 11, "bearishColorIndex": "bad", "sizeTier": 4}
            },
            "vwap": {
              "isEnabled": true,
              "mode": "invalid_mode",
              "rollingPeriod": 30
            }
          },
          "subChartParams": {
            "macd": {"fast": "bad_type", "slow": 30, "signal": 11, "difStyle": {"colorIndex": 9, "lineWidth": 3, "dashStyle": "dashed"}},
            "dmi": {"diPeriod": 20, "adxPeriod": false}
          }
        }
        """

        let decoded = ChartIndicatorConfig.decodeTolerant(from: json)
        #expect(decoded.subChart1 == .cci)
        #expect(decoded.subChart2 == .macd)
        #expect(decoded.main.maLines[0].period == 7)
        #expect(decoded.main.maLines[0].colorIndex == 14)
        #expect(decoded.main.maLines[0].lineWidth == .standard)
        #expect(decoded.main.maLines[0].dashStyle == .dotted)
        #expect(decoded.main.boll.period == 25)
        #expect(decoded.main.boll.multiplier == BOLLConfig.default.multiplier)
        #expect(decoded.main.boll.upperStyle == IndicatorLineStyle(colorIndex: 4, lineWidth: .bold, dashStyle: .solid))
        #expect(decoded.main.sar.isEnabled == true)
        #expect(decoded.main.sar.afStep == SARConfig.default.afStep)
        #expect(decoded.main.sar.afMax == 0.25)
        #expect(decoded.main.sar.pointStyle == IndicatorPointStyle(bullishColorIndex: 11, bearishColorIndex: 5, sizeTier: .large))
        #expect(decoded.main.vwap.isEnabled == true)
        #expect(decoded.main.vwap.mode == .sessionDaily)
        #expect(decoded.main.vwap.rollingPeriod == 30)
        #expect(decoded.subChartParams.macd.fast == MACDParams.default.fast)
        #expect(decoded.subChartParams.macd.slow == 30)
        #expect(decoded.subChartParams.macd.signal == 11)
        #expect(decoded.subChartParams.macd.difStyle == IndicatorLineStyle(colorIndex: 9, lineWidth: .medium, dashStyle: .dashed))
        #expect(decoded.subChartParams.dmi.diPeriod == 20)
        #expect(decoded.subChartParams.dmi.adxPeriod == DMIParams.default.adxPeriod)
    }

    @Test("v2 定制样式（线宽/线型/16色/SAR点径）与全 35 指标编码解码严格幂等")
    func v2StyleCustomizationRoundTripAndColorNormalization() throws {
        #expect(ChartIndicatorConfig.normalizeColorIndex(-1) == 15)
        #expect(ChartIndicatorConfig.normalizeColorIndex(14) == 14)
        #expect(ChartIndicatorConfig.normalizeColorIndex(16) == 0)

        var cfg = ChartIndicatorConfig.default
        cfg.main.maLines[0] = MovingAverageLineConfig(
            slotIndex: 0,
            isEnabled: true,
            period: 13,
            colorIndex: 14,
            lineWidth: .bold,
            dashStyle: .dotted
        )
        cfg.main.wmaLines[0].isEnabled = true
        cfg.main.wmaLines[0].lineWidth = .medium
        cfg.main.sar = SARConfig(
            isEnabled: true,
            afStep: 0.025,
            afMax: 0.25,
            pointStyle: IndicatorPointStyle(bullishColorIndex: 9, bearishColorIndex: 11, sizeTier: .large)
        )
        cfg.main.superTrend.isEnabled = true
        cfg.main.superTrend.upStyle = IndicatorLineStyle(colorIndex: 12, lineWidth: .bold, dashStyle: .dashed)
        cfg.main.vwap = VWAPConfig(
            isEnabled: true,
            mode: .rolling,
            rollingPeriod: 34,
            lineStyle: IndicatorLineStyle(colorIndex: 15, lineWidth: .thin, dashStyle: .dotted)
        )
        cfg.subChart1 = .stochRSI
        cfg.subChart2 = .cr
        cfg.subChartParams.stochRSI.rsiPeriod = 21
        cfg.subChartParams.stochRSI.kStyle = IndicatorLineStyle(colorIndex: 13, lineWidth: .bold, dashStyle: .solid)
        cfg.subChartParams.cr.ma3Period = 60
        cfg.subChartParams.dma = DMAParams(shortPeriod: 20, longPeriod: 10, signalPeriod: 5)

        let json = try #require(cfg.encodeJSONString())
        let decoded = ChartIndicatorConfig.decodeTolerant(from: json)
        #expect(decoded == cfg.normalized())
        #expect(decoded.main.maLines[0].lineWidth == .bold)
        #expect(decoded.main.maLines[0].dashStyle == .dotted)
        #expect(decoded.main.maLines[0].colorIndex == 14)
        #expect(decoded.main.sar.pointStyle.sizeTier == .large)
        #expect(decoded.subChartParams.dma.longPeriod == 21)

        var naked = decoded
        naked.main.nakedMode = true
        #expect(naked.main.effectiveWMALines.isEmpty)
        #expect(naked.main.effectiveSAR == nil)
        #expect(naked.main.effectiveSuperTrend == nil)
        #expect(naked.main.effectiveVWAP == nil)
        #expect(naked.main.sar.isEnabled == true)

        #expect(MemoryLayout<MainChartIndicatorConfig>.size == MemoryLayout<Int>.size)
        #expect(MemoryLayout<SubChartIndicatorParams>.size == MemoryLayout<Int>.size)
        #expect(MemoryLayout<ChartIndicatorConfig>.stride <= 32)
        #expect(MemoryLayout<AppSettings>.stride <= 256)

        var cowCopy = cfg
        cowCopy.main.nakedMode.toggle()
        cowCopy.subChartParams.macd.fast += 1
        #expect(cowCopy.main.nakedMode != cfg.main.nakedMode)
        #expect(cowCopy.subChartParams.macd.fast != cfg.subChartParams.macd.fast)
    }

    @Test("单指标重置仅还原目标指标，不影响其余主副图与槽位绑定")
    func singleIndicatorResetIsolation() {
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = true
        cfg.main.maLines[0] = MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 8, colorIndex: 14, lineWidth: .bold, dashStyle: .dashed)
        cfg.main.emaLines[0] = MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 18, colorIndex: 9, lineWidth: .medium, dashStyle: .dotted)
        cfg.main.sar.isEnabled = true
        cfg.main.sar.afStep = 0.04
        cfg.subChart1 = .dmi
        cfg.subChart2 = .macd
        cfg.subChartParams.dmi.diPeriod = 21
        cfg.subChartParams.dmi.adxPeriod = 12
        cfg.subChartParams.macd.fast = 6

        cfg.resetMainIndicator(.ma)
        #expect(cfg.main.maLines == MainChartIndicatorConfig.defaultMASlots)
        #expect(cfg.main.nakedMode == true)
        #expect(cfg.main.emaLines[0].period == 18)
        #expect(cfg.main.emaLines[0].colorIndex == 9)
        #expect(cfg.main.sar.isEnabled == true)
        #expect(cfg.main.sar.afStep == 0.04)
        #expect(cfg.subChartParams.dmi.diPeriod == 21)

        cfg.resetSubChartIndicator(.dmi)
        #expect(cfg.subChartParams.dmi == .default)
        #expect(cfg.subChart1 == .dmi)
        #expect(cfg.subChart2 == .macd)
        #expect(cfg.subChartParams.macd.fast == 6)

        cfg.resetSubChartIndicator(.none)
        #expect(cfg.subChartParams.macd.fast == 6)
    }

    @Test("均线组总开关语义：关闭保留周期样式；全关后重开 MA 点亮 MA66 槽位，WMA/EMA 点亮首槽位")
    func groupToggleSemantics() {
        var main = MainChartIndicatorConfig.default
        main.maLines[0].period = 8
        main.maLines[0].lineWidth = .bold
        main.maLines[0].isEnabled = true

        #expect(main.isMainEnabled(.ma) == true)
        main.setMainEnabled(.ma, false)
        #expect(main.isMainEnabled(.ma) == false)
        #expect(main.maLines.allSatisfy { !$0.isEnabled })
        #expect(main.maLines[0].period == 8)
        #expect(main.maLines[0].lineWidth == .bold)

        main.setMainEnabled(.ma, true)
        #expect(main.isMainEnabled(.ma) == true)
        #expect(main.maLines[4].isEnabled == true)
        #expect(main.maLines[4].period == 66)
        #expect(main.maLines[0].isEnabled == false)

        #expect(main.isMainEnabled(.wma) == false)
        main.setMainEnabled(.wma, true)
        #expect(main.isMainEnabled(.wma) == true)
        #expect(main.wmaLines[0].isEnabled == true)
        #expect(main.wmaLines[0].period == 5)

        main.setMainEnabled(.sar, true)
        #expect(main.isMainEnabled(.sar) == true)
        #expect(main.sar.isEnabled == true)
    }
}

@Suite("IndicatorNumericInputRow 直输解析与钳制")
struct IndicatorNumericInputConfigTests {

    @Test("IndicatorNumericInputRow 整数直输解析、范围钳制与非法输入回落")
    func numericInputParseAndClampInt() {
        let range = 2...500
        #expect(IndicatorNumericInputRow.parseAndClampInt("20", fallback: 10, range: range) == 20)
        #expect(IndicatorNumericInputRow.parseAndClampInt("  66 \n", fallback: 10, range: range) == 66)
        #expect(IndicatorNumericInputRow.parseAndClampInt("0", fallback: 10, range: range) == 2)
        #expect(IndicatorNumericInputRow.parseAndClampInt("-15", fallback: 10, range: range) == 2)
        #expect(IndicatorNumericInputRow.parseAndClampInt("999", fallback: 10, range: range) == 500)
        #expect(IndicatorNumericInputRow.parseAndClampInt("", fallback: 14, range: range) == 14)
        #expect(IndicatorNumericInputRow.parseAndClampInt("   ", fallback: 14, range: range) == 14)
        #expect(IndicatorNumericInputRow.parseAndClampInt("abc", fallback: 14, range: range) == 14)
        #expect(IndicatorNumericInputRow.parseAndClampInt("12.5", fallback: 14, range: range) == 14)
        #expect(IndicatorNumericInputRow.parseAndClampInt("999999999999999999999", fallback: 14, range: range) == 14)
        #expect(IndicatorNumericInputRow.parseAndClampInt("bad", fallback: 1, range: range) == 2)
    }

    @Test("IndicatorNumericInputRow 浮点直输解析、精度规整、NaN/Inf 拒收与回落")
    func numericInputParseAndClampDouble() {
        let bollRange = BOLLConfig.minMultiplier...BOLLConfig.maxMultiplier
        #expect(IndicatorNumericInputRow.parseAndClampDouble("2.5", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.5)
        #expect(IndicatorNumericInputRow.parseAndClampDouble(" 2.345 ", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.35)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("0.01", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 0.1)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("-3.0", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 0.1)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("12.8", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 5.0)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.0)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("abc", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.0)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("NaN", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.0)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("inf", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.0)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("-Infinity", fallback: 2.0, range: bollRange, decimalPlaces: 2) == 2.0)

        let sarStepRange = SARConfig.minAFStep...SARConfig.maxAFStep
        #expect(IndicatorNumericInputRow.parseAndClampDouble("0.025", fallback: 0.02, range: sarStepRange, decimalPlaces: 3) == 0.025)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("0.0246", fallback: 0.02, range: sarStepRange, decimalPlaces: 3) == 0.025)
        #expect(IndicatorNumericInputRow.parseAndClampDouble("0.001", fallback: 0.02, range: sarStepRange, decimalPlaces: 3) == 0.005)
    }

    @Test("IndicatorNumericInputRow 在逗号小数 locale（fr_FR）下正确解析、夹取检测与格式化")
    func numericInputCommaDecimalLocaleFrFR() {
        let frLocale = Locale(identifier: "fr_FR")
        let bollRange = BOLLConfig.minMultiplier...BOLLConfig.maxMultiplier

        #expect(IndicatorNumericInputRow.parseLocalizedDouble("2,5", locale: frLocale) == 2.5)
        #expect(IndicatorNumericInputRow.parseLocalizedDouble("99,9", locale: frLocale) == 99.9)
        #expect(IndicatorNumericInputRow.parseLocalizedDouble("2.5", locale: frLocale) == 2.5)
        #expect(IndicatorNumericInputRow.parseLocalizedDouble("abc", locale: frLocale) == nil)
        #expect(IndicatorNumericInputRow.parseLocalizedDouble("NaN", locale: frLocale) == nil)

        #expect(
            IndicatorNumericInputRow.parseAndClampDouble(
                "2,5", fallback: 2.0, range: bollRange, decimalPlaces: 2, locale: frLocale
            ) == 2.5
        )
        let clampedHigh = IndicatorNumericInputRow.parseAndClampDouble(
            "99,9", fallback: 2.0, range: bollRange, decimalPlaces: 2, locale: frLocale
        )
        #expect(clampedHigh == 5.0)
        let rawHigh = IndicatorNumericInputRow.parseLocalizedDouble("99,9", locale: frLocale)
        #expect(rawHigh.map { abs($0 - clampedHigh) > 1e-6 } == true)

        #expect(IndicatorNumericInputRow.formatDouble(2.5, decimalPlaces: 2, locale: frLocale) == "2,5")
        #expect(IndicatorNumericInputRow.formatDouble(2.0, decimalPlaces: 2, locale: frLocale) == "2,0")
        #expect(IndicatorNumericInputRow.formatDouble(2.5, decimalPlaces: 2, locale: Locale(identifier: "en_US")) == "2.5")
    }

    @Test("B2.6 4槽位多选排序与旧版单槽 JSON 无损迁移兼容")
    func b26FourSlotsMainOrderAndLegacyMigration() throws {
        var cfg = ChartIndicatorConfig.default
        cfg.main.mainOrder = [.boll, .ma, .ema] // partial -> normalized appends remaining 10 cases
        cfg.subChartSlots = [
            SubChartSlotConfig(items: [.macd, .vol, .macd, .none]),
            SubChartSlotConfig(items: [.kdj, .rsi]),
            SubChartSlotConfig(items: [.cci]),
            SubChartSlotConfig(items: [.wr, .bias])
        ]
        let norm = cfg.normalized()
        #expect(norm.main.mainOrder.count == MainIndicatorType.allCases.count)
        #expect(Array(norm.main.mainOrder.prefix(3)) == [.boll, .ma, .ema])
        #expect(norm.subChartSlots[0].items == [.macd, .vol])
        #expect(norm.subChartSlots[1].items == [.kdj, .rsi])
        #expect(norm.subChartSlots[2].items == [.cci])
        #expect(norm.subChartSlots[3].items == [.wr, .bias])
        #expect(norm.subChartCount == 4)
        #expect(norm.layoutRatioSummary().contains("4副图"))

        let json = try #require(norm.encodeJSONString())
        let roundTrip = ChartIndicatorConfig.decodeTolerant(from: json)
        #expect(roundTrip == norm)

        // Legacy 2-slot JSON without mainOrder or subChartSlots
        let legacyJSON = """
        {
          "subChart1": "obv",
          "subChart2": "none",
          "main": { "nakedMode": false },
          "subChartParams": {}
        }
        """
        let migrated = ChartIndicatorConfig.decodeTolerant(from: legacyJSON)
        #expect(migrated.main.mainOrder == MainIndicatorType.allCases)
        #expect(migrated.subChartSlots.count == 4)
        #expect(migrated.subChartSlots[0].items == [.obv])
        #expect(migrated.subChartSlots[1].items.isEmpty)
        #expect(migrated.subChartSlots[2].items.isEmpty)
        #expect(migrated.subChartSlots[3].items.isEmpty)
        #expect(migrated.subChart1 == .obv)
        #expect(migrated.subChart2 == .none)
    }

    @Test("主图指标 toggle / move / disableAll 保持顺序稳定且 13 项唯一归一化")
    func mainIndicatorOrderOperationsMaintainUniqueNormalizedOrder() {
        var config = MainChartIndicatorConfig.default
        // Default has .ma, .ema, .boll? Let's verify exact toggle/move/disableAll invariants cleanly.
        config.disableAllMainIndicators()
        #expect(config.enabledMainTypesInOrder.isEmpty)
        #expect(config.mainOrder.count == MainIndicatorType.allCases.count)
        #expect(Set(config.mainOrder) == Set(MainIndicatorType.allCases))

        // Toggle on in specific sequence -> each newly enabled item appends to enabled list
        config.toggleMainIndicator(.boll)
        config.toggleMainIndicator(.ma)
        config.toggleMainIndicator(.vwap)
        #expect(config.enabledMainTypesInOrder == [.boll, .ma, .vwap])
        #expect(config.mainOrder.count == MainIndicatorType.allCases.count)
        #expect(Set(config.mainOrder) == Set(MainIndicatorType.allCases))

        // Move item from index 2 (.vwap) to index 0
        config.moveEnabledMainIndicators(from: IndexSet(integer: 2), to: 0)
        #expect(config.enabledMainTypesInOrder == [.vwap, .boll, .ma])
        #expect(config.mainOrder.count == MainIndicatorType.allCases.count)
        #expect(Set(config.mainOrder) == Set(MainIndicatorType.allCases))

        // Move item from index 0 (.vwap) to end (3)
        config.moveEnabledMainIndicators(from: IndexSet(integer: 0), to: 3)
        #expect(config.enabledMainTypesInOrder == [.boll, .ma, .vwap])

        // Toggle off middle item (.ma)
        config.toggleMainIndicator(.ma)
        #expect(config.isMainEnabled(.ma) == false)
        #expect(config.enabledMainTypesInOrder == [.boll, .vwap])
        #expect(config.mainOrder.count == MainIndicatorType.allCases.count)
        #expect(Set(config.mainOrder) == Set(MainIndicatorType.allCases))
    }
}
