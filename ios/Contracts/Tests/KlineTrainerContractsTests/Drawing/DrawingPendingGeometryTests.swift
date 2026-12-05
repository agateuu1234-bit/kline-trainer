import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("DrawingPendingGeometry（D106 / N1 / N3）")
struct DrawingPendingGeometryTests {

    static func mapper(
        startIndex: Int = 0,
        frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 360)
    ) -> CoordinateMapper {
        let vp = ChartViewport(
            startIndex: startIndex,
            visibleCount: 80,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 10, max: 20),
            mainChartFrame: frame
        )
        return CoordinateMapper(viewport: vp, displayScale: 2.0)
    }

    @Test("N1 / N3: 1 个在屏 pending 锚点 → 1 个 .real 且 0 条线段（零橡皮筋预览）")
    func singleOnscreenAnchorProducesOneMarkAndZeroSegments() {
        let m = Self.mapper()
        let anchor = DrawingAnchor(period: .m3, candleIndex: 20, price: 15)
        let el = DrawingPendingGeometry.elements(anchors: [anchor], mapper: m)
        #expect(el.marks == [.real(index: 0, at: CGPoint(x: m.indexToX(20), y: m.priceToY(15)))])
        #expect(el.segments.isEmpty)
    }

    @Test("D123 / N3: 1 个左出屏 pending 锚点 → 1 个 .proxy 且绝不 clamp 成 .real，0 条线段")
    func singleOffscreenAnchorProducesProxyAndZeroSegments() {
        let m = Self.mapper()
        let anchor = DrawingAnchor(period: .m3, candleIndex: -5, price: 15)
        let el = DrawingPendingGeometry.elements(anchors: [anchor], mapper: m)
        #expect(el.marks == [.proxy(index: 0, at: CGPoint(x: 0, y: m.priceToY(15)), pointingLeft: true)])
        #expect(el.segments.isEmpty)
    }

    @Test("D147: 相邻两个已落锚点恒按 .segment 裁剪（不向两侧/射线方向延伸）")
    func adjacentAnchorsClipStrictlyAsSegment() throws {
        let m = Self.mapper()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 30, price: 18)
        let el = DrawingPendingGeometry.elements(anchors: [a0, a1], mapper: m)
        #expect(el.marks.count == 2)
        let seg = try #require(el.segments.first)
        #expect(el.segments.count == 1)
        #expect(seg.start == CGPoint(x: m.indexToX(10), y: m.priceToY(12)))
        #expect(seg.end == CGPoint(x: m.indexToX(30), y: m.priceToY(18)))
    }

    @Test("溢出的 candleIndex / 越出纵向边界的 y fail-closed 不产生假节点")
    func overflowAndYOutOfBoundsAreSafe() {
        let m = Self.mapper(startIndex: -1)
        let overflowAnchor = DrawingAnchor(period: .m3, candleIndex: .max, price: 15)
        let el1 = DrawingPendingGeometry.elements(anchors: [overflowAnchor], mapper: m)
        #expect(el1.marks == [.proxy(index: 0, at: CGPoint(x: 800, y: m.priceToY(15)), pointingLeft: false)])
        #expect(el1.segments.isEmpty)

        let outY = DrawingAnchor(period: .m3, candleIndex: 10, price: 99)
        let el2 = DrawingPendingGeometry.elements(anchors: [outY], mapper: m)
        #expect(el2.marks.isEmpty)
        #expect(el2.segments.isEmpty)
    }

    @Test("A1 Task 2：hitTestNode 单锚 .real 命中与 11pt 半径边界")
    func hitTestNodeSingleRealAndRadiusBoundary() {
        let m = Self.mapper()
        let anchor = DrawingAnchor(period: .m3, candleIndex: 20, price: 15)
        let center = CGPoint(x: m.indexToX(20), y: m.priceToY(15))
        #expect(DrawingPendingGeometry.hitTestNode(anchors: [anchor], point: center, mapper: m) == 0)
        #expect(DrawingPendingGeometry.hitTestNode(
            anchors: [anchor],
            point: CGPoint(x: center.x + DrawingNodeGeometry.hitRadius, y: center.y),
            mapper: m
        ) == 0)
        #expect(DrawingPendingGeometry.hitTestNode(
            anchors: [anchor],
            point: CGPoint(x: center.x + DrawingNodeGeometry.hitRadius + 0.5, y: center.y),
            mapper: m
        ) == nil)
    }

    @Test("A1 Task 2：hitTestNode 拒绝 .proxy 越界锚，多锚同距取最小索引")
    func hitTestNodeProxyRejectionAndTieBreak() {
        let m = Self.mapper()
        let offLeft = DrawingAnchor(period: .m3, candleIndex: -5, price: 15)
        #expect(DrawingPendingGeometry.hitTestNode(
            anchors: [offLeft],
            point: CGPoint(x: 0, y: m.priceToY(15)),
            mapper: m
        ) == nil)

        // 两个 .real 锚点距探针完全等距（x=100 与 x=120 之间取 midX=110，距两圆心均 10pt <= 11pt）
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 15)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 12, price: 15)
        let mid = CGPoint(x: (m.indexToX(10) + m.indexToX(12)) * 0.5, y: m.priceToY(15))
        #expect(DrawingPendingGeometry.hitTestNode(anchors: [a0, a1], point: mid, mapper: m) == 0)

        // 偏向 a1（距 a1 5pt，距 a0 15pt > 11pt）→ 命中 index 1
        let near1 = CGPoint(x: m.indexToX(12) - 5, y: m.priceToY(15))
        #expect(DrawingPendingGeometry.hitTestNode(anchors: [a0, a1], point: near1, mapper: m) == 1)
    }
}
