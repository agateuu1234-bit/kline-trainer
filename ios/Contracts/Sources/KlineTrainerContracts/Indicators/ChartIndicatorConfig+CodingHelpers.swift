import CoreFoundation
import Foundation

extension ChartIndicatorConfig {
    static func decodeSubChartSlots(from root: [String: Any]) -> [SubChartSlotConfig] {
        if let rawSlots = root["subChartSlots"] as? [Any] {
            return ChartIndicatorConfig.defaultSubChartSlots.indices.map { idx in
                guard idx < rawSlots.count else { return SubChartSlotConfig() }
                if let dict = rawSlots[idx] as? [String: Any],
                   let rawItems = dict["items"] as? [Any] {
                    let parsed = rawItems.compactMap { ($0 as? String).flatMap(SubChartIndicatorType.init(rawValue:)) }
                    return SubChartSlotConfig(items: parsed)
                }
                return ChartIndicatorConfig.defaultSubChartSlots[idx]
            }
        }
        let s1 = decodeSubType(root["subChart1"], fallback: .vol)
        let s2 = decodeSubType(root["subChart2"], fallback: .macd)
        return ChartIndicatorConfig.legacySubChartSlots(subChart1: s1, subChart2: s2)
    }

    static func decodeMain(_ raw: Any?) -> MainChartIndicatorConfig {
        let def = MainChartIndicatorConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        let rawOrder = (dict["mainOrder"] as? [Any])?.compactMap { ($0 as? String).flatMap(MainIndicatorType.init(rawValue:)) }
        return MainChartIndicatorConfig(
            nakedMode: decodeStrictBool(dict["nakedMode"]) ?? def.nakedMode,
            mainOrder: MainChartIndicatorConfig.normalizeMainOrder(rawOrder ?? def.mainOrder),
            maLines: decodeSlots(dict["maLines"], defaults: def.maLines),
            emaLines: decodeSlots(dict["emaLines"], defaults: def.emaLines),
            boll: decodeBoll(dict["boll"]),
            wmaLines: decodeSlots(dict["wmaLines"], defaults: def.wmaLines),
            temaLines: decodeSlots(dict["temaLines"], defaults: def.temaLines),
            hmaLines: decodeSlots(dict["hmaLines"], defaults: def.hmaLines),
            bbi: decodeBBI(dict["bbi"]),
            sar: decodeSAR(dict["sar"]),
            superTrend: decodeSuperTrend(dict["superTrend"]),
            kc: decodeKC(dict["kc"]),
            dc: decodeDC(dict["dc"]),
            env: decodeENV(dict["env"]),
            vwap: decodeVWAP(dict["vwap"])
        )
    }

