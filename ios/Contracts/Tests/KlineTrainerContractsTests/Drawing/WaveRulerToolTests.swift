import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("WaveRulerTool")
struct WaveRulerToolTests {

    static func mapper(
        startIndex: Int = 0,
        visibleCount: Int = 80,
        priceRange: PriceRange = PriceRange(min: 90, max: 160),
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

    private func makeWave(
        id: String = "w1",
        anchors: [DrawingAnchor],
        subType: LineSubType = .segment,
        lineStyle: LineStyle = .solid,
        thickness: Int = 1,
        colorToken: DrawingColorToken = .orange
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .wave,
            anchors: anchors,
            isExtended: subType == .ray,
            panelPosition: 0,
            revealTick: 0,
            period: .daily,
            lineSubType: subType,
            lineStyle: lineStyle,
            thickness: thickness,
            colorToken: colorToken
        )
    }

    @Test("协议元数据：type == .wave, requiredAnchors == 3...3, fishboneHalfWidth == 16, 9 档比例与优先级")
    func metadataAndRatios() {
        #expect(WaveRulerTool.type == .wave)
        #expect(WaveRulerTool().requiredAnchors == 3...3)
        #expect(WaveRulerTool.fishboneHalfWidth == 16)
        #expect(WaveRulerTool.constantDashPattern == [6, 3])
        let ratios = WaveRulerTool.ratios.map(\.ratio)
        #expect(ratios == [0.0, 0.382, 0.5, 0.618, 1.0, 1.382, 1.5, 1.618, 2.0])
        let priorities = WaveRulerTool.ratios.map(\.priority)
        #expect(Set(priorities) == Set(0..<9))
        #expect(priorities == [0, 7, 5, 3, 1, 8, 6, 4, 2])
    }

