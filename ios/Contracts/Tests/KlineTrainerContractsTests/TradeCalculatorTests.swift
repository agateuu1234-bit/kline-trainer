import Testing
@testable import KlineTrainerContracts

// 公用容差断言：Double 字段比较用容差（佣金/印花税含 FP 误差，禁裸 ==）
private func approx(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool {
    abs(a - b) < tol
}

private let noMin = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false)
private let withMin = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

@Suite("TradeCalculator.forceCloseOnEnd")
struct TradeCalculatorForceCloseTests {

    @Test("happy: 全量清仓，佣金+印花税")
    func happy() {
        let q = TradeCalculator.forceCloseOnEnd(holding: 1000, averageCost: 15,
                                                price: 20, fees: noMin)
        #expect(q.shares == 1000)
        #expect(approx(q.notional, 20_000))
        #expect(approx(q.commission, 2.0))
        #expect(approx(q.stampDuty, 10.0))
        #expect(approx(q.proceeds, 19_988.0))           // 20000-2-10
    }

    @Test("奇数持仓全量清仓不取整")
    func oddLot() {
        let q = TradeCalculator.forceCloseOnEnd(holding: 1234, averageCost: 15,
                                                price: 10, fees: noMin)
        #expect(q.shares == 1234)
        #expect(approx(q.notional, 12_340))
    }

    @Test("holding=0: 全零报价（无交易无费用）")
    func zeroHolding() {
        let q = TradeCalculator.forceCloseOnEnd(holding: 0, averageCost: 0,
                                                price: 20, fees: withMin)
        #expect(q.shares == 0)
        #expect(approx(q.notional, 0))
        #expect(approx(q.commission, 0))                // 不触发 min5
        #expect(approx(q.stampDuty, 0))
        #expect(approx(q.proceeds, 0))
    }

    @Test("min commission: 清仓免5开启且佣金<5 计 5")
    func minCommission() {
        let q = TradeCalculator.forceCloseOnEnd(holding: 1000, averageCost: 15,
                                                price: 20, fees: withMin)
        #expect(approx(q.commission, 5.0))              // raw 2.0 < 5 -> 5
        #expect(approx(q.stampDuty, 10.0))              // 20000*0.0005
        #expect(approx(q.proceeds, 19_985.0))           // 20000-5-10
    }

    @Test("price<=0: 全零报价（无错误通道，守卫短路）")
    func invalidPrice() {
        let q = TradeCalculator.forceCloseOnEnd(holding: 1000, averageCost: 15,
                                                price: 0, fees: noMin)
        #expect(q.shares == 0)
        #expect(approx(q.notional, 0))
        #expect(approx(q.proceeds, 0))
    }

    @Test("holding<0: 全零报价（守卫短路）")
    func negativeHolding() {
        let q = TradeCalculator.forceCloseOnEnd(holding: -1, averageCost: 0,
                                                price: 20, fees: noMin)
        #expect(q.shares == 0)
        #expect(approx(q.proceeds, 0))
    }
}

@Suite("TradeCalculator.quoteBuy(shares:)")
struct TradeCalculatorBuySharesTests {
    @Test("happy: 整手买入，cost=notional+commission")
    func happy() {
        let r = TradeCalculator.quoteBuy(cash: 100_000, shares: 2000, price: 10, fees: noMin)
        guard case .success(let q) = r else { Issue.record("expected success, got \(r)"); return }
        #expect(q.shares == 2000)
        #expect(approx(q.notional, 20_000))
        #expect(approx(q.commission, 2.0))      // 20000*0.0001
        #expect(approx(q.totalCost, 20_002))
    }
    @Test("非整手 → invalidShareCount")
    func notLot() {
        #expect(TradeCalculator.quoteBuy(cash: 100_000, shares: 250, price: 10, fees: noMin)
                == .failure(.invalidShareCount))
    }
    @Test("0/负股 → invalidShareCount")
    func zeroShares() {
        #expect(TradeCalculator.quoteBuy(cash: 100_000, shares: 0, price: 10, fees: noMin)
                == .failure(.invalidShareCount))
    }
    @Test("现金不足 → insufficientCash")
    func cashShort() {
        // 1000 股 ×10 = 10000，+佣金 1 = 10001 > 10000
        #expect(TradeCalculator.quoteBuy(cash: 10_000, shares: 1000, price: 10, fees: noMin)
                == .failure(.insufficientCash))
    }
}

