// CoordinatorDefaultStyleSourceGuardTests.swift
// 画线 P1b 本局默认持久化 Task 6：G1 + G3 源码守卫（D94-D96）。
// ⚠️ 必须落在 KlineTrainerContractsTests——SourceGuardScanner（callSiteCount/squeeze/squeezedSource/
//    contractsDirForGuards）是该测试模块内的 internal 顶层函数，跨 target 取不到。
import Foundation
import Testing
@testable import KlineTrainerContracts

/// G1（D96 + 自动选中 PR 的 D86 + 1b-ii 撤销 PR 的 D102 + P6 全局默认统一注入）：
/// `setDefaultStyle` 写入点仅保留局内编辑与撤销 3 处（`DrawingEditRouter.applyPanelStyleMutation` ×2 +
/// `TrainingEngine.applyUndoEntry` ×1）；断点续训改由 `seedGlobalDefaults` 注入主页全局配置。
@Test func g1_setDefaultStyle_has_exactly_three_call_sites() throws {
    let sites = try callSiteCount("setDefaultStyle(")
    let total = sites.reduce(0) { $0 + $1.count }
    #expect(total == 3, "setDefaultStyle 调用点应恰好 3 个，实测 \(total)：\(sites.map { "\($0.file)×\($0.count)" })")
    #expect(sites.first { $0.file.hasSuffix("DrawingEditRouter.swift") }?.count == 2,
            "路由里应恰好 2 处（D86 画线态分支 + 无选中分支），实测：\(sites.map { "\($0.file)×\($0.count)" })")
    #expect(sites.first { $0.file.hasSuffix("TrainingSessionCoordinator.swift") } == nil,
            "coordinator 主文件不再用旧单槽覆盖全局默认")
    #expect(sites.first { $0.file.hasSuffix("TrainingSessionCoordinator+Replay.swift") } == nil,
            "coordinator Replay 扩展不再用旧单槽覆盖全局默认")
    #expect(sites.first { $0.file.hasSuffix("TrainingEngine.swift") }?.count == 1,
            "引擎里应恰好 1 处（applyUndoEntry 的成对回滚）—— 0 处 = 撤销没回滚默认（D102 失效）")
    let seedSites = try callSiteCount("seedGlobalDefaults(")
    #expect(seedSites.contains { $0.file.hasSuffix("TrainingSessionCoordinator.swift") },
            "coordinator 主文件必须经 seedGlobalDefaults 注入全局默认")
}

/// G3（D95）：`replayBaseline` 在整个模块内受可见性与单一写入口保护，全部 3 个 captureReplayBaseline 调用点
/// 都经 `ReplayBaseline.capture` 并包含 `defaultStyle`，且 `ReplayBaseline.matches` 参与 clean-skip 比较。
@Test func g3_replayBaseline_captures_all_include_defaultStyle() throws {
    let sourcesRoot = contractsDirForGuards.appendingPathComponent("Sources")
    let violations = try evaluateReplayBaselineGuard(sourcesRoot: sourcesRoot)
    #expect(violations.isEmpty, "G3 守卫违规：\(violations)")
}

