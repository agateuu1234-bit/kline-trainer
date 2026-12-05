// ios/Contracts/Tests/KlineTrainerContractsTests/TrackDEpochSourceGuardTests.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.2 & §6

import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("Track D Training Epoch Source Guards")
struct TrackDEpochSourceGuardTests {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func readRepoFile(_ relPath: String) throws -> String {
        let url = repoRoot.appendingPathComponent(relPath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// 剥除注释与字符串字面量后检查源码中是否出现裸 `!` 强解包/强转（排除 `!=` 与逻辑取反前缀）。
    private func containsForceUnwrapOutsideStringsAndComments(_ source: String) -> Bool {
        let chars = Array(source)
        var i = 0
        var stripped = ""
        while i < chars.count {
            if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                var depth = 1
                i += 2
                while i < chars.count, depth > 0 {
                    if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                        depth += 1; i += 2
                    } else if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "/" {
                        depth -= 1; i += 2
                    } else {
                        i += 1
                    }
                }
                stripped.append(" ")
                continue
            }
            if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                stripped.append("\n")
                continue
            }
            if chars[i] == "\"" {
                stripped.append("\"\"")
                i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            stripped.append(chars[i])
            i += 1
        }
        let s = Array(stripped)
        for idx in s.indices where s[idx] == "!" {
            let next = idx + 1 < s.count ? s[idx + 1] : " "
            if next == "=" { continue } // `!=`
            let prev = idx > 0 ? s[idx - 1] : " "
            if prev.isLetter || prev.isNumber || prev == ")" || prev == "]" || prev == "?" || prev == "}" {
                return true
            }
        }
        return false
    }

    /// 剥除注释（保留字符串字面量与代码）用于检查 table/identifier 引用，避免被注释说明误伤。
    private func stripCommentsPreservingStrings(_ source: String) -> String {
        let chars = Array(source)
        var i = 0
        var out = ""
        while i < chars.count {
            if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                var depth = 1; i += 2
                while i < chars.count, depth > 0 {
                    if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" { depth += 1; i += 2 }
                    else if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "/" { depth -= 1; i += 2 }
                    else { i += 1 }
                }
                continue
            }
            if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if chars[i] == "\"" {
                out.append(chars[i]); i += 1
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        out.append(chars[i]); out.append(chars[i + 1]); i += 2; continue
                    }
                    out.append(chars[i])
                    if chars[i] == "\"" { i += 1; break }
                    i += 1
                }
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    @Test("纯逻辑新文件仅 import Foundation、零 SwiftUI/UIKit、零 pending 表泄漏、零 ! 强解包")
    func pureFoundationLogicFilesHaveNoUIImportsPendingLeaksOrForceUnwraps() throws {
        let pureFiles = [
            "ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochModels.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift",
        ]
        for rel in pureFiles {
            let src = try readRepoFile(rel)
            let codeNoComments = stripCommentsPreservingStrings(src)
            #expect(codeNoComments.contains("import Foundation"), "\(rel) 必须 import Foundation")
            #expect(!codeNoComments.contains("import SwiftUI"), "\(rel) 禁止 import SwiftUI")
            #expect(!codeNoComments.contains("import UIKit"), "\(rel) 禁止 import UIKit")
            #expect(!codeNoComments.contains("pending_training"), "\(rel) 禁止引用 pending_training")
            #expect(!codeNoComments.contains("pending_replay"), "\(rel) 禁止引用 pending_replay")
            #expect(!containsForceUnwrapOutsideStringsAndComments(src), "\(rel) 禁止 ! 强解包")
        }
    }

    @Test("全部新增与重改 Swift 源码文件严格 < 500 行（豁免既有 TrainingView.swift 与 InMemoryFakes.swift）")
    func newAndModifiedSwiftFilesStayUnder500Lines() throws {
        let trackedFiles = [
            "ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift",
            "ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift",
            "ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+EpochRepository.swift",
            "ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/AppState.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryAppLedger.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryAppLedger+Reset.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochModels.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochBarView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveSheetView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochRecordsCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel+Recovery.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift",
        ]
        for rel in trackedFiles {
            let src = try readRepoFile(rel)
            let lineCount = src.split(separator: "\n", omittingEmptySubsequences: false).count
            #expect(lineCount < 500, "\(rel) 当前 \(lineCount) 行，违反 SwiftLint file_length < 500 门禁")
        }
    }

    @Test("新增与改造 UI 视图零 ! 强解包、零 pending_* 泄漏，重置资金保持 0 文本框确认弹窗")
    func uiViewsHaveNoForceUnwrapOrSpoilerAndZeroTextFieldReset() throws {
        let uiFiles = [
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochBarView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveSheetView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochRecordsCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel+Recovery.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift",
            "ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift",
        ]
        for rel in uiFiles {
            let src = try readRepoFile(rel)
            let codeNoComments = stripCommentsPreservingStrings(src)
            #expect(!codeNoComments.contains("pending_training"), "\(rel) 禁止引用 pending_training")
            #expect(!codeNoComments.contains("pending_replay"), "\(rel) 禁止引用 pending_replay")
            #expect(!containsForceUnwrapOutsideStringsAndComments(src), "\(rel) 禁止 ! 强解包")
        }

        let settingsSrc = try readRepoFile("ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift")
        let alertStart = try #require(settingsSrc.range(of: ".alert(SettingsPanelContent.resetConfirmTitle"))
        let alertTail = String(settingsSrc[alertStart.lowerBound...].prefix(600))
        #expect(!alertTail.contains("TextField"), "重置资金二次确认 Alert 不得包含 TextField")

        let archiveSrc = try readRepoFile("ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveSheetView.swift")
        #expect(archiveSrc.contains("TrainingEpochMetadataLimits.maxCustomNameLength"), "必须强制 30 字名称计数")
        #expect(archiveSrc.contains("TrainingEpochMetadataLimits.maxNoteLength"), "必须强制 120 字备注计数")
        #expect(archiveSrc.contains(".destructive"), "删除存档必须使用 .destructive 确认")

        let analyticsViewSrc = try readRepoFile("ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsView.swift")
        let barPos = try #require(analyticsViewSrc.range(of: "AnalyticsEpochBarView("))
        let emptyPos = try #require(analyticsViewSrc.range(of: "content.isEmpty"))
        #expect(barPos.lowerBound < emptyPos.lowerBound, "期次切换条必须渲染在空状态分支之前")
        #expect(analyticsViewSrc.contains("content.hasAuthoritativeHero"), "全过滤活跃期必须支持权威 Hero 保底")
        #expect(analyticsViewSrc.contains("content.diagnostics.hasDiagnosticData"), "全生涯全异常收益率仍渲染 Card 4")
        #expect(analyticsViewSrc.contains("AnalyticsEpochRecordsCardView("), "已封存历史期必须渲染本期全部对局卡片")

        let rootSrc = try readRepoFile("ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift")
        #expect(rootSrc.contains("AnalyticsEpochPresentation("))
        #expect(rootSrc.contains("AnalyticsEpochActions("))
        #expect(rootSrc.contains("onOpenArchiveHistory:"))
        #expect(rootSrc.contains("epochCorruptionMessage:"))
    }
}
