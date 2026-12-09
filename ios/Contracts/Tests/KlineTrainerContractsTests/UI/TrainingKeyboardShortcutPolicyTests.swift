// ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingKeyboardShortcutPolicyTests.swift

import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("TrainingKeyboardShortcutPolicyTests")
struct TrainingKeyboardShortcutPolicyTests {

    private func makeContext(
        canAdvance: Bool = true,
        canBuySell: Bool = true,
        canBuy: Bool = true,
        canSell: Bool = true,
        paneMode: PaneDisplayMode = .dual,
        isTradeBoxOpen: Bool = false,
        hasCrosshair: Bool = false,
        isDrawingActive: Bool = false,
        isTextInputActive: Bool = false,
        hasBlockingModalOrAlert: Bool = false
    ) -> TrainingKeyboardShortcutContext {
        TrainingKeyboardShortcutContext(
            canAdvance: canAdvance,
            canBuySell: canBuySell,
            canBuy: canBuy,
            canSell: canSell,
            paneMode: paneMode,
            isTradeBoxOpen: isTradeBoxOpen,
            hasCrosshair: hasCrosshair,
            isDrawingActive: isDrawingActive,
            isTextInputActive: isTextInputActive,
            hasBlockingModalOrAlert: hasBlockingModalOrAlert
        )
    }