    static func decodeBoll(_ raw: Any?) -> BOLLConfig {
        let def = BOLLConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return BOLLConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            period: decodeStrictInt(dict["period"]) ?? def.period,
            multiplier: decodeStrictFiniteDouble(dict["multiplier"]) ?? def.multiplier,
            upperStyle: decodeLineStyle(dict["upperStyle"], fallback: def.upperStyle),
            midStyle: decodeLineStyle(dict["midStyle"], fallback: def.midStyle),
            lowerStyle: decodeLineStyle(dict["lowerStyle"], fallback: def.lowerStyle)
        )
    }

    static func decodeBBI(_ raw: Any?) -> BBIConfig {
        let def = BBIConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return BBIConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            p1: decodeStrictInt(dict["p1"]) ?? def.p1,
            p2: decodeStrictInt(dict["p2"]) ?? def.p2,
            p3: decodeStrictInt(dict["p3"]) ?? def.p3,
            p4: decodeStrictInt(dict["p4"]) ?? def.p4,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
        )
    }

    static func decodeSAR(_ raw: Any?) -> SARConfig {
        let def = SARConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return SARConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            afStep: decodeStrictFiniteDouble(dict["afStep"]) ?? def.afStep,
            afMax: decodeStrictFiniteDouble(dict["afMax"]) ?? def.afMax,
            pointStyle: decodePointStyle(dict["pointStyle"], fallback: def.pointStyle)
        )
    }

    static func decodeSuperTrend(_ raw: Any?) -> SuperTrendConfig {
        let def = SuperTrendConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return SuperTrendConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            atrPeriod: decodeStrictInt(dict["atrPeriod"]) ?? def.atrPeriod,
            multiplier: decodeStrictFiniteDouble(dict["multiplier"]) ?? def.multiplier,
            upStyle: decodeLineStyle(dict["upStyle"], fallback: def.upStyle),
            downStyle: decodeLineStyle(dict["downStyle"], fallback: def.downStyle)
        )
    }

    static func decodeKC(_ raw: Any?) -> KCConfig {
        let def = KCConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return KCConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            emaPeriod: decodeStrictInt(dict["emaPeriod"]) ?? def.emaPeriod,
            atrPeriod: decodeStrictInt(dict["atrPeriod"]) ?? def.atrPeriod,
            multiplier: decodeStrictFiniteDouble(dict["multiplier"]) ?? def.multiplier,
            upperStyle: decodeLineStyle(dict["upperStyle"], fallback: def.upperStyle),
            midStyle: decodeLineStyle(dict["midStyle"], fallback: def.midStyle),
            lowerStyle: decodeLineStyle(dict["lowerStyle"], fallback: def.lowerStyle)
        )
    }

    static func decodeDC(_ raw: Any?) -> DCConfig {
        let def = DCConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return DCConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            period: decodeStrictInt(dict["period"]) ?? def.period,
            upperStyle: decodeLineStyle(dict["upperStyle"], fallback: def.upperStyle),
            midStyle: decodeLineStyle(dict["midStyle"], fallback: def.midStyle),
            lowerStyle: decodeLineStyle(dict["lowerStyle"], fallback: def.lowerStyle)
        )
    }

    static func decodeENV(_ raw: Any?) -> ENVConfig {
        let def = ENVConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return ENVConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            period: decodeStrictInt(dict["period"]) ?? def.period,
            shiftPercent: decodeStrictFiniteDouble(dict["shiftPercent"]) ?? def.shiftPercent,
            useEMA: decodeStrictBool(dict["useEMA"]) ?? def.useEMA,
            upperStyle: decodeLineStyle(dict["upperStyle"], fallback: def.upperStyle),
            midStyle: decodeLineStyle(dict["midStyle"], fallback: def.midStyle),
            lowerStyle: decodeLineStyle(dict["lowerStyle"], fallback: def.lowerStyle)
        )
    }

    static func decodeVWAP(_ raw: Any?) -> VWAPConfig {
        let def = VWAPConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        let modeRaw = dict["mode"] as? String
        let mode = modeRaw.flatMap(VWAPMode.init(rawValue:)) ?? def.mode
        return VWAPConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            mode: mode,
            rollingPeriod: decodeStrictInt(dict["rollingPeriod"]) ?? def.rollingPeriod,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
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
                colorIndex: decodeStrictInt(dict["colorIndex"]) ?? fallback.colorIndex,
                customColorHex: IndicatorColorPalette.normalizeHex(dict["customColorHex"] as? String),
                lineWidth: decodeLineWidth(dict["lineWidth"], fallback: fallback.lineWidth),
                dashStyle: decodeDashStyle(dict["dashStyle"], fallback: fallback.dashStyle)
            )
        }
    }

    static func decodeLineStyle(_ raw: Any?, fallback: IndicatorLineStyle) -> IndicatorLineStyle {
        guard let dict = raw as? [String: Any] else { return fallback }
        return IndicatorLineStyle(
            colorIndex: decodeStrictInt(dict["colorIndex"]) ?? fallback.colorIndex,
            customColorHex: IndicatorColorPalette.normalizeHex(dict["customColorHex"] as? String)
                ?? fallback.customColorHex,
            lineWidth: decodeLineWidth(dict["lineWidth"], fallback: fallback.lineWidth),
            dashStyle: decodeDashStyle(dict["dashStyle"], fallback: fallback.dashStyle)
        )
    }

    static func decodePointStyle(_ raw: Any?, fallback: IndicatorPointStyle) -> IndicatorPointStyle {
        guard let dict = raw as? [String: Any] else { return fallback }
        let tierRaw = decodeStrictInt(dict["sizeTier"])
        let tier = tierRaw.flatMap(IndicatorPointSizeTier.init(rawValue:)) ?? fallback.sizeTier
        return IndicatorPointStyle(
            bullishColorIndex: decodeStrictInt(dict["bullishColorIndex"]) ?? fallback.bullishColorIndex,
            bearishColorIndex: decodeStrictInt(dict["bearishColorIndex"]) ?? fallback.bearishColorIndex,
            bullishCustomColorHex: IndicatorColorPalette.normalizeHex(dict["bullishCustomColorHex"] as? String),
            bearishCustomColorHex: IndicatorColorPalette.normalizeHex(dict["bearishCustomColorHex"] as? String),
            sizeTier: tier
        )
    }

    static func decodeLineWidth(_ raw: Any?, fallback: IndicatorLineWidth) -> IndicatorLineWidth {
        guard let rawInt = decodeStrictInt(raw), let parsed = IndicatorLineWidth(rawValue: rawInt) else {
            return fallback
        }
        return parsed
    }

    static func decodeDashStyle(_ raw: Any?, fallback: IndicatorLineDashStyle) -> IndicatorLineDashStyle {
        guard let str = raw as? String, let parsed = IndicatorLineDashStyle(rawValue: str) else {
            return fallback
        }
        return parsed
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
