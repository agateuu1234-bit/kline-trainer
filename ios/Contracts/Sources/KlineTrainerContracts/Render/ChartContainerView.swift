// Kline Trainer Swift Contracts — C8 ChartContainerView（@Observable→UIKit 桥接 + C7 手势接线）
// Spec: kline_trainer_modules_v1.4.md §C8 (L1409-1467) + §C7 (L1397-1406)
// Design: docs/superpowers/specs/2026-06-07-pr-c8a-chart-container-render-design.md（C8a 渲染）
//        + docs/superpowers/plans/2026-06-07-pr-c8b-chart-interaction-h1.md（C8b 交互）
//
// 平台门：UIKit-only。macOS swift build 编译为空；Catalyst build-for-testing 落 required CI 闸门。
// spec 实现约束：不订阅 ObservationRegistrar（1）；靠 @Bindable 触发重建（2）；KLineView 只收值类型（3）；
// buildRenderState 算值域（4，RenderStateBuilder）；不监听 scenePhase（5）。
// C8b：Coordinator 持 C7 ChartGestureArbiter，attach-once，把手势回调路由进 engine（D1）；
//      长按十字光标为视图层瞬态（Coordinator 本地 + make(crosshair:) 透传，D3）。

#if canImport(UIKit)
import SwiftUI
import UIKit
import CoreGraphics

public struct ChartContainerView: UIViewRepresentable {
    public let panel: PanelId
    @Bindable public var engine: TrainingEngine
    /// RFC-C 跨面板光标互斥：当前持有十字光标的面板（nil=无）。共享 view-state（**不进 engine**，守 spec §4.2 原则）。
    @Binding public var crosshairOwner: PanelId?
    private let drawingTapBridge: ChartDrawingTapBridge?
    private let onTogglePane: (() -> Void)?
    private let onActivatePanel: (() -> Void)?
    private let periodSwipeController: PeriodSwipeTransitionController?
    private let dualPaneAxis: DualPaneLayoutAxis
    private let drawingCallbacks: ChartDrawingInteractionCallbacks
    private var crosshairSyncBridge: CrosshairSyncBridge?

    /// `crosshairOwner` 默认 `.constant(nil)`：保旧 2-arg `init(panel:engine:)` 源兼容（public API 不破坏，codex WB-high）；
    /// TrainingView 传真 binding 启用跨面板互斥，其余调用方（含测试 2-arg）走默认=无跨面板协调。
    public init(panel: PanelId, engine: TrainingEngine, crosshairOwner: Binding<PanelId?> = .constant(nil)) {
        self.panel = panel
        self._engine = Bindable(wrappedValue: engine)
        self._crosshairOwner = crosshairOwner
        self.drawingTapBridge = nil
        self.onTogglePane = nil
        self.onActivatePanel = nil
        self.periodSwipeController = nil
        self.dualPaneAxis = .vertical
        self.drawingCallbacks = ChartDrawingInteractionCallbacks()
    }

    init(panel: PanelId, engine: TrainingEngine,
         crosshairOwner: Binding<PanelId?> = .constant(nil),
         drawingTapBridge: ChartDrawingTapBridge?,
         onTogglePane: (() -> Void)? = nil,
         onActivatePanel: (() -> Void)? = nil,
         periodSwipeController: PeriodSwipeTransitionController? = nil,
         dualPaneAxis: DualPaneLayoutAxis = .vertical,
         drawingCallbacks: ChartDrawingInteractionCallbacks = .init()) {
        self.panel = panel
        self._engine = Bindable(wrappedValue: engine)
        self._crosshairOwner = crosshairOwner
        self.drawingTapBridge = drawingTapBridge
        self.onTogglePane = onTogglePane
        self.onActivatePanel = onActivatePanel
        self.periodSwipeController = periodSwipeController
        self.dualPaneAxis = dualPaneAxis
        self.drawingCallbacks = drawingCallbacks
    }

    public func makeCoordinator() -> Coordinator { Coordinator(panel: panel, engine: engine) }

    func crosshairSyncBridge(_ bridge: CrosshairSyncBridge?) -> Self {
        var copy = self
        copy.crosshairSyncBridge = bridge
        return copy
    }

