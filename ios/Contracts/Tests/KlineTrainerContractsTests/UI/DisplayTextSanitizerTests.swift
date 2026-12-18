import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A3 两档文案脱敏词典与边界校验")
struct DisplayTextSanitizerTests {

    private static let stealthSkins: [AppChartSkin] = [.biReport, .grafana, .inkPaper]

    /// 在非 `.normal` 皮肤 + `.neutralTerms` 下不允许漏出的高频金融/K线词汇。
    private static let leakedTradingTerms: [String] = [
        "买入", "卖出", "持仓", "总资金", "收益率", "盈亏", "成交量", "成交额",
        "涨跌", "全仓", "清仓", "下单价", "现价", "预估", "佣金", "本局", "股", "¥"
    ]

    private static func allSanitizedOutputs(using s: DisplayTextSanitizer) -> [String] {
        coreTradingOutputs(using: s) + settlementOutputs(using: s)
    }

    private static func coreTradingOutputs(using s: DisplayTextSanitizer) -> [String] {
        [
            s.targetDisplay(stockName: nil, stockCode: nil),
            s.topBarTotalCapitalLabel,
            s.topBarAverageCostLabel,
            s.topBarCompactCostLabel,
            s.topBarSharesLabel,
            s.topBarPositionLabel,
            s.topBarSessionPnLLabel,
            s.topBarCompactPnLLabel,
            s.topBarPeriodAccessibilityLabel,
            s.topBarEndTrainingAccessibilityLabel,
            s.topBarEndReviewAccessibilityLabel,
            s.appearanceButtonAccessibilityLabel,
            s.topBarPositionText(tier: 3),
            s.formatCurrencyInt("100,000"),
            s.formatSignedCurrencyInt(sign: "+", groupedAbsBody: "12,345"),
            s.buyTitle,
            s.sellTitle,
            s.holdTitle,
            s.observeTitle,
            s.primaryAdvanceTitle(hasPosition: true),
            s.primaryAdvanceTitle(hasPosition: false),
            s.orderPriceLabel("1,683.50"),
            s.tradeSheetTitle(isBuy: true),
            s.tradeSheetTitle(isBuy: false),
            s.portraitCurrentPrice("12.34"),
            s.compactCurrentPrice("12.34"),
            s.availableLimitLabel(isBuy: true, groupedShares: "1,200"),
            s.availableLimitLabel(isBuy: false, groupedShares: "500"),
            s.estimateLabel("12,340"),
            s.estimateLabel(nil),
            s.confirmTradeLabel(isBuy: true, groupedShares: "300"),
            s.confirmTradeLabel(isBuy: false, groupedShares: "200"),
            s.stepMinus100AccessibilityLabel,
            s.stepPlus100AccessibilityLabel,
            s.tier5Label(isBuy: true),
            s.tier5Label(isBuy: false),
            s.sanitizedTradeToast(for: .trade(.insufficientCash)),
            s.sanitizedTradeToast(for: .trade(.insufficientHolding)),
            s.sanitizedTradeToast(for: .trade(.invalidShareCount)),
            s.periodSheetTitle,
            s.periodSheetEnabledHeader,
            s.currentSessionOnlyBadge,
            s.crosshairOpenLabel,
            s.crosshairHighLabel,
            s.crosshairLowLabel,
            s.crosshairCloseLabel,
            s.crosshairChangeLabel,
            s.crosshairChangePctLabel,
            s.crosshairAvgPriceLabel,
            s.crosshairVolumeLabel,
            s.crosshairAmountLabel,
            s.crosshairVolumeValue("12,500"),
            s.crosshairAmountYuan("8,500"),
            s.reviewStepButtonTitle,
            s.reviewJumpToEndButtonTitle,
            s.settingsPreviewBadgeSummary
        ]
    }

