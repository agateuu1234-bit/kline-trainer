import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TrendLineTool")
struct TrendLineToolTests {

    static func mapper(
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

    private func makeTrend(
        id: String = "t1",
        anchors: [DrawingAnchor],
        subType: LineSubType
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .trend,
            anchors: anchors,
            isExtended: subType == .ray,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            lineSubType: subType
        )
    }

    @Test("type == .trend / requiredAnchors == 2...2")
    func metadata() {
        #expect(TrendLineTool.type == .trend)
        #expect(TrendLineTool().requiredAnchors == 2...2)
    }

    @Test("clipSegmentPoints: 直线/射线/线段 Liang-Barsky 裁剪含水平/垂直/左向射线/切角/同点退化")
    func clipSegmentPointsCoversSubtypesAndEdgeCases() throws {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 360)
        let p1 = CGPoint(x: 200, y: 240)
        let p2 = CGPoint(x: 400, y: 120)

        let seg = try #require(TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .segment, frame: frame))
        #expect(seg.start == p1)
        #expect(seg.end == p2)

        let ray = try #require(TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .ray, frame: frame))
        #expect(ray.start == p1)
        #expect(abs(ray.end.x - 600) < 1e-6 && abs(ray.end.y - 0) < 1e-6)

        let line = try #require(TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .straight, frame: frame))
        #expect(abs(line.start.x - 0) < 1e-6 && abs(line.start.y - 360) < 1e-6)
        #expect(abs(line.end.x - 600) < 1e-6 && abs(line.end.y - 0) < 1e-6)

        // 左向射线（dx < 0，p2 在 p1 左侧）
        let leftRay = try #require(TrendLineTool.clipSegmentPoints(
            p1: CGPoint(x: 300, y: 180),
            p2: CGPoint(x: 200, y: 180),
            subType: .ray,
            frame: frame
        ))
        #expect(leftRay.start == CGPoint(x: 300, y: 180))
        #expect(leftRay.end == CGPoint(x: 0, y: 180))

        // 垂直直线（dx == 0）
        let vert = try #require(TrendLineTool.clipSegmentPoints(
            p1: CGPoint(x: 150, y: 220),
            p2: CGPoint(x: 150, y: 100),
            subType: .straight,
            frame: frame
        ))
        #expect(vert.start == CGPoint(x: 150, y: 360))
        #expect(vert.end == CGPoint(x: 150, y: 0))

        // 完全脱靶（框外）
        #expect(TrendLineTool.clipSegmentPoints(
            p1: CGPoint(x: -100, y: -20),
            p2: CGPoint(x: 900, y: -20),
            subType: .straight,
            frame: frame
        ) == nil)

        // 单点角点相切（t0 == t1，仅掠过原点 (0,0)）
        #expect(TrendLineTool.clipSegmentPoints(
            p1: CGPoint(x: -100, y: 100),
            p2: CGPoint(x: 100, y: -100),
            subType: .straight,
            frame: frame
        ) == nil)

        // 两点完全重合（dx == 0 && dy == 0）对三种线型（含 .segment）一律返回 nil
        for sub in LineSubType.allCases {
            #expect(TrendLineTool.clipSegmentPoints(p1: p1, p2: p1, subType: sub, frame: frame) == nil)
        }

        // 空视口 & 非有限坐标
        #expect(TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .straight, frame: .zero) == nil)
        #expect(TrendLineTool.clipSegmentPoints(
            p1: CGPoint(x: CGFloat.nan, y: 100),
            p2: p2,
            subType: .straight,
            frame: frame
        ) == nil)
    }

    @Test("N7: 三种线型子类几何与命中区分点（前向延长点 / 反向延长点 / 垂距容差 / 垂直两锚 / 同点退化）")
    func n7_subtypesHitAndVisibilityDiscrimination() throws {
        let m = Self.mapper()
        let tool = TrendLineTool()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 20, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 40, price: 16)
        let p1 = CGPoint(x: m.indexToX(a0.candleIndex), y: m.priceToY(a0.price))
        let p2 = CGPoint(x: m.indexToX(a1.candleIndex), y: m.priceToY(a1.price))

        let dSeg = makeTrend(anchors: [a0, a1], subType: .segment)
        let dRay = makeTrend(anchors: [a0, a1], subType: .ray)
        let dLine = makeTrend(anchors: [a0, a1], subType: .straight)

        // 沿 p1 -> p2 延长超过 p2 的点
        let beyondP2 = CGPoint(x: p2.x + (p2.x - p1.x) * 0.5, y: p2.y + (p2.y - p1.y) * 0.5)
        #expect(tool.hitTest(point: beyondP2, mapper: m, drawing: dSeg) == false)
        #expect(tool.hitTest(point: beyondP2, mapper: m, drawing: dRay) == true)
        #expect(tool.hitTest(point: beyondP2, mapper: m, drawing: dLine) == true)

        // 沿 p1 反向延长线上的点
        let behindP1 = CGPoint(x: p1.x - (p2.x - p1.x) * 0.5, y: p1.y - (p2.y - p1.y) * 0.5)
        #expect(tool.hitTest(point: behindP1, mapper: m, drawing: dSeg) == false)
        #expect(tool.hitTest(point: behindP1, mapper: m, drawing: dRay) == false)
        #expect(tool.hitTest(point: behindP1, mapper: m, drawing: dLine) == true)

        // 中点附近 6pt 命中，12pt 不命中（容差 8pt）
        let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
        #expect(tool.hitTest(point: CGPoint(x: mid.x, y: mid.y + 6), mapper: m, drawing: dSeg) == true)
        #expect(tool.hitTest(point: CGPoint(x: mid.x, y: mid.y + 12), mapper: m, drawing: dSeg) == false)

        // 垂直两锚（同 K 线不同价位）+ 反向射线（p2 在 p1 左侧）
        let dVert = makeTrend(anchors: [
            DrawingAnchor(period: .m3, candleIndex: 25, price: 12),
            DrawingAnchor(period: .m3, candleIndex: 25, price: 18),
        ], subType: .segment)
        #expect(tool.isVisible(drawing: dVert, mapper: m) == true)
        let dLeftRay = makeTrend(anchors: [a1, a0], subType: .ray)
        let beyondLeftA0 = CGPoint(x: p1.x - (p2.x - p1.x) * 0.4, y: p1.y - (p2.y - p1.y) * 0.4)
        #expect(tool.hitTest(point: beyondLeftA0, mapper: m, drawing: dLeftRay) == true)

        // 退化：< 2 锚、重合两锚、subtractingReportingOverflow、空 frame
        #expect(TrendLineTool.visibleSegment(for: makeTrend(anchors: [a0], subType: .straight), mapper: m) == nil)
        for sub in LineSubType.allCases {
            let coincident = makeTrend(anchors: [a0, a0], subType: sub)
            #expect(TrendLineTool.visibleSegment(for: coincident, mapper: m) == nil)
            #expect(tool.isVisible(drawing: coincident, mapper: m) == false)
            #expect(tool.hitTest(point: p1, mapper: m, drawing: coincident) == false)
        }

        let overflowMapper = Self.mapper(startIndex: -1)
        let overflowObj = makeTrend(anchors: [
            DrawingAnchor(period: .m3, candleIndex: .max, price: 15),
            a1,
        ], subType: .straight)
        #expect(TrendLineTool.visibleSegment(for: overflowObj, mapper: overflowMapper) == nil)

        let emptyMapper = Self.mapper(frame: .zero)
        #expect(TrendLineTool.visibleSegment(for: dSeg, mapper: emptyMapper) == nil)
    }
}
