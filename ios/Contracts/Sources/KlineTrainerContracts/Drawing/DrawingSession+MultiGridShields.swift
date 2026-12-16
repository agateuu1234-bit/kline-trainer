import CoreGraphics
import Foundation

extension DrawingSession {

    func setDraftSwitchAlertShieldActive(_ active: Bool) {
        isDraftSwitchAlertShieldActive = active
    }

    func setStylePanelVisible(_ visible: Bool) {
        if visible {
            setStylePanelPending(panels: [.upper, .lower])
        } else {
            clearAllShields()
        }
    }

    func setStylePanelPending(panels: [PanelId]) {
        isStylePanelShieldActive = true
        let visibleKeys = Set(panels.map(\.slotIndex))
        shield = shield.filter { visibleKeys.contains($0.key) }
        for panel in panels {
            shield[panel.slotIndex] = .pending
        }
    }

    func applyResolvedStyleShields(_ shields: [PanelId: PanelShield]) {
        isStylePanelShieldActive = true
        shield.removeAll()
        for (panel, panelShield) in shields {
            shield[panel.slotIndex] = panelShield
        }
    }

    /// 几何收敛后由 `refreshShields()` 写入某面板的最终状态（`.rect` 或 `.unshielded`）。
    func setShield(_ s: PanelShield, panel: PanelId) {
        shield[panel.slotIndex] = s
    }

    func clearAllShields() {
        isStylePanelShieldActive = false
        shield.removeAll()
    }

    func setTextInputShieldPending(panels: [PanelId]) {
        isTextInputShieldActive = true
        textInputShieldStates.removeAll()
        textInputShields.removeAll()
        for panel in panels {
            textInputShieldStates[panel.slotIndex] = .pending
        }
    }

    func applyResolvedTextInputShields(_ shields: [PanelId: PanelShield]) {
        isTextInputShieldActive = true
        textInputShieldStates.removeAll()
        textInputShields.removeAll()
        for (panel, panelShield) in shields {
            textInputShieldStates[panel.slotIndex] = panelShield
            if case .rect(let rect) = panelShield, !rect.isNull, !rect.isEmpty {
                textInputShields[panel.slotIndex] = rect
            }
        }
    }

    /// 多宫格缩格或单双屏切换时清除已隐藏格子的状态，防止残留屏蔽区/幽灵选区。
    func reconcileVisiblePanels(_ visiblePanels: [PanelId]) {
        let visibleSet = Set(visiblePanels)
        let visibleKeys = Set(visiblePanels.map(\.slotIndex))
        viewportMappers = viewportMappers.filter { visibleKeys.contains($0.key) }
        shield = shield.filter { visibleKeys.contains($0.key) }
        textInputShieldStates = textInputShieldStates.filter { visibleKeys.contains($0.key) }
        textInputShields = textInputShields.filter { visibleKeys.contains($0.key) }
        for slot in Array(previewSources.keys) where !visibleSet.contains(slot) {
            previewSources.removeValue(forKey: slot)
        }
        if let anchorPanel = pendingAnchorPanel, !visibleSet.contains(anchorPanel) {
            discardPendingAnchors()
        }
        if let edit = activeTextEdit, !visibleSet.contains(edit.panel) {
            clearTextEdit()
        }
        if let selected = selectedPanel, !visibleSet.contains(selected) {
            clearSelection()
        }
    }
}
