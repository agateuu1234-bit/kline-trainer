// ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSyncIntegrationTests.swift

import Foundation
import CoreGraphics
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

private func shanghaiDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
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

private func makeIntradayCandle(
    datetime: Int64,
    index: Int,
    price: Double
) -> KLineCandle {
    KLineCandle(
        period: .m60,
        datetime: datetime,
        open: price - 0.1,
        high: price + 0.3,
        low: price - 0.3,
        close: price,
        volume: 1_000 + Int64(index),
        amount: nil,
        ma66: nil,
        bollUpper: nil,
        bollMid: nil,
        bollLower: nil,
        macdDiff: nil,
        macdDea: nil,
        macdBar: nil,
        globalIndex: index,
        endGlobalIndex: index
    )
}

private func buildDualPeriodTrainingData(dayCount: Int = 50) -> (daily: [KLineCandle], m60: [KLineCandle]) {
    var daily: [KLineCandle] = []
    var m60: [KLineCandle] = []
    let hours = [(10, 30), (11, 30), (14, 0), (15, 0)]
    let cal = TrainingSetPeriodSemantics.shanghaiCalendar
    let originDay = Date(timeIntervalSince1970: TimeInterval(shanghaiDate(2025, 1, 2, 0, 0)))

    for dayOffset in 0..<dayCount {
        let dayDate = cal.date(byAdding: .day, value: dayOffset, to: originDay) ?? originDay
        let comps = cal.dateComponents([.year, .month, .day], from: dayDate)
        let year = comps.year ?? 2025, month = comps.month ?? 1, day = comps.day ?? 2
        let firstM60Idx = m60.count
        for (slot, pair) in hours.enumerated() {
            let price = 100.0 + Double(dayOffset) + Double(slot) * 0.2
            m60.append(makeIntradayCandle(
                datetime: shanghaiDate(year, month, day, pair.0, pair.1),
                index: m60.count,
                price: price
            ))
        }
        let closePrice = 100.0 + Double(dayOffset) + 0.6
        daily.append(KLineCandle(
            period: .daily, datetime: shanghaiDate(year, month, day, 0, 0),
            open: closePrice - 0.6, high: closePrice + 0.5, low: closePrice - 0.8, close: closePrice,
            volume: 4_000 + Int64(dayOffset), amount: nil, ma66: nil,
            bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil,
            globalIndex: firstM60Idx, endGlobalIndex: m60.count - 1
        ))
    }
    return (daily, m60)
}

@MainActor
private func makeDualEngine(tick: Int = 470, dayCount: Int = 120) -> TrainingEngine {
    let data = buildDualPeriodTrainingData(dayCount: dayCount)
    let atomicM3 = data.m60.map { c in
        KLineCandle(
            period: .m3, datetime: c.datetime, open: c.open, high: c.high, low: c.low, close: c.close,
            volume: c.volume, amount: c.amount, ma66: c.ma66, bollUpper: c.bollUpper, bollMid: c.bollMid,
            bollLower: c.bollLower, macdDiff: c.macdDiff, macdDea: c.macdDea, macdBar: c.macdBar,
            globalIndex: c.globalIndex, endGlobalIndex: c.endGlobalIndex
        )
    }
    let engine = TrainingEngine(
        flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: data.m60.count - 1),
        allCandles: [.m3: atomicM3, .daily: data.daily, .m60: data.m60],
        maxTick: data.m60.count - 1,
        initialTick: tick,
        initialCapital: 100_000,
        initialCashBalance: 100_000,
        initialUpperPeriod: .m60,
        initialLowerPeriod: .daily,
        decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
    )
    return engine
}

@MainActor
@Suite("CrosshairSyncBridge 与 TrainingEngine 温和滚入")
struct CrosshairBridgeAndScrollTests {

