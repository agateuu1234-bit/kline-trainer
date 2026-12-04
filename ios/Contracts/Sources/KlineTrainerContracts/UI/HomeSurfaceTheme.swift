// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSurfaceTheme.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.2.1
//
// 跨平台浅/深语义色与表面令牌（纯 SwiftUI Color，不依赖 UIKit/NSColor，iOS/macOS Catalyst 通用）。

import SwiftUI

public enum HomeSurfaceTheme {

    // MARK: - 表面与文字令牌

    public static func canvasBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x0B0C0F) : hex(0xF2F3F7)
    }

    public static func cardBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x16181F) : hex(0xFFFFFF)
    }

    public static func elevatedBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x1E212B) : hex(0xFFFFFF)
    }

    public static func mutedBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x232734) : hex(0xE9ECF2)
    }

    public static func overlayBackdrop(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.black.opacity(0.62)
            : hex(0x0F172A, opacity: 0.42)
    }

    public static func hairline(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : hex(0x0F172A, opacity: 0.08)
    }

    public static func hairlineStrong(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.15)
            : hex(0x0F172A, opacity: 0.14)
    }

    public static func primaryText(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0xF3F4F6) : hex(0x111827)
    }

    public static func secondaryText(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x9CA3AF) : hex(0x6B7280)
    }

    public static func tertiaryText(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x6B7280) : hex(0x9CA3AF)
    }

    public static func cardShadowColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.black.opacity(0.35)
            : hex(0x0F172A, opacity: 0.06)
    }

    // MARK: - A 股红涨绿跌语义色

    public static func profitColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0xF24950) : hex(0xD62828)
    }

    public static func profitSoftBackground(for colorScheme: ColorScheme) -> Color {
        profitColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.10)
    }

    public static func lossColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x2ECC71) : hex(0x1F9D55)
    }

    public static func lossSoftBackground(for colorScheme: ColorScheme) -> Color {
        lossColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.10)
    }

    public static func profitSemanticColor(for sign: ProfitSign, colorScheme: ColorScheme) -> Color {
        switch sign {
        case .positive: return profitColor(for: colorScheme)
        case .negative: return lossColor(for: colorScheme)
        case .zero: return primaryText(for: colorScheme)
        }
    }

    public static func profitPillBackground(for sign: ProfitSign, colorScheme: ColorScheme) -> Color {
        switch sign {
        case .positive: return profitSoftBackground(for: colorScheme)
        case .negative: return lossSoftBackground(for: colorScheme)
        case .zero: return mutedBackground(for: colorScheme)
        }
    }

    // MARK: - 强调与状态令牌

    public static func accentColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x3B82F6) : hex(0x2563EB)
    }

    public static func accentSoftBackground(for colorScheme: ColorScheme) -> Color {
        accentColor(for: colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12)
    }

    public static func accentGradient(for colorScheme: ColorScheme) -> LinearGradient {
        let colors = colorScheme == .dark
            ? [hex(0x3B82F6), hex(0x2563EB)]
            : [hex(0x2563EB), hex(0x1D4ED8)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    public static func warningColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0xF59E0B) : hex(0xD97706)
    }

    public static func warningSoftBackground(for colorScheme: ColorScheme) -> Color {
        warningColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.12)
    }

    public static func reviewProgressColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0xF97316) : hex(0xEA580C)
    }

    public static func reviewProgressSoftBackground(for colorScheme: ColorScheme) -> Color {
        reviewProgressColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.12)
    }

    public static func reviewSavedColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? hex(0x14B8A6) : hex(0x0D9488)
    }

    public static func reviewSavedSoftBackground(for colorScheme: ColorScheme) -> Color {
        reviewSavedColor(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.12)
    }

    public static let healthyGreen = hex(0x10B981)
    public static let livePulseGreen = hex(0x34D399)

    private static func hex(_ rgb: UInt32, opacity: Double = 1.0) -> Color {
        Color(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}
