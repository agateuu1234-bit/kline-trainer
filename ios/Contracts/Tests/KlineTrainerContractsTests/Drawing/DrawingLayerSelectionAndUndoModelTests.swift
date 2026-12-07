import Testing
@testable import KlineTrainerContracts

@Suite("D209 & D211: DrawingLayer 选中层与 HiddenIdsDelta 模型")
@MainActor
struct DrawingLayerSelectionAndUndoModelTests {
    @Test("D209: setSelection/setCommittedSelection/clearSelection 原子维护 selectedLayer")
    func selectionLayerLifecycle() {
        let s = DrawingSession()
        #expect(s.selectedLayer == nil)
        s.activate(tool: .horizontal)
        s.setMode(.select)
        s.setSelection(id: "orig-1", panel: .upper, layer: .original)
        #expect(s.selectedDrawingID == "orig-1")
        #expect(s.selectedPanel == .upper)
        #expect(s.selectedLayer == .original)

        s.setMode(.draw)
        s.setCommittedSelection(id: "rev-1", panel: .lower, layer: .review)
        #expect(s.selectedDrawingID == "rev-1")
        #expect(s.selectedPanel == .lower)
        #expect(s.selectedLayer == .review)

        s.clearSelection()
        #expect(s.selectedDrawingID == nil)
        #expect(s.selectedPanel == nil)
        #expect(s.selectedLayer == nil)
    }

    @Test("D209: revealingHiddenOriginals 默认 false，resetReviewRevealOverride 重置")
    func revealOverrideReset() {
        let s = DrawingSession()
        #expect(s.revealingHiddenOriginals == false)
        s.setRevealingHiddenOriginals(true)
        #expect(s.revealingHiddenOriginals == true)
        s.resetReviewRevealOverride()
        #expect(s.revealingHiddenOriginals == false)
    }

    @Test("D211: DrawingUndoEntry 支持仅 hiddenOriginalIdsDelta 且保留既有参数顺序与默认值")
    func hiddenIdsUndoEntry() {
        let delta = DrawingUndoEntry.HiddenIdsDelta(before: ["o1"], after: ["o1", "o2"])
        let entry = DrawingUndoEntry(
            drawingsDelta: nil,
            isUndone: false,
            defaultDelta: nil,
            textDefaultDelta: nil,
            hiddenOriginalIdsDelta: delta
        )
        #expect(entry.drawingsDelta == nil)
        #expect(entry.hiddenOriginalIdsDelta == delta)
        #expect(entry.isUndone == false)
    }
}
