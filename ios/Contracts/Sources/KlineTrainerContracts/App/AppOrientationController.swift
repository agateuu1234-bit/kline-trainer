import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Platform-agnostic interface orientation mask options for page-level rotation control.
public struct OrientationMaskOptions: OptionSet, Equatable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let portrait = OrientationMaskOptions(rawValue: 1 << 0)
    public static let landscapeLeft = OrientationMaskOptions(rawValue: 1 << 1)
    public static let landscapeRight = OrientationMaskOptions(rawValue: 1 << 2)
    public static let portraitUpsideDown = OrientationMaskOptions(rawValue: 1 << 3)
    public static let landscape: OrientationMaskOptions = [.landscapeLeft, .landscapeRight]
    public static let allButUpsideDown: OrientationMaskOptions = [.portrait, .landscapeLeft, .landscapeRight]
    public static let all: OrientationMaskOptions = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]
}

/// Device family governing orientation lock policy (decoupled from Split View size classes).
public enum AppDeviceFamily: Equatable, Sendable {
    case phone
    case padOrDesktop
}

/// Top-level route scope controlling whether landscape orientation is allowed.
public enum AppOrientationScope: Equatable, Sendable {
    case portraitOnly
    case trainingAllowLandscape
    case allOrientations
}

/// Physical orientation axis reported by `UIDevice` hardware sensors.
public enum PhysicalOrientationAxis: Equatable, Sendable {
    case portrait
    case landscape
}

/// User-triggered override inside the training page when toggling portrait/landscape.
public enum AppOrientationLockPreference: Equatable, Sendable {
    case automatic
    case forcedLandscape
    case forcedPortrait
}

/// Maps active app navigation state into an orientation scope.
public enum AppOrientationPolicy {
    /// Allows all 4 orientations on iPad/desktop across all pages; keeps iPhone training-only landscape policy.
    public static func scope(
        isTrainingActive: Bool,
        isAnalyticsPresented: Bool,
        hasActiveModal: Bool,
        deviceFamily: AppDeviceFamily = .phone
    ) -> AppOrientationScope {
        if deviceFamily == .padOrDesktop {
            return .allOrientations
        }
        guard isTrainingActive, !isAnalyticsPresented, !hasActiveModal else {
            return .portraitOnly
        }
        return .trainingAllowLandscape
    }
}

/// Pure state machine driving allowed interface orientations and geometry update requests.
public struct AppOrientationState: Equatable, Sendable {
    public private(set) var scope: AppOrientationScope
    public private(set) var manualPreference: AppOrientationLockPreference
    public private(set) var manualOverrideHasMatchedPhysicalAxis: Bool

    public init(
        scope: AppOrientationScope = .portraitOnly,
        manualPreference: AppOrientationLockPreference = .automatic
    ) {
        self.scope = scope
        self.manualPreference = manualPreference
        self.manualOverrideHasMatchedPhysicalAxis = false
    }

    /// Returns the launch-safe initial state for the resolved device family.
    public static func initial(for deviceFamily: AppDeviceFamily) -> AppOrientationState {
        AppOrientationState(
            scope: deviceFamily == .padOrDesktop ? .allOrientations : .portraitOnly,
            manualPreference: .automatic
        )
    }

    /// Supported orientations implied by the current scope and manual override.
    public var supportedOrientations: OrientationMaskOptions {
        switch scope {
        case .allOrientations:
            switch manualPreference {
            case .automatic:
                return .all
            case .forcedLandscape:
                return .landscape
            case .forcedPortrait:
                return .portrait
            }
        case .portraitOnly:
            return .portrait
        case .trainingAllowLandscape:
            switch manualPreference {
            case .automatic:
                return .allButUpsideDown
            case .forcedLandscape:
                return .landscape
            case .forcedPortrait:
                return .portrait
            }
        }
    }

    /// Transitions scope and returns a geometry update target when an immediate snap-back is required.
    public mutating func setScope(_ newScope: AppOrientationScope) -> OrientationMaskOptions? {
        guard newScope != scope else { return nil }
        let previousScope = scope
        scope = newScope
        manualPreference = .automatic
        manualOverrideHasMatchedPhysicalAxis = false
        if newScope == .portraitOnly, previousScope != .portraitOnly {
            return .portrait
        }
        return nil
    }

