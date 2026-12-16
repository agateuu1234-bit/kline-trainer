import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("DrawingStylePanel Portrait Multi-Grid Row Dodging")
struct DrawingStylePanelMultiGridDockTests {

    @Test("2-row templates dock in opposite row against divider edge")
    func twoRowTemplatesDodgeOppositeRow() {
        for template in [MultiGridTemplate.grid2x1, .grid2x2, .grid2x3] {
            for col in 0..<template.columns {
                let topRowPanel = template.panelIds[col]
                let bottomRowPanel = template.panelIds[template.columns + col]

                #expect(
                    DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                        template: template,
                        sourcePanel: topRowPanel
                    ) == MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow)
                )
                #expect(
                    DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                        template: template,
                        sourcePanel: bottomRowPanel
                    ) == MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
                )
            }
        }
    }

    @Test("3-row templates dodge: row 2 -> row 1 bottom, row 1 -> row 0 bottom, row 0 -> row 1 top")
    func threeRowTemplatesDodgeAboveOrBelow() {
        for template in [MultiGridTemplate.grid3x2, .grid3x3] {
            for col in 0..<template.columns {
                let row0Panel = template.panelIds[col]
                let row1Panel = template.panelIds[template.columns + col]
                let row2Panel = template.panelIds[2 * template.columns + col]

                #expect(
                    DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                        template: template,
                        sourcePanel: row0Panel
                    ) == MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow)
                )
                #expect(
                    DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                        template: template,
                        sourcePanel: row1Panel
                    ) == MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
                )
                #expect(
                    DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                        template: template,
                        sourcePanel: row2Panel
                    ) == MultiGridVerticalDockPlacement(targetRow: 1, edge: .bottomOfRow)
                )
            }
        }
    }

    @Test("1-row templates return nil for portrait row docking")
    func oneRowTemplatesReturnNil() {
        #expect(DrawingStylePanelLayout.resolvedPortraitMultiGridDock(template: .grid1x1, sourcePanel: .upper) == nil)
        #expect(DrawingStylePanelLayout.resolvedPortraitMultiGridDock(template: .grid1x2, sourcePanel: .upper) == nil)
        #expect(DrawingStylePanelLayout.resolvedPortraitMultiGridDock(template: .grid1x2, sourcePanel: .lower) == nil)
    }

    @Test("Manual toggle cycles cleanly across row placements and offset math aligns exact row edges")
    func toggleCycleAndOffsetAnchorMath() throws {
        // 2-row toggle & exact anchor math (height 801 -> 400pt rows + 1pt divider)
        let row2Start = MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        let row2Second = DrawingStylePanelLayout.toggledPortraitMultiGridDock(template: .grid2x2, current: row2Start)
        #expect(row2Second == MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow))
        #expect(DrawingStylePanelLayout.toggledPortraitMultiGridDock(template: .grid2x2, current: row2Second) == row2Start)

        let a20 = try #require(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid2x2,
            placement: row2Start,
            containerHeight: 801
        ))
        #expect(a20.edge == .bottomOfRow)
        #expect(abs(a20.anchorY - 400) < 1e-9)

        let a21 = try #require(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid2x2,
            placement: row2Second,
            containerHeight: 801
        ))
        #expect(a21.edge == .topOfRow)
        #expect(abs(a21.anchorY - 401) < 1e-9)

        // 3-row toggle (3 deterministic placements) & exact anchor math (height 902 -> 300pt rows + two 1pt dividers)
        let p0 = MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        let p1 = DrawingStylePanelLayout.toggledPortraitMultiGridDock(template: .grid3x3, current: p0)
        let p2 = DrawingStylePanelLayout.toggledPortraitMultiGridDock(template: .grid3x3, current: p1)
        let p3 = DrawingStylePanelLayout.toggledPortraitMultiGridDock(template: .grid3x3, current: p2)
        #expect(Set([p0, p1, p2]).count == 3)
        #expect(p3 == p0)

        let oRow0Bottom = try #require(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid3x3,
            placement: MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow),
            containerHeight: 902
        ))
        let oRow1Top = try #require(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid3x3,
            placement: MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow),
            containerHeight: 902
        ))
        let oRow1Bottom = try #require(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid3x3,
            placement: MultiGridVerticalDockPlacement(targetRow: 1, edge: .bottomOfRow),
            containerHeight: 902
        ))
        #expect(abs(oRow0Bottom.anchorY - 300) < 1e-9)
        #expect(abs(oRow1Top.anchorY - 301) < 1e-9)
        #expect(abs(oRow1Bottom.anchorY - 601) < 1e-9)

        // Fail-closed invalid inputs
        #expect(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid1x2,
            placement: p0,
            containerHeight: 800
        ) == nil)
        #expect(DrawingStylePanelLayout.portraitMultiGridDockOffset(
            template: .grid3x3,
            placement: p0,
            containerHeight: 0
        ) == nil)
    }
}