    @Test("CrosshairSyncBridge 去重广播、排除发送方、弱引用释放与清空")
    func bridgeLifecycleAndDedup() {
        final class OwnerBox {}
        let bridge = CrosshairSyncBridge()
        var upperCalls: [CrosshairSyncState?] = []
        var lowerCalls: [CrosshairSyncState?] = []
        var transientOwner: OwnerBox? = OwnerBox()
        let lowerOwner = OwnerBox()

        if let transientOwner {
            bridge.register(panel: .upper, owner: transientOwner) { upperCalls.append($0) }
        }
        bridge.register(panel: .lower, owner: lowerOwner) { lowerCalls.append($0) }

        let candle = buildDualPeriodTrainingData(dayCount: 5).m60[2]
        let state = CrosshairSyncState(sourcePanel: .upper, sourcePeriod: .m60, sourceCandle: candle, sourceIndex: 2)
        bridge.publish(state)
        bridge.publish(state)
        #expect(upperCalls.isEmpty)
        #expect(lowerCalls.count == 1)
        #expect(lowerCalls.first == state)

        bridge.clear()
        #expect(lowerCalls.count == 2)
        #expect(lowerCalls.last == .some(nil))

        upperCalls.removeAll()
        transientOwner = nil
        bridge.publish(CrosshairSyncState(sourcePanel: .lower, sourcePeriod: .daily, sourceCandle: candle, sourceIndex: 0))
        #expect(upperCalls.isEmpty)
    }

    @Test("scrollPanelToRevealCandle 合法进 freeScrolling 滚入历史 K 线且不动主屏与未来 K 线")
    func autoScrollUpdatesOnlyTargetPanel() {
        let engine = makeDualEngine(tick: 470, dayCount: 120)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 260)
        let beforeLowerOffset = engine.lowerPanel.offset

        let moved = engine.scrollPanelToRevealCandle(index: 10, renderBounds: bounds, panel: .upper)
        #expect(moved)
        #expect(engine.upperPanel.interactionMode == .freeScrolling)
        #expect(engine.lowerPanel.offset == beforeLowerOffset)

        let rejectedFuture = engine.scrollPanelToRevealCandle(index: 479, renderBounds: bounds, panel: .upper)
        #expect(!rejectedFuture)

        engine.toggleDrawingMode()
        let blockedInDrawing = engine.scrollPanelToRevealCandle(index: 15, renderBounds: bounds, panel: .upper)
        #expect(!blockedInDrawing)
    }
}

#if canImport(UIKit)
@MainActor
@Suite("ChartContainerView 双屏跨周期联动集成")
struct ChartContainerViewSyncIntegrationTests {