    private static func settlementOutputs(using s: DisplayTextSanitizer) -> [String] {
        [
            s.settlementHeaderTitle,
            s.settlementReplayBadgeText,
            s.settlementBlindRevealBadgeText,
            s.settlementReplayNoticeText,
            s.settlementHeroRevealCaption,
            s.settlementProfitAmountLabel,
            s.settlementCapitalLabel(isReplay: true),
            s.settlementCapitalLabel(isReplay: false),
            s.settlementUnsignedCurrency("142,850.00"),
            s.settlementReturnRateCardTitle,
            s.settlementDrawdownCardTitle,
            s.settlementBuyCountCardTitle,
            s.settlementSellCountCardTitle,
            s.settlementBuyCountSubtitle,
            s.settlementSellCountSubtitle,
            s.settlementExecutionBasisTitle,
            s.settlementProgressRowLabel,
            s.settlementCommissionRowLabel,
            s.settlementMinCommissionExemptBadge,
            s.settlementMinCommissionFloorBadge,
            s.settlementProgressText(finalTick: 120),
            s.settlementProgressText(finalTick: 0),
            s.settlementOutcomeLabel(isProfit: true, isFlat: false),
            s.settlementOutcomeLabel(isProfit: false, isFlat: false),
            s.settlementOutcomeLabel(isProfit: nil, isFlat: true),
            s.settlementReturnRateSubtitle(isProfit: true, isFlat: false),
            s.settlementReturnRateSubtitle(isProfit: false, isFlat: false),
            s.settlementReturnRateSubtitle(isProfit: nil, isFlat: true)
        ]
    }

    @Test("正常皮肤即使选择 neutralTerms 也 100% 返回基线标准文案；非正常皮肤选择 colorsOnly 保持原词")
    func normalSkinAndColorsOnlyReturnExactBaseline() {
        let baseline = DisplayTextSanitizer(skin: .normal, mode: .colorsOnly)
        let normalWithNeutral = DisplayTextSanitizer(skin: .normal, mode: .neutralTerms)
        #expect(!baseline.usesNeutralTerms)
        #expect(!normalWithNeutral.usesNeutralTerms)
        #expect(Self.allSanitizedOutputs(using: normalWithNeutral) == Self.allSanitizedOutputs(using: baseline))

        for skin in Self.stealthSkins {
            let colorsOnly = DisplayTextSanitizer(skin: skin, mode: .colorsOnly)
            #expect(!colorsOnly.usesNeutralTerms)
            #expect(Self.allSanitizedOutputs(using: colorsOnly) == Self.allSanitizedOutputs(using: baseline))
        }

        // 显式核对关键基线文案逐字一致
        #expect(baseline.buyTitle == "买入")
        #expect(baseline.sellTitle == "卖出")
        #expect(baseline.holdTitle == "持有")
        #expect(baseline.observeTitle == "观察")
        #expect(baseline.topBarTotalCapitalLabel == "总资金")
        #expect(baseline.topBarSessionPnLLabel == "本局盈亏")
        #expect(baseline.orderPriceLabel("1,683.50") == "下单价 ¥ 1,683.50")
        #expect(baseline.settlementReplayNoticeText == "再次训练练习不修改首页总资金，也不计入历史战绩统计")
        #expect(baseline.settlementReturnRateSubtitle(isProfit: true, isFlat: false) == "跑赢本局起始资金")
        #expect(baseline.settlementUnsignedCurrency("142,850.00") == "¥ 142,850.00")
    }