@Suite("TradeCalculator.quoteSell(shares:)")
struct TradeCalculatorSellSharesTests {
    @Test("happy: 部分整手卖")
    func happy() {
        let r = TradeCalculator.quoteSell(cash: 100_000, holding: 1000, shares: 400, price: 20, fees: noMin)
        guard case .success(let q) = r else { Issue.record("expected success, got \(r)"); return }
        #expect(q.shares == 400)
        #expect(approx(q.notional, 8_000))
        #expect(approx(q.commission, 0.8))      // 8000*0.0001
        #expect(approx(q.stampDuty, 4.0))       // 8000*0.0005
        #expect(approx(q.proceeds, 7_995.2))
    }
    @Test("D7 清仓: shares==holding 奇数股放行")
    func clearOddLot() {
        let r = TradeCalculator.quoteSell(cash: 100_000, holding: 150, shares: 150, price: 20, fees: noMin)
        guard case .success(let q) = r else { Issue.record("expected success, got \(r)"); return }
        #expect(q.shares == 150)
    }
    @Test("D7 部分卖非整手且≠holding → invalidShareCount")
    func partialOddLot() {
        #expect(TradeCalculator.quoteSell(cash: 100_000, holding: 150, shares: 50, price: 20, fees: noMin)
                == .failure(.invalidShareCount))
    }
    @Test("超持仓 → insufficientHolding")
    func overSell() {
        #expect(TradeCalculator.quoteSell(cash: 100_000, holding: 100, shares: 200, price: 20, fees: noMin)
                == .failure(.insufficientHolding))
    }
    @Test("R-plan-14-1：净现金<0（低价小手+免5、近零现金）→ insufficientHolding 之前先 insufficientCash")
    func negativeNetCash() {
        // 100 股 ×0.01 = notional 1；免5 commission=5；proceeds = 1-5-tiny ≈ -4.0005；cash=0 → newCash<0
        #expect(TradeCalculator.quoteSell(cash: 0, holding: 100, shares: 100, price: 0.01, fees: withMin)
                == .failure(.insufficientCash))
        // 现金够覆盖净损（cash=10）→ 放行
        if case .success = TradeCalculator.quoteSell(cash: 10, holding: 100, shares: 100, price: 0.01, fees: withMin) {}
        else { Issue.record("cash 够覆盖净损应放行") }
    }
    @Test("R-plan-14-1：极端价输出非有限 → invalidShareCount（不返非有限 quote）")
    func nonFiniteOutput() {
        #expect(TradeCalculator.quoteSell(cash: 1e300, holding: 1_000_000, shares: 1_000_000,
                                          price: .greatestFiniteMagnitude, fees: noMin)
                == .failure(.invalidShareCount))
    }
}

