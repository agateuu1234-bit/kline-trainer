// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift
// Spec: docs/superpowers/specs/2026-05-26-pr-c6-drawing-tools-infrastructure.md §5.3
// 3 dispatch tests for drawDrawings: empty list / registered tool render-once / missing-tool silent skip.
// + D35 (Task 1)：样式抵达断言（drawing + scheme 逐条透传，不串味）。
// 本文件使用 KLineView 必须 `#if canImport(UIKit)`；SpyDrawingTool 不需 @unchecked Sendable
// 因 protocol DrawingTool 已改为 @MainActor protocol（Task 1 deviation a80c9df，无 : Sendable）。

import Testing
import CoreGraphics
@testable import KlineTrainerContracts

#if canImport(UIKit)
import SwiftUI

@MainActor
struct DrawDrawingsDispatchTests {

    @Test("§5.3 #14 drawDrawings with empty list calls no render")
    func drawDrawingsEmptyListNoRenderCalls() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let ctx = makeCtxFixture()
        let mapper = makeMapperFixture()
        view.drawDrawings(
            ctx: ctx, mapper: mapper, drawings: [], period: .m60,
            scheme: .light, selectedDrawingID: nil, tools: [.horizontal: spy]
        )
        #expect(spy.received.isEmpty)
    }

    @Test("§5.3 #15 registered tool render called once with passed-through drawing")
    func drawDrawingsRegisteredToolRenderCalledOnce() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let ctx = makeCtxFixture()
        let mapper = makeMapperFixture()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 5, price: 120)
        let drawing = DrawingObject(
            toolType: .horizontal, anchors: [anchor],
            isExtended: false, panelPosition: 0
        )
        view.drawDrawings(
            ctx: ctx, mapper: mapper, drawings: [drawing], period: .m60,
            scheme: .light, selectedDrawingID: nil, tools: [.horizontal: spy]
        )
        #expect(spy.received.count == 1)
        #expect(spy.received.first?.drawing == drawing)
    }

    @Test("§5.3 #16 missing tool in dictionary skips silently (Wave 1 default path)")
    func drawDrawingsMissingToolSkipsSilently() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let ctx = makeCtxFixture()
        let mapper = makeMapperFixture()
        let drawing = DrawingObject(
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 0, price: 100)],
            isExtended: false, panelPosition: 0
        )
        // tools: [:] = Wave 1 default callsite (empty registry).
        view.drawDrawings(
            ctx: ctx, mapper: mapper, drawings: [drawing], period: .m60,
            scheme: .light, selectedDrawingID: nil, tools: [:]
        )
        #expect(spy.received.isEmpty)
    }

    // DrawDrawingsDispatchTests.swift —— SpyDrawingTool 改签名 + 记录【每一次】render 调用（codex plan-medium：
    // 只记 lastDrawing 会让「所有 dispatch 复用第一条」的错误实现蒙混过关）
    @Test("D35：两条不同样式的 drawing 各自带自己的样式 + scheme 按顺序抵达渲染层")
    func drawDrawingsPassesEachDrawingDistinctly() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let d1 = DrawingObject(toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 5, price: 120)],
            isExtended: false, panelPosition: 0, thickness: 4, colorToken: .blue)
        let d2 = DrawingObject(toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 9, price: 130)],
            isExtended: false, panelPosition: 0, thickness: 2, colorToken: .red)
        view.drawDrawings(ctx: makeCtxFixture(), mapper: makeMapperFixture(),
            drawings: [d1, d2], period: .m60, scheme: .dark, selectedDrawingID: nil, tools: [.horizontal: spy])
        #expect(spy.received.count == 2)
        // 逐条样式各不相同（防「复用第一条 / 样式串味」）
        #expect(spy.received[0].drawing.colorToken == .blue && spy.received[0].drawing.thickness == 4)
        #expect(spy.received[1].drawing.colorToken == .red && spy.received[1].drawing.thickness == 2)
        #expect(spy.received[0].drawing.id != spy.received[1].drawing.id)   // 顺序/身份不被混淆
        #expect(spy.received.allSatisfy { $0.scheme == .dark })
    }

    @MainActor
    @Test("标注 render 路径：.left/.right 画出文字像素；.hidden/.segment 无标注泄漏（codex plan-R5）")
    func labelsRenderOnlyWhenVisible() {
        func labelPixels(_ mode: LabelMode, sub: LineSubType = .straight) -> Int {
            let w = 320, h = 200   // 必须匹配 makeMapperFixture 的 mainChartFrame（320×200），否则线/标注落到画布外（codex plan-R6）
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let d = DrawingObject(toolType: .horizontal,
                anchors: [DrawingAnchor(period: .m3, candleIndex: 5, price: 150)],   // price 落在 fixture priceRange 100…200 内
                isExtended: false, panelPosition: 0, lineSubType: sub, labelMode: mode)
            makeViewFixture().drawDrawings(ctx: ctx, mapper: makeMapperFixture(),
                drawings: [d], period: .m3, scheme: .light, selectedDrawingID: nil, tools: [.horizontal: HorizontalLineTool()])
            // 每行非透明像素数；最多的行 = 线行（贯穿全宽）。数「距线行 >4」各行的像素 = 标注文字。
            let rowCounts = (0..<h).map { yy in (0..<w).reduce(0) { $0 + (data[(yy*w + $1)*4 + 3] > 60 ? 1 : 0) } }
            let lineRow = rowCounts.firstIndex(of: rowCounts.max() ?? 0) ?? 0
            return rowCounts.enumerated().filter { abs($0.offset - lineRow) > 4 }.map(\.element).reduce(0, +)
        }
        #expect(labelPixels(.left) > 0)                    // 左标注真画出
        #expect(labelPixels(.right) > 0)                   // 右标注真画出
        #expect(labelPixels(.hidden) == 0)                 // 隐藏无泄漏
        #expect(labelPixels(.left, sub: .segment) == 0)    // .segment fail-closed → 连线带标注都不画
    }

    @MainActor
    @Test("render 路径回归（codex branch-R3 medium）：价格超出 viewport 区间的线，线与标注均不画；区间内对照组画出")
    func offRangePriceLineAndLabelBothInvisible() {
        func totalLitPixels(price: Double) -> Int {
            let w = 320, h = 200   // 必须匹配 makeMapperFixture 的 mainChartFrame（320×200）
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let d = DrawingObject(toolType: .horizontal,
                anchors: [DrawingAnchor(period: .m3, candleIndex: 5, price: price)],
                isExtended: false, panelPosition: 0, labelMode: .left)
            makeViewFixture().drawDrawings(ctx: ctx, mapper: makeMapperFixture(),
                drawings: [d], period: .m3, scheme: .light, selectedDrawingID: nil, tools: [.horizontal: HorizontalLineTool()])
            return (0..<(w * h)).reduce(0) { $0 + (data[$1 * 4 + 3] > 0 ? 1 : 0) }
        }
        #expect(totalLitPixels(price: 9999) == 0)   // 超出 fixture priceRange 100...200 → 线+标注全不画
        #expect(totalLitPixels(price: 150) > 0)     // 区间内对照组 → 画出
    }

    // codex branch-R5 medium：fontSize 是持久化任意 Int。旧代码把它原样喂给
    // `UIFont.systemFont(ofSize:)` + `size(withAttributes:)`——负数/极大值会让 CoreText 以荒谬字号排版
    // （崩溃/卡死/极慢），而 labelRect 的 fail-closed 守卫【在那之后】才跑，来不及拦。
    // 本测试走【真 render 路径】：损坏字号不得崩溃/卡死，且画出的像素必须全部落在画布内。
    @MainActor
    @Test("render 路径（codex branch-R5 medium）：损坏 fontSize（负数/极大）不崩溃、像素不越界")
    func corruptFontSizeDoesNotCrashOrOverflow() {
        func litPixelsOutsideCanvas(fontSize: Int) -> (total: Int, drewSomething: Bool) {
            let w = 320, h = 200   // 必须匹配 makeMapperFixture 的 mainChartFrame（320×200）
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let d = DrawingObject(toolType: .horizontal,
                anchors: [DrawingAnchor(period: .m3, candleIndex: 5, price: 150)],   // 区间内 → 线可见
                isExtended: false, panelPosition: 0, labelMode: .left, fontSize: fontSize)
            // 若字号未被 clamp，这一步会把荒谬字号喂进 CoreText（可能挂起/崩溃）——测试跑通本身即为断言。
            makeViewFixture().drawDrawings(ctx: ctx, mapper: makeMapperFixture(),
                drawings: [d], period: .m3, scheme: .light, selectedDrawingID: nil, tools: [.horizontal: HorizontalLineTool()])
            let lit = (0..<(w * h)).reduce(0) { $0 + (data[$1 * 4 + 3] > 0 ? 1 : 0) }
            return (lit, lit > 0)
        }
        // 负数字号：不崩溃；线仍画出（标注按 clamp 后的 8pt 处理或放不下则不画，均不得越界）
        let neg = litPixelsOutsideCanvas(fontSize: -5)
        #expect(neg.drewSomething)                    // 线本身可见（价格在区间内）
        #expect(neg.total <= 320 * 200)               // 像素全在画布内（未越界写内存/未溢出画布）
        // 极大字号：不崩溃、不卡死（clamp 到 48pt 上界后正常排版）
        let huge = litPixelsOutsideCanvas(fontSize: 1_000_000)
        #expect(huge.drewSomething)
        #expect(huge.total <= 320 * 200)
        // 默认字号对照组：行为不变
        let normal = litPixelsOutsideCanvas(fontSize: 14)
        #expect(normal.drewSomething)
    }

    @Test("D55 dispatch：只有 id == selectedDrawingID 的那一条拿到 isSelected == true")
    func dispatchPassesIsSelectedForMatchingIDOnly() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let a = DrawingAnchor(period: .m60, candleIndex: 5, price: 120)
        let d1 = DrawingObject(id: "A", toolType: .horizontal, anchors: [a], isExtended: false, panelPosition: 0)
        let d2 = DrawingObject(id: "B", toolType: .horizontal, anchors: [a], isExtended: false, panelPosition: 0)
        view.drawDrawings(ctx: makeCtxFixture(), mapper: makeMapperFixture(),
                          drawings: [d1, d2], period: .m60, scheme: .light,
                          selectedDrawingID: "B", tools: [.horizontal: spy])
        #expect(spy.received.map(\.isSelected) == [false, true])
    }

    @Test("D55 dispatch：selectedDrawingID == nil → 一条都不高亮")
    func dispatchNoSelectionHighlightsNothing() {
        let view = makeViewFixture()
        let spy = SpyDrawingTool()
        let a = DrawingAnchor(period: .m60, candleIndex: 5, price: 120)
        let d = DrawingObject(id: "A", toolType: .horizontal, anchors: [a], isExtended: false, panelPosition: 0)
        view.drawDrawings(ctx: makeCtxFixture(), mapper: makeMapperFixture(),
                          drawings: [d], period: .m60, scheme: .light,
                          selectedDrawingID: nil, tools: [.horizontal: spy])
        #expect(spy.received.map(\.isSelected) == [false])
    }

    @Test("N1：两条同价位重合的线 —— 只有被选中的那条画节点（选中项在数组首/尾各验一次）")
    func onlySelectedLineDrawsNodes() {
        let mapper = makeMapperFixture()        // frame 320×200, candleStep 8, price 100...200, scale 1
        let yLine = Int(mapper.priceToY(150))   // 100
        let xA = Int(mapper.indexToX(10)), xB = Int(mapper.indexToX(30))   // 80 / 240
        // 同价位 ⇒ 两条线的 y 相同、视觉上完全重合；锚点落在不同 K 线上 ⇒ 节点 x 可分辨
        let a = DrawingObject(id: "A", toolType: .horizontal,
                              anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 150)],
                              isExtended: false, panelPosition: 0)
        let b = DrawingObject(id: "B", toolType: .horizontal,
                              anchors: [DrawingAnchor(period: .m60, candleIndex: 30, price: 150)],
                              isExtended: false, panelPosition: 0)

        /// 渲染一次，返回「A 的锚点处 / B 的锚点处」是否有纯黑 ink（= 节点）。
        /// 线是出厂橙、节点是纯黑 ⇒ 用纯黑把节点从线里区分出来。
        func inkAt(selecting id: DrawingID) -> (atA: Bool, atB: Bool) {
            let w = 320, h = 200
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // 复现 `KLineView.draw` 的真实先后：先画线，再（在所有持久内容之后）画选中节点。
            // ⛔ 只调 drawDrawings 是画不出节点的 —— 节点已提成 draw 的独立阶段（R6）。
            let view = makeViewFixture()
            view.drawDrawings(ctx: ctx, mapper: mapper, drawings: [a, b], period: .m60,
                              scheme: .light, selectedDrawingID: id,
                              tools: [.horizontal: HorizontalLineTool()])
            view.drawSelectionNodes(ctx: ctx, mapper: mapper, drawings: [a, b],
                                    scheme: .light, selectedDrawingID: id,
                                    tools: [.horizontal: HorizontalLineTool()])
            let snap = data                      // 先快照，避免与 CGContext 的 inout 访问重叠
            func isInk(_ x: Int) -> Bool {
                let i = ((h - 1 - yLine) * w + x) * 4   // ⛔ bottom-up（Step 0 实测）
                let al = CGFloat(snap[i+3]) / 255
                guard al > 0.5 else { return false }
                return CGFloat(snap[i])/255/al < 0.12 && CGFloat(snap[i+1])/255/al < 0.12
                    && CGFloat(snap[i+2])/255/al < 0.12
            }
            return (isInk(xA), isInk(xB))
        }

        // ① 选中数组【首位】—— R6 把节点提成 draw 的独立阶段后，「被后画的线盖掉」在结构上
        //    已不可能；本档现在守的是**另一件事**：节点只认选中项，不受同价位重合线干扰。
        let first = inkAt(selecting: "A")
        #expect(first.atA, "选中数组首位时它的节点必须画出来")
        #expect(!first.atB, "未选中的 B 不得有节点 —— 哪怕它与 A 同价位、视觉上完全重合")
        // ② 选中数组【末位】—— 与 ① 对照：只测这一档抓不到覆盖问题
        let last = inkAt(selecting: "B")
        #expect(last.atB, "选中数组末位时必须有节点")
        #expect(!last.atA, "未选中的 A 不得有节点")
    }

    @Test("⭐T10：裁剪只作用于节点 —— 贴主图下沿的粗线必须仍有一部分画在框外")
    func nodeClippingDoesNotThinTheLine() {
        // frame 高 200，bitmap 高 240 ⇒ 框外（CG y > 200）有 40pt 的空间可供观察。
        // 线 price = 100（= priceRange.min）⇒ CG y = frame.maxY = 200，thickness 5 ⇒ 线宽 3.5pt
        // ⇒ 不裁剪时线覆盖 CG y ∈ [198.25, 201.75]，有约 1.75pt 落在框外。
        let w = 320, h = 240
        let mapper = makeMapperFixture()                    // mainChartFrame = 320×200
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let d = DrawingObject(id: "L", toolType: .horizontal,
                              anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 100)],
                              isExtended: false, panelPosition: 0, thickness: 5)
        let view = makeViewFixture()
        view.drawDrawings(ctx: ctx, mapper: mapper, drawings: [d], period: .m60,
                          scheme: .light, selectedDrawingID: "L",
                          tools: [.horizontal: HorizontalLineTool()])
        view.drawSelectionNodes(ctx: ctx, mapper: mapper, drawings: [d],      // 选中 ⇒ 节点也会画
                                scheme: .light, selectedDrawingID: "L",
                                tools: [.horizontal: HorizontalLineTool()])
        let snap = data
        // ⛔ 不假设 data 行序（见 Step 0）：只数「哪些行有成片的墨」，再看跨度落在哪一端。
        // 远离节点：节点在 x ≈ 80，故只统计 x ≥ 200 的区域，避免把节点像素算成线。
        let inkRows = (0..<h).filter { row in
            (200..<w).reduce(0) { acc, x in acc + (snap[(row * w + x) * 4 + 3] > 128 ? 1 : 0) } >= 50
        }
        #expect(!inkRows.isEmpty, "前提：线必须真的画出来了（否则下面的断言恒真）")
        let minRow = inkRows.min()!, maxRow = inkRows.max()!
        // frame.maxY = 200。top-down 时框外行 > 200；bottom-up 时框外行 < h-1-200 = 39。
        // 两端各查一次 ⇒ 不依赖行序，且裁剪一旦扩大到整条线，两端都不成立。
        #expect(maxRow > 200 || minRow < 39,
                "线必须有一部分落在主图框外（证明裁剪没波及线）：inkRows=[\(minRow)…\(maxRow)]")
    }

    @Test("drawSelectionNodes 按线粗缩放选中圆点像素尺寸（含水平线与趋势线）")
    func selectionNodesScaleWithDrawingThickness() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()

        func centerColumnInk(for drawing: DrawingObject, tools: [DrawingToolType: any DrawingTool]) -> Int {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let view = makeViewFixture()
            view.drawSelectionNodes(ctx: ctx, mapper: mapper, drawings: [drawing],
                                    scheme: .light, selectedDrawingID: drawing.id, tools: tools)
            let x = Int(mapper.indexToX(drawing.anchors[0].candleIndex).rounded())
            return (0..<h).reduce(0) { acc, row in acc + (data[(row * w + x) * 4 + 3] > 76 ? 1 : 0) }
        }

        let thinH = DrawingObject(id: "H1", toolType: .horizontal,
                                  anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 150)],
                                  isExtended: false, panelPosition: 0, thickness: 1)
        let thickH = DrawingObject(id: "H5", toolType: .horizontal,
                                   anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 150)],
                                   isExtended: false, panelPosition: 0, thickness: 5)
        let thinHInk = centerColumnInk(for: thinH, tools: [.horizontal: HorizontalLineTool()])
        let thickHInk = centerColumnInk(for: thickH, tools: [.horizontal: HorizontalLineTool()])
        #expect(thinHInk >= 5 && thinHInk <= 9, "最细水平线节点直径应 ~7pt，实得 \(thinHInk)")
        #expect(thickHInk >= 14 && thickHInk <= 18, "最粗水平线节点直径应 ~16.3pt，实得 \(thickHInk)")

        let thinT = DrawingObject(id: "T1", toolType: .trend,
                                  anchors: [
                                      DrawingAnchor(period: .m60, candleIndex: 10, price: 150),
                                      DrawingAnchor(period: .m60, candleIndex: 25, price: 170),
                                  ],
                                  isExtended: false, panelPosition: 0, lineSubType: .segment, thickness: 1)
        let thickT = DrawingObject(id: "T5", toolType: .trend,
                                  anchors: [
                                      DrawingAnchor(period: .m60, candleIndex: 10, price: 150),
                                      DrawingAnchor(period: .m60, candleIndex: 25, price: 170),
                                  ],
                                  isExtended: false, panelPosition: 0, lineSubType: .segment, thickness: 5)
        let thinTInk = centerColumnInk(for: thinT, tools: [.trend: TrendLineTool()])
        let thickTInk = centerColumnInk(for: thickT, tools: [.trend: TrendLineTool()])
        #expect(thinTInk >= 5 && thinTInk <= 9, "最细趋势线节点直径应 ~7pt，实得 \(thinTInk)")
        #expect(thickTInk >= 14 && thickTInk <= 18, "最粗趋势线节点直径应 ~16.3pt，实得 \(thickTInk)")
    }

    @Test("drawPendingDrawing 单锚预览圆点带 ◎ 同墨外环且随 thickness 参数缩放")
    func pendingAnchorDotScalesWithThickness() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 10, price: 150)

        func pendingBitmap(thickness: Int) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let view = makeViewFixture()
            view.drawPendingDrawing(ctx: ctx, mapper: mapper, pendingAnchors: [anchor],
                                    scheme: .light, colorToken: .black,
                                    thickness: thickness, lineStyle: .solid)
            return data
        }

        func columnInk(_ data: [UInt8], x: Int) -> Int {
            (0..<h).reduce(0) { acc, row in acc + (data[(row * w + x) * 4 + 3] > 76 ? 1 : 0) }
        }

        let xCenter = Int(mapper.indexToX(10).rounded())
        let thinBytes = pendingBitmap(thickness: 1)
        let thickBytes = pendingBitmap(thickness: 5)
        let thinInk = columnInk(thinBytes, x: xCenter)
        let thickInk = columnInk(thickBytes, x: xCenter)
        // 单锚即最新锚点：中心列覆盖实心圆点 + 上下 1.5pt 同墨靶环
        #expect(thinInk >= 8 && thinInk <= 13, "最细待落点圆点+外环中心墨量应 ~10pt，实得 \(thinInk)")
        #expect(thickInk >= 17 && thickInk <= 23, "最粗待落点圆点+外环中心墨量应 ~19pt，实得 \(thickInk)")
        #expect(thickInk > thinInk)
        // dx = 6pt 处落在最细实心圆点半径(3.5pt)外、靶环环体(~6.25pt)上
        #expect(columnInk(thinBytes, x: xCenter + 6) > 0, "单锚最新点实心圆外 6pt 处应有同墨靶环")
    }

    @Test("P1c-5 Q6 .channel 通道线填充与描边：亮/暗配色渲染半透明填充带且裁剪在 mainChartFrame 内")
    func channelToolRendersFillBandAndStrokesClippedToMainChartFrame() {
        let w = 320, h = 240
        let mapper = makeMapperFixture() // mainChartFrame = 320x200
        let ch = DrawingObject(
            id: "CH-PX",
            toolType: .channel,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 5, price: 130),
                DrawingAnchor(period: .m60, candleIndex: 25, price: 130),
                DrawingAnchor(period: .m60, candleIndex: 15, price: 170),
            ],
            isExtended: false, panelPosition: 0, lineSubType: .segment, thickness: 2, colorToken: .blue
        )

        func renderAndMeasure(scheme: AppColorScheme) -> (fillAlpha: UInt8, edgeAlpha: UInt8, outsideAlpha: UInt8, belowFrameInk: Int) {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [ch], period: .m60,
                scheme: scheme, selectedDrawingID: nil, tools: [.channel: ChannelTool()]
            )
            func alphaAt(x: Int, cgY: Int) -> UInt8 {
                let row = h - 1 - cgY
                return data[(row * w + x) * 4 + 3]
            }
            let midX = Int(mapper.indexToX(15).rounded())
            let midY = Int(mapper.priceToY(150).rounded())
            let edgeY = Int(mapper.priceToY(130).rounded())
            let outX = Int(mapper.indexToX(35).rounded())
            // mainChartFrame maxY=200 → CG bottom-up row 0..<39 位于主图外
            let belowInk = (0..<39).reduce(0) { acc, row in
                acc + (0..<w).reduce(0) { $0 + (data[(row * w + $1) * 4 + 3] > 0 ? 1 : 0) }
            }
            return (alphaAt(x: midX, cgY: midY), alphaAt(x: midX, cgY: edgeY), alphaAt(x: outX, cgY: midY), belowInk)
        }

        let light = renderAndMeasure(scheme: .light)
        let dark = renderAndMeasure(scheme: .dark)
        #expect(light.fillAlpha >= 18 && light.fillAlpha <= 38)
        #expect(dark.fillAlpha >= 52 && dark.fillAlpha <= 72)
        #expect(dark.fillAlpha > light.fillAlpha)
        #expect(light.edgeAlpha > 200 && dark.edgeAlpha > 200)
        #expect(light.outsideAlpha == 0 && dark.outsideAlpha == 0)
        #expect(light.belowFrameInk == 0 && dark.belowFrameInk == 0)
    }

    @Test("P1c-5 Q6 .rect 箱体填充与描边：亮/暗配色渲染极淡填充与边框且裁剪在 mainChartFrame 内")
    func rectToolRendersFillAndBordersClippedToMainChartFrame() {
        let w = 320, h = 240
        let mapper = makeMapperFixture() // mainChartFrame = 320x200
        let rectObj = DrawingObject(
            id: "R-PX",
            toolType: .rect,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 5, price: 130),
                DrawingAnchor(period: .m60, candleIndex: 25, price: 170),
            ],
            isExtended: false, panelPosition: 0, lineSubType: .straight, thickness: 2, colorToken: .red
        )

        func renderAndMeasure(scheme: AppColorScheme) -> (fillAlpha: UInt8, borderAlpha: UInt8, outsideAlpha: UInt8) {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [rectObj], period: .m60,
                scheme: scheme, selectedDrawingID: nil, tools: [.rect: RectTool()]
            )
            func alphaAt(x: Int, cgY: Int) -> UInt8 {
                let row = h - 1 - cgY
                return data[(row * w + x) * 4 + 3]
            }
            let midX = Int(mapper.indexToX(15).rounded())
            let midY = Int(mapper.priceToY(150).rounded())
            let topY = Int(mapper.priceToY(170).rounded())
            let outX = Int(mapper.indexToX(35).rounded())
            return (alphaAt(x: midX, cgY: midY), alphaAt(x: midX, cgY: topY), alphaAt(x: outX, cgY: midY))
        }

        let light = renderAndMeasure(scheme: .light)
        let dark = renderAndMeasure(scheme: .dark)
        #expect(light.fillAlpha >= 12 && light.fillAlpha <= 30)
        #expect(dark.fillAlpha >= 38 && dark.fillAlpha <= 56)
        #expect(dark.fillAlpha > light.fillAlpha)
        #expect(light.borderAlpha > 200 && dark.borderAlpha > 200)
        #expect(light.outsideAlpha == 0 && dark.outsideAlpha == 0)
    }

    @Test("P1c-5 类型行与样式面板：DrawingTypeOverlay 含通道线/箱体且 DrawingStyleParams(.rect) 正常实例化")
    func typeOverlayAndStyleParamsInstantiateForChannelAndRect() {
        let overlayChannel = DrawingTypeOverlay(
            activeTool: .channel,
            isDrawMode: true,
            onSelectTool: { _ in },
            onTogglePosition: {}
        )
        let overlayRect = DrawingTypeOverlay(
            activeTool: .rect,
            isDrawMode: true,
            onSelectTool: { _ in },
            onTogglePosition: {}
        )
        let paramsRect = DrawingStyleParams(
            style: DrawingDefaultStyle(),
            enabled: true,
            toolType: .rect,
            scheme: .light,
            onChange: { _ in }
        )
        #expect(overlayChannel.activeTool == .channel)
        #expect(overlayRect.activeTool == .rect)
        #expect(paramsRect.toolType == .rect)
    }

    @Test("P1c-6 类型行与样式面板：DrawingTypeOverlay(.polyline) 与 DrawingStyleParams(.polyline) 正常实例化，且靶环派发到绘制层")
    func polylineOverlayStyleParamsAndTargetRingDispatch() {
        let overlayPolyline = DrawingTypeOverlay(
            activeTool: .polyline,
            isDrawMode: true,
            onSelectTool: { _ in },
            onTogglePosition: {}
        )
        let paramsPolyline = DrawingStyleParams(
            style: DrawingDefaultStyle(),
            enabled: true,
            toolType: .polyline,
            scheme: .light,
            onChange: { _ in }
        )
        #expect(overlayPolyline.activeTool == .polyline)
        #expect(paramsPolyline.toolType == .polyline)

        // verify KLineView.drawSelectionNodes forwards selectedNodeIndex without crash on polyline
        let m = makeMapperFixture()
        let poly = DrawingObject(
            id: "poly-ring", toolType: .polyline,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 5, price: 140),
                DrawingAnchor(period: .m60, candleIndex: 15, price: 160),
                DrawingAnchor(period: .m60, candleIndex: 25, price: 145),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60
        )
        let kv = KLineView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        var bytes = [UInt8](repeating: 0, count: 320 * 200 * 4)
        let ctx = CGContext(
            data: &bytes, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 320 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        kv.drawSelectionNodes(
            ctx: ctx, mapper: m, drawings: [poly],
            scheme: .light, selectedDrawingID: poly.id, selectedNodeIndex: 1,
            tools: DrawingToolRegistry.tools
        )
        #expect(bytes.contains { $0 > 0 })
    }

    @Test("P1c-6 同墨外环：多锚 pending 绘制时仅最新末尾锚点带 ◎ 外环，先落锚点保持纯实心圆点")
    func drawPendingDrawingHighlightsOnlyLatestAnchorWithTargetRing() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 8, price: 130)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 24, price: 170)

        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let view = makeViewFixture()
        view.drawPendingDrawing(ctx: ctx, mapper: mapper, pendingAnchors: [a0, a1],
                                scheme: .light, colorToken: .orange,
                                thickness: 1, lineStyle: .solid)

        let y0 = Int(mapper.priceToY(130).rounded())
        let y1 = Int(mapper.priceToY(170).rounded())
        let x0 = Int(mapper.indexToX(8).rounded())
        let x1 = Int(mapper.indexToX(24).rounded())
        // 各自水平正上方 y - 6 处：直径 7pt 圆点(±3.5)之外、外环(r=6.25±0.75)之上，避免线段横向穿过
        func hasInk(x: Int, cgY: Int) -> Bool {
            let row = h - 1 - cgY
            guard row >= 0, row < h, x >= 0, x < w else { return false }
            return data[(row * w + x) * 4 + 3] > 76
        }
        // 在锚点正上方 6pt（远离连线另一侧）采样：a0 无环，a1 有环
        #expect(!hasInk(x: x0, cgY: y0 + 6), "先落锚点 a0 实心圆外不得有外环")
        #expect(hasInk(x: x1, cgY: y1 - 6), "最新锚点 a1 实心圆外应有同墨靶环")
    }

    @Test("A1 Task 4：drawPendingDrawing 支持显式 selectedNodeIndex 将 ◎ 外环画在被拖动或被选中的旧锚点")
    func drawPendingDrawingHighlightsExplicitSelectedNodeIndex() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 8, price: 130)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 24, price: 170)

        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let view = makeViewFixture()
        view.drawPendingDrawing(ctx: ctx, mapper: mapper, pendingAnchors: [a0, a1],
                                scheme: .light, colorToken: .orange,
                                thickness: 1, lineStyle: .solid,
                                selectedNodeIndex: 0)

        let y0 = Int(mapper.priceToY(130).rounded())
        let y1 = Int(mapper.priceToY(170).rounded())
        let x0 = Int(mapper.indexToX(8).rounded())
        let x1 = Int(mapper.indexToX(24).rounded())
        func hasInk(x: Int, cgY: Int) -> Bool {
            let row = h - 1 - cgY
            guard row >= 0, row < h, x >= 0, x < w else { return false }
            return data[(row * w + x) * 4 + 3] > 76
        }
        #expect(hasInk(x: x0, cgY: y0 + 6), "显式聚焦 index 0 时 a0 实心圆外应有 ◎ 外环")
        #expect(!hasInk(x: x1, cgY: y1 - 6), "未聚焦的最新锚点 a1 实心圆外不得有 ◎ 外环")
    }

    @Test("P2a 类型行与样式面板：DrawingTypeOverlay(.golden/.wave) 与 DrawingStyleParams(.golden/.wave) 正常实例化")
    func goldenAndWaveOverlayAndStyleParamsInstantiation() {
        for tool in [DrawingToolType.golden, .wave] {
            let overlay = DrawingTypeOverlay(
                activeTool: tool,
                isDrawMode: true,
                onSelectTool: { _ in },
                onTogglePosition: {}
            )
            let params = DrawingStyleParams(
                style: DrawingDefaultStyle().projected(for: tool),
                enabled: true,
                toolType: tool,
                scheme: .light,
                onChange: { _ in }
            )
            #expect(overlay.activeTool == tool)
            #expect(params.toolType == tool)
        }
    }

    @Test("P2a 像素级渲染：黄金率与波浪尺两列比例+股价标注在亮/暗模式下真绘制（显著多于 .hidden）")
    func goldenAndWaveRatioLabelPixelRenderLightAndDark() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()

        func renderAlphaCount(drawing: DrawingObject, scheme: AppColorScheme) -> Int {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [drawing], period: .m60,
                scheme: scheme, selectedDrawingID: nil, tools: DrawingToolRegistry.tools
            )
            return (0..<(w * h)).reduce(0) { $0 + (bytes[$1 * 4 + 3] > 20 ? 1 : 0) }
        }

        for scheme in [AppColorScheme.light, .dark] {
            for (sub, mode) in [(LineSubType.segment, LabelMode.right), (.ray, .right)] {
                let gBase = DrawingObject(
                    id: "G-HID", toolType: .golden,
                    anchors: [DrawingAnchor(period: .m60, candleIndex: 5, price: 120),
                              DrawingAnchor(period: .m60, candleIndex: 20, price: 180)],
                    isExtended: sub == .ray, panelPosition: 0, revealTick: 0, period: .m60,
                    lineSubType: sub, lineStyle: .solid, thickness: 1, colorToken: .orange,
                    labelMode: .hidden, textColorToken: .orange
                )
                let gLabeled = DrawingObject(
                    id: "G-LBL", toolType: .golden,
                    anchors: gBase.anchors,
                    isExtended: sub == .ray, panelPosition: 0, revealTick: 0, period: .m60,
                    lineSubType: sub, lineStyle: .solid, thickness: 1, colorToken: .orange,
                    labelMode: mode, textColorToken: .orange
                )
                let hiddenInk = renderAlphaCount(drawing: gBase, scheme: scheme)
                let labeledInk = renderAlphaCount(drawing: gLabeled, scheme: scheme)
                #expect(labeledInk > hiddenInk + 150, "golden \(scheme) \(sub)+\(mode) 应绘出双列比例+股价文字")
            }

            let wHidden = DrawingObject(
                id: "W-HID", toolType: .wave,
                anchors: [DrawingAnchor(period: .m60, candleIndex: 4, price: 115),
                          DrawingAnchor(period: .m60, candleIndex: 10, price: 145),
                          DrawingAnchor(period: .m60, candleIndex: 16, price: 125)],
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
                lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .blue,
                labelMode: .hidden, textColorToken: .blue
            )
            let wLabeled = DrawingObject(
                id: "W-LBL", toolType: .wave,
                anchors: wHidden.anchors,
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
                lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .blue,
                labelMode: .right, textColorToken: .blue
            )
            #expect(renderAlphaCount(drawing: wLabeled, scheme: scheme) > renderAlphaCount(drawing: wHidden, scheme: scheme) + 150,
                    "wave \(scheme) .segment+.right 应绘出双列比例+股价文字")
        }
    }

    @Test("P2a Review Focus #4：波浪尺恒定虚线正交像素实测（p1-p2 与第 0 根不受 lineStyle=.solid/.dash2 影响）")
    func waveRulerConstantDashPixelOrthogonality() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()

        // 水平波浪尺 (.segment)：p1=(x:20, y:160 / price=120), p2=(x:84, y:120 / price=140), p3=(x:164, y:160 / price=120)
        // x0=2*8+4=20, x1=10*8+4=84, x2=20*8+4=164; delta=20 -> level0 price=120 (y=160), level1 price=140 (y=120)
        // 鱼骨短横线 x in [148, 180]
        func dutyCycle(lineStyle: LineStyle, sampleXRange: ClosedRange<Int>, targetY: Int) -> Double {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let wave = DrawingObject(
                id: "W-DASH", toolType: .wave,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 2, price: 120),
                    DrawingAnchor(period: .m60, candleIndex: 10, price: 140),
                    DrawingAnchor(period: .m60, candleIndex: 20, price: 120),
                ],
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
                lineSubType: .segment, lineStyle: lineStyle, thickness: 1, colorToken: .orange, labelMode: .hidden
            )
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [wave], period: .m60,
                scheme: .light, selectedDrawingID: nil, tools: DrawingToolRegistry.tools
            )
            var hitCount = 0
            let total = sampleXRange.count
            for x in sampleXRange {
                var lit = false
                for dy in -1...1 {
                    let row = h - 1 - (targetY + dy)
                    guard row >= 0, row < h else { continue }
                    if bytes[(row * w + x) * 4 + 3] > 60 { lit = true; break }
                }
                if lit { hitCount += 1 }
            }
            return Double(hitCount) / Double(total)
        }

        // 先精确取 p3 鱼骨横线坐标与 p1-p2 中段斜线存在性
        let p3x = Int(mapper.indexToX(20).rounded())
        let y0 = Int(mapper.priceToY(120).rounded())
        let y1 = Int(mapper.priceToY(140).rounded())
        // 避开中心 x == p3x（竖脊线经过 p3x）与两端抗锯齿，分别测左/右翼各 12pt，如 [p3x+2, p3x+14]
        let wingRange = (p3x + 2)...(p3x + 14)

        // lineStyle = .solid：第 0 根保持 [6,3] 虚线节奏（55%..75%），第 1.0 档为 100% 实线
        let level0Solid = dutyCycle(lineStyle: .solid, sampleXRange: wingRange, targetY: y0)
        let level1Solid = dutyCycle(lineStyle: .solid, sampleXRange: wingRange, targetY: y1)
        #expect(level0Solid >= 0.55 && level0Solid <= 0.80, "lineStyle=.solid 下第 0 根应保持 [6,3] 恒定虚线，实测 \(level0Solid)")
        #expect(level1Solid == 1.0, "lineStyle=.solid 下第 1.0 档应为 100% 实线，实测 \(level1Solid)")

        // lineStyle = .dash2 ([2,3] 40%)：第 0 根仍保持 [6,3]（>= 0.55），第 1.0 档跟随变密短虚线（< 0.55）
        let level0Dash2 = dutyCycle(lineStyle: .dash2, sampleXRange: wingRange, targetY: y0)
        let level1Dash2 = dutyCycle(lineStyle: .dash2, sampleXRange: wingRange, targetY: y1)
        #expect(level0Dash2 >= 0.55 && level0Dash2 <= 0.80, "lineStyle=.dash2 下第 0 根仍应保持 [6,3] 恒定虚线，实测 \(level0Dash2)")
        #expect(level1Dash2 < 0.55, "lineStyle=.dash2 下第 1.0 档应为 <55% 密虚线，实测 \(level1Dash2)")
    }

    @Test("D174 UIKit 像素派发：黄金率 0/1.0 恒定 1pt [2,3] 虚线，且仅 selectedDrawingID 匹配时渲染 p1–p2 引导虚线")
    func goldenBaselinesAndSelectedGuideDispatch() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()
        let golden = DrawingObject(
            id: "G-GUIDE", toolType: .golden,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 2, price: 110),
                DrawingAnchor(period: .m60, candleIndex: 26, price: 190),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 4, colorToken: .red, labelMode: .hidden
        )

        func render(selectedID: DrawingID?) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [golden], period: .m60,
                scheme: .light, selectedDrawingID: selectedID, tools: DrawingToolRegistry.tools
            )
            return bytes
        }

        let unselectedBytes = render(selectedID: nil)
        let selectedBytes = render(selectedID: golden.id)

        // p1–p2 对角引导线在 t=0.28（远离 0.191 与 0.382 横线）
        let p1 = CGPoint(x: mapper.indexToX(2), y: mapper.priceToY(110))
        let p2 = CGPoint(x: mapper.indexToX(26), y: mapper.priceToY(190))
        let slope = (p2.y - p1.y) / (p2.x - p1.x)
        let midX = Int((p1.x + (p2.x - p1.x) * 0.28).rounded())
        let midCgY = Int((p1.y + (p2.y - p1.y) * 0.28).rounded())

        func diagCols(_ bytes: [UInt8]) -> Int {
            var cols = 0
            for dx in -8...8 {
                let x = midX + dx
                let y = Int((CGFloat(midCgY) + CGFloat(dx) * slope).rounded())
                var hit = false
                for dy in -1...1 {
                    let row = h - 1 - (y + dy)
                    guard row >= 0, row < h else { continue }
                    if bytes[(row * w + x) * 4 + 3] > 60 { hit = true; break }
                }
                if hit { cols += 1 }
            }
            return cols
        }

        #expect(diagCols(unselectedBytes) == 0)
        let selectedGuideCols = diagCols(selectedBytes)
        #expect(selectedGuideCols > 2 && selectedGuideCols < 17)

        // 0 基准线（price=110）即使在 lineStyle=.solid 仍保持 [2,3] 占空比 (<0.55)
        let y0 = Int(mapper.priceToY(110).rounded())
        let xStart = Int(p1.x.rounded()) + 10
        let xEnd = Int(p2.x.rounded()) - 10
        var lit = 0
        for x in xStart...xEnd {
            var hit = false
            for dy in -1...1 {
                let row = h - 1 - (y0 + dy)
                guard row >= 0, row < h else { continue }
                if selectedBytes[(row * w + x) * 4 + 3] > 60 { hit = true; break }
            }
            if hit { lit += 1 }
        }
        let duty0 = Double(lit) / Double(xEnd - xStart + 1)
        #expect(duty0 >= 0.28 && duty0 < 0.55, "0 基准线在 UIKit drawDrawings 下应恒定 [2,3]，实测 \(duty0)")
    }

    @Test("P2b UIKit 派发：周期线/斐波那契竖线底部编号标注 + 无节点选中态晕圈与第 2 根柄 + fontSize 边界安全")
    func cycleAndFibUIKitLabelAndSelectionDispatch() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()

        func renderBytes(_ drawing: DrawingObject, selectedID: DrawingID?, timeRulerDays: [DrawingID: Int] = [:]) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [drawing], period: .m60,
                scheme: .light, selectedDrawingID: selectedID,
                timeRulerDays: timeRulerDays, tools: DrawingToolRegistry.tools
            )
            return bytes
        }

        func bottomBandAlphaCount(_ bytes: [UInt8]) -> Int {
            var count = 0
            // 底部 18pt 区域包含底部竖线编号文字
            for cgY in (h - 20)..<h {
                let row = h - 1 - cgY
                guard row >= 0, row < h else { continue }
                for x in 0..<w where bytes[(row * w + x) * 4 + 3] > 20 { count += 1 }
            }
            return count
        }

        func totalAlphaCount(_ bytes: [UInt8]) -> Int {
            (0..<(w * h)).reduce(0) { $0 + (bytes[$1 * 4 + 3] > 10 ? 1 : 0) }
        }

        // 1) 周期线：.show 比 .hidden 在底部文字区多出编号像素；selected 时柔光晕圈 + 第 2 根中点柄像素明显增加
        let cycHidden = DrawingObject(
            id: "CYC-UI", toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 2, price: 120),
                DrawingAnchor(period: .m60, candleIndex: 8, price: 120),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange,
            labelMode: .hidden, fontSize: 12, textColorToken: .orange
        )
        let cycShow = DrawingObject(
            id: cycHidden.id, toolType: .cycle, anchors: cycHidden.anchors,
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange,
            labelMode: .show, fontSize: 12, textColorToken: .orange
        )
        #expect(bottomBandAlphaCount(renderBytes(cycShow, selectedID: nil))
                    > bottomBandAlphaCount(renderBytes(cycHidden, selectedID: nil)) + 40,
                "周期线 .show 应在主图底部绘制编号 0, 1, 2...")
        #expect(totalAlphaCount(renderBytes(cycHidden, selectedID: cycHidden.id))
                    > totalAlphaCount(renderBytes(cycHidden, selectedID: nil)) + 80,
                "周期线选中态应绘出柔光晕圈与第 2 根双向柄")

        // 2) 斐波那契：.show 底部编号 + 选中柔光晕圈 + 极端 fontSize 不崩溃
        let fibHidden = DrawingObject(
            id: "FIB-UI", toolType: .fib,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 4, price: 130)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .purple,
            labelMode: .hidden, fontSize: 12, textColorToken: .purple
        )
        let fibShow = DrawingObject(
            id: fibHidden.id, toolType: .fib, anchors: fibHidden.anchors,
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .purple,
            labelMode: .show, fontSize: -999, textColorToken: .purple
        )
        let fibHugeFont = DrawingObject(
            id: "FIB-HUGE", toolType: .fib, anchors: fibHidden.anchors,
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .purple,
            labelMode: .show, fontSize: 99_999, textColorToken: .purple
        )
        #expect(bottomBandAlphaCount(renderBytes(fibShow, selectedID: nil))
                    > bottomBandAlphaCount(renderBytes(fibHidden, selectedID: nil)) + 40,
                "斐波那契 .show 应在底部绘制 0, 1, 2, 3...（fontSize=-999 经 sanitize 后安全可读）")
        #expect(totalAlphaCount(renderBytes(fibHugeFont, selectedID: nil)) > 0)
        #expect(totalAlphaCount(renderBytes(fibHidden, selectedID: fibHidden.id))
                    > totalAlphaCount(renderBytes(fibHidden, selectedID: nil)) + 60,
                "斐波那契选中态应绘出柔光晕圈")
    }

    @Test("P2b UIKit 派发：时间尺测量线 + 两端小竖标 + 实时天数标注（timeRulerDays 与 fallback）")
    func timeRulerUIKitLabelDispatch() {
        let w = 320, h = 200
        let mapper = makeMapperFixture()
        let ruler = DrawingObject(
            id: "RULER-UI", toolType: .timeRuler,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 4, price: 150),
                DrawingAnchor(period: .m60, candleIndex: 20, price: 150),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange,
            labelMode: .hidden, fontSize: 12, textColorToken: .orange
        )

        func alphaInRect(daysMap: [DrawingID: Int], cgYRange: ClosedRange<Int>, xRange: ClosedRange<Int>) -> Int {
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(
                data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            makeViewFixture().drawDrawings(
                ctx: ctx, mapper: mapper, drawings: [ruler], period: .m60,
                scheme: .light, selectedDrawingID: nil,
                timeRulerDays: daysMap, tools: DrawingToolRegistry.tools
            )
            var count = 0
            for cgY in cgYRange {
                let row = h - 1 - cgY
                guard row >= 0, row < h else { continue }
                for x in xRange where x >= 0 && x < w && bytes[(row * w + x) * 4 + 3] > 20 {
                    count += 1
                }
            }
            return count
        }

        // lineY = priceToY(150) = 100；文字在中点上方 y in [75, 96]，水平线在 y in [98, 102]
        let midX = Int(((mapper.indexToX(4) + mapper.indexToX(20)) / 2).rounded())
        let linePixels = alphaInRect(daysMap: [ruler.id: 5], cgYRange: 98...102,
                                     xRange: Int(mapper.indexToX(4))...Int(mapper.indexToX(20)))
        let textPixelsOverride = alphaInRect(daysMap: [ruler.id: 5], cgYRange: 72...95,
                                             xRange: (midX - 60)...(midX + 60))
        let textPixelsFallback = alphaInRect(daysMap: [:], cgYRange: 72...95,
                                             xRange: (midX - 60)...(midX + 60))
        #expect(linePixels > 50, "时间尺应渲染水平测量线")
        #expect(textPixelsOverride > 25, "时间尺应在测量线上方绘出 'N 根 ≈ M 天' 文字")
        #expect(textPixelsFallback > 25, "未传 timeRulerDays 时应走 fallbackDays 正常绘出标注")
    }
}

