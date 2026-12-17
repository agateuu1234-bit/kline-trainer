// ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("SettingsPanelContent")
struct SettingsPanelContentTests {

    // commission 边界换算（spec modules L2009/L2013）
    @Test("commissionRate(fromUIInputTenThousandth:)：UI 1 → 0.0001")
    func uiToRate() {
        // ×1 平凡乘（乘 1.0 位等价）→ 精确 ==；非平凡乘用容差（per feedback_swift_local_toolchain_blindspot）
        #expect(SettingsPanelContent.commissionRate(fromUIInputTenThousandth: 1) == 0.0001)
        #expect(abs(SettingsPanelContent.commissionRate(fromUIInputTenThousandth: 7) - 0.0007) < 1e-12)
    }

    @Test("uiDisplayTenThousandth(fromCommissionRate:)：0.0001 → 1（容差，FP）")
    func rateToUI() {
        let v = SettingsPanelContent.uiDisplayTenThousandth(fromCommissionRate: 0.0001)
        #expect(abs(v - 1.0) < 1e-9)
    }

    @Test("formatCommissionUIInput：0.0001 → \"1.000\"（§6.4 精确 3 位）")
    func formatCommission() {
        #expect(SettingsPanelContent.formatCommissionUIInput(0.0001) == "1.000")
        #expect(SettingsPanelContent.formatCommissionUIInput(0.00125) == "12.500")
    }

    // commission 输入解析（§6.4 不能为空）
    @Test("parseCommissionUIInput：合法→stored 小数率；空/非法→nil")
    func parseCommission() {
        #expect(SettingsPanelContent.parseCommissionUIInput("1") == 0.0001)        // ×1 精确
        let p = SettingsPanelContent.parseCommissionUIInput("  2.5 ")              // ×2.5 容差
        #expect(p != nil && abs(p! - 0.00025) < 1e-12)
        #expect(SettingsPanelContent.parseCommissionUIInput("") == nil)
        #expect(SettingsPanelContent.parseCommissionUIInput("abc") == nil)
    }

    // 下载数量校验（§6.4 整数 1~20）
    @Test("validateDownloadCount：1~20 valid；边界/非整数/越界/空")
    func validateCount() {
        #expect(SettingsPanelContent.validateDownloadCount("1") == .valid(1))
        #expect(SettingsPanelContent.validateDownloadCount("20") == .valid(20))
        #expect(SettingsPanelContent.validateDownloadCount(" 5 ") == .valid(5))
        #expect(SettingsPanelContent.validateDownloadCount("0") == .outOfRange)
        #expect(SettingsPanelContent.validateDownloadCount("21") == .outOfRange)
        #expect(SettingsPanelContent.validateDownloadCount("3.5") == .notInteger)
        #expect(SettingsPanelContent.validateDownloadCount("") == .empty)
    }

    // displayMode label
    @Test("displayModeLabel：三态中文")
    func displayLabels() {
        #expect(SettingsPanelContent.displayModeLabel(.light) == "白天模式")
        #expect(SettingsPanelContent.displayModeLabel(.dark) == "夜间模式")
        #expect(SettingsPanelContent.displayModeLabel(.system) == "跟随系统")
    }

    // 自定义初始资金（万元）：合法边界、小数分位舍入
    @Test("validateInitialCapitalWan：边界与小数舍入")
    func validateInitialCapitalValidAndRounding() {
        #expect(SettingsPanelContent.validateInitialCapitalWan("1") == .valid(10_000))
        #expect(SettingsPanelContent.validateInitialCapitalWan("100") == .valid(1_000_000))
        #expect(SettingsPanelContent.validateInitialCapitalWan("10000") == .valid(100_000_000))
        #expect(SettingsPanelContent.validateInitialCapitalWan(" 10.5 ") == .valid(105_000))
        #expect(SettingsPanelContent.validateInitialCapitalWan("10.07") == .valid(100_700))
    }

    // 自定义初始资金（万元）：空 / 非数字 / hex / 科学计数 / 越界
    @Test("validateInitialCapitalWan：空、非数字、十六进制、科学计数及越界拒绝")
    func validateInitialCapitalInvalidAndOutOfRange() {
        #expect(SettingsPanelContent.validateInitialCapitalWan("") == .empty)
        #expect(SettingsPanelContent.validateInitialCapitalWan("   \n") == .empty)
        for badNum in ["abc", "NaN", "Infinity", "-Infinity", "0x10", "1e2"] {
            #expect(SettingsPanelContent.validateInitialCapitalWan(badNum) == .notNumber)
        }
        for badRange in ["-5", "0", "0.99", "10000.01"] {
            #expect(SettingsPanelContent.validateInitialCapitalWan(badRange) == .outOfRange)
        }
    }