@Suite("TradeCalculator share helpers")
struct TradeCalculatorShareHelperTests {
    @Test("maxBuyableShares: fee-aware 上限（差1手 vs 恰好够）")
    func maxBuyable() {
        // cash=10_001, price=10, rate=0.0001：1000 股 notional=10000 commission=1 total=10001≤10001 ✓；
        // 1100 股 total=11001.1 > 10001 ✗ → 上限 1000
        #expect(TradeCalculator.maxBuyableShares(cash: 10_001, price: 10, fees: noMin) == 1000)
        // cash=10_000：1000 股 total=10001 > 10000 → 退到 900
        #expect(TradeCalculator.maxBuyableShares(cash: 10_000, price: 10, fees: noMin) == 900)
    }
    @Test("maxBuyableShares: 免5 下限触发")
    func maxBuyableMinComm() {
        // withMin：佣金下限 5。cash=1005, price=1：1000 股 notional=1000 commission=max(0.1,5)=5 total=1005≤1005 ✓
        #expect(TradeCalculator.maxBuyableShares(cash: 1_005, price: 1, fees: withMin) == 1000)
        // cash=1004：1000 股 total=1005>1004 → 900（notional900 comm5 total905≤1004）
        #expect(TradeCalculator.maxBuyableShares(cash: 1_004, price: 1, fees: withMin) == 900)
    }
    @Test("maxBuyableShares: 现金/价非法 → 0")
    func maxBuyableGuard() {
        #expect(TradeCalculator.maxBuyableShares(cash: 0, price: 10, fees: noMin) == 0)
        #expect(TradeCalculator.maxBuyableShares(cash: 100, price: 0, fees: noMin) == 0)
    }
    @Test("R-plan-6-1：负/近-1/非有限费率不 trap，返 0 / 失败")
    func badCommissionRateNoTrap() {
        let neg1 = FeeSnapshot(commissionRate: -1, minCommissionEnabled: false)      // (1+rate)=0 → 旧码除零 +inf → Int() trap
        let near = FeeSnapshot(commissionRate: -0.9999, minCommissionEnabled: false)  // 旧码巨大值超 Int 范围 → trap
        let inf  = FeeSnapshot(commissionRate: .infinity, minCommissionEnabled: false)
        // 守卫后：不崩，返 0
        #expect(TradeCalculator.maxBuyableShares(cash: 100_000, price: 10, fees: neg1) == 0)
        #expect(TradeCalculator.maxBuyableShares(cash: 100_000, price: 10, fees: near) == 0)
        #expect(TradeCalculator.maxBuyableShares(cash: 100_000, price: 10, fees: inf)  == 0)
        // quoteBuy/quoteSell 同样守卫 → .invalidShareCount（不崩）
        #expect(TradeCalculator.quoteBuy(cash: 100_000, shares: 1000, price: 10, fees: neg1) == .failure(.invalidShareCount))
        #expect(TradeCalculator.quoteSell(cash: 100_000, holding: 1000, shares: 100, price: 10, fees: neg1) == .failure(.invalidShareCount))
        // 正常正费率仍工作
        #expect(TradeCalculator.maxBuyableShares(cash: 10_001, price: 10, fees: noMin) == 1000)
    }
    @Test("R-plan-10-2：极小有限价（商溢出 > Int.max）不 trap，返 0")
    func tinyPriceNoTrap() {
        let tiny = Double.leastNonzeroMagnitude          // cash/tiny → +inf
        #expect(TradeCalculator.maxBuyableShares(cash: 100_000, price: tiny, fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000, price: tiny, tier: .tier1, fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000, price: tiny, tier: .tier5, fees: noMin) == 0)
        // 商超 Int.max 但有限（cash 大、price 极小但非最小）：1e308/1e-300 ≈ 1e608=inf → 0；用可控值
        #expect(TradeCalculator.maxBuyableShares(cash: 1e300, price: 1e-300, fees: noMin) == 0)
    }
    @Test("R-plan-15-1：tiny 有限价 + 免5 二分即时返回（不空转），边界正确")
    func tinyPriceMinCommissionPrompt() {
        let withMin = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let n = TradeCalculator.maxBuyableShares(cash: 1_000, price: 1e-9, fees: withMin)
        #expect(n > 0 && n % 100 == 0)
        // n 可行、n+100 不可行（证明二分取到精确最大手数，非近似；且必然瞬时返回=非空转）
        #expect(Double(n) * 1e-9 + 5 <= 1_000.0 + 1e-6)
        #expect(Double(n + 100) * 1e-9 + 5 > 1_000.0)
    }
    @Test("sharesForBuyTier: 1/5..4/5 = cash 基准 lot-floor；全仓 = maxBuyable")
    func buyTier() {
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000, price: 10, tier: .tier1, fees: noMin) == 2000)
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000, price: 10, tier: .tier4, fees: noMin) == 8000)
        // 全仓：cash=100_000 →maxBuyable=9900（10000 股 total=100010>100000）
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000, price: 10, tier: .tier5, fees: noMin) == 9900)
    }
    @Test("sharesForSellTier: 1/5..4/5 = holding 基准 lot-floor；清仓 = 全部（含奇数）")
    func sellTier() {
        #expect(TradeCalculator.sharesForSellTier(holding: 1000, tier: .tier2) == 400)
        #expect(TradeCalculator.sharesForSellTier(holding: 150, tier: .tier5) == 150)   // 清仓含奇数
        #expect(TradeCalculator.sharesForSellTier(holding: 0, tier: .tier5) == 0)
    }
    @Test("tierForFraction: round×5 clamp 1..5")
    func tierFrac() {
        #expect(TradeCalculator.tierForFraction(0.0) == .tier1)   // clamp 下限 1
        #expect(TradeCalculator.tierForFraction(0.2) == .tier1)
        #expect(TradeCalculator.tierForFraction(0.5) == .tier3)   // round(2.5)=2... 见实现：rounded() banker? 用 .toNearestOrAwayFromZero
        #expect(TradeCalculator.tierForFraction(1.0) == .tier5)
        #expect(TradeCalculator.tierForFraction(2.0) == .tier5)   // clamp 上限 5
    }
}

