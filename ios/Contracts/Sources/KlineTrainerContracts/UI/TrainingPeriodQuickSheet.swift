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
    private let onFlushAutosave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var toast = ToastState()

    public init(
        engine: TrainingEngine,
        globalConfig: PeriodPaneConfig,
        onFlushAutosave: @escaping () -> Void
    ) {
        self.engine = engine
        self.globalConfig = globalConfig
        self.onFlushAutosave = onFlushAutosave
    }

    public var body: some View {
        NavigationStack {
            Form {
                modeSection
                enabledSection
                if !disabledAvailablePeriods.isEmpty {
                    disabledSection
                }
                if !unavailablePeriods.isEmpty {
                    unavailableSection
                }
            }
            .navigationTitle("本局周期设置")
            #if canImport(UIKit)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { sheetToolbar }
        }
        .toastOverlay(toast.message)
        .presentationDetents([.medium, .large])
        .onDisappear {
            onFlushAutosave()
        }
    }

    private var modeSection: some View {
        Section {
            Picker("本局模式", selection: sessionLayoutModeBinding) {
                Text("双屏").tag(DefaultPaneMode.dual)
                Text("单屏").tag(DefaultPaneMode.single)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("本局模式")
        } footer: {
            Text("双屏支持上下屏对比与上下滑切周期；单屏顶部显示横排周期条，不显示红框与右上角返回双屏按钮。")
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
                            .foregroundStyle(.red.opacity(0.8))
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
            Text("已启用周期 · 仅本局生效")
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

    private var sessionLayoutModeBinding: Binding<DefaultPaneMode> {
        Binding(
            get: { engine.sessionLayoutMode },
            set: { target in
                let outcome = engine.setSessionLayoutMode(target)
                if case .stayedSingleOnlyOnePeriod = outcome {
                    presentToast("当前训练集仅 1 个可用周期，保持单屏显示")
                }
                onFlushAutosave()
            }
        )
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
        engine.resetSessionPeriodOrderToGlobal(globalConfig)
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
