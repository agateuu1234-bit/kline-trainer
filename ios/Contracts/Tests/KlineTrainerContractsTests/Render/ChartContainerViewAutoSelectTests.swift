// ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewAutoSelectTests.swift
// Spec: docs/superpowers/specs/2026-08-12-drawing-tools-P1b-autoselect-design.md §5.3（M12）
// 平台门：UIKit-only（Catalyst / 模拟器跑；macOS host swift test 整份不编译）。
// ⚠️ 本文件是本片**唯一**新增的 UIKit-gated 测试 —— 新增即触发 Catalyst 四处基线同步
//    （[[feedback_catalyst_uikit_baseline_four_sync]]，本 task Step 6）。
#if canImport(UIKit)
import Testing
import SwiftUI
import UIKit
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("自动选中 × 渲染态：画线态提交后**本帧**高亮就跟上")
@MainActor
struct ChartContainerViewAutoSelectTests {

    private let bounds = CGRect(x: 0, y: 0, width: 320, height: 480)

    /// 造「一个 engine + 上面板一个真 Coordinator（真 KLineView，已布局出有效 viewport）」。
    /// 结构照抄同目录 `ChartContainerViewDrawingSessionTests.makeRig`（同一份 rig 语义）。
    private func makeRig() -> (TrainingEngine, ChartContainerView.Coordinator, KLineView) {
        let engine = TrainingEngine.preview()
        let c = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let v = KLineView(frame: bounds)
        c.attach(to: v)
        c.rebuildRenderState(bounds: bounds)          // 出真 viewport（candleStep > 0）
        return (engine, c, v)
    }

