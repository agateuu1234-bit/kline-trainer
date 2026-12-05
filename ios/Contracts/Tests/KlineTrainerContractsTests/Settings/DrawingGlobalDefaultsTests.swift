import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("DrawingGlobalDefaults")
struct DrawingGlobalDefaultsTests {

    @Test("出厂默认值：11 工具全覆盖、吸附默认开启、黄金/波浪为线段、其余几何为直线、文字为 14pt 橙色半透")
    func factoryDefaultsMatrix() {
        let defaults = DrawingGlobalDefaults.default

        #expect(defaults.snapEnabled == true)
        #expect(defaults.snapTargets == .all)
        #expect(defaults.loupeMagnification == 2.2)
        #expect(defaults.continuousDrawingEnabled == true)
        #expect(DrawingGlobalDefaults.schemaVersion == 1)
        #expect(DrawingGlobalDefaults.allConfigurableTools == [
            .horizontal, .trend, .channel, .rect, .polyline, .golden,
            .wave, .cycle, .fib, .timeRuler, .text
        ])
        #expect(DrawingGlobalDefaults.geometricTools.count == 10)
        #expect(defaults.geometricStyles.count == 10)
        #expect(!DrawingGlobalDefaults.geometricTools.contains(.text))
        #expect(!DrawingGlobalDefaults.geometricTools.contains(.ray))
        #expect(!DrawingGlobalDefaults.geometricTools.contains(.time))

        #expect(defaults.style(for: .golden).lineSubType == .segment)
        #expect(defaults.style(for: .wave).lineSubType == .segment)
        for tool in [DrawingToolType.horizontal, .trend, .channel, .rect, .polyline, .cycle, .fib, .timeRuler] {
            #expect(defaults.style(for: tool).lineSubType == .straight)
        }
        #expect(defaults.textStyle == DrawingTextDefaultStyle())
        #expect(defaults.customizedToolCount == 0)
        #expect(defaults.settingsRowSummary() == "吸附开")

        let expectedDisplayNames: [DrawingToolType: String] = [
            .horizontal: "水平线",
            .trend: "趋势线",
            .channel: "通道线",
            .rect: "箱体",
            .polyline: "折线",
            .golden: "黄金率",
            .wave: "波浪尺",
            .cycle: "周期线",
            .fib: "斐波那契序列",
            .timeRuler: "时间尺",
            .text: "标注",
        ]
        for (tool, expectedName) in expectedDisplayNames {
            #expect(DrawingGlobalDefaults.toolDisplayName(for: tool) == expectedName)
        }
    }

    @Test("写入投影与夹取：非几何工具 no-op，几何工具过 sanitized(for:)，文字字号夹取 10...28")
    func setStyleProjectionAndClamping() {
        var defaults = DrawingGlobalDefaults.default

        var customStyle = DrawingDefaultStyle()
        customStyle.lineSubType = .segment
        customStyle.lineStyle = .dash2
        customStyle.thickness = 99
        customStyle.colorToken = .cyan
        customStyle.labelMode = .left

        // 非几何工具写入均为 no-op
        for ignored in [DrawingToolType.text, .ray, .time] {
            defaults.setStyle(customStyle, for: ignored)
            #expect(defaults.geometricStyles[ignored] == nil)
        }

        // .horizontal 不允许 .segment -> 回落 .straight；thickness 99 -> 5
        defaults.setStyle(customStyle, for: .horizontal)
        let horizontal = defaults.style(for: .horizontal)
        #expect(horizontal.lineSubType == .straight)
        #expect(horizontal.thickness == DrawingDefaultStyle.thicknessRange.upperBound)
        #expect(horizontal.colorToken == .cyan)
        #expect(horizontal.labelMode == .left)

        // .horizontal + .ray + .left -> .hidden；thickness 0 -> 1
        var rayLeftStyle = DrawingDefaultStyle()
        rayLeftStyle.lineSubType = .ray
        rayLeftStyle.labelMode = .left
        rayLeftStyle.thickness = 0
        defaults.setStyle(rayLeftStyle, for: .horizontal)
        #expect(defaults.style(for: .horizontal).labelMode == .hidden)
        #expect(defaults.style(for: .horizontal).thickness == DrawingDefaultStyle.thicknessRange.lowerBound)

        // .trend 不支持标注 -> .right 回落 .hidden
        var trendStyle = DrawingDefaultStyle()
        trendStyle.labelMode = .right
        defaults.setStyle(trendStyle, for: .trend)
        #expect(defaults.style(for: .trend).labelMode == .hidden)

        // .text 字号夹取
        defaults.setTextStyle(DrawingTextDefaultStyle(fontSize: 4, textColorToken: .blue, textForm: .plain))
        #expect(defaults.textStyle.fontSize == DrawingTextDefaultStyle.uiFontSizeRange.lowerBound)
        defaults.setTextStyle(DrawingTextDefaultStyle(fontSize: 80, textColorToken: .green, textForm: .borderFilled))
        #expect(defaults.textStyle.fontSize == DrawingTextDefaultStyle.uiFontSizeRange.upperBound)
        #expect(defaults.textStyle.textColorToken == .green)
        #expect(defaults.textStyle.textForm == .borderFilled)
    }

    @Test("局部重置与全量重置、自定义计数与入口行摘要")
    func resetAndSummaryState() {
        var defaults = DrawingGlobalDefaults.default
        defaults.snapEnabled = false
        #expect(defaults.settingsRowSummary() == "吸附关")

        var golden = DrawingGlobalDefaults.factoryDefaultStyle(for: .golden)
        golden.colorToken = .purple
        defaults.setStyle(golden, for: .golden)
        defaults.setTextStyle(DrawingTextDefaultStyle(fontSize: 20, textColorToken: .cyan, textForm: .plain))

        #expect(defaults.isCustomized(for: .golden))
        #expect(defaults.isCustomized(for: .text))
        #expect(!defaults.isCustomized(for: .horizontal))
        #expect(!defaults.isCustomized(for: .ray))
        #expect(!defaults.isCustomized(for: .time))
        #expect(defaults.customizedToolCount == 2)
        #expect(defaults.settingsRowSummary() == "已自定义 2 项 · 吸附关")

        // 仅重置 .golden 不波及 .text 或 snapEnabled
        defaults.resetTool(.golden)
        #expect(!defaults.isCustomized(for: .golden))
        #expect(defaults.isCustomized(for: .text))
        #expect(defaults.snapEnabled == false)
        #expect(defaults.customizedToolCount == 1)

        // 仅重置 .text 不波及 snapEnabled
        defaults.resetTool(.text)
        #expect(!defaults.isCustomized(for: .text))
        #expect(defaults.snapEnabled == false)
        #expect(defaults.settingsRowSummary() == "吸附关")

        // 构造器中越界 text fontSize 若 clamp 后与 14 相等则 isCustomized(.text) 仍判定，不等则 true
        let unnormalized = DrawingGlobalDefaults(
            textStyle: DrawingTextDefaultStyle(fontSize: 99, textColorToken: .orange, textForm: .borderTransparent)
        )
        #expect(unnormalized.textStyle.fontSize == 28)
        #expect(unnormalized.isCustomized(for: .text))

        // 全量重置（同步重置 snapTargets、loupeMagnification 与 continuousDrawingEnabled）
        defaults.snapTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        defaults.loupeMagnification = 3.2
        defaults.continuousDrawingEnabled = false
        defaults.setStyle(golden, for: .golden)
        defaults.resetTool(.golden)
        #expect(defaults.snapTargets == DrawingSnapTargets(high: true, low: false, open: false, close: true))
        #expect(defaults.loupeMagnification == 3.2)
        #expect(defaults.continuousDrawingEnabled == false)
        defaults.resetTool(.text)
        #expect(defaults.continuousDrawingEnabled == false)

        defaults.setStyle(golden, for: .golden)
        defaults.resetAll()
        #expect(defaults == .default)
        #expect(defaults.snapTargets == .all)
        #expect(defaults.loupeMagnification == 2.2)
        #expect(defaults.continuousDrawingEnabled == true)

        // normalized() 对倍率归一化，且 settingsRowSummary() 覆盖所有 OHLC + 倍率分支
        let rawDefaults = DrawingGlobalDefaults(loupeMagnification: 3.14)
        #expect(rawDefaults.normalized().loupeMagnification == 3.1)

        var hcDefaults = DrawingGlobalDefaults.default
        hcDefaults.snapTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        #expect(hcDefaults.settingsRowSummary() == "吸附 HC")

        var noneDefaults = DrawingGlobalDefaults.default
        noneDefaults.snapTargets = .none
        #expect(noneDefaults.settingsRowSummary() == "吸附未选")

        var magDefaults = DrawingGlobalDefaults(loupeMagnification: 2.8)
        #expect(magDefaults.settingsRowSummary() == "吸附开 · 2.8x")
        magDefaults.snapTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        var customTrend = DrawingGlobalDefaults.factoryDefaultStyle(for: .trend)
        customTrend.colorToken = .cyan
        magDefaults.setStyle(customTrend, for: .trend)
        #expect(magDefaults.settingsRowSummary() == "已自定义 1 项 · 吸附 HC · 2.8x")

        var offWithMag = DrawingGlobalDefaults(snapEnabled: false, loupeMagnification: 1.8)
        #expect(offWithMag.settingsRowSummary() == "吸附关 · 1.8x")

        // continuousDrawingEnabled == false 摘要追加 " · 单次画线"；normalized() 保留该开关
        var singleShot = DrawingGlobalDefaults(continuousDrawingEnabled: false)
        #expect(singleShot.normalized().continuousDrawingEnabled == false)
        #expect(singleShot.settingsRowSummary() == "吸附开 · 单次画线")
        singleShot.snapEnabled = false
        #expect(singleShot.settingsRowSummary() == "吸附关 · 单次画线")
        singleShot.snapEnabled = true
        singleShot.snapTargets = DrawingSnapTargets(high: true, low: false, open: false, close: true)
        singleShot.loupeMagnification = 2.8
        singleShot.setStyle(customTrend, for: .trend)
        #expect(singleShot.settingsRowSummary() == "已自定义 1 项 · 吸附 HC · 2.8x · 单次画线")
    }

    @Test("JSON 确定性往返与全量容错解码矩阵")
    func jsonRoundtripAndTolerantDecoding() throws {
        var custom = DrawingGlobalDefaults.default
        custom.snapEnabled = false
        custom.snapTargets = DrawingSnapTargets(high: false, low: true, open: false, close: true)
        custom.loupeMagnification = 2.9
        custom.continuousDrawingEnabled = false
        for (idx, tool) in DrawingGlobalDefaults.geometricTools.enumerated() {
            var style = DrawingGlobalDefaults.factoryDefaultStyle(for: tool)
            style.thickness = (idx % 5) + 1
            style.colorToken = idx.isMultiple(of: 2) ? .cyan : .blue
            style.lineStyle = idx.isMultiple(of: 2) ? .dash1 : .dash3
            custom.setStyle(style, for: tool)
        }
        custom.setTextStyle(DrawingTextDefaultStyle(fontSize: 22, textColorToken: .green, textForm: .borderFilled))

        let encoded = try #require(custom.encodeJSONString())
        #expect(DrawingGlobalDefaults.decodeTolerant(from: encoded) == custom)

        // nil / 空 / 非法顶层 JSON -> .default
        #expect(DrawingGlobalDefaults.decodeTolerant(from: nil) == .default)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: "   \n\t ") == .default)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: "[]") == .default)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: "123") == .default)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: "{invalid-json") == .default)

        // version 缺失 / Bool / 未来版本 -> 宽容解析已知 v1 键
        let futureVersion = """
        {
          "version": 2,
          "snapEnabled": false,
          "geometricStyles": {
            "horizontal": { "colorToken": "blue", "thickness": 3 }
          }
        }
        """
        let decodedFuture = DrawingGlobalDefaults.decodeTolerant(from: futureVersion)
        #expect(decodedFuture.snapEnabled == false)
        #expect(decodedFuture.style(for: .horizontal).colorToken == .blue)
        #expect(decodedFuture.style(for: .horizontal).thickness == 3)

        let boolVersion = """
        {
          "version": true,
          "snapEnabled": 0
        }
        """
        let decodedBoolVer = DrawingGlobalDefaults.decodeTolerant(from: boolVersion)
        // snapEnabled 为数字 0（非 JSON Bool）-> 严格回落 true
        #expect(decodedBoolVer.snapEnabled == true)

        // snapEnabled 为 "false" / 1（非 JSON Bool）-> 回落 true
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"snapEnabled":"false"}"#).snapEnabled == true)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"snapEnabled":1}"#).snapEnabled == true)

        // 单工具/未知键/单字段类型错误与 CFBoolean 混淆 -> 局部回落、合法项保留
        let partialCorrupt = """
        {
          "version": 1,
          "snapEnabled": false,
          "geometricStyles": {
            "horizontal": {
              "lineSubType": "segment",
              "lineStyle": "bogus",
              "thickness": true,
              "colorToken": "cyan",
              "labelMode": "right"
            },
            "golden": [1, 2, 3],
            "ray": { "colorToken": "red" },
            "futureTool": { "colorToken": "blue" }
          },
          "textStyle": {
            "fontSize": true,
            "textColorToken": "purple",
            "textForm": "invalidForm"
          }
        }
        """
        let partial = DrawingGlobalDefaults.decodeTolerant(from: partialCorrupt)
        #expect(partial.snapEnabled == false)
        let h = partial.style(for: .horizontal)
        #expect(h.lineSubType == .straight) // .segment -> .straight
        #expect(h.lineStyle == .solid)      // "bogus" -> default .solid
        #expect(h.thickness == 1)           // CFBoolean true -> default 1
        #expect(h.colorToken == .cyan)      // preserved
        #expect(h.labelMode == .right)      // preserved
        #expect(partial.style(for: .golden) == DrawingGlobalDefaults.factoryDefaultStyle(for: .golden))
        #expect(partial.geometricStyles[.ray] == nil)
        #expect(partial.textStyle.fontSize == 14)             // CFBoolean true -> default 14
        #expect(partial.textStyle.textColorToken == .purple)  // preserved
        #expect(partial.textStyle.textForm == .borderTransparent)

        // textStyle fontSize 越界 clamp
        let hugeFont = DrawingGlobalDefaults.decodeTolerant(from: #"{"textStyle":{"fontSize":999}}"#)
        #expect(hugeFont.textStyle.fontSize == 28)

        // 旧 P6 JSON 缺 snapTargets / loupeMagnification / continuousDrawingEnabled -> 回落 .all、2.2 与 true
        let legacyP6 = DrawingGlobalDefaults.decodeTolerant(from: #"{"version":1,"snapEnabled":false}"#)
        #expect(legacyP6.snapEnabled == false)
        #expect(legacyP6.snapTargets == .all)
        #expect(legacyP6.loupeMagnification == 2.2)
        #expect(legacyP6.continuousDrawingEnabled == true)

        // continuousDrawingEnabled 非 JSON Bool（0/1/"false"/null）-> 严格回落 true
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"continuousDrawingEnabled":0}"#).continuousDrawingEnabled == true)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"continuousDrawingEnabled":1}"#).continuousDrawingEnabled == true)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"continuousDrawingEnabled":"false"}"#).continuousDrawingEnabled == true)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"continuousDrawingEnabled":null}"#).continuousDrawingEnabled == true)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"continuousDrawingEnabled":false}"#).continuousDrawingEnabled == false)

        // 非字典 snapTargets 或非 Bool 键值（0/1/"true"）局部回落
        let badTargetsArray = DrawingGlobalDefaults.decodeTolerant(from: #"{"snapTargets":[true,false]}"#)
        #expect(badTargetsArray.snapTargets == .all)
        let mixedTargets = DrawingGlobalDefaults.decodeTolerant(
            from: #"{"snapTargets":{"high":false,"low":0,"open":"true","close":1}}"#
        )
        #expect(mixedTargets.snapTargets == DrawingSnapTargets(high: false, low: true, open: true, close: true))

        // loupeMagnification 容错：Bool / String / NaN 回落 2.2；越界或精细小数夹取规整
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"loupeMagnification":true}"#).loupeMagnification == 2.2)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"loupeMagnification":"2.5"}"#).loupeMagnification == 2.2)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"loupeMagnification":9.0}"#).loupeMagnification == 3.5)
        #expect(DrawingGlobalDefaults.decodeTolerant(from: #"{"loupeMagnification":2.64}"#).loupeMagnification == 2.6)
    }
}
