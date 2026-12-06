#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("UIKit 展开态图例层级、边缘触控滚动与窄面板可达性")
struct IndicatorLegendScrollUIKitTests {

    @Test("ChartGestureArbiter 图例点击优先级：先退远端光标，有溢出时切展开态而不误落画线锚点")
    func chartGestureArbiterLegendTapPrecedence() throws {
        let arbiter = ChartGestureArbiter()
        var crosshairExits = 0, legendTaps = 0, drawingPoints: [CGPoint] = []
        var remoteActive = true, legendConsumes = true
        arbiter.drawingMode = true
        arbiter.onShouldExitRemoteCrosshair = { remoteActive }
        arbiter.onCrosshairExit = { crosshairExits += 1 }
        arbiter.onHandleLegendTap = { _ in legendTaps += 1; return legendConsumes }
        arbiter.onTap = { drawingPoints.append($0) }

        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(crosshairExits == 1 && legendTaps == 0 && drawingPoints.isEmpty)

        remoteActive = false
        arbiter.crosshairMode = true
        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(crosshairExits == 2 && legendTaps == 0 && drawingPoints.isEmpty)

        arbiter.crosshairMode = false
        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(legendTaps == 1 && drawingPoints.isEmpty)

        legendConsumes = false
        let plotPt = CGPoint(x: 120, y: 180)
        arbiter.handleTapForTesting(at: plotPt)
        #expect(legendTaps == 2 && drawingPoints == [plotPt])

        let bounds = CGRect(x: 0, y: 0, width: 320, height: 500)
        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        rich.main.kc.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)
        engine.toggleDrawingMode()
        engine.drawingSession.clearAllShields()

