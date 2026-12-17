// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutPolicy.swift

import Foundation

/// 训练页外接键盘按键抽象（平台无关，供 host 单测与 UIKeyCommand 桥接共用）。
public enum TrainingKeyboardKey: Equatable, Hashable, Sendable {
    case space
    case upArrow
    case downArrow
    case escape
    case character(String)
}

/// 外接键盘修饰键抽象。
public struct TrainingKeyboardModifiers: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = TrainingKeyboardModifiers(rawValue: 1 << 0)
    public static let command = TrainingKeyboardModifiers(rawValue: 1 << 1)
    public static let control = TrainingKeyboardModifiers(rawValue: 1 << 2)
    public static let option = TrainingKeyboardModifiers(rawValue: 1 << 3)
}

/// 键盘快捷键解析后的训练页语义动作。
public enum TrainingKeyboardAction: Equatable, Sendable {
    case holdOrObserve
    case stepReviewForward
    case switchPeriod(PeriodDirection)
    case openTradeBox(TradeAction)
    case dismissTradeBox
    case dismissCrosshair
    case exitDrawingMode
    case selectActivePanel(PanelId)
    case toggleIntradayMode
}

/// 快捷键路由所需的实时状态快照与冲突守卫上下文。
public struct TrainingKeyboardShortcutContext: Equatable, Sendable {
    public let canAdvance: Bool
    public let canBuySell: Bool
    public let canBuy: Bool
    public let canSell: Bool
    public let paneMode: PaneDisplayMode
    public let isTradeBoxOpen: Bool
    public let hasCrosshair: Bool
    public let isDrawingActive: Bool
    public let isTextInputActive: Bool
    public let hasBlockingModalOrAlert: Bool

    public init(
        canAdvance: Bool,
        canBuySell: Bool,
        canBuy: Bool,
        canSell: Bool,
        paneMode: PaneDisplayMode,
        isTradeBoxOpen: Bool,
        hasCrosshair: Bool,
        isDrawingActive: Bool,
        isTextInputActive: Bool,
        hasBlockingModalOrAlert: Bool
    ) {
        self.canAdvance = canAdvance
        self.canBuySell = canBuySell
        self.canBuy = canBuy
        self.canSell = canSell
        self.paneMode = paneMode
        self.isTradeBoxOpen = isTradeBoxOpen
        self.hasCrosshair = hasCrosshair
        self.isDrawingActive = isDrawingActive
        self.isTextInputActive = isTextInputActive
        self.hasBlockingModalOrAlert = hasBlockingModalOrAlert
    }
}

/// D2a 训练页硬件键盘快捷键路由器与输入态防冲突守卫。
public enum TrainingKeyboardShortcutPolicy {
    public static func resolveAction(
        key: TrainingKeyboardKey,
        modifiers: TrainingKeyboardModifiers,
        context: TrainingKeyboardShortcutContext
    ) -> TrainingKeyboardAction? {
        guard !context.hasBlockingModalOrAlert,
              !context.isTextInputActive,
              !hasDisallowedModifier(modifiers) else {
            return nil
        }

        if context.isTradeBoxOpen {
            return key == .escape ? .dismissTradeBox : nil
        }

        switch key {
        case .space:
            guard context.canAdvance else { return nil }
            return context.canBuySell ? .holdOrObserve : .stepReviewForward
        case .upArrow:
            return .switchPeriod(.toLarger)
        case .downArrow:
            return .switchPeriod(.toSmaller)
        case .escape:
            return resolveEscapeAction(context: context)
        case .character(let raw):
            return resolveCharacterAction(raw, context: context)
        }
    }

    private static func hasDisallowedModifier(_ modifiers: TrainingKeyboardModifiers) -> Bool {
        modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option)
    }

    private static func resolveEscapeAction(context: TrainingKeyboardShortcutContext) -> TrainingKeyboardAction? {
        if context.hasCrosshair { return .dismissCrosshair }
        if context.isDrawingActive { return .exitDrawingMode }
        return nil
    }

    private static func resolveCharacterAction(
        _ raw: String,
        context: TrainingKeyboardShortcutContext
    ) -> TrainingKeyboardAction? {
        switch raw.lowercased() {
        case "b":
            return (context.canBuySell && context.canBuy) ? .openTradeBox(.buy) : nil
        case "s":
            return (context.canBuySell && context.canSell) ? .openTradeBox(.sell) : nil
        case "t":
            return .toggleIntradayMode
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            guard let digit = Int(raw), digit >= 1, digit <= 9,
                  context.paneMode.isMultiPanel else {
                return nil
            }
            let visible = context.paneMode.visiblePanels
            guard digit <= visible.count else { return nil }
            return .selectActivePanel(visible[digit - 1])
        default:
            return nil
        }
    }
}
