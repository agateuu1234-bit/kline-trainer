// Kline Trainer Swift Contracts — 结算页文案脱敏扩展
// WP-A3：保持类型体与单文件长度简洁，严格守卫 `.normal` 无 +/- 符号与基线逐字一致。

import Foundation

extension DisplayTextSanitizer {

    public var settlementHeaderTitle: String { usesNeutralTerms ? "周期汇总" : "本局结算" }
    public var settlementReplayBadgeText: String { usesNeutralTerms ? "再次采样练习" : "再次训练练习" }
    public var settlementBlindRevealBadgeText: String { usesNeutralTerms ? "盲测归档" : "盲测揭晓" }
    public var settlementReplayNoticeText: String {
        usesNeutralTerms
            ? "再次采样练习不修改首页累计值，也不计入历史汇总统计"
            : "再次训练练习不修改首页总资金，也不计入历史战绩统计"
    }
    public var settlementHeroRevealCaption: String {
        usesNeutralTerms ? "样本序列与起始区间已揭晓" : "本局标的与起始周期已揭晓"
    }
    public var settlementProfitAmountLabel: String { usesNeutralTerms ? "本组净偏数值" : "本局盈亏金额" }
    public var settlementReplayCapitalLabel: String { usesNeutralTerms ? "本组起始基准" : "本局起始资金" }
    public var settlementFinalCapitalLabel: String { usesNeutralTerms ? "汇总后累计值" : "结算后总资金" }
    public var settlementReturnRateCardTitle: String { usesNeutralTerms ? "总偏差率" : "总收益率" }
    public var settlementDrawdownCardTitle: String { usesNeutralTerms ? "最大回落" : "最大回撤" }
    public var settlementBuyCountCardTitle: String { usesNeutralTerms ? "增配次数" : "买入次数" }
    public var settlementSellCountCardTitle: String { usesNeutralTerms ? "减配次数" : "卖出次数" }
    public var settlementBuyCountSubtitle: String { usesNeutralTerms ? "增配操作触发次数" : "建仓 / 加仓成交笔数" }
    public var settlementSellCountSubtitle: String { usesNeutralTerms ? "包含期末归零处理" : "包含收盘强平结算" }
    public var settlementExecutionBasisTitle: String { usesNeutralTerms ? "本组执行口径" : "本局执行口径" }
    public var settlementProgressRowLabel: String { usesNeutralTerms ? "样本进度" : "推进进度" }
    public var settlementCommissionRowLabel: String { usesNeutralTerms ? "折算费率" : "适用佣金" }
    public var settlementMinCommissionExemptBadge: String { usesNeutralTerms ? "无下限" : "免 5" }
    public var settlementMinCommissionFloorBadge: String { usesNeutralTerms ? "最低 5.00" : "最低 5 元" }

    public func settlementCapitalLabel(isReplay: Bool) -> String {
        isReplay ? settlementReplayCapitalLabel : settlementFinalCapitalLabel
    }

    public func settlementUnsignedCurrency(_ decimalBody: String) -> String {
        usesNeutralTerms ? decimalBody : "¥ \(decimalBody)"
    }

    public func settlementProgressText(finalTick: Int) -> String {
        if usesNeutralTerms {
            return finalTick > 0 ? "共 \(finalTick) 项（已全部走完）" : "共 0 项"
        }
        return finalTick > 0 ? "共 \(finalTick) 根（已全部走完）" : "共 0 根"
    }

    public func settlementOutcomeLabel(isProfit: Bool?, isFlat: Bool) -> String {
        if isFlat {
            return usesNeutralTerms ? "持平状态" : "持平观望"
        }
        if isProfit == true {
            return usesNeutralTerms ? "正向偏移" : "本局盈利"
        }
        return usesNeutralTerms ? "负向偏移" : "本局亏损"
    }

    public func settlementReturnRateSubtitle(isProfit: Bool?, isFlat: Bool) -> String {
        if isFlat {
            return usesNeutralTerms ? "未产生净偏波动" : "未产生净收益波动"
        }
        if isProfit == true {
            return usesNeutralTerms ? "高于本组起始基准" : "跑赢本局起始资金"
        }
        return usesNeutralTerms ? "低于本组起始基准" : "低于本局起始资金"
    }
}
