// ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementTheme.swift
// 本局结算页多皮肤自适应主题令牌（从 SettlementView 拆出，保持单文件行数 < 500）。

import SwiftUI

struct SettlementTheme {
    let sheetBg, cardBg, mutedBg, hairline, hairlineStrong: Color
    let textPrimary, textSecondary, textTertiary: Color
    let profit, profitSoft, loss, lossSoft, neutralSoft: Color
    let accent, accentEnd, accentSoft, warn, indigo, indigoSoft, indigoBorder, cardShadow: Color

    static let light = SettlementTheme(
        sheetBg: srgb(0.949, 0.953, 0.969), cardBg: .white, mutedBg: srgb(0.914, 0.925, 0.949),
        hairline: srgb(0.059, 0.090, 0.165, 0.08), hairlineStrong: srgb(0.059, 0.090, 0.165, 0.14),
        textPrimary: srgb(0.067, 0.094, 0.153), textSecondary: srgb(0.420, 0.447, 0.502),
        textTertiary: srgb(0.612, 0.639, 0.686),
        profit: rgba(AppPalette.light.profitRed), profitSoft: rgba(AppPalette.light.profitRed).opacity(0.10),
        loss: rgba(AppPalette.light.lossGreen), lossSoft: rgba(AppPalette.light.lossGreen).opacity(0.10),
        neutralSoft: srgb(0.420, 0.447, 0.502, 0.12),
        accent: srgb(0.145, 0.388, 0.922), accentEnd: srgb(0.114, 0.306, 0.847),
        accentSoft: srgb(0.145, 0.388, 0.922, 0.12), warn: srgb(0.851, 0.467, 0.024),
        indigo: srgb(0.310, 0.275, 0.898), indigoSoft: srgb(0.310, 0.275, 0.898, 0.10),
        indigoBorder: srgb(0.310, 0.275, 0.898, 0.20), cardShadow: srgb(0.059, 0.090, 0.165, 0.05)
    )

    static let dark = SettlementTheme(
        sheetBg: srgb(0.067, 0.075, 0.094), cardBg: srgb(0.086, 0.094, 0.122), mutedBg: srgb(0.137, 0.153, 0.204),
        hairline: Color.white.opacity(0.08), hairlineStrong: Color.white.opacity(0.15),
        textPrimary: srgb(0.953, 0.957, 0.965), textSecondary: srgb(0.612, 0.639, 0.686),
        textTertiary: srgb(0.420, 0.447, 0.502),
        profit: rgba(AppPalette.dark.profitRed), profitSoft: rgba(AppPalette.dark.profitRed).opacity(0.16),
        loss: rgba(AppPalette.dark.lossGreen), lossSoft: rgba(AppPalette.dark.lossGreen).opacity(0.16),
        neutralSoft: srgb(0.612, 0.639, 0.686, 0.16),
        accent: srgb(0.231, 0.510, 0.965), accentEnd: srgb(0.145, 0.388, 0.922),
        accentSoft: srgb(0.231, 0.510, 0.965, 0.18), warn: srgb(0.961, 0.620, 0.043),
        indigo: srgb(0.506, 0.549, 0.973), indigoSoft: srgb(0.506, 0.549, 0.973, 0.16),
        indigoBorder: srgb(0.506, 0.549, 0.973, 0.24), cardShadow: Color.black.opacity(0.35)
    )

