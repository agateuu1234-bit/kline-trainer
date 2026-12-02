import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("ChannelTool")
struct ChannelToolTests {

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

    private func makeChannel(
        id: String = "ch1",
        anchors: [DrawingAnchor],
        subType: LineSubType
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .channel,
            anchors: anchors,
            isExtended: subType == .ray,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            lineSubType: subType
        )
    }

    @Test("type == .channel / requiredAnchors == 3...3 / Q6 不透明度规格")
    func metadataAndQ6Opacity() {
        #expect(ChannelTool.type == .channel)
        #expect(ChannelTool().requiredAnchors == 3...3)
        #expect(ChannelTool.fillOpacity(for: .light) == 0.10)
        #expect(ChannelTool.fillOpacity(for: .dark) == 0.24)
    }

    @Test("P1c-5-N3: 平行线同斜率且过 p3（含 p3 超出 [p1, p2] 跨度与垂直主线）")
    func n3_parallelLineSlopeAndPassesThroughP3() throws {
        let m = mapper()
        let tool = ChannelTool()

        // 常规斜向线段：a0=(10, 12), a1=(40, 18), a2=(20, 17)
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 40, price: 18)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 20, price: 17)
        let segObj = makeChannel(anchors: [a0, a1, a2], subType: .segment)
        let geom = try #require(ChannelTool.visibleGeometry(for: segObj, mapper: m))
        let main = try #require(geom.mainLine)
        let parallel = try #require(geom.parallelLine)

        let p1 = CGPoint(x: m.indexToX(10), y: m.priceToY(12))
        let p2 = CGPoint(x: m.indexToX(40), y: m.priceToY(18))
        let p3 = CGPoint(x: m.indexToX(20), y: m.priceToY(17))
        #expect(main.start == p1 && main.end == p2)

        // 斜率相等：(parallel.dy / parallel.dx) == (main.dy / main.dx)
        let mainSlope = (main.end.y - main.start.y) / (main.end.x - main.start.x)
        let parSlope = (parallel.end.y - parallel.start.y) / (parallel.end.x - parallel.start.x)
        #expect(abs(mainSlope - parSlope) < 1e-6)

        // 第二线真正穿过 p3
        let expectedYAtP3 = parallel.start.y + parSlope * (p3.x - parallel.start.x)
        #expect(abs(expectedYAtP3 - p3.y) < 1e-6)
        #expect(tool.hitTest(point: p3, mapper: m, drawing: segObj) == true)

        // p3 在 [p1, p2] 跨度之外（x=500 > p2.x=400）：平行线延展至覆盖 p3
        let a2Outside = DrawingAnchor(period: .m3, candleIndex: 50, price: 14)
        let outsideObj = makeChannel(anchors: [a0, a1, a2Outside], subType: .segment)
        let outsideGeom = try #require(ChannelTool.visibleGeometry(for: outsideObj, mapper: m))
        let outsidePar = try #require(outsideGeom.parallelLine)
        let p3Out = CGPoint(x: m.indexToX(50), y: m.priceToY(14))
        #expect(outsidePar.end.x >= p3Out.x - 1e-6)
        #expect(tool.hitTest(point: p3Out, mapper: m, drawing: outsideObj) == true)

        // 垂直主线（dx == 0）：水平平移过 p3
        let va0 = DrawingAnchor(period: .m3, candleIndex: 20, price: 12)
        let va1 = DrawingAnchor(period: .m3, candleIndex: 20, price: 18)
        let va2 = DrawingAnchor(period: .m3, candleIndex: 35, price: 15)
        let vertObj = makeChannel(anchors: [va0, va1, va2], subType: .segment)
        let vertGeom = try #require(ChannelTool.visibleGeometry(for: vertObj, mapper: m))
        let vMain = try #require(vertGeom.mainLine)
        let vPar = try #require(vertGeom.parallelLine)
        #expect(abs(vMain.start.x - vMain.end.x) < 1e-6)
        #expect(abs(vPar.start.x - vPar.end.x) < 1e-6)
        #expect(abs(vPar.start.x - m.indexToX(35)) < 1e-6)
    }

    @Test("P1c-5-N4: .ray 过 p3 平行线沿 -u 左延 24pt 且共线（含反向射线与垂直射线）")
    func n4_rayParallelBackExtensionAndCollinearity() throws {
        let m = mapper()

        // 正向射线（p2.x > p1.x）
        let a0 = DrawingAnchor(period: .m3, candleIndex: 15, price: 13)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 45, price: 17)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 25, price: 18)
        let fwdRay = makeChannel(anchors: [a0, a1, a2], subType: .ray)
        let fwdGeom = try #require(ChannelTool.visibleGeometry(for: fwdRay, mapper: m))
        let fwdMain = try #require(fwdGeom.mainLine)
        let fwdPar = try #require(fwdGeom.parallelLine)

        let p1 = CGPoint(x: m.indexToX(15), y: m.priceToY(13))
        let p2 = CGPoint(x: m.indexToX(45), y: m.priceToY(17))
        let p3 = CGPoint(x: m.indexToX(25), y: m.priceToY(18))
        #expect(fwdMain.start == p1)

        // 平行线起点在 p3 左侧，距离 p3 恰好 24pt，且与 p3→end 共线且同斜率
        #expect(fwdPar.start.x < p3.x)
        #expect(abs(hypot(p3.x - fwdPar.start.x, p3.y - fwdPar.start.y) - 24) < 1e-5)
        let dMain = CGPoint(x: p2.x - p1.x, y: p2.y - p1.y)
        let crossStart = (p3.x - fwdPar.start.x) * dMain.y - (p3.y - fwdPar.start.y) * dMain.x
        let crossEnd = (fwdPar.end.x - p3.x) * dMain.y - (fwdPar.end.y - p3.y) * dMain.x
        #expect(abs(crossStart) < 1e-4)
        #expect(abs(crossEnd) < 1e-4)

        // 反向射线（p2.x < p1.x）：对称沿 -u 后延 24pt（位于 p3 右侧）
        let revRay = makeChannel(anchors: [a1, a0, a2], subType: .ray)
        let revGeom = try #require(ChannelTool.visibleGeometry(for: revRay, mapper: m))
        let revPar = try #require(revGeom.parallelLine)
        #expect(revPar.start.x > p3.x)
        #expect(abs(hypot(revPar.start.x - p3.x, revPar.start.y - p3.y) - 24) < 1e-5)

        // 直线形态（.straight）：两线均延至主图边界
        let straightObj = makeChannel(anchors: [a0, a1, a2], subType: .straight)
        let strGeom = try #require(ChannelTool.visibleGeometry(for: straightObj, mapper: m))
        let strMain = try #require(strGeom.mainLine)
        let strPar = try #require(strGeom.parallelLine)
        #expect(abs(strMain.start.x - 0) < 1e-6 || abs(strMain.start.y - 360) < 1e-6)
        #expect(abs(strPar.start.x - 0) < 1e-6 || abs(strPar.start.y - 360) < 1e-6)
    }

    @Test("P1c-5-N5: 填充带内命中 + 带外不命中 + 单边出屏裁剪仍可见可命中")
    func n5_fillBandHitTestAndViewportClipping() throws {
        let m = mapper()
        let tool = ChannelTool()

        // 水平趋势通道方便验证上下内外边界：y(12)=288, y(16)=144
        let a0 = DrawingAnchor(period: .m3, candleIndex: 20, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 50, price: 12)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 35, price: 16)
        let ch = makeChannel(anchors: [a0, a1, a2], subType: .segment)

        let midInside = CGPoint(x: m.indexToX(35), y: m.priceToY(14))    // 两线正中间，距两线各 72pt > 8pt
        let aboveOutside = CGPoint(x: m.indexToX(35), y: m.priceToY(18)) // 平行线外侧
        let belowOutside = CGPoint(x: m.indexToX(35), y: m.priceToY(10.5)) // 主线外侧
        let leftOutside = CGPoint(x: m.indexToX(10), y: m.priceToY(14))  // 线段左端外侧

        #expect(tool.hitTest(point: midInside, mapper: m, drawing: ch) == true)
        #expect(tool.hitTest(point: aboveOutside, mapper: m, drawing: ch) == false)
        #expect(tool.hitTest(point: belowOutside, mapper: m, drawing: ch) == false)
        #expect(tool.hitTest(point: leftOutside, mapper: m, drawing: ch) == false)

        // Review Focus #1：主线在框外（price=8 → y=432 > 360），平行线（price=14 → y=216）在框内
        let offMain = DrawingObject(
            toolType: .channel,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 20, price: 8),
                DrawingAnchor(period: .m3, candleIndex: 50, price: 8),
                DrawingAnchor(period: .m3, candleIndex: 35, price: 14),
            ],
            isExtended: false, panelPosition: 0, lineSubType: .segment
        )
        let clippedGeom = try #require(ChannelTool.visibleGeometry(for: offMain, mapper: m))
        #expect(clippedGeom.mainLine == nil)
        #expect(clippedGeom.parallelLine != nil)
        #expect(clippedGeom.fillPolygon.count >= 3)
        #expect(tool.isVisible(drawing: offMain, mapper: m) == true)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(35), y: 300), mapper: m, drawing: offMain) == true)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(35), y: 150), mapper: m, drawing: offMain) == false)
    }

    @Test("退化边界：p1==p2 fail-closed；三点共线保持可见且跳过填充；溢出/NaN/空框返回 nil")
    func degenerateAndBoundaryCases() throws {
        let m = mapper()
        let tool = ChannelTool()

        // p1 == p2
        let a0 = DrawingAnchor(period: .m3, candleIndex: 20, price: 14)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 30, price: 16)
        let coincident = makeChannel(anchors: [a0, a0, a2], subType: .straight)
        #expect(ChannelTool.visibleGeometry(for: coincident, mapper: m) == nil)
        #expect(tool.isVisible(drawing: coincident, mapper: m) == false)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(20), y: m.priceToY(14)), mapper: m, drawing: coincident) == false)

        // 三点共线：可见、fillPolygon 为空、线上可命中、线外不命中
        let c0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 12)
        let c1 = DrawingAnchor(period: .m3, candleIndex: 30, price: 16)
        let c2 = DrawingAnchor(period: .m3, candleIndex: 20, price: 14)
        let collinear = makeChannel(anchors: [c0, c1, c2], subType: .segment)
        let colGeom = try #require(ChannelTool.visibleGeometry(for: collinear, mapper: m))
        #expect(colGeom.mainLine != nil)
        #expect(colGeom.fillPolygon.isEmpty)
        #expect(tool.isVisible(drawing: collinear, mapper: m) == true)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(20), y: m.priceToY(14)), mapper: m, drawing: collinear) == true)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(20), y: m.priceToY(14) + 20), mapper: m, drawing: collinear) == false)

        // 锚数不足 / 溢出 / NaN / 空框
        #expect(ChannelTool.visibleGeometry(for: makeChannel(anchors: [c0, c1], subType: .segment), mapper: m) == nil)
        let overflowAnchor = DrawingAnchor(period: .m3, candleIndex: Int.min, price: 15)
        let mShifted = mapper(startIndex: 10)
        #expect(ChannelTool.visibleGeometry(for: makeChannel(anchors: [overflowAnchor, c1, c2], subType: .straight), mapper: mShifted) == nil)
        let nanAnchor = DrawingAnchor(period: .m3, candleIndex: 15, price: .nan)
        #expect(ChannelTool.visibleGeometry(for: makeChannel(anchors: [c0, c1, nanAnchor], subType: .straight), mapper: m) == nil)
        #expect(ChannelTool.visibleGeometry(for: collinear, mapper: mapper(frame: .zero)) == nil)

        // 角点相切通道（主线恰与视口左上角 (0, 0) 单点相切，平行线在左上外侧）→ nil 且不可命中
        let cornerGrazing = makeChannel(
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: -10, price: 15), // (-100, 180)
                DrawingAnchor(period: .m3, candleIndex: 10, price: 25),  // (100, -180)，连线恰过 (0, 0)
                DrawingAnchor(period: .m3, candleIndex: -10, price: 25), // (-100, -180)，完全在左上外侧
            ],
            subType: .straight
        )
        #expect(ChannelTool.visibleGeometry(for: cornerGrazing, mapper: m) == nil)
        #expect(tool.hitTest(point: CGPoint(x: 400, y: 180), mapper: m, drawing: cornerGrazing) == false)
    }
}