    @Test("formatInitialCapitalWan：元转万元格式化与往返对齐")
    func formatInitialCapitalWanRoundTrip() {
        #expect(SettingsPanelContent.formatInitialCapitalWan(1_000_000) == "100")
        #expect(SettingsPanelContent.formatInitialCapitalWan(105_000) == "10.5")
        #expect(SettingsPanelContent.formatInitialCapitalWan(100_700) == "10.07")
        #expect(SettingsPanelContent.formatInitialCapitalWan(10_000) == "1")
        #expect(SettingsPanelContent.formatInitialCapitalWan(-1) == "0")
        #expect(SettingsPanelContent.formatInitialCapitalWan(.nan) == "0")
    }

    @Test("formatCapitalYuan 与 initialCapitalButtonLabel")
    func formatCapitalYuanAndButtonLabel() {
        #expect(SettingsPanelContent.formatCapitalYuan(1_000_000) == "¥1,000,000")
        #expect(SettingsPanelContent.formatCapitalYuan(500_000) == "¥500,000")
        #expect(SettingsPanelContent.formatCapitalYuan(105_500) == "¥105,500")
        #expect(SettingsPanelContent.initialCapitalButtonLabel(1_000_000) == "初始资金：100 万元")
    }

    @Test("initialCapitalErrorMessage：三态错误文案与合法 nil")
    func initialCapitalErrorMessageCases() {
        #expect(SettingsPanelContent.initialCapitalErrorMessage(.valid(10_000)) == nil)
        #expect(SettingsPanelContent.initialCapitalErrorMessage(.empty)?.contains("请输入") == true)
        #expect(SettingsPanelContent.initialCapitalErrorMessage(.notNumber)?.contains("有效数字") == true)
        #expect(SettingsPanelContent.initialCapitalErrorMessage(.outOfRange)?.contains("1~10000") == true)
    }

    // MARK: - CommissionPreview（§4.6(2) 实时佣金试算）

    @Test("makeCommissionPreview：万1 + 收最低5元 + 1万委托触发最低5元")
    func commissionPreviewTriggersMinimumFiveYuan() {
        let preview = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "1",
            fallbackRate: 0.00025,
            minCommissionEnabled: true,
            sampleOrderAmount: 10_000
        )
        #expect(preview.sampleOrderAmount == 10_000)
        #expect(abs(preview.effectiveRateTenThousandth - 1.0) < 1e-9)
        #expect(preview.estimatedFeeText == "¥5.00")
        #expect(preview.isMinimumTriggered == true)
        #expect(preview.ruleHintText == "（已触发最低 5 元限制）")
    }

    @Test("makeCommissionPreview：万1 + 免5 按实际比例收取")
    func commissionPreviewWaivesMinimumFiveYuan() {
        let preview = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "1.000",
            fallbackRate: 0.00025,
            minCommissionEnabled: false,
            sampleOrderAmount: 10_000
        )
        #expect(abs(preview.effectiveRateTenThousandth - 1.0) < 1e-9)
        #expect(preview.estimatedFeeText == "¥1.00")
        #expect(preview.isMinimumTriggered == false)
        #expect(preview.ruleHintText == "（免 5 生效，按实际比例收取）")
    }

    @Test("makeCommissionPreview：万6 + 收最低5元 超过5元起收线")
    func commissionPreviewAboveMinimumFiveYuan() {
        let preview = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "6",
            fallbackRate: 0.0001,
            minCommissionEnabled: true,
            sampleOrderAmount: 10_000
        )
        #expect(abs(preview.effectiveRateTenThousandth - 6.0) < 1e-9)
        #expect(preview.estimatedFeeText == "¥6.00")
        #expect(preview.isMinimumTriggered == false)
        #expect(preview.ruleHintText == "（已超过 5 元起收线）")
    }

    @Test("makeCommissionPreview：万5 恰好等于5元不触发最低限制")
    func commissionPreviewExactFiveYuanBoundary() {
        let preview = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "5",
            fallbackRate: 0.0001,
            minCommissionEnabled: true,
            sampleOrderAmount: 10_000
        )
        #expect(preview.estimatedFeeText == "¥5.00")
        #expect(preview.isMinimumTriggered == false)
        #expect(preview.ruleHintText == "（已超过 5 元起收线）")
    }

    @Test("makeCommissionPreview：零费率与非法输入回退 fallbackRate / 0")
    func commissionPreviewZeroAndInvalidFallback() {
        let zeroWaived = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "0",
            fallbackRate: 0.00025,
            minCommissionEnabled: false,
            sampleOrderAmount: 10_000
        )
        #expect(zeroWaived.estimatedFeeText == "¥0.00")
        #expect(zeroWaived.isMinimumTriggered == false)

        let invalidUsesFallback = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "abc",
            fallbackRate: 0.00025,
            minCommissionEnabled: false,
            sampleOrderAmount: 10_000
        )
        #expect(abs(invalidUsesFallback.effectiveRateTenThousandth - 2.5) < 1e-9)
        #expect(invalidUsesFallback.estimatedFeeText == "¥2.50")

        let invalidBothFallbackZero = SettingsPanelContent.makeCommissionPreview(
            rateTenThousandthInput: "Infinity",
            fallbackRate: -0.001,
            minCommissionEnabled: true,
            sampleOrderAmount: 10_000
        )
        #expect(invalidBothFallbackZero.effectiveRateTenThousandth == 0)
        #expect(invalidBothFallbackZero.estimatedFeeText == "¥5.00")
        #expect(invalidBothFallbackZero.isMinimumTriggered == true)
    }
}