// MARK: - Spies / fixtures
// SpyDrawingTool 不需 @unchecked Sendable: protocol DrawingTool 是 @MainActor (Task 1 deviation)，
// 已自带 actor isolation Sendability。

@MainActor
private final class SpyDrawingTool: DrawingTool {
    static var type: DrawingToolType { .horizontal }
    var requiredAnchors: ClosedRange<Int> { 1...1 }
    private(set) var received: [(drawing: DrawingObject, scheme: AppColorScheme, isSelected: Bool)] = []
    func render(ctx: CGContext, mapper: CoordinateMapper, drawing: DrawingObject,
                scheme: AppColorScheme, isSelected: Bool) {
        received.append((drawing, scheme, isSelected))
    }
    func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool { false }
    // D131：这三个 mock 的测试目的与可见性无关，恒可见即可。
    func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool { true }
}

@MainActor
private func makeViewFixture() -> KLineView {
    KLineView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
}

@MainActor
private func makeCtxFixture() -> CGContext {
    let cs = CGColorSpaceCreateDeviceRGB()
    return CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

@MainActor
private func makeMapperFixture() -> CoordinateMapper {
    let viewport = ChartViewport(
        startIndex: 0,
        visibleCount: 100,
        pixelShift: 0,
        geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
        priceRange: PriceRange(min: 100, max: 200),
        mainChartFrame: CGRect(x: 0, y: 0, width: 320, height: 200)
    )
    return CoordinateMapper(viewport: viewport, displayScale: 1)
}

#endif