    static func forScheme(_ isDark: Bool, skin: AppChartSkin = .default) -> SettlementTheme {
        switch skin {
        case .normal:
            return isDark ? .dark : .light
        case .biReport:
            let p = AppPalette.palette(for: .light, skin: .biReport)
            let accent = rgba(p.skinTokens.chrome.activePanelAccent)
            let accentEnd = rgba(p.profitRed)
            return SettlementTheme(
                sheetBg: srgb(0.949, 0.957, 0.969), cardBg: .white, mutedBg: srgb(0.918, 0.925, 0.937),
                hairline: srgb(0.059, 0.090, 0.165, 0.09), hairlineStrong: srgb(0.059, 0.090, 0.165, 0.16),
                textPrimary: rgba(p.text), textSecondary: srgb(0.392, 0.455, 0.545),
                textTertiary: srgb(0.580, 0.639, 0.722),
                profit: rgba(p.profitRed), profitSoft: rgba(p.profitRed).opacity(0.10),
                loss: rgba(p.lossGreen), lossSoft: rgba(p.lossGreen).opacity(0.10),
                neutralSoft: srgb(0.392, 0.455, 0.545, 0.12),
                accent: accent, accentEnd: accentEnd,
                accentSoft: accent.opacity(0.12), warn: srgb(0.604, 0.447, 0.078),
                indigo: rgba(p.bollLine), indigoSoft: rgba(p.bollLine).opacity(0.10),
                indigoBorder: rgba(p.bollLine).opacity(0.20), cardShadow: srgb(0.059, 0.090, 0.165, 0.05)
            )
        case .grafana:
            let p = AppPalette.palette(for: .dark, skin: .grafana)
            let accent = rgba(p.skinTokens.chrome.activePanelAccent)
            let accentEnd = rgba(p.profitRed)
            return SettlementTheme(
                sheetBg: rgba(p.background), cardBg: rgba(p.skinTokens.chrome.surfaceSecondary), mutedBg: srgb(0.129, 0.149, 0.184),
                hairline: Color.white.opacity(0.09), hairlineStrong: Color.white.opacity(0.16),
                textPrimary: rgba(p.text), textSecondary: srgb(0.545, 0.580, 0.620),
                textTertiary: srgb(0.431, 0.463, 0.506),
                profit: rgba(p.profitRed), profitSoft: rgba(p.profitRed).opacity(0.16),
                loss: rgba(p.lossGreen), lossSoft: rgba(p.lossGreen).opacity(0.16),
                neutralSoft: srgb(0.545, 0.580, 0.620, 0.16),
                accent: accent, accentEnd: accentEnd,
                accentSoft: accent.opacity(0.18), warn: rgba(p.macdDEA),
                indigo: rgba(p.bollLine), indigoSoft: rgba(p.bollLine).opacity(0.16),
                indigoBorder: rgba(p.bollLine).opacity(0.24), cardShadow: Color.black.opacity(0.35)
            )
        case .inkPaper:
            let p = AppPalette.palette(for: .light, skin: .inkPaper)
            let accent = rgba(p.skinTokens.chrome.activePanelAccent)
            let accentEnd = srgb(0.267, 0.251, 0.235)
            return SettlementTheme(
                sheetBg: rgba(p.background), cardBg: srgb(0.992, 0.984, 0.965), mutedBg: srgb(0.925, 0.910, 0.863),
                hairline: Color.black.opacity(0.10), hairlineStrong: Color.black.opacity(0.22),
                textPrimary: rgba(p.text), textSecondary: srgb(0.341, 0.325, 0.306),
                textTertiary: srgb(0.471, 0.443, 0.424),
                profit: rgba(p.profitRed), profitSoft: rgba(p.profitRed).opacity(0.10),
                loss: rgba(p.lossGreen), lossSoft: rgba(p.lossGreen).opacity(0.10),
                neutralSoft: Color.black.opacity(0.08),
                accent: accent, accentEnd: accentEnd,
                accentSoft: accent.opacity(0.10), warn: accentEnd,
                indigo: srgb(0.161, 0.145, 0.141), indigoSoft: Color.black.opacity(0.08),
                indigoBorder: Color.black.opacity(0.18), cardShadow: Color.black.opacity(0.06)
            )
        }
    }

    private static func rgba(_ c: AppColorRGBA) -> Color {
        Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }

    private static func srgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    func directionColor(_ direction: SettlementContent.Direction, flat: Color) -> Color {
        switch direction {
        case .profit: return profit
        case .loss:   return loss
        case .flat:   return flat
        }
    }

    func directionSoft(_ direction: SettlementContent.Direction) -> Color {
        switch direction {
        case .profit: return profitSoft
        case .loss:   return lossSoft
        case .flat:   return neutralSoft
        }
    }
}
