import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("TradePositionPreset & TradePositionPresetsConfig")
struct TradePositionPresetTests {

    @Test("default config matches legacy 5 tiers and constants")
    func defaultConfigAndLegacyDistinction() {
        #expect(TradePositionPresetsConfig.minCount == 1)
        #expect(TradePositionPresetsConfig.maxCount == 5)
        #expect(TradePositionPresetsConfig.default.presets == [
            .ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)
        ])
        #expect(TradePositionPresetsConfig.default.isDefault)
        #expect(TradePositionPresetsConfig(presets: [
            .ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)
        ]).isDefault)

        let reordered = TradePositionPresetsConfig(presets: [
            .ratio(0.4), .ratio(0.2), .ratio(0.6), .ratio(0.8), .ratio(1.0)
        ])
        let subset = TradePositionPresetsConfig(presets: [.ratio(0.2), .ratio(1.0)])
        let customFive = TradePositionPresetsConfig(presets: [
            .ratio(0.25), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)
        ])
        #expect(!reordered.isDefault)
        #expect(!subset.isDefault)
        #expect(!customFive.isDefault)
    }

    @Test("isValid enforces ratio, integer-yuan amount, and 100-lot shares boundaries")
    func presetValidityBoundaries() {
        let valid: [TradePositionPreset] = [
            .ratio(0.01), .ratio(0.29), .ratio(1.0),
            .amount(100), .amount(12_345), .amount(100_000_000),
            .shares(100), .shares(500), .shares(10_000_000)
        ]
        for preset in valid {
            #expect(preset.isValid)
        }

        let invalid: [TradePositionPreset] = [
            .ratio(0), .ratio(0.009), .ratio(0.01.nextDown), .ratio(-0.1),
            .ratio(1.001), .ratio(1.0.nextUp), .ratio(1.2),
            .ratio(.nan), .ratio(.infinity), .ratio(-.infinity),
            .amount(0), .amount(99), .amount(999.5), .amount(-100), .amount(100_000_001),
            .amount(.nan), .amount(.infinity), .amount(-.infinity),
            .shares(0), .shares(50), .shares(150), .shares(-100), .shares(10_000_100)
        ]
        for preset in invalid {
            #expect(!preset.isValid)
        }
    }

    @Test("normalized rounds ratios and amounts, rejects invalid shares/non-finite, preserves order on dedup, and truncates to 5")
    func normalizationDedupAndBounds() {
        let raw = TradePositionPresetsConfig(presets: [
            .ratio(.nan),
            .ratio(0.0),
            .ratio(1.2),
            .amount(-100),
            .amount(99),
            .amount(100_000_001),
            .amount(.infinity),
            .shares(150),
            .shares(0),
            .shares(-100),
            .shares(10_000_100),
            .amount(5_000.4),
            .ratio(0.254),
            .amount(5_000.2),      // 归并后与 5_000 重复，保序丢弃
            .shares(300),
            .ratio(0.251),         // 归并后与 0.25 重复，保序丢弃
            .amount(100),
            .shares(10_000_000),
            .ratio(1.0)            // 第 6 个有效唯一项，截断丢弃
        ])

        let normalized = raw.normalized()
        #expect(normalized.presets == [
            .amount(5_000),
            .ratio(0.25),
            .shares(300),
            .amount(100),
            .shares(10_000_000)
        ])
        #expect(!normalized.isDefault)
    }

    @Test("normalized falls back to default when empty or all invalid")
    func normalizationEmptyFallback() {
        #expect(TradePositionPresetsConfig(presets: []).normalized() == .default)
        let allInvalid = TradePositionPresetsConfig(presets: [
            .ratio(.nan), .amount(99), .shares(150), .ratio(-0.2), .amount(.infinity)
        ])
        #expect(allInvalid.normalized() == .default)
    }

    @Test("JSON encode round-trip and decodeTolerant fault tolerance")
    func jsonRoundTripAndTolerantDecoding() {
        let kinds: [TradePositionPresetKind] = [.ratio, .amount, .shares]
        #expect(kinds.map(\.rawValue) == ["ratio", "amount", "shares"])

        let custom = TradePositionPresetsConfig(presets: [
            .ratio(0.25), .amount(50_000), .shares(500)
        ])
        let encoded = custom.encodeJSONString()
        #expect(encoded != nil)
        #expect(TradePositionPresetsConfig.decodeTolerant(from: encoded) == custom)
        #expect(TradePositionPresetsConfig.decodeTolerant(from: TradePositionPresetsConfig.default.encodeJSONString()) == .default)

        #expect(TradePositionPresetsConfig.decodeTolerant(from: nil) == .default)
        #expect(TradePositionPresetsConfig.decodeTolerant(from: "") == .default)
        #expect(TradePositionPresetsConfig.decodeTolerant(from: "{not json") == .default)
        #expect(TradePositionPresetsConfig.decodeTolerant(from: "[]") == .default)

        let mixedJSON = """
        [
          {"kind":"unknown","value":100},
          {"kind":"shares","value":150},
          {"kind":"shares","value":"500"},
          {"kind":"ratio","value":0.334},
          {"kind":"amount","value":12345.6},
          {"kind":"ratio","value":0.33},
          {"kind":"shares","value":400}
        ]
        """
        #expect(TradePositionPresetsConfig.decodeTolerant(from: mixedJSON).presets == [
            .ratio(0.33), .amount(12_346), .shares(400)
        ])

        let onlyBadJSON = """
        [
          {"kind":"unknown","value":100},
          {"kind":"amount","value":50},
          {"kind":"shares","value":250}
        ]
        """
        #expect(TradePositionPresetsConfig.decodeTolerant(from: onlyBadJSON) == .default)
    }

    @Test("ratio midpoint normalization uses decimal half-up and respects shortest-decimal nextDown")
    func ratioDecimalMidpointAndNextDown() {
        let midpointJSON = """
        [
          {"kind":"ratio","value":0.145},
          {"kind":"ratio","value":0.285},
          {"kind":"ratio","value":0.565},
          {"kind":"ratio","value":0.575}
        ]
        """
        #expect(TradePositionPresetsConfig.decodeTolerant(from: midpointJSON).presets == [
            .ratio(0.15), .ratio(0.29), .ratio(0.57), .ratio(0.58)
        ])

        let belowMidpoints = TradePositionPresetsConfig(presets: [
            .ratio(0.145.nextDown),
            .ratio(0.285.nextDown),
            .ratio(0.565.nextDown),
            .ratio(0.575.nextDown)
        ]).normalized()
        #expect(belowMidpoints.presets == [
            .ratio(0.14), .ratio(0.28), .ratio(0.56), .ratio(0.57)
        ])
    }

    @Test("all 1...100 integer percent ratios normalize and JSON round-trip cleanly")
    func allIntegerPercentRatiosRoundTrip() {
        for pct in 1...100 {
            let ratio = Double(pct) / 100.0
            let config = TradePositionPresetsConfig(presets: [.ratio(ratio)])
            #expect(config.normalized() == config)
            let json = config.encodeJSONString()
            #expect(json != nil)
            #expect(TradePositionPresetsConfig.decodeTolerant(from: json) == config)
        }
    }
}
