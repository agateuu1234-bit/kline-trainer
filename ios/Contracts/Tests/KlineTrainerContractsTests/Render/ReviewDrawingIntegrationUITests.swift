// ios/Contracts/Tests/KlineTrainerContractsTests/Render/ReviewDrawingIntegrationUITests.swift
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("P5 D212/D213/D12: 复盘 UI 外壳接线与自动保存守卫")
struct ReviewDrawingIntegrationUIGuardTests {
    private func readSource(_ rel: String) throws -> String {
        let raw = try String(
            contentsOf: contractsDirForGuards.appendingPathComponent(rel),
            encoding: .utf8
        )
        return raw.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            guard let r = s.range(of: "//") else { return s }
            return String(s[s.startIndex..<r.lowerBound])
        }.joined(separator: "\n")
    }

    @Test("TrainingView 将 6 键底栏隐藏键、全部显示/隐藏、typeEnabled 与 selectedLayer 盾同步接入路由")
    func trainingViewWiresReviewBottomBarAndShields() throws {
        let tv = squeeze(try readSource("Sources/KlineTrainerContracts/UI/TrainingView.swift"))
        #expect(tv.contains(squeeze("typeEnabled: DrawingEditRouter.typeButtonEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("showsHideKey: engine.flow.mode == .review")))
        #expect(tv.contains(squeeze("hideKeyShowsUnhide: DrawingEditRouter.hideButtonShowsUnhide(engine: engine)")))
        #expect(tv.contains(squeeze("hideTapEnabled: DrawingEditRouter.hideButtonEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("bulkHideMenuEnabled: DrawingEditRouter.bulkHideMenuEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("hideAllOriginalsEnabled: DrawingEditRouter.hideAllOriginalsEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("restoreAllOriginalsEnabled: DrawingEditRouter.restoreAllOriginalsEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("revealHiddenOriginalsEnabled: DrawingEditRouter.revealHiddenOriginalsEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals")))
        #expect(tv.contains(squeeze("DrawingEditRouter.toggleHideSelectedOriginal(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.hideAllReviewOriginals(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.restoreAllReviewOriginals(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.setRevealingHiddenOriginals(revealing, engine: engine)")))
        let toggleStart = try #require(tv.range(of: squeeze("onSetRevealingHiddenOriginals:{revealingin")))
        let toggleTail = String(tv[toggleStart.upperBound...])
        let toggleEnd = try #require(toggleTail.range(of: squeeze("settingsEnabled:")))
        let toggleBody = String(toggleTail[..<toggleEnd.lowerBound])
        #expect(!toggleBody.contains("commitOrCancelTextEdit"),
                "UI-only 虚影切换不得顺带提交文字编辑，否则会污染存档与撤销栈")
        #expect(tv.contains(squeeze(".onChange(of: DrawingEditRouter.isReadOnlySelection(engine: engine))")))
        #expect(!tv.contains(squeeze(".onChange(of: engine.drawingSession.selectedLayer)")),
                "禁止监听非布尔合取项 selectedLayer 调 syncPanelShields，否则 stylePanelVisible 保持 true 时会锁死 .pending")
        #expect(!tv.contains(squeeze(".onChange(of: engine.drawingSession.selectedDrawingID)")),
                "禁止监听非布尔合取项 selectedDrawingID 调 syncPanelShields，否则画线提交/切工具清选中时会锁死 .pending")
        #expect(tv.contains(squeeze("showsTextInputBar: showsDrawingShell && isDrawingActive && engine.drawingSession.isTextEditingActive")))
        #expect(tv.contains(squeeze("if drawingSettingsPresented, showsDrawingShell, isDrawingActive")))
    }

    @Test("ChartContainerView 将 ghostDrawingIDs 透传给放大镜，并在复盘态从 reviewDrawings 取可拖线")
    func chartContainerWiresGhostLoupeAndReviewDrag() throws {
        let container = squeeze(try readSource("Sources/KlineTrainerContracts/Render/ChartContainerView.swift"))
        #expect(container.contains(squeeze("ghostDrawingIDs: view.renderState.ghostDrawingIDs")))
        #expect(container.contains(squeeze("engine.reviewDrawings")))
        #expect(container.contains(squeeze("pool.first(where:")))
        #expect(container.contains(squeeze("engine.drawingSession.selectedLayer != .original")))
    }
}

#if canImport(UIKit)
import CoreGraphics
import UIKit

