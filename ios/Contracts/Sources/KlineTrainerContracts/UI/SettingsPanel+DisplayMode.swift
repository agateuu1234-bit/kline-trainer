import SwiftUI

/// 平台无关的「显示模式」乐观更新状态机：确保分段控件即时切换并在多连点下防旧任务回滚覆盖最新选择。
public struct OptimisticDisplayModeState: Equatable, Sendable {
    public private(set) var selectedMode: DisplayMode
    private var latestToken: UInt64 = 0
    private var inFlightToken: UInt64 = 0

    public init(initialMode: DisplayMode) {
        self.selectedMode = initialMode
    }

    public mutating func select(_ newMode: DisplayMode) -> UInt64? {
        guard newMode != selectedMode else { return nil }
        selectedMode = newMode
        latestToken &+= 1
        inFlightToken = latestToken
        return latestToken
    }

    public mutating func completeSuccess(token: UInt64) {
        if inFlightToken == token {
            inFlightToken = 0
        }
    }

    public mutating func failAndRollbackIfLatest(token: UInt64, storeMode: DisplayMode) {
        if latestToken == token {
            selectedMode = storeMode
            inFlightToken = 0
        }
    }

    public mutating func syncFromStore(_ storeMode: DisplayMode) {
        guard inFlightToken == 0, selectedMode != storeMode else { return }
        selectedMode = storeMode
    }
}

/// 带即时乐观 UI 同步与失败回滚的「显示模式」分段选择器，消除磁盘串行写入导致的按钮卡顿感。
struct SettingsPanelDisplayModePicker: View {
    let settings: SettingsStore
    let onError: (String) -> Void

    @State private var modeState: OptimisticDisplayModeState

    init(settings: SettingsStore, onError: @escaping (String) -> Void) {
        self.settings = settings
        self.onError = onError
        self._modeState = State(initialValue: OptimisticDisplayModeState(initialMode: settings.settings.displayMode))
    }

    var body: some View {
        Picker("显示模式", selection: binding) {
            Text("系统").tag(DisplayMode.system)
            Text("白天").tag(DisplayMode.light)
            Text("夜间").tag(DisplayMode.dark)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 180)
        #if canImport(UIKit)
        .background(WindowAppearanceBridge(displayMode: modeState.selectedMode))
        #endif
        .onChange(of: settings.settings.displayMode) { _, storeMode in
            modeState.syncFromStore(storeMode)
        }
    }

    private var binding: Binding<DisplayMode> {
        Binding(
            get: { modeState.selectedMode },
            set: { newMode in
                guard let token = modeState.select(newMode) else { return }
                Task { @MainActor in
                    do {
                        try await settings.update { $0.displayMode = newMode }
                        modeState.completeSuccess(token: token)
                    } catch {
                        modeState.failAndRollbackIfLatest(
                            token: token,
                            storeMode: settings.settings.displayMode
                        )
                        onError((error as? AppError)?.userMessage ?? "请先在下方恢复本地设置")
                    }
                }
            }
        )
    }
}
