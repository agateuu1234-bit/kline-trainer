// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift
// D1：训练页内本局周期调整浮层（仅本局生效，绝不回写全局）。

import Foundation

public enum TrainingPeriodQuickSheetContent {

    public static func disabledAvailablePeriods(
        enabledOrder: [Period],
        availableInSet: Set<Period>
    ) -> [Period] {
        let enabledSet = Set(enabledOrder)
        return PeriodPaneConfig.allPeriodsSmallToLarge.filter {
            availableInSet.contains($0) && !enabledSet.contains($0)
        }
    }

    public static func unavailablePeriods(availableInSet: Set<Period>) -> [Period] {
        PeriodPaneConfig.allPeriodsSmallToLarge.filter { !availableInSet.contains($0) }
    }

    public static func togglePeriod(
        _ period: Period,
        enabledOrder: [Period],
        availableInSet: Set<Period>
    ) -> (nextOrder: [Period], toastMessage: String?) {
        let availableEnabled = enabledOrder.filter { availableInSet.contains($0) }
        if let idx = availableEnabled.firstIndex(of: period) {
            if availableInSet.count >= PeriodPaneConfig.minimumEnabledCount,
               availableEnabled.count <= PeriodPaneConfig.minimumEnabledCount {
                return (availableEnabled, PeriodPaneConfig.minimumEnabledBlockedMessage)
            }
            if availableEnabled.count <= 1 {
                return (availableEnabled, "至少保留 1 个可用周期")
            }
            var next = availableEnabled
            next.remove(at: idx)
            return (next, nil)
        }
        guard availableInSet.contains(period) else {
            return (availableEnabled, "当前训练组无数据")
        }
        var next = availableEnabled
        next.append(period)
        return (next, nil)
    }

    public static func moveEnabled(
        fromOffsets source: IndexSet,
        toOffset destination: Int,
        enabledOrder: [Period]
    ) -> [Period] {
        var items = enabledOrder
        let moving = source.sorted().compactMap { items.indices.contains($0) ? items[$0] : nil }
        for index in source.sorted(by: >) where items.indices.contains(index) {
            items.remove(at: index)
        }
        let shiftedDestination = destination - source.filter { $0 < destination }.count
        let clampedDestination = max(0, min(items.count, shiftedDestination))
        items.insert(contentsOf: moving, at: clampedDestination)
        return items
    }
}

import SwiftUI

