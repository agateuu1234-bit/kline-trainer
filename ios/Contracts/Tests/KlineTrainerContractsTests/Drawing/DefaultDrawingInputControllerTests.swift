import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("DefaultDrawingInputController")
struct DefaultDrawingInputControllerTests {

    // mutation-sanity：用**非零** pixelShift + 非默认 startIndex 的视口，证逆映射在真实平移下成立（非空洞恒等）。
    static func mapper(pixelShift: CGFloat = 3, startIndex: Int = 12, visibleCount: Int = 80) -> CoordinateMapper {
        let main = CGRect(x: 0, y: 0, width: 800, height: 360)
        let vp = ChartViewport(
            startIndex: startIndex, visibleCount: visibleCount, pixelShift: pixelShift,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 10, max: 20), mainChartFrame: main)
        return CoordinateMapper(viewport: vp, displayScale: 2.0)
    }

    static func panel(period: Period = .m60) -> PanelViewState {
        PanelViewState(period: period, interactionMode: .autoTracking,
                       visibleCount: 80, offset: 0, revision: 0)
    }

    @Test("tapToAnchor: period 取自 panel，candleIndex/price 取自 mapper 就近逆映射")
    func tapToAnchorMapsCorrectly() throws {
        let m = Self.mapper()
        let p = Self.panel(period: .m60)
        let point = CGPoint(x: 235, y: 144)
        let anchor = try #require(DefaultDrawingInputController().tapToAnchor(at: point, panel: p, mapper: m))
        #expect(anchor.period == .m60)
        #expect(anchor.candleIndex == m.nearestIndex(forX: 235))
        #expect(anchor.price == m.yToPrice(144))
    }

    @Test("tapToAnchor: 点在某根 K 线中心略偏左（实体验内）仍就近吸附到该 K 线而非向左跳一整根")
    func tapToAnchorSlightlyLeftOfCenterSnapsToSameCandle() throws {
        let m = Self.mapper(pixelShift: 0, startIndex: 0) // step=10，index 15 中心 x=150
        let p = Self.panel()
        let ctrl = DefaultDrawingInputController()
        let slightlyLeft = try #require(ctrl.tapToAnchor(at: CGPoint(x: m.indexToX(15) - 0.5, y: 144), panel: p, mapper: m))
        let bodyLeft = try #require(ctrl.tapToAnchor(at: CGPoint(x: m.indexToX(15) - 4.9, y: 144), panel: p, mapper: m))
        #expect(slightlyLeft.candleIndex == 15)
        #expect(bodyLeft.candleIndex == 15)
    }

    @Test("tapToAnchor: round-trip —— 由 anchor 映回的 x/y 落回同一 candle/价位（非零 pixelShift 下）")
    func tapToAnchorRoundTrips() throws {
        let m = Self.mapper(pixelShift: 3, startIndex: 12)
        let p = Self.panel()
        // 取一个落在某 candle 中心的 x：indexToX(15)；以及一个已知价位 y：priceToY(15.5)
        let x = m.indexToX(15)
        let y = m.priceToY(15.5)
        let anchor = try #require(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: x, y: y), panel: p, mapper: m))
        #expect(anchor.candleIndex == 15)                       // xToIndex∘indexToX 恒等（含非零 pixelShift）
        #expect(abs(anchor.price - 15.5) < 1e-9)                // yToPrice∘priceToY 恒等
    }

    // codex branch-R4 high：落锚必须落在主图内。成交量/MACD 区的 tap 换算出的价格在可见价格区间之外，
    // 提交后既不渲染也不可命中（visibleGeometry fail-closed）→ 会在持久化数据里留下看不见的幽灵线。
    @Test("tapToAnchor: 点在 mainChartFrame 下方（成交量/MACD 区）→ nil，不落锚（codex branch-R4 high）")
    func tapToAnchorBelowMainChartFrameReturnsNil() {
        let m = Self.mapper()
        let p = Self.panel()
        // mainChartFrame = (0,0,800,360)；y=400 落在主图下方（成交量/MACD 区）
        let point = CGPoint(x: 235, y: 400)
        #expect(DefaultDrawingInputController().tapToAnchor(at: point, panel: p, mapper: m) == nil)
    }

    @Test("tapToAnchor: 点在 mainChartFrame 上方/左方/右方之外 → nil（codex branch-R4 high）")
    func tapToAnchorOutsideOtherEdgesReturnsNil() {
        let m = Self.mapper()
        let p = Self.panel()
        let ctrl = DefaultDrawingInputController()
        #expect(ctrl.tapToAnchor(at: CGPoint(x: 235, y: -10), panel: p, mapper: m) == nil)   // 上方
        #expect(ctrl.tapToAnchor(at: CGPoint(x: -10, y: 144), panel: p, mapper: m) == nil)   // 左方
        #expect(ctrl.tapToAnchor(at: CGPoint(x: 900, y: 144), panel: p, mapper: m) == nil)   // 右方
    }

    // codex R7-medium：持续画线模式下 `.drawing` reducer 吞 `.offsetApplied`（转屏/resize），主图内可出现
    // overscroll 空白区（无 candle）；点空白区 xToIndex 映射出**越界** candleIndex（指向不存在的 candle），
    // 落锚提交即持久化坏数据。fail-closed：candleIndex 必须落在可见 slice 的 base 索引区间
    // `[startIndex, startIndex+visibleCount)`，否则不产锚。
    @Test("tapToAnchor: 主图内、但 x 落在末根可见 candle 右侧空白区（candleIndex 越界）→ nil（codex R7-medium）")
    func tapToAnchorBeyondLastVisibleCandleReturnsNil() {
        // startIndex=12, visibleCount=2 → 可见 index ∈ {12,13}；indexToX(14)+step/2 = 中心落在不存在的第 14 根
        let m = Self.mapper(visibleCount: 2)
        let p = Self.panel()
        let x = m.indexToX(14) + 5   // = 28；mainChartFrame(0,0,800,360) 内
        #expect(m.viewport.mainChartFrame.contains(CGPoint(x: x, y: 144)))   // 前置：确为「主图内空白区」
        #expect(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: x, y: 144), panel: p, mapper: m) == nil)
    }

    @Test("tapToAnchor: 主图内、但 x 落在首根可见 candle 左侧（overscroll 右移露出的空白区）→ nil（codex R7-medium）")
    func tapToAnchorBeforeFirstVisibleCandleReturnsNil() {
        // pixelShift=15 → candles 右移 15px；首根 candle 12 在 x=15，x=1 → nearestIndex = 11 < startIndex=12
        let m = Self.mapper(pixelShift: 15, startIndex: 12, visibleCount: 2)
        let p = Self.panel()
        #expect(m.nearestIndex(forX: 1) == 11)                               // 前置：确为越界 index
        #expect(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: 1, y: 144), panel: p, mapper: m) == nil)
    }

    @Test("tapToAnchor: 点在首根可见 candle 左半实体内（中心 x=3、tap x=1）→ 就近吸附首根 12")
    func tapToAnchorLeftHalfOfFirstVisibleCandleAnchors() throws {
        let m = Self.mapper(pixelShift: 3, startIndex: 12, visibleCount: 2)
        let p = Self.panel()
        let anchor = try #require(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: 1, y: 144), panel: p, mapper: m))
        #expect(anchor.candleIndex == 12)
    }

    @Test("tapToAnchor: 边界内收——末根可见 candle 中心仍可落锚（校验不误伤 in-range）")
    func tapToAnchorLastVisibleCandleStillAnchors() throws {
        let m = Self.mapper(visibleCount: 2)
        let p = Self.panel()
        let x = m.indexToX(13) + 5   // 末根可见 candle（index 13）的中心
        let anchor = try #require(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: x, y: 144), panel: p, mapper: m))
        #expect(anchor.candleIndex == 13)
    }

    @Test("tapToAnchor: 退化视口 visibleCount==0（无可见 candle）→ nil，fail-closed")
    func tapToAnchorEmptyVisibleRangeReturnsNil() {
        let m = Self.mapper(visibleCount: 0)
        let p = Self.panel()
        #expect(DefaultDrawingInputController().tapToAnchor(at: CGPoint(x: 235, y: 144), panel: p, mapper: m) == nil)
    }

    @Test("shouldCommit: horizontal 1 锚 → true")
    func shouldCommitHorizontalOneAnchor() {
        let anchors = [DrawingAnchor(period: .m3, candleIndex: 0, price: 10)]
        #expect(DefaultDrawingInputController().shouldCommit(current: anchors, tool: .horizontal) == true)
    }

    @Test("shouldCommit: horizontal 0 锚 → false")
    func shouldCommitHorizontalZeroAnchor() {
        #expect(DefaultDrawingInputController().shouldCommit(current: [], tool: .horizontal) == false)
    }

    @Test("shouldCommit: fib/text 1 锚，trend/rect/golden/cycle/timeRuler 2 锚、channel/wave 3 锚；polyline 恒 false；未实现 .ray 恒 false")
    func shouldCommitMultiAnchorToolsAndUnimplementedFalse() {
        let a0 = DrawingAnchor(period: .m3, candleIndex: 0, price: 10)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 5, price: 12)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 3, price: 15)
        let a3 = DrawingAnchor(period: .m3, candleIndex: 7, price: 14)
        let a4 = DrawingAnchor(period: .m3, candleIndex: 9, price: 16)
        let ctrl = DefaultDrawingInputController()
        #expect(ctrl.shouldCommit(current: [], tool: .fib) == false)
        #expect(ctrl.shouldCommit(current: [a0], tool: .fib) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .trend) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .trend) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .rect) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .rect) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .golden) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .golden) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .cycle) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .cycle) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .timeRuler) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .timeRuler) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .channel) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .channel) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1, a2], tool: .channel) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .wave) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .wave) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1, a2], tool: .wave) == true)
        #expect(ctrl.shouldCommit(current: [a0, a1], tool: .polyline) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1, a2], tool: .polyline) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1, a2, a3, a4], tool: .polyline) == false)
        #expect(ctrl.shouldCommit(current: [], tool: .text) == false)
        #expect(ctrl.shouldCommit(current: [a0], tool: .text) == true)
        #expect(ctrl.shouldCommit(current: [a0], tool: .ray) == false)
        #expect(ctrl.shouldCommit(current: [a0, a1, a2], tool: .ray) == false)
        let polyRange = PolylineTool().requiredAnchors
        #expect(polyRange.lowerBound < polyRange.upperBound)
    }

    @Test("B1：少根数右对齐时左侧空白区点按 fail-closed 返回 nil，右对齐实体区正常落锚")
    func tapToAnchorFewBarRightAlignedLeftBlankFailsClosed() throws {
        let cs = (0..<10).map { i in
            KLineCandle(period: .monthly, datetime: Int64(i) * 86400,
                        open: 10, high: 12, low: 8, close: 11,
                        volume: 100, amount: nil, ma66: nil,
                        bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: i, endGlobalIndex: i)
        }
        let bounds = CGRect(x: 0, y: 0, width: 840, height: 600)
        let p = PanelViewState(period: .monthly, interactionMode: .autoTracking,
                               visibleCount: 80, offset: 0, revision: 0)
        let vp = RenderStateBuilder.makeViewport(panelState: p, candles: cs, tick: 9, bounds: bounds)
        let m = CoordinateMapper(viewport: vp, displayScale: 2)
        let ctrl = DefaultDrawingInputController()

        let expectedRightMargin = RenderStateBuilder.rightMargin(mainFrameWidth: bounds.width, targetVisibleCount: 80)
        #expect(abs(m.indexToX(9) - (bounds.width - expectedRightMargin)) <= 0.5 + 1e-6)
        #expect(ctrl.tapToAnchor(at: CGPoint(x: 10, y: 144), panel: p, mapper: m) == nil)
        #expect(ctrl.tapToAnchor(at: CGPoint(x: 830, y: 144), panel: p, mapper: m) == nil)
        let anchor = try #require(ctrl.tapToAnchor(at: CGPoint(x: m.indexToX(9), y: 144), panel: p, mapper: m))
        #expect(anchor.candleIndex == 9)
    }
}
