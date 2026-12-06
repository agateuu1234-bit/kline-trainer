// ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("KLineView 交易标记语义像素级验证 (V8)")
@MainActor
struct KLineViewMarkerResolutionPixelTests {

    private static let viewBounds = CGRect(x: 0, y: 0, width: 840, height: 300)

    private struct Px { let r, g, b: CGFloat }

    private static func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
        var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        return Int64(TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps)!.timeIntervalSince1970)
    }

    private static func bitmap(of view: KLineView) -> [UInt8] {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &data,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        UIGraphicsPushContext(ctx)
        view.draw(view.bounds)
        UIGraphicsPopContext()
        return data
    }

    private static func pixel(in data: [UInt8], width w: Int, height h: Int, x: Int, y: Int) -> Px? {
        guard x >= 0, x < w, y >= 0, y < h else { return nil }
        // CGContext bitmap memory rows are bottom-up relative to CG y-coordinates.
        let i = ((h - 1 - y) * w + x) * 4
        let a = CGFloat(data[i + 3]) / 255
        guard a > 0.3 else { return nil }
        return Px(
            r: CGFloat(data[i]) / 255 / a,
            g: CGFloat(data[i + 1]) / 255 / a,
            b: CGFloat(data[i + 2]) / 255 / a
        )
    }

    private static func patchHasBuyRed(in data: [UInt8], width w: Int, height h: Int, cx: CGFloat, cy: CGFloat) -> Bool {
        let ix = Int(cx.rounded()), iy = Int(cy.rounded())
        for dy in -4...4 {
            for dx in -4...4 {
                guard let px = pixel(in: data, width: w, height: h, x: ix + dx, y: iy + dy) else { continue }
                if px.r > 0.70, px.r - px.g > 0.35, px.r - px.b > 0.35 {
                    return true
                }
            }
        }
        return false
    }

    private static func patchHasSellGreen(in data: [UInt8], width w: Int, height h: Int, cx: CGFloat, cy: CGFloat) -> Bool {
        let ix = Int(cx.rounded()), iy = Int(cy.rounded())
        for dy in -4...4 {
            for dx in -4...4 {
                guard let px = pixel(in: data, width: w, height: h, x: ix + dx, y: iy + dy) else { continue }
                if px.g > 0.50, px.g - px.r > 0.30 {
                    return true
                }
            }
        }
        return false
    }

    private static func makeView(renderState: KLineRenderState) -> KLineView {
        let view = KLineView(frame: viewBounds)
        view.traitCollection.performAsCurrent {}
        view.renderState = renderState
        return view
    }

    @Test("V8-1: tick==0 monthly [0,0,17,23] draws globalTick 0 marker on 2026-03 not 2026-01 via KLineView.draw")
    func v8_1_monthlyZeroBucketDrawsOnActiveMonthNotFirstPreAxis() {
        let m3 = (0..<18).map { i in
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 2, 9, 33) + Int64(i) * 180,
                        open: 12, high: 12, low: 10, close: 10, volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        } + (18..<24).map { i in
            KLineCandle(period: .m3, datetime: Self.ts(2026, 4, 1, 9, 33) + Int64(i - 18) * 180,
                        open: 12, high: 12, low: 10, close: 10, volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        // All bearish candles (open 12, close 10 -> drawn green) so only the buy marker produces a red dot at close=10.
        func mo(_ y: Int, _ m: Int, egi: Int) -> KLineCandle {
            KLineCandle(period: .monthly, datetime: Self.ts(y, m, 1), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: egi)
        }
        let months = [mo(2026, 1, egi: 0), mo(2026, 2, egi: 0), mo(2026, 3, egi: 17), mo(2026, 4, egi: 23)]
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false), maxTick: 23),
            allCandles: [.m3: m3, .monthly: months],
            maxTick: 23,
            initialTick: 0,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialMarkers: [TradeMarker(globalTick: 0, price: 10, direction: .buy)],
            initialUpperPeriod: .monthly,
            initialLowerPeriod: .m3
        )
        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.viewBounds)
        #expect(rs.resolvedMarkers == [ResolvedMarker(candleIndex: 2, direction: .buy)])

        let view = Self.makeView(renderState: rs)
        let data = Self.bitmap(of: view)
        let mapper = CoordinateMapper(viewport: rs.viewport, displayScale: view.traitCollection.displayScale)
        let w = Int(Self.viewBounds.width), h = Int(Self.viewBounds.height)

        let yClose = mapper.priceToY(rs.visibleCandles[2].close)
        #expect(Self.patchHasBuyRed(in: data, width: w, height: h, cx: mapper.indexToX(2), cy: yClose))
        #expect(!Self.patchHasBuyRed(in: data, width: w, height: h, cx: mapper.indexToX(0), cy: mapper.priceToY(rs.visibleCandles[0].close)))
    }

    @Test("V8-2: Review mode hides globalTick 5 marker at tick 3 and draws it at tick 5 via KLineView.draw")
    func v8_2_reviewModeHidesFutureMarkerAtTick3AndDrawsAtTick5() {
        let m3 = (0..<8).map { i in
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 2, 9, 33) + Int64(i) * 180,
                        open: 12, high: 12, low: 10, close: 10, volume: 100,
                        amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
        }
        let monthly = [
            KLineCandle(period: .monthly, datetime: Self.ts(2026, 3, 1), open: 12, high: 12, low: 10, close: 10,
                        volume: 800, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 7),
        ]
        let record = TrainingRecord(
            id: 1, trainingSetFilename: "review.sqlite", createdAt: 1,
            stockCode: "999002", stockName: "测试", startYear: 2026, startMonth: 3,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 1, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 7
        )
        let markers = [TradeMarker(globalTick: 5, price: 10, direction: .buy)]
        let engineAt3 = TrainingEngine(
            flow: ReviewFlow(record: record, startTick: 0),
            allCandles: [.m3: m3, .monthly: monthly],
            maxTick: 7,
            initialTick: 3,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialMarkers: markers,
            initialUpperPeriod: .monthly,
            initialLowerPeriod: .m3
        )
        let rs3 = RenderStateBuilder.make(engine: engineAt3, panel: .upper, bounds: Self.viewBounds)
        #expect(rs3.resolvedMarkers == [])
        let view3 = Self.makeView(renderState: rs3)
        let data3 = Self.bitmap(of: view3)
        let mapper3 = CoordinateMapper(viewport: rs3.viewport, displayScale: view3.traitCollection.displayScale)
        let w = Int(Self.viewBounds.width), h = Int(Self.viewBounds.height)
        #expect(!Self.patchHasBuyRed(in: data3, width: w, height: h, cx: mapper3.indexToX(0), cy: mapper3.priceToY(rs3.visibleCandles[0].close)))

        let engineAt5 = TrainingEngine(
            flow: ReviewFlow(record: record, startTick: 0),
            allCandles: [.m3: m3, .monthly: monthly],
            maxTick: 7,
            initialTick: 5,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialMarkers: markers,
            initialUpperPeriod: .monthly,
            initialLowerPeriod: .m3
        )
        let rs5 = RenderStateBuilder.make(engine: engineAt5, panel: .upper, bounds: Self.viewBounds)
        #expect(rs5.resolvedMarkers == [ResolvedMarker(candleIndex: 0, direction: .buy)])
        let view5 = Self.makeView(renderState: rs5)
        let data5 = Self.bitmap(of: view5)
        let mapper5 = CoordinateMapper(viewport: rs5.viewport, displayScale: view5.traitCollection.displayScale)
        #expect(Self.patchHasBuyRed(in: data5, width: w, height: h, cx: mapper5.indexToX(0), cy: mapper5.priceToY(rs5.visibleCandles[0].close)))
    }

    @Test("V8-3: Weekly hole visible w1 keeps valid buy red dot when gap sell marker is ordered last")
    func v8_3_weeklyHoleVisibleW1KeepsValidBuyRedDot() {
        let m3 = [
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 2, 9, 33), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 9, 9, 33), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 1, endGlobalIndex: 1),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 16, 9, 33), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 2, endGlobalIndex: 2),
        ]
        // Weekly omits 3/9 gap week. Both w0 and w1 are bearish (drawn green) so only the buy marker produces red pixels on w1.
        let weekly = [
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 2), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 0),
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 16), open: 12, high: 12, low: 10, close: 10,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 2),
        ]
        // Gap sell marker (tick 1) is ordered AFTER valid buy marker (tick 2).
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false), maxTick: 2),
            allCandles: [.m3: m3, .weekly: weekly],
            maxTick: 2,
            initialTick: 2,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialMarkers: [
                TradeMarker(globalTick: 2, price: 10, direction: .buy),
                TradeMarker(globalTick: 1, price: 10, direction: .sell),
            ],
            initialUpperPeriod: .weekly,
            initialLowerPeriod: .m3
        )
        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.viewBounds)
        #expect(rs.resolvedMarkers == [ResolvedMarker(candleIndex: 1, direction: .buy)])

        let view = Self.makeView(renderState: rs)
        let data = Self.bitmap(of: view)
        let mapper = CoordinateMapper(viewport: rs.viewport, displayScale: view.traitCollection.displayScale)
        let w = Int(Self.viewBounds.width), h = Int(Self.viewBounds.height)
        let cx = mapper.indexToX(1), cy = mapper.priceToY(rs.visibleCandles[1].close)
        #expect(Self.patchHasBuyRed(in: data, width: w, height: h, cx: cx, cy: cy))
    }

    @Test("V8-4: Weekly hole visible w1 with only gap sell marker (resolvedMarkers == []) draws no dot while nil fallback draws green dot")
    func v8_4_emptyResolvedMarkersNeverFallsBackToLegacyPlacement() {
        // Both m3 and weekly candles bullish (drawn red) so only sell marker produces green pixels on w1.
        let m3 = [
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 2, 9, 33), open: 10, high: 12, low: 10, close: 12,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 0, endGlobalIndex: 0),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 9, 9, 33), open: 10, high: 12, low: 10, close: 12,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 1, endGlobalIndex: 1),
            KLineCandle(period: .m3, datetime: Self.ts(2026, 3, 16, 9, 33), open: 10, high: 12, low: 10, close: 12,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: 2, endGlobalIndex: 2),
        ]
        let weekly = [
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 2), open: 10, high: 12, low: 10, close: 12,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 0),
            KLineCandle(period: .weekly, datetime: Self.ts(2026, 3, 16), open: 10, high: 12, low: 10, close: 12,
                        volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 2),
        ]
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false), maxTick: 2),
            allCandles: [.m3: m3, .weekly: weekly],
            maxTick: 2,
            initialTick: 2,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialMarkers: [TradeMarker(globalTick: 1, price: 12, direction: .sell)],
            initialUpperPeriod: .weekly,
            initialLowerPeriod: .m3
        )
        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.viewBounds)
        #expect(rs.resolvedMarkers == [])
        #expect(rs.visibleCandles.count == 2)

        let emptyView = Self.makeView(renderState: rs)
        let emptyData = Self.bitmap(of: emptyView)
        let mapper = CoordinateMapper(viewport: rs.viewport, displayScale: emptyView.traitCollection.displayScale)
        let w = Int(Self.viewBounds.width), h = Int(Self.viewBounds.height)
        let cx = mapper.indexToX(1), cy = mapper.priceToY(12)
        #expect(!Self.patchHasSellGreen(in: emptyData, width: w, height: h, cx: cx, cy: cy))

        let nilResolvedState = KLineRenderState(
            panel: rs.panel, frames: rs.frames, viewport: rs.viewport, visibleCandles: rs.visibleCandles,
            volumeRange: rs.volumeRange, macdRange: rs.macdRange,
            markers: rs.markers, drawings: rs.drawings, crosshairPoint: rs.crosshairPoint,
            pendingStyle: rs.pendingStyle, resolvedMarkers: nil
        )
        let nilView = Self.makeView(renderState: nilResolvedState)
        let nilData = Self.bitmap(of: nilView)
        #expect(Self.patchHasSellGreen(in: nilData, width: w, height: h, cx: cx, cy: cy))
    }
}
#endif
