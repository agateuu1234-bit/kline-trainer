// Kline Trainer Swift Contracts — 图表主题皮肤语义色阶（WP-A2）
// 定义 4 套皮肤的完整颜色 Token、AppPalette.palette(for:skin:) 与 UIChartPalette.palette(for:skin:) 缓存。

#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

extension AppColorRGBA {
    init(hex32 rgb: UInt32, alpha: Double = 1.0) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    #if canImport(SwiftUI)
    public var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }
    #endif
}

public struct CandleGlyphSkinTokens: Equatable, Sendable {
    public let upStroke: AppColorRGBA
    public let upFill: AppColorRGBA
    public let downStroke: AppColorRGBA
    public let downFill: AppColorRGBA
    public let hollowDownFill: AppColorRGBA
    public let usesMonochromeDistinction: Bool
}

public struct ChromeSkinTokens: Equatable, Sendable {
    public let surfaceSecondary: AppColorRGBA
    public let activePanelAccent: AppColorRGBA
    public let buyButtonTint: AppColorRGBA
    public let sellButtonTint: AppColorRGBA
    public let destructiveActionTint: AppColorRGBA
    public let snapAccent: AppColorRGBA
}

public struct MarkerSkinTokens: Equatable, Sendable {
    public let buyFill: AppColorRGBA
    public let buyText: AppColorRGBA
    public let buyStroke: AppColorRGBA?
    public let sellFill: AppColorRGBA
    public let sellText: AppColorRGBA
    public let sellStroke: AppColorRGBA?
}

public struct CrosshairCardSkinTokens: Equatable, Sendable {
    public let background: AppColorRGBA
    public let border: AppColorRGBA
    public let label: AppColorRGBA
    public let flat: AppColorRGBA
    public let neutral: AppColorRGBA
}

public struct IntradaySkinTokens: Equatable, Sendable {
    public let priceLine: AppColorRGBA
    public let priceAreaTop: AppColorRGBA
    public let priceAreaBottom: AppColorRGBA
    public let averageLine: AppColorRGBA
    public let averageLineDashed: Bool
    public let referenceBaseline: AppColorRGBA
    public let dayDivider: AppColorRGBA
    public let volumeUp: AppColorRGBA
    public let volumeDown: AppColorRGBA
    public let volumeFlat: AppColorRGBA
}

public struct VpvrSkinTokens: Equatable, Sendable {
    public let upBarFill: AppColorRGBA
    public let downBarFill: AppColorRGBA
    public let nonVaAlphaScale: Double
    public let vaBandFill: AppColorRGBA
    public let vaBoundaryLine: AppColorRGBA
    public let pocLine: AppColorRGBA
    public let pocBarFill: AppColorRGBA
}

public struct ChartSkinTokens: Equatable, Sendable {
    public let candles: CandleGlyphSkinTokens
    public let chrome: ChromeSkinTokens
    public let markers: MarkerSkinTokens
    public let crosshairCard: CrosshairCardSkinTokens
    public let intraday: IntradaySkinTokens
    public let vpvr: VpvrSkinTokens

    private static let normalCrosshair = CrosshairCardSkinTokens(
        background: AppColorRGBA(white: 0.0, alpha: 0.82),
        border: AppColorRGBA(white: 1.0, alpha: 0.25),
        label: AppColorRGBA(white: 0.55),
        flat: AppColorRGBA(white: 1.0),
        neutral: AppColorRGBA(red: 0.94, green: 0.82, blue: 0.23)
    )

