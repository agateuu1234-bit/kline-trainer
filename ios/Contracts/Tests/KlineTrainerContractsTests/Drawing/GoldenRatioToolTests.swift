import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("GoldenRatioTool")
struct GoldenRatioToolTests {

    static func mapper(
        startIndex: Int = 0,
        visibleCount: Int = 80,
        priceRange: PriceRange = PriceRange(min: 100, max: 200),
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

    private func makeGolden(
        id: String = "g1",
        anchors: [DrawingAnchor],
        subType: LineSubType = .segment,
        lineStyle: LineStyle = .solid,
        thickness: Int = 1,
        colorToken: DrawingColorToken = .orange
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .golden,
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

    @Test("协议元数据：type == .golden, requiredAnchors == 2...2, ratios 7 档与唯一优先级")
    func metadataAndRatios() {
        #expect(GoldenRatioTool.type == .golden)
        #expect(GoldenRatioTool().requiredAnchors == 2...2)
        let ratios = GoldenRatioTool.ratios.map(\.ratio)
        #expect(ratios == [0.0, 0.191, 0.382, 0.5, 0.618, 0.809, 1.0])
        let priorities = GoldenRatioTool.ratios.map(\.priority)
        #expect(Set(priorities) == Set(0..<7))
        #expect(priorities == [0, 5, 4, 2, 3, 6, 1])
    }

    @Test("D3 双向硬约束：p2 > p1 与 p2 < p1 均以第一锚为 0 基准、7 档价格精确")
    func bidirectionalZeroBaseAtFirstAnchor() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 210))

