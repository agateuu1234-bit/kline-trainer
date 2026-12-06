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
        #expect(norm1.main.maLines[0].colorIndex == 3)
        #expect(norm1.main.maLines[1].period == 500)
        #expect(norm1.main.maLines[1].colorIndex == 1)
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
}
