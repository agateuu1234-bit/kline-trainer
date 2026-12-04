// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextToolTests.swift
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TextTool")
struct TextToolTests {

    private static let defaultFrame = CGRect(x: 0, y: 0, width: 400, height: 240)

    private static func makeMapper(
        startIndex: Int = 0,
        visibleCount: Int = 40,
        candleStep: CGFloat = 10,
        priceMin: Double = 100,
        priceMax: Double = 200,
        frame: CGRect = defaultFrame
    ) -> CoordinateMapper {
        let viewport = ChartViewport(
            startIndex: startIndex,
            visibleCount: visibleCount,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: candleStep, candleWidth: candleStep * 0.7, gap: candleStep * 0.3),
            priceRange: PriceRange(min: priceMin, max: priceMax),
            mainChartFrame: frame
        )
        return CoordinateMapper(viewport: viewport, displayScale: 2)
    }

    private static func makeTextDrawing(
        id: DrawingID = "t1",
        candleIndex: Int = 20,
        price: Double = 150,
        text: String = "测试标注",
        fontSize: Int = 14,
        textColorToken: DrawingColorToken = .orange,
        textForm: TextForm = .borderTransparent,
        tailAnchor: DrawingAnchor? = DrawingAnchor(period: .m15, candleIndex: 23, price: 135)
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .text,
            anchors: [DrawingAnchor(period: .m15, candleIndex: candleIndex, price: price)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m15,
            colorToken: textColorToken,
            text: text,
            fontSize: fontSize,
            textColorToken: textColorToken,
            textForm: textForm,
            tailAnchor: tailAnchor
        )
    }

    @Test("基础契约：单锚创建、type == .text、triggersLoupeOnDrag == false")
    func protocolContract() {
        let tool = TextTool()
        #expect(TextTool.type == .text)
        #expect(tool.requiredAnchors == 1...1)
        #expect(TextTool.triggersLoupeOnDrag == false)
        #expect(tool.triggersLoupeOnDrag == false)
    }

    @Test("空文本 fail-closed 与草稿占位预览")
    func emptyTextAndPlaceholder() throws {
        let mapper = Self.makeMapper()
        let tool = TextTool()

        for blank in ["", "   ", "\n\t  "] {
            let d = Self.makeTextDrawing(id: "finalized-empty", text: blank)
            #expect(TextTool.visibleGeometry(drawing: d, mapper: mapper) == nil)
            #expect(tool.isVisible(drawing: d, mapper: mapper) == false)
            #expect(tool.hitTest(point: CGPoint(x: 200, y: 120), mapper: mapper, drawing: d) == false)

            let explicitPreview = try #require(
                TextTool.visibleGeometry(drawing: d, mapper: mapper, allowEmptyPlaceholder: true)
            )
            #expect(explicitPreview.isPlaceholder == true)
            #expect(explicitPreview.displayText == "输入标注...")

            let draftPreviewObj = Self.makeTextDrawing(id: TextTool.draftPreviewID, text: blank)
            let draftGeom = try #require(TextTool.visibleGeometry(drawing: draftPreviewObj, mapper: mapper))
            #expect(draftGeom.isPlaceholder == true)
            #expect(draftGeom.displayText == "输入标注...")
        }
    }

    @Test("损坏字号夹取、超长折行与极限 candleIndex 防溢出崩溃")
    func corruptedFontSizeLongWrapAndIndexOverflow() throws {
        let mapper = Self.makeMapper()
        let tool = TextTool()

        let tooSmall = Self.makeTextDrawing(text: "小字", fontSize: -50)
        let gSmall = try #require(TextTool.visibleGeometry(drawing: tooSmall, mapper: mapper))
        #expect(gSmall.clampedFontSize == 8)

        let zeroFont = Self.makeTextDrawing(text: "零字", fontSize: 0)
        let gZero = try #require(TextTool.visibleGeometry(drawing: zeroFont, mapper: mapper))
        #expect(gZero.clampedFontSize == 8)

        let tooLarge = Self.makeTextDrawing(
            text: String(repeating: "这是一段非常长的测试标注文字包含换行\n第二行测试内容继续延展", count: 8),
            fontSize: 999
        )
        let gLarge = try #require(TextTool.visibleGeometry(drawing: tooLarge, mapper: mapper))
        #expect(gLarge.clampedFontSize == 48)
        #expect(gLarge.bubbleRect.width <= 220 + 0.01)
        let maxTextH = min(Self.defaultFrame.height * 0.45, ceil(CGFloat(48) * 1.4) * 5)
        #expect(gLarge.textRect.height <= maxTextH + 0.01)

        let posMapper = Self.makeMapper(startIndex: 10)
        let negMapper = Self.makeMapper(startIndex: -10)
        let extremeMinAnchor = Self.makeTextDrawing(candleIndex: Int.min, price: 150, tailAnchor: nil)
        #expect(TextTool.visibleGeometry(drawing: extremeMinAnchor, mapper: posMapper) == nil)
        #expect(tool.isVisible(drawing: extremeMinAnchor, mapper: posMapper) == false)

        let extremeMaxAnchor = Self.makeTextDrawing(candleIndex: Int.max, price: 150, tailAnchor: nil)
        #expect(TextTool.visibleGeometry(drawing: extremeMaxAnchor, mapper: negMapper) == nil)
        #expect(tool.isVisible(drawing: extremeMaxAnchor, mapper: negMapper) == false)

        // 极限 tailAnchor（startIndex: 10 时 Int.min 溢出）不崩溃，安全降级为无尾巴但气泡仍正常渲染
        let extremeTail = Self.makeTextDrawing(
            candleIndex: 20,
            price: 150,
            tailAnchor: DrawingAnchor(period: .m15, candleIndex: Int.min, price: 140)
        )
        let gExtremeTail = try #require(TextTool.visibleGeometry(drawing: extremeTail, mapper: posMapper))
        #expect(gExtremeTail.tailPoint == nil)
    }

    @Test("defaultTailAnchor 默认向右下 (+28, +34) 且贴近右/下边时自动向左上翻转")
    func defaultTailAnchorOffsetsAndBoundaryFlip() {
        let mapper = Self.makeMapper()
        let centerAnchor = DrawingAnchor(period: .m15, candleIndex: 20, price: 150) // (200, 120)
        let centerTail = TextTool.defaultTailAnchor(from: centerAnchor, mapper: mapper)
        #expect(centerTail.period == .m15)
        let centerTailX = mapper.indexToX(centerTail.candleIndex)
        let centerTailY = mapper.priceToY(centerTail.price)
        #expect(centerTailX > 200)
        #expect(centerTailY > 120)

        let cornerAnchor = DrawingAnchor(period: .m15, candleIndex: 39, price: 102) // near maxX=400, maxY=240
        let cornerTail = TextTool.defaultTailAnchor(from: cornerAnchor, mapper: mapper)
        #expect(cornerTail.period == .m15)
        let cornerTailX = mapper.indexToX(cornerTail.candleIndex)
        let cornerTailY = mapper.priceToY(cornerTail.price)
        #expect(cornerTailX < mapper.indexToX(cornerAnchor.candleIndex))
        #expect(cornerTailY < mapper.priceToY(cornerAnchor.price))
        #expect(Self.defaultFrame.contains(CGPoint(x: cornerTailX, y: cornerTailY)))
    }

    @Test("三种 TextForm、360 度尾巴几何/命中与拖入气泡内部退化保护")
    func textFormsTail360HitTestAndDegenerateProtection() throws {
        let mapper = Self.makeMapper()
        let tool = TextTool()

        // .plain 即使携带 tailAnchor 也不展示、不命中尾巴
        let plain = Self.makeTextDrawing(textForm: .plain)
        let gPlain = try #require(TextTool.visibleGeometry(drawing: plain, mapper: mapper))
        #expect(gPlain.tailPoint == nil)
        #expect(gPlain.tailBaseA == nil && gPlain.tailBaseB == nil)
        #expect(TextTool.hitTestTail(drawing: plain, point: CGPoint(x: 230, y: 156), mapper: mapper) == false)

        // 360° 四个象限方向尾巴均形成合法外伸三角，仅命中气泡或尾巴（<= 10pt）
        let directionAnchors: [DrawingAnchor] = [
            DrawingAnchor(period: .m15, candleIndex: 20, price: 180), // 上
            DrawingAnchor(period: .m15, candleIndex: 20, price: 120), // 下
            DrawingAnchor(period: .m15, candleIndex: 10, price: 150), // 左
            DrawingAnchor(period: .m15, candleIndex: 30, price: 150), // 右
        ]
        for tail in directionAnchors {
            let bubble = Self.makeTextDrawing(textForm: .borderTransparent, tailAnchor: tail)
            let g = try #require(TextTool.visibleGeometry(drawing: bubble, mapper: mapper))
            let tp = try #require(g.tailPoint)
            #expect(g.tailBaseA != nil && g.tailBaseB != nil)
            #expect(TextTool.hitTestTail(drawing: bubble, point: tp, mapper: mapper) == true)
            #expect(tool.hitTest(point: tp, mapper: mapper, drawing: bubble) == true)
            #expect(tool.hitTest(point: CGPoint(x: g.bubbleRect.midX, y: g.bubbleRect.midY), mapper: mapper, drawing: bubble) == true)
            #expect(tool.hitTest(point: CGPoint(x: 10, y: 10), mapper: mapper, drawing: bubble) == false)
        }

        // 尾巴尖落入 bubbleRect.insetBy(dx: -4, dy: -4) 内：baseA/B 退化 nil，但 tailPoint 仍保留
        let insideBubble = Self.makeTextDrawing(
            candleIndex: 20,
            price: 150,
            textForm: .borderFilled,
            tailAnchor: DrawingAnchor(period: .m15, candleIndex: 20, price: 150)
        )
        let gInside = try #require(TextTool.visibleGeometry(drawing: insideBubble, mapper: mapper))
        #expect(gInside.tailPoint != nil)
        #expect(gInside.tailBaseA == nil && gInside.tailBaseB == nil)
        #expect(TextTool.hitTestTail(drawing: insideBubble, point: gInside.tailPoint!, mapper: mapper) == false)
        #expect(tool.hitTest(point: gInside.tailPoint!, mapper: mapper, drawing: insideBubble) == true)

        // 气泡在左屏外，但锚中心到尾巴连线穿过可见视口：仍可见
        let offscreenBubbleWithCrossingTail = Self.makeTextDrawing(
            candleIndex: -30,
            price: 150,
            textForm: .borderTransparent,
            tailAnchor: DrawingAnchor(period: .m15, candleIndex: 15, price: 150)
        )
        #expect(TextTool.visibleGeometry(drawing: offscreenBubbleWithCrossingTail, mapper: mapper) != nil)
        #expect(tool.isVisible(drawing: offscreenBubbleWithCrossingTail, mapper: mapper) == true)
    }

    @Test("昼夜反色规则与三种形式 CGContext 像素渲染（D108 不染蓝）")
    func contrastColorsAndCoreGraphicsRender() {
        #expect(TextTool.filledForegroundRGBA(token: .orange, scheme: .light) == AppColorRGBA(red: 1, green: 1, blue: 1))
        #expect(TextTool.filledForegroundRGBA(token: .blue, scheme: .dark) == AppColorRGBA(red: 1, green: 1, blue: 1))
        #expect(TextTool.filledForegroundRGBA(token: .black, scheme: .light) == AppColorRGBA(red: 1, green: 1, blue: 1))
        #expect(TextTool.filledForegroundRGBA(token: .white, scheme: .light) == AppColorRGBA(red: 1, green: 1, blue: 1))
        #expect(TextTool.filledForegroundRGBA(token: .black, scheme: .dark) == AppColorRGBA(red: 0, green: 0, blue: 0))
        #expect(TextTool.filledForegroundRGBA(token: .white, scheme: .dark) == AppColorRGBA(red: 0, green: 0, blue: 0))

        let w = 400, h = 240
        let mapper = Self.makeMapper(frame: CGRect(x: 0, y: 0, width: w, height: h))
        let tool = TextTool()

        func render(_ drawing: DrawingObject, scheme: AppColorScheme = .light, isSelected: Bool = false) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            tool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme, isSelected: isSelected)
            return data
        }

        let borderTrans = Self.makeTextDrawing(textColorToken: .red, textForm: .borderTransparent)
        let borderFill = Self.makeTextDrawing(textColorToken: .red, textForm: .borderFilled)
        let plain = Self.makeTextDrawing(textColorToken: .red, textForm: .plain)

        let pTrans = render(borderTrans)
        let pFill = render(borderFill)
        let pPlain = render(plain)
        let pSelectedFill = render(borderFill, isSelected: true)

        func nonEmptyCount(_ bytes: [UInt8]) -> Int {
            stride(from: 3, to: bytes.count, by: 4).reduce(0) { $0 + (bytes[$1] > 0 ? 1 : 0) }
        }

        #expect(nonEmptyCount(pPlain) > 0)
        #expect(nonEmptyCount(pTrans) > nonEmptyCount(pPlain))
        #expect(nonEmptyCount(pFill) > nonEmptyCount(pTrans))
        #expect(pSelectedFill != pFill)
        // D108：红色气泡选中态像素绝不出现高饱和系统蓝（B 远大于 R）
        let hasBlueDominantPixel = stride(from: 0, to: pSelectedFill.count, by: 4).contains { idx in
            let r = Int(pSelectedFill[idx])
            let b = Int(pSelectedFill[idx + 2])
            let a = Int(pSelectedFill[idx + 3])
            return a > 20 && b > r + 40
        }
        #expect(hasBlueDominantPixel == false)
    }
}