    static let normalDark: ChartSkinTokens = {
        let up = AppColorTokens.candleUp
        let down = AppColorTokens.candleDown
        let sysRed = AppColorRGBA(red: 1.0, green: 0.231, blue: 0.188)
        let sysGreen = AppColorRGBA(red: 0.20, green: 0.78, blue: 0.35)
        return ChartSkinTokens(
            candles: CandleGlyphSkinTokens(
                upStroke: up, upFill: up, downStroke: down, downFill: down,
                hollowDownFill: down, usesMonochromeDistinction: false
            ),
            chrome: ChromeSkinTokens(
                surfaceSecondary: AppColorRGBA(hex32: 0x1C1C1E),
                activePanelAccent: sysRed,
                buyButtonTint: sysRed,
                sellButtonTint: sysGreen,
                destructiveActionTint: sysRed,
                snapAccent: sysGreen
            ),
            markers: MarkerSkinTokens(
                buyFill: up, buyText: AppColorRGBA(white: 1.0), buyStroke: nil,
                sellFill: down, sellText: AppColorRGBA(white: 0.0), sellStroke: nil
            ),
            crosshairCard: normalCrosshair,
            intraday: IntradaySkinTokens(
                priceLine: AppColorRGBA(white: 1.0),
                priceAreaTop: AppColorRGBA(red: 0.65, green: 0.80, blue: 1.0, alpha: 0.22),
                priceAreaBottom: AppColorRGBA(red: 0.65, green: 0.80, blue: 1.0, alpha: 0.02),
                averageLine: AppColorRGBA(red: 0.96, green: 0.77, blue: 0.26),
                averageLineDashed: false,
                referenceBaseline: AppColorRGBA(white: 0.62, alpha: 0.55),
                dayDivider: AppColorRGBA(white: 0.62, alpha: 0.35),
                volumeUp: up,
                volumeDown: down,
                volumeFlat: AppColorRGBA(white: 0.65, alpha: 0.85)
            ),
            vpvr: VpvrSkinTokens(
                upBarFill: up.withAlpha(0.32),
                downBarFill: down.withAlpha(0.32),
                nonVaAlphaScale: 0.55,
                vaBandFill: AppColorRGBA(white: 1.0, alpha: 0.05),
                vaBoundaryLine: AppColorRGBA(white: 0.72, alpha: 0.45),
                pocLine: AppColorRGBA(red: 0.96, green: 0.77, blue: 0.26, alpha: 0.90),
                pocBarFill: AppColorRGBA(red: 0.96, green: 0.77, blue: 0.26, alpha: 0.42)
            )
        )
    }()

    static let normalLight: ChartSkinTokens = {
        let up = AppColorRGBA(red: 0.82, green: 0.10, blue: 0.12)
        let down = AppColorRGBA(red: 0.05, green: 0.55, blue: 0.25)
        let sysRed = AppColorRGBA(red: 1.0, green: 0.231, blue: 0.188)
        let sysGreen = AppColorRGBA(red: 0.157, green: 0.804, blue: 0.255)
        return ChartSkinTokens(
            candles: CandleGlyphSkinTokens(
                upStroke: up, upFill: up, downStroke: down, downFill: down,
                hollowDownFill: down, usesMonochromeDistinction: false
            ),
            chrome: ChromeSkinTokens(
                surfaceSecondary: AppColorRGBA(hex32: 0xF2F2F7),
                activePanelAccent: sysRed,
                buyButtonTint: sysRed,
                sellButtonTint: sysGreen,
                destructiveActionTint: sysRed,
                snapAccent: AppColorRGBA(red: 0.20, green: 0.78, blue: 0.35)
            ),
            markers: MarkerSkinTokens(
                buyFill: up, buyText: AppColorRGBA(white: 1.0), buyStroke: nil,
                sellFill: down, sellText: AppColorRGBA(white: 0.0), sellStroke: nil
            ),
            crosshairCard: normalCrosshair,
            intraday: IntradaySkinTokens(
                priceLine: AppColorRGBA(hex32: 0x1D4ED8),
                priceAreaTop: AppColorRGBA(hex32: 0x2563EB, alpha: 0.18),
                priceAreaBottom: AppColorRGBA(hex32: 0x2563EB, alpha: 0.01),
                averageLine: AppColorRGBA(hex32: 0xD97706),
                averageLineDashed: false,
                referenceBaseline: AppColorRGBA(white: 0.45, alpha: 0.55),
                dayDivider: AppColorRGBA(white: 0.45, alpha: 0.35),
                volumeUp: up,
                volumeDown: down,
                volumeFlat: AppColorRGBA(white: 0.50, alpha: 0.85)
            ),
            vpvr: VpvrSkinTokens(
                upBarFill: up.withAlpha(0.26),
                downBarFill: down.withAlpha(0.26),
                nonVaAlphaScale: 0.55,
                vaBandFill: AppColorRGBA(white: 0.15, alpha: 0.05),
                vaBoundaryLine: AppColorRGBA(white: 0.35, alpha: 0.45),
                pocLine: AppColorRGBA(hex32: 0xD97706, alpha: 0.92),
                pocBarFill: AppColorRGBA(hex32: 0xD97706, alpha: 0.36)
            )
        )
    }()
}

