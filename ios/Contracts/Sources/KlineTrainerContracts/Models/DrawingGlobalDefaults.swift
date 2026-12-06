// 画线全局默认设置值类型（轨道 B P6 + P4.1，Spec §3 / D199.1）。
// 仅依赖 CoreGraphics / Foundation / CoreFoundation / os.log；纯 host 可测；零 DB schema 迁移。
import CoreFoundation
import CoreGraphics
import Foundation
import os.log

public struct DrawingGlobalDefaults: Equatable, Sendable {
    public static let schemaVersion: Int = 1

    /// 11 个可配置工具的规范显示顺序（与 DrawingTypeOverlay 6+5 对齐）。
    public static let allConfigurableTools: [DrawingToolType] = [
        .horizontal, .trend, .channel, .rect, .polyline, .golden,
        .wave, .cycle, .fib, .timeRuler, .text
    ]

    /// 10 个几何工具（不含 .text 与 legacy .ray / .time）。
    public static let geometricTools: [DrawingToolType] = [
        .horizontal, .trend, .channel, .rect, .polyline,
        .golden, .wave, .cycle, .fib, .timeRuler
    ]

    public var snapEnabled: Bool
    public var snapTargets: DrawingSnapTargets
    public var loupeMagnification: CGFloat
    public var continuousDrawingEnabled: Bool
    public var geometricStyles: [DrawingToolType: DrawingDefaultStyle]
    public var textStyle: DrawingTextDefaultStyle

    public static let `default` = DrawingGlobalDefaults()

    private static let logger = Logger(subsystem: "kline.trainer", category: "drawing-defaults")

    public init(
        snapEnabled: Bool = true,
        snapTargets: DrawingSnapTargets = .all,
        loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
        continuousDrawingEnabled: Bool = true,
        geometricStyles: [DrawingToolType: DrawingDefaultStyle] = [:],
        textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle()
    ) {
        self.snapEnabled = snapEnabled
        self.snapTargets = snapTargets
        self.loupeMagnification = DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification)
        self.continuousDrawingEnabled = continuousDrawingEnabled
        self.geometricStyles = Self.normalizeGeometricStyles(geometricStyles)
        self.textStyle = Self.clampedTextStyle(textStyle)
    }

    /// 11 工具中文全称（单点真源，供设置预览卡、弹窗确认与 Toast 复用）。
    public static func toolDisplayName(for tool: DrawingToolType) -> String {
        switch tool {
        case .horizontal: return "水平线"
        case .trend:      return "趋势线"
        case .channel:    return "通道线"
        case .rect:       return "箱体"
        case .polyline:   return "折线"
        case .golden:     return "黄金率"
        case .wave:       return "波浪尺"
        case .cycle:      return "周期线"
        case .fib:        return "斐波那契序列"
        case .timeRuler:  return "时间尺"
        case .text:       return "标注"
        default:          return tool.rawValue
        }
    }

    /// 11 工具底栏格短名称（与原型一致，供设置二级页 6+5 网格复用）。
    public static func toolShortLabel(for tool: DrawingToolType) -> String {
        switch tool {
        case .horizontal: return "水平"
        case .trend:      return "趋势"
        case .channel:    return "通道"
        case .rect:       return "箱体"
        case .polyline:   return "折线"
        case .golden:     return "黄金"
        case .wave:       return "波浪"
        case .cycle:      return "周期"
        case .fib:        return "斐波"
        case .timeRuler:  return "时间"
        case .text:       return "标注"
        default:          return tool.rawValue
        }
    }

    /// 指定工具的出厂默认样式（.golden/.wave 回落 .segment；其余几何工具 .straight）。
    public static func factoryDefaultStyle(for tool: DrawingToolType) -> DrawingDefaultStyle {
        DrawingDefaultStyle().sanitized(for: tool)
    }

    /// 返回完备归一化副本：覆盖全部 10 几何键且每项过 `sanitized(for:)`，`textStyle.fontSize` 夹取至合法范围。
    public func normalized() -> DrawingGlobalDefaults {
        DrawingGlobalDefaults(
            snapEnabled: snapEnabled,
            snapTargets: snapTargets,
            loupeMagnification: DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification),
            continuousDrawingEnabled: continuousDrawingEnabled,
            geometricStyles: geometricStyles,
            textStyle: textStyle
        )
    }

    /// 读取指定工具的几何默认样式；非几何工具回落该工具出厂安全投影。
    public func style(for tool: DrawingToolType) -> DrawingDefaultStyle {
        guard Self.geometricTools.contains(tool), let stored = geometricStyles[tool] else {
            return Self.factoryDefaultStyle(for: tool)
        }
        return stored.sanitized(for: tool)
    }

    /// 更新指定几何工具默认样式（非几何工具如 .text / .ray / .time 为 no-op）。
    public mutating func setStyle(_ style: DrawingDefaultStyle, for tool: DrawingToolType) {
        guard Self.geometricTools.contains(tool) else { return }
        geometricStyles[tool] = style.sanitized(for: tool)
    }

    /// 更新文字标注默认样式（字号自动夹取到 `DrawingTextDefaultStyle.uiFontSizeRange`）。
    public mutating func setTextStyle(_ style: DrawingTextDefaultStyle) {
        textStyle = Self.clampedTextStyle(style)
    }

    /// 仅恢复指定工具为系统出厂默认，不影响其他工具或 `snapEnabled`。
    public mutating func resetTool(_ tool: DrawingToolType) {
        if tool == .text {
            textStyle = DrawingTextDefaultStyle()
        } else if Self.geometricTools.contains(tool) {
            geometricStyles[tool] = Self.factoryDefaultStyle(for: tool)
        }
    }

    /// 恢复全部 11 工具默认与全局吸附开关 `snapEnabled = true`。
    public mutating func resetAll() {
        self = .default
    }

    /// 判断指定工具当前相对出厂默认是否已自定义。
    public func isCustomized(for tool: DrawingToolType) -> Bool {
        if tool == .text {
            return Self.clampedTextStyle(textStyle) != DrawingTextDefaultStyle()
        }
        guard Self.geometricTools.contains(tool) else { return false }
        return style(for: tool) != Self.factoryDefaultStyle(for: tool)
    }

    /// 11 个可配置工具中已被自定义的数量。
    public var customizedToolCount: Int {
        Self.allConfigurableTools.reduce(0) { count, tool in
            count + (isCustomized(for: tool) ? 1 : 0)
        }
    }

    /// 设置主列表入口行右侧摘要文案。
    public func settingsRowSummary() -> String {
        let snapText: String
        if !snapEnabled {
            snapText = "吸附关"
        } else if snapTargets.isEmpty {
            snapText = "吸附未选"
        } else if snapTargets == .all {
            snapText = "吸附开"
        } else {
            snapText = "吸附 \(snapTargets.compactTag)"
        }
        let mag = DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification)
        let magSuffix = (mag != DrawingDragSnap.defaultLoupeMagnification)
            ? String(format: " · %.1fx", mag)
            : ""
        let continuousSuffix = continuousDrawingEnabled ? "" : " · 单次画线"
        let customCount = customizedToolCount
        if customCount > 0 {
            return "已自定义 \(customCount) 项 · \(snapText)\(magSuffix)\(continuousSuffix)"
        }
        return "\(snapText)\(magSuffix)\(continuousSuffix)"
    }
}

