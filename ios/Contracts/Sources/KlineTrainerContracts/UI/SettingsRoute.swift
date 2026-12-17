// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.4.1
import Foundation

public enum SettingsRoute: Hashable, Sendable {
    case root
    case cache
    case server
    case capital
    case commission
    case drawingDefaults
    case chartIndicators
    case chartStyle
    case periodPane
    case positionPresets
}