    public func makeUIView(context: Context) -> KLineView {
        let view = KLineView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    public func updateUIView(_ view: KLineView, context: Context) {
        // 每次重建刷新 Coordinator 的 engine/panel 引用（ChartContainerView 是值类型，可能换 engine）。
        // RFC-C：传当前 crosshairOwner（跨面板互斥读）+ 刷新 setter（Coordinator 写共享态，仅手势回调/延后触发）。
        context.coordinator.syncCrosshairBridge(panel: panel, bridge: crosshairSyncBridge)
        context.coordinator.sync(panel: panel, engine: engine, view: view,
                                 crosshairOwner: crosshairOwner,
                                 setCrosshairOwner: { crosshairOwner = $0 },
                                 drawingTapBridge: drawingTapBridge,
                                 onTogglePane: onTogglePane,
                                 onActivatePanel: onActivatePanel,
                                 periodSwipeController: periodSwipeController,
                                 dualPaneAxis: dualPaneAxis,
                                 drawingCallbacks: drawingCallbacks)
        // codex R3-F1：observation 路径与 layout 路径共用同一带 guard 的 rebuild helper（消除无效 bounds
        // guard 在两路径漂移；SwiftUI 在视图瞬态零尺寸期触发 updateUIView 也不会 clamp offset 吞滚动位置）。
        context.coordinator.rebuildRenderState(bounds: view.bounds)
    }

    public static func dismantleUIView(_ uiView: KLineView, coordinator: Coordinator) {
        coordinator.unregisterDrawingTapBridge()
        coordinator.unregisterCrosshairSyncBridge()
        coordinator.unregisterPeriodSwipeProvider()
    }

    /// C7 手势仲裁接线（spec §C7 + plan v1.5 §手势仲裁规则）。持 arbiter + 视图层十字光标本地状态。
    @MainActor
    public final class Coordinator {
        var panel: PanelId
        weak var engine: TrainingEngine?
        private weak var view: KLineView?
        private let arbiter = ChartGestureArbiter()
        /// P1b-1a-ii D39：画线状态**不再**由 Coordinator 私有持有 —— 真相在 `engine.drawingSession`
        /// （共享容器）。Coordinator 只做「tap → 锚点」的逆映射与投影，不存任何画线状态。
        private let inputController: DrawingInputController = DefaultDrawingInputController()
        /// 视图层瞬态十字光标（D3，不进 engine）。RFC-C：黏滞——长按进入、点击才清。
        public private(set) var crosshairPoint: CGPoint?
        /// RFC-C 黏滞模式是否激活（= crosshairPoint 已置且未点击退出）。
        private var crosshairActive = false
        /// RFC-C 吸附 haptic 去重：上次吸附到的 candle index。
        private var lastSnappedIndex: Int?
        /// RFC-C 吸附震动发生器（UIKit）。
        private let snapHaptic = UIImpactFeedbackGenerator(style: .light)
        /// RFC-C 跨面板光标互斥：写共享 crosshairOwner（updateUIView 每帧刷新；仅手势回调/延后调用，不在 view-update 期同步改 @State）。
        private var setCrosshairOwner: ((PanelId?) -> Void)?
        /// RFC-E follow-up（tap-anywhere）：上一次 sync 观察到的共享 owner（供 self→nil 跃迁判定 + 谓词读）。
        private var lastSyncedOwner: PanelId?
        /// 顶栏 / 相邻面板顶边容差区点击转发桥（weak，生命周期归 TrainingView @State）。
        private weak var drawingTapBridge: ChartDrawingTapBridge?
        /// WP-A4：跨屏十字光标状态广播桥（weak，生命周期归 TrainingView @State）。
        private weak var crosshairSyncBridge: CrosshairSyncBridge?
        /// WP-A4：本面板作为联动屏时的实时对齐目标（主控时为 nil）。
        private var syncedCrosshairTarget: SyncedCrosshairTarget?
        private var lastSyncedPeriod: Period?
        private var lastSyncedPaneMode: PaneDisplayMode?
        private var lastPublishedSyncState: CrosshairSyncState?
        var syncedCrosshairTargetForTesting: SyncedCrosshairTarget? { syncedCrosshairTarget }
        /// D1：面板顶条切换单/双屏与点击切红框回调。
        var onTogglePane: (() -> Void)?
        var onActivatePanel: (() -> Void)?
        var dualPaneAxis: DualPaneLayoutAxis = .vertical
        var onDrawingTouchPoint: ((PanelId, CGPoint, CGSize) -> Void)?
        var onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)?
        weak var periodSwipeController: PeriodSwipeTransitionController?
        private weak var registeredSwipeController: PeriodSwipeTransitionController?
        private var registeredSwipePanel: PanelId?
        private weak var registeredSwipeView: KLineView?
        private var offscreenPreviewView: KLineView?
        private var topBarStyle: MainLegendTopBarStyle {
            guard onTogglePane != nil else { return .legacyTrailingPeriod }
            if let engine, engine.paneMode != .dual {
                return .legendOnly
            }
            return .fusedLeadingPeriodTrailingToggle
        }
        private struct ViewportFreshnessKey: Equatable {
            let viewID: ObjectIdentifier
            let engineID: ObjectIdentifier
            let bounds: CGRect
            let topBarStyle: MainLegendTopBarStyle
            let maxVisibleSubCharts: Int
            let paneMode: PaneDisplayMode
            let period: Period
            let visibleCount: Int
            let offset: CGFloat
            let candleCount: Int
            let globalTickIndex: Int
            let indicatorConfig: ChartIndicatorConfig
            let candleGlyphStyle: CandleGlyphStyle
            let subChartBarStyle: SubChartBarStyle
            let chartSkin: AppChartSkin
        }
        private var lastBuiltViewportKey: ViewportFreshnessKey?
        var arbiterForTesting: ChartGestureArbiter { arbiter }

        private func currentViewportFreshnessKey(
            bounds: CGRect,
            view: KLineView,
            engine: TrainingEngine
        ) -> ViewportFreshnessKey {
            let panelState = (panel == .upper) ? engine.upperPanel : engine.lowerPanel
            let candleCount = engine.allCandles[panelState.period]?.count ?? 0
            return ViewportFreshnessKey(
                viewID: ObjectIdentifier(view),
                engineID: ObjectIdentifier(engine),
                bounds: bounds,
                topBarStyle: topBarStyle,
                maxVisibleSubCharts: currentMaxVisibleSubCharts(for: bounds, view: view, engine: engine),
                paneMode: engine.paneMode,
                period: panelState.period,
                visibleCount: panelState.visibleCount,
                offset: panelState.offset,
                candleCount: candleCount,
                globalTickIndex: engine.tick.globalTickIndex,
                indicatorConfig: engine.effectiveChartIndicatorConfig,
                candleGlyphStyle: engine.candleGlyphStyle,
                subChartBarStyle: engine.subChartBarStyle,
                chartSkin: engine.chartSkin
            )
        }

        private func needsViewportRebuild(bounds: CGRect, view: KLineView, engine: TrainingEngine) -> Bool {
            if bounds.width <= 0 || bounds.height <= 0 { return true }
            guard !view.renderState.visibleCandles.isEmpty else { return true }
            return lastBuiltViewportKey != currentViewportFreshnessKey(bounds: bounds, view: view, engine: engine)
        }

        public init(panel: PanelId, engine: TrainingEngine) {
            self.panel = panel
            self.engine = engine
        }

        /// updateUIView 每次调：刷新引用（值类型 ChartContainerView 可能携新 engine/panel）。
        func sync(panel: PanelId, engine: TrainingEngine, view: KLineView,
                  crosshairOwner: PanelId? = nil,
                  setCrosshairOwner: ((PanelId?) -> Void)? = nil,
                  drawingTapBridge: ChartDrawingTapBridge? = nil,
                  onTogglePane: (() -> Void)? = nil,
                  onActivatePanel: (() -> Void)? = nil,
                  periodSwipeController: PeriodSwipeTransitionController? = nil,
                  dualPaneAxis: DualPaneLayoutAxis = .vertical,
                  drawingCallbacks: ChartDrawingInteractionCallbacks = .init()) {
            syncDrawingTapBridge(panel: panel, bridge: drawingTapBridge)
            syncPeriodSwipeProvider(panel: panel, view: view, controller: periodSwipeController)
            self.panel = panel
            self.engine = engine
            if engine.horizontalFrictionProvider == nil {
                engine.horizontalFrictionProvider = { PeriodSwipeLabPreferences.currentHorizontalFriction() }
            }
            if engine.onHorizontalBoundaryBounce == nil {
                engine.onHorizontalBoundaryBounce = { _, _ in
                    ChartBoundaryHapticsDispatcher.shared.triggerHorizontalBoundaryIfEnabled()
                }
            }
            self.view = view
            self.setCrosshairOwner = setCrosshairOwner
            self.onTogglePane = onTogglePane
            self.onActivatePanel = onActivatePanel
            self.dualPaneAxis = dualPaneAxis
            self.onDrawingTouchPoint = drawingCallbacks.onDrawingTouchPoint
            self.onRequestPeriodSwitch = drawingCallbacks.onRequestPeriodSwitch
            view.panel = panel                                    // Wave 3 13c-R1：draw 区间归属上/下
            view.showsFusedTopBar = (topBarStyle == .fusedLeadingPeriodTrailingToggle)
            view.showsLegacyPeriodBadge = (topBarStyle == .legacyTrailingPeriod)
            view.paneDisplayMode = engine.paneMode
            view.isPanelActive = (engine.activePanel == panel)
            view.copySanitizationMode = engine.copySanitizationMode
            let drawing = isDrawing(engine: engine)
            reconcileCrosshairLifecycleInSync(
                engine: engine,
                crosshairOwner: crosshairOwner,
                drawing: drawing
            )
            arbiter.drawingMode = drawing
        }

        /// attach-once（C7 R6 幂等）：makeUIView 调一次；路由 5 类回调进 engine。
        func attach(to view: UIView) {
            let klineView = view as? KLineView
            self.view = klineView
            klineView?.panel = panel                              // Wave 3 13c-R1：首帧前初值（sync 后续刷新）
            // Wave 3 修 #2：layout 拿到有效 bounds 时用当前 engine 重算 renderState。
            // 静态 engine（Review：tick 冻结无 observation 触发 updateUIView）首帧零 bounds → .empty 后永不重算致空白；
            // 本回调补此路径（attach-once，闭包读 self.engine/self.panel，sync 后续刷新引用故恒为当前值）。
            klineView?.onBoundsChange = { [weak self] bounds in
                self?.rebuildRenderState(bounds: bounds)
            }
            wirePanAndPinchCallbacks()
            wireVerticalPeriodCallbacks()
            wireCrosshairCallbacks()
            wireLegendCallbacks()
            wireDrawingAndTapCallbacks(on: klineView)
            arbiter.attach(to: view)
        }

        private func wirePanAndPinchCallbacks() {
            arbiter.onPan = { [weak self] deltaX, velocityX, phase in
                self?.handlePanPhase(deltaX: deltaX, velocityX: velocityX, phase: phase)
            }
            arbiter.onPinch = { [weak self] scale, focus, phase in
                guard let self, let engine = self.engine else { return }
                if phase == .began {
                    self.periodSwipeController?.cancelTransition()
                }
                engine.applyPinch(scale: scale, focusX: focus.x, phase: phase, panel: self.panel)
            }
        }

        private func handlePanPhase(deltaX: CGFloat, velocityX: CGFloat, phase: GesturePhase) {
            guard let engine, let view else { return }
            switch phase {
            case .began:
                periodSwipeController?.cancelTransition()
                engine.beginPan(panel: panel)
            case .changed:   // R1b-wire：传 view.bounds，engine 内部算边界 + drag full-clamp（D1）
                engine.applyPanOffset(deltaPixels: deltaX, renderBounds: view.bounds, panel: panel)
            case .ended:     // R1b-wire：传 view.bounds，engine 内部算边界 + 机制 A 速度方向分派
                engine.endPan(velocity: velocityX, renderBounds: view.bounds, panel: panel)
            case .cancelled:
                engine.cancelPan(panel: panel)
            }
        }

        private func wireVerticalPeriodCallbacks() {
            arbiter.verticalPeriodSwipePolicyProvider = { [weak self] in
                guard let self, let engine = self.engine else { return .standard }
                return self.isDrawing(engine: engine) ? .guarded : .standard
            }
            // RFC-C：two-finger 不再切周期（改单指竖滑）——不接 onTwoFingerSwipe。
            arbiter.onVerticalSwipe = { [weak self] swipe in
                self?.handleVerticalPeriodSwipe(swipe)
            }
            arbiter.onVerticalDrag = { [weak self] emission in
                guard let self, let engine = self.engine else { return }
                self.periodSwipeController?.handleVerticalDragEmission(emission, engine: engine)
            }
        }

        private func handleVerticalPeriodSwipe(_ swipe: SwipeDirection) {
            guard let engine else { return }
            let dir = periodDirection(for: swipe)
            let velocityY = arbiter.lastVerticalSwipeVelocityY
            if onRequestPeriodSwitch?(dir, swipe, velocityY) == true {
                return
            }
            if let periodSwipeController {
                periodSwipeController.performAnimatedSwitch(swipe: swipe, engine: engine, velocityY: velocityY)
            } else {
                engine.switchPeriodCombo(direction: dir)
            }
        }

        private func wireCrosshairCallbacks() {
            arbiter.onLongPress = { [weak self] location, phase in
                self?.handleLongPress(location: location, phase: phase)
            }
            arbiter.onCrosshairMove = { [weak self] location in
                guard let self, self.crosshairActive else { return }
                self.moveCrosshair(to: location)                 // 松手后再拖动移光标（图仍冻结）
            }
            arbiter.onCrosshairExit = { [weak self] in
                self?.exitCrosshair()
            }
            arbiter.onShouldExitRemoteCrosshair = { [weak self] in
                guard let self else { return false }
                // 「有**别的**面板持光标」——必须排除自持（codex WB-3）：drawing 激活的异步 owner 释放窗口内
                // crosshairMode 已 false 但 lastSyncedOwner 仍==自己，若不排除会把首个画线 tap 误判成退光标吞掉。
                return CrosshairTapResolver.remoteOwnerPresent(syncedOwner: self.lastSyncedOwner, panel: self.panel)
            }
        }

        private func handleLongPress(location: CGPoint, phase: GesturePhase) {
            switch phase {
            case .began:
                guard let engine, !isDrawing(engine: engine) else { return }
                enterCrosshair(at: location)                     // drawing 优先：drawing 时不进光标
            case .changed:
                if crosshairActive { moveCrosshair(to: location) }
            case .ended, .cancelled:
                break                                            // 黏滞：松手保留，不清
            }
        }

        private func wireLegendCallbacks() {
            arbiter.onHandleLegendTap = { [weak self] point in
                self?.handleLegendTap(at: point, in: self?.view) ?? false
            }
            arbiter.onHandleLegendPan = { [weak self] point, deltaX, phase in
                self?.handleLegendPan(at: point, deltaX: deltaX, phase: phase, in: self?.view) ?? false
            }
        }

        private func wireDrawingAndTapCallbacks(on klineView: KLineView?) {
            arbiter.onTap = { [weak self] point in
                self?.handleDrawingTap(at: point)
            }
            arbiter.onNonDrawingTap = { [weak self] in
                self?.onActivatePanel?()
            }
            arbiter.onChartTap = { [weak self] point in
                self?.handleNonDrawingChartTap(at: point)
            }
            klineView?.onTouchDown = { [weak self] point in
                self?.captureNodeDragCandidate(at: point)
            }
            self.view?.onMultiTouchBegan = { [weak self] in
                self?.nodeDragCandidate = nil            // D140c fail-closed
            }
            arbiter.onSingleTouchDown = { [weak self] point in
                self?.captureNodeDragCandidate(at: point)
            }
            arbiter.onMultiTouchDown = { [weak self] in
                self?.view?.onMultiTouchBegan?()
            }
            arbiter.onHasNodeDragCandidate = { [weak self] in
                self?.acceptNodeDragCandidate() ?? false
            }
            arbiter.onNodeDrag = { [weak self] translation, phase in
                self?.handleNodeDrag(translation: translation, phase: phase)
            }
        }

        private func registerObservationDependencies(engine: TrainingEngine) {
            // ⚠️ P1b-1a-ii 回归修复：SwiftUI 用 withObservationTracking 包裹 updateUIView，
            // 必须在 bounds 守卫之前无条件读取所有依赖字段，防止首帧 bounds == 0 时漏订阅导致冻结。
            _ = (panel == .upper) ? engine.upperPanel.revision : engine.lowerPanel.revision
            _ = engine.tick.globalTickIndex
            _ = engine.chartIndicatorConfig
            _ = engine.indicatorCycleState
            _ = engine.candleGlyphStyle
            _ = engine.subChartBarStyle
            _ = engine.chartSkin
            _ = engine.copySanitizationMode
            _ = engine.paneMode
            _ = engine.activePanel
            _ = engine.drawingSession.selectedPanel
            _ = engine.drawingSession.selectedDrawingID
            _ = engine.drawingSession.selectedNodeIndex
            _ = engine.drawingSession.drawModeFocusedNodeIndex
            _ = engine.drawingSession.polylineDraftFocusedNodeIndex
            _ = engine.drawingSession.nodeDragOwner
            _ = engine.drawingSession.pendingAnchors
            _ = engine.drawingSession.pendingAnchorPanel
            _ = engine.drawingSession.defaultStyle
            _ = engine.drawingSession.activeDrawingTool
            _ = engine.drawingSession.mode
            _ = engine.drawingSession.isPolylineDraftActive
            _ = engine.drawingSession.activeTextEdit
            _ = engine.drawingSession.selectedLayer
            _ = engine.drawingSession.revealingHiddenOriginals
            _ = engine.reviewDrawingsRevision
            _ = engine.loadedReviewHiddenIds
        }

        /// Wave 3 修 #2：bounds 依赖渲染的**唯一**入口——updateUIView（observation 驱动）与 KLineView.layoutSubviews
        /// （layout 驱动，经 onBoundsChange）都经此。先记录 bounds 再 make，含无效 bounds guard（两路径不漂移）。
        /// 覆盖静态界面（Review）无 observation 触发 updateUIView 的路径 + observation/layout 瞬态零尺寸的 offset 保护。
        func rebuildRenderState(bounds: CGRect) {
            guard let view, let engine else { return }
            registerObservationDependencies(engine: engine)
            // codex R2-F1：瞬态零尺寸 layout（导航/分屏/旋转过渡）不得改 engine 状态。recordRenderBounds(.zero)
            // 会被当 resize → 零宽 offsetBounds → 把 panel offset clamp 到 0（吞掉用户滚动位置，不可逆）；
            // make(.zero) 也只返 .empty。故无效 bounds 直接早返——零→有效的后续 layout 仍会重建（lastLaidOutBounds 已记 .zero）。
            guard bounds.width > 0, bounds.height > 0 else {
                // codex R2-M2 fix：这条早退发生在 mapper 发布（下方 `setViewportMapper`）之前——若不清，
                // `DrawingSession.viewportMappers` 会保留上一帧的旧值，几何门（`DrawingEditRouter`）拿它
                // 误判「此刻仍可见」。失败方向不安全：可能放行 `deleteSelected`/`applyStyle`，而当下
                // 根本没有任何有效渲染视口。⚠️ 只清 mapper（DrawingSession 的 `@ObservationIgnored`
                // 纯 UI 状态）——绝不碰 engine，理由与上面这条早退存在的原因相同（`recordRenderBounds(.zero)`
                // 会吞掉用户滚动位置，不可逆）。
                engine.drawingSession.clearViewportMapper(panel: panel)
                engine.drawingSession.setPreviewSource(nil, panel: panel)
                lastBuiltViewportKey = nil
                refreshSelectionGeometryHint(engine: engine)
                return
            }
            // codex R1-F1：与 updateUIView 同序先记录 bounds——pinch（读 engine 缓存 bounds，无 bounds 入参）/
            // 画线 range / resize 归一都依赖 lastRenderedBounds。静态界面（Review）只走本路径，若不同步则
            // 缓存停在 .zero → 出图后 pinch no-op。recordRenderBounds 内 `previous!=bounds` 守卫保幂等，不扰常态。
            engine.recordRenderBounds(bounds, panel: panel)
            let makeToken = RenderSignposter.beginMake(panel: panel)
            let maxVisibleSubs = currentMaxVisibleSubCharts(for: bounds, view: view, engine: engine)
            let activeSynced = (crosshairPoint == nil) ? syncedCrosshairTarget : nil
            let newState = RenderStateBuilder.make(
                engine: engine,
                panel: panel,
                bounds: bounds,
                crosshairInput: CrosshairRenderInput(
                    primaryPoint: crosshairPoint,
                    syncedTarget: activeSynced
                ),
                options: RenderBuildOptions(
                    topBarStyle: topBarStyle,
                    maxVisibleSubCharts: maxVisibleSubs
                )
            )
            RenderSignposter.end(makeToken)
            view.renderState = newState
            publishDrawingSessionSources(newState: newState, bounds: bounds, view: view, engine: engine)
            refreshSelectionGeometryHint(engine: engine)
            scheduleStickyCrosshairRepublishIfNeeded(state: newState, view: view, engine: engine)
        }

        private func publishDrawingSessionSources(
            newState: KLineRenderState,
            bounds: CGRect,
            view: KLineView,
            engine: TrainingEngine
        ) {
            let session = engine.drawingSession
            if newState.visibleCandles.isEmpty {
                session.clearViewportMapper(panel: panel)
                session.setPreviewSource(nil, panel: panel)
                lastBuiltViewportKey = nil
            } else {
                lastBuiltViewportKey = currentViewportFreshnessKey(bounds: bounds, view: view, engine: engine)
                session.setViewportMapper(
                    CoordinateMapper(viewport: newState.viewport,
                                     displayScale: view.traitCollection.displayScale),
                    panel: panel
                )
                session.setPreviewSource(
                    DrawingSession.LoupePreviewSource(
                        viewport: newState.viewport,
                        visibleCandles: newState.visibleCandles,
                        displayScale: view.traitCollection.displayScale
                    ),
                    panel: panel
                )
            }
        }

        /// PD2：只在值真的变了时才刷新几何提示（延后到 view-update 期之后写 `@Observable`）。
        /// 三处调用共用同一份，避免各写一遍漂移——正常渲染完之后 / 无效 bounds 早退 / 本面板尚无
        /// candles，`rebuildRenderState` 这三个分支都会让 mapper 变化，提示都要跟着走。
        /// 置灰提示：只有**选中所在的那个面板**负责刷新（另一个面板的视口与它无关），
        /// 且只在值**真的会变**时才派发（平移每帧都派发 = 无谓开销）。
        /// ⚠️ **必须延后一个 runloop**：本函数的调用点之一是 `updateUIView`（视图更新期），
        ///    期间改 @Observable 是 SwiftUI 明令的未定义行为；`:105` 释放 crosshairOwner 用的是
        ///    同一条逃生门。提示晚一拍无害——真正的门是路由在写入瞬刻的那次重算（PD2）。
        private func refreshSelectionGeometryHint(engine: TrainingEngine) {
            let session = engine.drawingSession
            guard session.selectedPanel == panel,
                  DrawingEditRouter.selectionGeometryVisible(engine: engine) != session.selectionGeometryVisible
            else { return }
            DispatchQueue.main.async { [weak engine] in
                guard let engine else { return }
                // 在**执行时**重算，不用捕获的旧值（期间状态可能又变了）。
                engine.drawingSession.setSelectionGeometryVisible(
                    DrawingEditRouter.selectionGeometryVisible(engine: engine))
            }
        }

        /// P1b-1a-ii D42：「现在能不能画」的**唯一判据** = 全局会话开关。
        /// **不得**再读面板 `interactionMode` 作第二判据（两个判据必然漂移；引擎侧不变量
        /// 「drawingModeActive ⇔ 两面板 .drawing」由 begin/endDrawingSessionIfActive 维持）。
        private func isDrawing(engine: TrainingEngine) -> Bool {
            engine.drawingSession.drawingModeActive
        }

        private func currentMaxVisibleSubCharts(
            for bounds: CGRect,
            view: KLineView,
            engine: TrainingEngine
        ) -> Int {
            let isLargeScreen = view.traitCollection.horizontalSizeClass == .regular
                && view.traitCollection.verticalSizeClass == .regular
            let formFactor: SubChartCapacityPolicy.ScreenFormFactor =
                AppOrientationController.currentDeviceFamily == .padOrDesktop
                ? .largeTabletOrDesktop
                : SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: isLargeScreen)
            let referenceSize = (view.window?.bounds.size).flatMap {
                ($0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0) ? $0 : nil
            } ?? bounds.size
            let livePanelHeight = (bounds.height.isFinite && bounds.height > 0) ? bounds.height : nil
            return SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: engine.paneMode,
                orientation: SubChartCapacityPolicy.orientation(boundsSize: referenceSize),
                formFactor: formFactor,
                panelHeight: livePanelHeight
            )
        }

        /// 设置/清空主操作屏或联动屏十字光标并即时重渲染（视图层瞬态，不经 SwiftUI observation）。
        private func setCrosshair(_ point: CGPoint?) {
            crosshairPoint = point
            guard let view, let engine else { return }
            // Wave 3 13c-R1：crosshair 旁路 make 用独立区间名（make-crosshair-*），与 update-pass make 分离
            let makeToken = RenderSignposter.beginMakeCrosshair(panel: panel)
            let maxVisibleSubs = currentMaxVisibleSubCharts(for: view.bounds, view: view, engine: engine)
            let activeSynced = (point == nil) ? syncedCrosshairTarget : nil
            let newState = RenderStateBuilder.make(
                engine: engine,
                panel: panel,
                bounds: view.bounds,
                crosshairInput: CrosshairRenderInput(
                    primaryPoint: point,
                    syncedTarget: activeSynced
                ),
                options: RenderBuildOptions(
                    topBarStyle: topBarStyle,
                    maxVisibleSubCharts: maxVisibleSubs
                )
            )
            RenderSignposter.end(makeToken)
            view.renderState = newState
        }

        private func setSyncedCrosshair(_ target: SyncedCrosshairTarget?) {
            syncedCrosshairTarget = target
            if !crosshairActive {
                setCrosshair(nil)
            }
        }

        /// B2.6 §1.3 进入黏滞十字光标：放开至主图 + 全部可见副图区域；顶部图例安全带外守卫仍生效。
        private func enterCrosshair(at location: CGPoint) {
            guard let view else { return }
            let state = view.renderState
            let vp = state.viewport
            guard vp.geometry.candleStep > 0,
                  !state.visibleCandles.isEmpty,
                  CrosshairLayout.containsInteractivePoint(
                      location,
                      mainPlotFrame: vp.mainChartFrame,
                      frames: state.frames,
                      subCharts: state.subCharts
                  ) else { return }
            syncedCrosshairTarget = nil
            crosshairActive = true
            arbiter.crosshairMode = true
            periodSwipeController?.cancelTransition()
            setCrosshairOwner?(panel)              // RFC-C：宣示持有光标 → 另一面板 sync 见 owner≠自己即退出（跨面板互斥）
            snapHaptic.prepare()
            lastSnappedIndex = nil
            lastPublishedSyncState = nil
            moveCrosshair(to: location)
        }

        /// B2.6 §1.3 移动光标：允许在主图与全部可见副图之间连续滑动；越界则保留上次有效位置，不消失。
        private func moveCrosshair(to location: CGPoint) {
            guard let view else { return }
            let state = view.renderState
            let vp = state.viewport
            guard vp.geometry.candleStep > 0,
                  !state.visibleCandles.isEmpty,
                  CrosshairLayout.containsInteractivePoint(
                      location,
                      mainPlotFrame: vp.mainChartFrame,
                      frames: state.frames,
                      subCharts: state.subCharts
                  ) else { return }
            setCrosshair(location)
            let latestState = view.renderState
            let mapper = CoordinateMapper(
                viewport: latestState.viewport,
                displayScale: view.traitCollection.displayScale
            )
            let idx = CrosshairLayout.snappedCandleIndex(
                at: location.x,
                mapper: mapper,
                candles: latestState.visibleCandles
            )
            if idx != lastSnappedIndex {
                snapHaptic.impactOccurred()
                lastSnappedIndex = idx
                if let engine, engine.paneMode == .dual {
                    publishSyncedCrosshair(
                        snappedIndex: idx,
                        visibleCandles: latestState.visibleCandles,
                        engine: engine
                    )
                }
            }
        }

        /// RFC-C 退出黏滞：清光标 + arbiter 解冻 + 复位 haptic 去重。
        /// `releaseOwnership`：user 主动退出（点击）/进画线 → true 释放共享 owner；被另一面板接管退出 → false（对方持有，不碰）。
        private func exitCrosshair(releaseOwnership: Bool = true) {
            demotePrimaryCrosshair(clearSyncedTarget: true)
            if releaseOwnership {
                crosshairSyncBridge?.clear()
                setCrosshairOwner?(nil)
            }
        }

        private func demotePrimaryCrosshair(clearSyncedTarget: Bool) {
            crosshairActive = false
            arbiter.crosshairMode = false
            lastSnappedIndex = nil
            lastPublishedSyncState = nil
            if clearSyncedTarget {
                syncedCrosshairTarget = nil
            }
            setCrosshair(nil)
        }

        func enterCrosshairForTesting(at location: CGPoint) { enterCrosshair(at: location) }
        func moveCrosshairForTesting(to location: CGPoint) { moveCrosshair(to: location) }
        func exitCrosshairForTesting() { exitCrosshair(releaseOwnership: true) }

        func syncCrosshairBridge(panel: PanelId, bridge: CrosshairSyncBridge?) {
            if self.crosshairSyncBridge !== bridge || self.panel != panel {
                self.crosshairSyncBridge?.unregister(panel: self.panel, owner: self)
            }
            self.crosshairSyncBridge = bridge
            bridge?.register(panel: panel, owner: self) { [weak self] state in
                self?.applySyncedCrosshair(state)
            }
        }

        func unregisterCrosshairSyncBridge() {
            crosshairSyncBridge?.unregister(panel: panel, owner: self)
            crosshairSyncBridge = nil
        }

        private func reconcileCrosshairLifecycleInSync(
            engine: TrainingEngine,
            crosshairOwner: PanelId?,
            drawing: Bool
        ) {
            let currentPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
            let periodChanged = lastSyncedPeriod != nil && lastSyncedPeriod != currentPeriod
            let paneModeChanged = lastSyncedPaneMode != nil && lastSyncedPaneMode != engine.paneMode
            lastSyncedPeriod = currentPeriod
            lastSyncedPaneMode = engine.paneMode
            if (periodChanged || paneModeChanged) && (crosshairActive || syncedCrosshairTarget != nil) {
                demotePrimaryCrosshair(clearSyncedTarget: true)
                scheduleAsyncBridgeClear()
            }

            switch CrosshairTapResolver.resolveSyncExit(
                incomingOwner: crosshairOwner,
                previousOwner: lastSyncedOwner,
                panel: panel,
                crosshairActive: crosshairActive
            ) {
            case .exitTakenOver:
                demotePrimaryCrosshair(clearSyncedTarget: false)
            case .exitOwnerCleared:
                demotePrimaryCrosshair(clearSyncedTarget: true)
            case .none:
                if crosshairOwner == nil, lastSyncedOwner != nil, syncedCrosshairTarget != nil {
                    setSyncedCrosshair(nil)
                }
            }
            lastSyncedOwner = crosshairOwner

            if engine.paneMode != .dual, syncedCrosshairTarget != nil {
                setSyncedCrosshair(nil)
            }
            if drawing && (crosshairActive || syncedCrosshairTarget != nil) {
                demotePrimaryCrosshair(clearSyncedTarget: true)
                scheduleAsyncBridgeClear()
            }
        }

        private func scheduleAsyncBridgeClear() {
            let release = setCrosshairOwner
            let bridge = crosshairSyncBridge
            DispatchQueue.main.async {
                bridge?.clear()
                release?(nil)
            }
        }

        private func buildSyncState(
            snappedIndex: Int,
            visibleCandles: ArraySlice<KLineCandle>,
            engine: TrainingEngine
        ) -> CrosshairSyncState? {
            guard visibleCandles.indices.contains(snappedIndex) else { return nil }
            let period = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
            return CrosshairSyncState(
                sourcePanel: panel,
                sourcePeriod: period,
                sourceCandle: visibleCandles[snappedIndex],
                sourceIndex: snappedIndex
            )
        }

        private func publishSyncedCrosshair(
            snappedIndex: Int,
            visibleCandles: ArraySlice<KLineCandle>,
            engine: TrainingEngine
        ) {
            guard engine.paneMode == .dual,
                  let syncState = buildSyncState(
                      snappedIndex: snappedIndex,
                      visibleCandles: visibleCandles,
                      engine: engine
                  ),
                  syncState != lastPublishedSyncState else {
                return
            }
            lastPublishedSyncState = syncState
            crosshairSyncBridge?.publish(syncState)
        }

        private func scheduleStickyCrosshairRepublishIfNeeded(
            state: KLineRenderState,
            view: KLineView,
            engine: TrainingEngine
        ) {
            guard crosshairActive,
                  let point = crosshairPoint,
                  engine.paneMode == .dual,
                  state.viewport.geometry.candleStep > 0,
                  !state.visibleCandles.isEmpty else {
                return
            }
            let mapper = CoordinateMapper(
                viewport: state.viewport,
                displayScale: view.traitCollection.displayScale
            )
            let snappedIdx = CrosshairLayout.snappedCandleIndex(
                at: point.x,
                mapper: mapper,
                candles: state.visibleCandles
            )
            guard let updated = buildSyncState(
                snappedIndex: snappedIdx,
                visibleCandles: state.visibleCandles,
                engine: engine
            ), updated != lastPublishedSyncState else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.crosshairActive,
                      let currentEngine = self.engine,
                      let currentView = self.view,
                      currentEngine.paneMode == .dual,
                      let currentPoint = self.crosshairPoint else {
                    return
                }
                let latestState = currentView.renderState
                guard latestState.viewport.geometry.candleStep > 0,
                      !latestState.visibleCandles.isEmpty else {
                    return
                }
                let latestMapper = CoordinateMapper(
                    viewport: latestState.viewport,
                    displayScale: currentView.traitCollection.displayScale
                )
                let latestIdx = CrosshairLayout.snappedCandleIndex(
                    at: currentPoint.x,
                    mapper: latestMapper,
                    candles: latestState.visibleCandles
                )
                self.lastSnappedIndex = latestIdx
                self.publishSyncedCrosshair(
                    snappedIndex: latestIdx,
                    visibleCandles: latestState.visibleCandles,
                    engine: currentEngine
                )
            }
        }

        private func applySyncedCrosshair(_ state: CrosshairSyncState?) {
            guard let state else {
                if syncedCrosshairTarget != nil {
                    setSyncedCrosshair(nil)
                }
                return
            }
            guard let engine,
                  let view,
                  engine.paneMode == .dual,
                  !isDrawing(engine: engine),
                  state.sourcePanel != panel else {
                return
            }
            if crosshairActive {
                crosshairActive = false
                arbiter.crosshairMode = false
                lastSnappedIndex = nil
                lastPublishedSyncState = nil
                crosshairPoint = nil
            }
            let targetPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
            let allTarget = engine.allCandles[targetPeriod] ?? []
            let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles
            guard let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
                candles: allTarget,
                tick: engine.tick.globalTickIndex,
                atomic: atomic
            ) else {
                setSyncedCrosshair(nil)
                return
            }
            let revealed = allTarget[0...currentIdx]
            let aligned = CrosshairTimeAlignment.align(
                sourcePeriod: state.sourcePeriod,
                sourceCandle: state.sourceCandle,
                sourceIndex: state.sourceIndex,
                targetPeriod: targetPeriod,
                revealedTargetCandles: revealed
            )
            if let aligned, !view.bounds.isEmpty {
                _ = engine.scrollPanelToRevealCandle(
                    index: aligned.snappedIndex,
                    renderBounds: view.bounds,
                    panel: panel
                )
            }
            setSyncedCrosshair(aligned)
        }

        func unregisterDrawingTapBridge() {
            drawingTapBridge?.unregister(panel: panel, owner: self)
            drawingTapBridge = nil
        }

        func unregisterPeriodSwipeProvider() {
            if let oldPanel = registeredSwipePanel {
                registeredSwipeController?.unregisterSnapshotProviders(for: oldPanel, owner: self)
            }
            registeredSwipeController = nil
            registeredSwipePanel = nil
            registeredSwipeView = nil
            periodSwipeController = nil
        }

        private func syncPeriodSwipeProvider(panel: PanelId, view: KLineView, controller: PeriodSwipeTransitionController?) {
            if registeredSwipeController === controller,
               registeredSwipePanel == panel,
               registeredSwipeView === view {
                periodSwipeController = controller
                return
            }
            if let oldPanel = registeredSwipePanel {
                registeredSwipeController?.unregisterSnapshotProviders(for: oldPanel, owner: self)
            }
            periodSwipeController = controller
            registeredSwipeController = controller
            registeredSwipePanel = panel
            registeredSwipeView = (controller != nil) ? view : nil
            controller?.registerPreSwitchSnapshotProvider(for: panel, owner: self) { [weak view] in
                guard let view, let image = Self.rasterizeKLineView(view, traitCollection: view.traitCollection) else { return nil }
                return PanelSnapshot(image: image, size: view.bounds.size)
            }
            controller?.registerPostSwitchSnapshotProvider(for: panel, owner: self) { [weak self, weak view] in
                guard let self, let view, let engine = self.engine else { return nil }
                view.showsFusedTopBar = (self.topBarStyle == .fusedLeadingPeriodTrailingToggle)
                view.showsLegacyPeriodBadge = (self.topBarStyle == .legacyTrailingPeriod)
                view.paneDisplayMode = engine.paneMode
                view.isPanelActive = (engine.activePanel == self.panel)
                self.rebuildRenderState(bounds: view.bounds)
                guard let image = Self.rasterizeKLineView(view, traitCollection: view.traitCollection) else { return nil }
                return PanelSnapshot(image: image, size: view.bounds.size)
            }
            controller?.registerPreviewSnapshotProvider(for: panel, owner: self) { [weak self, weak view] direction in
                guard let self, let view, let engine = self.engine,
                      view.bounds.width > 0, view.bounds.height > 0,
                      let preview = engine.previewPanelStatesAfterStep(direction) else {
                    return nil
                }
                let previewView: KLineView
                if let existing = self.offscreenPreviewView {
                    previewView = existing
                } else {
                    let created = KLineView(frame: view.bounds)
                    self.offscreenPreviewView = created
                    previewView = created
                }
                previewView.frame = view.bounds
                previewView.panel = self.panel
                previewView.overrideUserInterfaceStyle = view.overrideUserInterfaceStyle != .unspecified
                    ? view.overrideUserInterfaceStyle
                    : view.traitCollection.userInterfaceStyle
                previewView.showsFusedTopBar = (self.topBarStyle == .fusedLeadingPeriodTrailingToggle)
                previewView.showsLegacyPeriodBadge = (self.topBarStyle == .legacyTrailingPeriod)
                previewView.paneDisplayMode = engine.paneMode
                previewView.isPanelActive = (engine.activePanel == self.panel)
                let maxSubCharts = self.currentMaxVisibleSubCharts(for: view.bounds, view: view, engine: engine)
                let targetPanelState = (self.panel == .upper) ? preview.upper : preview.lower
                previewView.renderState = RenderStateBuilder.make(
                    engine: engine,
                    panel: self.panel,
                    bounds: view.bounds,
                    crosshair: nil,
                    topBarStyle: self.topBarStyle,
                    maxVisibleSubCharts: maxSubCharts,
                    panelStateOverride: targetPanelState,
                    previewPanelPeriods: (preview.upper.period, preview.lower.period)
                )
                guard let image = Self.rasterizeKLineView(
                    previewView,
                    traitCollection: view.traitCollection,
                    forceRedraw: true
                ) else { return nil }
                return PanelSnapshot(image: image, size: view.bounds.size)
            }
        }

        internal static func rasterizeKLineView(
            _ view: KLineView,
            traitCollection: UITraitCollection? = nil,
            forceRedraw: Bool = false
        ) -> UIImage? {
            guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
            let baseTraits = traitCollection ?? view.traitCollection
            let effectiveTraits = view.overrideUserInterfaceStyle == .unspecified
                ? baseTraits
                : baseTraits.modifyingTraits { $0.userInterfaceStyle = view.overrideUserInterfaceStyle }
            let format = UIGraphicsImageRendererFormat.default()
            format.opaque = true
            format.preferredRange = .standard
            format.scale = max(1, effectiveTraits.displayScale)
            let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
            return renderer.image { ctx in
                let skin = view.renderState.chartSkin
                if skin.usesOpaqueCanvasBackground {
                    let baseScheme: AppColorScheme = (effectiveTraits.userInterfaceStyle == .dark) ? .dark : .light
                    let effectiveScheme = skin.effectiveColorScheme(for: baseScheme)
                    UIChartPalette.palette(for: effectiveScheme, skin: skin).background.setFill()
                } else {
                    // KLineView 本身 backgroundColor = .clear 透出系统底色（OLED 纯黑 #000 / 纯白 #FFF），
                    // 截屏底色必须与 systemBackground 严格一致，杜绝切周期时整屏从纯黑跳变至调色板深灰的闪烁。
                    UIColor.systemBackground.resolvedColor(with: effectiveTraits).setFill()
                }
                ctx.fill(view.bounds)
                if !forceRedraw, !view.hasPendingDisplay, view.layer.contents != nil {
                    view.layer.render(in: ctx.cgContext)
                } else {
                    view.draw(view.bounds)
                }
            }
        }

        private func syncDrawingTapBridge(panel: PanelId, bridge: ChartDrawingTapBridge?) {
            if self.drawingTapBridge !== bridge || self.panel != panel {
                self.drawingTapBridge?.unregister(panel: self.panel, owner: self)
            }
            self.drawingTapBridge = bridge
            bridge?.register(panel: panel, owner: self) { [weak self] point in
                self?.handleDrawingTap(at: point, clampToMainPlotTop: true)
            }
        }

        private func forwardLowerPanelTopTapIfNeeded(
            at point: CGPoint,
            view: KLineView,
            viewport: ChartViewport
        ) -> Bool {
            guard let bridge = drawingTapBridge,
                  engine?.paneMode == .dual,
                  let forwarded = DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
                      from: panel,
                      point: point,
                      bounds: view.bounds,
                      mainChartFrame: viewport.mainChartFrame,
                      dualAxis: dualPaneAxis
                  ) else { return false }
            bridge.forwardTap(to: .lower, point: forwarded)
            return true
        }

        /// P1b-1a-ii：drawing 模式单指点击落锚 → 投影 engine.drawings/reviewDrawings。
        /// 全链路：tapToAnchor（逆映射）→ drawingSession.addAnchor（归属=**被点的这个面板**，D42）
        ///        → shouldCommit → DrawingEditRouter.commitPendingAndSelect → rebuildRenderState（D85）。
        /// **不再调 engine.commitDrawing(panel:)** —— 那会退出 `.drawing`，即旧的「画一条就退出」（D38）。
        /// 测试入口：`handleDrawingTapForTesting`（internal；生产路径仍只经 arbiter.onTap）。
        func handleDrawingTapForTesting(at point: CGPoint) { handleDrawingTap(at: point) }

        /// B2.6 §1.4: 非画线/非光标/非图例区域点击主图或第 k 个副图槽位时，同步推进全屏指标轮播。
        private func handleNonDrawingChartTap(at point: CGPoint) {
            guard let engine, let view else { return }
            let state = view.renderState
            guard let zone = ChartTapZoneResolver.resolve(
                at: point,
                frames: state.frames,
                subCharts: state.subCharts
            ) else { return }
            switch zone {
            case .mainChart:
                engine.cycleMainIndicator()
            case .subChart(let slotIndex):
                engine.cycleSubChartIndicator(configuredSlotIndex: slotIndex)
            }
        }

        private func isPointShielded(_ point: CGPoint, in session: DrawingSession) -> Bool {
            let panelIndex = (panel == .upper) ? 0 : 1
            switch session.shield[panelIndex] ?? .unshielded {
            case .unshielded: break
            case .pending: return true
            case .rect(let shield): if shield.contains(point) { return true }
            }
            if let inputShield = session.textInputShields[panelIndex], inputShield.contains(point) {
                return true
            }
            return false
        }

        private func notifyDrawingTouchIfUnshielded(_ point: CGPoint) {
            guard let engine,
                  let view,
                  !view.bounds.isEmpty,
                  engine.drawingSession.drawingModeActive,
                  !isPointShielded(point, in: engine.drawingSession) else { return }
            onDrawingTouchPoint?(panel, point, view.bounds.size)
        }

        private func handleDrawingTap(at point: CGPoint) {
            handleDrawingTap(at: point, clampToMainPlotTop: false)
        }

        private func handleDrawingTap(at point: CGPoint, clampToMainPlotTop: Bool) {
            guard let engine, let view else { return }
            let session = engine.drawingSession
            guard session.drawingModeActive, let tool = session.activeDrawingTool else { return }
            // 1a-iv（codex plan-R2-high）：画线模式现在可以有惯性。**顺序 load-bearing**：
            //   ① 停两面板减速 + 归一 → ② 重建 renderState（让 viewport 与已 settle 的 offset 一致）
            //   → ③ 才能拿 viewport 做映射。漏掉②等于没修：viewport 仍是停之前那一帧的。
            // 语义选「点一下先截住惯性」而非「惯性期间拒收 tap」：后者会让用户在图还在滑时点了没反应。
            let settled = engine.settleDeceleration(initiatedBy: panel)
            if settled || needsViewportRebuild(bounds: view.bounds, view: view, engine: engine) {
                rebuildRenderState(bounds: view.bounds)
            }
            // 空图表（candleStep==0）→ xToIndex 会 Int(NaN) 崩溃 → 守卫（spec §四 load-bearing）。
            let viewport = view.renderState.viewport
            guard viewport.geometry.candleStep > 0 else { return }
            // 1a-iii 切片2 Task2（codex 计划-R14-F1/R17-F2）：三态互斥，无需再判布尔量。
            // `.pending` = 面板已挂载但几何未收敛 → 拒收一切（代价：刚展开面板的极短瞬间少响应一次点击；
            // 收益：**永远不会**因盾未就位而落出幽灵线并 autosave，不可逆）。`.rect` 是面板局部坐标，与 point 同一空间。
            switch session.shield[panel == .upper ? 0 : 1] ?? .unshielded {
            case .unshielded:      break
            case .pending:         return
            case .rect(let shield): if shield.contains(point) { return }
            }
            if let inputShield = session.textInputShields[panel == .upper ? 0 : 1],
               inputShield.contains(point) {
                return
            }
            if forwardLowerPanelTopTapIfNeeded(at: point, view: view, viewport: viewport) { return }
            if session.isTextEditingActive {
                _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
                rebuildRenderState(bounds: view.bounds)
                return
            }
            let effectivePoint = clampToMainPlotTop
                ? CGPoint(x: point.x, y: max(point.y, viewport.mainChartFrame.minY))
                : point
            var shouldNotifyDrawingTouch = false
            defer {
                if shouldNotifyDrawingTouch {
                    notifyDrawingTouchIfUnshielded(effectivePoint)
                }
            }
            let mapper = CoordinateMapper(viewport: viewport, displayScale: view.traitCollection.displayScale)
            let nodeHitRadius = DrawingNodeGeometry.hitRadius(for: AppOrientationController.currentDeviceFamily)
            // D38/D54（1b-i PR-3）：盾之后才分叉 —— 落在面板上的点击**既不落锚、也不选中**（D53）。
            switch session.mode {
            case .draw:
                // D174 2A：画线态拖动节点进行中，忽略另一指的误触落锚
                guard !DrawingEditRouter.nodeDragInFlight(engine: engine) else { return }
                shouldNotifyDrawingTouch = true
                // A1 Task 6：折线草稿态轻点已有节点切换 ◎ 焦点并吞掉落锚，节点外继续走加锚流程
                if DrawingEditRouter.handlePolylineDraftNodeTapIfHit(
                    point: effectivePoint, panel: panel, mapper: mapper, engine: engine,
                    hitRadius: DrawingNodeGeometry.polylineDraftTapHitRadius(for: AppOrientationController.currentDeviceFamily)
                ) {
                    rebuildRenderState(bounds: view.bounds)
                    return
                }
                let ps = (panel == .upper) ? engine.upperPanel : engine.lowerPanel
                guard let anchor = inputController.tapToAnchor(at: effectivePoint, panel: ps, mapper: mapper) else { return }
                if tool == .text {
                    let style = session.textDefaultStyle
                    let tail = style.textForm == .plain ? nil : TextTool.defaultTailAnchor(from: anchor, mapper: mapper)
                    session.beginTextCreation(panel: panel, anchor: anchor, tailAnchor: tail, style: style)
                    rebuildRenderState(bounds: view.bounds)
                    return
                }
                session.addAnchor(anchor, panel: panel)          // D31：落在 ≠ pendingAnchorPanel 的面板 → 容器内部只丢 pending
                // D83 分支 3 的边界（spec §3.4）：`shouldCommit` 是「还没发起提交」与「已尝试提交」的
                // 天然分水岭。它之前返回 = 连锚都没成形 → **不动选中**（一次误触不该夺走选中，
                // 而画线态无法重新选中：D38 画线态恒不做命中判定）。
                guard inputController.shouldCommit(current: session.pendingAnchors, tool: tool) else {
                    rebuildRenderState(bounds: view.bounds)
                    return
                }
                // D85：整段「尝试提交」收口进路由 —— 四道 guard 变一次调用，UIKit-gated 文件里的判据
                // **净减少两条**；分支 2 的六条出口从此在同一个函数体内，host `swift test` 就能验。
                // ⚠️ **不得**在这里另写 clearSelection（spec §3.4 明令）：判据散进三处、其中两处
                //    在本文件里（host 上不编译），且「三处保持一致」没有任何机制保证。
                DrawingEditRouter.commitPendingAndSelect(panel: panel, mapper: mapper, engine: engine)
                // ⚠️ 选中态变了必须**立刻**重建渲染态（理由与下面 `.select` 分支那一句逐字相同，spec §5.3）：
                //    本函数开头的 `rebuildRenderState` 发生在选中改变**之前**，而高亮渲染读的是
                //    `KLineRenderState.selectedDrawingID` → 不补这一次重建，本帧画出来的还是旧选中。
                //    **不要**改成依赖 SwiftUI observation 顺带刷新：Coordinator 这条直连路径不经
                //    `updateUIView`，那样等于没有证据。
                rebuildRenderState(bounds: view.bounds)
                // ← 此处**故意没有** engine.commitDrawing(panel:)：连续画线（D38），会话与工具保持不变。

            case .select:
                // P1c 第 3 片 Task 11（订正 3，Task 6 传下来的裁定，spec D135c `:253`）：
                // 「点击造成的选中变更」范围明写包含「tap 未命中时的清空」——但 `clearSelection()`
                // 内部会连带 `endNodeDrag()`（D135c 的生命周期语义：没有选中 ⇒ 不可能有拖动）。
                // ⇒ 拖动进行中，另一只手在空白处点一下，会把正在进行的拖动**悄悄作废**，而 D138
                // 对「第二根手指」定的是**就地定住**，不是作废 —— 这条路径不经 `setSelection` /
                // `setCommittedSelection`（那两个各自有 `tapSelectionAllowed` 守卫），必须单独挡。
                // ⛔ 只挡 `.select` 这一支（落锚 `.draw` 分支不受影响，超出 D135c 范围）；
                // ⛔ 复用 Task 5 的既有判据，不新写一份「拖动中」判断。
                guard !DrawingEditRouter.nodeDragInFlight(engine: engine) else { return }
                shouldNotifyDrawingTouch = true
                DrawingEditRouter.handleSelectTap(
                    point: effectivePoint, panel: panel, mapper: mapper, engine: engine, hitRadius: nodeHitRadius
                )
                // ⚠️ 选中态变了必须**立刻**重建渲染态（codex plan-R3-F2）：本函数开头 `:280` 的
                //    `rebuildRenderState` 发生在选中改变**之前**，而高亮渲染读的是
                //    `KLineRenderState.selectedDrawingID` → 不补这一次重建，本帧画出来的还是旧选中。
                //    `KLineRenderState` 是 `Equatable` 且 `KLineView.renderState` 有
                //    `didSet { guard renderState != oldValue else { return }; setNeedsDisplay() }`
                //    （`KLineView.swift:16-21`）→ 只有 `selectedDrawingID` 变了的新状态照样触发重绘，
                //    没变则不重绘（无多余绘制）。**不要**改成依赖 SwiftUI observation 顺带刷新：
                //    Coordinator 这条直连路径不经过 `updateUIView`，那样等于没有证据。
                rebuildRenderState(bounds: view.bounds)
            }
        }

        /// P1c 第 3 片（D140b）：按下那一刻捕获的候选，供 `.began` 复核（`acceptNodeDragCandidate`）。
        /// ⛔ 瞬时态，绝不落盘、不进 `DrawingSession`——那边 `nodeDragOwner` 才是真正占槽的那份（D135）。
        private var nodeDragCandidate: DrawingSession.NodeDragOwner?

        /// D140b：**手指按下那一刻**捕获候选。⛔⛔ 本函数零 engine 写入 —— 用的是
        /// `view.renderState.viewport`（= 屏幕上**正在显示**的那一帧，就是用户看着按下去的那一帧）。
        /// ⚠️ 它是**上一帧**的结果，惯性快速滑动时与手指落下那一瞬最多差**一帧**；这是 UIKit
        ///    触摸模型下的下界，⛔ 不得声称「精确」。它替代的是「一个 deadzone + 一次 overscroll
        ///    夹取」的误差，数量级小一到两个档（spec D140b 末段，如实登记）。
        private func captureNodeDragCandidate(at point: CGPoint) {
            nodeDragCandidate = nil                       // 新按下**直接覆盖**旧候选（D140c）
            guard let engine, let view else { return }
            let vp = view.renderState.viewport
            guard vp.geometry.candleStep > 0 else { return }
            let mapper = CoordinateMapper(viewport: vp, displayScale: view.traitCollection.displayScale)
            let nodeHitRadius = DrawingNodeGeometry.hitRadius(for: AppOrientationController.currentDeviceFamily)
            if DrawingEditRouter.nodeDragPreconditions(engine: engine, panel: panel, point: point) {
                guard let id = engine.drawingSession.selectedDrawingID,
                      let drawing = RenderStateBuilder.visibleDrawingsWithLayers(
                          engine: engine,
                          panel: panel,
                          tick: engine.tick.globalTickIndex,
                          revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
                      ).entries.last(where: {
                          $0.drawing.id == id && (engine.flow.mode != .review || $0.layer == .review)
                      })?.drawing,
                      let tool = KLineView.drawingTools[drawing.toolType] else { return }
                if drawing.toolType == .text {
                    if let idx = DrawingNodeGeometry.hitTestNode(
                        point: point, drawing: drawing, mapper: mapper,
                        isVisible: tool.isVisible(drawing: drawing, mapper: mapper),
                        maxAnchors: tool.requiredAnchors.upperBound,
                        hitRadius: nodeHitRadius) {
                        nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: idx,
                                                  grabPoint: point, mode: .textTail)
                    } else if TextTool.hitTestBody(drawing: drawing, point: point, mapper: mapper) {
                        nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: 0,
                                                  grabPoint: point, mode: .textTranslate)
                    }
                } else if DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType) {
                    guard let idx = DrawingNodeGeometry.hitTestNode(
                        point: point, drawing: drawing, mapper: mapper,
                        isVisible: tool.isVisible(drawing: drawing, mapper: mapper),
                        maxAnchors: tool.requiredAnchors.upperBound,
                        hitRadius: nodeHitRadius) else { return }
                    let dragMode: DrawingSession.NodeDragMode = (drawing.toolType == .timeRuler)
                        ? .timeRulerHorizontal : .singleAnchor
                    nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: idx,
                                              grabPoint: point, mode: dragMode)
                } else if drawing.toolType == .cycle {
                    guard let role = CycleLineTool.hitRole(drawing: drawing, point: point, mapper: mapper) else { return }
                    switch role {
                    case .secondLine:
                        nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: 1,
                                                  grabPoint: point, mode: .cycleSpacing)
                    case .otherLine:
                        nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: 0,
                                                  grabPoint: point, mode: .translateAll)
                    }
                } else if drawing.toolType == .fib {
                    guard FibonacciTimeTool.hitsVisibleLine(drawing: drawing, point: point, mapper: mapper) else { return }
                    nodeDragCandidate = .init(panel: panel, drawingID: id, anchorIndex: 0,
                                              grabPoint: point, mode: .translateAll)
                }
            } else if DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: engine, panel: panel, point: point) {
                guard let idx = DrawingPendingGeometry.hitTestNode(
                    anchors: engine.drawingSession.pendingAnchors,
                    point: point,
                    mapper: mapper,
                    hitRadius: nodeHitRadius
                ) else { return }
                nodeDragCandidate = .init(
                    panel: panel,
                    drawingID: DrawingSession.polylineDraftPreviewID,
                    anchorIndex: idx,
                    grabPoint: point,
                    mode: .polylineDraftAnchor
                )
            }
        }

        /// pan `.began` 的 **fail-closed 复核**（D134e）。⛔ **不重做任何几何命中**（D140b）。
        private func acceptNodeDragCandidate() -> Bool {
            guard let engine, let c = nodeDragCandidate else { return false }
            if c.mode == .polylineDraftAnchor {
                return DrawingEditRouter.polylineDraftNodeDragPreconditions(
                    engine: engine, panel: panel, point: c.grabPoint
                ) && engine.drawingSession.pendingAnchors.indices.contains(c.anchorIndex)
            }
            guard DrawingEditRouter.nodeDragPreconditions(
                    engine: engine, panel: panel, point: c.grabPoint) else { return false }
            guard engine.drawingSession.selectedDrawingID == c.drawingID else { return false }
            return true
        }

        /// 测试入口（照 `handleDrawingTapForTesting`（`:335`）的先例）
        func captureNodeDragCandidateForTesting(at point: CGPoint) { captureNodeDragCandidate(at: point) }
        func acceptNodeDragCandidateForTesting() -> Bool { acceptNodeDragCandidate() }
        var nodeDragCandidateForTesting: DrawingSession.NodeDragOwner? { nodeDragCandidate }

        // MARK: - Task 11：拖动三相位接线 + 收尾路径（D138 三分 / D135b 两支失败）

        /// P1c 第 3 片：拖动几何基准的**唯一**取法 —— **提交值**（`engine.drawings`）。
        ///
        /// ⛔⛔ **订正 1（Critical）**：`translation` 是「自手指按下以来的累计位移」
        /// （`DrawingNodeDrag.draggedAnchor` 内部 `old = drawing.anchors[anchorIndex]` 再加
        /// `anchorDelta(translation:)`）。而 `RenderStateBuilder.visibleDrawings` 在拖动进行中会把
        /// 被拖那条的锚点换成**拖动中间值**（Task 10 的 `applyNodeDragOverride`）——若拿它当 `old`，
        /// 上一帧已经叠过的位移会在这一帧被**再加一次**，逐帧复利叠加、节点二次函数式飞走
        /// （报告「订正 1」一节有逐帧实测数字）。
        ///
        /// `visibleDrawings` 仍然要用——但**只用于存在性/可见性判断**：它是渲染/命中的唯一真相
        /// （D40），一条已经结构性不可见（迁到了另一面板 / `revealTick` 未到）的线不该再被拖。
        /// ⛔ 两件事都要、缺一不可：几何基准用提交值，存在性判据用 `visibleDrawings`。
        private func committedDraggableDrawing(drawingID: DrawingID)
            -> (drawing: DrawingObject, tool: any DrawingTool)? {
            guard let engine else { return nil }
            let isReview = engine.flow.mode == .review
            if isReview {
                guard engine.drawingSession.selectedLayer != .original else { return nil }
            }
            let visibleEntries = RenderStateBuilder.visibleDrawingsWithLayers(
                engine: engine,
                panel: panel,
                tick: engine.tick.globalTickIndex,
                revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
            ).entries
            guard visibleEntries.contains(where: {
                $0.drawing.id == drawingID && (!isReview || $0.layer == .review)
            }) else { return nil }
            let pool = isReview ? engine.reviewDrawings : engine.drawings
            guard let committed = pool.first(where: { $0.id == drawingID }),
                  let tool = KLineView.drawingTools[committed.toolType]
            else { return nil }
            return (committed, tool)
        }

        /// `activeNodeDrag()` 的判别结果。**G11**：`.changed` / `.ended` / `.cancelled` 三条相位分支
        /// 共用这一个身份判据，⛔ 分支体内不出现 `selectedDrawingID` / `selectedPanel` 的字面比较——
        /// 把「来源不符」「归属不符」两种失败都折进这一个函数的返回值里，调用方只管 switch。
        private enum NodeDragLookup {
            /// ① 来源不符：槽为空，或本次回调不属于本面板（别人的槽 / 已经陈旧）。
            case notOurs
            /// ② 归属不符：`finalizeNodeDragInPlace` 已经在本函数内部**就地定住 + 清槽**，调用方忽略本次回调。
            case finalized
            /// 几何/工具都齐——正常相位可以继续算这一帧。
            case ready(owner: DrawingSession.NodeDragOwner, drawing: DrawingObject,
                       tool: any DrawingTool, mapper: CoordinateMapper)
            /// 折线草稿锚点拖动就绪——几何基准来自 `session.pendingAnchors`。
            case readyPending(owner: DrawingSession.NodeDragOwner, anchors: [DrawingAnchor],
                              mapper: CoordinateMapper)
            /// ⚠️ 订正 2：归属**对得上**，但 viewport/线/工具任一取不到——**仍然是本面板正在进行的拖动**，
            /// 调用方（终止相位）必须无条件收尾，⛔ 不许当成「忽略」处理。
            case ownedButGeometryUnavailable(owner: DrawingSession.NodeDragOwner)
        }

        /// D135b 的**每帧身份判据**，三条相位分支**调同一个**（G11）。
        private func activeNodeDrag() -> NodeDragLookup {
            guard let engine, let view else { return .notOurs }
            let session = engine.drawingSession
            // ① 先判来源：槽非空 且 本次回调来自 nodeDrag.panel。
            guard let owner = session.nodeDragOwner, owner.panel == panel else { return .notOurs }
            if owner.mode == .polylineDraftAnchor {
                guard session.drawingModeActive,
                      session.mode == .draw,
                      session.activeDrawingTool == .polyline,
                      session.isPolylineDraftActive,
                      owner.panel == session.pendingAnchorPanel,
                      owner.drawingID == DrawingSession.polylineDraftPreviewID
                else {
                    finalizeNodeDragInPlace(owner)
                    return .finalized
                }
                let viewport = view.renderState.viewport
                guard viewport.geometry.candleStep > 0,
                      session.pendingAnchors.indices.contains(owner.anchorIndex)
                else { return .ownedButGeometryUnavailable(owner: owner) }
                return .readyPending(
                    owner: owner,
                    anchors: session.pendingAnchors,
                    mapper: CoordinateMapper(viewport: viewport,
                                             displayScale: view.traitCollection.displayScale)
                )
            }
            // ② 再判归属：(owner.panel, owner.drawingID) == (selectedPanel, selectedDrawingID)。
            guard owner.drawingID == session.selectedDrawingID,
                  owner.panel == session.selectedPanel else {
                finalizeNodeDragInPlace(owner)
                return .finalized
            }
            let viewport = view.renderState.viewport
            guard viewport.geometry.candleStep > 0,
                  let (drawing, tool) = committedDraggableDrawing(drawingID: owner.drawingID)
            else { return .ownedButGeometryUnavailable(owner: owner) }
            return .ready(owner: owner, drawing: drawing, tool: tool,
                          mapper: CoordinateMapper(viewport: viewport,
                                                   displayScale: view.traitCollection.displayScale))
        }

        /// 收尾的共用写法：**先清槽、再写**（避免覆盖影响写入读到的 `old`）；取不到锚点就只清槽不写
        /// （fail-closed，D138 既有纪律）。`finalizeNodeDragInPlace`（D135b ②）与 `.ended`/`.cancelled`
        /// 的收尾分支**共用**本函数，⛔ 不三处各写一遍。
        private func finalizeAndCommit(owner: DrawingSession.NodeDragOwner,
                                       payload: DrawingSession.NodeDragPayload?,
                                       commitDraftMove: Bool = false) {
            guard let engine else { return }
            engine.drawingSession.endNodeDrag()
            switch payload {
            case .single(let anchor):
                _ = engine.updateDrawingAnchor(id: owner.drawingID, anchorIndex: owner.anchorIndex, anchor: anchor)
            case .all(let anchors):
                _ = engine.updateDrawingAnchors(id: owner.drawingID, anchors: anchors)
            case .textGeometry(let anchor, let tail):
                _ = engine.updateDrawingTextGeometry(id: owner.drawingID, anchor: anchor, tailAnchor: tail)
            case .polylineDraft(_, let current):
                if commitDraftMove {
                    engine.drawingSession.commitPolylineDraftNodeMove(index: owner.anchorIndex, to: current)
                }
            case nil:
                break
            }
        }

        /// 就地定住：写一次、记一条撤销，与抬手**同一条**收尾语义（D138）。用的是**已有的**
        /// `nodeDragPayload`（上一帧已夹取好的完整载荷），⛔ 不重新算几何——这是「归属已经不对得上」的分支，
        /// 没有可信的「本帧 translation」可用。
        private func finalizeNodeDragInPlace(_ owner: DrawingSession.NodeDragOwner) {
            finalizeAndCommit(owner: owner, payload: engine?.drawingSession.nodeDragPayload, commitDraftMove: false)
        }

        private enum LoupeSyncTarget {
            case drawing(DrawingObject)
            case pending(anchors: [DrawingAnchor], style: DrawingDefaultStyle)
        }

        private func syncLoupeForResolvedDrag(
            _ resolved: ResolvedNodeDrag,
            owner: DrawingSession.NodeDragOwner,
            drawing: DrawingObject,
            view: KLineView,
            session: DrawingSession
        ) {
            syncLoupeState(resolved: resolved, owner: owner, target: .drawing(drawing), view: view, session: session)
        }

        private func syncLoupeForResolvedPendingDrag(
            _ resolved: ResolvedNodeDrag,
            owner: DrawingSession.NodeDragOwner,
            anchors: [DrawingAnchor],
            view: KLineView,
            session: DrawingSession
        ) {
            syncLoupeState(
                resolved: resolved,
                owner: owner,
                target: .pending(anchors: anchors, style: session.defaultStyle),
                view: view,
                session: session
            )
        }

        private func syncLoupeState(
            resolved: ResolvedNodeDrag,
            owner: DrawingSession.NodeDragOwner,
            target: LoupeSyncTarget,
            view: KLineView,
            session: DrawingSession
        ) {
            session.setNodeDragQuantizedCandleDelta(resolved.quantizedCandleDelta)
            let renderState = view.renderState
            let topSafeInset = max(24, renderState.indicatorLegend?.mainSafeBandHeight ?? 24)
            let magnification = session.loupeMagnification
            let displayScale = view.traitCollection.displayScale
            let state: DrawingLoupeState?
            switch target {
            case .drawing(let drawing):
                state = DrawingLoupeLayout.buildState(
                    sourcePanel: panel,
                    scheme: view.resolvedColorScheme,
                    sourceViewport: renderState.viewport,
                    visibleCandles: renderState.visibleCandles,
                    baseDrawings: renderState.drawings,
                    draggingDrawing: drawing,
                    anchorIndex: owner.anchorIndex,
                    resolved: resolved,
                    magnification: magnification,
                    displayScale: displayScale,
                    timeRulerDays: renderState.timeRulerDays,
                    mainOverlayData: renderState.mainOverlayData,
                    ghostDrawingIDs: view.renderState.ghostDrawingIDs,
                    topSafeInset: topSafeInset,
                    candleGlyphStyle: renderState.candleGlyphStyle,
                    visualCandles: renderState.visualCandles,
                    chartSkin: renderState.chartSkin
                )
            case .pending(let anchors, let pendingStyle):
                state = DrawingLoupeLayout.buildPendingPolylineState(
                    sourcePanel: panel,
                    scheme: view.resolvedColorScheme,
                    sourceViewport: renderState.viewport,
                    visibleCandles: renderState.visibleCandles,
                    baseDrawings: renderState.drawings,
                    basePendingAnchors: anchors,
                    pendingStyle: pendingStyle,
                    anchorIndex: owner.anchorIndex,
                    resolved: resolved,
                    magnification: magnification,
                    displayScale: displayScale,
                    timeRulerDays: renderState.timeRulerDays,
                    mainOverlayData: renderState.mainOverlayData,
                    ghostDrawingIDs: view.renderState.ghostDrawingIDs,
                    topSafeInset: topSafeInset,
                    candleGlyphStyle: renderState.candleGlyphStyle,
                    visualCandles: renderState.visualCandles,
                    chartSkin: renderState.chartSkin
                )
            }
            session.setActiveLoupeState(state)
        }

        private enum BeganNodeDragResolution {
            case drawing(resolved: ResolvedNodeDrag, drawing: DrawingObject)
            case pendingDraft(resolved: ResolvedNodeDrag, anchors: [DrawingAnchor])

            var resolved: ResolvedNodeDrag {
                switch self {
                case .drawing(let resolved, _), .pendingDraft(let resolved, _):
                    return resolved
                }
            }
        }

        private func resolveBeganNodeDrag(
            candidate c: DrawingSession.NodeDragOwner,
            translation: CGPoint,
            mapper: CoordinateMapper,
            viewport: ChartViewport,
            view: KLineView,
            engine: TrainingEngine
        ) -> BeganNodeDragResolution? {
            let session = engine.drawingSession
            if c.mode == .polylineDraftAnchor {
                guard DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: engine, panel: panel, point: c.grabPoint) else {
                    return nil
                }
                let anchors = session.pendingAnchors
                guard let resolved = DrawingNodeDrag.resolvePendingPayload(
                    anchors: anchors,
                    anchorIndex: c.anchorIndex,
                    translation: translation,
                    mapper: mapper,
                    visibleCandles: view.renderState.visibleCandles,
                    startIndex: viewport.startIndex,
                    snapEnabled: session.snapEnabled,
                    snapTargets: session.snapTargets
                ) else { return nil }
                return .pendingDraft(resolved: resolved, anchors: anchors)
            }
            guard let (drawing, tool) = committedDraggableDrawing(drawingID: c.drawingID),
                  let resolved = DrawingNodeDrag.resolvePayload(
                      drawing: drawing,
                      owner: c,
                      translation: translation,
                      mapper: mapper,
                      tool: tool,
                      visibleCandles: view.renderState.visibleCandles,
                      startIndex: viewport.startIndex,
                      snapEnabled: session.snapEnabled,
                      snapTargets: session.snapTargets
                  ) else { return nil }
            return .drawing(resolved: resolved, drawing: drawing)
        }

        /// P1c 第 3 片：节点拖动的三个相位。**唯一**调用 `updateDrawingAnchor` / `updateDrawingAnchors` 的生产路径。
        private func handleNodeDrag(translation: CGPoint, phase: GesturePhase) {
            guard let engine, let view else { return }
            let session = engine.drawingSession
            switch phase {
            case .began:
                // D140：路由到拖动之后才刹车，顺序与落锚逐字相同（G3 的 ② 分支钉死）。
                engine.settleDeceleration(initiatedBy: panel)
                rebuildRenderState(bounds: view.bounds)
                let viewport = view.renderState.viewport
                guard viewport.geometry.candleStep > 0 else { return }
                let mapper = CoordinateMapper(viewport: viewport, displayScale: view.traitCollection.displayScale)
                guard let c = nodeDragCandidate,
                      let began = resolveBeganNodeDrag(
                          candidate: c,
                          translation: translation,
                          mapper: mapper,
                          viewport: viewport,
                          view: view,
                          engine: engine
                      )
                else { nodeDragCandidate = nil; return }
                if let staleOwner = session.nodeDragOwner {
                    finalizeNodeDragInPlace(staleOwner)
                }
                session.beginNodeDrag(c, payload: began.resolved.payload)
                session.setNodeDragTranslationX(translation.x)
                switch began {
                case .drawing(let resolved, let drawing):
                    syncLoupeForResolvedDrag(resolved, owner: c, drawing: drawing, view: view, session: session)
                case .pendingDraft(let resolved, let anchors):
                    session.focusPolylineDraftNode(at: c.anchorIndex)
                    syncLoupeForResolvedPendingDrag(resolved, owner: c, anchors: anchors, view: view, session: session)
                }
                nodeDragCandidate = nil                 // 候选已被消费（D140b 第三行）
                rebuildRenderState(bounds: view.bounds)

            case .changed:
                switch activeNodeDrag() {
                case .notOurs, .finalized, .ownedButGeometryUnavailable:
                    return
                case .ready(let owner, let drawing, let tool, let mapper):
                    let renderState = view.renderState
                    guard let resolved = DrawingNodeDrag.resolvePayload(
                            drawing: drawing,
                            owner: owner,
                            translation: translation,
                            mapper: mapper,
                            tool: tool,
                            visibleCandles: renderState.visibleCandles,
                            startIndex: renderState.viewport.startIndex,
                            snapEnabled: session.snapEnabled,
                            snapTargets: session.snapTargets) else { return }
                    session.updateNodeDragPayload(resolved.payload)
                    session.setNodeDragTranslationX(translation.x)
                    syncLoupeForResolvedDrag(resolved, owner: owner, drawing: drawing, view: view, session: session)
                    rebuildRenderState(bounds: view.bounds)   // ⛔ 直连重绘：nodeDragPayload 不参与 observation
                case .readyPending(let owner, let anchors, let mapper):
                    let renderState = view.renderState
                    guard let resolved = DrawingNodeDrag.resolvePendingPayload(
                            anchors: anchors,
                            anchorIndex: owner.anchorIndex,
                            translation: translation,
                            mapper: mapper,
                            visibleCandles: renderState.visibleCandles,
                            startIndex: renderState.viewport.startIndex,
                            snapEnabled: session.snapEnabled,
                            snapTargets: session.snapTargets) else { return }
                    session.updateNodeDragPayload(resolved.payload)
                    session.setNodeDragTranslationX(translation.x)
                    syncLoupeForResolvedPendingDrag(resolved, owner: owner, anchors: anchors, view: view, session: session)
                    rebuildRenderState(bounds: view.bounds)
                }

            case .ended, .cancelled:
                let isCommitPhase = (phase == .ended)
                var endedTouchPoint: CGPoint?
                switch activeNodeDrag() {
                case .notOurs:
                    return                                // ① 陈旧回调/别人的槽 —— 不碰任何状态
                case .finalized:
                    return                                // ② 归属不符 —— activeNodeDrag 内部已就地定住 + 清槽
                case .ready(let owner, let drawing, let tool, let mapper):
                    // ⭐ 订正 2：无条件终止——先尽力按本帧真实位移算一个载荷，算不出就退回已有的
                    //   nodeDragPayload，再清槽、再写（顺序理由同 finalizeAndCommit 头注）。
                    let renderState = view.renderState
                    let payload = DrawingNodeDrag.resolvePayload(
                        drawing: drawing,
                        owner: owner,
                        translation: translation,
                        mapper: mapper,
                        tool: tool,
                        visibleCandles: renderState.visibleCandles,
                        startIndex: renderState.viewport.startIndex,
                        snapEnabled: session.snapEnabled,
                        snapTargets: session.snapTargets)?.payload ?? session.nodeDragPayload
                    finalizeAndCommit(owner: owner, payload: payload, commitDraftMove: isCommitPhase)
                    if isCommitPhase {
                        endedTouchPoint = CGPoint(x: owner.grabPoint.x + translation.x, y: owner.grabPoint.y + translation.y)
                    }
                case .readyPending(let owner, let anchors, let mapper):
                    let renderState = view.renderState
                    let payload = DrawingNodeDrag.resolvePendingPayload(
                        anchors: anchors,
                        anchorIndex: owner.anchorIndex,
                        translation: translation,
                        mapper: mapper,
                        visibleCandles: renderState.visibleCandles,
                        startIndex: renderState.viewport.startIndex,
                        snapEnabled: session.snapEnabled,
                        snapTargets: session.snapTargets)?.payload ?? session.nodeDragPayload
                    finalizeAndCommit(owner: owner, payload: payload, commitDraftMove: isCommitPhase)
                    if isCommitPhase {
                        endedTouchPoint = CGPoint(x: owner.grabPoint.x + translation.x, y: owner.grabPoint.y + translation.y)
                    }
                case .ownedButGeometryUnavailable(let owner):
                    // ⭐⭐ 订正 2（Critical）本体：归属对得上，但 viewport/线/工具这一帧取不到——
                    //   仍必须无条件收尾，⛔ 不许 `return` 丢在这里不管，否则 nodeDragOwner 残留，
                    //   Task 7 的十道写入门把底栏永久锁灰（界面卡死，不是"这次拖动失败"）。
                    finalizeAndCommit(owner: owner, payload: session.nodeDragPayload, commitDraftMove: isCommitPhase)
                }
                rebuildRenderState(bounds: view.bounds)
                if let endedTouchPoint {
                    notifyDrawingTouchIfUnshielded(endedTouchPoint)
                }
            }
        }

        /// 测试入口（照 `handleDrawingTapForTesting`（`:335`）的先例）。
        func handleNodeDragForTesting(translation: CGPoint, phase: GesturePhase) {
            handleNodeDrag(translation: translation, phase: phase)
        }
    }
}
#endif