        let view = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .upper, engine: engine, view: view)
        coord.rebuildRenderState(bounds: bounds)

        let collapsed = try #require(view.renderState.indicatorLegend)
        #expect(collapsed.hasMainOverflow && !collapsed.isMainExpanded)
        let hitPt = CGPoint(x: collapsed.mainHitRect.midX, y: collapsed.mainHitRect.midY)
        coord.arbiterForTesting.handleTapForTesting(at: hitPt)
        #expect(coord.isMainLegendExpanded && view.renderState.indicatorLegend?.isMainExpanded == true && engine.drawings.isEmpty)

        let expanded = try #require(view.renderState.indicatorLegend)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: expanded.mainHitRect.midX, y: expanded.mainHitRect.maxY - 4))
        #expect(!coord.isMainLegendExpanded && view.renderState.indicatorLegend?.isMainExpanded == false && engine.drawings.isEmpty)

        coord.arbiterForTesting.handleTapForTesting(at: hitPt)
        #expect(coord.isMainLegendExpanded)
        engine.chartIndicatorConfig = .default
        coord.rebuildRenderState(bounds: bounds)
        #expect(!coord.isMainLegendExpanded)
    }

    @Test("UIKit 双副图展开态主图图例浮层绘制在副图图例之上，不被副图标签遮挡")
    func expandedMainLegendDrawsAboveSubChartLegendsWithTwoSubCharts() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        let frames = ChartPanelFrames.split(in: bounds, subChartCount: 2)
        let sub2Frame = frames.macdChart
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)

        let mainItems = (1...25).map { idx in
            IndicatorLegendItem(text: "EMA\(String(format: "%03d", idx)):100.00", colorRole: .slot(idx))
        }
        let mainBand = IndicatorLegendLayout.resolveMainBand(
            items: mainItems,
            mainFrame: frames.mainChart,
            expanded: true,
            hasPeriodLabel: false,
            expandedMaxHeight: bounds.height - frames.mainChart.minY
        )
        #expect(mainBand.isExpanded && mainBand.hitRect.maxY > sub2Frame.minY)

        // 让末行保持空白背景间隙，只覆盖主图半透明底板，验证不会透出未被压暗的副图红绿高亮标签
        let blankOverlayRows = mainBand.rows.map { row in
            IndicatorLegendRow(items: [], frame: row.frame)
        }
        let sub2Row = SubChartLegendRow(
            slotIndex: 1,
            title: "MACD",
            frame: sub2Frame,
            items: [
                IndicatorLegendItem(text: "MACD", colorRole: .text),
                IndicatorLegendItem(text: "DIF:12.345", colorRole: .slot(9))
            ]
        )
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 0, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
            priceRange: PriceRange(min: 90, max: 150),
            mainChartFrame: CGRect(
                x: frames.mainChart.minX,
                y: frames.mainChart.minY + mainBand.safeBandHeight,
                width: frames.mainChart.width,
                height: max(1, frames.mainChart.height - mainBand.safeBandHeight)
            )
        )
        let collapsedState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: frames, viewport: viewport, visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil,
            indicatorLegend: IndicatorLegendData(
                mainItems: mainItems, subChartRows: [sub2Row], mainRows: [],
                mainSafeBandHeight: mainBand.safeBandHeight, mainHitRect: .zero,
                hasMainOverflow: true, isMainExpanded: false
            )
        )
        let expandedState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 2),
            frames: frames, viewport: viewport, visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil,
            indicatorLegend: IndicatorLegendData(
                mainItems: mainItems, subChartRows: [sub2Row], mainRows: blankOverlayRows,
                mainSafeBandHeight: mainBand.safeBandHeight, mainHitRect: mainBand.hitRect,
                hasMainOverflow: true, isMainExpanded: true
            )
        )

        let colView = KLineView(frame: bounds)
        colView.overrideUserInterfaceStyle = .dark
        colView.renderState = collapsedState
        let expView = KLineView(frame: bounds)
        expView.overrideUserInterfaceStyle = .dark
        expView.renderState = expandedState

        let (colBytes, w, h) = try LegendUIKitHarness.renderView(colView, background: bgColor)
        let (expBytes, _, _) = try LegendUIKitHarness.renderView(expView, background: bgColor)

        let minY = max(0, Int(sub2Frame.minY.rounded(.down)))
        let maxY = min(h - 1, Int((sub2Frame.minY + 14).rounded(.up)))
        var brightCollapsedSub2Pixels = 0
        var darkenedUnderBackdropPixels = 0
        for y in minY...maxY {
            for x in 6..<90 {
                let c = LegendUIKitHarness.pixelAt(bytes: colBytes, width: w, x: x, y: y)
                let e = LegendUIKitHarness.pixelAt(bytes: expBytes, width: w, x: x, y: y)
                let colDist = LegendUIKitHarness.colorDistance(c, bgRGBA)
                let expDist = LegendUIKitHarness.colorDistance(e, bgRGBA)
                if colDist > 0.35 {
                    brightCollapsedSub2Pixels += 1
                    if expDist < colDist * 0.35 {
                        darkenedUnderBackdropPixels += 1
                    }
                }
            }
        }
        #expect(brightCollapsedSub2Pixels > 15)
        #expect(darkenedUnderBackdropPixels == brightCollapsedSub2Pixels)
    }

    @Test("紧凑 320x120 KLineView 展开 25 项图例支持直接滚动与单指拖拽滚动露出末行像素且不平移 K 线图")
    func compact320x120ExpandedLegendScrollsToExposeFinalRowWithoutPanningChart() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 120)
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)
        let items = (1...25).map { i in
            let code = String(format: "%03d", i)
            return IndicatorLegendItem(text: "EMA\(code):100.00", colorRole: .slot(i))
        }
        let mainFrame = bounds
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: mainFrame, expanded: true, hasPeriodLabel: true
        )
        #expect(band.rows.count == 13)
        #expect(band.rows.allSatisfy { $0.frame.maxX <= mainFrame.maxX - 52 })
        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(rows: band.rows, hitRect: band.hitRect)
        #expect(maxScroll > 0)

        let expandedLegend = IndicatorLegendData(
            mainItems: items, subChartRows: [], mainRows: band.rows,
            mainSafeBandHeight: band.safeBandHeight, mainHitRect: band.hitRect,
            hasMainOverflow: band.hasOverflow, isMainExpanded: true
        )
        let renderState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 0, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
                priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds
            ),
            visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil,
            indicatorLegend: expandedLegend
        )

        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.renderState = renderState
        #expect(view.expandedLegendScrollOffset == 0)

        let (beforeBytes, w, h) = try LegendUIKitHarness.renderView(view, background: bgColor)
        #expect(view.scrollExpandedLegend(by: maxScroll + 50))
        #expect(abs(view.expandedLegendScrollOffset - maxScroll) < 1e-6)
        let (afterBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)

        let lastRow = try #require(band.rows.last)
        let scrolledMinY = max(0, Int((lastRow.frame.minY - maxScroll).rounded(.down)))
        let scrolledMaxY = min(h - 1, Int((lastRow.frame.maxY - maxScroll).rounded(.up)))
        var diffBottomPixels = 0, litFinalRowPixels = 0
        for y in scrolledMinY...scrolledMaxY {
            for x in 8..<180 {
                let b = LegendUIKitHarness.pixelAt(bytes: beforeBytes, width: w, x: x, y: y)
                let a = LegendUIKitHarness.pixelAt(bytes: afterBytes, width: w, x: x, y: y)
                if abs(Int(a.r) - Int(b.r)) > 6 || abs(Int(a.g) - Int(b.g)) > 6 || abs(Int(a.b) - Int(b.b)) > 6 {
                    diffBottomPixels += 1
                }
                if LegendUIKitHarness.colorDistance(a, bgRGBA) > 0.20 { litFinalRowPixels += 1 }
            }
        }
        #expect(diffBottomPixels > 20 && litFinalRowPixels > 30)

        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        for idx in rich.main.wmaLines.indices { rich.main.wmaLines[idx].isEnabled = true }
        rich.main.kc.isEnabled = true
        rich.main.dc.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)
        let coordView = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: coordView)
        coord.sync(panel: .upper, engine: engine, view: coordView)
        coord.rebuildRenderState(bounds: bounds)

        let collapsedCoordLegend = try #require(coordView.renderState.indicatorLegend)
        #expect(collapsedCoordLegend.hasMainOverflow)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: collapsedCoordLegend.mainHitRect.midX, y: collapsedCoordLegend.mainHitRect.midY))
        let expCoordLegend = try #require(coordView.renderState.indicatorLegend)
        #expect(expCoordLegend.isMainExpanded)
        let coordMaxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(for: expCoordLegend)
        #expect(coordMaxScroll > 0)

        let initialOffset = engine.upperPanel.offset
        let dragStart = CGPoint(x: expCoordLegend.mainHitRect.midX, y: expCoordLegend.mainHitRect.midY)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: dragStart, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: dragStart, translation: CGPoint(x: -20, y: -coordMaxScroll))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: dragStart, translation: CGPoint(x: -20, y: -coordMaxScroll))
        #expect(abs(coordView.expandedLegendScrollOffset - coordMaxScroll) < 1e-6)
        #expect(engine.upperPanel.offset == initialOffset)

        coord.arbiterForTesting.handleTapForTesting(at: dragStart)
        #expect(!coord.isMainLegendExpanded && coordView.expandedLegendScrollOffset == 0)
    }

    @Test("图例顶部边缘起手向上拖拽（.began 时触点已移出 hitRect 边界）仍识别为图例滚动而不切周期")
    func topEdgeUpwardDragCrossesHitRectBeforeBeganStillScrollsLegend() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 120)
        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        for idx in rich.main.wmaLines.indices { rich.main.wmaLines[idx].isEnabled = true }
        rich.main.kc.isEnabled = true
        rich.main.dc.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)

        let coordView = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: coordView)
        coord.sync(panel: .upper, engine: engine, view: coordView)
        coord.rebuildRenderState(bounds: bounds)

        let collapsed = try #require(coordView.renderState.indicatorLegend)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: collapsed.mainHitRect.midX, y: collapsed.mainHitRect.midY))
        let expanded = try #require(coordView.renderState.indicatorLegend)
        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(for: expanded)
        #expect(expanded.isMainExpanded && maxScroll > 0)

        let initialOffset = engine.upperPanel.offset
        let initialPeriod = engine.upperPanel.period
        // Touch-down was inside `expanded.mainHitRect` at `(midX, minY + 4)`,
        // then moved up 14pt before UIKit transitioned to `.began` at `(midX, minY - 10)`.
        let beganLocationOutside = CGPoint(x: expanded.mainHitRect.midX, y: expanded.mainHitRect.minY - 10)
        coord.arbiterForTesting.handleSinglePanForTesting(
            phase: .began,
            location: beganLocationOutside,
            translation: CGPoint(x: 0, y: -14)
        )
        #expect(coordView.expandedLegendScrollOffset > 0)

        coord.arbiterForTesting.handleSinglePanForTesting(
            phase: .changed,
            location: CGPoint(x: expanded.mainHitRect.midX, y: expanded.mainHitRect.minY - 76),
            translation: CGPoint(x: 0, y: -80)
        )
        coord.arbiterForTesting.handleSinglePanForTesting(
            phase: .ended,
            location: CGPoint(x: expanded.mainHitRect.midX, y: expanded.mainHitRect.minY - 76),
            translation: CGPoint(x: 0, y: -80)
        )

        #expect(abs(coordView.expandedLegendScrollOffset - maxScroll) < 1e-6)
        #expect(engine.upperPanel.period == initialPeriod)
        #expect(engine.upperPanel.offset == initialOffset)
    }

    @Test("B2.5-UIKit-PeriodBadge: 展开态主图图例在零滚动与非零滚动下均不遮挡周期角标")
    func expandedLegendZeroAndNonZeroScrollPreservesPeriodBadgeVisibility() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 120)
        let frames = ChartPanelFrames.split(in: bounds, subChartCount: 0)
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)
        let badgeRect = AxisGridLayout.periodLabel(period: .m3, frames: frames).rect
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 0, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
            priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds
        )

        let baselineState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: frames, viewport: viewport, visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []), macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil, indicatorLegend: nil
        )
        let baselineView = KLineView(frame: bounds)
        baselineView.overrideUserInterfaceStyle = .dark
        baselineView.renderState = baselineState
        let (baselineBytes, w, h) = try LegendUIKitHarness.renderView(baselineView, background: bgColor)

        let items = (1...25).map { i in
            IndicatorLegendItem(text: "EMA\(String(format: "%03d", i)):100.00", colorRole: .slot(i))
        }
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: bounds, expanded: true, hasPeriodLabel: true
        )
        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(rows: band.rows, hitRect: band.hitRect)
        #expect(maxScroll > 0)
        let expandedLegend = IndicatorLegendData(
            mainItems: items, subChartRows: [], mainRows: band.rows,
            mainSafeBandHeight: band.safeBandHeight, mainHitRect: band.hitRect,
            hasMainOverflow: band.hasOverflow, isMainExpanded: true
        )
        let legendState = KLineRenderState(
            panel: baselineState.panel, frames: frames, viewport: viewport, visibleCandles: [],
            volumeRange: baselineState.volumeRange, macdRange: baselineState.macdRange,
            markers: [], drawings: [], crosshairPoint: nil, indicatorLegend: expandedLegend
        )
        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.renderState = legendState
        let (zeroScrollBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)

        #expect(view.scrollExpandedLegend(by: maxScroll))
        let (scrolledBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)

        let x0 = max(0, Int(badgeRect.minX.rounded(.down)))
        let x1 = min(w - 1, Int(badgeRect.maxX.rounded(.up)))
        let y0 = max(0, Int(badgeRect.minY.rounded(.down)))
        let y1 = min(h - 1, Int(badgeRect.maxY.rounded(.up)))
        var brightBadgePixels = 0
        var zeroScrollMismatch = 0
        var scrolledMismatch = 0
        for y in y0...y1 {
            for x in x0...x1 {
                let b = LegendUIKitHarness.pixelAt(bytes: baselineBytes, width: w, x: x, y: y)
                let z = LegendUIKitHarness.pixelAt(bytes: zeroScrollBytes, width: w, x: x, y: y)
                let s = LegendUIKitHarness.pixelAt(bytes: scrolledBytes, width: w, x: x, y: y)
                if LegendUIKitHarness.colorDistance(b, bgRGBA) > 0.35 {
                    brightBadgePixels += 1
                    let zDiff = max(abs(Int(b.r) - Int(z.r)), max(abs(Int(b.g) - Int(z.g)), abs(Int(b.b) - Int(z.b))))
                    let sDiff = max(abs(Int(b.r) - Int(s.r)), max(abs(Int(b.g) - Int(s.g)), abs(Int(b.b) - Int(s.b))))
                    if zDiff > 8 { zeroScrollMismatch += 1 }
                    if sDiff > 8 { scrolledMismatch += 1 }
                }
            }
        }
        #expect(brightBadgePixels > 15)
        #expect(zeroScrollMismatch == 0)
        #expect(scrolledMismatch == 0)
    }
}
#endif