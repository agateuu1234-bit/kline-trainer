// ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSyncBridge.swift
// WP-A4: 跨屏十字光标状态广播桥（纯 Swift/Foundation，按泛化 panel 注册表设计，便于 WP-A5/A6 扩至 2-9 格）。

import Foundation

@MainActor
public final class CrosshairSyncBridge {
    private struct Registration {
        weak var owner: AnyObject?
        let handler: (CrosshairSyncState?) -> Void
    }

    private var registrations: [PanelId: Registration] = [:]
    public private(set) var currentState: CrosshairSyncState?

    public init() {}

    public func register(
        panel: PanelId,
        owner: AnyObject,
        handler: @escaping (CrosshairSyncState?) -> Void
    ) {
        pruneDeallocatedRegistrations()
        registrations[panel] = Registration(owner: owner, handler: handler)
    }

    public func unregister(panel: PanelId, owner: AnyObject) {
        pruneDeallocatedRegistrations()
        guard let existing = registrations[panel],
              let existingOwner = existing.owner,
              ObjectIdentifier(existingOwner) == ObjectIdentifier(owner) else {
            return
        }
        registrations.removeValue(forKey: panel)
    }

    /// 广播当前主控屏吸附状态至其余已注册面板（同状态默认去重；`force: true` 用于新长按强制补发）。
    public func publish(_ state: CrosshairSyncState, force: Bool = false) {
        pruneDeallocatedRegistrations()
        guard force || currentState != state else { return }
        currentState = state
        for (panel, entry) in registrations where panel != state.sourcePanel {
            guard entry.owner != nil else { continue }
            entry.handler(state)
        }
    }

    /// 彻底清空主控与联动面板的十字光标状态。
    public func clear() {
        pruneDeallocatedRegistrations()
        let hadState = (currentState != nil)
        currentState = nil
        guard hadState || !registrations.isEmpty else { return }
        for entry in registrations.values where entry.owner != nil {
            entry.handler(nil)
        }
    }

    private func pruneDeallocatedRegistrations() {
        registrations = registrations.filter { $0.value.owner != nil }
    }
}
