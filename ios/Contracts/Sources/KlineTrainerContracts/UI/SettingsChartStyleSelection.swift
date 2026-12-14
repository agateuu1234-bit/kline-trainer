// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleSelection.swift
// WP-A1 / WP-A1b：主/副图形态乐观选择状态机与串行合并协调器。

import Foundation
import Observation

/// 平台无关的通用乐观选择状态机核心：保证点击即切换并在快速连点下防止旧失败回滚覆盖最新目标。
private struct OptimisticStyleSelectionCore<Style: Equatable & Sendable>: Equatable, Sendable {
    private(set) var selectedStyle: Style
    private var latestToken: UInt64 = 0
    private var inFlightToken: UInt64 = 0

    init(initialStyle: Style) {
        self.selectedStyle = initialStyle
    }

    mutating func select(_ newStyle: Style) -> UInt64? {
        guard newStyle != selectedStyle else { return nil }
        selectedStyle = newStyle
        latestToken &+= 1
        inFlightToken = latestToken
        return latestToken
    }

    mutating func completeSuccess(token: UInt64) {
        if inFlightToken == token {
            inFlightToken = 0
        }
    }

    @discardableResult
    mutating func failAndRollbackIfLatest(token: UInt64, storeStyle: Style) -> Bool {
        guard latestToken == token else { return false }
        selectedStyle = storeStyle
        inFlightToken = 0
        return true
    }

    mutating func syncFromStore(_ storeStyle: Style) {
        guard inFlightToken == 0, selectedStyle != storeStyle else { return }
        selectedStyle = storeStyle
    }
}

/// 平台无关的主图「K 线形态」乐观选择状态机。
public struct OptimisticCandleGlyphStyleState: Equatable, Sendable {
    private var core: OptimisticStyleSelectionCore<CandleGlyphStyle>

    public var selectedStyle: CandleGlyphStyle { core.selectedStyle }

    public init(initialStyle: CandleGlyphStyle) {
        self.core = OptimisticStyleSelectionCore(initialStyle: initialStyle)
    }

    public mutating func select(_ newStyle: CandleGlyphStyle) -> UInt64? {
        core.select(newStyle)
    }

    public mutating func completeSuccess(token: UInt64) {
        core.completeSuccess(token: token)
    }

    @discardableResult
    public mutating func failAndRollbackIfLatest(token: UInt64, storeStyle: CandleGlyphStyle) -> Bool {
        core.failAndRollbackIfLatest(token: token, storeStyle: storeStyle)
    }

    public mutating func syncFromStore(_ storeStyle: CandleGlyphStyle) {
        core.syncFromStore(storeStyle)
    }
}

/// 平台无关的「副图柱图形态」乐观选择状态机。
public struct OptimisticSubChartBarStyleState: Equatable, Sendable {
    private var core: OptimisticStyleSelectionCore<SubChartBarStyle>

    public var selectedStyle: SubChartBarStyle { core.selectedStyle }

    public init(initialStyle: SubChartBarStyle) {
        self.core = OptimisticStyleSelectionCore(initialStyle: initialStyle)
    }

    public mutating func select(_ newStyle: SubChartBarStyle) -> UInt64? {
        core.select(newStyle)
    }

    public mutating func completeSuccess(token: UInt64) {
        core.completeSuccess(token: token)
    }

    @discardableResult
    public mutating func failAndRollbackIfLatest(token: UInt64, storeStyle: SubChartBarStyle) -> Bool {
        core.failAndRollbackIfLatest(token: token, storeStyle: storeStyle)
    }

    public mutating func syncFromStore(_ storeStyle: SubChartBarStyle) {
        core.syncFromStore(storeStyle)
    }
}

/// 平台无关的「图表主题皮肤」乐观选择状态机。
public struct OptimisticChartSkinState: Equatable, Sendable {
    private var core: OptimisticStyleSelectionCore<AppChartSkin>

    public var selectedSkin: AppChartSkin { core.selectedStyle }

    public init(initialSkin: AppChartSkin) {
        self.core = OptimisticStyleSelectionCore(initialStyle: initialSkin)
    }

    public mutating func select(_ newSkin: AppChartSkin) -> UInt64? {
        core.select(newSkin)
    }

    public mutating func completeSuccess(token: UInt64) {
        core.completeSuccess(token: token)
    }

