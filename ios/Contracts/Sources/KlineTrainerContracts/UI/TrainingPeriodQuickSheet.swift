// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift
// D1：训练页内本局周期调整浮层（仅本局生效，绝不回写全局）。

import Foundation

public enum TrainingPeriodQuickSheetContent {
    public enum Preset: Equatable, Sendable {
        case smallToLarge
        case largeToSmall
        case allAvailable
        case commonPreset
    }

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

    public static func applyPreset(
        _ preset: Preset,
        enabledOrder: [Period],
        availableInSet: Set<Period>
    ) -> [Period] {
        let enabledSet = Set(enabledOrder)
        let candidate: [Period]
        switch preset {
        case .smallToLarge:
            candidate = PeriodPaneConfig.allPeriodsSmallToLarge.filter {
                enabledSet.contains($0) && availableInSet.contains($0)
            }
        case .largeToSmall:
            candidate = PeriodPaneConfig.allPeriodsLargeToSmall.filter {
                enabledSet.contains($0) && availableInSet.contains($0)
            }
        case .allAvailable:
            candidate = PeriodPaneConfig.allPeriodsSmallToLarge.filter { availableInSet.contains($0) }
        case .commonPreset:
            candidate = PeriodPaneConfig.commonPreset.filter { availableInSet.contains($0) }
        }
        if candidate.isEmpty {
            return PeriodPaneConfig.allPeriodsSmallToLarge.filter { availableInSet.contains($0) }
        }
        return candidate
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
                Section {
                    HStack(spacing: 8) {
                        Button("小→大") {
                            applyOrder(TrainingPeriodQuickSheetContent.applyPreset(
                                .smallToLarge,
                                enabledOrder: engine.sessionPeriodOrder,
                                availableInSet: availableSet
                            ))
                        }
                        Button("大→小") {
                            applyOrder(TrainingPeriodQuickSheetContent.applyPreset(
                                .largeToSmall,
                                enabledOrder: engine.sessionPeriodOrder,
                                availableInSet: availableSet
                            ))
                        }
                        Button("全可用") {
                            applyOrder(TrainingPeriodQuickSheetContent.applyPreset(
                                .allAvailable,
                                enabledOrder: engine.sessionPeriodOrder,
                                availableInSet: availableSet
                            ))
                        }
                        Button("常用") {
                            applyOrder(TrainingPeriodQuickSheetContent.applyPreset(
                                .commonPreset,
                                enabledOrder: engine.sessionPeriodOrder,
                                availableInSet: availableSet
                            ))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .moveDisabled(true)
                    .deleteDisabled(true)

                    ForEach(Array(engine.sessionPeriodOrder.enumerated()), id: \.element) { index, period in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 18, alignment: .leading)
                            Text(period.shortLabel)
                            Spacer()
                            Button {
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

                    let disabledAvailable = TrainingPeriodQuickSheetContent.disabledAvailablePeriods(
                        enabledOrder: engine.sessionPeriodOrder,
                        availableInSet: availableSet
                    )
                    ForEach(disabledAvailable, id: \.self) { period in
                        HStack {
                            Text(period.shortLabel)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("启用") {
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
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .moveDisabled(true)
                        .deleteDisabled(true)
                    }

                    let missing = TrainingPeriodQuickSheetContent.unavailablePeriods(availableInSet: availableSet)
                    ForEach(missing, id: \.self) { period in
                        HStack {
                            Text(period.shortLabel)
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text("当前训练组无数据")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .moveDisabled(true)
                        .deleteDisabled(true)
                    }
                } header: {
                    Text("仅本局生效 · 不影响全局")
                }
            }
            .navigationTitle("本局周期设置")
            #if canImport(UIKit)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if canImport(UIKit)
                ToolbarItem(placement: .topBarLeading) {
                    Button("恢复全局") {
                        engine.resetSessionPeriodOrderToGlobal(globalConfig)
                        presentToast("已恢复全局周期设置")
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
                        engine.resetSessionPeriodOrderToGlobal(globalConfig)
                        presentToast("已恢复全局周期设置")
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
        }
        .toastOverlay(toast.message)
        .presentationDetents([.medium, .large])
        .onDisappear {
            onFlushAutosave()
        }
    }

    private var availableSet: Set<Period> {
        engine.availablePeriodsInCurrentSet
    }

    private func applyOrder(_ order: [Period]) {
        engine.applySessionPeriodOrder(order)
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
