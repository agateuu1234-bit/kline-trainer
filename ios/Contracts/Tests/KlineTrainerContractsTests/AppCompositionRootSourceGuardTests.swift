// ios/Contracts/Tests/KlineTrainerContractsTests/AppCompositionRootSourceGuardTests.swift
// spec 2026-08-14 §6.2 R2 族：组合根源码守卫。
//
// 为什么放在 ContractsTests 而不是 PersistenceTests：剥注释/剥字符串字面量的词法扫描器
// (SourceGuardScanner.swift) 在这个 target 里，而 Swift 的 import 是**文件级**的，跨
// target 用不了。重写一份词法器就是本仓一路在批评的「同一件事有两份能力不同的实现」。
//
// 为什么必须剥注释再判（feedback_source_guard_text_source_discipline）：改动前那一行
// 尾部带 `// TODO(NAS) PR11-R1：部署后替换` 注释，改完会删；判据**不得**依赖注释的
// 存在或消失，否则它测的是注释不是代码。
import Foundation
import Testing

/// `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift` 的绝对路径。
/// 由本文件路径回推：Tests/KlineTrainerContractsTests/<本文件> → 上溯 3 层到 ios/Contracts
/// → 再上溯 1 层到 ios/（既有守卫已实证这条路走得通，spec §2.1）。
private var compositionRootPath: String {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()          // KlineTrainerContractsTests
        .deletingLastPathComponent()          // Tests
        .deletingLastPathComponent()          // ios/Contracts
        .deletingLastPathComponent()          // ios
        .appendingPathComponent("KlineTrainer/KlineTrainer/KlineTrainerApp.swift")
        .path
}

private let resolverCall = "AppConfig.resolveBackendBaseURL("

/// 剥注释与字符串字面量、删光空白后的组合根源码。
private func squeezedCompositionRoot() throws -> String {
    try squeezedSource(compositionRootPath)
}

/// squeezed 文本里「`#if DEBUG` 生效区」的片段集合。
/// squeeze 把空白全删了，所以 `#if DEBUG` 变成 `#ifDEBUG`；每段取到最近的
/// `#else` 或 `#endif` 为止（`#else` 之后是非 DEBUG 分支，不算生效区）。
private func debugActiveRegions(_ squeezed: String) -> [String] {
    squeezed.components(separatedBy: "#ifDEBUG").dropFirst().map { segment in
        let end = [segment.range(of: "#else"), segment.range(of: "#endif")]
            .compactMap { $0?.lowerBound }
            .min() ?? segment.endIndex
        return String(segment[segment.startIndex..<end])
    }
}

@Test("R2-0 守卫真的读到了组合根文件（防负向断言假绿）")
func compositionRootIsReadable() throws {
    let squeezed = try squeezedCompositionRoot()
    #expect(!squeezed.isEmpty, "读到的组合根源码是空的 —— 路径推导已失效，下面的断言会恒真")
    #expect(squeezed.contains("AppConfig("), "组合根里找不到 AppConfig( 构造 —— 路径可能指错了文件")
}

@Test("R2-1 组合根经解析函数取后端地址，不是直接写死一个字面量")
func compositionRootUsesResolver() throws {
    let squeezed = try squeezedCompositionRoot()
    let occurrences = squeezed.components(separatedBy: resolverCall).count - 1
    #expect(occurrences == 1, "期望恰好 1 处 \(resolverCall) 调用，实际 \(occurrences) 处")
    #expect(!squeezed.contains("backendBaseURL:URL(string:"),
            "backendBaseURL 实参仍是字面量 URL —— debug 通道没有接上")
}

@Test("R2-2 该调用被 #if DEBUG 包住（Release 二进制不读环境变量）")
func resolverCallIsDebugOnly() throws {
    let squeezed = try squeezedCompositionRoot()
    let total = squeezed.components(separatedBy: resolverCall).count - 1
    let insideDebug = debugActiveRegions(squeezed)
        .reduce(0) { $0 + ($1.components(separatedBy: resolverCall).count - 1) }
    #expect(total >= 1, "组合根里没有解析函数调用 —— 本条判据够不着（fail-closed）")
    #expect(insideDebug == total,
            "有 \(total - insideDebug) 处解析调用在 #if DEBUG 之外 —— Release 会读环境变量")
}
