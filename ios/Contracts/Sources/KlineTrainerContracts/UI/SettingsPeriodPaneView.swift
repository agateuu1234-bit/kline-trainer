// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift
// D1：全局「周期与视图」设置页与平台无关纯辅助函数。

import Foundation

public struct PeriodListRowID: Hashable, Sendable {
    public enum Bucket: String, Hashable, Sendable {
        case enabled
        case disabled
        case unavailable
    }

    public let bucket: Bucket
    public let period: Period

    public init(bucket: Bucket, period: Period) {
        self.bucket = bucket
        self.period = period
    }
}

public enum SettingsPeriodPaneContent {

    public static func pairLabel(_ pair: PeriodPair) -> String {
        "\(pair.upper.shortLabel) / \(pair.lower.shortLabel)"
    }

    public static func summarySubtitle(for config: PeriodPaneConfig) -> String {
        let norm = config.normalized()
        switch norm.defaultPaneMode {
        case .dual:
            return "双屏 · \(pairLabel(norm.defaultDualPair))"
        case .single:
            return "单屏 · \(norm.defaultSinglePeriod.shortLabel)"
        }
    }

    public static func disabledPeriods(for config: PeriodPaneConfig) -> [Period] {
        let enabledSet = Set(config.normalized().enabledOrder)
        return PeriodPaneConfig.allPeriodsSmallToLarge.filter { !enabledSet.contains($0) }
    }

    public static func togglePeriod(
        _ period: Period,
        in config: PeriodPaneConfig
    ) -> (config: PeriodPaneConfig, toastMessage: String?) {
        let previous = config.normalized()
        let result = previous.toggling(period)
        if let blocked = result.blockedReason {
            return (previous, blocked)
        }
        let reconciled = PeriodPaneConfig.reconcile(afterEditing: previous, candidate: result.config)
        return (reconciled.config, reconciled.fallbackNotice)
    }

    public static func moveEnabled(
        fromOffsets source: IndexSet,
        toOffset destination: Int,
        in config: PeriodPaneConfig
    ) -> (config: PeriodPaneConfig, toastMessage: String?) {
        let previous = config.normalized()
        let moved = previous.moving(fromOffsets: source, toOffset: destination)
        let reconciled = PeriodPaneConfig.reconcile(afterEditing: previous, candidate: moved)
        return (reconciled.config, reconciled.fallbackNotice)
    }

}

import SwiftUI

public struct SettingsPeriodPaneView: View {
    private let settings: SettingsStore
    @State private var config: PeriodPaneConfig
    @State private var multiGridConfig: MultiGridLayoutConfig
    @State private var subChartCapacityConfig: PadSubChartCapacityConfig
    @State private var toast = ToastState()

    public init(settings: SettingsStore) {
        self.settings = settings
        self._config = State(initialValue: settings.settings.periodPaneConfig.normalized())
        self._multiGridConfig = State(initialValue: settings.settings.multiGridLayoutConfig)
        self._subChartCapacityConfig = State(initialValue: settings.settings.padSubChartCapacityConfig)
    }

    public var body: some View {
        Form {
            enabledSection
            if !disabledPeriods.isEmpty {
                disabledSection
            }
            defaultModeSection
            PadMultiGridSettingsSection(
                config: multiGridBinding,
                enabledOrder: config.enabledOrder,
                fallbackPaneMode: config.defaultPaneMode
            )
            PadSubChartCapacitySettingsSection(config: subChartCapacityBinding)
            PeriodSwipeLabSection()
        }
        #if canImport(UIKit)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("周期与视图")
        .toastOverlay(toast.message)
        .onChange(of: settings.settings.periodPaneConfig) { _, latest in
            let norm = latest.normalized()
            if norm != config {
                config = norm
            }
        }
        .onChange(of: settings.settings.multiGridLayoutConfig) { _, latest in
            if latest != multiGridConfig {
                multiGridConfig = latest
            }
        }
        .onChange(of: settings.settings.padSubChartCapacityConfig) { _, latest in
            if latest != subChartCapacityConfig {
                subChartCapacityConfig = latest
            }
        }
    }

    private var disabledPeriods: [Period] {
        SettingsPeriodPaneContent.disabledPeriods(for: config)
    }