@Suite("TradeCalculator.sharesForBuyPreset")
struct TradeCalculatorBuyPresetTests {

    @Test("legacy default parity vs zero-tolerance custom distinction")
    func legacyVsZeroToleranceDistinction() {
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .ratio(0.2), fees: noMin)
                == TradeCalculator.sharesForBuyTier(cash: 100_000, price: 10, tier: .tier1, fees: noMin))
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .ratio(1.0), fees: noMin)
                == TradeCalculator.sharesForBuyTier(cash: 100_000, price: 10, tier: .tier5, fees: noMin))

        // 旧默认 sharesForBuyTier 用 robustFloor(1e-6 容差) 将 nextDown 进位到 2000；新 preset 严格零容差
        #expect(TradeCalculator.sharesForBuyTier(cash: 100_000.0.nextDown, price: 10, tier: .tier1, fees: noMin) == 2000)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000.0.nextDown, price: 10, preset: .ratio(0.2), fees: noMin) == 1900)
    }

    @Test("zero-tolerance boundaries and canonical decimal equivalence")
    func zeroToleranceAndCanonicalDecimal() {
        // 精确整手命中
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .ratio(0.01), fees: noMin) == 100)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .amount(1_000), fees: noMin) == 100)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .shares(100), fees: noMin) == 100)

        // 十进制等值不误截断
        #expect(TradeCalculator.sharesForBuyPreset(cash: 10_000, price: 2.9, preset: .ratio(0.29), fees: noMin) == 1000)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 10_000, price: 0.29, preset: .amount(290), fees: noMin) == 1000)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 10_000, price: 0.19, preset: .amount(190), fees: noMin) == 1000)

        // 严格零容差：true nextDown / 微差不超买
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000.0.nextDown, price: 10, preset: .ratio(0.01), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 99_999.9999, price: 10, preset: .ratio(0.01), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .amount(999), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10.0.nextUp, preset: .amount(1_000), fees: noMin) == 0)
    }

    @Test("maxBuyableShares clamping and min5 commission boundary with quoteBuy")
    func maxBuyableAndMinCommissionBoundary() {
        for preset in [TradePositionPreset.ratio(1.0), .amount(1_000), .shares(100), .shares(200)] {
            let shares = TradeCalculator.sharesForBuyPreset(cash: 1_005, price: 10, preset: preset, fees: withMin)
            #expect(shares == 100)
            guard case .success(let q) = TradeCalculator.quoteBuy(cash: 1_005, shares: shares, price: 10, fees: withMin) else {
                Issue.record("expected quoteBuy success at exact min5 boundary")
                continue
            }
            #expect(approx(q.commission, 5.0))
            #expect(approx(q.totalCost, 1_005.0))

            #expect(TradeCalculator.sharesForBuyPreset(cash: 1_004.99, price: 10, preset: preset, fees: withMin) == 0)
        }

        // 无免5时 1000 股含佣总成本 10_001 > 10_000，钳位至 900
        #expect(TradeCalculator.sharesForBuyPreset(cash: 10_000, price: 10, preset: .amount(10_000), fees: noMin) == 900)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 10_000, price: 10, preset: .shares(1_000), fees: noMin) == 900)
    }

    @Test("rejects invalid presets, invalid inputs, and extreme values without trapping")
    func invalidAndExtremeInputs() {
        let badPresets: [TradePositionPreset] = [
            .ratio(0), .ratio(-0.1), .ratio(1.2), .ratio(.nan), .ratio(.infinity),
            .amount(0), .amount(99), .amount(999.5), .amount(-100), .amount(100_000_001),
            .shares(50), .shares(150), .shares(-100)
        ]
        for preset in badPresets {
            #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: preset, fees: noMin) == 0)
        }

        #expect(TradeCalculator.sharesForBuyPreset(cash: 0, price: 10, preset: .ratio(0.5), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: -100, price: 10, preset: .amount(100), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: .nan, price: 10, preset: .ratio(0.5), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: .infinity, price: 10, preset: .shares(100), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 0, preset: .ratio(0.5), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: .nan, preset: .amount(1_000), fees: noMin) == 0)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: .infinity, preset: .shares(100), fees: noMin) == 0)

        let negRate = FeeSnapshot(commissionRate: -1, minCommissionEnabled: false)
        #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: 10, preset: .amount(1_000), fees: negRate) == 0)

        for preset in [TradePositionPreset.ratio(0.5), .amount(1_000), .shares(100)] {
            #expect(TradeCalculator.sharesForBuyPreset(cash: .greatestFiniteMagnitude, price: 10, preset: preset, fees: noMin) == 0)
            #expect(TradeCalculator.sharesForBuyPreset(cash: .greatestFiniteMagnitude, price: .greatestFiniteMagnitude / 1_000, preset: preset, fees: noMin) == 0)
            #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: .greatestFiniteMagnitude, preset: preset, fees: noMin) == 0)
            #expect(TradeCalculator.sharesForBuyPreset(cash: 100_000, price: .leastNonzeroMagnitude, preset: preset, fees: noMin) == 0)
            #expect(TradeCalculator.sharesForBuyPreset(cash: 1e300, price: 1e-300, preset: preset, fees: noMin) == 0)
            #expect(TradeCalculator.sharesForBuyPreset(cash: 1e-70, price: 1e-73, preset: preset, fees: noMin) == 0)
        }
    }
}

