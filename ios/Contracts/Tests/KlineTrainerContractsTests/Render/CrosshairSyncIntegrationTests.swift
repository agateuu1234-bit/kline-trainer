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

    @Test("WP-A4-3 cleanup: 退出光标、切入画线模式、切单屏与切周期均彻底清空双屏")
    func exitDrawingSinglePaneAndPeriodSwitchClearBothPanels() async {
        let h = SyncedHarness()
        let frame = h.upperView.renderState.viewport.mainChartFrame
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        #expect(h.lowerView.renderState.syncedCrosshair != nil)

        h.upperCoord.exitCrosshairForTesting()
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.bridge.currentState == nil)

        // 双屏 -> 单屏：清空主副屏与桥接状态
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        _ = h.engine.togglePaneMode(for: .upper)
        h.syncAll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.bridge.currentState == nil)
        #expect(h.owner == nil)

        // 单屏下唤醒十字光标后切回双屏：不得把单屏遗留光标带入新双屏（R1 Major 回归）
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint != nil)
        _ = h.engine.togglePaneMode(for: .upper)
        h.syncAll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.bridge.currentState == nil)
        #expect(h.owner == nil)

        // 进画线模式彻底清空双屏
        h.upperCoord.enterCrosshairForTesting(at: CGPoint(x: frame.midX, y: frame.midY))
        h.syncAll()
        h.engine.toggleDrawingMode()
        h.syncAll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        h.syncAll()
        #expect(h.upperView.renderState.crosshairPoint == nil)
        #expect(h.lowerView.renderState.syncedCrosshair == nil)
        #expect(h.bridge.currentState == nil)
    }
}
#endif
