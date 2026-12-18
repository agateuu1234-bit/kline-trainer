// ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettlementContentTests.swift
// 平台无关：只 import Foundation（host swift test 直跑，不需 Catalyst）。

import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("SettlementContent host tests")
struct SettlementContentTests {

    // MARK: - Fixture helper

    private func makeRecord(
        id: Int64? = 1,
        totalCapital: Double = 1_000_000.00,
        profit: Double = 142_850.00,
        returnRate: Double = 0.1429,
        maxDrawdown: Double = -0.0462,
        buyCount: Int = 6,
        sellCount: Int = 5,
        finalTick: Int = 120
    ) -> TrainingRecord {
        TrainingRecord(
            id: id,
            trainingSetFilename: "fixture.sqlite",
            createdAt: 1_700_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2021,
            startMonth: 8,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: finalTick
        )
    }

    private func makePeriodRecord(startYear: Int, startMonth: Int) -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "fixture.sqlite",
            createdAt: 1_700_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: startYear,
            startMonth: startMonth,
            totalCapital: 1_142_850.00,
            profit: 142_850.00,
            returnRate: 0.1429,
            maxDrawdown: -0.0462,
            buyCount: 6,
            sellCount: 5,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 120
        )
    }

    private func makeFeeRecord(commissionRate: Double, minCommissionEnabled: Bool = true) -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "fixture.sqlite",
            createdAt: 1_700_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2021,
            startMonth: 8,
            totalCapital: 1_142_850.00,
            profit: 142_850.00,
            returnRate: 0.1429,
            maxDrawdown: -0.0462,
            buyCount: 6,
            sellCount: 5,
            feeSnapshot: FeeSnapshot(
                commissionRate: commissionRate,
                minCommissionEnabled: minCommissionEnabled
            ),
            finalTick: 120
        )
    }

    // MARK: - 盲测揭晓与周期

    @Test("盲测揭晓：拆分 stockName/stockCode 并保留全角括号兼容字段")
    func stockFieldsAndCompatFormat() {
        let c = SettlementContent(record: makeRecord())
        #expect(c.stockName == "贵州茅台")
        #expect(c.stockCode == "600519")
        #expect(c.stock == "贵州茅台（600519）")
    }

    @Test("起始年月：单数月零填充、两位月不补零并带'起'后缀")
    func startMonthFormattingAndZeroPadding() {
        let aug = SettlementContent(record: makePeriodRecord(startYear: 2021, startMonth: 8))
        let dec = SettlementContent(record: makePeriodRecord(startYear: 2024, startMonth: 12))
        #expect(aug.startMonth == "2021年08月 起")
        #expect(dec.startMonth == "2024年12月 起")
    }

    // MARK: - 无符号金额、收益率与红涨绿跌方向

    @Test("盈利场景：无正负号金额与百分比、profit 方向与文案")
    func profitUnsignedFormattingAndDirection() {
        let c = SettlementContent(record: makeRecord(
            totalCapital: 1_000_000.00,
            profit: 142_850.00,
            returnRate: 0.1429
        ))
        #expect(c.profitDirection == .profit)
        #expect(c.profitAmount == "¥ 142,850.00")
        #expect(c.outcomeText == "本局盈利")
        #expect(c.returnRate == "14.29%")
        #expect(c.returnRateDirection == .profit)
        #expect(c.returnRateSubtitle == "跑赢本局起始资金")
        #expect(c.totalCapital == "¥ 1,142,850.00")
    }

    @Test("亏损场景：无正负号金额与百分比、loss 方向与文案")
    func lossUnsignedFormattingAndDirection() {
        let c = SettlementContent(record: makeRecord(
            totalCapital: 1_000_000.00,
            profit: -68_420.50,
            returnRate: -0.0684
        ))
        #expect(c.profitDirection == .loss)
        #expect(c.profitAmount == "¥ 68,420.50")
        #expect(c.outcomeText == "本局亏损")
        #expect(c.returnRate == "6.84%")
        #expect(c.returnRateDirection == .loss)
        #expect(c.returnRateSubtitle == "低于本局起始资金")
        #expect(c.totalCapital == "¥ 931,579.50")
    }

    @Test("持平场景：零盈亏归一化为 flat 方向与中性文案")
    func flatZeroFormattingAndDirection() {
        let c = SettlementContent(record: makeRecord(
            totalCapital: 1_000_000.00,
            profit: 0.0,
            returnRate: 0.0,
            maxDrawdown: 0.0
        ))
        #expect(c.profitDirection == .flat)
        #expect(c.profitAmount == "¥ 0.00")
        #expect(c.outcomeText == "持平观望")
        #expect(c.returnRate == "0.00%")
        #expect(c.returnRateDirection == .flat)
        #expect(c.returnRateSubtitle == "未产生净收益波动")
        #expect(c.totalCapital == "¥ 1,000,000.00")
    }

    @Test("signed zero (-0.0) 与舍入归零的极小负正数统一归一为 flat")
    func signedZeroAndTinyRoundingToZeroNormalizedToFlat() {
        for tiny in [-0.0, 0.0, -1e-9, 1e-9, -0.001, 0.001] {
            let c = SettlementContent(record: makeRecord(
                profit: tiny,
                returnRate: tiny / 100.0,
                maxDrawdown: tiny / 100.0
            ))
            #expect(c.profitAmount == "¥ 0.00")
            #expect(c.profitDirection == .flat)
            #expect(c.returnRate == "0.00%")
            #expect(c.returnRateDirection == .flat)
            #expect(c.maxDrawdown == "0.00%")
            #expect(c.drawdownRiskLevel == .low)
            #expect(c.drawdownBarProgress == 0.0)
        }
    }

    @Test("最小非零金额与百分比保留 profit/loss 方向")
    func minimalNonZeroPreservesDirection() {
        let pos = SettlementContent(record: makeRecord(profit: 0.01, returnRate: 0.0001))
        let neg = SettlementContent(record: makeRecord(profit: -0.01, returnRate: -0.0001))
        #expect(pos.profitAmount == "¥ 0.01")
        #expect(pos.profitDirection == .profit)
        #expect(pos.returnRate == "0.01%")
        #expect(pos.returnRateDirection == .profit)

        #expect(neg.profitAmount == "¥ 0.01")
        #expect(neg.profitDirection == .loss)
        #expect(neg.returnRate == "0.01%")
        #expect(neg.returnRateDirection == .loss)
    }

    @Test("非有限值（NaN / +Inf / -Inf）安全展示为 — 与中性状态")
    func nonFiniteInputsHandledSafely() {
        for bad in [Double.nan, .infinity, -.infinity] {
            let c = SettlementContent(record: makeRecord(
                totalCapital: bad,
                profit: bad,
                returnRate: bad,
                maxDrawdown: bad
            ))
            #expect(c.profitAmount == "—")
            #expect(c.profitDirection == .flat)
            #expect(c.returnRate == "—")
            #expect(c.returnRateDirection == .flat)
            #expect(c.totalCapital == "—")
            #expect(c.maxDrawdown == "—")
            #expect(c.drawdownRiskLevel == .low)
            #expect(c.drawdownBarProgress == 0.0)
        }
    }

    @Test("所有数值输出均不包含 + 或 - 正负号")
    func noPlusOrMinusSignsOnNumericOutputs() {
        let samples = [
            makeRecord(totalCapital: 1_142_850.00, profit: 142_850.00, returnRate: 0.1429, maxDrawdown: -0.0462),
            makeRecord(totalCapital: 931_579.50, profit: -68_420.50, returnRate: -0.0684, maxDrawdown: -0.1185),
            makeRecord(totalCapital: 1_000_000.00, profit: -0.0, returnRate: -0.0, maxDrawdown: -0.0)
        ]
        for record in samples {
            let c = SettlementContent(record: record)
            for text in [c.profitAmount, c.returnRate, c.maxDrawdown, c.totalCapital] {
                #expect(!text.contains("+"))
                #expect(!text.contains("-"))
            }
        }
    }

    // MARK: - 最大回撤与风险档位

    @Test("最大回撤 0% 映射为 low 风险档位与 0 进度")
    func maxDrawdownZeroIsLowRisk() {
        for dd in [0.0, -0.0, -1e-9] {
            let c = SettlementContent(record: makeRecord(maxDrawdown: dd))
            #expect(c.maxDrawdown == "0.00%")
            #expect(c.drawdownRiskLevel == .low)
            #expect(c.drawdownBarProgress == 0.0)
        }
    }

    @Test("最大回撤常规与 >=10% 高回撤边界分档准确（含舍入到 10.00% 边界）")
    func maxDrawdownNormalAndHighBoundary() {
        let normal = SettlementContent(record: makeRecord(maxDrawdown: -0.0462))
        #expect(normal.maxDrawdown == "4.62%")
        #expect(normal.drawdownRiskLevel == .normal)
        #expect(abs(normal.drawdownBarProgress - 0.2079) < 1e-6)

        let justBelow = SettlementContent(record: makeRecord(maxDrawdown: -0.0999))
        #expect(justBelow.maxDrawdown == "9.99%")
        #expect(justBelow.drawdownRiskLevel == .normal)

        let roundedToTen = SettlementContent(record: makeRecord(maxDrawdown: -0.09996))
        #expect(roundedToTen.maxDrawdown == "10.00%")
        #expect(roundedToTen.drawdownRiskLevel == .high)

        let boundary = SettlementContent(record: makeRecord(maxDrawdown: -0.10))
        #expect(boundary.maxDrawdown == "10.00%")
        #expect(boundary.drawdownRiskLevel == .high)

        let high = SettlementContent(record: makeRecord(maxDrawdown: -0.1185))
        #expect(high.maxDrawdown == "11.85%")
        #expect(high.drawdownRiskLevel == .high)
    }

    @Test("极大回撤进度条上限 clamp 至 1.0")
    func maxDrawdownClampedProgressAtExtremeValues() {
        for dd in [-0.50, -1.0] {
            let c = SettlementContent(record: makeRecord(maxDrawdown: dd))
            #expect(c.drawdownBarProgress == 1.0)
            #expect(c.drawdownRiskLevel == .high)
        }
    }

    // MARK: - Normal vs Replay 模式与资金标签语义

    @Test("Normal 模式（id != nil）：结算后总资金按 max(0, totalCapital + profit) 结算且防御非有限值")
    func normalModeUsesSettledCapitalLabel() {
        let c = SettlementContent(record: makeRecord(id: 42, totalCapital: 1_000_000.00, profit: 142_850.00))
        #expect(c.isReplay == false)
        #expect(c.modeBadgeText == "盲测揭晓")
        #expect(c.replayNoticeText == nil)
        #expect(c.capitalLabel == "结算后总资金")
        #expect(c.totalCapital == "¥ 1,142,850.00")

        let bankrupt = SettlementContent(record: makeRecord(id: 43, totalCapital: 10_000.00, profit: -12_000.00))
        #expect(bankrupt.totalCapital == "¥ 0.00")

        let badProfit = SettlementContent(record: makeRecord(id: 44, totalCapital: 1_000_000.00, profit: .nan))
        #expect(badProfit.totalCapital == "—")
    }

    @Test("Replay 模式（id == nil）：再次训练练习、提示横幅、保留本局起始资金标签")
    func replayModeUsesStartingCapitalLabelAndNotice() {
        let c = SettlementContent(record: makeRecord(id: nil, totalCapital: 1_000_000.00, profit: 95_240.00))
        #expect(c.isReplay == true)
        #expect(c.modeBadgeText == "再次训练练习")
        #expect(c.replayNoticeText == "再次训练练习不修改首页总资金，也不计入历史战绩统计")
        #expect(c.capitalLabel == "本局起始资金")
        #expect(c.totalCapital == "¥ 1,000,000.00")
    }

    // MARK: - 买卖次数、推进进度与佣金

    @Test("买卖次数格式化与副标题")
    func tradeCountsAndSubtitles() {
        let active = SettlementContent(record: makeRecord(buyCount: 6, sellCount: 5))
        #expect(active.buyCount == "6 次")
        #expect(active.sellCount == "5 次")
        #expect(active.buyCountSubtitle == "建仓 / 加仓成交笔数")
        #expect(active.sellCountSubtitle == "包含收盘强平结算")

        let idle = SettlementContent(record: makeRecord(buyCount: 0, sellCount: 0))
        #expect(idle.buyCount == "0 次")
        #expect(idle.sellCount == "0 次")
    }

    @Test("推进进度：正 tick 显示已全部走完，0 或负数安全回退为共 0 根")
    func progressTextNormalAndZeroOrNegativeTick() {
        #expect(SettlementContent(record: makeRecord(finalTick: 120)).progressText == "共 120 根（已全部走完）")
        #expect(SettlementContent(record: makeRecord(finalTick: 0)).progressText == "共 0 根")
        #expect(SettlementContent(record: makeRecord(finalTick: -5)).progressText == "共 0 根")
    }

    @Test("佣金费率与最低 5 元徽章格式化")
    func commissionStandardAndMinFiveBadge() {
        let c = SettlementContent(record: makeFeeRecord(commissionRate: 0.0001, minCommissionEnabled: true))
        #expect(c.commissionRateText == "万 1")
        #expect(c.minCommissionBadgeText == "最低 5 元")
        #expect(c.isMinCommissionExempt == false)
    }

    @Test("小数佣金（万 1.5 / 万 2.5 / 万 1.25 / 万 0）消除浮点尾差并显示免 5")
    func commissionFractionalRatesAvoidFloatTail() {
        let r15 = SettlementContent(record: makeFeeRecord(commissionRate: 0.00015, minCommissionEnabled: false))
        #expect(r15.commissionRateText == "万 1.5")
        #expect(r15.minCommissionBadgeText == "免 5")
        #expect(r15.isMinCommissionExempt == true)

        #expect(SettlementContent(record: makeFeeRecord(commissionRate: 0.00025)).commissionRateText == "万 2.5")
        #expect(SettlementContent(record: makeFeeRecord(commissionRate: 0.000125)).commissionRateText == "万 1.25")
        #expect(SettlementContent(record: makeFeeRecord(commissionRate: 0.0)).commissionRateText == "万 0")
        #expect(SettlementContent(record: makeFeeRecord(commissionRate: -0.0)).commissionRateText == "万 0")
    }

    @Test("损坏佣金（负数 / NaN / Inf）经 FeeSnapshot 清洗回退为万 1")
    func commissionCorruptRatesSanitizedToDefault() {
        for bad in [-0.001, Double.nan, .infinity] {
            let c = SettlementContent(record: makeFeeRecord(commissionRate: bad))
            #expect(c.commissionRateText == "万 1")
        }
    }

    // MARK: - 数值格式与值类型特性

    @Test("大额与整数资金保持 POSIX 千分位和 2 位小数")
    func capitalLargeAndIntegerFormatting() {
        let large = SettlementContent(record: makeRecord(totalCapital: 12_000_000.00, profit: 345_678.99))
        let integer = SettlementContent(record: makeRecord(totalCapital: 100_000, profit: 0))
        #expect(large.totalCapital == "¥ 12,345,678.99")
        #expect(integer.totalCapital == "¥ 100,000.00")
    }

    @Test("收益率舍入与 ULP 边界不泄漏多余小数位")
    func rateBoundaryAndUlpPrecision() {
        let half = SettlementContent(record: makeRecord(returnRate: 0.00501))
        #expect(half.returnRate.wholeMatch(of: #/^\d+\.\d{2}%$/#) != nil)
        #expect(half.returnRate == "0.50%")

        let ulp = SettlementContent(record: makeRecord(returnRate: 0.1))
        #expect(ulp.returnRate == "10.00%")
    }

    @Test("SettlementContent 是 Equatable / Sendable")
    func contentEquatableAndSendable() {
        let c1 = SettlementContent(record: makeRecord())
        let c2 = SettlementContent(record: makeRecord())
        #expect(c1 == c2)
        let _: any Sendable = c1
    }

    @Test("v1 精确台账半美分舍入一致性：10000 开局 + 158.905... 收益与结余同向 .halfUp 对齐为 ¥ 158.91 / ¥ 10,158.91")
    func v1HalfCentRoundingReconcilesWithOpeningCapital() throws {
        let opening = 10_000.0
        let buyNotional = 200.0 * 10.10
        let cashAfterBuy = opening - (buyNotional + 5.0)
        let sellNotional = 200.0 * 10.95
        let sellProceeds = sellNotional - 5.0 - sellNotional * 0.0005
        let closing = cashAfterBuy + sellProceeds
        let profit = closing - opening
        let rate = profit / opening

        // 原始存储代数必须严格精确不变
        #expect(closing - opening == profit)

        let v1Record = TrainingRecord(
            id: 1,
            trainingSetFilename: "fixture.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000,
            stockCode: "900001",
            stockName: "合成测试标",
            startYear: 2021,
            startMonth: 8,
            totalCapital: opening,
            profit: profit,
            returnRate: rate,
            maxDrawdown: -0.0187,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 120,
            closingCash: closing,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: 1, revision: 1)
        #expect(try v1Record.resolvedClosingCash() == closing)

        let content = SettlementContent(record: v1Record)
        #expect(content.profitAmount == "¥ 158.91")
        #expect(content.totalCapital == "¥ 10,158.91")
    }
}
