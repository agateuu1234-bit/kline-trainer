// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/FibonacciTimeToolTests.swift
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("FibonacciTimeTool（P2b 斐波那契）")
@MainActor
struct FibonacciTimeToolTests {
    private static func mapper(startIndex: Int = 0,
                               visibleCount: Int = 80,
                               priceRange: PriceRange = PriceRange(min: 100, max: 200),
                               frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 360)) -> CoordinateMapper {
        let step = frame.width > 0 && visibleCount > 0 ? frame.width / CGFloat(visibleCount) : 0
        return CoordinateMapper(
            viewport: ChartViewport(
                startIndex: startIndex,
                visibleCount: visibleCount,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: step, candleWidth: step * 0.7, gap: step * 0.3),
                priceRange: priceRange,
                mainChartFrame: frame
            ),
            displayScale: 2.0
        )
    }

    private func makeFib(a0: Int,
                         colorToken: DrawingColorToken = .red,
                         labelMode: LabelMode = .show,
                         lineStyle: LineStyle = .solid) -> DrawingObject {
        DrawingObject(
            toolType: .fib,
            anchors: [DrawingAnchor(period: .daily, candleIndex: a0, price: 150)],
            isExtended: false,
            panelPosition: 0,
            lineSubType: .straight,
            lineStyle: lineStyle,
            thickness: 2,
            colorToken: colorToken,
            labelMode: labelMode
        )
    }

    @Test("基础契约与 triggersLoupeOnDrag == false")
    func metadataContract() {
        let tool = FibonacciTimeTool()
        #expect(FibonacciTimeTool.type == .fib)
        #expect(tool.requiredAnchors == 1...1)
        #expect(FibonacciTimeTool.triggersLoupeOnDrag == false)
        #expect(tool.triggersLoupeOnDrag == false)
    }

    @Test("去重斐波那契偏移序列（无重复 1，边界与防溢出）")
    func deduplicatedSequenceGeneration() {
        #expect(FibonacciTimeTool.offsetsUpTo(maxOffset: -1) == [])
        #expect(FibonacciTimeTool.offsetsUpTo(maxOffset: 0) == [0])
        #expect(FibonacciTimeTool.offsetsUpTo(maxOffset: 100) == [0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89])
        // 超大边界不崩溃
        let huge = FibonacciTimeTool.offsetsUpTo(maxOffset: Int.max)
        #expect(huge.first == 0)
        #expect(huge.count > 80 && huge.last! > 0)
    }

    @Test("仅向右延展至主图右缘；锚 0 出左界仍可保留高阶可见线；锚 0 出右界 fail-closed")
    func rightwardExtensionAndOffscreenAnchors() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // x in [0, 800], idx 0..80
        let tool = FibonacciTimeTool()

        let d = makeFib(a0: 10)
        let geom = try #require(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m))
        #expect(geom.lines.map(\.offset) == [0, 1, 2, 3, 5, 8, 13, 21, 34, 55])
        #expect(geom.lines.map(\.candleIndex) == [10, 11, 12, 13, 15, 18, 23, 31, 44, 65])
        // a0 左侧绝不出线
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(9) - 15, y: 180), mapper: m, drawing: d) == false)

        // 锚 0 在左界外 (-5)，偏移 5..55 仍入框
        let leftOut = makeFib(a0: -5)
        let gLeft = try #require(FibonacciTimeTool.visibleGeometry(drawing: leftOut, mapper: m))
        #expect(gLeft.lines.map(\.offset) == [5, 8, 13, 21, 34, 55])

        // 锚 0 在右界外 (90) → 无可见线 fail-closed
        let rightOut = makeFib(a0: 90)
        #expect(FibonacciTimeTool.visibleGeometry(drawing: rightOut, mapper: m) == nil)
        #expect(tool.isVisible(drawing: rightOut, mapper: m) == false)

        // 空锚 / 空视口 fail-closed
        let empty = DrawingObject(toolType: .fib, anchors: [], isExtended: false, panelPosition: 0)
        #expect(FibonacciTimeTool.visibleGeometry(drawing: empty, mapper: m) == nil)
        #expect(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: Self.mapper(frame: .zero)) == nil)
    }

    @Test("hitTest：命中任一可见竖线（11pt 容差），空隙与框外拒绝")
    func hitTestBoundaries() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // step=10
        let tool = FibonacciTimeTool()
        let d = makeFib(a0: 5) // offset 21->idx 26(260), offset 34->idx 39(390)
        let geom = try #require(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m))
        let x21 = try #require(geom.lines.first(where: { $0.offset == 21 })?.x)
        let x34 = try #require(geom.lines.first(where: { $0.offset == 34 })?.x)

        #expect(tool.hitTest(point: CGPoint(x: x21 + 10, y: 180), mapper: m, drawing: d) == true)
        #expect(tool.hitTest(point: CGPoint(x: x21 + 12, y: 180), mapper: m, drawing: d) == false)
        #expect(tool.hitTest(point: CGPoint(x: (x21 + x34) / 2, y: 180), mapper: m, drawing: d) == false)
    }

    @Test("D108 选中态：仅同色晕圈，无蓝线、无间距手柄、无底色填充")
    func selectedRenderHaloOnlyNoBlueNoHandle() throws {
        let w = 200, h = 120
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        let m = Self.mapper(startIndex: 0, visibleCount: 20, frame: frame)
        let tool = FibonacciTimeTool()
        let dRed = makeFib(a0: 4, colorToken: .red)

        func renderPixels(isSelected: Bool) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            tool.render(ctx: ctx, mapper: m, drawing: dRed, scheme: .light, isSelected: isSelected)
            return data
        }

        let unselected = renderPixels(isSelected: false)
        let selected = renderPixels(isSelected: true)
        let geom = try #require(FibonacciTimeTool.visibleGeometry(drawing: dRed, mapper: m))
        let x0 = Int(geom.lines[0].x.rounded())
        let x8 = Int(try #require(geom.lines.first(where: { $0.offset == 8 })?.x).rounded())
        let x13 = Int(try #require(geom.lines.first(where: { $0.offset == 13 })?.x).rounded())

        func pixel(_ data: [UInt8], x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let idx = (y * w + x) * 4
            return (data[idx], data[idx + 1], data[idx + 2], data[idx + 3])
        }

        // thickness=2 -> 晕圈半径 3.5pt：x8+3 未选中透明、选中同色非蓝
        #expect(pixel(unselected, x: x8 + 3, y: 20).a == 0)
        let halo = pixel(selected, x: x8 + 3, y: 20)
        #expect(halo.a > 0 && halo.r >= halo.b)

        // 选中无额外间距手柄（x8=120 两侧距邻居 >=30pt，中点 ±7pt 保持全透明），线间空隙全透明
        #expect(pixel(selected, x: x8 + 7, y: h / 2).a == 0)
        #expect(pixel(selected, x: (x8 + x13) / 2, y: 60).a == 0)
        _ = x0
    }

    @Test("NodelessDragPreview：.translateAll 亚根位移整体平滑平移 + 右缘平滑钳停 + 异 ID 忽略")
    func subCandlePreviewSmoothGeometry() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // candleStep = 10
        let d = makeFib(a0: 10)
        let baseGeom = try #require(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m))

        // 1) translationX = +3pt -> 所有可见 Fib 线整体平滑移动 +3pt
        let preview = NodelessDragPreview(
            drawingID: d.id, mode: .translateAll,
            baseAnchor0Index: 10, baseAnchor1Index: nil, translationX: 3.0
        )
        let smoothGeom = try #require(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m, preview: preview))
        #expect(smoothGeom.lines.count == baseGeom.lines.count)
        for (line, base) in zip(smoothGeom.lines, baseGeom.lines) {
            #expect(line.offset == base.offset)
            #expect(abs(line.x - (base.x + 3.0)) < 1e-6)
        }

        // 2) 拖过右缘：钳停在 frame.maxX 保留 offset==0 线
        let clampPreview = NodelessDragPreview(
            drawingID: d.id, mode: .translateAll,
            baseAnchor0Index: 10, baseAnchor1Index: nil, translationX: 900.0
        )
        let clampGeom = try #require(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m, preview: clampPreview))
        #expect(clampGeom.lines.map(\.offset) == [0])
        #expect(clampGeom.lines[0].x == m.viewport.mainChartFrame.maxX)

        // 3) 不同 drawingID 忽略
        let otherPreview = NodelessDragPreview(
            drawingID: "OTHER-ID", mode: .translateAll,
            baseAnchor0Index: 10, baseAnchor1Index: nil, translationX: 3.0
        )
        #expect(FibonacciTimeTool.visibleGeometry(drawing: d, mapper: m, preview: otherPreview) == baseGeom)
    }
}