// MARK: - 容错 JSON 编解码（JSONSerialization，不触 G7）

public extension DrawingGlobalDefaults {
    func encodeJSONString() -> String? {
        let normalizedSelf = normalized()
        var geometricObject: [String: [String: Any]] = [:]
        for tool in Self.geometricTools {
            let style = normalizedSelf.style(for: tool)
            geometricObject[tool.rawValue] = [
                "lineSubType": style.lineSubType.rawValue,
                "lineStyle": style.lineStyle.rawValue,
                "thickness": style.thickness,
                "colorToken": style.colorToken.rawValue,
                "labelMode": style.labelMode.rawValue
            ]
        }
        let payload: [String: Any] = [
            "version": Self.schemaVersion,
            "snapEnabled": normalizedSelf.snapEnabled,
            "snapTargets": [
                "high": normalizedSelf.snapTargets.high,
                "low": normalizedSelf.snapTargets.low,
                "open": normalizedSelf.snapTargets.open,
                "close": normalizedSelf.snapTargets.close
            ],
            "loupeMagnification": Double(normalizedSelf.loupeMagnification),
            "continuousDrawingEnabled": normalizedSelf.continuousDrawingEnabled,
            "geometricStyles": geometricObject,
            "textStyle": [
                "fontSize": normalizedSelf.textStyle.fontSize,
                "textColorToken": normalizedSelf.textStyle.textColorToken.rawValue,
                "textForm": normalizedSelf.textStyle.textForm.rawValue
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decodeTolerant(from raw: String?) -> DrawingGlobalDefaults {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return .default }

        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            logger.warning("decodeTolerant: malformed root JSON for drawing_global_defaults; falling back to default")
            return .default
        }

        if let version = decodeStrictInt(root["version"]), version != schemaVersion {
            logger.warning("decodeTolerant: unexpected version \(version); parsing known v1 keys tolerantly")
        }

        let snapEnabled = decodeStrictBool(root["snapEnabled"]) ?? true
        let snapTargets = decodeSnapTargets(root["snapTargets"])
        let loupeMagnification = decodeStrictFiniteDouble(root["loupeMagnification"])
            .map { DrawingDragSnap.normalizedLoupeMagnification(CGFloat($0)) }
            ?? DrawingDragSnap.defaultLoupeMagnification
        let continuousDrawingEnabled = decodeStrictBool(root["continuousDrawingEnabled"]) ?? true
        let geometricDict = root["geometricStyles"] as? [String: Any] ?? [:]
        var geometricStyles: [DrawingToolType: DrawingDefaultStyle] = [:]
        for tool in geometricTools {
            let fallback = factoryDefaultStyle(for: tool)
            if let toolObject = geometricDict[tool.rawValue] as? [String: Any] {
                geometricStyles[tool] = decodeGeometricStyle(toolObject, tool: tool, fallback: fallback)
            } else {
                geometricStyles[tool] = fallback
            }
        }

        let textObject = root["textStyle"] as? [String: Any]
        let textStyle = decodeTextStyle(textObject)

        return DrawingGlobalDefaults(
            snapEnabled: snapEnabled,
            snapTargets: snapTargets,
            loupeMagnification: loupeMagnification,
            continuousDrawingEnabled: continuousDrawingEnabled,
            geometricStyles: geometricStyles,
            textStyle: textStyle
        )
    }
}

private extension DrawingGlobalDefaults {
    static func normalizeGeometricStyles(
        _ input: [DrawingToolType: DrawingDefaultStyle]
    ) -> [DrawingToolType: DrawingDefaultStyle] {
        var out: [DrawingToolType: DrawingDefaultStyle] = [:]
        for tool in geometricTools {
            let base = input[tool] ?? DrawingDefaultStyle()
            out[tool] = base.sanitized(for: tool)
        }
        return out
    }