    @discardableResult
    public mutating func failAndRollbackIfLatest(token: UInt64, storeSkin: AppChartSkin) -> Bool {
        core.failAndRollbackIfLatest(token: token, storeStyle: storeSkin)
    }

    public mutating func syncFromStore(_ storeSkin: AppChartSkin) {
        core.syncFromStore(storeSkin)
    }
}

/// 平台无关的「界面术语风格」乐观选择状态机。
public struct OptimisticCopySanitizationModeState: Equatable, Sendable {
    private var core: OptimisticStyleSelectionCore<CopySanitizationMode>

    public var selectedMode: CopySanitizationMode { core.selectedStyle }

    public init(initialMode: CopySanitizationMode) {
        self.core = OptimisticStyleSelectionCore(initialStyle: initialMode)
    }

    public mutating func select(_ newMode: CopySanitizationMode) -> UInt64? {
        core.select(newMode)
    }

    public mutating func completeSuccess(token: UInt64) {
        core.completeSuccess(token: token)
    }

    @discardableResult
    public mutating func failAndRollbackIfLatest(token: UInt64, storeMode: CopySanitizationMode) -> Bool {
        core.failAndRollbackIfLatest(token: token, storeStyle: storeMode)
    }

    public mutating func syncFromStore(_ storeMode: CopySanitizationMode) {
        core.syncFromStore(storeMode)
    }
}

/// 术语风格持久化绑定（打包参数以兼容既有构造并避免超长参数表）。
public struct ChartStyleCopySanitizationBinding: Sendable {
    public let initialMode: CopySanitizationMode
    public let persist: @MainActor (CopySanitizationMode) async throws -> Void
    public let currentStoreMode: @MainActor () -> CopySanitizationMode

    public init(
        initialMode: CopySanitizationMode = .default,
        persist: @escaping @MainActor (CopySanitizationMode) async throws -> Void = { _ in },
        currentStoreMode: @escaping @MainActor () -> CopySanitizationMode = { .default }
    ) {
        self.initialMode = initialMode
        self.persist = persist
        self.currentStoreMode = currentStoreMode
    }

    public static let noop = ChartStyleCopySanitizationBinding()
}

/// 同步串行化合并协调器：确保用户快速连点主图或副图形态时按点击顺序排队并在单条串行写队列中合并最新目标，
/// 彻底避免多条独立 Task 竞态倒挂导致较早选择覆盖较晚选择。
@MainActor
@Observable
public final class ChartStyleSelectionController {
    public private(set) var selectionState: OptimisticCandleGlyphStyleState
    public private(set) var subChartSelectionState: OptimisticSubChartBarStyleState
    public private(set) var skinSelectionState: OptimisticChartSkinState
    public private(set) var copySanitizationSelectionState: OptimisticCopySanitizationModeState
    public private(set) var failureSequence: Int = 0
    public private(set) var lastFailureMessage: String?

    @ObservationIgnored private let persist: @MainActor (CandleGlyphStyle) async throws -> Void
    @ObservationIgnored private let currentStoreStyle: @MainActor () -> CandleGlyphStyle
    @ObservationIgnored private let persistSubChart: @MainActor (SubChartBarStyle) async throws -> Void
    @ObservationIgnored private let currentStoreSubChartStyle: @MainActor () -> SubChartBarStyle
    @ObservationIgnored private let persistSkin: @MainActor (AppChartSkin) async throws -> Void
    @ObservationIgnored private let currentStoreSkin: @MainActor () -> AppChartSkin
    @ObservationIgnored private let persistCopySanitization: @MainActor (CopySanitizationMode) async throws -> Void
    @ObservationIgnored private let currentStoreCopySanitizationMode: @MainActor () -> CopySanitizationMode

    @ObservationIgnored private var pendingMainTarget: (style: CandleGlyphStyle, token: UInt64)?
    @ObservationIgnored private var pendingSubChartTarget: (style: SubChartBarStyle, token: UInt64)?
    @ObservationIgnored private var pendingSkinTarget: (skin: AppChartSkin, token: UInt64)?
    @ObservationIgnored private var pendingCopySanitizationTarget: (mode: CopySanitizationMode, token: UInt64)?
    @ObservationIgnored private var drainTask: Task<Void, Never>?

    private struct WeakStoreEntry {
        weak var store: SettingsStore?
        let controller: ChartStyleSelectionController
    }

    private static var sharedControllers: [ObjectIdentifier: WeakStoreEntry] = [:]