    private var enabledSection: some View {
        let rowIDs = config.enabledOrder.map { PeriodListRowID(bucket: .enabled, period: $0) }
        return Section {
            ForEach(rowIDs, id: \.self) { rowID in
                let displayIndex = (config.enabledOrder.firstIndex(of: rowID.period) ?? 0) + 1
                HStack(spacing: 10) {
                    Text("\(displayIndex)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .leading)
                    Text(rowID.period.shortLabel)
                        .font(.body)
                    Spacer()
                    Button {
                        applyOutcome(SettingsPeriodPaneContent.togglePeriod(rowID.period, in: config))
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除 \(rowID.period.shortLabel)")
                }
                .deleteDisabled(true)
            }
            .onMove { source, destination in
                applyOutcome(SettingsPeriodPaneContent.moveEnabled(
                    fromOffsets: source,
                    toOffset: destination,
                    in: config
                ))
            }
        } header: {
            Text("周期启用与顺序")
        } footer: {
            Text("拖动右侧手柄即可排序；双屏上下滑及单屏横排周期条将按此顺序排列。")
        }
    }

    private var disabledSection: some View {
        let rowIDs = disabledPeriods.map { PeriodListRowID(bucket: .disabled, period: $0) }
        return Section("未启用周期") {
            ForEach(rowIDs, id: \.self) { rowID in
                HStack {
                    Text(rowID.period.shortLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("启用") {
                        applyOutcome(SettingsPeriodPaneContent.togglePeriod(rowID.period, in: config))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .moveDisabled(true)
                .deleteDisabled(true)
            }
        }
    }

    private var defaultModeSection: some View {
        Section("开局默认形态与周期") {
            Picker("开局默认形态", selection: paneModeBinding) {
                Text("双屏").tag(DefaultPaneMode.dual)
                Text("单屏").tag(DefaultPaneMode.single)
            }
            .pickerStyle(.segmented)

            switch config.defaultPaneMode {
            case .dual:
                Picker("默认双屏组合", selection: dualPairBinding) {
                    ForEach(config.adjacentPairs, id: \.self) { pair in
                        Text(SettingsPeriodPaneContent.pairLabel(pair)).tag(pair)
                    }
                }
            case .single:
                Picker("默认单屏周期", selection: singlePeriodBinding) {
                    ForEach(config.enabledOrder, id: \.self) { period in
                        Text(period.shortLabel).tag(period)
                    }
                }
            }
        }
    }

    private var paneModeBinding: Binding<DefaultPaneMode> {
        Binding(
            get: { config.defaultPaneMode },
            set: { newValue in
                var next = config
                next.defaultPaneMode = newValue
                persist(next.normalized())
            }
        )
    }

    private var dualPairBinding: Binding<PeriodPair> {
        Binding(
            get: { config.defaultDualPair },
            set: { newValue in
                var next = config
                next.defaultDualPair = newValue
                persist(next.normalized())
            }
        )
    }

    private var multiGridBinding: Binding<MultiGridLayoutConfig> {
        Binding(
            get: { multiGridConfig },
            set: { newValue in
                guard newValue != multiGridConfig else { return }
                multiGridConfig = newValue
                Task {
                    try? await settings.update { $0.multiGridLayoutConfig = newValue }
                }
            }
        )
    }

    private var subChartCapacityBinding: Binding<PadSubChartCapacityConfig> {
        Binding(
            get: { subChartCapacityConfig },
            set: { newValue in
                guard newValue != subChartCapacityConfig else { return }
                subChartCapacityConfig = newValue
                Task {
                    try? await settings.update { $0.padSubChartCapacityConfig = newValue }
                }
            }
        )
    }

    private var singlePeriodBinding: Binding<Period> {
        Binding(
            get: { config.defaultSinglePeriod },
            set: { newValue in
                var next = config
                next.defaultSinglePeriod = newValue
                persist(next.normalized())
            }
        )
    }

    private func applyOutcome(_ outcome: (config: PeriodPaneConfig, toastMessage: String?)) {
        if let message = outcome.toastMessage {
            presentToast(message)
        }
        if outcome.config != config {
            persist(outcome.config)
        }
    }

    private func persist(_ next: PeriodPaneConfig) {
        let norm = next.normalized()
        config = norm
        Task {
            try? await settings.update { $0.periodPaneConfig = norm }
        }
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