    @MainActor
    private final class SyncedHarness {
        let engine: TrainingEngine
        let bridge = CrosshairSyncBridge()
        var owner: PanelId?
        let upperView = KLineView(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        let lowerView = KLineView(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        let upperCoord: ChartContainerView.Coordinator
        let lowerCoord: ChartContainerView.Coordinator

        init(tick: Int = 470, dayCount: Int = 120) {
            self.engine = makeDualEngine(tick: tick, dayCount: dayCount)
            self.upperCoord = ChartContainerView.Coordinator(panel: .upper, engine: engine)
            self.lowerCoord = ChartContainerView.Coordinator(panel: .lower, engine: engine)
            upperCoord.attach(to: upperView)
            lowerCoord.attach(to: lowerView)
            syncAll()
        }

        func syncAll() {
            upperCoord.syncCrosshairBridge(panel: .upper, bridge: bridge)
            lowerCoord.syncCrosshairBridge(panel: .lower, bridge: bridge)
            upperCoord.sync(
                panel: .upper, engine: engine, view: upperView,
                crosshairOwner: owner,
                setCrosshairOwner: { [weak self] next in self?.owner = next }
            )
            lowerCoord.sync(
                panel: .lower, engine: engine, view: lowerView,
                crosshairOwner: owner,
                setCrosshairOwner: { [weak self] next in self?.owner = next }
            )
            upperCoord.rebuildRenderState(bounds: upperView.bounds)
            lowerCoord.rebuildRenderState(bounds: lowerView.bounds)
        }
    }

    @Test("WP-A4-1 dualSync: 主屏长按拖动联动副屏竖线与去重广播，松手后切换主控权平滑接管")
    func dualSyncDedupAndOwnershipTransfer() {
        let h = SyncedHarness()
        let upperFrame = h.upperView.renderState.viewport.mainChartFrame
        let lowerFrame = h.lowerView.renderState.viewport.mainChartFrame
        let pUpper = CGPoint(x: upperFrame.midX, y: upperFrame.midY)

        h.upperCoord.enterCrosshairForTesting(at: pUpper)
        h.syncAll()

        #expect(h.owner == .upper)
        #expect(h.upperView.renderState.crosshairPoint != nil)
        #expect(h.upperView.renderState.syncedCrosshair == nil)
        #expect(h.lowerView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair != nil)

        // 同根蜡烛内微移不改变 syncedTarget
        let targetBefore = h.lowerView.renderState.syncedCrosshair
        h.upperCoord.moveCrosshairForTesting(to: CGPoint(x: pUpper.x + 0.5, y: pUpper.y + 4))
        #expect(h.lowerView.renderState.syncedCrosshair == targetBefore)

        // 在联动屏按住切换主控权：原主屏平滑转为联动屏，不互相清零
        let pLower = CGPoint(x: lowerFrame.midX, y: lowerFrame.midY)
        h.lowerCoord.enterCrosshairForTesting(at: pLower)
        h.syncAll()

        #expect(h.owner == .lower)
        #expect(h.lowerView.renderState.crosshairPoint != nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.upperView.renderState.syncedCrosshair != nil)
        #expect(h.upperView.renderState.syncedCrosshair?.highlightIndexRange != nil)
    }

    @Test("WP-A4-2 autoScroll: 大→小周期联动目标越出可视区时温和滚入且不泄露未来 K 线")
    func largeToSmallAutoScrollsSecondaryWithoutFutureLeak() {
        let h = SyncedHarness(tick: 470, dayCount: 120)
        let lowerMapper = CoordinateMapper(
            viewport: h.lowerView.renderState.viewport,
            displayScale: h.lowerView.traitCollection.displayScale
        )
        let targetDailyIdx = h.lowerView.renderState.visibleCandles.startIndex + 5
        let targetX = lowerMapper.indexToX(targetDailyIdx)
        let y = h.lowerView.renderState.viewport.mainChartFrame.midY
        let upperOffsetBefore = h.engine.upperPanel.offset

        h.lowerCoord.enterCrosshairForTesting(at: CGPoint(x: targetX, y: y))
        h.syncAll()

        #expect(h.engine.upperPanel.offset != upperOffsetBefore)
        #expect(h.engine.upperPanel.interactionMode == .freeScrolling)
        if let synced = h.upperView.renderState.syncedCrosshair {
            let expectedFirst = targetDailyIdx * 4
            let expectedLast = expectedFirst + 3
            #expect(synced.snappedIndex <= 470)
            #expect(synced.highlightIndexRange == expectedFirst...expectedLast)
            #expect(synced.snappedIndex == expectedLast)
        } else {
            Issue.record("Expected syncedCrosshair on upper panel")
        }
    }

    private func drainAndExpectCleared(_ h: SyncedHarness, checkOwnerNil: Bool = true) async {
        h.syncAll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.bridge.currentState == nil)
        if checkOwnerNil {
            #expect(h.owner == nil)
        }
    }

    @Test("WP-A4-3 cleanup: 退出光标、切入画线模式、切单屏与切周期均彻底清空双屏")
    func exitDrawingSinglePaneAndPeriodSwitchClearBothPanels() async {
        let h = SyncedHarness()
        let frame = h.upperView.renderState.viewport.mainChartFrame
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        #expect(h.lowerView.renderState.syncedCrosshair != nil)

        h.upperCoord.exitCrosshairForTesting()
        await drainAndExpectCleared(h)

        // 双屏 -> 单屏：清空主副屏与桥接状态
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        _ = h.engine.togglePaneMode(for: .upper)
        await drainAndExpectCleared(h)

        // 单屏下唤醒十字光标后切回双屏：不得把单屏遗留光标带入新双屏（R1 Major 回归）
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint != nil)
        _ = h.engine.togglePaneMode(for: .upper)
        await drainAndExpectCleared(h)

        // 进画线模式彻底清空双屏
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        h.engine.toggleDrawingMode()
        await drainAndExpectCleared(h, checkOwnerNil: false)
    }

    private func collectKLineViews(in root: UIView) -> [KLineView] {
        var result: [KLineView] = []
        if let kv = root as? KLineView {
            result.append(kv)
        }
        for child in root.subviews {
            result.append(contentsOf: collectKLineViews(in: child))
        }
        return result
    }

    private func drainMainQueue(nanoseconds: UInt64 = 50_000_000) async {
        try? await Task.sleep(nanoseconds: nanoseconds)
    }