        // 上行：p1=100(0.0), p2=200(1.0)
        let up = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 10, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 50, price: 200),
        ], subType: .segment)
        let gUp = try #require(GoldenRatioTool.visibleGeometry(for: up, mapper: m))
        #expect(gUp.lines.count == 7)
        let expectedUp = [100.0, 119.1, 138.2, 150.0, 161.8, 180.9, 200.0]
        for (line, exp) in zip(gUp.lines, expectedUp) {
            #expect(abs(line.price - exp) < 1e-9)
        }

        // 下行：p1=200(0.0), p2=100(1.0) — 第一锚仍恒为 0
        let down = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 10, price: 200),
            DrawingAnchor(period: .daily, candleIndex: 50, price: 100),
        ], subType: .segment)
        let gDown = try #require(GoldenRatioTool.visibleGeometry(for: down, mapper: m))
        #expect(gDown.lines.count == 7)
        let expectedDown = [200.0, 180.9, 161.8, 150.0, 138.2, 119.1, 100.0]
        for (line, exp) in zip(gDown.lines, expectedDown) {
            #expect(abs(line.price - exp) < 1e-9)
        }
        #expect(abs(gDown.lines[1].price - 180.9) < 1e-9) // 0.191 贴近 p1=200
        #expect(abs(gDown.lines[5].price - 119.1) < 1e-9) // 0.809 贴近 p2=100
    }

    @Test(".segment 跨 min(x1,x2)...max(x1,x2) 裁剪；.ray 左端取 min(x1,x2) 延至右缘")
    func segmentAndRayHorizontalBounds() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 90, max: 210))

        // 反向落锚：a0.candleIndex=50 (x=500), a1.candleIndex=20 (x=200)
        let a0 = DrawingAnchor(period: .daily, candleIndex: 50, price: 100)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 20, price: 200)

        let seg = makeGolden(anchors: [a0, a1], subType: .segment)
        let gSeg = try #require(GoldenRatioTool.visibleGeometry(for: seg, mapper: m))
        #expect(gSeg.minX == 200 && gSeg.maxX == 500)
        #expect(gSeg.lines.allSatisfy { $0.start.x == 200 && $0.end.x == 500 })

        // .ray 左端取 min(x1, x2) = 200（而非 x1 = 500），延至 frame.maxX = 800
        let ray = makeGolden(anchors: [a0, a1], subType: .ray)
        let gRay = try #require(GoldenRatioTool.visibleGeometry(for: ray, mapper: m))
        #expect(gRay.minX == 200 && gRay.maxX == 800)
        #expect(gRay.lines.allSatisfy { $0.start.x == 200 && $0.end.x == 800 })

        // .ray 左锚在左缘外（x=-200）→ clamp 到 frame.minX(0)
        let leftOut = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: -20, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 30, price: 200),
        ], subType: .ray)
        let gLeftOut = try #require(GoldenRatioTool.visibleGeometry(for: leftOut, mapper: m))
        #expect(gLeftOut.minX == 0 && gLeftOut.maxX == 800)

        // .ray 同 x 且 < frame.maxX 仍可见
        let sameXRay = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 25, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 25, price: 200),
        ], subType: .ray)
        let gSameXRay = try #require(GoldenRatioTool.visibleGeometry(for: sameXRay, mapper: m))
        #expect(gSameXRay.minX == 250 && gSameXRay.maxX == 800)

        // .ray 左端 >= frame.maxX fail-closed
        let rightOutRay = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 80, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 90, price: 200),
        ], subType: .ray)
        #expect(GoldenRatioTool.visibleGeometry(for: rightOutRay, mapper: m) == nil)
    }

    @Test("退化与非法输入 fail-closed：.straight、同价、.segment 同 x、溢出、NaN、空框、全出价域")
    func degenerateAndInvalidFailClosed() {
        let m = Self.mapper(priceRange: PriceRange(min: 100, max: 200))
        let tool = GoldenRatioTool()
        let a0 = DrawingAnchor(period: .daily, candleIndex: 10, price: 120)
        let a1 = DrawingAnchor(period: .daily, candleIndex: 40, price: 180)

        let cases: [DrawingObject] = [
            makeGolden(anchors: [a0], subType: .segment), // < 2 锚
            makeGolden(anchors: [a0, a1], subType: .straight), // 不支持直线
            makeGolden(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 40, price: 120)], subType: .segment), // 零价差
            makeGolden(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 40, price: 120)], subType: .ray), // .ray 零价差
            makeGolden(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 10, price: 180)], subType: .segment), // .segment 同 x
            makeGolden(anchors: [a0, DrawingAnchor(period: .daily, candleIndex: 10, price: .nan)], subType: .ray), // NaN 价
            makeGolden(anchors: [
                DrawingAnchor(period: .daily, candleIndex: 10, price: 300),
                DrawingAnchor(period: .daily, candleIndex: 40, price: 400),
            ], subType: .segment), // 全 7 档超出可见价格区间
        ]
        for d in cases {
            #expect(GoldenRatioTool.visibleGeometry(for: d, mapper: m) == nil)
            #expect(tool.isVisible(drawing: d, mapper: m) == false)
            #expect(tool.hitTest(point: CGPoint(x: 200, y: 180), mapper: m, drawing: d) == false)
        }

        // candleIndex 减法溢出
        let overflowMapper = Self.mapper(startIndex: -1)
        let overflowObj = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: .max, price: 120),
            a1,
        ], subType: .segment)
        #expect(GoldenRatioTool.visibleGeometry(for: overflowObj, mapper: overflowMapper) == nil)

        // 空视口
        let emptyMapper = Self.mapper(frame: .zero)
        #expect(GoldenRatioTool.visibleGeometry(for: makeGolden(anchors: [a0, a1], subType: .segment), mapper: emptyMapper) == nil)
    }

    @Test("hitTest：命中任一可见横线（容差 8pt），横线间隙与端外不命中")
    func hitTestMatchesAnyVisibleLevelOnly() throws {
        let m = Self.mapper(priceRange: PriceRange(min: 100, max: 200))
        let tool = GoldenRatioTool()
        let d = makeGolden(anchors: [
            DrawingAnchor(period: .daily, candleIndex: 20, price: 100),
            DrawingAnchor(period: .daily, candleIndex: 60, price: 200),
        ], subType: .segment)
        let geom = try #require(GoldenRatioTool.visibleGeometry(for: d, mapper: m))

        // 命中第 0 / 3 / 6 档横线（含 7pt 纵向偏移）
        for idx in [0, 3, 6] {
            let line = geom.lines[idx]
            let midX = (line.start.x + line.end.x) / 2
            #expect(tool.hitTest(point: CGPoint(x: midX, y: line.y), mapper: m, drawing: d) == true)
            #expect(tool.hitTest(point: CGPoint(x: midX, y: line.y + 7), mapper: m, drawing: d) == true)
        }

        // 0.382 (y=222.48) 与 0.5 (y=180) 之间中点距最近线 > 21pt → false
        let y382 = geom.lines[2].y
        let y500 = geom.lines[3].y
        let gapMidY = (y382 + y500) / 2
        #expect(abs(y382 - y500) > 20)
        #expect(tool.hitTest(point: CGPoint(x: 400, y: gapMidY), mapper: m, drawing: d) == false)

        // 线段左端外侧 x = 150 → false
        #expect(tool.hitTest(point: CGPoint(x: 150, y: geom.lines[3].y), mapper: m, drawing: d) == false)
    }

    @Test("D174 渲染与选中引导线：未选中无对角线像素、选中显 p1–p2 虚线（不入 hitTest）、仍保留原色")
    func renderBaselinesGuideAndDarkInk() throws {
        let w = 320, h = 200
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        let m = Self.mapper(startIndex: 0, visibleCount: 80, priceRange: PriceRange(min: 0, max: 200), frame: frame)
        let tool = GoldenRatioTool()

        let dRed = makeGolden(
            anchors: [
                DrawingAnchor(period: .daily, candleIndex: 5, price: 20),
                DrawingAnchor(period: .daily, candleIndex: 25, price: 180),
            ],
            subType: .segment,
            colorToken: .red
        )
        func renderPixels(drawing: DrawingObject, scheme: AppColorScheme, isSelected: Bool) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            tool.render(ctx: ctx, mapper: m, drawing: drawing, scheme: scheme, isSelected: isSelected)
            return data
        }

        let redUnselected = renderPixels(drawing: dRed, scheme: .light, isSelected: false)
        let redSelected = renderPixels(drawing: dRed, scheme: .light, isSelected: true)

        // p1–p2 倾斜段 t = 0.28 处（远离 0.191 (y=149.4) 与 0.382 (y=118.9) 横线，纵向间隔 > 14pt）
        let p1 = CGPoint(x: m.indexToX(5), y: m.priceToY(20))
        let p2 = CGPoint(x: m.indexToX(25), y: m.priceToY(180))
        let slope = (p2.y - p1.y) / (p2.x - p1.x)
        let midX = Int((p1.x + (p2.x - p1.x) * 0.28).rounded())
        let midCgY = Int((p1.y + (p2.y - p1.y) * 0.28).rounded())
        func diagonalGuideInkCount(_ data: [UInt8]) -> Int {
            var count = 0
            for dx in -8...8 {
                let x = midX + dx
                guard x >= 0, x < w else { continue }
                let expectedCgY = Int((CGFloat(midCgY) + CGFloat(dx) * slope).rounded())
                var hit = false
                for dy in -1...1 {
                    let row = h - 1 - (expectedCgY + dy)
                    guard row >= 0, row < h else { continue }
                    if data[(row * w + x) * 4 + 3] > 60 { hit = true; break }
                }
                if hit { count += 1 }
            }
            return count
        }

        // 选中前对角带像素为 0，选中后沿 p1–p2 绘出 [2,3] 虚线，且 hitTest 仍只认水平线（不认对角引导线）
        #expect(diagonalGuideInkCount(redUnselected) == 0)
        let guideCols = diagonalGuideInkCount(redSelected)
        #expect(guideCols > 2 && guideCols < 17, "选中态 p1–p2 应绘出间断 [2,3] 小点虚线，实测柱数 \(guideCols)")
        #expect(tool.hitTest(point: CGPoint(x: CGFloat(midX), y: CGFloat(midCgY)), mapper: m, drawing: dRed) == false)

        // 绝不出现蓝色选中通道主导
        var redDominantCount = 0
        for px in stride(from: 0, to: redSelected.count, by: 4) where redSelected[px + 3] > 128 {
            if redSelected[px] > 150 && redSelected[px + 2] < 80 {
                redDominantCount += 1
            }
            #expect(!(redSelected[px + 2] > 150 && redSelected[px] < 80))
        }
        #expect(redDominantCount > 100)

        let dDark = makeGolden(
            anchors: dRed.anchors, subType: .segment, colorToken: .black
        )
        let darkInk = renderPixels(drawing: dDark, scheme: .dark, isSelected: false)
        var whiteCount = 0
        for px in stride(from: 0, to: darkInk.count, by: 4) where darkInk[px + 3] > 128 {
            if darkInk[px] > 230 && darkInk[px + 1] > 230 && darkInk[px + 2] > 230 {
                whiteCount += 1
            }
        }
        #expect(whiteCount > 100)
    }

    @Test("D174 0/1.0 基准线恒定 1pt + [2,3] 小点虚线（不受 lineStyle/thickness 影响）；中间 5 档随线样式与线粗")
    func baselineLevelsConstantDash1ptWhileInteriorFollowsStyle() throws {
        let w = 320, h = 200
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        let m = Self.mapper(startIndex: 0, visibleCount: 80, priceRange: PriceRange(min: 0, max: 200), frame: frame)
        let tool = GoldenRatioTool()

        func renderAndMeasure(lineStyle: LineStyle, thickness: Int) -> (duty0: Double, duty1: Double, duty500: Double, vertSpan0: Double, vertSpan500: Double) {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let d = makeGolden(
                anchors: [
                    DrawingAnchor(period: .daily, candleIndex: 5, price: 20),
                    DrawingAnchor(period: .daily, candleIndex: 25, price: 180),
                ],
                subType: .segment,
                lineStyle: lineStyle,
                thickness: thickness
            )
            tool.render(ctx: ctx, mapper: m, drawing: d, scheme: .light, isSelected: false)

            let y0 = Int(m.priceToY(20).rounded())
            let y1 = Int(m.priceToY(180).rounded())
            let y500 = Int(m.priceToY(100).rounded())
            let sampleRange = 80...220

            func stats(targetCgY: Int) -> (duty: Double, avgVertPx: Double) {
                var litCols = 0
                var totalLitPx = 0
                for x in sampleRange {
                    var colPx = 0
                    for dy in -3...3 {
                        let row = h - 1 - (targetCgY + dy)
                        guard row >= 0, row < h else { continue }
                        if data[(row * w + x) * 4 + 3] > 60 { colPx += 1 }
                    }
                    if colPx > 0 {
                        litCols += 1
                        totalLitPx += colPx
                    }
                }
                let duty = Double(litCols) / Double(sampleRange.count)
                let avgSpan = litCols > 0 ? Double(totalLitPx) / Double(litCols) : 0
                return (duty, avgSpan)
            }

            let s0 = stats(targetCgY: y0)
            let s1 = stats(targetCgY: y1)
            let s500 = stats(targetCgY: y500)
            return (s0.duty, s1.duty, s500.duty, s0.avgVertPx, s500.avgVertPx)
        }

        // thickness=4 + .solid：0 与 1.0 保持 [2,3] 占空比 (<0.55) 与 1pt 细线（<=2px 抗锯齿跨越）；0.5 为 100% 实线且明显更粗（>=4px）
        let solidThick = renderAndMeasure(lineStyle: .solid, thickness: 4)
        #expect(solidThick.duty0 >= 0.28 && solidThick.duty0 < 0.55, "0 基准线应恒定 [2,3]，实测 \(solidThick.duty0)")
        #expect(solidThick.duty1 >= 0.28 && solidThick.duty1 < 0.55, "1.0 基准线应恒定 [2,3]，实测 \(solidThick.duty1)")
        #expect(solidThick.duty500 == 1.0, "0.5 档在 .solid 下应为 100% 实线，实测 \(solidThick.duty500)")
        #expect(solidThick.vertSpan0 <= 2.0 && solidThick.vertSpan500 >= solidThick.vertSpan0 + 1.5,
                "0 基准线应恒定 1pt 细于粗线：0 跨行=\(solidThick.vertSpan0), 0.5 跨行=\(solidThick.vertSpan500)")

        // 对照组 lineStyle=.dash1 ([6,3]) + thickness=1：0 与 1.0 仍为 [2,3] (<0.55)，0.5 为 [6,3] (0.55..0.80)
        let dash1Thin = renderAndMeasure(lineStyle: .dash1, thickness: 1)
        #expect(dash1Thin.duty0 < 0.55)
        #expect(dash1Thin.duty1 < 0.55)
        #expect(dash1Thin.duty500 >= 0.55 && dash1Thin.duty500 <= 0.80, "0.5 档在 .dash1 下应为 [6,3]，实测 \(dash1Thin.duty500)")
    }
}