    /// Toggles between forced landscape and forced portrait while in training; returns `nil` elsewhere.
    public mutating func requestManualToggle(
        isCurrentlyLandscape: Bool,
        currentPhysicalAxis: PhysicalOrientationAxis? = nil
    ) -> OrientationMaskOptions? {
        guard scope == .trainingAllowLandscape || scope == .allOrientations else { return nil }
        if isCurrentlyLandscape {
            manualPreference = .forcedPortrait
            manualOverrideHasMatchedPhysicalAxis = (currentPhysicalAxis == .portrait)
            return .portrait
        } else {
            manualPreference = .forcedLandscape
            manualOverrideHasMatchedPhysicalAxis = (currentPhysicalAxis == .landscape)
            return .landscapeRight
        }
    }

    /// Releases a temporary manual override back to system gravity once the user physically rotates to another axis.
    /// When the device stays on the requested axis (e.g. Rotation Lock ON) or hasn't rotated to the opposite axis yet,
    /// the override remains active so the screen never snaps back unexpectedly.
    @discardableResult
    public mutating func handlePhysicalOrientationChange(_ newAxis: PhysicalOrientationAxis) -> Bool {
        guard manualPreference != .automatic,
              scope == .allOrientations || scope == .trainingAllowLandscape else {
            return false
        }
        let forcedAxis: PhysicalOrientationAxis = (manualPreference == .forcedLandscape) ? .landscape : .portrait
        if newAxis == forcedAxis {
            manualOverrideHasMatchedPhysicalAxis = true
            return false
        }
        guard manualOverrideHasMatchedPhysicalAxis else {
            return false
        }
        manualPreference = .automatic
        manualOverrideHasMatchedPhysicalAxis = false
        return true
    }

    /// Resets any manual rotation override back to automatic gravity rotation; returns `true` when state changed.
    @discardableResult
    public mutating func resetManualPreference() -> Bool {
        guard manualPreference != .automatic else { return false }
        manualPreference = .automatic
        manualOverrideHasMatchedPhysicalAxis = false
        return true
    }
}

/// Observable coordinator bridging `AppOrientationState` to iOS `UIWindowScene` orientation updates.
@MainActor
@Observable
public final class AppOrientationController {
    public static let shared = AppOrientationController()

    public private(set) var state: AppOrientationState
    private var lastKnownPhysicalAxis: PhysicalOrientationAxis?
    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    private static var didBeginOrientationNotifications = false

    private final class OrientationObserverToken {
        let rawToken: NSObjectProtocol
        init(_ rawToken: NSObjectProtocol) {
            self.rawToken = rawToken
        }
        deinit {
            NotificationCenter.default.removeObserver(rawToken)
        }
    }

    private var orientationObserver: OrientationObserverToken?
    #endif

