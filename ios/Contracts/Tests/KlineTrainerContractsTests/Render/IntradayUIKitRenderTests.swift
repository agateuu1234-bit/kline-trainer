#if canImport(UIKit)
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("IntradayUIKitRenderTests")
@MainActor
struct IntradayUIKitRenderTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let defaultBounds = CGRect(x: 0, y: 0, width: 390, height: 320)

    private static func shanghaiTimestamp(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
        var comps = DateComponents()
        comps.calendar = TrainingSetPeriodSemantics.shanghaiCalendar
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        let date = TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
        return Int64(date.timeIntervalSince1970)
    }

    private static func makeSampleDataset() -> [Period: [KLineCandle]] {
        var m1: [KLineCandle] = []
        var daily: [KLineCandle] = []
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let start = Date(timeIntervalSince1970: TimeInterval(shanghaiTimestamp(2025, 4, 1, 0, 0)))

        for dayOffset in 0..<6 {
            let dayDate = cal.date(byAdding: .day, value: dayOffset, to: start) ?? start
            let comps = cal.dateComponents([.year, .month, .day], from: dayDate)
            let year = comps.year ?? 2025, month = comps.month ?? 4, day = comps.day ?? 1
            let dayStart = m1.count
            for barIdx in 0..<40 {
                let mins = 9 * 60 + 31 + barIdx
                let price = 42.0 + Double(dayOffset) * 0.5 + Double(barIdx) * 0.02
                m1.append(KLineCandle(
                    period: .m1,
                    datetime: shanghaiTimestamp(year, month, day, mins / 60, mins % 60),
                    open: price - 0.04,
                    high: price + 0.08,
                    low: price - 0.08,
                    close: price,
                    volume: Int64(1_000 + barIdx * 20),
                    amount: price * Double(1_000 + barIdx * 20),
                    ma66: nil,
                    bollUpper: nil,
                    bollMid: nil,
                    bollLower: nil,
                    macdDiff: nil,
                    macdDea: nil,
                    macdBar: nil,
                    globalIndex: m1.count,
                    endGlobalIndex: m1.count
                ))
            }
            let dayEnd = m1.count - 1
            let last = m1[dayEnd]
            daily.append(KLineCandle(
                period: .daily,
                datetime: shanghaiTimestamp(year, month, day, 0, 0),
                open: m1[dayStart].open,
                high: m1[dayStart...dayEnd].map(\.high).max() ?? last.high,
                low: m1[dayStart...dayEnd].map(\.low).min() ?? last.low,
                close: last.close,
                volume: m1[dayStart...dayEnd].reduce(0) { $0 + $1.volume },
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: dayStart,
                endGlobalIndex: dayEnd
            ))
        }
        let monthly = KLineCandle(
            period: .monthly,
            datetime: m1.last?.datetime ?? 0,
            open: 42.0,
            high: 43.0,
            low: 41.0,
            close: 42.5,
            volume: 10_000,
            amount: nil,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: max(0, m1.count - 10),
            endGlobalIndex: max(0, m1.count - 1)
        )
        return [.m1: m1, .m5: m1, .daily: daily, .monthly: [monthly]]
    }

    private func makeHostedCoordinator(
        engine: TrainingEngine,
        panel: PanelId = .upper,
        bounds: CGRect = IntradayUIKitRenderTests.defaultBounds,
        bridge: CrosshairSyncBridge? = nil,
        crosshairOwner: Binding<PanelId?> = .constant(nil),
        onTogglePane: @escaping () -> Void = {}
    ) -> (view: KLineView, coordinator: ChartContainerView.Coordinator) {
        let view = KLineView(frame: bounds)
        let coord = ChartContainerView(
            panel: panel,
            engine: engine,
            crosshairOwner: crosshairOwner,
            drawingTapBridge: nil,
            onTogglePane: onTogglePane
        )
        .crosshairSyncBridge(bridge)
        .makeCoordinator()
        coord.attach(to: view)
        coord.syncCrosshairBridge(panel: panel, bridge: bridge)
        coord.sync(
            panel: panel,
            engine: engine,
            view: view,
            crosshairOwner: crosshairOwner.wrappedValue,
            setCrosshairOwner: { crosshairOwner.wrappedValue = $0 },
            drawingTapBridge: nil,
            onTogglePane: onTogglePane
        )
        coord.rebuildRenderState(bounds: bounds)
        return (view, coord)
    }

    private func rasterize(_ view: KLineView, bounds: CGRect) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { _ in
            view.draw(bounds)
        }
    }

    private func hasNonUniformPixels(in image: UIImage, rect: CGRect) throws -> Bool {
        let cg = try #require(image.cgImage)
        let data = try #require(cg.dataProvider?.data)
        let ptr = try #require(CFDataGetBytePtr(data))
        let bpr = cg.bytesPerRow
        let bytesPerPixel = max(4, cg.bitsPerPixel / 8)
        let minX = max(0, Int(floor(rect.minX)))
        let maxX = min(cg.width - 1, Int(ceil(rect.maxX)))
        let minY = max(0, Int(floor(rect.minY)))
        let maxY = min(cg.height - 1, Int(ceil(rect.maxY)))
        guard minX <= maxX, minY <= maxY else { return false }
        let baseOffset = minY * bpr + minX * bytesPerPixel
        let r0 = ptr[baseOffset], g0 = ptr[baseOffset + 1], b0 = ptr[baseOffset + 2]
        for y in minY...maxY {
            for x in minX...maxX {
                let off = y * bpr + x * bytesPerPixel
                if ptr[off] != r0 || ptr[off + 1] != g0 || ptr[off + 2] != b0 {
                    return true
                }
            }
        }
        return false
    }

    @Test("KLineView rasterizes 1-day and 5-day intraday charts across all skins, compact bounds, and copy sanitization")
    func kLineViewRasterizationAcrossSkinsAndCopySanitization() throws {
        let candles = Self.makeSampleDataset()
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 239),
            allCandles: candles,
            initialTick: 0,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .monthly, // unrevealed at tick 0 -> empty base period early intraday rendering
            initialLowerPeriod: .daily,
            initialSessionPeriodOrder: [.m1, .m5, .daily, .monthly],
            initialPaneMode: .dual
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        engine.setIntradayMode(.oneDay, for: .upper)

        for mode in [IntradayChartMode.oneDay, .fiveDay] {
            engine.setIntradayMode(mode, for: .upper)
            for skin in [AppChartSkin.normal, .biReport, .grafana, .inkPaper] {
                engine.chartSkin = skin
                engine.copySanitizationMode = (skin == .normal) ? .colorsOnly : .neutralTerms
                let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
                let view = KLineView(frame: Self.defaultBounds)
                view.renderState = state
                let img = rasterize(view, bounds: Self.defaultBounds)
                #expect(img.size == Self.defaultBounds.size)
                let intraday = try #require(view.renderState.intradayState)
                #expect(try hasNonUniformPixels(in: img, rect: intraday.mainPlotFrame))
                if mode == .oneDay && intraday.points.count == 1 {
                    let pt = intraday.points[0]
                    #expect(try hasNonUniformPixels(
                        in: img,
                        rect: CGRect(x: pt.x - 4, y: pt.priceY - 4, width: 8, height: 8)
                    ))
                }
            }
        }

        // Compact multi-grid bounds + toggling KLineView.copySanitizationMode directly marks display dirty
        let compactBounds = CGRect(x: 0, y: 0, width: 170, height: 120)
        engine.chartSkin = .inkPaper
        engine.copySanitizationMode = .colorsOnly
        let compactView = KLineView(frame: compactBounds)
        compactView.copySanitizationMode = .colorsOnly
        compactView.renderState = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: compactBounds,
            crosshairInput: CrosshairRenderInput(),
            options: RenderBuildOptions(topBarStyle: .fusedLeadingPeriodTrailingToggle, maxVisibleSubCharts: 0, compactMainLegend: true)
        )
        let compactImg = rasterize(compactView, bounds: compactBounds)
        #expect(compactImg.size == compactBounds.size)
        #expect(compactView.renderState.intradayState?.priceAxisTicks.count == 3)
        // Clear pending display via layer.displayIfNeeded, then verify property mutation triggers setNeedsDisplay()
        _ = rasterize(compactView, bounds: compactBounds)
        compactView.layer.setNeedsDisplay()
        compactView.layer.displayIfNeeded()
        #expect(compactView.layer.needsDisplay() == false)
        compactView.copySanitizationMode = .neutralTerms
        #expect(compactView.layer.needsDisplay() == true)
        let neutralImg = rasterize(compactView, bounds: compactBounds)
        #expect(try hasNonUniformPixels(in: neutralImg, rect: compactBounds))
    }

    @Test("ChartContainerView coordinator keeps pan/pinch no-op, blocks drawings, invalidates on mode switch, and toggles fused top bar")
    func coordinatorGuardsAndFusedTopBarInteraction() throws {
        let candles = Self.makeSampleDataset()
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 239),
            allCandles: candles,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m5,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .dual
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        var toggleCount = 0
        let (view, coord) = makeHostedCoordinator(engine: engine, panel: .upper, onTogglePane: { toggleCount += 1 })

        let preBuildCount = coord.renderBuildCountForTesting
        engine.setIntradayMode(.oneDay, for: .upper)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: { toggleCount += 1 })
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting > preBuildCount)
        #expect(view.renderState.intradayState != nil)

        // Pan & pinch must be no-op in intraday mode.
        let beforePanel = engine.upperPanel
        coord.arbiterForTesting.onPan?(40, 120, .changed)
        coord.arbiterForTesting.onPan?(40, 120, .ended)
        coord.arbiterForTesting.onPinch?(1.5, CGPoint(x: 150, y: 150), .changed)
        coord.arbiterForTesting.onPinch?(1.5, CGPoint(x: 150, y: 150), .ended)
        #expect(engine.upperPanel.visibleCount == beforePanel.visibleCount)
        #expect(engine.upperPanel.offset == beforePanel.offset)

        // Fail-closed drawing tap and node drag candidate even if forced active.
        engine.drawingSession.clearAllShields()
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)
        let centerPlot = CGPoint(
            x: view.renderState.intradayState!.mainPlotFrame.midX,
            y: view.renderState.intradayState!.mainPlotFrame.midY
        )
        coord.handleDrawingTapForTesting(at: centerPlot)
        coord.captureNodeDragCandidateForTesting(at: centerPlot)
        #expect(engine.drawings.isEmpty)
        #expect(coord.nodeDragCandidateForTesting == nil)

        // Fused top-bar tap toggles pane cleanly.
        let legend = try #require(view.renderState.indicatorLegend)
        let togglePoint = CGPoint(
            x: legend.topBarRect.midX,
            y: legend.topBarRect.midY
        )
        coord.arbiterForTesting.handleTapForTesting(at: togglePoint)
        #expect(toggleCount == 1)
    }

    @Test("Crosshair snap and bidirectional CrosshairSyncBridge work between intraday upper panel and daily lower panel")
    func bidirectionalCrosshairSyncWithKlinePanel() throws {
        let candles = Self.makeSampleDataset()
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 239),
            allCandles: candles,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m5,
            initialLowerPeriod: .daily,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .dual
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        engine.recordRenderBounds(Self.defaultBounds, panel: .lower)
        engine.setIntradayMode(.oneDay, for: .upper)

        var owner: PanelId?
        let ownerBinding = Binding<PanelId?>(get: { owner }, set: { owner = $0 })
        let bridge = CrosshairSyncBridge()

        let (upperView, upperCoord) = makeHostedCoordinator(
            engine: engine,
            panel: .upper,
            bridge: bridge,
            crosshairOwner: ownerBinding
        )
        let (lowerView, lowerCoord) = makeHostedCoordinator(
            engine: engine,
            panel: .lower,
            bridge: bridge,
            crosshairOwner: ownerBinding
        )

        // Dragging on intraday upper panel syncs daily lower panel.
        let upperIntraday = try #require(upperView.renderState.intradayState)
        let targetPt = try #require(upperIntraday.points.last)
        upperCoord.enterCrosshairForTesting(at: CGPoint(x: targetPt.x, y: targetPt.priceY))
        #expect(owner == .upper)
        #expect(upperView.renderState.intradayState?.crosshair != nil)
        #expect(lowerCoord.syncedCrosshairTargetForTesting != nil)

        // Dragging on daily lower panel updates intraday upper synced crosshair without scrolling intraday.
        lowerCoord.sync(
            panel: .lower,
            engine: engine,
            view: lowerView,
            crosshairOwner: owner,
            setCrosshairOwner: { owner = $0 }
        )
        upperCoord.sync(
            panel: .upper,
            engine: engine,
            view: upperView,
            crosshairOwner: owner,
            setCrosshairOwner: { owner = $0 }
        )
        let lastDailyIdx = try #require(lowerView.renderState.visibleCandles.indices.last)
        let mapper = CoordinateMapper(
            viewport: lowerView.renderState.viewport,
            displayScale: lowerView.traitCollection.displayScale
        )
        let lowerX = mapper.indexToX(lastDailyIdx)
        lowerCoord.enterCrosshairForTesting(at: CGPoint(x: lowerX, y: lowerView.renderState.viewport.mainChartFrame.midY))
        #expect(owner == .lower)
        #expect(upperCoord.syncedCrosshairStateForTesting != nil)
        #expect(upperView.renderState.intradayState?.syncedCrosshairX != nil)
    }

    @Test("SinglePanePeriodBar, TradeActionBar, ReviewControlBar, QuickSheet, and shortcut 't' support intraday labels and actions")
    func uiComponentsAndShortcutHostIntegration() throws {
        let sanitizer = DisplayTextSanitizer(skin: .biReport, mode: .neutralTerms)
        #expect(
            TradeActionBar.resolvedSinglePeriodLabel(
                visiblePanel: .upper,
                upperPeriod: .daily,
                lowerPeriod: .m5,
                visiblePanelPeriods: [(.upper, .daily)],
                panelIntradayModes: [.upper: .oneDay],
                sanitizer: sanitizer
            ) == sanitizer.intradayShortLabel(for: .oneDay)
        )
        #expect(
            ReviewControlBar.resolvedSinglePeriodLabel(
                visiblePanel: .upper,
                upperPeriod: .daily,
                lowerPeriod: .m5,
                visiblePanelPeriods: [(.upper, .daily)],
                panelIntradayModes: [.upper: .fiveDay],
                sanitizer: sanitizer
            ) == sanitizer.intradayShortLabel(for: .fiveDay)
        )

        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 239),
            allCandles: Self.makeSampleDataset(),
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m5,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .single(.upper),
            initialActivePanel: .upper
        )
        engine.setIntradayMode(.oneDay, for: .upper)
        let bar = SinglePanePeriodBar(
            periods: engine.availableSessionPeriodOrder,
            currentPeriod: .daily,
            intradayMode: engine.intradayMode(of: .upper),
            onSelectPeriod: { engine.selectSinglePanePeriod($0) },
            onSelectIntradayMode: { engine.setIntradayMode($0, for: .upper) },
            onReturnToDual: nil,
            chartSkin: .biReport,
            copySanitizationMode: .neutralTerms
        )
        let barHost = UIHostingController(rootView: bar)
        barHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 34)
        barHost.view.layoutIfNeeded()

        let sheet = TrainingPeriodQuickSheet(
            engine: engine,
            globalConfig: .default,
            chartSkin: .biReport,
            onFlushAutosave: {}
        )
        let sheetHost = UIHostingController(rootView: sheet)
        sheetHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        sheetHost.view.layoutIfNeeded()

        var dispatched: [TrainingKeyboardAction] = []
        let context = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .dual,
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        let controller = TrainingKeyboardShortcutHostController(
            context: context,
            onAction: { action in
                dispatched.append(action)
                if case .toggleIntradayMode = action {
                    engine.cycleIntradayMode(for: .upper)
                }
            }
        )
        controller.loadViewIfNeeded()
        let commands = try #require(controller.keyCommands)
        let tCmd = try #require(commands.first { $0.input == "t" && $0.modifierFlags == [] })
        let selector = try #require(tCmd.action)
        controller.perform(selector, with: tCmd)
        #expect(dispatched == [.toggleIntradayMode])
        #expect(engine.intradayMode(of: .upper) == .fiveDay)
    }
}
#endif
