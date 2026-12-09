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
                    Text("切换节奏")
                    Spacer()
                    if selectedPreset.isBaseline {
                        Text("极速直切固定标准节奏")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("切换节奏", selection: speedScaleBinding) {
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
                    Text("切周期落位、上下周期触底及左右横滑撞边回弹时轻震提示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .moveDisabled(true)
            .deleteDisabled(true)
        } header: {
            Text("图表手感与动效")
        } footer: {
            if selectedPreset.isBaseline {
                Text("「极速直切」固定为轻量快切且切周期静音，左右横滑惯性与触边反馈仍按下方设置生效。")
            } else {
                Text("所有手感选项实时生效，无需重启；竖屏、横屏与单/双屏通用。")
            }
        }
    }
}
