// ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeLabSection.swift
// D1.6.2: 切周期动效与横滑手感实验室（6 套预设 × 3 档倍率 × 横滑惯性对照 × 统一触觉总开关，即时生效）

import Foundation
import SwiftUI

public struct PeriodSwipeLabSection: View {
    @AppStorage private var presetRaw: String
    @AppStorage private var speedScaleRaw: String
    @AppStorage private var hapticsEnabled: Bool
    @AppStorage private var horizontalInertiaRaw: String

    public init(userDefaults: UserDefaults = .standard) {
        let fallback = PeriodSwipeFeelConfig.defaultConfig
        self._presetRaw = AppStorage(
            wrappedValue: fallback.preset.rawValue,
            PeriodSwipeLabPreferences.presetKey,
            store: userDefaults
        )
        self._speedScaleRaw = AppStorage(
            wrappedValue: fallback.speedScale.rawValue,
            PeriodSwipeLabPreferences.speedScaleKey,
            store: userDefaults
        )
        self._hapticsEnabled = AppStorage(
            wrappedValue: fallback.hapticsEnabled,
            PeriodSwipeLabPreferences.hapticsKey,
            store: userDefaults
        )
        self._horizontalInertiaRaw = AppStorage(
            wrappedValue: fallback.horizontalInertia.rawValue,
            PeriodSwipeLabPreferences.horizontalInertiaKey,
            store: userDefaults
        )
    }

    private var selectedPreset: PeriodSwipePreset {
        PeriodSwipePreset(rawValue: presetRaw) ?? PeriodSwipeFeelConfig.defaultConfig.preset
    }

    private var speedScaleBinding: Binding<PeriodSwipeSpeedScale> {
        Binding(
            get: {
                PeriodSwipeSpeedScale(rawValue: speedScaleRaw) ?? PeriodSwipeFeelConfig.defaultConfig.speedScale
            },
            set: { newValue in
                speedScaleRaw = newValue.rawValue
            }
        )
    }

    private var horizontalInertiaBinding: Binding<HorizontalInertiaPreset> {
        Binding(
            get: {
                HorizontalInertiaPreset(rawValue: horizontalInertiaRaw) ?? PeriodSwipeFeelConfig.defaultConfig.horizontalInertia
            },
            set: { newValue in
                horizontalInertiaRaw = newValue.rawValue
            }
        )
    }

    public var body: some View {
        Section {
            ForEach(PeriodSwipePreset.allCases, id: \.self) { preset in
                let isSelected = preset == selectedPreset
                Button {
                    presetRaw = preset.rawValue
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preset.displayTitle)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(preset.shortDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                            .font(.body)
                            .padding(.top, 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .moveDisabled(true)
                .deleteDisabled(true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("全局速度倍率")
                    Spacer()
                    if selectedPreset.isBaseline {
                        Text("基准方案锁定 1.0x")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("全局速度倍率", selection: speedScaleBinding) {
                    ForEach(PeriodSwipeSpeedScale.allCases, id: \.self) { scale in
                        Text(scale.displayLabel).tag(scale)
                    }
                }
                .pickerStyle(.segmented)
            }
            .disabled(selectedPreset.isBaseline)
            .moveDisabled(true)
            .deleteDisabled(true)

            VStack(alignment: .leading, spacing: 8) {
                Text("左右横滑惯性")
                Picker("左右横滑惯性", selection: horizontalInertiaBinding) {
                    ForEach(HorizontalInertiaPreset.allCases, id: \.self) { inertia in
                        Text(inertia.displayLabel).tag(inertia)
                    }
                }
                .pickerStyle(.segmented)
            }
            .moveDisabled(true)
            .deleteDisabled(true)

            Toggle(isOn: $hapticsEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("图表触觉反馈")
                    Text("切周期落位、上下周期触底及左右横滑触边回弹时提供震动反馈")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .moveDisabled(true)
            .deleteDisabled(true)
        } header: {
            Text("切周期动效与手势实验室")
        } footer: {
            if selectedPreset.isBaseline {
                Text("方案 1 仅锁定竖向切周期为 0.165s 静音对照，左右横滑惯性与左右触边触觉反馈仍按上方开关生效。")
            } else {
                Text("切换后无需重启即刻生效，方便在真机上逐一对比；竖屏/横屏及单/双屏通用。")
            }
        }
    }
}
