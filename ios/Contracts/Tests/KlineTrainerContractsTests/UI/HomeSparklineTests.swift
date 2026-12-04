// ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeSparklineTests.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.1.3
// 平台无关：只 import Foundation（host swift test 直跑）。

import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("HomeSparkline host tests")
struct HomeSparklineTests {

    private func makeRecord(
        id: Int64? = 1,
        createdAt: Int64 = 100,
        totalCapital: Double = 100_000,
        profit: Double = 0
    ) -> TrainingRecord {
        TrainingRecord(
            id: id, trainingSetFilename: "f.sqlite", createdAt: createdAt,
            stockCode: "600519", stockName: "贵州茅台", startYear: 2021, startMonth: 8,
            totalCapital: totalCapital, profit: profit, returnRate: 0, maxDrawdown: 0,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 100)
    }

    @Test("空列表与全非有限值返回空曲线与 zero 趋势")
    func emptyAndNonFinite() {
        let empty = HomeSparkline.build(from: [])
        #expect(empty.isEmpty == true)
        #expect(empty.isSinglePoint == false)
        #expect(empty.points.isEmpty)
        #expect(empty.trendSign == .zero)

        let invalid = HomeSparkline.build(from: [
            makeRecord(id: nil, createdAt: 10, totalCapital: 100_000, profit: 1_000),
            makeRecord(id: 1, createdAt: 20, totalCapital: .nan, profit: 1_000),
            makeRecord(id: 2, createdAt: 30, totalCapital: 100_000, profit: .infinity),
            makeRecord(id: 3, createdAt: 40, totalCapital: -.infinity, profit: -100)
        ])
        #expect(invalid.isEmpty == true)
        #expect(invalid.trendSign == .zero)

        let zeroLimit = HomeSparkline.build(from: [makeRecord(id: 1, profit: 500)], maxPoints: 0)
        #expect(zeroLimit.isEmpty == true)
        #expect(zeroLimit.trendSign == .zero)
    }

    @Test("单局盈利/亏损/持平画出起点到结算两点曲线")
    func singleRecordProducesTwoPoints() {
        let win = HomeSparkline.build(from: [makeRecord(id: 1, totalCapital: 100_000, profit: 5_000)])
        #expect(win.isEmpty == false)
        #expect(win.isSinglePoint == false)
        #expect(win.points.count == 2)
        #expect(win.points.map(\.x) == [0.0, 1.0])
        #expect(win.points.map(\.y) == [0.0, 1.0])
        #expect(win.trendSign == .positive)

        let loss = HomeSparkline.build(from: [makeRecord(id: 2, totalCapital: 100_000, profit: -5_000)])
        #expect(loss.points.count == 2)
        #expect(loss.points.map(\.x) == [0.0, 1.0])
        #expect(loss.points.map(\.y) == [1.0, 0.0])
        #expect(loss.trendSign == .negative)

        let flat = HomeSparkline.build(from: [makeRecord(id: 3, totalCapital: 100_000, profit: 0)])
        #expect(flat.points.count == 2)
        #expect(flat.points.map(\.x) == [0.0, 1.0])
        #expect(flat.points.map(\.y) == [0.5, 0.5])
        #expect(flat.trendSign == .zero)
    }

    @Test("多局正序排序、超 maxPoints 截断与全部持平防除零")
    func orderingTruncationAndFlatGuard() {
        // 乱序 + 同 createdAt 用 id asc 兜底：
        // r1(id:1, t:100): 100 -> 110
        // r3(id:3, t:200): 110 -> 100
        // r2(id:2, t:200): 100 -> 120 (因 id 2 < 3，应排在 r3 前：100 -> 120 -> 100)
        // 先排 r1(100->110), 再 r2(100->120), 再 r3(110->100)
        // raw = [100, 110, 120, 100] -> min=100, max=120 -> y=[0.0, 0.5, 1.0, 0.0]
        let r1 = makeRecord(id: 1, createdAt: 100, totalCapital: 100, profit: 10)
        let r2 = makeRecord(id: 2, createdAt: 200, totalCapital: 100, profit: 20)
        let r3 = makeRecord(id: 3, createdAt: 200, totalCapital: 110, profit: -10)
        let ordered = HomeSparkline.build(from: [r3, r1, r2])
        #expect(ordered.points.count == 4)
        #expect(ordered.points.map(\.y) == [0.0, 0.5, 1.0, 0.0])
        #expect(ordered.trendSign == .zero)

        // 超 maxPoints 截断：35 条取末 30 条 → 31 个节点
        let many: [TrainingRecord] = (1...35).map { (idx: Int) -> TrainingRecord in
            let cap = Double(99 + idx)
            return makeRecord(id: Int64(idx), createdAt: Int64(idx * 10),
                              totalCapital: cap, profit: 1)
        }
        let truncated = HomeSparkline.build(from: many) // default maxPoints = 30
        #expect(truncated.points.count == 31)
        #expect(truncated.points.first?.x == 0.0)
        #expect(truncated.points.first?.y == 0.0) // slice[0].totalCapital = 105
        #expect(truncated.points.last?.x == 1.0)
        #expect(truncated.points.last?.y == 1.0)  // slice[29] settled = 135
        #expect(truncated.trendSign == .positive)

        // 全部持平防除零
        let flatMany = [
            makeRecord(id: 1, createdAt: 10, totalCapital: 100_000, profit: 0),
            makeRecord(id: 2, createdAt: 20, totalCapital: 100_000, profit: 0),
            makeRecord(id: 3, createdAt: 30, totalCapital: 100_000, profit: -0.0)
        ]
        let flatLine = HomeSparkline.build(from: flatMany)
        #expect(flatLine.points.count == 4)
        #expect(flatLine.points.allSatisfy { $0.y == 0.5 && $0.x.isFinite })
        #expect(flatLine.trendSign == .zero)
    }
}