@Suite("SettingsPanelContent 重置资金文案（RFC-A R-plan-7-2：非破坏性）")
struct SettingsPanelContentResetCopyTests {
    // --- 正向：含「保留」「¥1,000,000」及自定义初始资金动态文案 ---

    @Test("按钮文案含保留记录 + 动态资金额度")
    func resetButtonContainsRetainAndCapital() {
        let defLabel = SettingsPanelContent.resetButtonLabel(forInitialCapital: 1_000_000)
        #expect(defLabel.contains("保留"))
        #expect(defLabel.contains("1,000,000"))

        let customLabel = SettingsPanelContent.resetButtonLabel(forInitialCapital: 500_000)
        #expect(customLabel.contains("保留"))
        #expect(customLabel.contains("500,000"))
    }

    @Test("确认标题含重置资金（非破坏性措辞）")
    func resetConfirmTitleContainsReset() {
        #expect(SettingsPanelContent.resetConfirmTitle.contains("重置资金"))
    }

    @Test("确认消息含保留记录 + 动态资金额度")
    func resetConfirmMessageContainsRetainAndCapital() {
        let defMsg = SettingsPanelContent.resetConfirmMessage(forInitialCapital: 1_000_000)
        #expect(defMsg.contains("保留"))
        #expect(defMsg.contains("1,000,000"))

        let customMsg = SettingsPanelContent.resetConfirmMessage(forInitialCapital: 105_000)
        #expect(customMsg.contains("保留"))
        #expect(customMsg.contains("105,000"))
        #expect(SettingsPanelContent.initialCapitalEditorMessage.contains("保留"))
    }

    // --- 负向：不含旧的破坏性措辞 ---

    @Test("四串均不含「删除全部」（旧破坏性文案）")
    func noDeleteAll() {
        #expect(!SettingsPanelContent.resetButtonLabel(forInitialCapital: 1_000_000).contains("删除全部"))
        #expect(!SettingsPanelContent.resetConfirmTitle.contains("删除全部"))
        #expect(!SettingsPanelContent.resetConfirmMessage(forInitialCapital: 1_000_000).contains("删除全部"))
        #expect(!SettingsPanelContent.initialCapitalEditorMessage.contains("删除全部"))
    }

    @Test("四串均不含「清空记录」（旧破坏性文案）")
    func noClearRecords() {
        #expect(!SettingsPanelContent.resetButtonLabel(forInitialCapital: 1_000_000).contains("清空记录"))
        #expect(!SettingsPanelContent.resetConfirmTitle.contains("清空记录"))
        #expect(!SettingsPanelContent.resetConfirmMessage(forInitialCapital: 1_000_000).contains("清空记录"))
        #expect(!SettingsPanelContent.initialCapitalEditorMessage.contains("清空记录"))
    }

    @Test("四串均不含「不可撤销」（旧破坏性文案）")
    func noIrreversible() {
        #expect(!SettingsPanelContent.resetButtonLabel(forInitialCapital: 1_000_000).contains("不可撤销"))
        #expect(!SettingsPanelContent.resetConfirmTitle.contains("不可撤销"))
        #expect(!SettingsPanelContent.resetConfirmMessage(forInitialCapital: 1_000_000).contains("不可撤销"))
        #expect(!SettingsPanelContent.initialCapitalEditorMessage.contains("不可撤销"))
    }
}

@Suite("SettingsPanelContent 仓位快捷档")
struct SettingsPanelContentPositionPresetsTests {

