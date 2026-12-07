import Testing
@testable import KlineTrainerContracts

@Suite("P5 D210 & D211: TrainingEngine 复盘画线读写、隐藏原线与撤销重做")
@MainActor
struct ReviewDrawingEngineTests {

    private func makeOriginalHLine(id: DrawingID, candleIndex: Int = 2, price: Double = 10) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: candleIndex, price: price)],
            isExtended: false,
            panelPosition: 0
        )
    }

    private func makeReviewPolyline(id: DrawingID) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .polyline,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 1, price: 10),
                DrawingAnchor(period: .m3, candleIndex: 3, price: 11),
                DrawingAnchor(period: .m3, candleIndex: 5, price: 12),
            ],
            isExtended: false,
            panelPosition: 0,
            period: .m3
        )
    }

    private func makeReviewText(id: DrawingID, text: String = "note", locked: Bool = false) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .text,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 2, price: 10.5)],
            isExtended: false,
            panelPosition: 0,
            period: .m3,
            locked: locked,
            text: text,
            fontSize: 14,
            textColorToken: .orange,
            textForm: .plain,
            tailAnchor: nil
        )
    }

    @Test("D16: appendReviewDrawing 拒绝与 original drawings 重名的 id，成功时递增 reviewDrawingsRevision")
    func appendReviewDrawing_rejectsOriginalIdCollisionAndBumpsRevision() {
        let e = TrainingEngine.preview(mode: .review)
        e.injectDrawingsForTesting([makeOriginalHLine(id: "O1")])
        let revBefore = e.reviewDrawingsRevision
        let drawingsRevBefore = e.drawingsRevision

        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "O1", price: 12)) == false)
        #expect(e.reviewDrawings.isEmpty)
        #expect(e.reviewDrawingsRevision == revBefore)

        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "REV1", price: 12)) == true)
        #expect(e.reviewDrawings.count == 1)
        #expect(e.reviewDrawingsRevision == revBefore + 1)
        #expect(e.drawingsRevision == drawingsRevBefore)

        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "REV1", price: 13)) == false)
        #expect(e.reviewDrawings.count == 1)
        #expect(e.reviewDrawingsRevision == revBefore + 1)
    }

    @Test("D210/D211: setReviewOriginalHidden 读写 loadedReviewHiddenIds、不碰 drawings，并支持单步 undo/redo")
    func setReviewOriginalHidden_togglesHiddenIdsAndSupportsUndoRedo() {
        let e = TrainingEngine.preview(mode: .review)
        e.injectDrawingsForTesting([makeOriginalHLine(id: "O1"), makeOriginalHLine(id: "O2", price: 11)])
        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "REV1", price: 12)) == true)
        let drawingsBefore = e.drawings
        let drawingsRevBefore = e.drawingsRevision
        let revBefore = e.reviewDrawingsRevision

        // 非原训练线 id / 非复盘模式拒写
        #expect(e.setReviewOriginalHidden("REV1", hidden: true) == false)
        #expect(e.setReviewOriginalHidden("NOPE", hidden: true) == false)
        #expect(e.loadedReviewHiddenIds.isEmpty)
        #expect(e.reviewDrawingsRevision == revBefore)

        let normal = TrainingEngine.preview(mode: .normal)
        normal.injectDrawingsForTesting([makeOriginalHLine(id: "O1")])
        #expect(normal.setReviewOriginalHidden("O1", hidden: true) == false)

        // 隐藏 O1
        #expect(e.setReviewOriginalHidden("O1", hidden: true) == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.reviewDrawingsRevision == revBefore + 1)
        #expect(e.drawings == drawingsBefore)
        #expect(e.drawingsRevision == drawingsRevBefore)
        #expect(e.canUndoDrawing == true)
        #expect(e.canRedoDrawing == false)

        // 幂等再隐藏：zero-effect（D210 返回 false），不得误清或冲掉撤销栈
        #expect(e.setReviewOriginalHidden("O1", hidden: true) == false)
        #expect(e.reviewDrawingsRevision == revBefore + 1)
        #expect(e.canUndoDrawing == true)

        // Undo 隐藏 -> 恢复可见
        #expect(e.undoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == [])
        #expect(e.reviewDrawingsRevision == revBefore + 2)
        #expect(e.canUndoDrawing == false)
        #expect(e.canRedoDrawing == true)

        // Redo 隐藏 -> 再次隐藏
        #expect(e.redoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.reviewDrawingsRevision == revBefore + 3)

        // 永久显示 O1 也可撤销/重做
        #expect(e.setReviewOriginalHidden("O1", hidden: false) == true)
        #expect(e.loadedReviewHiddenIds == [])
        #expect(e.undoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.redoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == [])
    }

    @Test("D210: 复盘模式下全部编辑 API 允许 reviewDrawings、严格拒绝 original drawings，并支持删线/删节点撤销")
    func reviewMutations_allowReviewDrawingsRejectOriginalsAndSupportUndo() {
        let e = TrainingEngine.preview(mode: .review)
        e.injectDrawingsForTesting([makeOriginalHLine(id: "O1", price: 10), makeReviewText(id: "OT1")])
        let origDrawings = e.drawings
        let origRev = e.drawingsRevision

        let revLine = makeOriginalHLine(id: "R1", candleIndex: 2, price: 20)
        let revPoly = makeReviewPolyline(id: "RP1")
        let revText = makeReviewText(id: "RT1", text: "old")
        #expect(e.appendReviewDrawing(revLine) == true)
        #expect(e.appendReviewDrawing(revPoly) == true)
        #expect(e.appendReviewDrawing(revText) == true)

        // original 一律拒绝
        var style = DrawingDefaultStyle(); style.thickness = 4
        #expect(e.updateDrawingStyle(id: "O1", style: style) == false)
        #expect(e.setDrawingLocked(id: "O1", locked: true) == false)
        #expect(e.updateDrawingAnchor(id: "O1", anchorIndex: 0, anchor: DrawingAnchor(period: .m3, candleIndex: 4, price: 99)) == false)
        #expect(e.updateDrawingAnchors(id: "O1", anchors: [DrawingAnchor(period: .m3, candleIndex: 4, price: 99)]) == false)
        #expect(e.deleteDrawing(id: "O1") == false)
        #expect(e.updateDrawingText(id: "OT1", text: "hacked") == false)
        #expect(e.drawings == origDrawings)
        #expect(e.drawingsRevision == origRev)

        // review 样式 / 锁定 / 锚点 / 文本均可改并入栈
        #expect(e.updateDrawingStyle(id: "R1", style: style) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "R1" })?.thickness == 4)
        #expect(e.undoDrawing() == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "R1" })?.thickness == 1)

        #expect(e.setDrawingLocked(id: "R1", locked: true) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "R1" })?.locked == true)
        #expect(e.deleteDrawing(id: "R1") == false) // 锁定不可删
        #expect(e.setDrawingLocked(id: "R1", locked: false) == true)

        let movedAnchor = DrawingAnchor(period: .m3, candleIndex: 4, price: 25)
        #expect(e.updateDrawingAnchor(id: "R1", anchorIndex: 0, anchor: movedAnchor) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "R1" })?.anchors.first == movedAnchor)

        let newPolyAnchors = [
            DrawingAnchor(period: .m3, candleIndex: 2, price: 15),
            DrawingAnchor(period: .m3, candleIndex: 4, price: 16),
            DrawingAnchor(period: .m3, candleIndex: 6, price: 17),
        ]
        #expect(e.updateDrawingAnchors(id: "RP1", anchors: newPolyAnchors) == true)
        #expect(e.removeDrawingAnchor(id: "RP1", anchorIndex: 1) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RP1" })?.anchors.count == 2)
        #expect(e.undoDrawing() == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RP1" })?.anchors.count == 3)

        #expect(e.updateDrawingText(id: "RT1", text: "updated") == true)
        #expect(e.updateDrawingTextStyle(id: "RT1", fontSize: 18, textColorToken: .blue, textForm: .borderFilled, tailAnchor: DrawingAnchor(period: .m3, candleIndex: 5, price: 11)) == true)
        #expect(e.updateDrawingTextGeometry(id: "RT1", anchor: DrawingAnchor(period: .m3, candleIndex: 3, price: 12), tailAnchor: nil) == true)

        // 删除 review line + 单步撤销恢复原下标
        let revBeforeDelete = e.reviewDrawingsRevision
        #expect(e.deleteDrawing(id: "R1") == true)
        #expect(e.reviewDrawingsRevision == revBeforeDelete + 1)
        #expect(e.reviewDrawings.map(\.id) == ["RP1", "RT1"])
        #expect(e.undoDrawing() == true)
        #expect(e.reviewDrawings.map(\.id) == ["R1", "RP1", "RT1"])
        #expect(e.redoDrawing() == true)
        #expect(e.reviewDrawings.map(\.id) == ["RP1", "RT1"])
        #expect(e.drawings == origDrawings)
    }

    @Test("removeReviewDrawing(at:) 与 setReviewLossy 均清撤销栈并递增 reviewDrawingsRevision")
    func removeReviewDrawingAndSetReviewLossy_clearUndoAndBumpRevision() throws {
        let e = TrainingEngine.preview(mode: .review)
        e.injectDrawingsForTesting([makeOriginalHLine(id: "O1")])
        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "R1", price: 12)) == true)
        #expect(e.setReviewOriginalHidden("O1", hidden: true) == true)
        #expect(e.canUndoDrawing == true)

        let rev1 = e.reviewDrawingsRevision
        e.removeReviewDrawing(at: 0)
        #expect(e.reviewDrawings.isEmpty)
        #expect(e.canUndoDrawing == false)
        #expect(e.reviewDrawingsRevision == rev1 + 1)

        #expect(e.setDrawingLocked(id: "missing", locked: true) == false)
        #expect(e.appendReviewDrawing(makeOriginalHLine(id: "R2", price: 13)) == true)
        #expect(e.canUndoDrawing == true)

        let rev2 = e.reviewDrawingsRevision
        let lossy = try LossyDrawingArray(drawings: [makeOriginalHLine(id: "R3", price: 14)])
        e.setReviewLossy(lossy, hiddenIds: ["O1"])
        #expect(e.reviewDrawings.map(\.id) == ["R3"])
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.canUndoDrawing == false)
        #expect(e.reviewDrawingsRevision == rev2 + 1)
    }

    @Test("P5.1: setAllReviewOriginalsHidden 跨周期全藏/全复、保留既有子集顺序并支持单步撤销/重做与零净变化保护")
    func setAllReviewOriginalsHidden_handlesCrossPeriodBulkHideRestoreAndUndoRedo() {
        let e = TrainingEngine.preview(mode: .review)
        let oM3 = DrawingObject(id: "O_M3", toolType: .horizontal,
                                anchors: [DrawingAnchor(period: .m3, candleIndex: 1, price: 10)],
                                isExtended: false, panelPosition: 0, period: .m3)
        let oM15 = DrawingObject(id: "O_M15", toolType: .horizontal,
                                 anchors: [DrawingAnchor(period: .m15, candleIndex: 2, price: 11)],
                                 isExtended: false, panelPosition: 0, period: .m15)
        let oM60 = DrawingObject(id: "O_M60", toolType: .horizontal,
                                 anchors: [DrawingAnchor(period: .m60, candleIndex: 3, price: 12)],
                                 isExtended: false, panelPosition: 1, period: .m60)
        let oDaily = DrawingObject(id: "O_DAILY", toolType: .horizontal,
                                   anchors: [DrawingAnchor(period: .daily, candleIndex: 0, price: 13)],
                                   isExtended: false, panelPosition: 0, period: .daily)
        let revLine = makeOriginalHLine(id: "REV_KEEP", price: 15)

        // 空原线局 + 非复盘局均零变化早退
        #expect(e.setAllReviewOriginalsHidden(true) == false)
        #expect(e.setAllReviewOriginalsHidden(false) == false)
        let normal = TrainingEngine.preview(mode: .normal)
        normal.injectDrawingsForTesting([oM3])
        #expect(normal.setAllReviewOriginalsHidden(true) == false)

        e.injectDrawingsForTesting([oM3, oM15, oM60, oDaily])
        #expect(e.appendReviewDrawing(revLine) == true)
        #expect(e.setReviewOriginalHidden("O_M15", hidden: true, recordUndo: true) == true)
        let drawingsBefore = e.drawings
        let drawingsRevBefore = e.drawingsRevision
        let reviewBefore = e.reviewDrawings

        // 已有单条隐藏子集 ["O_M15"] 时一键全藏：跨周期全数写入，保留原前缀，递增 revision，不碰 drawings/reviewDrawings
        let revBeforeBulkHide = e.reviewDrawingsRevision
        #expect(e.setAllReviewOriginalsHidden(true) == true)
        #expect(e.loadedReviewHiddenIds == ["O_M15", "O_M3", "O_M60", "O_DAILY"])
        #expect(e.reviewDrawingsRevision == revBeforeBulkHide + 1)
        #expect(e.drawings == drawingsBefore)
        #expect(e.drawingsRevision == drawingsRevBefore)
        #expect(e.reviewDrawings == reviewBefore)
        #expect(e.canUndoDrawing == true)

        // 已全藏再按全藏：零净变化返回 false，不递增 revision、不冲掉撤销栈
        #expect(e.setAllReviewOriginalsHidden(true) == false)
        #expect(e.reviewDrawingsRevision == revBeforeBulkHide + 1)
        #expect(e.canUndoDrawing == true)

        // 单步撤销：精准还原既有单条隐藏子集 ["O_M15"]；redo 重新全藏
        #expect(e.undoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == ["O_M15"])
        #expect(e.reviewDrawingsRevision == revBeforeBulkHide + 2)
        #expect(e.redoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == ["O_M15", "O_M3", "O_M60", "O_DAILY"])

        // 一键恢复全部原线：清空 loadedReviewHiddenIds，单步撤销恢复全藏态，redo 再清空
        let revBeforeRestore = e.reviewDrawingsRevision
        #expect(e.setAllReviewOriginalsHidden(false) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)
        #expect(e.reviewDrawingsRevision == revBeforeRestore + 1)
        #expect(e.undoDrawing() == true)
        #expect(e.loadedReviewHiddenIds == ["O_M15", "O_M3", "O_M60", "O_DAILY"])
        #expect(e.redoDrawing() == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)

        // 已全可见再恢复：零净变化返回 false，不冲掉刚清空的 redo/undo 栈
        #expect(e.setAllReviewOriginalsHidden(false) == false)
        #expect(e.reviewDrawingsRevision == revBeforeRestore + 3)
        #expect(e.canUndoDrawing == true)
    }
}