    @Test("WP-A4-12 hostedRotation: 宿主 TrainingView 竖屏→横屏→竖屏→横屏无窗口渲染与布局配置稳定")
    func hostedTrainingViewPortraitLandscapeRotationPreservesSyncedCrosshair() async throws {
        let engine = makeDualEngine(tick: 470, dayCount: 120)
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: .preview())
        let trainingView = TrainingView(
            lifecycle: lifecycle,
            onExit: {},
            onSessionEnded: { _ in },
            onReplaySettlement: { _ in }
        )
        let host = UIHostingController(rootView: trainingView)

        let portraitSize = CGSize(width: 393, height: 852)
        host.view.frame = CGRect(origin: .zero, size: portraitSize)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        await drainMainQueue()
        #expect(host.view.bounds.size == portraitSize)
        let portraitConfig = TrainingLayoutConfiguration.resolve(
            containerSize: portraitSize,
            isRegularWidthAndHeight: false,
            deviceFamily: .phone
        )
        #expect(portraitConfig.dualPaneAxis == .vertical)

        // 竖屏 -> 横屏
        let landscapeSize = CGSize(width: 852, height: 393)
        host.view.frame = CGRect(origin: .zero, size: landscapeSize)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        await drainMainQueue()
        #expect(host.view.bounds.size == landscapeSize)
        let landscapeConfig = TrainingLayoutConfiguration.resolve(
            containerSize: landscapeSize,
            isRegularWidthAndHeight: false,
            deviceFamily: .phone
        )
        #expect(landscapeConfig.dualPaneAxis == .horizontal)

        // 若无窗口宿主已具象化双屏 KLineView，额外验证大周期触发十字光标与往返旋转同步
        let landscapeViews = collectKLineViews(in: host.view)
        if landscapeViews.count == 2,
           let upperLandscape = landscapeViews.first(where: { $0.panel == .upper }),
           let lowerLandscape = landscapeViews.first(where: { $0.panel == .lower }),
           let longPress = lowerLandscape.gestureRecognizers?.first(where: { $0 is UILongPressGestureRecognizer }),
           let delegateTarget = longPress.delegate as? ChartGestureArbiter {
            let lowerFrame = lowerLandscape.renderState.viewport.mainChartFrame
            let touchPoint = CGPoint(x: lowerFrame.minX + lowerFrame.width * 0.25, y: lowerFrame.midY)
            delegateTarget.onLongPress?(touchPoint, .began)
            delegateTarget.onLongPress?(CGPoint(x: touchPoint.x + 8, y: touchPoint.y), .changed)
            delegateTarget.onLongPress?(CGPoint(x: touchPoint.x + 8, y: touchPoint.y), .ended)
            await drainMainQueue()

            #expect(lowerLandscape.renderState.crosshairPoint != nil)
            #expect(upperLandscape.renderState.syncedCrosshair != nil)
            let upperMapperLandscape = CoordinateMapper(
                viewport: upperLandscape.renderState.viewport,
                displayScale: upperLandscape.traitCollection.displayScale
            )
            #expect(
                CrosshairLayout.resolveSynced(
                    target: upperLandscape.renderState.syncedCrosshair,
                    mapper: upperMapperLandscape,
                    candles: upperLandscape.renderState.visibleCandles,
                    frames: upperLandscape.renderState.frames,
                    subCharts: upperLandscape.renderState.subCharts
                ) != nil
            )

            // 横屏 -> 竖屏 -> 再回横屏，双屏光标持续保持可见且合法对齐
            host.view.frame = CGRect(origin: .zero, size: portraitSize)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await drainMainQueue()
            #expect(lowerLandscape.renderState.crosshairPoint != nil)
            #expect(upperLandscape.renderState.syncedCrosshair != nil)

