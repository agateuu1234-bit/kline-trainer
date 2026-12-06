import CoreFoundation
import Foundation
import os.log

public extension ChartIndicatorConfig {
    private static let codingLogger = Logger(subsystem: "kline.trainer", category: "chart-indicators")

    func encodeJSONString() -> String? {
        let normalizedSelf = normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalizedSelf) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decodeTolerant(from raw: String?) -> ChartIndicatorConfig {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return .default }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            codingLogger.warning("decodeTolerant: malformed root JSON for chart_indicator_config; using default")
            return .default
        }
        return ChartIndicatorConfig(
            main: decodeMain(root["main"]),
            subChart1: decodeSubType(root["subChart1"], fallback: .vol),
            subChart2: decodeSubType(root["subChart2"], fallback: .macd),
            subChartParams: decodeSubParams(root["subChartParams"])
        ).normalized()
    }
}

private extension ChartIndicatorConfig {
    static func decodeMain(_ raw: Any?) -> MainChartIndicatorConfig {
        let def = MainChartIndicatorConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        let nakedMode = decodeStrictBool(dict["nakedMode"]) ?? def.nakedMode
        let maLines = decodeSlots(dict["maLines"], defaults: def.maLines)
        let emaLines = decodeSlots(dict["emaLines"], defaults: def.emaLines)
        let boll = decodeBoll(dict["boll"])
        return MainChartIndicatorConfig(
            nakedMode: nakedMode,
            maLines: maLines,
            emaLines: emaLines,
            boll: boll
        )
    }

    static func decodeBoll(_ raw: Any?) -> BOLLConfig {
        let def = BOLLConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return BOLLConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            period: decodeStrictInt(dict["period"]) ?? def.period,
            multiplier: decodeStrictFiniteDouble(dict["multiplier"]) ?? def.multiplier
        )
    }

    static func decodeSubParams(_ raw: Any?) -> SubChartIndicatorParams {
        let def = SubChartIndicatorParams.default
        guard let dict = raw as? [String: Any] else { return def }
        let obvDict = dict["obv"] as? [String: Any]
        let obv = OBVParams(
            maEnabled: decodeStrictBool(obvDict?["maEnabled"]) ?? def.obv.maEnabled,
            maPeriod: decodeStrictInt(obvDict?["maPeriod"]) ?? def.obv.maPeriod
        )
        let atrDict = dict["atr"] as? [String: Any]
        let atr = ATRParams(period: decodeStrictInt(atrDict?["period"]) ?? def.atr.period)
        let volDict = dict["vol"] as? [String: Any]
        let rsiDict = dict["rsi"] as? [String: Any]
        let wrDict = dict["wr"] as? [String: Any]
        return SubChartIndicatorParams(
            vol: VOLParams(maLines: decodeSlots(volDict?["maLines"], defaults: def.vol.maLines)),
            macd: decodeMACD(dict["macd"]),
            kdj: decodeKDJ(dict["kdj"]),
            rsi: RSIParams(lines: decodeSlots(rsiDict?["lines"], defaults: def.rsi.lines)),
            wr: WRParams(lines: decodeSlots(wrDict?["lines"], defaults: def.wr.lines)),
            atr: atr,
            obv: obv
        )
    }

    static func decodeMACD(_ raw: Any?) -> MACDParams {
        let def = MACDParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return MACDParams(
            fast: decodeStrictInt(dict["fast"]) ?? def.fast,
            slow: decodeStrictInt(dict["slow"]) ?? def.slow,
            signal: decodeStrictInt(dict["signal"]) ?? def.signal
        )
    }

    static func decodeKDJ(_ raw: Any?) -> KDJParams {
        let def = KDJParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return KDJParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            kSmooth: decodeStrictInt(dict["kSmooth"]) ?? def.kSmooth,
            dSmooth: decodeStrictInt(dict["dSmooth"]) ?? def.dSmooth
        )
    }

    static func decodeSlots(
        _ raw: Any?,
        defaults: [MovingAverageLineConfig]
    ) -> [MovingAverageLineConfig] {
        guard let array = raw as? [Any] else { return defaults }
        return defaults.indices.map { idx in
            let fallback = defaults[idx]
            guard idx < array.count, let dict = array[idx] as? [String: Any] else {
                return fallback
            }
            return MovingAverageLineConfig(
                slotIndex: fallback.slotIndex,
                isEnabled: decodeStrictBool(dict["isEnabled"]) ?? fallback.isEnabled,
                period: decodeStrictInt(dict["period"]) ?? fallback.period,
                colorIndex: decodeStrictInt(dict["colorIndex"]) ?? fallback.colorIndex
            )
        }
    }

    static func decodeSubType(_ raw: Any?, fallback: SubChartIndicatorType) -> SubChartIndicatorType {
        guard let str = raw as? String, let parsed = SubChartIndicatorType(rawValue: str) else {
            return fallback
        }
        return parsed
    }

    static func isJSONBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func decodeStrictBool(_ value: Any?) -> Bool? {
        guard let value, isJSONBoolean(value), let flag = value as? Bool else {
            return nil
        }
        return flag
    }

    static func decodeStrictInt(_ value: Any?) -> Int? {
        guard let value, !isJSONBoolean(value) else { return nil }
        if let intValue = value as? Int {
            return intValue
        }
        if let number = value as? NSNumber {
            let dbl = number.doubleValue
            if dbl.isFinite, dbl == floor(dbl), let exact = Int(exactly: dbl) {
                return exact
            }
        }
        return nil
    }

    static func decodeStrictFiniteDouble(_ value: Any?) -> Double? {
        guard let value, !isJSONBoolean(value), !(value is String) else { return nil }
        if let number = value as? NSNumber {
            let dbl = number.doubleValue
            return dbl.isFinite ? dbl : nil
        }
        return nil
    }
}