public extension AppPalette {
    var surfaceSecondary: AppColorRGBA { skinTokens.chrome.surfaceSecondary }
    var candleUpStroke: AppColorRGBA { skinTokens.candles.upStroke }
    var candleUpFill: AppColorRGBA { skinTokens.candles.upFill }
    var candleDownStroke: AppColorRGBA { skinTokens.candles.downStroke }
    var candleDownFill: AppColorRGBA { skinTokens.candles.downFill }
    var candleHollowDownFill: AppColorRGBA { skinTokens.candles.hollowDownFill }
    var usesMonochromeDistinction: Bool { skinTokens.candles.usesMonochromeDistinction }
    var activePanelAccent: AppColorRGBA { skinTokens.chrome.activePanelAccent }
    var buyButtonTint: AppColorRGBA { skinTokens.chrome.buyButtonTint }
    var sellButtonTint: AppColorRGBA { skinTokens.chrome.sellButtonTint }
    var destructiveActionTint: AppColorRGBA { skinTokens.chrome.destructiveActionTint }
    var snapAccent: AppColorRGBA { skinTokens.chrome.snapAccent }
    var buyMarkerFill: AppColorRGBA { skinTokens.markers.buyFill }
    var buyMarkerText: AppColorRGBA { skinTokens.markers.buyText }
    var buyMarkerStroke: AppColorRGBA? { skinTokens.markers.buyStroke }
    var sellMarkerFill: AppColorRGBA { skinTokens.markers.sellFill }
    var sellMarkerText: AppColorRGBA { skinTokens.markers.sellText }
    var sellMarkerStroke: AppColorRGBA? { skinTokens.markers.sellStroke }
    var crosshairCardBackground: AppColorRGBA { skinTokens.crosshairCard.background }
    var crosshairCardBorder: AppColorRGBA { skinTokens.crosshairCard.border }
    var crosshairCardLabel: AppColorRGBA { skinTokens.crosshairCard.label }
    var crosshairCardFlat: AppColorRGBA { skinTokens.crosshairCard.flat }
    var crosshairCardNeutral: AppColorRGBA { skinTokens.crosshairCard.neutral }
    var intradayPriceLine: AppColorRGBA { skinTokens.intraday.priceLine }
    var intradayPriceAreaTop: AppColorRGBA { skinTokens.intraday.priceAreaTop }
    var intradayPriceAreaBottom: AppColorRGBA { skinTokens.intraday.priceAreaBottom }
    var intradayAverageLine: AppColorRGBA { skinTokens.intraday.averageLine }
    var intradayAverageLineDashed: Bool { skinTokens.intraday.averageLineDashed }
    var intradayReferenceBaseline: AppColorRGBA { skinTokens.intraday.referenceBaseline }
    var intradayDayDivider: AppColorRGBA { skinTokens.intraday.dayDivider }
    var intradayVolumeUp: AppColorRGBA { skinTokens.intraday.volumeUp }
    var intradayVolumeDown: AppColorRGBA { skinTokens.intraday.volumeDown }
    var intradayVolumeFlat: AppColorRGBA { skinTokens.intraday.volumeFlat }
    var vpvrUpBarFill: AppColorRGBA { skinTokens.vpvr.upBarFill }
    var vpvrDownBarFill: AppColorRGBA { skinTokens.vpvr.downBarFill }
    var vpvrNonVaAlphaScale: Double { skinTokens.vpvr.nonVaAlphaScale }
    var vpvrVaBandFill: AppColorRGBA { skinTokens.vpvr.vaBandFill }
    var vpvrVaBoundaryLine: AppColorRGBA { skinTokens.vpvr.vaBoundaryLine }
    var vpvrPocLine: AppColorRGBA { skinTokens.vpvr.pocLine }
    var vpvrPocBarFill: AppColorRGBA { skinTokens.vpvr.pocBarFill }

