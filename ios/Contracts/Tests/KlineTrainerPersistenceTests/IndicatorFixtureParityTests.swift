import XCTest
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class IndicatorFixtureParityTests: XCTestCase {
    func test_ma66AndBollParityWithFixtureIndicatorMath() {
        var closes: [Double] = []
        var candles: [KLineCandle] = []
        for i in 0..<150 {
            let c = 100.0 + Double(i) * 0.15 + sin(Double(i) * 0.27) * 3.5
            closes.append(c)
            candles.append(
                KLineCandle(
                    period: .m3,
                    datetime: Int64(i) * 180,
                    open: c - 0.5,
                    high: c + 1.2,
                    low: c - 1.1,
                    close: c,
                    volume: 1_000 + Int64(i * 10),
                    amount: nil,
                    ma66: nil,
                    bollUpper: nil,
                    bollMid: nil,
                    bollLower: nil,
                    macdDiff: nil,
                    macdDea: nil,
                    macdBar: nil,
                    globalIndex: i,
                    endGlobalIndex: i
                )
            )
        }

        let expectedMA66 = FixtureIndicatorMath.ma66(closes)
        let actualMA66 = IndicatorCalculator.ma(candles[...], period: 66)
        XCTAssertEqual(actualMA66.count, expectedMA66.count)
        for i in candles.indices {
            if let exp = expectedMA66[i] {
                let act = try? XCTUnwrap(actualMA66[i])
                XCTAssertNotNil(act, "index \(i) expected non-nil MA66")
                XCTAssertLessThan(abs((act ?? 0) - exp), 1e-4)
            } else {
                XCTAssertNil(actualMA66[i])
            }
        }

        let expectedBoll = FixtureIndicatorMath.boll(closes)
        let actualBoll = IndicatorCalculator.boll(candles[...], period: 20, multiplier: 2.0)
        for i in candles.indices {
            if let expMid = expectedBoll.mid[i],
               let expUpper = expectedBoll.upper[i],
               let expLower = expectedBoll.lower[i] {
                XCTAssertNotNil(actualBoll.mid[i])
                XCTAssertNotNil(actualBoll.upper[i])
                XCTAssertNotNil(actualBoll.lower[i])
                XCTAssertLessThan(abs((actualBoll.mid[i] ?? 0) - expMid), 1e-4)
                XCTAssertLessThan(abs((actualBoll.upper[i] ?? 0) - expUpper), 1e-4)
                XCTAssertLessThan(abs((actualBoll.lower[i] ?? 0) - expLower), 1e-4)
            } else {
                XCTAssertNil(actualBoll.mid[i])
                XCTAssertNil(actualBoll.upper[i])
                XCTAssertNil(actualBoll.lower[i])
            }
        }
    }
}
