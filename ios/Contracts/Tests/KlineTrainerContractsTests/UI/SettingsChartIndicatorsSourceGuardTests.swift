import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("看盘指标 UI 与渲染源码守卫")
struct SettingsChartIndicatorsSourceGuardTests {
    private func sourceURL(_ relativePath: String) -> URL {
        contractsDirForGuards.appendingPathComponent(relativePath)
    }

    private func rawText(_ relativePath: String) throws -> String {
        try String(contentsOfFile: sourceURL(relativePath).path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        try squeezedSource(sourceURL(relativePath).path)
    }

    private static func sliceBetween(_ text: String, start: String, end: String) throws -> String {
        let startRange = try #require(text.range(of: start))
        let searchRange = startRange.upperBound..<text.endIndex
        let endRange = try #require(text.range(of: end, range: searchRange))
        return String(text[startRange.lowerBound..<endRange.lowerBound])
    }

    private static func sliceBraceBlock(in text: String, after marker: String) throws -> String {
        let markerRange = try #require(text.range(of: marker))
        let searchRange = markerRange.upperBound..<text.endIndex
        let openIndex = try #require(text.range(of: "{", range: searchRange)?.lowerBound)
        var depth = 0
        var idx = openIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[openIndex...idx])
                }
            }
            idx = text.index(after: idx)
        }
        Issue.record("Unbalanced brace block after marker: \(marker)")
        return String(text[openIndex..<text.endIndex])
    }

    @Test("SettingsRoute 包含 case chartIndicators")
    func settingsRouteContainsChartIndicatorsCase() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/SettingsRoute.swift")
        #expect(code.contains("casechartIndicators"))
    }

    @Test("SettingsPanel 挂载看盘指标入口与路由且保持 < 500 行")
    func settingsPanelMountsChartIndicatorsWithinBudget() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        let lineCount = raw.components(separatedBy: .newlines).count
        #expect(lineCount < 500, "SettingsPanel.swift 当前 \(lineCount) 行，须 < 500")
        #expect(code.contains("NavigationLink(value:SettingsRoute.chartIndicators)"))
        #expect(code.contains("SettingsChartIndicatorsEntryRow(settings:dependencies.settings)"))
        #expect(code.contains("case.chartIndicators:SettingsChartIndicatorsOverviewView(settings:dependencies.settings)"))
    }

    @Test("TrainingView 顶栏挂载快捷指标浮层且不改变 TrainingView.init")
    func trainingViewMountsIndicatorQuickSheet() throws {
        let path = "Sources/KlineTrainerContracts/UI/TrainingView.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(code.contains("showsIndicatorSheet"))
        #expect(code.contains("TrainingIndicatorQuickSheet(settings:lifecycle.coordinator.settings,engine:engine)"))
        #expect(raw.contains("accessibilityIdentifier(\"trainingIndicatorButton\")"))
    }

    @Test("KLineView 已退役旧 AxisGridLayout.resolve / drawVolume / drawMACD，改走 drawSubCharts / drawIndicatorLegend")
    func klineViewUsesDynamicSubChartsAndLegend() throws {
        let path = "Sources/KlineTrainerContracts/Render/KLineView.swift"
        let code = try squeezed(path)

        #expect(!code.contains("AxisGridLayout.resolve"))
        #expect(!code.contains("drawVolume("))
        #expect(!code.contains("drawMACD("))
        #expect(code.contains("drawSubCharts("))
        #expect(code.contains("drawIndicatorLegend("))
    }

    private var indicatorUIFilePaths: [String] {
        [
            "Sources/KlineTrainerContracts/UI/IndicatorNumericInputRow.swift",
            "Sources/KlineTrainerContracts/UI/IndicatorColorPickerSection.swift",
            "Sources/KlineTrainerContracts/UI/IndicatorLineStylePicker.swift",
            "Sources/KlineTrainerContracts/UI/ChartIndicatorsOverviewView.swift",
            "Sources/KlineTrainerContracts/UI/ChartIndicatorsMainSection.swift",
            "Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsMainEditor.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditorExtra.swift",
            "Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift",
            "Sources/KlineTrainerContracts/UI/ChartIndicatorSync.swift"
        ]
    }

    @Test("全部看盘指标 UI 文件均存在且严格 < 500 行")
    func allIndicatorUIFilesAreUnder500Lines() throws {
        for path in indicatorUIFilePaths {
            let fullPath = sourceURL(path).path
            #expect(FileManager.default.fileExists(atPath: fullPath), "缺少指标 UI 文件：\(path)")
            let raw = try rawText(path)
            let lineCount = raw.components(separatedBy: .newlines).count
            #expect(lineCount < 500, "\(path) 当前 \(lineCount) 行，须 < 500")
        }
    }

    @Test("Swift 6.1.2 Binding 安全守卫：禁止向 Binding(get:set:) 传 @MainActor / 成员方法引用，接受局部非捕获闭包与 $ 绑定")
    func noMainActorMethodReferencePassedToBindingGetSet() throws {
        for path in indicatorUIFilePaths {
            let raw = try rawText(path)
            let violations = Self.validateBindingCalls(in: raw, fileLabel: path)
            #expect(violations.isEmpty, "\(violations.joined(separator: "; "))")
        }
    }

    @Test("Binding 安全守卫解析器自检：拒绝 self.foo / view.foo / @MainActor，接受局部闭包与 $ 绑定")
    func bindingGuardSelfTest() {
        let badSelfMember = "Toggle(isOn: Binding(get: self.foo, set: self.bar))"
        #expect(!Self.validateBindingCalls(in: badSelfMember, fileLabel: "badSelf").isEmpty)

        let badDottedMember = "Toggle(isOn: Binding(get: view.foo, set: draftConfig.setVal))"
        #expect(!Self.validateBindingCalls(in: badDottedMember, fileLabel: "badDotted").isEmpty)

        let badMainActor = "Toggle(isOn: Binding(get: { @MainActor in self.x }, set: { _ in }))"
        #expect(!Self.validateBindingCalls(in: badMainActor, fileLabel: "badMainActor").isEmpty)

        let badIsolated = "Toggle(isOn: Binding(get: { @isolated(any) in true }, set: { _ in }))"
        #expect(!Self.validateBindingCalls(in: badIsolated, fileLabel: "badIsolated").isEmpty)

        let badImplicitGet = "Picker(\"计算模式\", selection: Binding(get: { main.vwap.mode }, set: { mode in mutate { $0.vwap.mode = mode } }))"
        #expect(!Self.validateBindingCalls(in: badImplicitGet, fileLabel: "badImplicitGet").isEmpty)

        let badImplicitSet = "Toggle(isOn: Binding(get: { currentEnabled }, set: { val in config.main.env.useEMA = val }))"
        #expect(!Self.validateBindingCalls(in: badImplicitSet, fileLabel: "badImplicitSet").isEmpty)

        let goodLocalClosures = """
        let currentValue = true
        let mutate: ((inout Bool) -> Void) -> Void = { _ in }
        let getVal: () -> Bool = { currentValue }
        let setVal: (Bool) -> Void = { newValue in mutate { $0 = newValue } }
        Toggle(isOn: Binding(get: getVal, set: setVal))
        """
        #expect(Self.validateBindingCalls(in: goodLocalClosures, fileLabel: "goodLocal").isEmpty)

        let badImplicitScalarGet = """
        struct BadScalarView: View {
            var currentMode: Int = 0
            var body: some View {
                Toggle(isOn: Binding(get: { currentMode }, set: { _ in }))
            }
        }
        """
        #expect(!Self.validateBindingCalls(in: badImplicitScalarGet, fileLabel: "badImplicitScalarGet").isEmpty)

        let badImplicitBareCallSet = """
        struct BadBareCallView: View {
            let onMutate: (() -> Void) -> Void
            var body: some View {
                let currentMode = true
                Toggle(isOn: Binding(get: { currentMode }, set: { mode in onMutate { $0.mode = mode } }))
            }
        }
        """
        #expect(!Self.validateBindingCalls(in: badImplicitBareCallSet, fileLabel: "badImplicitBareCallSet").isEmpty)

        let goodViewWithLocalAlias = """
        struct GoodView: View {
            let currentMode: Bool
            let onMutate: ((inout Bool) -> Void) -> Void
            func row(paramFlag: Bool) -> some View {
                let localMode = currentMode
                let mutate = onMutate
                Toggle(isOn: Binding(
                    get: { localMode },
                    set: { val in mutate { $0 = paramFlag && val } }
                ))
            }
        }
        """
        #expect(Self.validateBindingCalls(in: goodViewWithLocalAlias, fileLabel: "goodViewWithLocalAlias").isEmpty)

        let badNestedLeak = """
        struct BadNestedView: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let current = true
                Toggle(isOn: Binding(
                    get: { current },
                    set: { val in [val].forEach { onMutate in _ = onMutate }; onMutate(val) }
                ))
            }
        }
        """
        #expect(!Self.validateBindingCalls(in: badNestedLeak, fileLabel: "badNestedLeak").isEmpty)

        let goodNestedWithOuterLocal = """
        struct GoodNestedView: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let current = true
                let mutate = onMutate
                Toggle(isOn: Binding(
                    get: { current },
                    set: { val in [val].forEach { onMutate in mutate(onMutate) }; mutate(val) }
                ))
            }
        }
        """
        #expect(Self.validateBindingCalls(in: goodNestedWithOuterLocal, fileLabel: "goodNestedWithOuterLocal").isEmpty)

        let badGuardElseCapture = """
        struct S: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = nil
                Toggle(isOn: Binding(get: { cur }, set: { val in guard let onMutate = cand else { onMutate(val); return }; _ = onMutate }))
            }
        }
        """
        #expect(!Self.validateBindingCalls(in: badGuardElseCapture, fileLabel: "badGuardElseCapture").isEmpty)

        let goodGuardAfterElse = """
        struct S: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = onMutate
                Toggle(isOn: Binding(get: { cur }, set: { val in guard let mutate = cand else { return }; mutate(val) }))
            }
        }
        """
        #expect(Self.validateBindingCalls(in: goodGuardAfterElse, fileLabel: "goodGuardAfterElse").isEmpty)

        let goodProjected = "Toggle(isOn: $draftConfig.main.nakedMode)"
        #expect(Self.validateBindingCalls(in: goodProjected, fileLabel: "goodDollar").isEmpty)
    }

    static func validateBindingCalls(in rawSource: String, fileLabel: String) -> [String] {
        let code = codeTextPreservingBoundaries(rawSource)
        let chars = Array(code)
        let needle = Array("Binding")
        var violations: [String] = []
        var i = 0
        while i + needle.count <= chars.count {
            guard Array(chars[i..<(i + needle.count)]) == needle else { i += 1; continue }
            let beforeOK = (i == 0) || !isIdentChar(chars[i - 1])
            let afterIdx = i + needle.count
            guard beforeOK, afterIdx < chars.count, !isIdentChar(chars[afterIdx]) else { i += 1; continue }
            var cursor = skipSpaces(chars, from: afterIdx)
            if cursor < chars.count, chars[cursor] == "<" {
                guard let closedAngle = skipBalanced(chars, from: cursor, open: "<", close: ">") else {
                    i += 1; continue
                }
                cursor = skipSpaces(chars, from: closedAngle)
            }
            guard cursor < chars.count, chars[cursor] == "(" else {
                i = max(i + 1, cursor)
                continue
            }
            guard let closeParen = skipBalanced(chars, from: cursor, open: "(", close: ")") else {
                violations.append("\(fileLabel): Binding(...) 括号未闭合")
                break
            }
            let visibleLocals = BindingLexicalAnalyzer.visibleLocals(in: chars, at: i)
            let inner = String(chars[(cursor + 1)..<(closeParen - 1)]).trimmingCharacters(in: .whitespaces)
            if let reason = bindingArgumentViolation(inner, visibleLocals: visibleLocals) {
                violations.append("\(fileLabel): \(reason) -> Binding(\(inner))")
            }
            i = closeParen
        }
        return violations
    }

    private static func bindingArgumentViolation(_ inner: String, visibleLocals: Set<String>) -> String? {
        if inner.contains("@MainActor") || inner.contains("@isolated") {
            return "禁止在 Binding(...) 内包含 @MainActor 或 @isolated"
        }
        let literalValues: Set<String> = ["true", "false", "nil"]
        for arg in splitTopLevelCommas(inner) {
            let trimmed = arg.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("$") { continue }
            if let colonIdx = topLevelColonIndex(in: trimmed) {
                let label = trimmed[..<colonIdx].trimmingCharacters(in: .whitespaces)
                let value = trimmed[trimmed.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("{") {
                    if containsSelfMemberAccess(value) {
                        return "Binding(\(label):) 闭包禁止捕获 self"
                    }
                    if let reason = implicitViewMemberViolation(inClosure: value, label: label, visibleLocals: visibleLocals) {
                        return reason
                    }
                } else if value.allSatisfy(isIdentChar), !literalValues.contains(value), !visibleLocals.contains(value) {
                    return "Binding(\(label):) 标识符 `\(value)` 非当前局部绑定，禁止隐式捕获 View 成员"
                } else if !value.hasPrefix("$") && value.contains(".") {
                    return "Binding(\(label):) 禁止直接传递成员/方法引用 `\(value)`"
                }
            } else if trimmed.contains(".") {
                return "Binding(...) 禁止直接传递成员/方法引用 `\(trimmed)`"
            }
        }
        return nil
    }

    private static func implicitViewMemberViolation(
        inClosure closure: String,
        label: String,
        visibleLocals: Set<String>
    ) -> String? {
        guard closure.hasPrefix("{"), closure.hasSuffix("}") else { return nil }
        let body = String(closure.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        if label == "get" {
            guard !body.isEmpty, body.allSatisfy({ isIdentChar($0) }) else {
                return "Binding(get:) 闭包仅允许返回本地标量常量，禁止隐式捕获 View 成员 `\(body)`"
            }
            let literalValues: Set<String> = ["true", "false", "nil"]
            guard literalValues.contains(body) || visibleLocals.contains(body) else {
                return "Binding(get:) 标识符 `\(body)` 未在当前局部作用域声明，禁止隐式捕获 View 成员"
            }
            return nil
        }
        if containsNonParameterMemberAccess(inClosure: closure, visibleLocals: visibleLocals) {
            return "Binding(\(label):) 闭包禁止隐式捕获 View 成员"
        }
        if let bareViolation = firstImplicitBareIdentifier(inClosure: closure, visibleLocals: visibleLocals) {
            return "Binding(\(label):) 闭包禁止隐式捕获或调用 View 成员 `\(bareViolation)`"
        }
        return nil
    }

    private static func containsNonParameterMemberAccess(inClosure closure: String, visibleLocals: Set<String>) -> Bool {
        let chars = Array(closure)
        var i = 1
        while i < chars.count - 1 {
            if chars[i] == "." {
                var end = i + 1
                while end < chars.count - 1, isIdentChar(chars[end]) { end += 1 }
                let after = end > i + 1 ? String(chars[(i + 1)..<end]) : ""
                var chainStart = i - 1
                while chainStart >= 1, isIdentChar(chars[chainStart]) || chars[chainStart] == "." {
                    chainStart -= 1
                }
                let rootIdx = chainStart + 1
                let precededByDollar = rootIdx > 0 && chars[rootIdx - 1] == "$"
                var rootEnd = rootIdx
                while rootEnd < i, isIdentChar(chars[rootEnd]) { rootEnd += 1 }
                let chainRoot = rootIdx < rootEnd ? String(chars[rootIdx..<rootEnd]) : ""
                let isLeadingEnumShorthand = (i == rootIdx) && !precededByDollar
                if !isLeadingEnumShorthand && !precededByDollar && !chainRoot.isEmpty {
                    let isUpperStatic = chainRoot.first?.isUppercase == true
                    let activeLocals = visibleLocals.union(BindingLexicalAnalyzer.visibleLocals(in: chars, at: rootIdx))
                    if !isUpperStatic && !activeLocals.contains(chainRoot) && !after.isEmpty { return true }
                }
            }
            i += 1
        }
        return false
    }

    private static func firstImplicitBareIdentifier(inClosure closure: String, visibleLocals: Set<String>) -> String? {
        let chars = Array(closure)
        var i = 1
        var parenDepth = 0
        while i < chars.count - 1 {
            let ch = chars[i]
            if ch == "(" { parenDepth += 1; i += 1; continue }
            if ch == ")" { parenDepth = max(0, parenDepth - 1); i += 1; continue }
            guard BindingLexicalAnalyzer.isIdentStartChar(ch) else { i += 1; continue }
            var end = i + 1
            while end < chars.count - 1, isIdentChar(chars[end]) { end += 1 }
            let token = String(chars[i..<end])
            let prevNonDot = chars[i - 1] != "." && chars[i - 1] != "$"
            let isUpperType = token.first?.isUppercase == true
            var afterCursor = end
            while afterCursor < chars.count - 1, chars[afterCursor] == " " || chars[afterCursor] == "\n" {
                afterCursor += 1
            }
            let isArgLabel = parenDepth > 0 && afterCursor < chars.count - 1 && chars[afterCursor] == ":"
            let isKeyword = BindingLexicalAnalyzer.swiftNonCaptureKeywords.contains(token)
            let isDeclTarget = BindingLexicalAnalyzer.isDeclarationTarget(chars: chars, tokenStart: i)
            if prevNonDot && !isUpperType && !isArgLabel && !isKeyword && !isDeclTarget {
                let activeLocals = visibleLocals.union(BindingLexicalAnalyzer.visibleLocals(in: chars, at: i))
                if !activeLocals.contains(token) { return token }
            }
            i = end
        }
        return nil
    }

    private static func containsSelfMemberAccess(_ code: String) -> Bool {
        let chars = Array(code)
        let target = Array("self.")
        var i = 0
        while i + target.count <= chars.count {
            if Array(chars[i..<(i + target.count)]) == target {
                if i == 0 || !isIdentChar(chars[i - 1]) { return true }
            }
            i += 1
        }
        return false
    }

    private static func splitTopLevelCommas(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var parenDepth = 0, braceDepth = 0, bracketDepth = 0
        for ch in text {
            switch ch {
            case "(": parenDepth += 1
            case ")": parenDepth = max(0, parenDepth - 1)
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            case "[": bracketDepth += 1
            case "]": bracketDepth = max(0, bracketDepth - 1)
            case "," where parenDepth == 0 && braceDepth == 0 && bracketDepth == 0:
                result.append(current)
                current = ""
                continue
            default: break
            }
            current.append(ch)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func topLevelColonIndex(in text: String) -> String.Index? {
        var parenDepth = 0, braceDepth = 0, bracketDepth = 0
        for idx in text.indices {
            switch text[idx] {
            case "(": parenDepth += 1
            case ")": parenDepth = max(0, parenDepth - 1)
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            case "[": bracketDepth += 1
            case "]": bracketDepth = max(0, bracketDepth - 1)
            case ":" where parenDepth == 0 && braceDepth == 0 && bracketDepth == 0:
                return idx
            default: break
            }
        }
        return nil
    }

    private static func isIdentChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    private static func skipSpaces(_ chars: [Character], from idx: Int) -> Int {
        var i = idx
        while i < chars.count, chars[i] == " " { i += 1 }
        return i
    }

    private static func skipBalanced(_ chars: [Character], from start: Int, open: Character, close: Character) -> Int? {
        guard start < chars.count, chars[start] == open else { return nil }
        var depth = 1
        var i = start + 1
        while i < chars.count, depth > 0 {
            if chars[i] == open { depth += 1 }
            else if chars[i] == close { depth -= 1 }
            i += 1
        }
        return depth == 0 ? i : nil
    }

    @Test("SettingsChartIndicatorsView 保持入口兼容、读取 IndicatorRegistry 并实现分栏管理")
    func settingsChartIndicatorsViewPreservesCompatAndUsesRegistry() throws {
        let viewPath = "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift"
        let viewRaw = try rawText(viewPath)
        let viewCode = try squeezed(viewPath)

        #expect(viewCode.contains("structSettingsChartIndicatorsEntryRow:View"))
        #expect(viewCode.contains("publicinit(settings:SettingsStore,engine:TrainingEngine?=nil)"))
        #expect(viewCode.contains("IndicatorRegistry.mainDescriptors"))
        #expect(viewCode.contains("IndicatorRegistry.subChartDescriptors"))
        #expect(!viewCode.contains(".onMove"))
        #expect(!viewCode.contains("editMode"))
        #expect(viewCode.contains("mainOrder"))
        #expect(viewCode.contains("GeometryReader"))
        #expect(viewCode.contains("520"))
        #expect(viewCode.contains("176"))
        #expect(viewCode.contains("82"))
        #expect(viewCode.contains("Spacer(minLength:4)"))
        #expect(viewCode.contains(".fixedSize(horizontal:true,vertical:false)"))
        #expect(viewCode.contains("VStack(alignment:.leading,spacing:2.5)"))
        #expect(viewRaw.contains("恢复全部默认"))
        #expect(!viewRaw.contains("纯裸 K 模式"))
        #expect(!viewCode.contains("nakedModeHeaderBar"))
        #expect(viewCode.contains("ChartIndicatorSync"))

        let detailPath = "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift"
        let detailRaw = try rawText(detailPath)
        let detailCode = try squeezed(detailPath)
        #expect(detailRaw.contains("指标说明 / 公式含义"))
        #expect(detailRaw.contains("恢复默认"))
        #expect(detailRaw.contains("第 3、4 副图仅在竖屏单图放大时显示"))
        #expect(!detailRaw.contains("及大屏"))
        #expect(detailCode.contains("descriptor.summary"))
        #expect(detailCode.contains("resetMainIndicator"))
        #expect(detailCode.contains("resetSubChartIndicator"))
    }

    @Test("主页设置与训练快捷页共用概览视图（Overview 无嵌套 NavigationStack，Sheet 包裹 NavigationStack 并跳转管理专页）")
    func trainingIndicatorQuickSheetUsesNavigationStackRegistryAndSync() throws {
        let sheetPath = "Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift"
        let sheetCode = try squeezed(sheetPath)
        #expect(sheetCode.contains("NavigationStack"))
        #expect(sheetCode.contains("ChartIndicatorsOverviewContent(settings:settings,engine:engine"))
        #expect(sheetCode.contains("ChartIndicatorSync.state(for:settings)"))
        #expect(sheetCode.contains(".toastOverlay(toast.message)"))
        let sheetAppearBody = try Self.sliceBraceBlock(
            in: sheetCode,
            after: ".onAppear"
        )
        #expect(sheetAppearBody.contains("saveState.consumePendingFailureIfCurrent()"))
        #expect(sheetAppearBody.contains("presentToast(message)"))
        let sheetFailureBody = try Self.sliceBraceBlock(
            in: sheetCode,
            after: ".onChange(of:saveState.lastFailureToken)"
        )
        #expect(sheetFailureBody.contains("saveState.consumePendingFailureIfCurrent()"))
        #expect(sheetFailureBody.contains("presentToast(message)"))

        let panelPath = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let panelCode = try squeezed(panelPath)
        #expect(panelCode.contains("ChartIndicatorSync.state(for:dependencies.settings)"))
        #expect(panelCode.contains(".toastOverlay(toast.message)"))
        let panelAppearBody = try Self.sliceBraceBlock(
            in: panelCode,
            after: ".onAppear"
        )
        #expect(panelAppearBody.contains("chartIndicatorSaveState.consumePendingFailureIfCurrent()"))
        #expect(panelAppearBody.contains("presentToast(message)"))
        let panelFailureBody = try Self.sliceBraceBlock(
            in: panelCode,
            after: ".onChange(of:chartIndicatorSaveState.lastFailureToken)"
        )
        #expect(panelFailureBody.contains("chartIndicatorSaveState.consumePendingFailureIfCurrent()"))
        #expect(panelFailureBody.contains("presentToast(message)"))

        let overviewPath = "Sources/KlineTrainerContracts/UI/ChartIndicatorsOverviewView.swift"
        let overviewRaw = try rawText(overviewPath)
        let overviewCode = try squeezed(overviewPath)
        #expect(!overviewCode.contains("NavigationStack"))
        #expect(overviewCode.contains("IndicatorRegistry.mainDescriptors"))
        #expect(overviewCode.contains("IndicatorRegistry.subChartDescriptors"))
        #expect(overviewCode.contains("NavigationLink"))
        #expect(overviewCode.contains("SettingsChartIndicatorsView(settings:settings,engine:engine)"))
        #expect(overviewCode.contains("ChartIndicatorSync.state(for:settings)"))
        #expect(overviewCode.contains("saveState.effectiveConfig(settingsStore:settings,engine:engine)"))
        #expect(!overviewCode.contains("lastFailureToken"))
        #expect(!overviewCode.contains("consumePendingFailureIfCurrent"))
        let persistBody = try Self.sliceBraceBlock(
            in: overviewCode,
            after: "funcpersistSnapshot("
        )
        #expect(persistBody.contains("guardresult.isLatest,saveState.isCurrentGeneration(result.generation)"))
        #expect(persistBody.contains("rollbackDraftOnHomeSettingsFailure()"))
        #expect(!overviewCode.contains("inFlightSaveTask"))
        #expect(!overviewRaw.contains("纯裸 K 模式"))
        #expect(!overviewCode.contains("nakedModeCard"))
        #expect(overviewRaw.contains("管理全部指标与参数"))
        #expect(overviewCode.contains("ChartIndicatorsMainSection("))
        let mainSectionPath = "Sources/KlineTrainerContracts/UI/ChartIndicatorsMainSection.swift"
        let mainSectionRaw = try rawText(mainSectionPath)
        let mainSectionCode = try squeezed(mainSectionPath)
        #expect(mainSectionRaw.contains("已选主图顺序"))
        #expect(mainSectionRaw.contains("点击上方指标可多选开启"))
        #expect(mainSectionRaw.contains("清空关闭"))
        #expect(mainSectionCode.contains("OverviewMainFilter"))
        #expect(mainSectionCode.contains(".onMove"))
        #expect(mainSectionCode.contains("indicatorOrderListContainer("))
        #expect(!mainSectionCode.contains("*40"))
        #expect(!mainSectionCode.contains("orderLabel"))
        #expect(!mainSectionCode.contains("IndicatorChipFlowLayout"))
        #expect(mainSectionCode.contains("moveEnabledMainIndicators"))
        #expect(mainSectionCode.contains("toggleMainIndicator"))
        #expect(mainSectionCode.contains("disableAllMainIndicators"))
        #expect(mainSectionCode.contains("enabledMainTypesInOrder"))
        let chipsMainRange = try #require(mainSectionCode.range(of: "mainChipsRow"))
        let orderMainRange = try #require(mainSectionCode.range(of: "selectedMainOrderBox", options: [], range: chipsMainRange.upperBound..<mainSectionCode.endIndex))
        #expect(chipsMainRange.lowerBound < orderMainRange.lowerBound)

        let subSlotPath = "Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift"
        let subSlotRaw = try rawText(subSlotPath)
        let subSlotCode = try squeezed(subSlotPath)
        #expect(subSlotRaw.contains("第 3、4 副图仅在竖屏单图放大时显示"))
        #expect(subSlotRaw.contains("点击上方指标可多选开启"))
        #expect(!subSlotRaw.contains("及大屏"))
        #expect(!subSlotCode.contains("orderLabel"))
        #expect(subSlotCode.contains(".onMove"))
        #expect(subSlotCode.contains("indicatorOrderListContainer("))
        #expect(!subSlotCode.contains("*40"))
        let subChipsRange = try #require(subSlotCode.range(of: "subChartChipsRow"))
        let subOrderRange = try #require(subSlotCode.range(of: "selectedSlotOrderBox"))
        #expect(subChipsRange.lowerBound < subOrderRange.lowerBound)

        let periodPaneRaw = try rawText("Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift")
        #expect(periodPaneRaw.contains("Text(\"双屏\").tag(DefaultPaneMode.dual)"))
        #expect(!periodPaneRaw.contains("双屏（推荐）"))
        let filterTabBody = try Self.sliceBetween(
            subSlotCode,
            start: "funcfilterTabButton(",
            end: "funcsubChartChipButton("
        )
        #expect(!filterTabBody.contains(".disabled("))

        let mgmtPath = "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift"
        let mgmtCode = try squeezed(mgmtPath)
        #expect(mgmtCode.contains("ChartIndicatorSync.state(for:settings)"))
        #expect(mgmtCode.contains("saveState.effectiveConfig(settingsStore:settings,engine:engine)"))
        #expect(!mgmtCode.contains("lastFailureToken"))
        #expect(!mgmtCode.contains("consumePendingFailureIfCurrent"))
        let applyBody = try Self.sliceBraceBlock(
            in: mgmtCode,
            after: "funcapplyDraftChange("
        )
        #expect(applyBody.contains("saveState.stageDraft(updated,engine:engine)"))
        #expect(applyBody.contains("commitStagedSnapshot(updated,stagedGeneration:stagedGen)"))
        let resetBody = try Self.sliceBraceBlock(
            in: mgmtCode,
            after: "funcresetToDefault()"
        )
        #expect(resetBody.contains("guardresult.isLatest,saveState.isCurrentGeneration(result.generation),debounceTask==nil"))
        let flushBody = try Self.sliceBraceBlock(
            in: mgmtCode,
            after: "funcflushPendingDraftOnDisappear()"
        )
        #expect(flushBody.contains("saveState.flushStagedDraftIfCurrent(draftConfig.normalized(),stagedGeneration:stagedGen,settingsStore:settings,engine:engine)"))
        #expect(!flushBody.contains("requestObserverNotificationOnFailure"))
        #expect(!flushBody.contains("notifyObserverOnFailure"))
        #expect(!flushBody.contains("Task{"))
        #expect(!flushBody.contains("Task("))
        let commitBody = try Self.sliceBraceBlock(
            in: mgmtCode,
            after: "funccommitStagedSnapshot("
        )
        #expect(commitBody.contains("saveState.flushStagedDraftIfCurrent(snapshot,stagedGeneration:stagedGeneration,settingsStore:settings,engine:engine)"))
        #expect(commitBody.contains("guardresult.isLatest,saveState.isCurrentGeneration(result.generation),debounceTask==nil"))

        let stylePickerCode = try squeezed("Sources/KlineTrainerContracts/UI/IndicatorLineStylePicker.swift")
        #expect(stylePickerCode.contains("dashStyle.dashPattern(displayScale:2.0,lineWidthPt:lineWidth)"))

        let colorPickerPath = "Sources/KlineTrainerContracts/UI/IndicatorColorPickerSection.swift"
        let colorPickerCode = try squeezed(colorPickerPath)
        #expect(!colorPickerCode.contains("showExtendedSlots"))
        #expect(!colorPickerCode.contains("supplementaryPresets"))
        #expect(!colorPickerCode.contains("兼容旧预设"))
        #expect(colorPickerCode.contains("count:7"))
        #expect(colorPickerCode.contains(".onChange(of:selectionKey)"))
        let schemeChangeBody = try Self.sliceBetween(
            colorPickerCode,
            start: ".onChange(of:scheme)",
            end: ".onChange(of:pickedColor)"
        )
        #expect(schemeChangeBody.contains("syncPickedColor()"))
    }

    @Test("旧 IndicatorIntStepperRow 与 MainChartIndicatorEditorSection 已彻底移除，无残留死代码")
    func legacyIndicatorIntStepperRowIsDeleted() throws {
        for filePath in try allSwiftFilesUnderSources() {
            let code = try squeezedSource(filePath)
            #expect(!code.contains("IndicatorIntStepperRow"), "\(filePath) 仍残留旧 IndicatorIntStepperRow")
            #expect(!code.contains("MainChartIndicatorEditorSection"), "\(filePath) 仍残留旧 MainChartIndicatorEditorSection")
        }
    }

    @Test("ChartIndicatorOrderListMetrics 实测行高计算覆盖 5/8/13/22 项及异常值且绝不低估高行高")
    func indicatorOrderListMetricsComputesExactHeight() {
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 0, itemCount: 5) == 44)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 220, itemCount: 0) == 44)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: .nan, itemCount: 8) == 44)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 200, itemCount: 5) == 44)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 416, itemCount: 8) == 52)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 624, itemCount: 13) == 48)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 1100, itemCount: 22) == 50)
        #expect(ChartIndicatorOrderListMetrics.clampedMeasuredRowHeight(contentHeight: 9999, itemCount: 5) == 72)
    }
}