    @Test("非正常皮肤开启 neutralTerms 后所有映射字段无漏网股票词且盲测不泄露股名")
    func neutralTermsEliminatesStockTermsAndPreservesBlindAndNumericPrecision() {
        for skin in Self.stealthSkins {
            let sanitizer = DisplayTextSanitizer(skin: skin, mode: .neutralTerms)
            #expect(sanitizer.usesNeutralTerms)

            let outputs = Self.allSanitizedOutputs(using: sanitizer)
            for text in outputs {
                for leaked in Self.leakedTradingTerms {
                    #expect(!text.contains(leaked), "skin=\(skin.rawValue) 文案「\(text)」意外包含金融词「\(leaked)」")
                }
            }

            // 盲测分支不得泄露真实股名；复盘分支保留已知标的展示
            let blind = sanitizer.targetDisplay(stockName: nil, stockCode: nil)
            #expect(blind == "样本序列 · 盲测")
            #expect(sanitizer.targetDisplay(stockName: "贵州茅台", stockCode: "600519") == "贵州茅台（600519）")

            // 数值与小数精度零丢失
            #expect(sanitizer.formatCurrencyInt("1,234,567") == "1,234,567")
            #expect(sanitizer.formatSignedCurrencyInt(sign: "+", groupedAbsBody: "9,876") == "+9,876")
            #expect(sanitizer.formatSignedCurrencyInt(sign: "-", groupedAbsBody: "9,876") == "-9,876")
            #expect(sanitizer.portraitCurrentPrice("1683.50") == "当前 1683.50")
            #expect(sanitizer.estimateLabel("12,340") == "估算 12,340")
            #expect(sanitizer.availableLimitLabel(isBuy: true, groupedShares: "1,200") == "可增配 1,200 份")
            #expect(sanitizer.availableLimitLabel(isBuy: false, groupedShares: "500") == "可释放 500 份")
            #expect(sanitizer.confirmTradeLabel(isBuy: true, groupedShares: "300") == "增配 300 份")
            #expect(sanitizer.confirmTradeLabel(isBuy: false, groupedShares: "200") == "减配 200 份")
            #expect(sanitizer.sanitizedTradeToast(for: .trade(.insufficientCash)) == "可用额度不足")
            #expect(sanitizer.sanitizedTradeToast(for: .trade(.insufficientHolding)) == "可释放份额不足")
            #expect(sanitizer.sanitizedTradeToast(for: .trade(.invalidShareCount)) == "份数无效")
            #expect(sanitizer.sanitizedTradeToast(for: .network(.offline)) == "无网络连接")
            #expect(sanitizer.settlementUnsignedCurrency("142,850.00") == "142,850.00")
            #expect(!sanitizer.settlementUnsignedCurrency("142,850.00").contains("+"))
            #expect(!sanitizer.settlementUnsignedCurrency("142,850.00").contains("-"))
        }
    }

    @Test("decodeTolerant 兼容缺失、空白、带引号与未知损坏值并安全回退 .colorsOnly")
    func tolerantDecodingFallbacks() {
        #expect(CopySanitizationMode.default == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: nil) == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "") == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "   \n") == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "colorsOnly") == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "\"colorsOnly\"") == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "neutralTerms") == .neutralTerms)
        #expect(CopySanitizationMode.decodeTolerant(from: " \"neutralTerms\" ") == .neutralTerms)
        #expect(CopySanitizationMode.decodeTolerant(from: "\"future_mode_v9\"") == .colorsOnly)
        #expect(CopySanitizationMode.decodeTolerant(from: "corrupt") == .colorsOnly)
    }

    @Test("文案风格选项与映射表本身遵守中性克制命名（零禁用词）")
    func neutralMetadataAndZeroForbiddenWords() {
        let forbidden = ["摸鱼", "防偷窥", "老板键", "stealth", "Stealth"]
        var texts: [String] = [
            CopySanitizationMode.sectionTitle,
            CopySanitizationMode.normalSkinInactiveHint
        ]
        for mode in CopySanitizationMode.allCases {
            texts.append(mode.displayName)
            texts.append(mode.shortName)
            texts.append(mode.shortDescription)
        }
        texts.append(contentsOf: Self.allSanitizedOutputs(using: DisplayTextSanitizer(skin: .biReport, mode: .neutralTerms)))
        for text in texts {
            for word in forbidden {
                #expect(!text.contains(word), "文案「\(text)」违反中性命名原则，包含「\(word)」")
            }
        }
    }

