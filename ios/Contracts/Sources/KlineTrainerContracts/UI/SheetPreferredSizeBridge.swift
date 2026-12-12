import SwiftUI
#if canImport(UIKit)
import UIKit

/// iOS 17.6-compatible sheet sizing bridge: walks responder chain to the presented
/// hosting controller and updates `preferredContentSize` on iPad regular-width sheets.
struct SheetPreferredSizeBridge: UIViewControllerRepresentable {
    let kind: AdaptiveSheetKind
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func makeUIViewController(context: Context) -> SheetSizeHostController {
        SheetSizeHostController(kind: kind)
    }

    func updateUIViewController(_ uiViewController: SheetSizeHostController, context: Context) {
        uiViewController.kind = kind
        uiViewController.isRegularWidth = (horizontalSizeClass == .regular)
        uiViewController.applyPreferredSheetSizeIfNeeded()
    }
}

@MainActor
final class SheetSizeHostController: UIViewController {
    var kind: AdaptiveSheetKind
    var isRegularWidth: Bool = false

    init(kind: AdaptiveSheetKind) {
        self.kind = kind
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func loadView() {
        let v = UIView(frame: .zero)
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        view = v
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyPreferredSheetSizeIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyPreferredSheetSizeIfNeeded()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        applyPreferredSheetSizeIfNeeded()
    }

    func applyPreferredSheetSizeIfNeeded() {
        guard AppOrientationController.currentDeviceFamily == .padOrDesktop else { return }
        guard let targetVC = nearestPresentedHostingController() else { return }
        let windowSize = view.window?.bounds.size ?? view.window?.windowScene?.screen.bounds.size
        let windowIsRegular = (view.window?.traitCollection.horizontalSizeClass == .regular)
            || ((windowSize?.width ?? 0) >= 600)
        guard isRegularWidth || windowIsRegular else { return }
        let desired = AdaptiveSheetSizing.preferredSize(for: kind, windowSize: windowSize)
        if targetVC.preferredContentSize != desired {
            targetVC.preferredContentSize = desired
        }
    }

    private func nearestPresentedHostingController() -> UIViewController? {
        var cursor: UIViewController? = self
        while let current = cursor {
            if current.presentingViewController != nil {
                return current
            }
            cursor = current.parent
        }
        var responder: UIResponder? = view.superview
        while let current = responder {
            if let vc = current as? UIViewController, vc.presentingViewController != nil {
                return vc
            }
            responder = current.next
        }
        return nil
    }
}
#endif

extension View {
    @ViewBuilder
    func applyAdaptiveSheetDetents(
        _ detents: Set<PresentationDetent>,
        deviceFamily: AppDeviceFamily
    ) -> some View {
        if AdaptiveSheetSizing.usesPresentationDetents(for: deviceFamily) {
            presentationDetents(detents)
        } else {
            self
        }
    }
}