/// G1/G3 非空跑自检：证明每个扫描分支（含真实目录枚举、跨文件 inout/backtick 绕过、nil ?? 表达式、
/// 可见性放宽与缺 defaultStyle 漏检）都能在合成变异树中稳定命中。
@Test func g1_g3_scanners_are_not_vacuous() throws {
    #expect(try callSiteCount("setDefaultStyleZZZ(").isEmpty)

    let validViolations = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource,
        replaySource: syntheticValidReplaySource
    )
    #expect(validViolations.isEmpty, "合成有效树不应误报：\(validViolations)")

    let crossFileAssign = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource,
        replaySource: syntheticValidReplaySource,
        extraRelativePath: "Other/Sneaky.swift",
        extraSource: "func sneak(_ c: TrainingSessionCoordinator) { c.replayBaseline = ReplayBaseline() }\n"
    )
    #expect(crossFileAssign.contains { $0.contains("invalid-rhs") && $0.contains("Other/Sneaky.swift") })

    let localInout = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource + "\nfunc m() { mutate(&replayBaseline) }\n",
        replaySource: syntheticValidReplaySource
    )
    #expect(localInout.contains { $0.contains("inout-bypass") && $0.contains("TrainingSessionCoordinator.swift") })

    let crossFileInout = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource,
        replaySource: syntheticValidReplaySource,
        extraRelativePath: "Other/Sneaky.swift",
        extraSource: "func sneak(_ coordinator: TrainingSessionCoordinator) { mutate(&coordinator.replayBaseline) }\n"
    )
    #expect(crossFileInout.contains { $0.contains("inout-bypass") && $0.contains("Other/Sneaky.swift") })

    let nilCoalesce = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource.replacingOccurrences(
            of: "replayBaseline = nil", with: "replayBaseline = nil ?? ReplayBaseline()"
        ),
        replaySource: syntheticValidReplaySource
    )
    #expect(nilCoalesce.contains { $0.contains("invalid-rhs") })

    let backtickAssign = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource.replacingOccurrences(
            of: "replayBaseline = nil", with: "self.`replayBaseline` = ReplayBaseline()"
        ),
        replaySource: syntheticValidReplaySource
    )
    #expect(backtickAssign.contains { $0.contains("invalid-rhs") })

    let widenedVisibility = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource.replacingOccurrences(
            of: "private var replayBaseline", with: "internal var replayBaseline"
        ),
        replaySource: syntheticValidReplaySource
    )
    #expect(widenedVisibility.contains { $0.contains("visibility-bypass") })

    let captureWrongSource = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource,
        replaySource: syntheticValidReplaySource.replacingOccurrences(
            of: "defaultStyle: engine.drawingSession.defaultStyle",
            with: "defaultStyle: DrawingDefaultStyle()"
        )
    )
    #expect(captureWrongSource.contains { $0.contains("capture-missing-defaultStyle") })

    let matchesOmitted = try runSyntheticGuardTree(
        coordinatorSource: syntheticValidCoordinatorSource,
        replaySource: syntheticValidReplaySource.replacingOccurrences(
            of: "&& defaultStyle == engine.drawingSession.defaultStyle",
            with: ""
        )
    )
    #expect(matchesOmitted.contains { $0.contains("matches-missing-defaultStyle") })
}

// MARK: - G3 Source Guard Evaluator & Helpers

private func evaluateReplayBaselineGuard(sourcesRoot: URL) throws -> [String] {
    let files = try discoverSwiftFiles(under: sourcesRoot)
    guard !files.isEmpty else { return ["empty-sources: \(sourcesRoot.path)"] }

    var violations: [String] = []
    var captureCount = 0
    var nilCount = 0
    var captureCallSites = 0
    var coordinatorFileFound = false
    var replayRawSource: String?

    for fileURL in files {
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        let relPath = relativePath(of: fileURL, root: sourcesRoot)
        let bounded = codeTextPreservingBoundaries(raw)
        if fileURL.lastPathComponent == "TrainingSessionCoordinator.swift" {
            coordinatorFileFound = true
            if !containsPrivateReplayBaselineDecl(bounded) {
                violations.append("visibility-bypass: \(relPath)")
            }
        }
        if fileURL.lastPathComponent == "TrainingSessionCoordinator+Replay.swift" {
            replayRawSource = raw
        }
        if containsInoutReplayBaselineReference(in: bounded) {
            violations.append("inout-bypass: \(relPath)")
        }
        let assignStats = scanReplayBaselineAssignments(in: bounded, relPath: relPath)
        violations.append(contentsOf: assignStats.invalidViolations)
        captureCount += assignStats.captureCount
        nilCount += assignStats.nilCount
        captureCallSites += callCount(inSqueezed: squeezedText(raw), pattern: "captureReplayBaseline(")
    }

    if !coordinatorFileFound { violations.append("missing-file: TrainingSessionCoordinator.swift") }
    if captureCount != 1 || nilCount != 1 {
        violations.append("count-mismatch: capture=\(captureCount), nil=\(nilCount)")
    }
    if captureCallSites != 3 {
        violations.append("call-count-mismatch: captureReplayBaseline calls=\(captureCallSites)")
    }
    violations.append(contentsOf: evaluateReplayFileChecks(replayRawSource: replayRawSource))
    return violations
}

private func evaluateReplayFileChecks(replayRawSource: String?) -> [String] {
    guard let replayRaw = replayRawSource else {
        return ["missing-file: TrainingSessionCoordinator+Replay.swift"]
    }
    var violations: [String] = []
    let sq = squeezedText(replayRaw)
    if let capStart = sq.range(of: "funccapture(from")?.upperBound,
       let capEnd = sq.range(of: "funcmatches(", range: capStart..<sq.endIndex)?.lowerBound {
        if !sq[capStart..<capEnd].contains("defaultStyle:engine.drawingSession.defaultStyle") {
            violations.append("capture-missing-defaultStyle")
        }
    } else {
        violations.append("capture-missing-defaultStyle: section not found")
    }
    if let matStart = sq.range(of: "funcmatches(")?.upperBound,
       let matEnd = sq.range(of: "extensionTrainingSessionCoordinator", range: matStart..<sq.endIndex)?.lowerBound {
        if !sq[matStart..<matEnd].contains("defaultStyle==engine.drawingSession.defaultStyle") {
            violations.append("matches-missing-defaultStyle")
        }
    } else {
        violations.append("matches-missing-defaultStyle: section not found")
    }
    return violations
}

