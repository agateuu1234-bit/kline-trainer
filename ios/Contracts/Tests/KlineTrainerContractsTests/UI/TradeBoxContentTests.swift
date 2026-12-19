import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("TradeBoxContent")
struct TradeBoxContentTests {
    private let noMin = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false)

    @Test("buy: 可买上限 + 预估 + 标题红")
    func buy() {
        let c = TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0,
                                fees: noMin, qty: 2000)
        #expect(c.limitShares == 9900)                 // maxBuyable(100000,10)=9900
        #expect(c.limitLabel == "可买 9,900 股")
        #expect(c.estimateLabel == "预估 ¥ 20,002")    // totalCost 2000*10+2
        #expect(c.confirmLabel == "买入 2,000 股")
        #expect(c.confirmEnabled == true)
    }
    @Test("sell: 可卖=持仓 + 清仓奇数股")
    func sell() {
        let c = TradeBoxContent(action: .sell, price: 20, cash: 0, holding: 150,
                                fees: noMin, qty: 150)
        #expect(c.limitShares == 150)
        #expect(c.limitLabel == "可卖 150 股")
        #expect(c.confirmLabel == "卖出 150 股")
        #expect(c.confirmEnabled == true)               // 清仓放行奇数
    }
    @Test("R-plan-14-1：UI 与 engine 同源——净负卖出框禁用、预估占位")
    func sellNegativeProceedsDisabled() {
        let withMin = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        // 100 股 ×0.01=1，免5 → proceeds≈-4，cash=0 → quoteSell(cash:) 失败 → confirmEnabled false / 预估占位
        let c = TradeBoxContent(action: .sell, price: 0.01, cash: 0, holding: 100, fees: withMin, qty: 100)
        #expect(c.confirmEnabled == false)
        #expect(c.estimateLabel == "预估 —")
    }
    @Test("R-plan-14-1：极端价输出非有限 → 卖出框禁用（不格式化非有限）")
    func sellNonFiniteDisabled() {
        let c = TradeBoxContent(action: .sell, price: .greatestFiniteMagnitude, cash: 1e300,
                                holding: 1_000_000, fees: noMin, qty: 1_000_000)
        #expect(c.confirmEnabled == false)
        #expect(c.estimateLabel == "预估 —")
    }
    @Test("非整手买入 250 → effectiveShares 200，显示==提交，使能")
    func buyNonLotNormalizes() {
        let c = TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 250)
        #expect(c.effectiveShares == 200)
        #expect(c.confirmLabel == "买入 200 股")        // 显示=提交（不再 250 显示/200 提交）
        #expect(c.confirmEnabled == true)
    }
    @Test("部分卖非整手（holding 150 输 50）→ effectiveShares 0，禁用")
    func sellPartialOddDisabled() {
        let c = TradeBoxContent(action: .sell, price: 20, cash: 0, holding: 150, fees: noMin, qty: 50)
        #expect(c.effectiveShares == 0)                 // 50 lot-floor=0（非清仓，不放行奇数）
        #expect(c.confirmEnabled == false)
    }
    @Test("清仓 holding 150 输 150 → effectiveShares 150，放行，显示==提交")
    func sellClearOddEnabled() {
        let c = TradeBoxContent(action: .sell, price: 20, cash: 0, holding: 150, fees: noMin, qty: 150)
        #expect(c.effectiveShares == 150)               // 清仓例外
        #expect(c.confirmLabel == "卖出 150 股")
        #expect(c.confirmEnabled == true)
    }
    @Test("qty=0 / 超限 → effectiveShares 受限、确认禁用或 clamp")
    func disabledAndClamp() {
        #expect(TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0,
                                fees: noMin, qty: 0).confirmEnabled == false)
        // 超可买：effectiveShares clamp 到 limit(9900)，仍是合法可买量 → 使能且显示 clamp 后值
        let over = TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 100_000)
        #expect(over.effectiveShares == 9900)
        #expect(over.confirmLabel == "买入 9,900 股")
        #expect(over.confirmEnabled == true)
    }
    @Test("快捷档填入股数：买 1/5/全仓；卖 1/5/清仓")
    func tierFills() {
        let b = TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0)
        #expect(b.fillShares(.tier1) == 2000)
        #expect(b.fillShares(.tier5) == 9900)           // 全仓 = 可买上限
        let s = TradeBoxContent(action: .sell, price: 20, cash: 0, holding: 1000, fees: noMin, qty: 0)
        #expect(s.fillShares(.tier2) == 400)
        #expect(s.fillShares(.tier5) == 1000)           // 清仓
    }
    @Test("快捷标签：买末档=全仓 / 卖末档=清仓")
    func tierLabels() {
        #expect(TradeBoxContent(action: .buy, price: 10, cash: 1, holding: 0, fees: noMin, qty: 0)
                    .tierLabels == ["1/5","2/5","3/5","4/5","全仓"])
        #expect(TradeBoxContent(action: .sell, price: 10, cash: 0, holding: 1, fees: noMin, qty: 0)
                    .tierLabels.last == "清仓")
    }
    @Test("R-plan-21-1：boxIdentity 随 (panel,action,tick) 变化 → 同 panel/tick 切 action 必换身份(强制 @State 重置)")
    func boxIdentityDistinct() {
        let buy = TradeBoxContent.boxIdentity(panel: .lower, action: .buy, tick: 5)
        let sell = TradeBoxContent.boxIdentity(panel: .lower, action: .sell, tick: 5)  // 同 panel/tick、仅 action 不同
        #expect(buy != sell)                                                            // 关键：action 变 → 身份变
        #expect(buy != TradeBoxContent.boxIdentity(panel: .upper, action: .buy, tick: 5))   // panel 变
        #expect(buy != TradeBoxContent.boxIdentity(panel: .lower, action: .buy, tick: 6))   // tick 变
        #expect(buy == TradeBoxContent.boxIdentity(panel: .lower, action: .buy, tick: 5))   // 同请求 → 同身份(稳定)
    }
    @Test("R-plan-23-1：高费率快捷填入超 max-buyable → effectiveShares clamp 到 limit（显示==提交）")
    func fillExceedsLimitClamps() {
        let hi = FeeSnapshot(commissionRate: 0.3, minCommissionEnabled: false)
        let c = TradeBoxContent(action: .buy, price: 10, cash: 10_000, holding: 0, fees: hi, qty: 0)
        #expect(c.fillShares(.tier4) == 800)     // cash 基准 4/5（未含高佣金）= 800
        #expect(c.limitShares == 700)            // maxBuyable 含高佣金 = 700
        // 把 fill(800) 填进 qty → effectiveShares 必 clamp 到 limit(700) = 实际提交值（View setQty/确认同口径）
        let filled = TradeBoxContent(action: .buy, price: 10, cash: 10_000, holding: 0, fees: hi, qty: 800)
        #expect(filled.effectiveShares == 700)
        #expect(filled.confirmLabel == "买入 700 股")   // 显示==提交
    }

    @Test("WP-A9 默认位置配置保留原有 tierLabels 与 fillShares 行为")
    func defaultPositionPresetsPreserveLegacyBehavior() {
        let buy = TradeBoxContent(
            action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0,
            positionPresets: .default
        )
        #expect(buy.presetItems.map(\.label) == ["1/5", "2/5", "3/5", "4/5", "全仓"])
        #expect(buy.presetItems.map(\.shares) == [2000, 4000, 6000, 8000, 9900])
        #expect(Set(buy.presetItems.map(\.id)).count == 5)
        for (tier, item) in zip(PositionTier.allCases, buy.presetItems) {
            #expect(item.shares == buy.fillShares(tier))
            #expect(buy.fillShares(item.preset) == item.shares)
            #expect(buy.zeroFillHint(for: item) == nil)
        }

        let sell = TradeBoxContent(
            action: .sell, price: 20, cash: 0, holding: 150, fees: noMin, qty: 0,
            positionPresets: .default
        )
        #expect(sell.presetItems.map(\.label) == ["1/5", "2/5", "3/5", "4/5", "清仓"])
        #expect(sell.presetItems.map(\.shares) == [0, 0, 0, 100, 150])
        #expect(sell.fillShares(.ratio(1.0)) == 150)
    }

    @Test("WP-A9 自定义混合快捷档注入、高费率钳位与脱敏标签")
    func customPositionPresetsInjectionAndSanitization() {
        let custom = TradePositionPresetsConfig(presets: [
            .ratio(0.25), .amount(50_000), .shares(6_000), .ratio(1.0)
        ])
        let buy = TradeBoxContent(
            action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0,
            positionPresets: custom
        )
        #expect(buy != TradeBoxContent(action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0))
        #expect(buy.presetItems.map(\.label) == ["25%", "¥5万", "6,000股", "全仓"])
        #expect(buy.presetItems.map(\.shares) == [2500, 5000, 6000, 9900])
        #expect(buy.fillShares(.ratio(0.25)) == 2500)
        #expect(buy.fillShares(.amount(50_000)) == 5000)
        #expect(buy.fillShares(.shares(6_000)) == 6000)

        let hiFees = FeeSnapshot(commissionRate: 0.3, minCommissionEnabled: false)
        let clampedBuy = TradeBoxContent(
            action: .buy, price: 10, cash: 10_000, holding: 0, fees: hiFees, qty: 0,
            positionPresets: TradePositionPresetsConfig(presets: [.amount(5_000), .shares(2_000)])
        )
        #expect(clampedBuy.limitShares == 700)
        #expect(clampedBuy.presetItems.map(\.shares) == [500, 700])
        let confirmed = TradeBoxContent(
            action: .buy, price: 10, cash: 10_000, holding: 0, fees: hiFees,
            qty: clampedBuy.presetItems[1].shares,
            positionPresets: TradePositionPresetsConfig(presets: [.amount(5_000), .shares(2_000)])
        )
        #expect(confirmed.effectiveShares == 700)
        #expect(confirmed.confirmEnabled == true)

        let neutralSell = TradeBoxContent(
            action: .sell, price: 10, cash: 0, holding: 1_000, fees: noMin, qty: 0,
            chartSkin: .biReport, copySanitizationMode: .neutralTerms,
            positionPresets: custom
        )
        #expect(neutralSell.presetItems.map(\.label) == ["25%", "5万", "6,000份", "归零"])
        #expect(neutralSell.presetItems.map(\.shares) == [200, 1000, 1000, 1000])
    }

    @Test("WP-A9 5 个最长合法标签生成及脱敏对照")
    func fiveLongestPresetLabels() {
        let longFive = TradePositionPresetsConfig(presets: [
            .amount(99_999_999),
            .amount(99_999_998),
            .amount(99_999_997),
            .shares(10_000_000),
            .shares(9_999_900)
        ])
        let normal = TradeBoxContent(
            action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0,
            positionPresets: longFive
        )
        #expect(normal.presetItems.map(\.label) == [
            "¥99,999,999", "¥99,999,998", "¥99,999,997", "10,000,000股", "9,999,900股"
        ])
        #expect(Set(normal.presetItems.map(\.id)).count == 5)
        #expect(normal.presetItems.allSatisfy { $0.shares == 9900 })

        let neutral = TradeBoxContent(
            action: .buy, price: 10, cash: 100_000, holding: 0, fees: noMin, qty: 0,
            chartSkin: .grafana, copySanitizationMode: .neutralTerms,
            positionPresets: longFive
        )
        #expect(neutral.presetItems.map(\.label) == [
            "99,999,999", "99,999,998", "99,999,997", "10,000,000份", "9,999,900份"
        ])
    }

    @Test("WP-A9 可达买框零股提示触发、切换有效档清除与手动输入恢复")
    func reachableZeroFillHintAndManualRecovery() {
        let fourLongPlus100 = TradePositionPresetsConfig(presets: [
            .amount(99_999_999),
            .amount(99_999_998),
            .amount(99_999_997),
            .shares(10_000_000),
            .amount(100)
        ])
        let content = TradeBoxContent(
            action: .buy, price: 10, cash: 2_000, holding: 0, fees: noMin, qty: 0,
            positionPresets: fourLongPlus100
        )
        #expect(content.limitShares == 100)
        #expect(content.presetItems.map(\.label) == [
            "¥99,999,999", "¥99,999,998", "¥99,999,997", "10,000,000股", "¥100"
        ])

        let zeroItem = content.presetItems[4]
        #expect(zeroItem.shares == 0)
        #expect(content.fillShares(.amount(100)) == 0)
        let hint = content.zeroFillHint(for: zeroItem)
        #expect(hint != nil && !(hint?.isEmpty ?? true))

        let afterZeroFill = TradeBoxContent(
            action: .buy, price: 10, cash: 2_000, holding: 0, fees: noMin, qty: zeroItem.shares,
            positionPresets: fourLongPlus100
        )
        #expect(afterZeroFill.effectiveShares == 0)
        #expect(afterZeroFill.confirmEnabled == false)

        let validItem = content.presetItems[0]
        #expect(validItem.shares == 100)
        #expect(content.zeroFillHint(for: validItem) == nil)
        let afterSwitch = TradeBoxContent(
            action: .buy, price: 10, cash: 2_000, holding: 0, fees: noMin, qty: validItem.shares,
            positionPresets: fourLongPlus100
        )
        #expect(afterSwitch.effectiveShares == 100)
        #expect(afterSwitch.confirmEnabled == true)
        #expect(afterSwitch.confirmLabel == "买入 100 股")

        // 手动输入/步进 +100 从 0 恢复到可确认状态（不自动下单）
        let manualRecovery = TradeBoxContent(
            action: .buy, price: 10, cash: 2_000, holding: 0, fees: noMin, qty: 100,
            positionPresets: fourLongPlus100
        )
        #expect(manualRecovery.effectiveShares == 100)
        #expect(manualRecovery.confirmEnabled == true)
        #expect(manualRecovery.confirmLabel == "买入 100 股")
    }

    @Test("WP-A9 卖出零股提示与清仓切换恢复")
    func sellZeroFillHintAndClearRecovery() {
        let presets = TradePositionPresetsConfig(presets: [.amount(100), .ratio(1.0)])
        let sell = TradeBoxContent(
            action: .sell, price: 10, cash: 0, holding: 150, fees: noMin, qty: 0,
            positionPresets: presets
        )
        #expect(sell.presetItems[0].shares == 0)
        #expect(sell.zeroFillHint(for: sell.presetItems[0]) != nil)
        #expect(sell.presetItems[1].shares == 150)
        #expect(sell.zeroFillHint(for: sell.presetItems[1]) == nil)

        let recovered = TradeBoxContent(
            action: .sell, price: 10, cash: 0, holding: 150, fees: noMin, qty: sell.presetItems[1].shares,
            positionPresets: presets
        )
        #expect(recovered.effectiveShares == 150)
        #expect(recovered.confirmEnabled == true)
        #expect(recovered.confirmLabel == "卖出 150 股")
    }

    @Test("R2-01：估值不可用或非有限/负价时 TradeBoxContent 科学记数/占位报价并阻断预设填入与确认")
    func unavailableValuationAndInvalidPriceFailClosed() {
        let overflowSell = TradeBoxContent(
            action: .sell,
            price: 1e306,
            cash: 7_975.0,
            holding: 200,
            fees: noMin,
            qty: 200
        )
        #expect(overflowSell.formattedPrice == "1.00e+306")
        #expect(overflowSell.confirmEnabled == false)
        #expect(overflowSell.estimateLabel == "预估 —")
        #expect(overflowSell.presetItems.allSatisfy { $0.shares == 0 })

        let nanSell = TradeBoxContent(
            action: .sell,
            price: .nan,
            cash: 7_975.0,
            holding: 200,
            fees: noMin,
            qty: 200
        )
        #expect(nanSell.formattedPrice == nil)
        #expect(nanSell.confirmEnabled == false)
        #expect(nanSell.presetItems.allSatisfy { $0.shares == 0 })

        let negativeBuy = TradeBoxContent(
            action: .buy,
            price: -1.0,
            cash: 10_000.0,
            holding: 0,
            fees: noMin,
            qty: 100
        )
        #expect(negativeBuy.formattedPrice == nil)
        #expect(negativeBuy.confirmEnabled == false)
        #expect(negativeBuy.presetItems.allSatisfy { $0.shares == 0 })
    }
}
