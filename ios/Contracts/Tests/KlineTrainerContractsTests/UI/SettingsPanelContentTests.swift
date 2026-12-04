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