private func discoverSwiftFiles(under root: URL) throws -> [URL] {
    guard let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { return [] }
    var urls: [URL] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
        urls.append(url)
    }
    return urls.sorted { $0.path < $1.path }
}

private func relativePath(of fileURL: URL, root: URL) -> String {
    let rootPath = root.standardizedFileURL.path
    let filePath = fileURL.standardizedFileURL.path
    if filePath.hasPrefix(rootPath + "/") {
        return String(filePath.dropFirst(rootPath.count + 1))
    }
    return fileURL.lastPathComponent
}

private func isGuardIdentChar(_ ch: Character) -> Bool {
    ch.isLetter || ch.isNumber || ch == "_"
}

private func containsPrivateReplayBaselineDecl(_ bounded: String) -> Bool {
    for needle in ["private var replayBaseline", "private var `replayBaseline`"] {
        var start = bounded.startIndex
        while let range = bounded.range(of: needle, range: start..<bounded.endIndex) {
            let beforeOK = range.lowerBound == bounded.startIndex
                || !isGuardIdentChar(bounded[bounded.index(before: range.lowerBound)])
            let afterOK = range.upperBound == bounded.endIndex
                || !isGuardIdentChar(bounded[range.upperBound])
            if beforeOK && afterOK { return true }
            start = range.upperBound
        }
    }
    return false
}

private func skipSpaces(_ chars: [Character], from idx: Int) -> Int {
    var i = idx
    while i < chars.count, chars[i] == " " { i += 1 }
    return i
}

private func readIdentifierToken(_ chars: [Character], from idx: Int) -> (name: String, next: Int)? {
    guard idx < chars.count else { return nil }
    if chars[idx] == "`" {
        var j = idx + 1
        while j < chars.count, isGuardIdentChar(chars[j]) { j += 1 }
        guard j > idx + 1, j < chars.count, chars[j] == "`" else { return nil }
        return (String(chars[(idx + 1)..<j]), j + 1)
    }
    guard isGuardIdentChar(chars[idx]) else { return nil }
    var j = idx
    while j < chars.count, isGuardIdentChar(chars[j]) { j += 1 }
    return (String(chars[idx..<j]), j)
}

private func skipBalancedPair(_ chars: [Character], from idx: Int, open: Character, close: Character) -> Int {
    guard idx < chars.count, chars[idx] == open else { return idx }
    var depth = 1
    var i = idx + 1
    while i < chars.count, depth > 0 {
        if chars[i] == open { depth += 1 } else if chars[i] == close { depth -= 1 }
        i += 1
    }
    return i
}

private func containsInoutReplayBaselineReference(in bounded: String) -> Bool {
    let chars = Array(bounded)
    var i = 0
    while i < chars.count {
        if chars[i] == "&" {
            let isLogicalAnd = (i > 0 && chars[i - 1] == "&") || (i + 1 < chars.count && chars[i + 1] == "&")
            if !isLogicalAnd, let lastMember = lastLValueMemberAfterAddressOf(chars, from: i + 1),
               lastMember == "replayBaseline" {
                return true
            }
        }
        i += 1
    }
    return false
}

private func lastLValueMemberAfterAddressOf(_ chars: [Character], from idx: Int) -> String? {
    var pos = skipSpaces(chars, from: idx)
    var lastName: String?
    while let token = readIdentifierToken(chars, from: pos) {
        lastName = token.name
        pos = skipSpaces(chars, from: token.next)
        while pos < chars.count && (chars[pos] == "(" || chars[pos] == "[") {
            let open = chars[pos]
            let close: Character = open == "(" ? ")" : "]"
            pos = skipSpaces(chars, from: skipBalancedPair(chars, from: pos, open: open, close: close))
        }
        guard pos < chars.count, chars[pos] == "." else { break }
        pos = skipSpaces(chars, from: pos + 1)
    }
    return lastName
}

private func scanReplayBaselineAssignments(
    in bounded: String,
    relPath: String
) -> (invalidViolations: [String], captureCount: Int, nilCount: Int) {
    let chars = Array(bounded)
    var invalidViolations: [String] = []
    var captureCount = 0
    var nilCount = 0
    var i = 0
    while i < chars.count {
        let beforeOK = i == 0 || (!isGuardIdentChar(chars[i - 1]) && chars[i - 1] != "`")
        guard beforeOK, let tok = readIdentifierToken(chars, from: i), tok.name == "replayBaseline" else {
            i += 1
            continue
        }
        i = tok.next
        let eqIdx = skipSpaces(chars, from: i)
        guard eqIdx < chars.count, chars[eqIdx] == "=" else { continue }
        if eqIdx + 1 < chars.count, chars[eqIdx + 1] == "=" { continue }
        let rhsStart = skipSpaces(chars, from: eqIdx + 1)
        switch classifyReplayBaselineRHS(chars, from: rhsStart) {
        case .validNil: nilCount += 1
        case .validCapture: captureCount += 1
        case .invalid: invalidViolations.append("invalid-rhs: \(relPath)")
        }
    }
    return (invalidViolations, captureCount, nilCount)
}