    /// 主图区内一个**真实可见 candle 上**的可落锚点 = 首根可见 candle 的中心。
    /// ⚠️ 不可用 `mainChartFrame.midX`：preview rig 的可见 slice 只有 1 根，midX 落在右侧 overscroll
    ///    空白区，`xToIndex` 越界会被 fail-closed 校验拒掉（理由与同目录既有 rig 逐字相同）。
    private func mainChartPoint(_ view: KLineView) -> CGPoint {
        let vp = view.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: view.traitCollection.displayScale)
        return CGPoint(x: mapper.indexToX(vp.startIndex) + vp.geometry.candleStep / 2,
                       y: vp.mainChartFrame.midY)
    }

    @Test("M12 的守门测试：画线态点一下 → 落线 + 自动选中，且**本帧** renderState.selectedDrawingID 已是新那条")
    func drawTapUpdatesRenderStateSelectionInSameFrame() throws {
        let (engine, c, v) = makeRig()
        engine.toggleDrawingMode()
        #expect(engine.drawingSession.mode == .draw)

        c.handleDrawingTapForTesting(at: mainChartPoint(v))

        // ① 落线 + 自动选中（经 DrawingEditRouter，路由本身的判据已在 host 测过）
        #expect(engine.drawings.count == 1)
        let newId = try #require(engine.drawings.last?.id)
        #expect(engine.drawingSession.selectedDrawingID == newId)

        // ② **本帧**渲染态就已经跟上 —— 这是 M12 唯一的判别力所在：
        //    handleDrawingTap 开头那次 rebuildRenderState 发生在选中改变**之前**，
        //    不补 `.draw` 分支这一次重建，本帧画出来的还是旧选中（高亮慢一帧）。
        //    ⚠️ 不得改成依赖 SwiftUI observation 顺带刷新：Coordinator 这条直连路径不经
        //       updateUIView，那样等于没有证据。
        #expect(v.renderState.selectedDrawingID == newId,
                "本帧渲染态没跟上 —— `.draw` 分支缺了那一次 rebuildRenderState")
    }

    @Test("A1.5：单次画线（continuousDrawingEnabled == false）提交后同帧选中且切 .select，再点空白仅清选中不画线，再点工具可重画")
    func singleShotDrawTransitionsToSelectAndBlankTapClearsWithoutDrawing() throws {
        let (engine, c, v) = makeRig()
        engine.toggleDrawingMode()
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: engine) == true)

        let vp = v.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: v.traitCollection.displayScale)
        let drawPt = CGPoint(x: mapper.indexToX(vp.startIndex) + vp.geometry.candleStep / 2,
                             y: vp.mainChartFrame.midY)
        let blankPt = CGPoint(x: drawPt.x, y: vp.mainChartFrame.minY + 12)

        // 1) 落锚提交：保持选中且同帧切 .select
        c.handleDrawingTapForTesting(at: drawPt)
        #expect(engine.drawings.count == 1)
        let id1 = try #require(engine.drawings.last?.id)
        #expect(engine.drawingSession.mode == .select)
        #expect(engine.drawingSession.selectedDrawingID == id1)
        #expect(v.renderState.selectedDrawingID == id1)

        // 2) 再点空白：直接取消选中，绝不画新线
        c.handleDrawingTapForTesting(at: blankPt)
        #expect(engine.drawings.count == 1)
        #expect(engine.drawingSession.selectedDrawingID == nil)
        #expect(engine.drawingSession.mode == .select)
        #expect(v.renderState.selectedDrawingID == nil)

        // 3) 再次点空白：仍不画新线
        c.handleDrawingTapForTesting(at: blankPt)
        #expect(engine.drawings.count == 1)
        #expect(engine.drawingSession.selectedDrawingID == nil)

        // 4) 点工具栏重新进入 .draw 并画第二条线
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)
        #expect(engine.drawingSession.mode == .draw)
        c.handleDrawingTapForTesting(at: blankPt)
        #expect(engine.drawings.count == 2)
        let id2 = try #require(engine.drawings.last?.id)
        #expect(id2 != id1)
        #expect(engine.drawingSession.mode == .select)
        #expect(engine.drawingSession.selectedDrawingID == id2)
        #expect(v.renderState.selectedDrawingID == id2)
    }

    @Test("A1.5：单次画线下文字标注点空白定稿，保持气泡选中且同帧切 .select，再点空白才取消选中")
    func singleShotTextCommitByBlankTapKeepsSelectionUntilNextBlankTap() throws {
        let (engine, c, v) = makeRig()
        engine.beginDrawingSession(tool: .text)
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: engine) == true)

        let vp = v.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: v.traitCollection.displayScale)
        let anchorPt = CGPoint(x: mapper.indexToX(vp.startIndex) + vp.geometry.candleStep / 2,
                               y: vp.mainChartFrame.midY)
        let blankPt = CGPoint(x: anchorPt.x, y: vp.mainChartFrame.minY + 12)

        // 1) 点图表起文字创建草稿并输入文字
        c.handleDrawingTapForTesting(at: anchorPt)
        #expect(engine.drawingSession.isTextEditingActive == true)
        engine.drawingSession.updateTextDraft("单次气泡")

        // 2) 点空白定稿：必须提交并保持选中（同次点击不得误判为取消选中），且切入 .select
        c.handleDrawingTapForTesting(at: blankPt)
        #expect(engine.drawings.count == 1)
        let saved = try #require(engine.drawings.last)
        #expect(saved.toolType == .text)
        #expect(saved.text == "单次气泡")
        #expect(engine.drawingSession.isTextEditingActive == false)
        #expect(engine.drawingSession.mode == .select)
        #expect(engine.drawingSession.selectedDrawingID == saved.id)
        #expect(v.renderState.selectedDrawingID == saved.id)

        // 3) 下一次点空白才取消选中，且不产生新文字草稿
        c.handleDrawingTapForTesting(at: blankPt)
        #expect(engine.drawings.count == 1)
        #expect(engine.drawingSession.selectedDrawingID == nil)
        #expect(engine.drawingSession.isTextEditingActive == false)
        #expect(v.renderState.selectedDrawingID == nil)
    }
}
#endif