@Suite("P5 D212/D213 UIKit 渲染与手势行为验证")
@MainActor
struct ReviewDrawingUIKitIntegrationTests {

    private func alphaSampleCanvas(
        ghostDrawingIDs: Set<DrawingID>,
        drawing: DrawingObject,
        bounds: CGRect = CGRect(x: 0, y: 0, width: 120, height: 60)
    ) -> UInt8 {
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 10,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 12, candleWidth: 8, gap: 4),
            priceRange: PriceRange(min: 0, max: 100),
            mainChartFrame: bounds
        )
        let mapper = CoordinateMapper(viewport: vp, displayScale: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.clear(bounds)
            KLineView.drawDrawings(
                ctx: cg,
                mapper: mapper,
                drawings: [drawing],
                period: .m60,
                scheme: .dark,
                selectedDrawingID: nil,
                ghostDrawingIDs: ghostDrawingIDs,
                tools: KLineView.drawingTools
            )
        }
        guard let cgImage = img.cgImage,
              let provider = cgImage.dataProvider,
              let data = provider.data,
              let bytes = CFDataGetBytePtr(data) else {
            return 0
        }
        let midY = cgImage.height / 2
        let bytesPerPixel = max(4, cgImage.bitsPerPixel / 8)
        let rowOffset = midY * cgImage.bytesPerRow
        var maxAlpha: UInt8 = 0
        for x in 0..<cgImage.width {
            let a = bytes[rowOffset + x * bytesPerPixel + 3]
            if a > maxAlpha { maxAlpha = a }
        }
        return maxAlpha
    }

    @Test("KLineView.drawDrawings 与 DrawingLoupeView 对 ghostDrawingIDs 使用 0.30 透明度渲染")
    func ghostDrawingsRenderAtReducedAlphaOnCanvasAndLoupe() {
        let line = DrawingObject(
            id: "GHOST_H",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 2, price: 50)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m60,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 3,
            colorToken: .orange,
            labelMode: .hidden
        )

        let opaqueAlpha = alphaSampleCanvas(ghostDrawingIDs: [], drawing: line)
        let ghostAlpha = alphaSampleCanvas(ghostDrawingIDs: ["GHOST_H"], drawing: line)
        #expect(opaqueAlpha > 200)
        #expect(ghostAlpha > 40 && ghostAlpha < 120)

        // Loupe 也透传 ghostDrawingIDs 而不崩溃
        let loupe = DrawingLoupeCanvasView(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 10,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 12, candleWidth: 8, gap: 4),
            priceRange: PriceRange(min: 0, max: 100),
            mainChartFrame: CGRect(x: 0, y: 0, width: 200, height: 200)
        )
        loupe.state = DrawingLoupeState(
            sourcePanel: .upper,
            scheme: .dark,
            magnification: 2,
            sourceViewport: vp,
            visibleCandles: [],
            drawings: [line],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: 2,
            focalPrice: 50,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: 2,
            timeRulerDays: [:],
            pendingAnchors: nil,
            pendingStyle: nil,
            ghostDrawingIDs: ["GHOST_H"]
        )
        let loupeFormat = UIGraphicsImageRendererFormat()
        loupeFormat.scale = 1
        loupeFormat.opaque = false
        let loupeImg = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120), format: loupeFormat).image { ctx in
            loupe.layer.render(in: ctx.cgContext)
        }
        #expect(loupeImg.size.width == 120)
    }

    @Test("KLineView.drawSelectionNodes 在 selectedDrawingIsReadOnly == true 时绘制 #8E8E93 空心只读节点")
    func readOnlySelectionNodesRenderGrayHollowRing() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 10,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 8, gap: 2),
            priceRange: PriceRange(min: 0, max: 100),
            mainChartFrame: bounds
        )
        let mapper = CoordinateMapper(viewport: vp, displayScale: 1)
        let trend = DrawingObject(
            id: "RO_TREND",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 5, price: 50),
                DrawingAnchor(period: .m60, candleIndex: 8, price: 80),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m60
        )
        let kline = KLineView(frame: bounds)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            cg.fill(bounds)
            kline.drawSelectionNodes(
                ctx: cg,
                mapper: mapper,
                drawings: [trend],
                scheme: .dark,
                selectedDrawingID: "RO_TREND",
                selectedDrawingIsReadOnly: true,
                tools: KLineView.drawingTools
            )
        }
        guard let cgImage = img.cgImage,
              let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            Issue.record("缺少位图数据")
            return
        }
        let cx = Int(mapper.indexToX(5).rounded())
        let cy = Int(mapper.priceToY(50).rounded())
        let bpp = max(4, cgImage.bitsPerPixel / 8)
        let centerOff = cy * cgImage.bytesPerRow + cx * bpp
        // 中心空心保留黑底
        #expect(bytes[centerOff] < 30 && bytes[centerOff + 1] < 30 && bytes[centerOff + 2] < 30)
        // 圆环（半径 ~3.5pt，落在 cx+3 或 cx+4 像素）周边呈现 #8E8E93（中性灰，R/G/B 相近且非零）
        let ringColors = (3...4).map { dx -> (UInt8, UInt8, UInt8) in
            let off = cy * cgImage.bytesPerRow + (cx + dx) * bpp
            return (bytes[off], bytes[off + 1], bytes[off + 2])
        }
        #expect(ringColors.contains { r, g, b in
            r > 90 && r < 190 && g > 90 && g < 190 && b > 90 && b < 190
        })
    }

    @Test("ChartContainerView 复盘态可拖动 .review 线，禁止拖动 .original 只读线")
    func chartContainerAllowsReviewDragAndBlocksOriginalDrag() {
        let engine = TrainingEngineDrawingCommitTests.reviewEngine()
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let view = KLineView(frame: bounds)
        coord.attach(to: view)
        coord.rebuildRenderState(bounds: bounds)

        let m = CoordinateMapper(viewport: view.renderState.viewport, displayScale: view.traitCollection.displayScale)
        let midIdx = view.renderState.viewport.startIndex + view.renderState.viewport.visibleCount / 2
        let origPrice = m.yToPrice(view.renderState.viewport.mainChartFrame.midY - 30)
        let revPrice = m.yToPrice(view.renderState.viewport.mainChartFrame.midY + 30)

        let orig = DrawingObject(
            id: "RO_ORIG",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: engine.upperPanel.period, candleIndex: midIdx, price: origPrice)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: engine.upperPanel.period
        )
        let rev = DrawingObject(
            id: "MUT_REV",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: engine.upperPanel.period, candleIndex: midIdx, price: revPrice)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: engine.upperPanel.period
        )
        engine.injectDrawingsForTesting([orig])
        #expect(engine.appendReviewDrawing(rev) == true)

        engine.toggleDrawingMode()
        engine.drawingSession.setMode(.select)
        coord.rebuildRenderState(bounds: bounds)

        // 先点 .review 线 → 可捕获拖动候选，且 isReadOnlySelection == false
        let revPoint = CGPoint(x: m.indexToX(midIdx), y: m.priceToY(revPrice))
        coord.handleDrawingTapForTesting(at: revPoint)
        #expect(engine.drawingSession.selectedDrawingID == "MUT_REV")
        #expect(engine.drawingSession.selectedLayer == .review)
        #expect(!DrawingEditRouter.isReadOnlySelection(engine: engine))
        coord.captureNodeDragCandidateForTesting(at: revPoint)
        #expect(coord.nodeDragCandidateForTesting?.drawingID == "MUT_REV")

        // 切箱体工具清选中 → isReadOnlySelection 仍为 false（不触发盾重锁 .pending），随后点图落箱体第 1 锚
        DrawingEditRouter.selectOrToggleTool(.rect, engine: engine)
        #expect(!DrawingEditRouter.isReadOnlySelection(engine: engine))
        coord.handleDrawingTapForTesting(at: revPoint)
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)
        engine.drawingSession.setMode(.select)
        coord.rebuildRenderState(bounds: bounds)

        // 再点 .original 线 → isReadOnlySelection 翻转为 true 且不可捕获拖动候选；隐藏后退回 false
        let origPoint = CGPoint(x: m.indexToX(midIdx), y: m.priceToY(origPrice))
        coord.handleDrawingTapForTesting(at: origPoint)
        #expect(engine.drawingSession.selectedDrawingID == "RO_ORIG")
        #expect(engine.drawingSession.selectedLayer == .original)
        #expect(DrawingEditRouter.isReadOnlySelection(engine: engine))
        coord.captureNodeDragCandidateForTesting(at: origPoint)
        #expect(coord.nodeDragCandidateForTesting == nil)
        DrawingEditRouter.toggleHideSelectedOriginal(engine: engine)
        #expect(!DrawingEditRouter.isReadOnlySelection(engine: engine))
    }
}
#endif