private enum ReplayBaselineRHSKind {
    case validNil
    case validCapture
    case invalid
}

private func hasChainingOrOperatorContinuation(_ chars: [Character], from idx: Int) -> Bool {
    let pos = skipSpaces(chars, from: idx)
    guard pos < chars.count else { return false }
    let badStarters: Set<Character> = ["?", ".", "(", "[", "!", "=", "&", "|", "+", "-", "*", "/"]
    if badStarters.contains(chars[pos]) { return true }
    if let tok = readIdentifierToken(chars, from: pos), tok.name == "as" || tok.name == "is" {
        return true
    }
    return false
}

private func classifyReplayBaselineRHS(_ chars: [Character], from idx: Int) -> ReplayBaselineRHSKind {
    guard let first = readIdentifierToken(chars, from: idx) else { return .invalid }
    if first.name == "nil" && (idx < chars.count && chars[idx] != "`") {
        return hasChainingOrOperatorContinuation(chars, from: first.next) ? .invalid : .validNil
    }
    guard first.name == "ReplayBaseline" else { return .invalid }
    let dotIdx = skipSpaces(chars, from: first.next)
    guard dotIdx < chars.count, chars[dotIdx] == "." else { return .invalid }
    guard let method = readIdentifierToken(chars, from: skipSpaces(chars, from: dotIdx + 1)),
          method.name == "capture" else { return .invalid }
    let parenIdx = skipSpaces(chars, from: method.next)
    guard parenIdx < chars.count, chars[parenIdx] == "(" else { return .invalid }
    let afterClose = skipBalancedPair(chars, from: parenIdx, open: "(", close: ")")
    guard afterClose <= chars.count, afterClose > parenIdx + 1, chars[afterClose - 1] == ")" else {
        return .invalid
    }
    return hasChainingOrOperatorContinuation(chars, from: afterClose) ? .invalid : .validCapture
}

// MARK: - Synthetic Mutation Trees

private let syntheticValidCoordinatorSource = """
final class TrainingSessionCoordinator {
    private var replayBaseline: ReplayBaseline?
    func captureReplayBaseline(from engine: TrainingEngine) {
        replayBaseline = ReplayBaseline.capture(from: engine)
    }
    func endSession() {
        replayBaseline = nil
    }
    func recaptureReplayBaselineForTesting(_ engine: TrainingEngine) {
        captureReplayBaseline(from: engine)
    }
}
"""

private let syntheticValidReplaySource = """
struct ReplayBaseline {
    static func capture(from engine: TrainingEngine) -> ReplayBaseline {
        ReplayBaseline(defaultStyle: engine.drawingSession.defaultStyle)
    }
    func matches(_ engine: TrainingEngine) -> Bool {
        true && defaultStyle == engine.drawingSession.defaultStyle
    }
}
extension TrainingSessionCoordinator {
    func replay() { captureReplayBaseline(from: engine) }
    func resumePendingReplay() { captureReplayBaseline(from: engine) }
}
"""

private func runSyntheticGuardTree(
    coordinatorSource: String,
    replaySource: String,
    extraRelativePath: String? = nil,
    extraSource: String? = nil
) throws -> [String] {
    let tempRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("g3-guard-\(UUID().uuidString)", isDirectory: true)
    let engineDir = tempRoot.appendingPathComponent("TrainingEngine", isDirectory: true)
    try FileManager.default.createDirectory(at: engineDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try coordinatorSource.write(
        to: engineDir.appendingPathComponent("TrainingSessionCoordinator.swift"),
        atomically: true,
        encoding: .utf8
    )
    try replaySource.write(
        to: engineDir.appendingPathComponent("TrainingSessionCoordinator+Replay.swift"),
        atomically: true,
        encoding: .utf8
    )
    if let rel = extraRelativePath, let extra = extraSource {
        let extraURL = tempRoot.appendingPathComponent(rel)
        try FileManager.default.createDirectory(
            at: extraURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try extra.write(to: extraURL, atomically: true, encoding: .utf8)
    }
    return try evaluateReplayBaselineGuard(sourcesRoot: tempRoot)
}