    @Test("Space advances bar according to trading vs review mode when canAdvance is true")
    func spaceAdvancement() {
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .space,
                modifiers: [],
                context: makeContext(canAdvance: true, canBuySell: true)
            ) == .holdOrObserve
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .space,
                modifiers: [],
                context: makeContext(canAdvance: true, canBuySell: false)
            ) == .stepReviewForward
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .space,
                modifiers: [],
                context: makeContext(canAdvance: false, canBuySell: true)
            ) == nil
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .space,
                modifiers: [],
                context: makeContext(canAdvance: false, canBuySell: false)
            ) == nil
        )
    }

    @Test("Up and Down arrows map cleanly to period combo switch directions")
    func arrowKeysSwitchPeriods() {
        let ctx = makeContext()
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .upArrow, modifiers: [], context: ctx) == .switchPeriod(.toLarger))
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .downArrow, modifiers: [], context: ctx) == .switchPeriod(.toSmaller))
    }

    @Test("B and S keys honor canBuySell, canBuy, canSell, and shift case normalization")
    func buyAndSellShortcuts() {
        let normal = makeContext(canBuySell: true, canBuy: true, canSell: true)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("b"), modifiers: [], context: normal) == .openTradeBox(.buy))
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .character("B"), modifiers: [.shift], context: normal
            ) == .openTradeBox(.buy)
        )
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("s"), modifiers: [], context: normal) == .openTradeBox(.sell))
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .character("S"), modifiers: [.shift], context: normal
            ) == .openTradeBox(.sell)
        )

        let noBuy = makeContext(canBuySell: true, canBuy: false, canSell: true)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("b"), modifiers: [], context: noBuy) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("s"), modifiers: [], context: noBuy) == .openTradeBox(.sell))

        let noSell = makeContext(canBuySell: true, canBuy: true, canSell: false)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("b"), modifiers: [], context: noSell) == .openTradeBox(.buy))
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("s"), modifiers: [], context: noSell) == nil)

        let review = makeContext(canBuySell: false, canBuy: true, canSell: true)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("b"), modifiers: [], context: review) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("s"), modifiers: [], context: review) == nil)
    }

    @Test("Escape resolves strictly in priority: tradeBox > crosshair > drawingMode > nil")
    func escapePriority() {
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .escape,
                modifiers: [],
                context: makeContext(isTradeBoxOpen: true, hasCrosshair: true, isDrawingActive: true)
            ) == .dismissTradeBox
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .escape,
                modifiers: [],
                context: makeContext(isTradeBoxOpen: false, hasCrosshair: true, isDrawingActive: true)
            ) == .dismissCrosshair
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .escape,
                modifiers: [],
                context: makeContext(isTradeBoxOpen: false, hasCrosshair: false, isDrawingActive: true)
            ) == .exitDrawingMode
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(
                key: .escape,
                modifiers: [],
                context: makeContext(isTradeBoxOpen: false, hasCrosshair: false, isDrawingActive: false)
            ) == nil
        )
    }

    @Test("1 and 2 keys switch active panel only when dual-pane mode is active")
    func numericKeysSwitchDualPanelsOnly() {
        let dual = makeContext(paneMode: .dual)
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("1"), modifiers: [], context: dual) == .selectActivePanel(.upper)
        )
        #expect(
            TrainingKeyboardShortcutPolicy.resolveAction(key: .character("2"), modifiers: [], context: dual) == .selectActivePanel(.lower)
        )

        let singleUpper = makeContext(paneMode: .single(.upper))
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("1"), modifiers: [], context: singleUpper) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("2"), modifiers: [], context: singleUpper) == nil)
    }

    @Test("System modifier keys, modal alerts, text input, and open trade box suppress conflicting shortcuts")
    func conflictAndModalSuppressionGuards() {
        let allKeys: [TrainingKeyboardKey] = [
            .space, .upArrow, .downArrow, .escape,
            .character("b"), .character("s"), .character("1"), .character("2")
        ]

        // Command/Control/Option modifiers always suppress
        for modifier in [TrainingKeyboardModifiers.command, .control, .option] {
            for key in allKeys {
                #expect(
                    TrainingKeyboardShortcutPolicy.resolveAction(
                        key: key,
                        modifiers: modifier,
                        context: makeContext(isDrawingActive: true)
                    ) == nil
                )
            }
        }

        // Blocking modal/alert suppresses all keys including Escape
        for key in allKeys {
            #expect(
                TrainingKeyboardShortcutPolicy.resolveAction(
                    key: key,
                    modifiers: [],
                    context: makeContext(isTradeBoxOpen: true, hasBlockingModalOrAlert: true)
                ) == nil
            )
        }

        // Text input focus suppresses all keys
        for key in allKeys {
            #expect(
                TrainingKeyboardShortcutPolicy.resolveAction(
                    key: key,
                    modifiers: [],
                    context: makeContext(hasCrosshair: true, isDrawingActive: true, isTextInputActive: true)
                ) == nil
            )
        }

        // When trade box is open (and not text-focused), only Escape resolves
        let tradeOpenCtx = makeContext(isTradeBoxOpen: true, isTextInputActive: false)
        for key in allKeys where key != .escape {
            #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: key, modifiers: [], context: tradeOpenCtx) == nil)
        }
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .escape, modifiers: [], context: tradeOpenCtx) == .dismissTradeBox)
    }

    @Test("Source guard verifies AppRootView forwards isRootModalActive and TrainingView guards all 14 modal states")
    func modalBlockingWiringSourceGuard() throws {
        let contractsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootViewSource = try String(
            contentsOf: contractsDir.appendingPathComponent("Sources/KlineTrainerContracts/App/AppRootView.swift"),
            encoding: .utf8
        )
        let trainingViewSource = try String(
            contentsOf: contractsDir.appendingPathComponent("Sources/KlineTrainerContracts/UI/TrainingView.swift"),
            encoding: .utf8
        )

        #expect(rootViewSource.contains("isRootModalActive: router.activeModal != nil"))
        let requiredFlags = [
            "finalizeFailed",
            "replaySettlementFailed",
            "confirmingEnd",
            "confirmingDeleteDrawing",
            "confirmingDeletePolylineNode",
            "backFailed",
            "exitInFlight",
            "cannotPreserveOnExit",
            "discardFailedFrom != nil",
            "confirmingEndReview",
            "reviewFailedAction != nil",
            "drawingSettingsPresented",
            "showsIndicatorSheet",
            "showsPeriodSheet",
            "isRootModalActive"
        ]
        #expect(trainingViewSource.contains("hasBlockingKeyboardModal"))
        for flag in requiredFlags {
            #expect(trainingViewSource.contains(flag))
        }
    }
}
