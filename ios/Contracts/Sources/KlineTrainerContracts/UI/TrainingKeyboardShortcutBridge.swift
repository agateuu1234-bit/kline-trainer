// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutBridge.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
private func makeEmptyShortcutInputView() -> UIView {
    let view = UIView(frame: .zero)
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    return view
}

/// 训练页外接键盘响应宿主视图：非交互透明承载层，仅在不处于输入/弹窗抑制态时允许成为 First Responder。
@MainActor
final class ResponderHostView: UIView {
    var isSuppressed: Bool = false
    private let emptyInputView = makeEmptyShortcutInputView()

    override var canBecomeFirstResponder: Bool { !isSuppressed }
    override var inputView: UIView? { emptyInputView }
}

/// 将 `UIKeyCommand` 转发给 `TrainingKeyboardShortcutPolicy` 的 UIKit 宿主控制器。
@MainActor
final class TrainingKeyboardShortcutHostController: UIViewController {
    var context: TrainingKeyboardShortcutContext
    var onAction: (TrainingKeyboardAction) -> Void
    var isSuppressed: Bool

    private lazy var cachedKeyCommands: [UIKeyCommand] = buildKeyCommands()
    private let emptyInputView = makeEmptyShortcutInputView()
    var responderLookupRootProvider: (() -> UIView?)?
    private(set) var responderClaimAttempts = 0

