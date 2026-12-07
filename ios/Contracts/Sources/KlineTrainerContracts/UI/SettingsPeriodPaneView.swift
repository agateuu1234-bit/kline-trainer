// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift
// D1：全局「周期与单双屏」设置页与平台无关纯辅助函数。

import Foundation

public enum SettingsPeriodPaneContent {
    public enum QuickPreset: Equatable, Sendable {
        case smallToLarge
        case largeToSmall
        case allNine
        case commonPreset
    }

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

    public static func applyPreset(
        _ preset: QuickPreset,
        to config: PeriodPaneConfig
    ) -> (config: PeriodPaneConfig, toastMessage: String?) {
        let previous = config.normalized()
        var candidate = previous
        switch preset {
        case .smallToLarge:
            candidate = previous.sortedSmallToLarge()
        case .largeToSmall:
            let enabledSet = Set(previous.enabledOrder)
            candidate.enabledOrder = PeriodPaneConfig.allPeriodsLargeToSmall.filter { enabledSet.contains($0) }
            candidate = candidate.normalized()
        case .allNine:
            candidate = previous.resetAllNine()
        case .commonPreset:
            candidate = previous.resetCommonPreset()
        }
        let reconciled = PeriodPaneConfig.reconcile(afterEditing: previous, candidate: candidate)
        return (reconciled.config, reconciled.fallbackNotice)
    }
}

import SwiftUI

public struct SettingsPeriodPaneView: View {
    private let settings: SettingsStore
    @State private var config: PeriodPaneConfig
    @State private var toast = ToastState()

    public init(settings: SettingsStore) {
        self.settings = settings
        self._config = State(initialValue: settings.settings.periodPaneConfig.normalized())
    }

    public var body: some View {
        Form {
            Section {
                presetStrip
                ForEach(Array(config.enabledOrder.enumerated()), id: \.element) { index, period in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 18, alignment: .leading)
                        Text(period.shortLabel)
                            .font(.body)
                        Spacer()
                        Button {
                            applyOutcome(SettingsPeriodPaneContent.togglePeriod(period, in: config))
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除 \(period.shortLabel)")
                    }
                    .deleteDisabled(true)
                }
                .onMove { source, destination in
                    applyOutcome(SettingsPeriodPaneContent.moveEnabled(
                        fromOffsets: source, toOffset: destination, in: config
                    ))
                }

                let disabled = SettingsPeriodPaneContent.disabledPeriods(for: config)
                ForEach(disabled, id: \.self) { period in
                    HStack {
                        Text(period.shortLabel)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("启用") {
                            applyOutcome(SettingsPeriodPaneContent.togglePeriod(period, in: config))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .moveDisabled(true)
                    .deleteDisabled(true)
                }
            } header: {
                Text("周期启用与顺序")
            } footer: {
                Text("拖动右侧手柄即可排序；双击双屏或单指上下滑将严格按此顺序切换。")
            }

            Section("开局默认形态与周期") {
                Picker("开局默认形态", selection: paneModeBinding) {
                    Text("双屏（推荐）").tag(DefaultPaneMode.dual)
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
        #if canImport(UIKit)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("周期与单双屏")
        .toastOverlay(toast.message)
        .onChange(of: settings.settings.periodPaneConfig) { _, latest in
            let norm = latest.normalized()
            if norm != config {
                config = norm
            }
        }
    }

    private var presetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button("小→大") {
                    applyOutcome(SettingsPeriodPaneContent.applyPreset(.smallToLarge, to: config))
                }
                Button("大→小") {
                    applyOutcome(SettingsPeriodPaneContent.applyPreset(.largeToSmall, to: config))
                }
                Button("全 9 周期") {
                    applyOutcome(SettingsPeriodPaneContent.applyPreset(.allNine, to: config))
                }
                Button("常用预设") {
                    applyOutcome(SettingsPeriodPaneContent.applyPreset(.commonPreset, to: config))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .moveDisabled(true)
        .deleteDisabled(true)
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
