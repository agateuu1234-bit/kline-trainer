#if canImport(UIKit)
import SwiftUI
import UIKit

/// 挂在 SwiftUI 根视图与 `.sheet` 内容上的零渲染桥接视图：将 `DisplayMode` 同步到宿主 `UIWindow.overrideUserInterfaceStyle`。
struct WindowAppearanceBridge: UIViewRepresentable {
    let displayMode: DisplayMode

    func makeUIView(context: Context) -> WindowAppearanceProbeView {
        let view = WindowAppearanceProbeView(frame: .zero)
        view.displayMode = displayMode
        return view
    }

    func updateUIView(_ uiView: WindowAppearanceProbeView, context: Context) {
        uiView.displayMode = displayMode
    }
}

@MainActor
final class WindowAppearanceProbeView: UIView {
    var displayMode: DisplayMode = .system {
        didSet {
            syncWindowAppearance()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncWindowAppearance()
    }

    private func syncWindowAppearance() {
        guard let window else { return }
        WindowAppearanceApplier.apply(displayMode: displayMode, to: window)
    }
}
#endif