    public init(deviceFamily: AppDeviceFamily = AppOrientationController.currentDeviceFamily) {
        self.state = AppOrientationState.initial(for: deviceFamily)
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        if !Self.didBeginOrientationNotifications {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            Self.didBeginOrientationNotifications = true
        }
        self.lastKnownPhysicalAxis = Self.physicalAxis(for: UIDevice.current.orientation)
        let rawToken = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDeviceOrientationDidChange()
            }
        }
        self.orientationObserver = OrientationObserverToken(rawToken)
        #endif
    }

    public var scope: AppOrientationScope { state.scope }
    public var manualPreference: AppOrientationLockPreference { state.manualPreference }

    public static var currentDeviceFamily: AppDeviceFamily {
        #if targetEnvironment(macCatalyst)
        return .padOrDesktop
        #elseif canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad ? .padOrDesktop : .phone
        #else
        return .phone
        #endif
    }

    /// Applies the active route's orientation scope and notifies UIKit when scope changes.
    public func apply(scope newScope: AppOrientationScope) {
        let previousScope = state.scope
        let requestedGeometry = state.setScope(newScope)
        if newScope != previousScope || requestedGeometry != nil {
            syncSystemOrientation(requestedGeometry: requestedGeometry)
        }
    }

    /// Forces landscape or portrait inside training so users can rotate even under iOS Portrait Lock.
    public func toggleManualOrientation(isCurrentlyLandscape: Bool) {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        let inferredAxis = Self.physicalAxis(for: UIDevice.current.orientation)
            ?? lastKnownPhysicalAxis
            ?? (state.manualPreference == .automatic ? (isCurrentlyLandscape ? .landscape : .portrait) : nil)
        #else
        let inferredAxis: PhysicalOrientationAxis? = lastKnownPhysicalAxis
            ?? (state.manualPreference == .automatic ? (isCurrentlyLandscape ? .landscape : .portrait) : nil)
        #endif
        guard let requestedGeometry = state.requestManualToggle(
            isCurrentlyLandscape: isCurrentlyLandscape,
            currentPhysicalAxis: inferredAxis
        ) else {
            return
        }
        syncSystemOrientation(requestedGeometry: requestedGeometry)
    }

    /// Restores gravity-driven orientation after leaving training on iPad without snapping the current orientation.
    public func clearManualOverride() {
        guard state.resetManualPreference() else { return }
        syncSystemOrientation(requestedGeometry: nil)
    }

    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    static func physicalAxis(for orientation: UIDeviceOrientation) -> PhysicalOrientationAxis? {
        switch orientation {
        case .portrait, .portraitUpsideDown:
            return .portrait
        case .landscapeLeft, .landscapeRight:
            return .landscape
        default:
            return nil
        }
    }

    private func handleDeviceOrientationDidChange() {
        guard let axis = Self.physicalAxis(for: UIDevice.current.orientation) else { return }
        lastKnownPhysicalAxis = axis
        if state.handlePhysicalOrientationChange(axis) {
            syncSystemOrientation(requestedGeometry: nil)
        }
    }
    #endif

    #if canImport(UIKit)
    /// Maps UIKit horizontal safe-area insets to layout-direction-aware leading/trailing values, clamping negatives to 0.
    public static func horizontalSafeAreaInsets(
        from insets: UIEdgeInsets,
        isRTL: Bool
    ) -> LandscapeHorizontalInsets {
        let rawLeading = isRTL ? insets.right : insets.left
        let rawTrailing = isRTL ? insets.left : insets.right
        return LandscapeHorizontalInsets(
            leading: rawLeading.isFinite ? max(0, rawLeading) : 0,
            trailing: rawTrailing.isFinite ? max(0, rawTrailing) : 0
        )
    }
    #endif

    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    /// Mask returned from `UIApplicationDelegate.application(_:supportedInterfaceOrientationsFor:)`.
    public var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        uiInterfaceOrientationMask(for: state.supportedOrientations)
    }

    /// Returns which horizontal edge carries the hardware Dynamic Island/notch in the active iOS scene.
    public static func currentLandscapeIslandEdge() -> LandscapeDynamicIslandEdge {
        guard currentDeviceFamily != .padOrDesktop else {
            return .none
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        switch activeScene?.interfaceOrientation {
        case .landscapeRight:
            // Home indicator at bottom, Dynamic Island sits on the physical leading (left) edge.
            return .leading
        case .landscapeLeft:
            // Home indicator at bottom, Dynamic Island sits on the physical trailing (right) edge.
            return .trailing
        default:
            return .none
        }
    }

    /// Returns the active key window's horizontal hardware safe-area insets (e.g. 59pt on Dynamic Island iPhones).
    public static func currentWindowHorizontalSafeAreaInsets() -> LandscapeHorizontalInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        let insets = window?.safeAreaInsets ?? .zero
        let isRTL = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft
        return horizontalSafeAreaInsets(from: insets, isRTL: isRTL)
    }

    /// Returns the active key window's bottom safe-area inset (e.g. 21pt on Face ID iPhones in landscape).
    public static func currentWindowBottomSafeAreaInset() -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        return max(0, window?.safeAreaInsets.bottom ?? 0)
    }

    private func syncSystemOrientation(requestedGeometry: OrientationMaskOptions?) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if let requestedGeometry {
                let mask = uiInterfaceOrientationMask(for: requestedGeometry)
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            }
        }
    }

    private func uiInterfaceOrientationMask(
        for options: OrientationMaskOptions
    ) -> UIInterfaceOrientationMask {
        var mask: UIInterfaceOrientationMask = []
        if options.contains(.portrait) {
            mask.insert(.portrait)
        }
        if options.contains(.portraitUpsideDown) {
            mask.insert(.portraitUpsideDown)
        }
        if options.contains(.landscapeLeft) {
            mask.insert(.landscapeLeft)
        }
        if options.contains(.landscapeRight) {
            mask.insert(.landscapeRight)
        }
        return mask.isEmpty ? .portrait : mask
    }
    #else
    public static func currentLandscapeIslandEdge() -> LandscapeDynamicIslandEdge {
        .none
    }

    public static func currentWindowHorizontalSafeAreaInsets() -> LandscapeHorizontalInsets {
        LandscapeHorizontalInsets(leading: 0, trailing: 0)
    }

    public static func currentWindowBottomSafeAreaInset() -> CGFloat {
        0
    }

    private func syncSystemOrientation(requestedGeometry: OrientationMaskOptions?) {}
    #endif
}