    /// 商务报表风（固定浅白底色，深海蓝涨 / 冷石板灰跌，零红绿）。
    static let biReport: AppPalette = {
        let upProfit = AppColorRGBA(hex32: 0x1D4ED8)
        let upCandle = AppColorRGBA(hex32: 0x2563EB)
        let downLoss = AppColorRGBA(hex32: 0x475569)
        let downCandle = AppColorRGBA(hex32: 0x64748B)
        let white = AppColorRGBA(white: 1.0)
        return AppPalette(
            candleUp: upProfit,
            candleDown: downLoss,
            ma66: AppColorRGBA(hex32: 0x4F46E5),
            bollLine: AppColorRGBA(hex32: 0x0284C7),
            macdDIF: AppColorRGBA(hex32: 0x1E293B),
            macdDEA: AppColorRGBA(hex32: 0x4F46E5),
            macdBarPositive: upProfit,
            macdBarNegative: downLoss,
            profitRed: upProfit,
            lossGreen: downLoss,
            background: AppColorRGBA(hex32: 0xF8FAFC),
            gridLine: AppColorRGBA(hex32: 0x0F172A, alpha: 0.08),
            text: AppColorRGBA(hex32: 0x1E293B),
            skinTokens: ChartSkinTokens(
                candles: CandleGlyphSkinTokens(
                    upStroke: upCandle, upFill: upCandle,
                    downStroke: downCandle, downFill: downCandle,
                    hollowDownFill: downCandle, usesMonochromeDistinction: false
                ),
                chrome: ChromeSkinTokens(
                    surfaceSecondary: white,
                    activePanelAccent: upProfit,
                    buyButtonTint: upProfit,
                    sellButtonTint: downLoss,
                    destructiveActionTint: downLoss,
                    snapAccent: AppColorRGBA(hex32: 0x0369A1)
                ),
                markers: MarkerSkinTokens(
                    buyFill: upProfit, buyText: white, buyStroke: nil,
                    sellFill: downLoss, sellText: white, sellStroke: nil
                ),
                crosshairCard: CrosshairCardSkinTokens(
                    background: AppColorRGBA(hex32: 0xFFFFFF, alpha: 0.96),
                    border: AppColorRGBA(hex32: 0x0F172A, alpha: 0.18),
                    label: downLoss,
                    flat: AppColorRGBA(hex32: 0x0F172A),
                    neutral: AppColorRGBA(hex32: 0x0369A1)
                ),
                intraday: IntradaySkinTokens(
                    priceLine: upProfit,
                    priceAreaTop: upCandle.withAlpha(0.18),
                    priceAreaBottom: upCandle.withAlpha(0.01),
                    averageLine: AppColorRGBA(hex32: 0x4F46E5),
                    averageLineDashed: false,
                    referenceBaseline: AppColorRGBA(hex32: 0x0F172A, alpha: 0.35),
                    dayDivider: AppColorRGBA(hex32: 0x0F172A, alpha: 0.20),
                    volumeUp: upCandle,
                    volumeDown: downCandle,
                    volumeFlat: AppColorRGBA(hex32: 0x94A3B8, alpha: 0.85)
                ),
                vpvr: VpvrSkinTokens(
                    upBarFill: upCandle.withAlpha(0.28),
                    downBarFill: downCandle.withAlpha(0.28),
                    nonVaAlphaScale: 0.55,
                    vaBandFill: AppColorRGBA(hex32: 0x1D4ED8, alpha: 0.06),
                    vaBoundaryLine: AppColorRGBA(hex32: 0x475569, alpha: 0.42),
                    pocLine: AppColorRGBA(hex32: 0x0369A1, alpha: 0.92),
                    pocBarFill: AppColorRGBA(hex32: 0x0284C7, alpha: 0.38)
                )
            )
        )
    }()