    @Test("positionPresetsSummary：默认显示默认 5 档，自定义显示自定义 N 档")
    func positionPresetsSummaryLabels() {
        #expect(SettingsPanelContent.positionPresetsSummary(for: .default) == "默认 5 档")

        let unnormalizedDefault = TradePositionPresetsConfig(presets: [
            .ratio(0.2), .ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)
        ])
        #expect(SettingsPanelContent.positionPresetsSummary(for: unnormalizedDefault) == "默认 5 档")

        let oneCustom = TradePositionPresetsConfig(presets: [.ratio(0.25)])
        #expect(SettingsPanelContent.positionPresetsSummary(for: oneCustom) == "自定义 1 档")

        let threeCustom = TradePositionPresetsConfig(presets: [
            .ratio(0.25), .amount(50_000), .shares(500)
        ])
        #expect(SettingsPanelContent.positionPresetsSummary(for: threeCustom) == "自定义 3 档")

        let fiveCustom = TradePositionPresetsConfig(presets: [
            .ratio(0.1), .ratio(0.25), .amount(20_000), .shares(1_000), .ratio(1.0)
        ])
        #expect(SettingsPanelContent.positionPresetsSummary(for: fiveCustom) == "自定义 5 档")
    }

    @Test("validatePositionPresetInput：比例 1...100 整数校验并拒绝小数/越界/科学计数")
    func validateRatioPresetInput() {
        #expect(SettingsPanelContent.validatePositionPresetInput("1", kind: .ratio) == .valid(.ratio(0.01)))
        #expect(SettingsPanelContent.validatePositionPresetInput(" 25 ", kind: .ratio) == .valid(.ratio(0.25)))
        #expect(SettingsPanelContent.validatePositionPresetInput("100", kind: .ratio) == .valid(.ratio(1.0)))

        #expect(SettingsPanelContent.validatePositionPresetInput("", kind: .ratio) == .empty)
        #expect(SettingsPanelContent.validatePositionPresetInput("  \n", kind: .ratio) == .empty)

        for outOfRange in ["0", "-1", "101"] {
            let validation = SettingsPanelContent.validatePositionPresetInput(outOfRange, kind: .ratio)
            #expect(validation == .outOfRange)
            #expect(SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: .ratio) != nil)
        }
        for invalid in ["12.5", "25.0", "1e1", "0x10", "NaN", "Infinity", "abc", "25%"] {
            let validation = SettingsPanelContent.validatePositionPresetInput(invalid, kind: .ratio)
            #expect(validation == .invalidFormat)
            #expect(SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: .ratio) != nil)
        }
        #expect(SettingsPanelContent.positionPresetInputErrorMessage(.valid(.ratio(0.25)), kind: .ratio) == nil)
    }

    @Test("validatePositionPresetInput：金额 100...100_000_000 整数元校验并拒绝小数/越界/科学计数")
    func validateAmountPresetInput() {
        #expect(SettingsPanelContent.validatePositionPresetInput("100", kind: .amount) == .valid(.amount(100)))
        #expect(SettingsPanelContent.validatePositionPresetInput(" 50000 ", kind: .amount) == .valid(.amount(50_000)))
        #expect(SettingsPanelContent.validatePositionPresetInput("100000000", kind: .amount) == .valid(.amount(100_000_000)))

        #expect(SettingsPanelContent.validatePositionPresetInput("", kind: .amount) == .empty)

        for outOfRange in ["0", "99", "-100", "100000001"] {
            let validation = SettingsPanelContent.validatePositionPresetInput(outOfRange, kind: .amount)
            #expect(validation == .outOfRange)
            #expect(SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: .amount) != nil)
        }
        for invalid in ["100.5", "100.0", "1e4", "0x64", "NaN", "Infinity", "abc", "10,000"] {
            let validation = SettingsPanelContent.validatePositionPresetInput(invalid, kind: .amount)
            #expect(validation == .invalidFormat)
            #expect(SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: .amount) != nil)
        }
    }

    @Test("validatePositionPresetInput：股数 100...10_000_000 整手校验并拒绝非整手/小数/越界")
    func validateSharesPresetInput() {
        #expect(SettingsPanelContent.validatePositionPresetInput("100", kind: .shares) == .valid(.shares(100)))
        #expect(SettingsPanelContent.validatePositionPresetInput(" 500 ", kind: .shares) == .valid(.shares(500)))
        #expect(SettingsPanelContent.validatePositionPresetInput("10000000", kind: .shares) == .valid(.shares(10_000_000)))

        for nonLot in ["101", "150", "9999950"] {
            let validation = SettingsPanelContent.validatePositionPresetInput(nonLot, kind: .shares)
            #expect(validation == .nonLotShares)
            let msg = SettingsPanelContent.positionPresetInputErrorMessage(validation, kind: .shares)
            #expect(msg?.contains("100") == true)
        }
        for outOfRange in ["0", "99", "-100", "10000100"] {
            #expect(SettingsPanelContent.validatePositionPresetInput(outOfRange, kind: .shares) == .outOfRange)
        }
        for invalid in ["100.5", "1e2", "0x64", "abc"] {
            #expect(SettingsPanelContent.validatePositionPresetInput(invalid, kind: .shares) == .invalidFormat)
        }
    }

    @Test("formatPositionPresetInput 与 validatePositionPresetsDraft：文本回显与重复档位拦截")
    func formatAndValidateDraftDuplicates() {
        #expect(SettingsPanelContent.formatPositionPresetInput(.ratio(0.25)) == "25")
        #expect(SettingsPanelContent.formatPositionPresetInput(.ratio(1.0)) == "100")
        #expect(SettingsPanelContent.formatPositionPresetInput(.amount(50_000)) == "50000")
        #expect(SettingsPanelContent.formatPositionPresetInput(.shares(500)) == "500")

        #expect(SettingsPanelContent.validatePositionPresetsDraft([.ratio(0.25), .amount(50_000), .shares(500)]) == nil)
        #expect(SettingsPanelContent.validatePositionPresetsDraft([
            .ratio(0.25), .ratio(0.25)
        ]) == SettingsPanelContent.duplicatePositionPresetsErrorMessage)
        #expect(SettingsPanelContent.validatePositionPresetsDraft([
            .ratio(0.29), .ratio(0.29000000000000004)
        ]) == SettingsPanelContent.duplicatePositionPresetsErrorMessage)
        #expect(SettingsPanelContent.validatePositionPresetsDraft([]) != nil)
        #expect(SettingsPanelContent.validatePositionPresetsDraft([.shares(150)]) != nil)
    }

    @Test("formatPositionPresetInput：极值与非法预设安全回退不触发整数溢出陷阱")
    func formatPositionPresetInputMalformedAndExtremeSafeFallback() {
        let ratioMalformed: [TradePositionPreset] = [
            .ratio(.greatestFiniteMagnitude),
            .ratio(-.greatestFiniteMagnitude),
            .ratio(.infinity),
            .ratio(-.infinity),
            .ratio(.nan),
            .ratio(0),
            .ratio(1.5)
        ]
        for preset in ratioMalformed {
            #expect(SettingsPanelContent.formatPositionPresetInput(preset) == "20")
        }

        let amountMalformed: [TradePositionPreset] = [
            .amount(.greatestFiniteMagnitude),
            .amount(-.greatestFiniteMagnitude),
            .amount(.infinity),
            .amount(-.infinity),
            .amount(.nan),
            .amount(99),
            .amount(100_000_001)
        ]
        for preset in amountMalformed {
            #expect(SettingsPanelContent.formatPositionPresetInput(preset) == "100")
        }

        let sharesMalformed: [TradePositionPreset] = [
            .shares(-100),
            .shares(0),
            .shares(150),
            .shares(10_000_100),
            .shares(Int.max)
        ]
        for preset in sharesMalformed {
            #expect(SettingsPanelContent.formatPositionPresetInput(preset) == "100")
        }

        let mapped = TradePositionPresetsConfig(presets: [
            .ratio(.greatestFiniteMagnitude),
            .amount(.greatestFiniteMagnitude),
            .shares(Int.max)
        ]).presets.map(SettingsPanelContent.formatPositionPresetInput)
        #expect(mapped == ["20", "100", "100"])
    }

    @Test("formatPositionPresetInput：半入边界及次小值与模型规范化完全对齐")
    func formatPositionPresetInputHalfUpAndBelowMatchesModelCanonical() {
        let cases: [(raw: Double, expectedText: String, expectedPercent: Int)] = [
            (0.145, "15", 15),
            (0.145.nextDown, "14", 14),
            (0.285, "29", 29),
            (0.285.nextDown, "28", 28),
            (0.565, "57", 57),
            (0.565.nextDown, "56", 56),
            (0.575, "58", 58),
            (0.575.nextDown, "57", 57)
        ]
        for item in cases {
            #expect(SettingsPanelContent.formatPositionPresetInput(.ratio(item.raw)) == item.expectedText)
            let canonical = TradePositionPresetsConfig(presets: [.ratio(item.raw)]).normalized().presets
            #expect(canonical == [.ratio(Double(item.expectedPercent) / 100.0)])
        }
    }
}
