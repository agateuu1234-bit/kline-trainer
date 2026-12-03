// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleLineToolTests.swift
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("CycleLineTool（P2b 周期线）")
@MainActor
struct CycleLineToolTests {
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

    private func makeCycle(a0: Int, a1: Int,
                           colorToken: DrawingColorToken = .red,
                           labelMode: LabelMode = .show,
                           lineStyle: LineStyle = .solid) -> DrawingObject {
        DrawingObject(
            toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .daily, candleIndex: a0, price: 120),
                DrawingAnchor(period: .daily, candleIndex: a1, price: 160),
            ],
            isExtended: false,
            panelPosition: 0,
            lineSubType: .straight,
            lineStyle: lineStyle,
            thickness: 2,
            colorToken: colorToken,
            labelMode: labelMode
        )
    }

    @Test("基础契约与 triggersLoupeOnDrag")
    func metadataContract() {
        let tool = CycleLineTool()
        #expect(CycleLineTool.type == .cycle)
        #expect(tool.requiredAnchors == 2...2)
        #expect(CycleLineTool.triggersLoupeOnDrag == true)
        #expect(tool.triggersLoupeOnDrag == true)
    }

    @Test("正向步长向右等间隔重复至右缘（含序号 0,1,2...）与反向步长向左延伸（2a-A）")
    func positiveAndNegativeStepSequences() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80)
        // step > 0：p1=10, p2=25 -> step=15 -> k=0(10), 1(25), 2(40), 3(55), 4(70)
        let pos = makeCycle(a0: 10, a1: 25)
        let gPos = try #require(CycleLineTool.visibleGeometry(drawing: pos, mapper: m))
        #expect(gPos.lines.map(\.ordinalK) == [0, 1, 2, 3, 4])
        #expect(gPos.lines.map(\.candleIndex) == [10, 25, 40, 55, 70])
        #expect(gPos.secondLineX == m.indexToX(25))

        // step < 0：p1=60, p2=40 -> step=-20 -> k=0(60), 1(40), 2(20), 3(0)
        let neg = makeCycle(a0: 60, a1: 40)
        let gNeg = try #require(CycleLineTool.visibleGeometry(drawing: neg, mapper: m))
        #expect(gNeg.lines.map(\.ordinalK) == [0, 1, 2, 3])
        #expect(gNeg.lines.map(\.candleIndex) == [60, 40, 20, 0])
        #expect(gNeg.secondLineX == m.indexToX(40))
    }

    @Test("step == 0 退化 fail-closed（2c-A）与非法输入不画不命中")
    func degenerateStepZeroFailClosed() {
        let m = Self.mapper()
        let tool = CycleLineTool()
        let deg = makeCycle(a0: 20, a1: 20)
        #expect(CycleLineTool.visibleGeometry(drawing: deg, mapper: m) == nil)
        #expect(tool.isVisible(drawing: deg, mapper: m) == false)
        #expect(tool.hitTest(point: CGPoint(x: m.indexToX(20), y: 180), mapper: m, drawing: deg) == false)

        let oneAnchor = DrawingObject(
            toolType: .cycle,
            anchors: [DrawingAnchor(period: .daily, candleIndex: 10, price: 120)],
            isExtended: false,
            panelPosition: 0
        )
        #expect(CycleLineTool.visibleGeometry(drawing: oneAnchor, mapper: m) == nil)
        #expect(CycleLineTool.visibleGeometry(drawing: deg, mapper: Self.mapper(frame: .zero)) == nil)
    }

    @Test("锚 0 与第 2 根在左界外时，后续周期线仍入框、secondLineX 为 nil 且不溢出")
    func offscreenAnchorAndLargeOffsetClosedForm() throws {
        let m = Self.mapper(startIndex: 1000, visibleCount: 80)
        // a0 = -999_000, a1 = -998_900 -> step = 100, k=10_000 -> -999_000 + 1_000_000 = 1000 入框
        let large = makeCycle(a0: -999_000, a1: -998_900)
        let geom = try #require(CycleLineTool.visibleGeometry(drawing: large, mapper: m))
        #expect(geom.lines.first?.candleIndex == 1000)
        #expect(geom.lines.first?.ordinalK == 10_000)
        #expect(geom.secondLineX == nil)

        // 当 k=1 在屏幕左界外时，hitRole 对可见线返回 .otherLine
        let pt = CGPoint(x: geom.lines[0].x, y: 180)
        #expect(CycleLineTool.hitRole(drawing: large, point: pt, mapper: m) == .otherLine)
    }

    @Test("hitRole 精确区分 .secondLine 与 .otherLine（等距优先 .secondLine），且 hitTest 同源")
    func hitRoleDistinctionAndTieBreak() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // candleStep = 10
        let tool = CycleLineTool()
        let d = makeCycle(a0: 10, a1: 20) // k=0: x=105, k=1: x=205, k=2: x=305
        let geom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m))
        let x0 = geom.lines[0].x
        let x1 = geom.lines[1].x
        let x2 = geom.lines[2].x

        #expect(CycleLineTool.hitRole(drawing: d, point: CGPoint(x: x1, y: 180), mapper: m) == .secondLine)
        #expect(CycleLineTool.hitRole(drawing: d, point: CGPoint(x: x0, y: 180), mapper: m) == .otherLine)
        #expect(CycleLineTool.hitRole(drawing: d, point: CGPoint(x: x2 + 9, y: 180), mapper: m) == .otherLine)
        #expect(CycleLineTool.hitRole(drawing: d, point: CGPoint(x: x2 + 12, y: 180), mapper: m) == nil)
        #expect(tool.hitTest(point: CGPoint(x: x1, y: 180), mapper: m, drawing: d) == true)
        #expect(tool.hitTest(point: CGPoint(x: (x1 + x2) / 2, y: 180), mapper: m, drawing: d) == false)

        // step == 1 且间距 10pt：x0 与 x1 中点等距（各 5pt <= 11）优先归 .secondLine
        let tight = makeCycle(a0: 10, a1: 11)
        let tg = try #require(CycleLineTool.visibleGeometry(drawing: tight, mapper: m))
        let midX = (tg.lines[0].x + tg.lines[1].x) / 2
        #expect(CycleLineTool.hitRole(drawing: tight, point: CGPoint(x: midX, y: 180), mapper: m) == .secondLine)
    }

    @Test("D108 选中态视觉反馈（1b-A）：同色晕圈 + 第 2 根中点句柄，绝不用蓝线")
    func selectedRenderHaloAndHandleWithoutBlue() throws {
        let w = 200, h = 120
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        let m = Self.mapper(startIndex: 0, visibleCount: 20, frame: frame) // candleStep = 10
        let tool = CycleLineTool()
        let dRed = makeCycle(a0: 4, a1: 12, colorToken: .red)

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

        let geom = try #require(CycleLineTool.visibleGeometry(drawing: dRed, mapper: m))
        let sx = Int(try #require(geom.secondLineX).rounded())
        let x0 = Int(geom.lines[0].x.rounded())

        // 1) thickness=2 时主线宽 2pt（半宽 1pt），晕圈宽 7pt（半宽 3.5pt）：
        //    距竖线 3pt 处未选中全透明，选中态显柔和红晕且绝不出现蓝色 (b > r)
        func pixel(_ data: [UInt8], x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let idx = (y * w + x) * 4
            return (data[idx], data[idx + 1], data[idx + 2], data[idx + 3])
        }
        #expect(pixel(unselected, x: x0 + 3, y: 20).a == 0)
        let haloPx = pixel(selected, x: x0 + 3, y: 20)
        #expect(haloPx.a > 0)
        #expect(haloPx.r >= haloPx.b)

        // 2) 第 2 根中点 (sx, frame.midY) 仅在选中态绘制双向句柄微标（±7pt 内新增不透明像素），且 x0 同高度无句柄
        var handleDiff = 0
        for dx in -8...8 where abs(dx) >= 5 {
            let pUn = pixel(unselected, x: sx + dx, y: h / 2)
            let pSel = pixel(selected, x: sx + dx, y: h / 2)
            if pSel.a > pUn.a { handleDiff += 1 }
        }
        #expect(handleDiff > 0)
    }

    @Test("NodelessDragPreview：.cycleSpacing 亚根位移按 k×deltaPx 连续平滑展开；.translateAll 整体连续平移")
    func subCandlePreviewSmoothGeometry() throws {
        let m = Self.mapper(startIndex: 0, visibleCount: 80) // candleStep = 10
        let d = makeCycle(a0: 10, a1: 20) // baseX0 = 100, baseStep = 100
        let baseGeom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m))

        // 1) .cycleSpacing: translationX = +3pt -> line k 按 k*3pt 线性平滑移动
        let spacingPreview = NodelessDragPreview(
            drawingID: d.id, mode: .cycleSpacing,
            baseAnchor0Index: 10, baseAnchor1Index: 20, translationX: 3.0
        )
        let spGeom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m, preview: spacingPreview))
        #expect(spGeom.lines.count >= 4)
        #expect(abs(spGeom.lines[0].x - baseGeom.lines[0].x) < 1e-6)
        #expect(abs(spGeom.lines[1].x - (baseGeom.lines[1].x + 3.0)) < 1e-6)
        #expect(abs(spGeom.lines[2].x - (baseGeom.lines[2].x + 6.0)) < 1e-6)
        #expect(abs(spGeom.lines[3].x - (baseGeom.lines[3].x + 9.0)) < 1e-6)

        // 2) .translateAll: translationX = +3pt -> 全部可见线统一平移 +3pt
        let transPreview = NodelessDragPreview(
            drawingID: d.id, mode: .translateAll,
            baseAnchor0Index: 10, baseAnchor1Index: 20, translationX: 3.0
        )
        let trGeom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m, preview: transPreview))
        for (line, base) in zip(trGeom.lines, baseGeom.lines) {
            #expect(abs(line.x - (base.x + 3.0)) < 1e-6)
        }

        // 3) .cycleSpacing 跨过 a0 时保持 |stepPx| >= candleStep 并翻转
        let flipPreview = NodelessDragPreview(
            drawingID: d.id, mode: .cycleSpacing,
            baseAnchor0Index: 10, baseAnchor1Index: 20, translationX: -102.0 // rawX1 = 98 < baseX0(100)
        )
        let flipGeom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m, preview: flipPreview))
        let flipSecond = try #require(flipGeom.secondLineX)
        #expect(flipSecond <= m.indexToX(10) - m.viewport.geometry.candleStep + 1e-6)

        // 4) .translateAll 超出右缘时钳停在 frame.maxX 而非突然消失
        let clampPreview = NodelessDragPreview(
            drawingID: d.id, mode: .translateAll,
            baseAnchor0Index: 10, baseAnchor1Index: 20, translationX: 800.0
        )
        let clampGeom = try #require(CycleLineTool.visibleGeometry(drawing: d, mapper: m, preview: clampPreview))
        #expect(clampGeom.lines.first?.x == m.viewport.mainChartFrame.maxX)

        // 5) 不同 drawingID 的 preview 被忽略，走原始整数路径
        let otherPreview = NodelessDragPreview(
            drawingID: "OTHER-ID", mode: .cycleSpacing,
            baseAnchor0Index: 10, baseAnchor1Index: 20, translationX: 3.0
        )
        #expect(CycleLineTool.visibleGeometry(drawing: d, mapper: m, preview: otherPreview) == baseGeom)
    }
}