public struct TrainingPeriodQuickSheet: View {
    private let engine: TrainingEngine
    private let globalConfig: PeriodPaneConfig
    private let globalMultiGridConfig: MultiGridLayoutConfig
    private let chartSkin: AppChartSkin
    private let settings: SettingsStore?
    private let onFlushAutosave: () -> Void
    private let onMultiGridConfigChanged: ((MultiGridLayoutConfig) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var toast = ToastState()

    private var sheetDetents: Set<PresentationDetent> {
        if horizontalSizeClass == .regular && AppOrientationController.currentDeviceFamily == .padOrDesktop {
            return [.large]
        }
        return verticalSizeClass == .compact ? [.large] : [.medium, .large]
    }

    public init(
        engine: TrainingEngine,
        globalConfig: PeriodPaneConfig,
        globalMultiGridConfig: MultiGridLayoutConfig = .default,
        chartSkin: AppChartSkin = .default,
        settings: SettingsStore? = nil,
        onFlushAutosave: @escaping () -> Void,
        onMultiGridConfigChanged: ((MultiGridLayoutConfig) -> Void)? = nil
    ) {
        self.engine = engine
        self.globalConfig = globalConfig
        self.globalMultiGridConfig = globalMultiGridConfig
        self.chartSkin = chartSkin
        self.settings = settings
        self.onFlushAutosave = onFlushAutosave
        self.onMultiGridConfigChanged = onMultiGridConfigChanged
    }

    private var removeButtonColor: Color {
        guard chartSkin != .normal else { return .red.opacity(0.8) }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        return AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
            .skinTokens.chrome.destructiveActionTint.swiftUIColor.opacity(0.85)
    }

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: engine.copySanitizationMode)
    }

    public var body: some View {
        NavigationStack {
            Form {
                intradaySection
                enabledSection
                if !disabledAvailablePeriods.isEmpty {
                    disabledSection
                }
                if !unavailablePeriods.isEmpty {
                    unavailableSection
                }
                PadMultiGridSettingsSection(
                    config: Binding(
                        get: { engine.sessionMultiGridConfig },
                        set: { next in
                            engine.sessionMultiGridConfig = next
                            onMultiGridConfigChanged?(next)
                            onFlushAutosave()
                        }
                    ),
                    enabledOrder: engine.availableSessionPeriodOrder,
                    fallbackPaneMode: globalConfig.defaultPaneMode
                )
                PadSubChartCapacitySettingsSection(
                    config: Binding(
                        get: { engine.padSubChartCapacityConfig },
                        set: { next in
                            engine.padSubChartCapacityConfig = next
                            if let settings {
                                Task {
                                    try? await settings.update { $0.padSubChartCapacityConfig = next }
                                }
                            }
                            onFlushAutosave()
                        }
                    )
                )
                PeriodSwipeLabSection()
            }
            .navigationTitle(sanitizer.periodSheetTitle)
            #if canImport(UIKit)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { sheetToolbar }
        }
        .toastOverlay(toast.message)
        .applyAdaptiveSheetDetents(
            sheetDetents,
            deviceFamily: AppOrientationController.currentDeviceFamily
        )
        #if canImport(UIKit)
        .background(SheetPreferredSizeBridge(kind: .periodQuick))
        #endif
        .onDisappear {
            onFlushAutosave()
        }
    }

    private var targetIntradayPanel: PanelId {
        if case .single(let visiblePanel) = engine.paneMode {
            return visiblePanel
        }
        return engine.activePanel
    }

    private var hasAtomicIntradayData: Bool {
        TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles) != nil
    }

    private var intradaySection: some View {
        let panel = targetIntradayPanel
        let currentMode = engine.intradayMode(of: panel)
        return Section {
            ForEach([IntradayChartMode.off, .oneDay, .fiveDay], id: \.self) { mode in
                let label = mode == .off
                    ? sanitizer.intradayKLineOptionTitle
                    : sanitizer.intradayFullLabel(for: mode)
                let isSelected = (currentMode == mode)
                let isDisabled = mode.isActive && !hasAtomicIntradayData
                Button {
                    guard !isDisabled else { return }
                    engine.setIntradayMode(mode, for: panel)
                    onFlushAutosave()
                } label: {
                    HStack {
                        Text(label)
                            .foregroundStyle(isDisabled ? .tertiary : .primary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .accessibilityIdentifier("periodSheetIntraday_\(mode.rawValue)")
                .moveDisabled(true)
                .deleteDisabled(true)
            }
        } header: {
            Text(sanitizer.intradaySectionTitle)
        }
    }

    private var enabledSection: some View {
        let rowIDs = engine.sessionPeriodOrder.map { PeriodListRowID(bucket: .enabled, period: $0) }
        return Section {
            ForEach(rowIDs, id: \.self) { rowID in
                let displayIndex = (engine.sessionPeriodOrder.firstIndex(of: rowID.period) ?? 0) + 1
                HStack(spacing: 10) {
                    Text("\(displayIndex)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .leading)
                    Text(rowID.period.shortLabel)
                    Spacer()
                    Button {
                        togglePeriod(rowID.period)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(removeButtonColor)
                    }
                    .buttonStyle(.plain)
                }
                .deleteDisabled(true)
            }
            .onMove { source, destination in
                let moved = TrainingPeriodQuickSheetContent.moveEnabled(
                    fromOffsets: source,
                    toOffset: destination,
                    enabledOrder: engine.sessionPeriodOrder
                )
                applyOrder(moved)
            }
        } header: {
            Text(sanitizer.periodSheetEnabledHeader)
        }
    }

    private var disabledSection: some View {
        let rowIDs = disabledAvailablePeriods.map { PeriodListRowID(bucket: .disabled, period: $0) }
        return Section("未启用周期") {
            ForEach(rowIDs, id: \.self) { rowID in
                HStack {
                    Text(rowID.period.shortLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("启用") {
                        togglePeriod(rowID.period)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .moveDisabled(true)
                .deleteDisabled(true)
            }
        }
    }

    private var unavailableSection: some View {
        let rowIDs = unavailablePeriods.map { PeriodListRowID(bucket: .unavailable, period: $0) }
        return Section("当前训练组无数据") {
            ForEach(rowIDs, id: \.self) { rowID in
                HStack {
                    Text(rowID.period.shortLabel)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("当前训练组无数据")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .moveDisabled(true)
                .deleteDisabled(true)
            }
        }
    }

    @ToolbarContentBuilder
    private var sheetToolbar: some ToolbarContent {
        #if canImport(UIKit)
        ToolbarItem(placement: .topBarLeading) {
            Button("恢复全局") {
                resetToGlobal()
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("完成") {
                dismiss()
            }
            .fontWeight(.semibold)
        }
        #else
        ToolbarItem(placement: .cancellationAction) {
            Button("恢复全局") {
                resetToGlobal()
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("完成") {
                dismiss()
            }
            .fontWeight(.semibold)
        }
        #endif
    }

    private var disabledAvailablePeriods: [Period] {
        TrainingPeriodQuickSheetContent.disabledAvailablePeriods(
            enabledOrder: engine.sessionPeriodOrder,
            availableInSet: availableSet
        )
    }

    private var unavailablePeriods: [Period] {
        TrainingPeriodQuickSheetContent.unavailablePeriods(availableInSet: availableSet)
    }

    private var availableSet: Set<Period> {
        engine.availablePeriodsInCurrentSet
    }

    private func togglePeriod(_ period: Period) {
        let res = TrainingPeriodQuickSheetContent.togglePeriod(
            period,
            enabledOrder: engine.sessionPeriodOrder,
            availableInSet: availableSet
        )
        if let message = res.toastMessage {
            presentToast(message)
        } else {
            applyOrder(res.nextOrder)
        }
    }

    private func resetToGlobal() {
        engine.sessionMultiGridConfig = globalMultiGridConfig
        engine.resetSessionPeriodOrderToGlobal(globalConfig)
        engine.sessionGlobalPeriodOrderBaseline = globalConfig.normalized().enabledOrder
        engine.sessionGlobalMultiGridConfigBaseline = globalMultiGridConfig
        onMultiGridConfigChanged?(globalMultiGridConfig)
        onFlushAutosave()
        presentToast("已恢复全局周期设置")
    }

    private func applyOrder(_ order: [Period]) {
        engine.applySessionPeriodOrder(order)
        onFlushAutosave()
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
