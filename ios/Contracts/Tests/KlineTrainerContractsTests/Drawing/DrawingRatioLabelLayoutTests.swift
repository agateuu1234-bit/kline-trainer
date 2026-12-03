import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("DrawingRatioLabelLayout")
struct DrawingRatioLabelLayoutTests {

    static let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    /// 确定性等宽测量闭包：每字符宽 6pt、高 12pt（"1750.00" -> 42pt, "9.50" -> 24pt, "0.500" -> 30pt）
    static let measure: @Sendable (String) -> CGSize = { s in
        CGSize(width: CGFloat(s.count) * 6, height: 12)
    }

    private func makeMapper(priceRange: PriceRange = PriceRange(min: 0, max: 2000), frame: CGRect = Self.frame) -> CoordinateMapper {
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 80,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 5, candleWidth: 3.5, gap: 1.5),
            priceRange: priceRange,
            mainChartFrame: frame
        )
        return CoordinateMapper(viewport: vp, displayScale: 2.0)
    }

    @Test("字号与格式化：ratioFontSize 夹取、formatRatio 三位小数、formatPrice 两位小数")
    func fontSizeAndFormatting() {
        #expect(DrawingRatioLabelLayout.ratioFontSize(from: 14) == 10)
        #expect(DrawingRatioLabelLayout.ratioFontSize(from: 8) == 9)
        #expect(DrawingRatioLabelLayout.ratioFontSize(from: -5) == 9)
        #expect(DrawingRatioLabelLayout.ratioFontSize(from: 48) == 44)
        #expect(DrawingRatioLabelLayout.ratioFontSize(from: 1_000_000) == 44)

        #expect(DrawingRatioLabelLayout.formatRatio(0.0) == "0.000")
        #expect(DrawingRatioLabelLayout.formatRatio(0.5) == "0.500")
        #expect(DrawingRatioLabelLayout.formatRatio(1.618) == "1.618")
        #expect(DrawingRatioLabelLayout.formatPrice(9.5) == "9.50")
        #expect(DrawingRatioLabelLayout.formatPrice(1750.0) == "1750.00")
    }

    @Test("batch(for:mapper:)：黄金率仅含中间 5 档（过滤 0/1.0）/ 波浪尺 9 档；.hidden / .show / .straight / 其他工具 → nil")
    func batchExtractionAndFiltering() throws {
        let m = makeMapper()
        let g = DrawingObject(
            toolType: .golden,
            anchors: [
                DrawingAnchor(period: .daily, candleIndex: 10, price: 100),
                DrawingAnchor(period: .daily, candleIndex: 40, price: 1750),
            ],
            isExtended: false, panelPosition: 0, period: .daily,
            lineSubType: .segment, labelMode: .right
        )
        let gBatch = try #require(DrawingRatioLabelLayout.batch(for: g, mapper: m))
        #expect(gBatch.mode == .right && gBatch.subType == .segment && gBatch.items.count == 5)
        #expect(gBatch.items.map(\.ratio) == [0.191, 0.382, 0.5, 0.618, 0.809])

        let w = DrawingObject(
            toolType: .wave,
            anchors: [
                DrawingAnchor(period: .daily, candleIndex: 10, price: 100),
                DrawingAnchor(period: .daily, candleIndex: 20, price: 500),
                DrawingAnchor(period: .daily, candleIndex: 30, price: 200),
            ],
            isExtended: true, panelPosition: 0, period: .daily,
            lineSubType: .ray, labelMode: .left
        )
        let wBatch = try #require(DrawingRatioLabelLayout.batch(for: w, mapper: m))
        #expect(wBatch.mode == .left && wBatch.subType == .ray && wBatch.items.count == 9)

        // 禁用态与非比例工具 → nil
        for badMode in [LabelMode.hidden, .show] {
            let obj = DrawingObject(
                toolType: .golden,
                anchors: g.anchors,
                isExtended: false, panelPosition: 0, period: .daily,
                lineSubType: .segment, labelMode: badMode
            )
            #expect(DrawingRatioLabelLayout.batch(for: obj, mapper: m) == nil)
        }
        let straight = DrawingObject(
            toolType: .golden, anchors: g.anchors, isExtended: false, panelPosition: 0,
            period: .daily, lineSubType: .straight, labelMode: .right
        )
        #expect(DrawingRatioLabelLayout.batch(for: straight, mapper: m) == nil)

        let hline = DrawingObject(
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .daily, candleIndex: 10, price: 500)],
            isExtended: false, panelPosition: 0, period: .daily,
            lineSubType: .straight, labelMode: .right
        )
        #expect(DrawingRatioLabelLayout.batch(for: hline, mapper: m) == nil)
    }

    @Test(".segment + .right / .left：不等位数价格列内右对齐、股价离线最近左右镜像、极边缘夹取")
    func segmentTwoColumnAlignmentAndMirroring() throws {
        // 价格位数不同：9.50 (4位=24pt) 与 1750.00 (7位=42pt)
        let items = [
            RatioLabelItem(ratio: 0.191, price: 9.50, lineY: 200, lineMinX: 100, lineMaxX: 200, priority: 5),
            RatioLabelItem(ratio: 0.5, price: 879.75, lineY: 120, lineMinX: 100, lineMaxX: 200, priority: 2),
            RatioLabelItem(ratio: 0.809, price: 1750.00, lineY: 40, lineMinX: 100, lineMaxX: 200, priority: 6),
        ]

        // .segment + .right：股价在内侧(左贴线)，比例在外侧(右)，垂直居中于 lineY，列内右对齐
        let right = DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(right.count == 3)
        // 按 lineY ASC 返回：40, 120, 200
        #expect(right.map(\.priceText) == ["1750.00", "879.75", "9.50"])
        let ratioRightEdges = Set(right.map { $0.ratioOrigin.x + Self.measure($0.ratioText).width })
        let priceRightEdges = Set(right.map { $0.priceOrigin.x + Self.measure($0.priceText).width })
        #expect(ratioRightEdges.count == 1)
        #expect(priceRightEdges.count == 1)
        for row in right {
            #expect(row.priceOrigin.x < row.ratioOrigin.x) // 股价贴线内侧
            #expect(row.rowBounds.minX == 204) // lineMaxX(200) + edgeGap(4)
            #expect(Self.frame.contains(row.rowBounds))
        }
        #expect(right[0].rowBounds.midY == 40)

        // .segment + .left：比例在外侧(左)，股价在内侧(右贴线)，列内右对齐
        let left = DrawingRatioLabelLayout.layout(
            items: items, mode: .left, subType: .segment, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(left.count == 3)
        let leftRatioRight = Set(left.map { $0.ratioOrigin.x + Self.measure($0.ratioText).width })
        let leftPriceRight = Set(left.map { $0.priceOrigin.x + Self.measure($0.priceText).width })
        #expect(leftRatioRight.count == 1)
        #expect(leftPriceRight.count == 1)
        for row in left {
            #expect(row.ratioOrigin.x < row.priceOrigin.x) // 股价贴线内侧(右)
            #expect(row.rowBounds.maxX == 96) // lineMinX(100) - edgeGap(4)
            #expect(Self.frame.contains(row.rowBounds))
        }

        // .segment 极边缘 X/Y clamp：lineY=2 (距顶 < rowH/2), lineMaxX=395 (右溢出需夹回)
        let edgeItems = [
            RatioLabelItem(ratio: 0.0, price: 1750.00, lineY: 2, lineMinX: 10, lineMaxX: 395, priority: 0),
            RatioLabelItem(ratio: 1.0, price: 9.50, lineY: 298, lineMinX: 10, lineMaxX: 395, priority: 1),
        ]
        let edgeRight = DrawingRatioLabelLayout.layout(
            items: edgeItems, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(edgeRight.count == 2)
        #expect(edgeRight[0].rowBounds.minY == 0 && edgeRight[0].rowBounds.maxX == Self.frame.maxX)
        #expect(edgeRight[1].rowBounds.maxY == Self.frame.maxY && edgeRight[1].rowBounds.maxX == Self.frame.maxX)
    }

    @Test(".ray + .right / .left：贴线上方防压线、贵股 4 位价右缘不溢出、双侧不下 fail-closed 跳过")
    func rayAboveLineNoOverflowAndEdgeFallback() {
        let items = [
            RatioLabelItem(ratio: 0.0, price: 1750.00, lineY: 120, lineMinX: 100, lineMaxX: 400, priority: 0),
            RatioLabelItem(ratio: 1.0, price: 9.50, lineY: 60, lineMinX: 100, lineMaxX: 400, priority: 1),
        ]

        let rayRight = DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .ray, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(rayRight.count == 2)
        for row in rayRight {
            #expect(row.priceOrigin.x < row.ratioOrigin.x)
            #expect(row.rowBounds.maxX == Self.frame.maxX - 4) // 贴主图右缘 edgeGap=4
            #expect(Self.frame.contains(row.rowBounds))
        }
        // 贴线上方 lineVerticalGap = 2
        #expect(rayRight[0].rowBounds.maxY == 58)
        #expect(rayRight[1].rowBounds.maxY == 118)

        // .ray + .left 锚在 lineMinX + 4，极近右缘时整体夹回框内
        let rayLeftItems = [
            RatioLabelItem(ratio: 0.0, price: 1750.00, lineY: 80, lineMinX: 100, lineMaxX: 400, priority: 0),
            RatioLabelItem(ratio: 1.0, price: 1700.00, lineY: 200, lineMinX: 380, lineMaxX: 400, priority: 1),
        ]
        let rayLeft = DrawingRatioLabelLayout.layout(
            items: rayLeftItems, mode: .left, subType: .ray, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(rayLeft.count == 2)
        #expect(rayLeft[0].rowBounds.minX == 104 && rayLeft[0].priceOrigin.x < rayLeft[0].ratioOrigin.x)
        #expect(rayLeft[1].rowBounds.maxX == Self.frame.maxX)

        // .ray 顶边不够放线上方 → 改放下方；极矮框双侧都保不住 gap → fail-closed 跳过
        let topEdgeRay = DrawingRatioLabelLayout.layout(
            items: [RatioLabelItem(ratio: 0.0, price: 100.0, lineY: 5, lineMinX: 50, lineMaxX: 400, priority: 0)],
            mode: .right, subType: .ray, mainChartFrame: Self.frame, measure: Self.measure
        )
        #expect(topEdgeRay.count == 1 && topEdgeRay[0].rowBounds.minY == 7) // 5 + 2

        let shortFrame = CGRect(x: 0, y: 0, width: 400, height: 18)
        let squeezedRay = DrawingRatioLabelLayout.layout(
            items: [RatioLabelItem(ratio: 0.0, price: 100.0, lineY: 9, lineMinX: 50, lineMaxX: 400, priority: 0)],
            mode: .right, subType: .ray, mainChartFrame: shortFrame, measure: Self.measure
        )
        #expect(squeezedRay.isEmpty) // 上下都不够 gap + height(12) → 不压线，直接跳过
    }

    @Test("极近比例线碰撞：按关键档优先级抽稀（保留 0.191 / 0.500 / 0.809 隐藏 0.382 / 0.618）且绝不挪离对应横线")
    func closeLinesPriorityCullingWithoutDisplacement() {
        // 黄金率中间 5 档压缩在 27pt 纵高内：rowH=12, padding=1 -> 需 >= 13pt 间距才能共存
        let interiorRatios = GoldenRatioTool.ratios.filter { $0.ratio != 0.0 && $0.ratio != 1.0 }
        let ys: [CGFloat] = [100, 107, 114, 120, 127]
        let items = zip(interiorRatios, ys).map { entry, y in
            RatioLabelItem(
                ratio: entry.ratio,
                price: 100 + entry.ratio * 10,
                lineY: y,
                lineMinX: 50,
                lineMaxX: 150,
                priority: entry.priority
            )
        }
        let placed = DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: Self.measure
        )
        let keptRatios = placed.map(\.ratioText)
        #expect(keptRatios == ["0.191", "0.500", "0.809"])
        #expect(!keptRatios.contains("0.382"))
        #expect(!keptRatios.contains("0.618"))
        // 保留行间距严格 >= 1pt，且每行均未挪离自己的 lineY
        for i in 0..<(placed.count - 1) {
            #expect(placed[i].rowBounds.maxY + 1 <= placed[i + 1].rowBounds.minY)
        }
        for row in placed {
            let src = items.first { DrawingRatioLabelLayout.formatRatio($0.ratio) == row.ratioText }!
            #expect(row.rowBounds.midY == src.lineY)
        }
    }

    @Test("损坏/超限测量 fail-closed：超宽返回 []；负数/NaN/超高跳过单行")
    func malformedAndOversizedFailClosed() {
        let items = [
            RatioLabelItem(ratio: 0.0, price: 100, lineY: 100, lineMinX: 50, lineMaxX: 150, priority: 0),
        ]
        // 宽度超出 frame → []
        let narrow = CGRect(x: 0, y: 0, width: 40, height: 300)
        #expect(DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: narrow, measure: Self.measure
        ).isEmpty)

        // 非法 NaN / 零或负高测量 → 跳过
        let badMeasure: @Sendable (String) -> CGSize = { _ in CGSize(width: 20, height: CGFloat.nan) }
        #expect(DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: badMeasure
        ).isEmpty)

        let zeroHeightMeasure: @Sendable (String) -> CGSize = { _ in CGSize(width: 20, height: 0) }
        #expect(DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: zeroHeightMeasure
        ).isEmpty)

        // 单行高超过框高 → 跳过
        let tallMeasure: @Sendable (String) -> CGSize = { _ in CGSize(width: 20, height: 400) }
        #expect(DrawingRatioLabelLayout.layout(
            items: items, mode: .right, subType: .segment, mainChartFrame: Self.frame, measure: tallMeasure
        ).isEmpty)
    }
}
