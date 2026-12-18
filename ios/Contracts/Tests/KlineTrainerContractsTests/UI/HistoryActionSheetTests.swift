// ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryActionSheetTests.swift
// Task A7: host-testable static helper for replay button title toggle.
// 平台无关：只 import Foundation（host swift test 直跑，不需 Catalyst）。

import Testing
import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import KlineTrainerContracts

@Suite("HistoryActionSheet host tests")
struct HistoryActionSheetTests {

    private static func makeSampleRecord() -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "sample.sqlite",
            createdAt: 1_700_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2021,
            startMonth: 8,
            totalCapital: 100_000,
            profit: 1_000,
            returnRate: 0.01,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 100
        )
    }

    @Test func replayButtonTitle_toggles() {
        #expect(HistoryActionSheet.replayButtonTitle(hasResumableReplay: false) == "再次训练")
        #expect(HistoryActionSheet.replayButtonTitle(hasResumableReplay: true) == "返回训练")
    }

    // Task 12: nonisolated static — 见 HistoryActionSheet.reviewButtonTitle 注释同理（PR#137 CI 教训）。
    @Test func reviewButtonTitle_toggles() {
        #expect(HistoryActionSheet.reviewButtonTitle(inProgress: false) == "复盘")
        #expect(HistoryActionSheet.reviewButtonTitle(inProgress: true) == "返回复盘")
    }

    @Test func replaySheetPresentation_distinguishesCleanResumableAndCorruptStates() {
        let token = PendingSlotCASToken(kind: .replay, sha256: "239d6c08e2deadbeef")
        let corrupt = HistoryActionSheet.presentation(
            for: .corrupt(reason: "未完成重投存档校验不一致", casToken: token),
            hasReviewInProgress: false,
            canDiscardCorruptReplay: true
        )
        #expect(corrupt.showsDiagnosticCard == true)
        #expect(corrupt.diagnosticTitle == "未完成重投恢复异常")
        #expect(corrupt.diagnosticReason == "未完成重投存档校验不一致")
        #expect(corrupt.casPrefix == "239d6c08e2")
        #expect(corrupt.allowsResumeReplay == false)
        #expect(corrupt.allowsCleanReplay == false)
        #expect(corrupt.allowsRestartReplay == false)
        #expect(corrupt.allowsDiscardCorruptReplay == true)
        #expect(corrupt.reviewTitle == "复盘")

        let resumable = HistoryActionSheet.presentation(
            for: .resumable,
            hasReviewInProgress: true,
            canDiscardCorruptReplay: true
        )
        #expect(resumable.showsDiagnosticCard == false)
        #expect(resumable.allowsResumeReplay == true)
        #expect(resumable.allowsCleanReplay == false)
        #expect(resumable.allowsRestartReplay == true)
        #expect(resumable.allowsDiscardCorruptReplay == false)
        #expect(resumable.reviewTitle == "返回复盘")

        let clean = HistoryActionSheet.presentation(
            for: .cleanRestart,
            hasReviewInProgress: false,
            canDiscardCorruptReplay: true
        )
        #expect(clean.showsDiagnosticCard == false)
        #expect(clean.allowsResumeReplay == false)
        #expect(clean.allowsCleanReplay == true)
        #expect(clean.allowsRestartReplay == false)
        #expect(clean.allowsDiscardCorruptReplay == false)
    }

    #if canImport(UIKit)
    @Test @MainActor func uikitHistoryActionSheet_rendersAllStatesWithinSEBoundsWithAccessibilityIdentifiers() throws {
        let token = PendingSlotCASToken(kind: .replay, sha256: "239d6c08e2cafebabe")
        let corruptSheet = HistoryActionSheet(
            record: Self.makeSampleRecord(),
            replayState: .corrupt(reason: "未完成重投存档数据结构已损坏", casToken: token),
            hasReviewInProgress: false,
            onReview: {},
            onReplay: {},
            onRestartReplay: {},
            onDiscardCorruptReplay: { _ in },
            onCancel: {}
        )
        let resumableSheet = HistoryActionSheet(
            record: Self.makeSampleRecord(),
            replayState: .resumable,
            hasReviewInProgress: false,
            onReview: {},
            onReplay: {},
            onRestartReplay: {},
            onDiscardCorruptReplay: { _ in },
            onCancel: {}
        )
        let cleanSheet = HistoryActionSheet(
            record: Self.makeSampleRecord(),
            replayState: .cleanRestart,
            hasReviewInProgress: false,
            onReview: {},
            onReplay: {},
            onRestartReplay: {},
            onDiscardCorruptReplay: { _ in },
            onCancel: {}
        )

        for sheet in [corruptSheet, resumableSheet, cleanSheet] {
            let host = UIHostingController(rootView: sheet.frame(width: 375, height: 667))
            host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let fit = host.sizeThatFits(in: CGSize(width: 375, height: CGFloat.greatestFiniteMagnitude))
            #expect(fit.width <= 375)
            #expect(fit.height <= 667)

            let renderer = ImageRenderer(content: sheet.frame(width: 375, height: 667))
            renderer.scale = 2
            #expect(renderer.uiImage != nil)
        }

        let sheetURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift")
        let source = try String(contentsOf: sheetURL, encoding: .utf8)
        for identifier in [
            "historyActionReviewButton",
            "historyActionReplayButton",
            "historyActionRestartReplayButton",
            "historyActionCorruptReplayDiagnostic",
            "historyActionDiscardCorruptReplayButton",
            "historyActionCloseButton"
        ] {
            #expect(source.contains(".accessibilityIdentifier(\"\(identifier)\")"))
        }
    }
    #endif
}
