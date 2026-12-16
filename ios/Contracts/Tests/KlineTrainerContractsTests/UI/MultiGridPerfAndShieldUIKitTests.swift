#if canImport(UIKit)
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("WP-A6 9-Pane Perf Governance, Custom SubChart Capacity & Drawing Shields UIKit Tests")
struct MultiGridPerfAndShieldUIKitTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func make9PeriodEngine(
        paneMode: PaneDisplayMode = .multiGrid(.grid3x3),
        activePanel: PanelId = .upper,
        count: Int = 240
    ) -> TrainingEngine {
        let order = PeriodPaneConfig.allPeriodsSmallToLarge
        var allCandles: [Period: [KLineCandle]] = [:]
        allCandles[.m1] = (0..<count).map { idx in
            KLineCandle(
                period: .m1,
                datetime: Int64(idx) * 60,
                open: 100,
                high: 102,
                low: 98,
                close: 100 + Double(idx % 5),
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
        for p in order where p != .m1 {
            let groupSize: Int
            switch p {
            case .m1: groupSize = 1
            case .m3: groupSize = 2
            case .m5: groupSize = 4
            case .m15: groupSize = 6
            case .m30: groupSize = 8
            case .m60: groupSize = 12
            case .daily: groupSize = 20
            case .weekly: groupSize = 40
            case .monthly: groupSize = 80
            }
            var list: [KLineCandle] = []
            var start = 0
            while start < count {
                let end = min(count - 1, start + groupSize - 1)
                list.append(
                    KLineCandle(
                        period: p,
                        datetime: Int64(end) * 60,
                        open: 100,
                        high: 103,
                        low: 97,
                        close: 100 + Double(end % 7),
                        volume: Int64(1000 * (end - start + 1)),
                        amount: nil,
                        ma66: nil,
                        bollUpper: nil,
                        bollMid: nil,
                        bollLower: nil,
                        macdDiff: nil,
                        macdDea: nil,
                        macdBar: nil,
                        globalIndex: nil,
                        endGlobalIndex: end
                    )
                )
                start = end + 1
            }
            allCandles[p] = list
        }
        return TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: count - 1),
            allCandles: allCandles,
            maxTick: count - 1,
            initialTick: count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialSessionPeriodOrder: order,
            initialPaneMode: paneMode,
            initialActivePanel: activePanel,
            initialSinglePaneReturnSide: .lower,
            initialMultiGridConfig: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        )
    }

    @Test("9-pane redraw isolation: panning 1 cell increments only its renderBuildCountForTesting")
    func ninePaneRedrawIsolation() {
        let engine = Self.make9PeriodEngine(paneMode: .multiGrid(.grid3x3))
        let cellBounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        var views: [PanelId: KLineView] = [:]
        var coords: [PanelId: ChartContainerView.Coordinator] = [:]

        for slot in MultiGridTemplate.grid3x3.panelIds {
            let v = KLineView(frame: cellBounds)
            let c = ChartContainerView.Coordinator(panel: slot, engine: engine)
            c.attach(to: v)
            c.sync(panel: slot, engine: engine, view: v)
            c.rebuildRenderState(bounds: cellBounds)
            views[slot] = v
            coords[slot] = c
        }

        let initialCounts = Dictionary(uniqueKeysWithValues: MultiGridTemplate.grid3x3.panelIds.map {
            ($0, coords[$0]!.renderBuildCountForTesting)
        })
        for slot in MultiGridTemplate.grid3x3.panelIds {
            #expect(initialCounts[slot] == 1)
        }

        // Pan only `.upper` cell -> `.upper` rebuilds, other 8 cells skip redundant RenderStateBuilder.make
        _ = engine.reduce(.panStarted, on: .upper)
        _ = engine.reduce(.offsetApplied(deltaPixels: 24), on: .upper)
        _ = engine.reduce(.panEnded(velocity: 0), on: .upper)

        for slot in MultiGridTemplate.grid3x3.panelIds {
            guard let v = views[slot], let c = coords[slot] else { continue }
            c.rebuildRenderState(bounds: cellBounds)
            if slot == .upper {
                #expect(c.renderBuildCountForTesting > initialCounts[slot]!)
            } else {
                #expect(c.renderBuildCountForTesting == initialCounts[slot]!)
            }
            _ = v
        }
    }

    @Test("9-pane CrosshairSyncBridge synchronizes all 9 cells and clears cleanly")
    func ninePaneCrosshairSyncBridge() {
        let engine = Self.make9PeriodEngine(paneMode: .multiGrid(.grid3x3))
        let bridge = CrosshairSyncBridge()
        var owner: PanelId?
        let cellBounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        let slots = MultiGridTemplate.grid3x3.panelIds
        var views: [PanelId: KLineView] = [:]
        var coords: [PanelId: ChartContainerView.Coordinator] = [:]

        func syncAll() {
            for slot in slots {
                guard let v = views[slot], let c = coords[slot] else { continue }
                c.syncCrosshairBridge(panel: slot, bridge: bridge)
                c.sync(panel: slot, engine: engine, view: v, crosshairOwner: owner, setCrosshairOwner: { owner = $0 })
                c.rebuildRenderState(bounds: cellBounds)
            }
        }

        for slot in slots {
            let v = KLineView(frame: cellBounds)
            let c = ChartContainerView.Coordinator(panel: slot, engine: engine)
            c.attach(to: v)
            views[slot] = v
            coords[slot] = c
        }
        syncAll()

        let mainFrame = views[.upper]!.renderState.viewport.mainChartFrame
        coords[.upper]!.enterCrosshairForTesting(at: CGPoint(x: mainFrame.midX, y: mainFrame.midY))
        syncAll()

        #expect(owner == .upper)
        #expect(views[.upper]!.renderState.crosshairPoint != nil)
        #expect(views[.upper]!.renderState.syncedCrosshair == nil)
        for slot in slots where slot != .upper {
            #expect(views[slot]!.renderState.syncedCrosshair != nil)
        }

        coords[.upper]!.exitCrosshairForTesting()
        syncAll()
        #expect(owner == nil)
        #expect(bridge.currentState == nil)
        for slot in slots {
            #expect(views[slot]!.renderState.syncedCrosshair == nil)
        }
    }

    @Test("Custom PadSubChartCapacityConfig overrides 3x3 landscape 0-subchart auto-degrade and restores on .auto")
    func customSubChartCapacityOverrideIn3x3() {
        let engine = Self.make9PeriodEngine(paneMode: .multiGrid(.grid3x3))
        var subConfig = ChartIndicatorConfig.default
        subConfig.setSubChartSlot(0, items: [.vol])
        subConfig.setSubChartSlot(1, items: [.macd])
        subConfig.setSubChartSlot(2, items: [.rsi])
        engine.chartIndicatorConfig = subConfig

        // In compact landscape 3x3 (height 180pt), `.auto` yields 0 subcharts to protect main chart
        let landscapeShortCell = CGRect(x: 0, y: 0, width: 390, height: 180)
        let autoState = RenderStateBuilder.make(
            engine: engine,
            panel: .cell4,
            bounds: landscapeShortCell,
            topBarStyle: .legendOnly
        )
        #expect(autoState.frames.subCharts.isEmpty)

        // Manual `landscape3Rows: .two` overrides to 2 subcharts (up to enabled count)
        engine.padSubChartCapacityConfig = PadSubChartCapacityConfig(landscape3Rows: .two)
        let manualTwoState = RenderStateBuilder.make(
            engine: engine,
            panel: .cell4,
            bounds: landscapeShortCell,
            topBarStyle: .legendOnly
        )
        #expect(manualTwoState.frames.subCharts.count == 2)

        // Manual `.zero` hides all subcharts even on tall landscape cells
        engine.padSubChartCapacityConfig = PadSubChartCapacityConfig(landscape3Rows: .zero)
        let manualZeroState = RenderStateBuilder.make(
            engine: engine,
            panel: .cell4,
            bounds: CGRect(x: 0, y: 0, width: 460, height: 420),
            topBarStyle: .legendOnly
        )
        #expect(manualZeroState.frames.subCharts.isEmpty)

        // Option metadata sanity
        #expect(PadSubChartCapacitySettingsContent.pickerOptions().count == 6)
        #expect(PadSubChartCapacitySettingsContent.optionTitle(.auto) == "自动")
    }

    @Test("Draft-switch alert shield fails closed across all 9 slots and zoomed .cell4 style/text shields resolve accurately")
    func draftSwitchAlertAndZoomedCell4Shields() {
        let engine = Self.make9PeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .cell4)
        engine.beginDrawingSession(tool: .polyline)
        let session = engine.drawingSession

        session.setDraftSwitchAlertShieldActive(true)
        let probePoint = CGPoint(x: 120, y: 120)
        for slot in MultiGridTemplate.grid3x3.panelIds {
            #expect(session.isPointShielded(probePoint, on: slot) == true)
        }
        session.setDraftSwitchAlertShieldActive(false)
        #expect(session.isPointShielded(probePoint, on: .cell4) == false)

        // Temporarily zoom .cell4 -> `.single(.cell4)`
        #expect(engine.togglePaneMode(for: .cell4) == .switched(.single(.cell4)))
        let overlayFrame = CGRect(x: 800, y: 500, width: 220, height: 260)
        let missingFrameResolution = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: [.cell4],
            stylePanelVisible: true,
            overlayFrame: overlayFrame,
            panelFrames: [:]
        )
        #expect(missingFrameResolution == .pendingAll)

        let cell4Frame = CGRect(x: 0, y: 30, width: 1024, height: 740)
        let resolved = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: [.cell4],
            stylePanelVisible: true,
            overlayFrame: overlayFrame,
            panelFrames: [.cell4: cell4Frame]
        )
        guard case .resolved(let shields) = resolved,
              let shield = shields[.cell4] else {
            Issue.record("Expected resolved style shield for zoomed .cell4")
            return
        }
        session.applyResolvedStyleShields(shields)
        #expect(shield != .unshielded)
        #expect(session.isPointShielded(CGPoint(x: 850, y: 520), on: .cell4) == true)
        #expect(session.isPointShielded(CGPoint(x: 100, y: 100), on: .cell4) == false)
    }

    @Test("MultiGridChartContainer zoom callbacks & SinglePanePeriodBar temporary zoom render smoke check")
    func zoomControlsAndPeriodBarRenderSmoke() {
        var zoomedPanel: PanelId?
        var returned = false

        let gridView = MultiGridChartContainer(
            template: .grid2x2,
            paneMode: .multiGrid(.grid2x2),
            activePanel: .cell2,
            showsActivePanelHighlight: true,
            cellPeriod: { _ in .daily },
            onActivateCell: { _ in },
            onTogglePane: { zoomedPanel = $0 },
            cellContent: { _ in Color.black }
        )
        gridView.onTogglePane?(.cell2)
        #expect(zoomedPanel == .cell2)

        let bar = SinglePanePeriodBar(
            periods: [.m5, .m15, .m60, .daily],
            currentPeriod: .m60,
            onSelectPeriod: { _ in },
            onReturnToDual: { returned = true },
            isTemporarilyZoomedFromMultiGrid: true
        )
        #expect(bar.isTemporarilyZoomedFromMultiGrid == true)
        bar.onReturnToDual?()
        #expect(returned == true)
    }

    @Test("Zoomed cell TradeActionBar & ReviewControlBar display zoomed period before and after zoomed switch")
    func zoomedBarsDisplayZoomedPeriodBeforeAndAfterSwitch() {
        let engine = Self.make9PeriodEngine(paneMode: .multiGrid(.grid2x3))
        let cell4Period = engine.period(of: .cell4)
        let lowerPeriod = engine.period(of: .lower)
        #expect(cell4Period != lowerPeriod)

        #expect(engine.togglePaneMode(for: .cell4) == .switched(.single(.cell4)))
        let initialVisible = engine.paneMode.visiblePanels.map { ($0, engine.period(of: $0)) }
        #expect(TradeActionBar.resolvedSinglePeriodLabel(
            visiblePanel: .cell4,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            visiblePanelPeriods: initialVisible
        ) == cell4Period.shortLabel)
        #expect(ReviewControlBar.resolvedSinglePeriodLabel(
            visiblePanel: .cell4,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            visiblePanelPeriods: initialVisible
        ) == cell4Period.shortLabel)

        engine.selectSinglePanePeriod(.weekly)
        let switchedVisible = engine.paneMode.visiblePanels.map { ($0, engine.period(of: $0)) }
        #expect(TradeActionBar.resolvedSinglePeriodLabel(
            visiblePanel: .cell4,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            visiblePanelPeriods: switchedVisible
        ) == Period.weekly.shortLabel)
        #expect(ReviewControlBar.resolvedSinglePeriodLabel(
            visiblePanel: .cell4,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            visiblePanelPeriods: switchedVisible
        ) == Period.weekly.shortLabel)
    }
}
#endif
