import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("PolylineTool")
struct PolylineToolTests {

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

    private func makePolyline(
        id: String = "poly1",
        anchors: [DrawingAnchor],
        subType: LineSubType = .segment,
        colorToken: DrawingColorToken = .red,
        thickness: Int = 2
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .polyline,
            anchors: anchors,
            isExtended: subType == .ray,
            panelPosition: 0,
            revealTick: 0,
            period: .m3,
            lineSubType: subType,
            lineStyle: .solid,
            thickness: thickness,
            colorToken: colorToken
        )
    }

    @Test("type == .polyline / requiredAnchors == 2...Int.max")
    func metadata() {
        #expect(PolylineTool.type == .polyline)
        #expect(PolylineTool().requiredAnchors == 2...Int.max)
    }

    @Test("N = 2/3/5 锚分段裁剪与 lineSubType 无关性")
    func visibleSegmentsAcrossAnchorCountsAndSubtypes() throws {
        let m = mapper()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 5, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 15, price: 16)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 25, price: 13)
        let a3 = DrawingAnchor(period: .m3, candleIndex: 35, price: 18)
        let a4 = DrawingAnchor(period: .m3, candleIndex: 45, price: 14)

        let seg2 = try #require(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1]), mapper: m))
        #expect(seg2.count == 1)
        #expect(seg2[0].start == CGPoint(x: m.indexToX(5), y: m.priceToY(12)))
        #expect(seg2[0].end == CGPoint(x: m.indexToX(15), y: m.priceToY(16)))

        let seg3 = try #require(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1, a2]), mapper: m))
        #expect(seg3.count == 2)

        let seg5 = try #require(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1, a2, a3, a4]), mapper: m))
        #expect(seg5.count == 4)

        // lineSubType 为 .straight / .ray / .segment 时产出完全相同线段，绝不延伸
        let segStraight = try #require(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1, a2], subType: .straight), mapper: m))
        let segRay = try #require(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1, a2], subType: .ray), mapper: m))
        #expect(seg3.count == segStraight.count && seg3.count == segRay.count)
        for i in seg3.indices {
            #expect(seg3[i].start == segStraight[i].start && seg3[i].end == segStraight[i].end)
            #expect(seg3[i].start == segRay[i].start && seg3[i].end == segRay[i].end)
        }
    }

    @Test("局部无效锚（溢出 / NaN）与出屏裁剪：仅跳无效相邻段，保留其余可见段")
    func skipsInvalidAdjacentSegmentsAndClipsViewport() throws {
        let m = mapper()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 14)
        let badNan = DrawingAnchor(period: .m3, candleIndex: 20, price: .nan)
        let badOverflow = DrawingAnchor(period: .m3, candleIndex: Int.max, price: 15)
        let a3 = DrawingAnchor(period: .m3, candleIndex: 30, price: 15)
        let a4 = DrawingAnchor(period: .m3, candleIndex: 40, price: 17)

        let segs = try #require(PolylineTool.visibleSegments(
            for: makePolyline(anchors: [a0, badNan, badOverflow, a3, a4]),
            mapper: m
        ))
        #expect(segs.count == 1)
        #expect(segs[0].start == CGPoint(x: m.indexToX(30), y: m.priceToY(15)))
        #expect(segs[0].end == CGPoint(x: m.indexToX(40), y: m.priceToY(17)))

        // 锚点左出屏、另一锚在屏内：穿越主图的部分按 .segment 裁剪到 minX
        let offLeft = DrawingAnchor(period: .m3, candleIndex: -10, price: 15)
        let onScreen = DrawingAnchor(period: .m3, candleIndex: 10, price: 15)
        let clipped = try #require(PolylineTool.visibleSegments(
            for: makePolyline(anchors: [offLeft, onScreen]),
            mapper: m
        ))
        #expect(clipped.count == 1)
        #expect(clipped[0].start.x == 0)
        #expect(clipped[0].end.x == m.indexToX(10))
    }

    @Test("hitTest: 命中任一段 ≤ 8pt，带外与延长线均不命中")
    func hitTestHitsAnySegmentWithinTolerance() {
        let m = mapper()
        let tool = PolylineTool()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 20, price: 16)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 30, price: 14)
        let poly = makePolyline(anchors: [a0, a1, a2], subType: .straight)

        let p0 = CGPoint(x: m.indexToX(10), y: m.priceToY(12))
        let p1 = CGPoint(x: m.indexToX(20), y: m.priceToY(16))
        let p2 = CGPoint(x: m.indexToX(30), y: m.priceToY(14))

        // 命中第 1 段中点与第 2 段中点（偏 6pt <= 8pt）
        let mid1 = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let mid2Offset = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2 + 6)
        #expect(tool.hitTest(point: mid1, mapper: m, drawing: poly) == true)
        #expect(tool.hitTest(point: mid2Offset, mapper: m, drawing: poly) == true)

        // 远离所有段（> 8pt）不命中
        #expect(tool.hitTest(point: CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2 + 20), mapper: m, drawing: poly) == false)

        // 首段反向延长线与末段正向延长线上不命中（即使 lineSubType == .straight）
        let beforeP0 = CGPoint(x: p0.x - 40, y: p0.y - (p1.y - p0.y) * 0.4)
        let afterP2 = CGPoint(x: p2.x + 40, y: p2.y + (p2.y - p1.y) * 0.4)
        #expect(tool.hitTest(point: beforeP0, mapper: m, drawing: poly) == false)
        #expect(tool.hitTest(point: afterP2, mapper: m, drawing: poly) == false)
    }

    @Test("退化输入 fail-closed: <2 锚 / 全重合 / 全在屏外 / 空 frame")
    func degenerateInputsFailClosed() {
        let m = mapper()
        let tool = PolylineTool()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 15)

        // 0 / 1 锚
        let emptyPoly = makePolyline(anchors: [])
        let singlePoly = makePolyline(anchors: [a0])
        #expect(PolylineTool.visibleSegments(for: emptyPoly, mapper: m) == nil)
        #expect(PolylineTool.visibleSegments(for: singlePoly, mapper: m) == nil)
        #expect(tool.isVisible(drawing: singlePoly, mapper: m) == false)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(10), y: m.priceToY(15)), mapper: m, drawing: singlePoly) == false)

        // 3 锚全部重合
        let coincident = makePolyline(anchors: [a0, a0, a0])
        #expect(PolylineTool.visibleSegments(for: coincident, mapper: m) == nil)
        #expect(tool.isVisible(drawing: coincident, mapper: m) == false)

        // 全在视口右侧之外
        let offRight0 = DrawingAnchor(period: .m3, candleIndex: 120, price: 15)
        let offRight1 = DrawingAnchor(period: .m3, candleIndex: 140, price: 17)
        #expect(PolylineTool.visibleSegments(for: makePolyline(anchors: [offRight0, offRight1]), mapper: m) == nil)

        // 空 frame
        let zeroMapper = mapper(frame: .zero)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 20, price: 17)
        #expect(PolylineTool.visibleSegments(for: makePolyline(anchors: [a0, a1]), mapper: zeroMapper) == nil)
    }

    @Test("render: D108 选中不变蓝、多段像素均画且夜间 .black 自适应纯白")
    func renderPixelsRespectColorTokenAndNeverTurnBlueOnSelect() {
        let m = mapper()
        let tool = PolylineTool()
        let a0 = DrawingAnchor(period: .m3, candleIndex: 10, price: 15)
        let a1 = DrawingAnchor(period: .m3, candleIndex: 20, price: 15)
        let a2 = DrawingAnchor(period: .m3, candleIndex: 30, price: 12)
        let redPoly = makePolyline(anchors: [a0, a1, a2], colorToken: .red, thickness: 3)

        let w = 800, h = 360
        func renderData(for drawing: DrawingObject, scheme: AppColorScheme, isSelected: Bool) -> [UInt8] {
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
            tool.render(ctx: ctx, mapper: m, drawing: drawing, scheme: scheme, isSelected: isSelected)
            return data
        }

        func pixel(_ data: [UInt8], x: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
            let i = ((h - 1 - y) * w + x) * 4
            let a = CGFloat(data[i + 3]) / 255
            guard a > 0.3 else { return nil }
            return (CGFloat(data[i]) / 255 / a, CGFloat(data[i + 1]) / 255 / a, CGFloat(data[i + 2]) / 255 / a)
        }

        let selectedData = renderData(for: redPoly, scheme: .light, isSelected: true)
        let mid1X = Int(((m.indexToX(10) + m.indexToX(20)) / 2).rounded())
        let mid1Y = Int(m.priceToY(15).rounded())
        let mid2X = Int(((m.indexToX(20) + m.indexToX(30)) / 2).rounded())
        let mid2Y = Int(((m.priceToY(15) + m.priceToY(12)) / 2).rounded())

        guard let p1 = pixel(selectedData, x: mid1X, y: mid1Y),
              let p2 = pixel(selectedData, x: mid2X, y: mid2Y) else {
            Issue.record("选中折线两段中点均应有渲染像素")
            return
        }
        #expect(p1.r > 0.7 && p1.b < 0.3, "第 1 段选中仍为红而非蓝，实得 \(p1)")
        #expect(p2.r > 0.7 && p2.b < 0.3, "第 2 段选中仍为红而非蓝，实得 \(p2)")

        // 夜间 .black 自适应纯白
        let inkPoly = makePolyline(anchors: [a0, a1], colorToken: .black, thickness: 3)
        let darkData = renderData(for: inkPoly, scheme: .dark, isSelected: false)
        guard let pd = pixel(darkData, x: mid1X, y: mid1Y) else {
            Issue.record("夜间折线中点应有像素")
            return
        }
        #expect(pd.r > 0.9 && pd.g > 0.9 && pd.b > 0.9, "夜间 .black 折线应为纯白，实得 \(pd)")
    }
}