    @Test("可接受残留边界守卫：冻结失败弹窗与局外列表保持原状")
    func acceptedResidualsBoundaryRemainsIntact() throws {
        let contractsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let trainingView = try String(
            contentsOf: contractsDir.appendingPathComponent("Sources/KlineTrainerContracts/UI/TrainingView.swift"),
            encoding: .utf8
        )
        let historySheet = try String(
            contentsOf: contractsDir.appendingPathComponent("Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift"),
            encoding: .utf8
        )
        #expect(trainingView.contains("\"结算入账失败\""))
        #expect(trainingView.contains("\"保存进度失败\""))
        #expect(historySheet.contains("本局盈亏"))
    }

    private static let forbiddenNeutralWords: [String] = [
        "摸鱼", "防偷窥", "老板键", "stealth", "Stealth"
    ]

    private static let customPositionPresetSamples: [(TradePositionPreset, String, String)] = [
        (.ratio(0.25), "25%", "25%"),
        (.amount(100), "¥100", "100"),
        (.amount(10_000), "¥1万", "1万"),
        (.amount(15_000), "¥1.5万", "1.5万"),
        (.amount(12_345), "¥12,345", "12,345"),
        (.amount(99_999_999), "¥99,999,999", "99,999,999"),
        (.shares(500), "500股", "500份"),
        (.shares(10_000_000), "10,000,000股", "10,000,000份")
    ]

    private static func assertCleanNeutralText(_ text: String, skin: AppChartSkin) {
        for leaked in leakedTradingTerms {
            #expect(!text.contains(leaked), "skin=\(skin.rawValue) 文案「\(text)」泄露金融词「\(leaked)」")
        }
        for word in forbiddenNeutralWords {
            #expect(!text.contains(word), "文案「\(text)」包含禁用词「\(word)」")
        }
    }

    private static func assertPositionPresetDirectionCases(
        sanitizer: DisplayTextSanitizer,
        isBuy: Bool,
        baseline: DisplayTextSanitizer
    ) {
        let isNeutral = sanitizer.usesNeutralTerms
        let defaultRatios = TradePositionPresetsConfig.default.presets
        let defaultLabels = defaultRatios.map {
            sanitizer.positionPresetLabel($0, isBuy: isBuy, usesDefaultFractionLabels: true)
        }
        let expectedDefault = isNeutral
            ? ["1/5", "2/5", "3/5", "4/5", isBuy ? "满配" : "归零"]
            : ["1/5", "2/5", "3/5", "4/5", isBuy ? "全仓" : "清仓"]
        #expect(defaultLabels == expectedDefault)

        let customFullRatio = sanitizer.positionPresetLabel(
            .ratio(1.0), isBuy: isBuy, usesDefaultFractionLabels: false
        )
        let expectedFull = isNeutral ? (isBuy ? "满配" : "归零") : (isBuy ? "全仓" : "清仓")
        #expect(customFullRatio == expectedFull)

        let hint = sanitizer.positionPresetZeroFillHint(isBuy: isBuy)
        #expect(!hint.isEmpty)
        #expect(hint.contains("100"))
        if !isNeutral {
            #expect(hint == baseline.positionPresetZeroFillHint(isBuy: isBuy))
        }

        var generated = defaultLabels + [customFullRatio, hint]
        for (preset, rawExpected, neutralExpected) in customPositionPresetSamples {
            let actual = sanitizer.positionPresetLabel(
                preset, isBuy: isBuy, usesDefaultFractionLabels: false
            )
            #expect(actual == (isNeutral ? neutralExpected : rawExpected))
            generated.append(actual)
        }

        if isNeutral {
            for text in generated {
                assertCleanNeutralText(text, skin: sanitizer.skin)
            }
        }
    }