    public var selectedStyle: CandleGlyphStyle {
        selectionState.selectedStyle
    }

    public var selectedSubChartStyle: SubChartBarStyle {
        subChartSelectionState.selectedStyle
    }

    public var selectedChartSkin: AppChartSkin {
        skinSelectionState.selectedSkin
    }

    public var selectedCopySanitizationMode: CopySanitizationMode {
        copySanitizationSelectionState.selectedMode
    }

    /// 按 `SettingsStore` 实例生命周期复用同一串行选择协调器，
    /// 确保用户在保存仍处于异步挂起时退出并重新进入设置页，后续点击仍排队在同一串行队列中合并。
    public static func shared(for settings: SettingsStore) -> ChartStyleSelectionController {
        sharedControllers = sharedControllers.filter { $0.value.store != nil }
        let key = ObjectIdentifier(settings)
        if let existing = sharedControllers[key], existing.store === settings {
            return existing.controller
        }
        let controller = ChartStyleSelectionController(settings: settings)
        sharedControllers[key] = WeakStoreEntry(store: settings, controller: controller)
        return controller
    }

    public init(
        initialStyle: CandleGlyphStyle,
        persist: @escaping @MainActor (CandleGlyphStyle) async throws -> Void,
        currentStoreStyle: @escaping @MainActor () -> CandleGlyphStyle,
        initialSubChartStyle: SubChartBarStyle = .default,
        persistSubChart: (@MainActor (SubChartBarStyle) async throws -> Void)? = nil,
        currentStoreSubChartStyle: (@MainActor () -> SubChartBarStyle)? = nil,
        initialChartSkin: AppChartSkin = .default,
        persistChartSkin: (@MainActor (AppChartSkin) async throws -> Void)? = nil,
        currentStoreChartSkin: (@MainActor () -> AppChartSkin)? = nil,
        copySanitization: ChartStyleCopySanitizationBinding = .noop
    ) {
        self.selectionState = OptimisticCandleGlyphStyleState(initialStyle: initialStyle)
        self.subChartSelectionState = OptimisticSubChartBarStyleState(initialStyle: initialSubChartStyle)
        self.skinSelectionState = OptimisticChartSkinState(initialSkin: initialChartSkin)
        self.copySanitizationSelectionState = OptimisticCopySanitizationModeState(initialMode: copySanitization.initialMode)
        self.persist = persist
        self.currentStoreStyle = currentStoreStyle
        self.persistSubChart = persistSubChart ?? { _ in }
        self.currentStoreSubChartStyle = currentStoreSubChartStyle ?? { initialSubChartStyle }
        self.persistSkin = persistChartSkin ?? { _ in }
        self.currentStoreSkin = currentStoreChartSkin ?? { initialChartSkin }
        self.persistCopySanitization = copySanitization.persist
        self.currentStoreCopySanitizationMode = copySanitization.currentStoreMode
    }

    public convenience init(settings: SettingsStore) {
        self.init(
            initialStyle: settings.settings.candleGlyphStyle,
            persist: { [weak settings] style in
                guard let settings else { return }
                try await settings.update { $0.candleGlyphStyle = style }
            },
            currentStoreStyle: { [weak settings] in
                settings?.settings.candleGlyphStyle ?? .default
            },
            initialSubChartStyle: settings.settings.subChartBarStyle,
            persistSubChart: { [weak settings] style in
                guard let settings else { return }
                try await settings.update { $0.subChartBarStyle = style }
            },
            currentStoreSubChartStyle: { [weak settings] in
                settings?.settings.subChartBarStyle ?? .default
            },
            initialChartSkin: settings.settings.chartSkin,
            persistChartSkin: { [weak settings] skin in
                guard let settings else { return }
                try await settings.update { $0.chartSkin = skin }
            },
            currentStoreChartSkin: { [weak settings] in
                settings?.settings.chartSkin ?? .default
            },
            copySanitization: ChartStyleCopySanitizationBinding(
                initialMode: settings.settings.copySanitizationMode,
                persist: { [weak settings] mode in
                    guard let settings else { return }
                    try await settings.update { $0.copySanitizationMode = mode }
                },
                currentStoreMode: { [weak settings] in
                    settings?.settings.copySanitizationMode ?? .default
                }
            )
        )
    }