            host.view.frame = CGRect(origin: .zero, size: landscapeSize)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await drainMainQueue()
            #expect(lowerLandscape.renderState.crosshairPoint != nil)
            #expect(upperLandscape.renderState.syncedCrosshair != nil)
        } else {
            // 无窗口 Catalyst 宿主环境至少完成竖屏 <-> 横屏 <-> 竖屏布局往返而不崩溃
            host.view.frame = CGRect(origin: .zero, size: portraitSize)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await drainMainQueue()
            #expect(host.view.bounds.size == portraitSize)

            host.view.frame = CGRect(origin: .zero, size: landscapeSize)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await drainMainQueue()
            #expect(host.view.bounds.size == landscapeSize)
        }
    }

    @Test("WP-A4-13 rightOverhangSync: 联动屏处于右缘半根溢出态时仍自动滚入并绘出可见同步竖线")
    func rightOverhangSyncedTargetTriggersAutoScrollAndResolvesVisible() {
        let h = SyncedHarness(tick: 470, dayCount: 120)
        // 缩放至 20 根并轻移 1.25 step，使 upper 可视末端含当前 latestIndex 但中心 X 溢出 mainFrame.maxX
        h.engine.applyPinch(scale: 4.0, focusX: 200, phase: .began, panel: .upper)
        h.engine.applyPinch(scale: 4.0, focusX: 200, phase: .ended, panel: .upper)
        let bounds = h.upperView.bounds
        let core = RenderStateBuilder.geometryCore(
            mainFrameWidth: bounds.width,
            rawVisible: h.engine.upperPanel.visibleCount,
            candleCount: h.engine.allCandles[.m60]?.count ?? 0,
            currentIdx: 470
        )
        let overhangOffset = 1.25 * core.candleStep
        h.engine.beginPan(panel: .upper)
        h.engine.applyPanOffset(deltaPixels: overhangOffset, renderBounds: bounds, panel: .upper)
        h.engine.endPan(velocity: 0, renderBounds: bounds, panel: .upper)
        h.syncAll()

        let lowerMapper = CoordinateMapper(
            viewport: h.lowerView.renderState.viewport,
            displayScale: h.lowerView.traitCollection.displayScale
        )
        let latestDailyIdx = h.lowerView.renderState.visibleCandles.endIndex - 1
        let targetX = lowerMapper.indexToX(latestDailyIdx)
        let y = h.lowerView.renderState.viewport.mainChartFrame.midY

        h.lowerCoord.enterCrosshairForTesting(at: CGPoint(x: targetX, y: y))
        h.syncAll()

        let upperMapper = CoordinateMapper(
            viewport: h.upperView.renderState.viewport,
            displayScale: h.upperView.traitCollection.displayScale
        )
        let resolved = CrosshairLayout.resolveSynced(
            target: h.upperView.renderState.syncedCrosshair,
            mapper: upperMapper,
            candles: h.upperView.renderState.visibleCandles,
            frames: h.upperView.renderState.frames,
            subCharts: h.upperView.renderState.subCharts
        )
        #expect(resolved != nil)
        if let resolved {
            #expect(resolved.verticalLine.from.x >= h.upperView.renderState.viewport.mainChartFrame.minX)
            #expect(resolved.verticalLine.from.x <= h.upperView.renderState.viewport.mainChartFrame.maxX)
        }
    }

    @Test("WP-A4-14 resizeReReveal: 竖屏→横屏尺寸重排后重居中偏移目标、钳制越界主光标且稳态手动平移不被拉回")
    func resizeReRevealsSyncedTargetClampsPrimaryAndDoesNotFightManualPan() async {
        let h = SyncedHarness(tick: 470, dayCount: 120)
        h.upperView.frame = CGRect(x: 0, y: 0, width: 393, height: 340)
        h.lowerView.frame = CGRect(x: 0, y: 0, width: 393, height: 340)
        h.upperView.layoutIfNeeded()
        h.lowerView.layoutIfNeeded()
        h.syncAll()

        let lowerMapper = CoordinateMapper(
            viewport: h.lowerView.renderState.viewport,
            displayScale: h.lowerView.traitCollection.displayScale
        )
        let targetDailyIdx = h.lowerView.renderState.visibleCandles.startIndex + 4
        let portraitPoint = CGPoint(x: lowerMapper.indexToX(targetDailyIdx), y: 310)
        h.lowerCoord.enterCrosshairForTesting(at: portraitPoint)
        h.syncAll()
        #expect(h.upperView.renderState.syncedCrosshair != nil)

        // 先手动把联动屏推离目标，模拟横屏 width 改变导致像素 offset 漂移出屏
        h.engine.beginPan(panel: .upper)
        h.engine.applyPanOffset(deltaPixels: -h.engine.upperPanel.offset, renderBounds: h.upperView.bounds, panel: .upper)
        h.engine.endPan(velocity: 0, renderBounds: h.upperView.bounds, panel: .upper)
        h.syncAll()

        // 模拟竖屏 (393x340) -> 窄矮横屏 (333x240)
        h.upperView.frame = CGRect(x: 0, y: 0, width: 333, height: 240)
        h.lowerView.frame = CGRect(x: 0, y: 0, width: 333, height: 240)
        h.upperView.layoutIfNeeded()
        h.lowerView.layoutIfNeeded()
        await drainMainQueue()
        h.syncAll()

        let landscapeLowerMapper = CoordinateMapper(
            viewport: h.lowerView.renderState.viewport,
            displayScale: h.lowerView.traitCollection.displayScale
        )
        let resolvedPrimary = CrosshairLayout.resolve(
            at: h.lowerView.renderState.crosshairPoint,
            mapper: landscapeLowerMapper,
            candles: h.lowerView.renderState.visibleCandles,
            frames: h.lowerView.renderState.frames,
            subCharts: h.lowerView.renderState.subCharts
        )
        #expect(resolvedPrimary != nil)

        let landscapeUpperMapper = CoordinateMapper(
            viewport: h.upperView.renderState.viewport,
            displayScale: h.upperView.traitCollection.displayScale
        )
        let resolvedSynced = CrosshairLayout.resolveSynced(
            target: h.upperView.renderState.syncedCrosshair,
            mapper: landscapeUpperMapper,
            candles: h.upperView.renderState.visibleCandles,
            frames: h.upperView.renderState.frames,
            subCharts: h.upperView.renderState.subCharts
        )
        #expect(resolvedSynced != nil)

        // 稳态 bounds 下手动平移联动屏，不得触发自动滚回
        h.engine.beginPan(panel: .upper)
        h.engine.applyPanOffset(deltaPixels: -h.engine.upperPanel.offset, renderBounds: h.upperView.bounds, panel: .upper)
        h.engine.endPan(velocity: 0, renderBounds: h.upperView.bounds, panel: .upper)
        let manualOffset = h.engine.upperPanel.offset
        h.syncAll()
        await drainMainQueue()
        #expect(abs(h.engine.upperPanel.offset - manualOffset) < 1e-4)
    }

    @Test("WP-A4-15 replayAndForcePublish: 后挂载/重建协调器自动重放活跃联动状态，同 K 线重长按强制重发")
    func lateRegistrationReplaysActiveStateAndReEnterForcePublishes() async {
        let h = SyncedHarness(tick: 470, dayCount: 120)
        let lowerFrame = h.lowerView.renderState.viewport.mainChartFrame
        let lowerPoint = CGPoint(x: lowerFrame.midX, y: lowerFrame.midY)
        h.lowerCoord.enterCrosshairForTesting(at: lowerPoint)
        h.syncAll()
        #expect(h.bridge.currentState != nil)

        // 模拟旋转/重建后产生的新 Coordinator 后置注册到同一 CrosshairSyncBridge
        let remountedUpperView = KLineView(frame: CGRect(x: 0, y: 0, width: 420, height: 240))
        let remountedUpperCoord = ChartContainerView.Coordinator(panel: .upper, engine: h.engine)
        remountedUpperCoord.attach(to: remountedUpperView)
        remountedUpperCoord.syncCrosshairBridge(panel: .upper, bridge: h.bridge)
        remountedUpperCoord.sync(
            panel: .upper, engine: h.engine, view: remountedUpperView,
            crosshairOwner: h.owner,
            setCrosshairOwner: { next in h.owner = next }
        )
        remountedUpperCoord.rebuildRenderState(bounds: remountedUpperView.bounds)
        await drainMainQueue()

        #expect(remountedUpperCoord.syncedCrosshairTargetForTesting != nil)
        #expect(remountedUpperView.renderState.syncedCrosshair != nil)

        // 若桥接仍缓存同一状态而联动目标曾被清空，重新长按同根 K 线需 force 广播恢复
        remountedUpperCoord.setSyncedCrosshair(nil)
        #expect(remountedUpperCoord.syncedCrosshairTargetForTesting == nil)
        h.lowerCoord.enterCrosshairForTesting(at: lowerPoint)
        #expect(remountedUpperCoord.syncedCrosshairTargetForTesting != nil)
    }
}
#endif