    private static func assertPositionPresetCases(
        skin: AppChartSkin,
        mode: CopySanitizationMode,
        baseline: DisplayTextSanitizer
    ) {
        let sanitizer = DisplayTextSanitizer(skin: skin, mode: mode)
        #expect(sanitizer.usesNeutralTerms == (skin != .normal && mode == .neutralTerms))
        assertPositionPresetDirectionCases(sanitizer: sanitizer, isBuy: true, baseline: baseline)
        assertPositionPresetDirectionCases(sanitizer: sanitizer, isBuy: false, baseline: baseline)
    }

    @Test("WP-A9 仓位快捷档标签与零股提示在 4 套皮肤 × 2 档脱敏模式下保持基线与中性词隔离")
    func positionPresetLabelsAndZeroFillHintAcrossAllSkinsAndModes() {
        let baseline = DisplayTextSanitizer(skin: .normal, mode: .colorsOnly)
        for skin in AppChartSkin.allCases {
            for mode in CopySanitizationMode.allCases {
                Self.assertPositionPresetCases(skin: skin, mode: mode, baseline: baseline)
            }
        }
    }

    @Test("WP-A9 仓位快捷档标签半入边界对齐模型规范化，且异常极值安全返回占位符")
    func positionPresetLabelCanonicalRoundingAndMalformedFallback() {
        let ratioBoundaryCases: [(raw: Double, expectedLabel: String, expectedPercent: Int)] = [
            (0.145, "15%", 15),
            (0.145.nextDown, "14%", 14),
            (0.285, "29%", 29),
            (0.285.nextDown, "28%", 28),
            (0.565, "57%", 57),
            (0.565.nextDown, "56%", 56),
            (0.575, "58%", 58),
            (0.575.nextDown, "57%", 57)
        ]
        let malformedPresets: [TradePositionPreset] = [
            .ratio(.greatestFiniteMagnitude),
            .ratio(-.greatestFiniteMagnitude),
            .ratio(.infinity),
            .ratio(.nan),
            .ratio(0),
            .ratio(1.5),
            .amount(.greatestFiniteMagnitude),
            .amount(-.infinity),
            .amount(.nan),
            .amount(99),
            .amount(100_000_001),
            .shares(-100),
            .shares(150),
            .shares(Int.max)
        ]

        let sanitizers = [
            DisplayTextSanitizer(skin: .normal, mode: .colorsOnly),
            DisplayTextSanitizer(skin: .biReport, mode: .neutralTerms)
        ]
        for sanitizer in sanitizers {
            for item in ratioBoundaryCases {
                let label = sanitizer.positionPresetLabel(
                    .ratio(item.raw), isBuy: true, usesDefaultFractionLabels: false
                )
                #expect(label == item.expectedLabel)
                let canonical = TradePositionPresetsConfig(presets: [.ratio(item.raw)]).normalized().presets
                #expect(canonical == [.ratio(Double(item.expectedPercent) / 100.0)])
            }
            for malformed in malformedPresets {
                #expect(sanitizer.positionPresetLabel(malformed, isBuy: true, usesDefaultFractionLabels: false) == "—")
            }
        }
    }

    @Test("R2-01：nil tier 与 nil quoted price 遵循盲测术语并展示 —（不泄 ¥）")
    func nilTierAndNilPriceRespectNeutralTerms() {
        let normal = DisplayTextSanitizer(skin: .normal, mode: .default)
        #expect(normal.topBarPositionText(tier: nil) == "仓位 —")
        #expect(normal.orderPriceLabel(nil) == "下单价 —")
        #expect(normal.portraitCurrentPrice(nil) == "现价 —")
        #expect(normal.compactCurrentPrice(nil) == "—")

        let neutral = DisplayTextSanitizer(skin: .biReport, mode: .neutralTerms)
        #expect(neutral.topBarPositionText(tier: nil) == "权重 —")
        #expect(neutral.orderPriceLabel(nil) == "参考价 —")
        #expect(neutral.portraitCurrentPrice(nil) == "当前 —")
        #expect(neutral.compactCurrentPrice(nil) == "—")
    }
}