    public func select(_ style: CandleGlyphStyle) {
        guard let token = selectionState.select(style) else { return }
        pendingMainTarget = (style, token)
        scheduleDrainIfNeeded()
    }

    public func selectSubChartStyle(_ style: SubChartBarStyle) {
        guard let token = subChartSelectionState.select(style) else { return }
        pendingSubChartTarget = (style, token)
        scheduleDrainIfNeeded()
    }

    public func selectChartSkin(_ skin: AppChartSkin) {
        guard let token = skinSelectionState.select(skin) else { return }
        pendingSkinTarget = (skin, token)
        scheduleDrainIfNeeded()
    }

    public func selectCopySanitizationMode(_ mode: CopySanitizationMode) {
        guard let token = copySanitizationSelectionState.select(mode) else { return }
        pendingCopySanitizationTarget = (mode, token)
        scheduleDrainIfNeeded()
    }

    public func syncFromStore(_ storeStyle: CandleGlyphStyle) {
        selectionState.syncFromStore(storeStyle)
    }

    public func syncSubChartFromStore(_ storeStyle: SubChartBarStyle) {
        subChartSelectionState.syncFromStore(storeStyle)
    }

    public func syncChartSkinFromStore(_ storeSkin: AppChartSkin) {
        skinSelectionState.syncFromStore(storeSkin)
    }

    public func syncCopySanitizationModeFromStore(_ storeMode: CopySanitizationMode) {
        copySanitizationSelectionState.syncFromStore(storeMode)
    }

    internal func waitUntilIdle() async {
        while let task = drainTask {
            await task.value
        }
    }

    private func scheduleDrainIfNeeded() {
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor [weak self] in
            await self?.drainPendingSelections()
        }
    }

    private func drainPendingSelections() async {
        defer { drainTask = nil }
        while pendingMainTarget != nil
            || pendingSubChartTarget != nil
            || pendingSkinTarget != nil
            || pendingCopySanitizationTarget != nil {
            if let target = pendingMainTarget {
                pendingMainTarget = nil
                await persistMainTarget(target)
            }
            if let subTarget = pendingSubChartTarget {
                pendingSubChartTarget = nil
                await persistSubChartTarget(subTarget)
            }
            if let skinTarget = pendingSkinTarget {
                pendingSkinTarget = nil
                await persistSkinTarget(skinTarget)
            }
            if let copyTarget = pendingCopySanitizationTarget {
                pendingCopySanitizationTarget = nil
                await persistCopySanitizationTarget(copyTarget)
            }
        }
    }

    private func persistMainTarget(_ target: (style: CandleGlyphStyle, token: UInt64)) async {
        do {
            try await persist(target.style)
            selectionState.completeSuccess(token: target.token)
        } catch {
            if selectionState.failAndRollbackIfLatest(
                token: target.token,
                storeStyle: currentStoreStyle()
            ) {
                lastFailureMessage = "保存失败，请重试"
                failureSequence &+= 1
            }
        }
    }

    private func persistSubChartTarget(_ target: (style: SubChartBarStyle, token: UInt64)) async {
        do {
            try await persistSubChart(target.style)
            subChartSelectionState.completeSuccess(token: target.token)
        } catch {
            if subChartSelectionState.failAndRollbackIfLatest(
                token: target.token,
                storeStyle: currentStoreSubChartStyle()
            ) {
                lastFailureMessage = "保存失败，请重试"
                failureSequence &+= 1
            }
        }
    }

    private func persistSkinTarget(_ target: (skin: AppChartSkin, token: UInt64)) async {
        do {
            try await persistSkin(target.skin)
            skinSelectionState.completeSuccess(token: target.token)
        } catch {
            if skinSelectionState.failAndRollbackIfLatest(
                token: target.token,
                storeSkin: currentStoreSkin()
            ) {
                lastFailureMessage = "保存失败，请重试"
                failureSequence &+= 1
            }
        }
    }

    private func persistCopySanitizationTarget(_ target: (mode: CopySanitizationMode, token: UInt64)) async {
        do {
            try await persistCopySanitization(target.mode)
            copySanitizationSelectionState.completeSuccess(token: target.token)
        } catch {
            if copySanitizationSelectionState.failAndRollbackIfLatest(
                token: target.token,
                storeMode: currentStoreCopySanitizationMode()
            ) {
                lastFailureMessage = "保存失败，请重试"
                failureSequence &+= 1
            }
        }
    }
}