    static func clampedTextStyle(_ style: DrawingTextDefaultStyle) -> DrawingTextDefaultStyle {
        var out = style
        let range = DrawingTextDefaultStyle.uiFontSizeRange
        out.fontSize = min(max(out.fontSize, range.lowerBound), range.upperBound)
        return out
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

    static func decodeSnapTargets(_ value: Any?) -> DrawingSnapTargets {
        guard let dict = value as? [String: Any] else { return .all }
        return DrawingSnapTargets(
            high: decodeStrictBool(dict["high"]) ?? true,
            low: decodeStrictBool(dict["low"]) ?? true,
            open: decodeStrictBool(dict["open"]) ?? true,
            close: decodeStrictBool(dict["close"]) ?? true
        )
    }

    static func decodeEnum<E: RawRepresentable>(_ raw: Any?, default defaultValue: E) -> E where E.RawValue == String {
        guard let str = raw as? String, let parsed = E(rawValue: str) else {
            return defaultValue
        }
        return parsed
    }

    static func decodeGeometricStyle(
        _ object: [String: Any],
        tool: DrawingToolType,
        fallback: DrawingDefaultStyle
    ) -> DrawingDefaultStyle {
        var style = DrawingDefaultStyle()
        style.lineSubType = decodeEnum(object["lineSubType"], default: fallback.lineSubType)
        style.lineStyle = decodeEnum(object["lineStyle"], default: fallback.lineStyle)
        style.thickness = decodeStrictInt(object["thickness"]) ?? fallback.thickness
        style.colorToken = decodeEnum(object["colorToken"], default: fallback.colorToken)
        style.labelMode = decodeEnum(object["labelMode"], default: fallback.labelMode)
        return style.sanitized(for: tool)
    }

    static func decodeTextStyle(_ object: [String: Any]?) -> DrawingTextDefaultStyle {
        let fallback = DrawingTextDefaultStyle()
        guard let object else { return fallback }
        let fontSize = decodeStrictInt(object["fontSize"]) ?? fallback.fontSize
        let color: DrawingColorToken = decodeEnum(object["textColorToken"], default: fallback.textColorToken)
        let form: TextForm = decodeEnum(object["textForm"], default: fallback.textForm)
        return clampedTextStyle(
            DrawingTextDefaultStyle(
                fontSize: fontSize,
                textColorToken: color,
                textForm: form
            )
        )
    }
}