@Suite("TradeCalculator.sharesForSellPreset")
struct TradeCalculatorSellPresetTests {

    @Test("lot-floor, holding clamping, and D7 odd-lot clearance")
    func sellLotFloorAndOddLot() {
        #expect(TradeCalculator.sharesForSellPreset(holding: 1000, price: 10, preset: .ratio(0.4)) == 400)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1000, price: 10, preset: .ratio(0.25)) == 200)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1000, price: 10, preset: .amount(4_500)) == 400)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1000, price: 10, preset: .shares(300)) == 300)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1000, price: 10, preset: .shares(1_500)) == 1000)

        // D7 奇数持仓：足额清仓放行 150，差 1 元不整清仅卖 100
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .ratio(1.0)) == 150)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .shares(200)) == 150)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .amount(1_500)) == 150)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .amount(1_499)) == 100)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .ratio(0.99)) == 100)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .shares(100)) == 100)
    }

    @Test("zero-tolerance boundaries and canonical decimal equivalence")
    func sellZeroToleranceAndCanonicalDecimal() {
        #expect(TradeCalculator.sharesForSellPreset(holding: 10_000, price: 2.9, preset: .ratio(0.29)) == 2_900)
        #expect(TradeCalculator.sharesForSellPreset(holding: 10_000, price: 10, preset: .ratio(0.57)) == 5_700)
        #expect(TradeCalculator.sharesForSellPreset(holding: 10_000, price: 0.29, preset: .amount(290)) == 1_000)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1_000, price: 0.19, preset: .amount(190)) == 1_000)

        #expect(TradeCalculator.sharesForSellPreset(holding: 100, price: 10, preset: .amount(999)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 100, price: 10.0.nextUp, preset: .amount(1_000)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 1_000, price: 10, preset: .ratio(0.1)) == 100)
        #expect(TradeCalculator.sharesForSellPreset(holding: 999, price: 10, preset: .ratio(0.1)) == 0)
    }

    @Test("rejects invalid presets, invalid inputs, and extreme values without trapping")
    func sellInvalidAndExtremeInputs() {
        let badPresets: [TradePositionPreset] = [
            .ratio(0), .ratio(-0.1), .ratio(1.2), .ratio(.nan), .ratio(.infinity),
            .amount(0), .amount(99), .amount(999.5), .amount(-100), .amount(100_000_001),
            .shares(50), .shares(150), .shares(-100)
        ]
        for preset in badPresets {
            #expect(TradeCalculator.sharesForSellPreset(holding: 1_000, price: 10, preset: preset) == 0)
        }

        #expect(TradeCalculator.sharesForSellPreset(holding: 0, price: 10, preset: .ratio(1.0)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: -100, price: 10, preset: .shares(100)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: 0, preset: .ratio(1.0)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: .nan, preset: .ratio(1.0)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: .infinity, preset: .amount(1_000)) == 0)
        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: -.infinity, preset: .shares(100)) == 0)

        #expect(TradeCalculator.sharesForSellPreset(holding: 150, price: .greatestFiniteMagnitude, preset: .amount(1_000)) == 0)
        for preset in [TradePositionPreset.ratio(1.0), .shares(200)] {
            let s = TradeCalculator.sharesForSellPreset(holding: 150, price: .greatestFiniteMagnitude, preset: preset)
            #expect(s == 0 || s == 150)
        }
        for preset in [TradePositionPreset.ratio(1.0), .amount(1_000), .shares(200)] {
            let s = TradeCalculator.sharesForSellPreset(holding: 150, price: .leastNonzeroMagnitude, preset: preset)
            #expect(s == 0 || s == 150)
        }

        // 超安全域极端价（含 .ratio / .shares / .amount）统一提前返回 0
        for extremePrice in [Double.greatestFiniteMagnitude, .leastNonzeroMagnitude, 1e70, 1e-70] {
            for preset in [TradePositionPreset.ratio(0.5), .shares(100), .amount(1_000)] {
                #expect(TradeCalculator.sharesForSellPreset(holding: 350, price: extremePrice, preset: preset) == 0)
            }
        }
    }

    @Test("quoteSell integration: 0.05% stamp duty, min5 commission, and negative net cash guard")
    func quoteSellIntegration() {
        let partialShares = TradeCalculator.sharesForSellPreset(holding: 1_000, price: 20, preset: .ratio(0.4))
        #expect(partialShares == 400)
        guard case .success(let partialQuote) = TradeCalculator.quoteSell(
            cash: 10_000, holding: 1_000, shares: partialShares, price: 20, fees: noMin
        ) else {
            Issue.record("expected partial quoteSell success")
            return
        }
        #expect(approx(partialQuote.commission, 0.8))
        #expect(approx(partialQuote.stampDuty, 4.0))
        #expect(approx(partialQuote.proceeds, 7_995.2))

        let clearShares = TradeCalculator.sharesForSellPreset(holding: 150, price: 10, preset: .amount(1_500))
        #expect(clearShares == 150)
        guard case .success(let clearQuote) = TradeCalculator.quoteSell(
            cash: 100, holding: 150, shares: clearShares, price: 10, fees: withMin
        ) else {
            Issue.record("expected odd-lot clear quoteSell success")
            return
        }
        #expect(approx(clearQuote.commission, 5.0))
        #expect(approx(clearQuote.stampDuty, 0.75))
        #expect(approx(clearQuote.proceeds, 1_494.25))

        let pennyShares = TradeCalculator.sharesForSellPreset(holding: 100, price: 0.01, preset: .amount(100))
        #expect(pennyShares == 100)
        #expect(TradeCalculator.quoteSell(cash: 0, holding: 100, shares: pennyShares, price: 0.01, fees: withMin)
                == .failure(.insufficientCash))
        guard case .success = TradeCalculator.quoteSell(
            cash: 10, holding: 100, shares: pennyShares, price: 0.01, fees: withMin
        ) else {
            Issue.record("expected quoteSell success when cash covers min5 fee")
            return
        }
    }
}