    /// 极客监控风（固定深石墨底色，监控青蓝涨 / 靛紫跌，零红绿）。
    static let grafana: AppPalette = {
        let bg = AppColorRGBA(hex32: 0x0D1117)
        let upCyan = AppColorRGBA(hex32: 0x38BDF8)
        let downViolet = AppColorRGBA(hex32: 0xA78BFA)
        let gold = AppColorRGBA(hex32: 0xE3B341)
        let fg = AppColorRGBA(hex32: 0xE6EDF3)
        return AppPalette(
            candleUp: upCyan,
            candleDown: downViolet,
            ma66: downViolet,
            bollLine: gold,
            macdDIF: fg,
            macdDEA: gold,
            macdBarPositive: upCyan,
            macdBarNegative: downViolet,
            profitRed: upCyan,
            lossGreen: downViolet,
            background: bg,
            gridLine: AppColorRGBA(hex32: 0xF0F6FC, alpha: 0.07),
            text: fg,
            skinTokens: ChartSkinTokens(
                candles: CandleGlyphSkinTokens(
                    upStroke: upCyan, upFill: upCyan,
                    downStroke: downViolet, downFill: downViolet,
                    hollowDownFill: downViolet, usesMonochromeDistinction: false
                ),
                chrome: ChromeSkinTokens(
                    surfaceSecondary: AppColorRGBA(hex32: 0x161B22),
                    activePanelAccent: upCyan,
                    buyButtonTint: upCyan,
                    sellButtonTint: downViolet,
                    destructiveActionTint: downViolet,
                    snapAccent: AppColorRGBA(hex32: 0x58A6FF)
                ),
                markers: MarkerSkinTokens(
                    buyFill: upCyan, buyText: bg, buyStroke: nil,
                    sellFill: downViolet, sellText: bg, sellStroke: nil
                ),
                crosshairCard: CrosshairCardSkinTokens(
                    background: AppColorRGBA(hex32: 0x161B22, alpha: 0.94),
                    border: AppColorRGBA(hex32: 0xF0F6FC, alpha: 0.18),
                    label: AppColorRGBA(hex32: 0x8B949E),
                    flat: fg,
                    neutral: gold
                ),
                intraday: IntradaySkinTokens(
                    priceLine: upCyan,
                    priceAreaTop: upCyan.withAlpha(0.20),
                    priceAreaBottom: upCyan.withAlpha(0.01),
                    averageLine: downViolet,
                    averageLineDashed: false,
                    referenceBaseline: AppColorRGBA(hex32: 0x8B949E, alpha: 0.50),
                    dayDivider: AppColorRGBA(hex32: 0x8B949E, alpha: 0.28),
                    volumeUp: upCyan,
                    volumeDown: downViolet,
                    volumeFlat: AppColorRGBA(hex32: 0x8B949E, alpha: 0.75)
                ),
                vpvr: VpvrSkinTokens(
                    upBarFill: upCyan.withAlpha(0.28),
                    downBarFill: downViolet.withAlpha(0.28),
                    nonVaAlphaScale: 0.55,
                    vaBandFill: AppColorRGBA(hex32: 0x58A6FF, alpha: 0.07),
                    vaBoundaryLine: AppColorRGBA(hex32: 0x8B949E, alpha: 0.45),
                    pocLine: gold.withAlpha(0.92),
                    pocBarFill: gold.withAlpha(0.36)
                )
            )
        )
    }()