    @Test("D4 双向硬约束：第三锚恒为 0 基准、方向随第一浪 p1→p2（向上与向下 9 档精确）")
    func bidirectionalWave1DirectionFromThirdAnchor() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 160))

        // 第一浪向上：p1=100, p2=120 (+20), p3=110
        let up = makeWave(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 10, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 25, price: 120),
            DrawingAnchor(period: .daily, candleIndex: 40, price: 110),
        ], subType: .segment)
        let gUp = try #require(WaveRulerTool.visibleGeometry(for: up, mapper: m))
        #expect(gUp.lines.count == 9)
        let expectedUp = [110.0, 117.64, 120.0, 122.36, 130.0, 137.64, 140.0, 142.36, 150.0]
        for (line, exp) in zip(gUp.lines, expectedUp) {
            #expect(abs(line.price - exp) < 1e-9)
        }
        // y 坐标应向上递减（y_2.0 < y_0.0）
        #expect(gUp.lines[8].y < gUp.lines[0].y)

        // 第一浪向下：p1=150, p2=130 (-20), p3=140
        let down = makeWave(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 10, price: 150),
            DrawingAnchor(period: .daily, candleIndex: 25, price: 130),
            DrawingAnchor(period: .daily, candleIndex: 40, price: 140),
        ], subType: .segment)
        let gDown = try #require(WaveRulerTool.visibleGeometry(for: down, mapper: m))
        #expect(gDown.lines.count == 9)
        let expectedDown = [140.0, 132.36, 130.0, 127.64, 120.0, 112.36, 110.0, 107.64, 100.0]
        for (line, exp) in zip(gDown.lines, expectedDown) {
            #expect(abs(line.price - exp) < 1e-9)
        }
        // y 坐标应向下递增（y_2.0 > y_0.0）
        #expect(gDown.lines[8].y > gDown.lines[0].y)
    }

    @Test(".segment 鱼骨 ±16pt + 竖线可见；.ray 竖线不显示 + 向右射线；p3.x >= frame.maxX 仅连接线同源可见")
    func segmentFishboneVsRayAndRightEdgeConnectors() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 160))
        let a0 = DrawingAnchor(period: .daily, candleIndex: 10, price: 100)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 25, price: 120)
        let a2 = DrawingAnchor(period: .daily, candleIndex: 40, price: 110) // x = 400

        // .segment: 鱼骨 384...416 + spineSegment != nil + 2 条连接线
        let seg = makeWave(anchors: [a0, a1, a2], subType: .segment)
        let gSeg = try #require(WaveRulerTool.visibleGeometry(for: seg, mapper: m))
        #expect(gSeg.connectorSegments.count == 2)
        let spine = try #require(gSeg.spineSegment)
        #expect(spine.start.x == 400 && spine.end.x == 400)
        #expect(gSeg.lines.allSatisfy { $0.start.x == 384 && $0.end.x == 416 })

        // .segment 贴近左缘裁剪（p3.candleIndex = 1 → x = 10 → 鱼骨 [0, 26]）
        let leftSeg = makeWave(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 5, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 8, price: 120),
            DrawingAnchor(period: .daily, candleIndex: 1, price: 110),
        ], subType: .segment)
        let gLeftSeg = try #require(WaveRulerTool.visibleGeometry(for: leftSeg, mapper: m))
        #expect(gLeftSeg.lines.allSatisfy { $0.start.x == 0 && $0.end.x == 26 })

        // .ray: spineSegment == nil, 9 档自 400 射至 800
        let ray = makeWave(anchors: [a0, a1, a2], subType: .ray)
        let gRay = try #require(WaveRulerTool.visibleGeometry(for: ray, mapper: m))
        #expect(gRay.spineSegment == nil)
        #expect(gRay.connectorSegments.count == 2)
        #expect(gRay.lines.allSatisfy { $0.start.x == 400 && $0.end.x == 800 })

        // .ray 且 p3.x >= frame.maxX (candleIndex = 85 → x = 850) 但 p1-p2 在屏内
        let tool = WaveRulerTool()
        let p3BeyondRight = makeWave(anchors: [
            a0,
            a1,
            DrawingAnchor(period: .daily, candleIndex: 85, price: 110),
        ], subType: .ray)
        let gBeyond = try #require(WaveRulerTool.visibleGeometry(for: p3BeyondRight, mapper: m))
        #expect(gBeyond.lines.isEmpty && gBeyond.spineSegment == nil)
        #expect(!gBeyond.connectorSegments.isEmpty)
        #expect(tool.isVisible(drawing: p3BeyondRight, mapper: m) == true)
        let midP12 = CGPoint(x: (100 + 250) / 2.0, y: (m.priceToY(100) + m.priceToY(120)) / 2.0)
        #expect(tool.hitTest(point: midP12, mapper: m, drawing: p3BeyondRight) == true)

        // 若三锚全在右外侧（连连接线也出框），则全不可见
        let allBeyondRight = makeWave(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 82, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 84, price: 120),
            DrawingAnchor(period: .daily, candleIndex: 86, price: 110),
        ], subType: .ray)
        #expect(WaveRulerTool.visibleGeometry(for: allBeyondRight, mapper: m) == nil)
        #expect(tool.isVisible(drawing: allBeyondRight, mapper: m) == false)
    }

    @Test("恒定虚线标识与 hitTest：连接线与第 0 根恒虚线，hitTest 覆盖比例线/竖线/连接线")
    func constantDashFlagsAndHitTest() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 160))
        let tool = WaveRulerTool()
        let anchors = [
            DrawingAnchor(period: .daily, candleIndex: 10, price: 100), // x=100
            DrawingAnchor(period: .daily, candleIndex: 25, price: 120), // x=250
            DrawingAnchor(period: .daily, candleIndex: 40, price: 110), // x=400
        ]
        let seg = makeWave(anchors: anchors, subType: .segment, lineStyle: .solid)
        let gSeg = try #require(WaveRulerTool.visibleGeometry(for: seg, mapper: m))

        // 仅第 0 根横线 isConstantDashed == true
        #expect(gSeg.lines[0].ratio == 0.0 && gSeg.lines[0].isConstantDashed == true)
        #expect(gSeg.lines.dropFirst().allSatisfy { !$0.isConstantDashed })

        // hitTest：第 0 根、第 1.0 档、第 2.0 档、竖线中点、p1-p2 中点、p2-p3 中点均命中
        #expect(tool.hitTest(point: CGPoint(x: 400, y: gSeg.lines[0].y), mapper: m, drawing: seg) == true)
        #expect(tool.hitTest(point: CGPoint(x: 410, y: gSeg.lines[4].y), mapper: m, drawing: seg) == true)
        #expect(tool.hitTest(point: CGPoint(x: 390, y: gSeg.lines[8].y), mapper: m, drawing: seg) == true)
        let spineMidY = (gSeg.lines[0].y + gSeg.lines[8].y) / 2
        #expect(tool.hitTest(point: CGPoint(x: 400, y: spineMidY), mapper: m, drawing: seg) == true)
        let p12Mid = CGPoint(x: 175, y: (m.priceToY(100) + m.priceToY(120)) / 2)
        let p23Mid = CGPoint(x: 325, y: (m.priceToY(120) + m.priceToY(110)) / 2)
        #expect(tool.hitTest(point: p12Mid, mapper: m, drawing: seg) == true)
        #expect(tool.hitTest(point: p23Mid, mapper: m, drawing: seg) == true)

        // .ray 模式竖线已隐藏，仅点原竖线空白区（远离横线 > 8pt）不命中
        let ray = makeWave(anchors: anchors, subType: .ray, lineStyle: .solid)
        let between4And5Y = (gSeg.lines[4].y + gSeg.lines[5].y) / 2
        #expect(abs(gSeg.lines[4].y - gSeg.lines[5].y) > 20)
        #expect(tool.hitTest(point: CGPoint(x: 400, y: between4And5Y), mapper: m, drawing: ray) == false)
    }

    @Test("render 像素验证：lineStyle == .solid 时连接线与第 0 根有虚线间隙、其余比例线实线且不变蓝（D108）；.dash2 对照组仍保第 0 根 [6, 3]")
    func renderSeparatesConstantDashAndPreservesColor() {
        let w = 320, h = 200
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 80,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
            priceRange: PriceRange(min: 90, max: 160),
            mainChartFrame: frame
        )
        let m = CoordinateMapper(viewport: vp, displayScale: 2.0)
        let tool = WaveRulerTool()

        func makeTestWave(style: LineStyle) -> DrawingObject {
            makeWave(
                anchors: [
                    DrawingAnchor(period: .daily, candleIndex: 5, price: 100),  // x=20
                    DrawingAnchor(period: .daily, candleIndex: 15, price: 120), // x=60
                    DrawingAnchor(period: .daily, candleIndex: 25, price: 105), // x=100
                ],
                subType: .ray,
                lineStyle: style,
                thickness: 1,
                colorToken: .red
            )
        }

        func renderBytes(_ d: DrawingObject, isSelected: Bool) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { buf in
                let ctx = CGContext(
                    data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )!
                tool.render(ctx: ctx, mapper: m, drawing: d, scheme: .light, isSelected: isSelected)
            }
            return data
        }

        let solidObj = makeTestWave(style: .solid)
        let unselected = renderBytes(solidObj, isSelected: false)
        let selected = renderBytes(solidObj, isSelected: true)
        #expect(unselected == selected)

        // 统计横线在 x ∈ [140, 300] 处的列覆盖率（避开左侧连接线；CGBitmapContext row 0 在顶部即 user-space y = h - 1）
        func rowCoverage(bytes: [UInt8], y: Int, xRange: ClosedRange<Int>) -> Double {
            let memRow = h - 1 - y
            var lit = 0
            for x in xRange {
                let hasAlpha = (-1...1).contains { dy in
                    let yy = min(max(memRow + dy, 0), h - 1)
                    return bytes[(yy * w + x) * 4 + 3] > 60
                }
                if hasAlpha { lit += 1 }
            }
            return Double(lit) / Double(xRange.count)
        }

        let y0 = Int(m.priceToY(105).rounded())
        let y1 = Int(m.priceToY(125).rounded())
        let cov0Solid = rowCoverage(bytes: selected, y: y0, xRange: 140...300)
        let cov1Solid = rowCoverage(bytes: selected, y: y1, xRange: 140...300)
        // [6, 3] 占空比约 66.7%（55%...75%），用户实线应为 100%
        #expect(cov0Solid >= 0.55 && cov0Solid <= 0.75, "cov0Solid=\(cov0Solid) cov1Solid=\(cov1Solid)")
        #expect(cov1Solid == 1.0, "cov1Solid=\(cov1Solid)")

        // 对照组：lineStyle == .dash2 ([2, 3] 占空比 ~40%) 时第 0 根仍保持 [6, 3] (55%...75%)，第 1.0 档跌至 < 50%
        let dash2Bytes = renderBytes(makeTestWave(style: .dash2), isSelected: false)
        let cov0Dash2 = rowCoverage(bytes: dash2Bytes, y: y0, xRange: 140...300)
        let cov1Dash2 = rowCoverage(bytes: dash2Bytes, y: y1, xRange: 140...300)
        #expect(cov0Dash2 >= 0.55 && cov0Dash2 <= 0.75, "cov0Dash2=\(cov0Dash2) cov1Dash2=\(cov1Dash2)")
        #expect(cov1Dash2 < 0.50, "cov1Dash2=\(cov1Dash2)")
    }

    @Test("退化与非法输入 fail-closed + D106 1/2 锚 pending 中间态")
    func degenerateFailClosedAndPendingD106() {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 160))
        let tool = WaveRulerTool()
        let a0 = DrawingAnchor(period: .daily, candleIndex: 10, price: 100)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 25, price: 120)
        let a2 = DrawingAnchor(period: .daily, candleIndex: 40, price: 110)

        let badCases: [DrawingObject] = [
            makeWave(anchors: [a0, a1], subType: .segment), // < 3 锚
            makeWave(anchors: [a0, a1, a2], subType: .straight), // 不支持直线
            makeWave(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 25, price: 100), a2], subType: .segment), // 第一浪同价
            makeWave(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 25, price: 100), a2], subType: .ray),
            makeWave(anchors: [a0, a1, DrawingAnchor(period: .daily, candleIndex: 40, price: .nan)], subType: .segment),
        ]
        for d in badCases {
            #expect(WaveRulerTool.visibleGeometry(for: d, mapper: m) == nil)
            #expect(tool.isVisible(drawing: d, mapper: m) == false)
            #expect(tool.hitTest(point: CGPoint(x: 400, y: 180), mapper: m, drawing: d) == false)
        }

        // D106 1/2 锚 pending 中间态
        let p1 = DrawingPendingGeometry.elements(anchors: [a0], mapper: m)
        #expect(p1.marks.count == 1 && p1.segments.isEmpty)
        let p2 = DrawingPendingGeometry.elements(anchors: [a0, a1], mapper: m)
        #expect(p2.marks.count == 2 && p2.segments.count == 1)
    }
}