    init(
        context: TrainingKeyboardShortcutContext,
        onAction: @escaping (TrainingKeyboardAction) -> Void
    ) {
        self.context = context
        self.onAction = onAction
        self.isSuppressed = context.hasBlockingModalOrAlert || context.isTextInputActive
        super.init(nibName: nil, bundle: nil)
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleTextInputDidEndEditing(_:)),
            name: UITextField.textDidEndEditingNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleTextInputDidEndEditing(_:)),
            name: UITextView.textDidEndEditingNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func loadView() {
        let hostView = ResponderHostView(frame: .zero)
        hostView.backgroundColor = .clear
        hostView.isOpaque = false
        hostView.isUserInteractionEnabled = false
        hostView.isSuppressed = isSuppressed
        hostView.inputAssistantItem.leadingBarButtonGroups = []
        hostView.inputAssistantItem.trailingBarButtonGroups = []
        self.view = hostView
    }

    override var canBecomeFirstResponder: Bool { !isSuppressed }
    override var inputView: UIView? { emptyInputView }

    override var keyCommands: [UIKeyCommand]? {
        (isSuppressed || hasActiveTextInputFirstResponder()) ? nil : cachedKeyCommands
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncResponderState(previousSuppressed: isSuppressed, forceClaim: true)
    }

    func updateState(
        context: TrainingKeyboardShortcutContext,
        onAction: @escaping (TrainingKeyboardAction) -> Void
    ) {
        let previousSuppressed = isSuppressed
        self.context = context
        self.onAction = onAction
        self.isSuppressed = context.hasBlockingModalOrAlert || context.isTextInputActive
        if let hostView = view as? ResponderHostView {
            hostView.isSuppressed = isSuppressed
        }
        syncResponderState(previousSuppressed: previousSuppressed, forceClaim: false)
    }

    func tearDownResponder() {
        isSuppressed = true
        NotificationCenter.default.removeObserver(self)
        if let hostView = view as? ResponderHostView {
            hostView.isSuppressed = true
        }
        resignShortcutResponderIfNeeded()
    }

    @objc private func handleTextInputDidEndEditing(_ notification: Notification) {
        guard !isSuppressed else { return }
        scheduleClaimFirstResponderIfEligible()
    }

    private func resignShortcutResponderIfNeeded() {
        if isFirstResponder {
            resignFirstResponder()
        } else if viewIfLoaded?.isFirstResponder == true {
            viewIfLoaded?.resignFirstResponder()
        }
    }

    private func scheduleClaimFirstResponderIfEligible() {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  !self.isSuppressed,
                  (self.responderLookupRootProvider?() ?? self.viewIfLoaded?.window) != nil,
                  !self.hasActiveTextInputFirstResponder(),
                  !self.isFirstResponder else {
                return
            }
            self.responderClaimAttempts += 1
            _ = self.becomeFirstResponder()
        }
    }

    private func syncResponderState(previousSuppressed: Bool, forceClaim: Bool) {
        if isSuppressed {
            resignShortcutResponderIfNeeded()
            return
        }

        if hasActiveTextInputFirstResponder() {
            resignShortcutResponderIfNeeded()
            // If suppression just lifted while UIKit is still resigning the dismissing text input,
            // schedule a deferred re-claim check so focus is recovered once the text field tears down.
            if forceClaim || previousSuppressed {
                scheduleClaimFirstResponderIfEligible()
            }
            return
        }

        if forceClaim || previousSuppressed || !isFirstResponder {
            scheduleClaimFirstResponderIfEligible()
        }
    }

    private func buildKeyCommands() -> [UIKeyCommand] {
        let selector = #selector(handleShortcutKeyCommand(_:))
        var commands: [UIKeyCommand] = [
            UIKeyCommand(input: " ", modifierFlags: [], action: selector),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: selector),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: selector),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: selector),
            UIKeyCommand(input: "b", modifierFlags: [], action: selector),
            UIKeyCommand(input: "b", modifierFlags: .shift, action: selector),
            UIKeyCommand(input: "s", modifierFlags: [], action: selector),
            UIKeyCommand(input: "s", modifierFlags: .shift, action: selector),
            UIKeyCommand(input: "t", modifierFlags: [], action: selector),
            UIKeyCommand(input: "t", modifierFlags: .shift, action: selector)
        ]
        for digit in 1...9 {
            commands.append(UIKeyCommand(input: "\(digit)", modifierFlags: [], action: selector))
        }
        for command in commands {
            command.wantsPriorityOverSystemBehavior = true
        }
        return commands
    }

    @objc private func handleShortcutKeyCommand(_ command: UIKeyCommand) {
        guard !isSuppressed, !hasActiveTextInputFirstResponder() else { return }
        guard let mappedKey = Self.mapKey(from: command.input) else { return }
        let modifiers = Self.mapModifiers(from: command.modifierFlags)
        guard let action = TrainingKeyboardShortcutPolicy.resolveAction(
            key: mappedKey,
            modifiers: modifiers,
            context: context
        ) else {
            return
        }
        onAction(action)
    }

    private func hasActiveTextInputFirstResponder() -> Bool {
        guard let rootView = responderLookupRootProvider?() ?? viewIfLoaded?.window else { return false }
        return Self.findFirstResponder(in: rootView) is UITextInput
    }

    private static func findFirstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder {
            return view
        }
        for subview in view.subviews {
            if let responder = findFirstResponder(in: subview) {
                return responder
            }
        }
        return nil
    }

    private static func mapKey(from input: String?) -> TrainingKeyboardKey? {
        guard let input else { return nil }
        switch input {
        case " ":
            return .space
        case UIKeyCommand.inputUpArrow:
            return .upArrow
        case UIKeyCommand.inputDownArrow:
            return .downArrow
        case UIKeyCommand.inputEscape:
            return .escape
        default:
            return .character(input)
        }
    }

    private static func mapModifiers(from flags: UIKeyModifierFlags) -> TrainingKeyboardModifiers {
        var result: TrainingKeyboardModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.alternate) { result.insert(.option) }
        return result
    }
}

/// 将隐藏键盘宿主控制器挂载到训练页的 SwiftUI 桥接器。
struct TrainingKeyboardShortcutBridge: UIViewControllerRepresentable {
    let context: TrainingKeyboardShortcutContext
    let onAction: (TrainingKeyboardAction) -> Void

    func makeUIViewController(context uiContext: Context) -> TrainingKeyboardShortcutHostController {
        TrainingKeyboardShortcutHostController(context: context, onAction: onAction)
    }

    func updateUIViewController(_ uiViewController: TrainingKeyboardShortcutHostController, context uiContext: Context) {
        uiViewController.updateState(context: context, onAction: onAction)
    }

    static func dismantleUIViewController(_ uiViewController: TrainingKeyboardShortcutHostController, coordinator: ()) {
        uiViewController.tearDownResponder()
    }
}
#endif