    /// 墨水屏笔记风（固定暖纸白底色，纯黑白灰 + 空心/实心/虚线区分涨跌）。
    static let inkPaper: AppPalette = {
        let paper = AppColorRGBA(hex32: 0xFAF8F2)
        let ink = AppColorRGBA(hex32: 0x1C1917)
        let charcoalFill = AppColorRGBA(hex32: 0x292524)
        let charcoalStroke = AppColorRGBA(hex32: 0x44403C)
        let slateLabel = AppColorRGBA(hex32: 0x57534E)
        return AppPalette(
            candleUp: ink,
            candleDown: charcoalStroke,
            ma66: charcoalStroke,
            bollLine: slateLabel,
            macdDIF: ink,
            macdDEA: slateLabel,
            macdBarPositive: ink,
            macdBarNegative: charcoalStroke,
            profitRed: ink,
            lossGreen: slateLabel,
            background: AppColorRGBA(hex32: 0xF6F4EC),
            gridLine: AppColorRGBA(hex32: 0x1C1917, alpha: 0.08),
            text: ink,
            skinTokens: ChartSkinTokens(
                candles: CandleGlyphSkinTokens(
                    upStroke: ink, upFill: paper,
                    downStroke: charcoalStroke, downFill: charcoalFill,
                    hollowDownFill: AppColorRGBA(hex32: 0xDDD8CC),
                    usesMonochromeDistinction: true
                ),
                chrome: ChromeSkinTokens(
                    surfaceSecondary: paper,
                    activePanelAccent: ink,
                    buyButtonTint: ink,
                    sellButtonTint: slateLabel,
                    destructiveActionTint: charcoalStroke,
                    snapAccent: charcoalStroke
                ),
                markers: MarkerSkinTokens(
                    buyFill: paper, buyText: ink, buyStroke: ink,
                    sellFill: ink, sellText: paper, sellStroke: nil
                ),
                crosshairCard: CrosshairCardSkinTokens(
                    background: AppColorRGBA(hex32: 0xFAF8F2, alpha: 0.96),
                    border: AppColorRGBA(hex32: 0x1C1917, alpha: 0.28),
                    label: slateLabel,
                    flat: ink,
                    neutral: charcoalStroke
                ),
                intraday: IntradaySkinTokens(
                    priceLine: ink,
                    priceAreaTop: ink.withAlpha(0.14),
                    priceAreaBottom: ink.withAlpha(0.01),
                    averageLine: slateLabel,
                    averageLineDashed: true,
                    referenceBaseline: charcoalStroke.withAlpha(0.45),
                    dayDivider: charcoalStroke.withAlpha(0.28),
                    volumeUp: ink,
                    volumeDown: charcoalStroke,
                    volumeFlat: AppColorRGBA(hex32: 0x78716C, alpha: 0.80)
                ),
                vpvr: VpvrSkinTokens(
                    upBarFill: AppColorRGBA(white: 0.14, alpha: 0.22),
                    downBarFill: AppColorRGBA(white: 0.45, alpha: 0.28),
                    nonVaAlphaScale: 0.55,
                    vaBandFill: AppColorRGBA(white: 0.12, alpha: 0.05),
                    vaBoundaryLine: AppColorRGBA(white: 0.28, alpha: 0.45),
                    pocLine: AppColorRGBA(white: 0.10, alpha: 0.90),
                    pocBarFill: AppColorRGBA(white: 0.26, alpha: 0.36)
                )
            )
        )
    }()

    static func palette(for scheme: AppColorScheme, skin: AppChartSkin) -> AppPalette {
        switch skin {
        case .normal:   return forScheme(scheme)
        case .biReport: return .biReport
        case .grafana:  return .grafana
        case .inkPaper: return .inkPaper
        }
    }
}

#if canImport(UIKit)
public extension UIChartPalette {
    static let biReport = UIChartPalette(.biReport)
    static let grafana = UIChartPalette(.grafana)
    static let inkPaper = UIChartPalette(.inkPaper)

    static func palette(for scheme: AppColorScheme, skin: AppChartSkin) -> UIChartPalette {
        switch skin {
        case .normal:   return forScheme(scheme)
        case .biReport: return .biReport
        case .grafana:  return .grafana
        case .inkPaper: return .inkPaper
        }
    }
}
#endif
