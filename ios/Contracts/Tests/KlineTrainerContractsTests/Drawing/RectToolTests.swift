import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("RectTool")
struct RectToolTests {

    private func mapper(
        startIndex: Int = 0,
        visibleCount: Int = 80,
        priceRange: PriceRange = PriceRange(min: 10, max: 20),
        frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 360)
    ) -> CoordinateMapper {
        let vp = ChartViewport(
            startIndex: startIndex,
            visibleCount: visibleCount,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: priceRange,
            mainChartFrame: frame
        )
        return CoordinateMapper(viewport: vp, displayScale: 2.0)
    }

    private func makeRect(
        id: String = "r1",
        anchors: [DrawingAnchor],
        subType: LineSubType = .straight
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .rect,
            anchors: anchors,
            isExtended: subType == .ray,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            lineSubType: subType
        )
    }

    @Test("type == .rect / requiredAnchors == 2...2 / Q6 不透明度规格")
    func metadataAndQ6Opacity() {
        #expect(RectTool.type == .rect)
        #expect(RectTool().requiredAnchors == 2...2)
        #expect(RectTool.fillOpacity(for: .light) == 0.07)
        #expect(RectTool.fillOpacity(for: .dark) == 0.18)
    }

    @Test("P1c-5-N6: 4 种对角组合均产出规范正宽高矩形")
    func n6_allFourDiagonalOrientationsNormalizeToPositiveRect() throws {
        let m = mapper()
        let leftLow   = DrawingAnchor(period: .m3, candleIndex: 15, price: 12)
        let rightHigh = DrawingAnchor(period: .m3, candleIndex: 45, price: 18)
        let leftHigh  = DrawingAnchor(period: .m3, candleIndex: 15, price: 18)
        let rightLow  = DrawingAnchor(period: .m3, candleIndex: 45, price: 12)

        let pairs: [(DrawingAnchor, DrawingAnchor)] = [
            (leftHigh, rightLow), // 左上 → 右下
            (rightLow, leftHigh), // 右下 → 左上
            (leftLow, rightHigh), // 左下 → 右上
            (rightHigh, leftLow), // 右上 → 左下
        ]

        var expected: CGRect?
        for (a, b) in pairs {
            let geom = try #require(RectTool.visibleGeometry(for: makeRect(anchors: [a, b]), mapper: m))
            #expect(geom.rawRect.width > 0)
            #expect(geom.rawRect.height > 0)
            #expect(geom.visibleEdges.count == 4)
            if let exp = expected {
                #expect(geom.rawRect == exp)
            } else {
                expected = geom.rawRect
            }
        }
    }

    @Test("P1c-5-N7: 矩形内部命中 + 外部 8pt 容差外不命中 + 边框 8pt 容差内命中")
    func n7_interiorHitAndExteriorMiss() throws {
        let m = mapper()
        let tool = RectTool()
        let a = DrawingAnchor(period: .m3, candleIndex: 20, price: 13)
        let b = DrawingAnchor(period: .m3, candleIndex: 50, price: 17)
        let rectObj = makeRect(anchors: [a, b])
        let geom = try #require(RectTool.visibleGeometry(for: rectObj, mapper: m))

        let center = CGPoint(x: geom.rawRect.midX, y: geom.rawRect.midY)
        let nearOutsideEdge = CGPoint(x: geom.rawRect.maxX + 6, y: geom.rawRect.midY)
        let farOutside = CGPoint(x: geom.rawRect.maxX + 12, y: geom.rawRect.midY)
        let farAbove = CGPoint(x: geom.rawRect.midX, y: geom.rawRect.minY - 12)

        #expect(tool.hitTest(point: center, mapper: m, drawing: rectObj) == true)
        #expect(tool.hitTest(point: nearOutsideEdge, mapper: m, drawing: rectObj) == true)
        #expect(tool.hitTest(point: farOutside, mapper: m, drawing: rectObj) == false)
        #expect(tool.hitTest(point: farAbove, mapper: m, drawing: rectObj) == false)
    }

    @Test("Review Focus #3: 部分出屏不伪造视口边框；全包裹视口仍可见且内部可命中")
    func partialOffscreenAndEnclosingViewport() throws {
        let m = mapper()
        let tool = RectTool()

        // 左边出屏（candleIndex = -10 → x = -100），只有上/右/下 3 条真实边进入 mainChartFrame
        let partial = makeRect(anchors: [
            DrawingAnchor(period: .m3, candleIndex: -10, price: 13),
            DrawingAnchor(period: .m3, candleIndex: 30, price: 17),
        ])
        let pGeom = try #require(RectTool.visibleGeometry(for: partial, mapper: m))
        #expect(pGeom.visibleEdges.count == 3)
        #expect(pGeom.clippedFillRect.minX == 0)

        // 四周全在视口外（完全包住 800×360）：visibleEdges 为空，但填充区覆盖全视口，依然可见且可命中
        let enclosing = makeRect(anchors: [
            DrawingAnchor(period: .m3, candleIndex: -20, price: 5),
            DrawingAnchor(period: .m3, candleIndex: 120, price: 25),
        ])
        let eGeom = try #require(RectTool.visibleGeometry(for: enclosing, mapper: m))
        #expect(eGeom.visibleEdges.isEmpty)
        #expect(eGeom.clippedFillRect == m.viewport.mainChartFrame)
        #expect(tool.isVisible(drawing: enclosing, mapper: m) == true)
        #expect(tool.hitTest(point: CGPoint(x: 400, y: 180), mapper: m, drawing: enclosing) == true)
    }

    @Test("退化与线型无关性：重合/零宽/零高/完全出屏/溢出/NaN fail-closed；三种 lineSubType 几何一致")
    func degenerateAndLineSubTypeInvariance() throws {
        let m = mapper()
        let tool = RectTool()
        let a = DrawingAnchor(period: .m3, candleIndex: 20, price: 13)
        let b = DrawingAnchor(period: .m3, candleIndex: 40, price: 17)

        // 三种 lineSubType 产物完全相同（箱体无线型子类语义差异）
        let gStraight = try #require(RectTool.visibleGeometry(for: makeRect(anchors: [a, b], subType: .straight), mapper: m))
        let gRay = try #require(RectTool.visibleGeometry(for: makeRect(anchors: [a, b], subType: .ray), mapper: m))
        let gSeg = try #require(RectTool.visibleGeometry(for: makeRect(anchors: [a, b], subType: .segment), mapper: m))
        #expect(gStraight.rawRect == gRay.rawRect && gRay.rawRect == gSeg.rawRect)
        #expect(gStraight.clippedFillRect == gRay.clippedFillRect && gRay.clippedFillRect == gSeg.clippedFillRect)

        // 重合 / 零宽（同 K 线）/ 零高（同价位）→ nil
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a, a]), mapper: m) == nil)
        let sameIndex = DrawingAnchor(period: .m3, candleIndex: 20, price: 17)
        let samePrice = DrawingAnchor(period: .m3, candleIndex: 40, price: 13)
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a, sameIndex]), mapper: m) == nil)
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a, samePrice]), mapper: m) == nil)
        #expect(tool.isVisible(drawing: makeRect(anchors: [a, sameIndex]), mapper: m) == false)

        // 完全在框外 → nil
        let offRight = makeRect(anchors: [
            DrawingAnchor(period: .m3, candleIndex: 90, price: 12),
            DrawingAnchor(period: .m3, candleIndex: 110, price: 18),
        ])
        #expect(RectTool.visibleGeometry(for: offRight, mapper: m) == nil)

        // 锚数不足 / 溢出 / NaN / 空框
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a]), mapper: m) == nil)
        let mShifted = mapper(startIndex: 10)
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [DrawingAnchor(period: .m3, candleIndex: Int.min, price: 13), b]), mapper: mShifted) == nil)
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a, DrawingAnchor(period: .m3, candleIndex: 40, price: .nan)]), mapper: m) == nil)
        #expect(RectTool.visibleGeometry(for: makeRect(anchors: [a, b]), mapper: mapper(frame: .zero)) == nil)
    }
}
