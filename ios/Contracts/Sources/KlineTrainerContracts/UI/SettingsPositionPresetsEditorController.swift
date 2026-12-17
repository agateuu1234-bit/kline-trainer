// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsEditorController.swift
// WP-A9：仓位快捷档单飞编辑与回滚控制器，按 SettingsStore 生命周期复用。

import Foundation
import Observation

/// 仓位快捷档编辑器单飞控制器：防止异步保存挂起期间重入提交，并在离开重进与延迟成败时同步草稿状态。
@MainActor
@Observable
public final class PositionPresetsEditorController {
    public private(set) var draft: TradePositionPresetsConfig
    public private(set) var isSubmitting: Bool = false
    public private(set) var inFlightTarget: TradePositionPresetsConfig?
    public private(set) var errorMessage: String?
    public private(set) var failureSequence: Int = 0
    public private(set) var syncSequence: Int = 0

    @ObservationIgnored private weak var settings: SettingsStore?
    @ObservationIgnored private var pendingFailureMessage: String?
    @ObservationIgnored private var lastSyncedStoreConfig: TradePositionPresetsConfig
    @ObservationIgnored private var submitTask: Task<Void, Never>?

    private struct WeakStoreEntry {
        weak var store: SettingsStore?
        let controller: PositionPresetsEditorController
    }

    private static var sharedControllers: [ObjectIdentifier: WeakStoreEntry] = [:]

    public var isInteractionDisabled: Bool {
        isSubmitting || (settings?.loadError != nil)
    }

    /// 按 `SettingsStore` 实例生命周期复用同一单飞编辑器控制器。
    public static func shared(for settings: SettingsStore) -> PositionPresetsEditorController {
        sharedControllers = sharedControllers.filter { $0.value.store != nil }
        let key = ObjectIdentifier(settings)
        if let existing = sharedControllers[key], existing.store === settings {
            return existing.controller
        }
        let controller = PositionPresetsEditorController(settings: settings)
        sharedControllers[key] = WeakStoreEntry(store: settings, controller: controller)
        return controller
    }

    public init(settings: SettingsStore) {
        let initial = settings.settings.positionPresetsConfig
        self.settings = settings
        self.draft = initial
        self.lastSyncedStoreConfig = initial
    }

    public func onAppear() {
        guard let settings else { return }
        if isSubmitting {
            draft = inFlightTarget ?? settings.settings.positionPresetsConfig
            return
        }
        let currentStore = settings.settings.positionPresetsConfig
        draft = currentStore
        lastSyncedStoreConfig = currentStore
        errorMessage = pendingFailureMessage
    }

    public func syncFromStore(_ storeConfig: TradePositionPresetsConfig) {
        guard !isSubmitting, storeConfig != lastSyncedStoreConfig else { return }
        lastSyncedStoreConfig = storeConfig
        draft = storeConfig
        syncSequence &+= 1
    }

    public func replaceDraft(_ config: TradePositionPresetsConfig) {
        guard !isInteractionDisabled else { return }
        draft = config
        errorMessage = nil
    }

    public func clearError() {
        errorMessage = nil
        pendingFailureMessage = nil
    }

    @discardableResult
    public func consumePendingFailure() -> String? {
        let pending = pendingFailureMessage
        pendingFailureMessage = nil
        return pending
    }

    @discardableResult
    public func submit() -> Bool {
        guard !isSubmitting, let settings else { return false }
        if let loadError = settings.loadError {
            recordBlockedOrValidationError(loadError.userMessage)
            return false
        }
        if let validationError = SettingsPanelContent.validatePositionPresetsDraft(draft.presets) {
            recordBlockedOrValidationError(validationError)
            return false
        }
        let target = TradePositionPresetsConfig(presets: draft.presets).normalized()
        startSubmission(target: target, settings: settings)
        return true
    }

    @discardableResult
    public func resetToDefault() -> Bool {
        guard !isSubmitting, let settings else { return false }
        if let loadError = settings.loadError {
            recordBlockedOrValidationError(loadError.userMessage)
            return false
        }
        draft = .default
        syncSequence &+= 1
        startSubmission(target: .default, settings: settings)
        return true
    }

    internal func waitUntilIdle() async {
        while let task = submitTask {
            await task.value
        }
    }

    private func recordBlockedOrValidationError(_ message: String) {
        errorMessage = message
        failureSequence &+= 1
    }

    private func startSubmission(target: TradePositionPresetsConfig, settings: SettingsStore) {
        errorMessage = nil
        pendingFailureMessage = nil
        isSubmitting = true
        inFlightTarget = target
        draft = target

        submitTask = Task { @MainActor [weak self, weak settings] in
            guard let self, let settings else { return }
            defer { self.submitTask = nil }
            do {
                try await settings.update { $0.positionPresetsConfig = target }
                let committed = settings.settings.positionPresetsConfig
                self.lastSyncedStoreConfig = committed
                self.draft = committed
                self.inFlightTarget = nil
                self.isSubmitting = false
                self.syncSequence &+= 1
            } catch {
                let currentStore = settings.settings.positionPresetsConfig
                self.lastSyncedStoreConfig = currentStore
                self.draft = currentStore
                self.inFlightTarget = nil
                self.isSubmitting = false
                let message = "保存失败：\((error as? AppError)?.userMessage ?? "请重试")"
                self.errorMessage = message
                self.pendingFailureMessage = message
                self.failureSequence &+= 1
                self.syncSequence &+= 1
            }
        }
    }
}
