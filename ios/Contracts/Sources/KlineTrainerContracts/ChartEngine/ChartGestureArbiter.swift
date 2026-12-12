// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift
// Kline Trainer Swift Contracts — C7 ChartGestureArbiter（UIKit 手势绑定 + 仲裁）
// Spec: kline_trainer_modules_v1.4.md §C7（L1397-1405）+ kline_trainer_plan_v1.5.md §手势仲裁规则（L90-100）
// Plan: docs/superpowers/plans/2026-05-23-pr-c7-gesture-arbiter.md
//
// 平台门：整类 UIKit-only。macOS swift build 编译为空；Catalyst 编译校验落 required CI 闸门。
// 决策逻辑全在 GestureClassifiers.swift 纯函数（macOS 全量单测）；本类只读识别器原始值 → 调纯函数 → 触发回调。

#if canImport(UIKit)
import UIKit
import CoreGraphics

/// K 线图手势仲裁器（spec §C7）。在 KLineView 上挂 5 个识别器，把原始手势归类为业务回调。
///
/// 仲裁规则（spec plan v1.5 §手势仲裁规则 L90-100）：
/// - 单指左右滑动 = 平移（累积判方向、增量出 offset；1a-iv 起 Drawing 模式同样透传）
/// - 两指上下滑动 = 切周期；两指捏合 = 缩放（二者放行同时识别，由 classifyTwoFingerGesture 喂双实时值确定性仲裁）
/// - 长按 = 十字光标（与 Pan 共存）
/// - 单指点击 = 仅 Drawing 模式确定锚点
@MainActor
public final class ChartGestureArbiter: NSObject, UIGestureRecognizerDelegate {

    /// 单指水平平移：(incrementalDeltaX, velocityX, phase)。见 plan「下游契约」表。
    public var onPan: ((CGFloat, CGFloat, GesturePhase) -> Void)?
    /// 捏合缩放：(scale, focus, phase)。
    public var onPinch: ((CGFloat, CGPoint, GesturePhase) -> Void)?
    /// 长按：(location, phase)。
    public var onLongPress: ((CGPoint, GesturePhase) -> Void)?
    /// 单指点击：location。仅 Drawing 模式触发。
    public var onTap: ((CGPoint) -> Void)?
    /// 两指上下滑动切周期：松手离散触发一次。（RFC-C：Coordinator 已不接此回调，two-finger 不再切周期）
    public var onTwoFingerSwipe: ((SwipeDirection) -> Void)?

    /// RFC-C 单指竖滑切周期（普通态，一甩一档）。
    public var onVerticalSwipe: ((SwipeDirection) -> Void)?
    /// D1.6.2 方案 5 实时竖滑跟手回调（`.updated` / `.ended` / `.cancelled`）。
    public var onVerticalDrag: ((VerticalDragEmission) -> Void)?
    /// D1.6.2 查询是否开启交互实时拖拽；默认读取 `PeriodSwipeLabPreferences.isInteractiveDragEnabled()`。
    public var isInteractiveVerticalDragEnabled: (() -> Bool)?
    /// D1.6.2 文华 1:1 复刻：竖滑 `.changed` 过阈值时立即触发（不等抬手）；默认读取 `PeriodSwipeLabPreferences.isMidStrokeSwipeEnabled()`。
    public var isMidStrokeVerticalSwipeEnabled: (() -> Bool)?
    /// 竖滑切周期策略（默认 `.standard`；由外部注入方在需要提高防误触门槛时提供 `.guarded`）。
    public var verticalPeriodSwipePolicyProvider: (() -> VerticalPeriodSwipePolicy)?
    /// RFC-C 十字光标模式：crosshairMode 下单指拖动移动光标的绝对触点。
    public var onCrosshairMove: ((CGPoint) -> Void)?
    /// RFC-C 十字光标模式下单指点击 → 退出。
    public var onCrosshairExit: (() -> Void)?
    /// RFC-E follow-up（tap-anywhere）：本面板**非持有**光标时，是否有「别的面板」持光标。
    /// Coordinator 注入（读共享 crosshairOwner）。未注入（直接消费者）→ 视为 false → 退化旧 tap 行为（源/行为兼容）。
    public var onShouldExitRemoteCrosshair: (() -> Bool)?
    /// 轨道 B2.5：点击主图指标图例区（仅在有溢出或已展开时消费并返回 true），优先级低于十字光标退出、高于画线落锚。
    public var onHandleLegendTap: ((CGPoint) -> Bool)?
    /// 轨道 B2.6.1：单行可滚动主图例区域单指横向拖拽滚动（`.began` 落在可横向滚动图例区返回 true 作为候选，水平拖拽锁定时转发 deltaX 增量）。
    public var onHandleLegendPan: ((CGPoint, CGFloat, GesturePhase) -> Bool)?
    /// D1：非画线、非图例/顶条消费的点击（用于双屏态点击非活跃面板切换红框 activePanel）。
    public var onNonDrawingTap: (() -> Void)?
    /// B2.6 §1.4：非画线、非十字光标、非图例/顶条消费的图表区域点击（带面板局部坐标用于主/副图指标轮播）。
    public var onChartTap: ((CGPoint) -> Void)?

    /// P1c 第 3 片（D134）：`.began` 时问一句「此刻有没有一个已通过复核的可拖节点候选」。
    /// ⛔ 本闭包**不认识**「画线模式」这个概念 —— 没有会话 / 没有选中时它必然回答 false，
    ///    故既有守卫「`handleSinglePan` 体内不得出现 `drawingMode`」继续绿且**仍有判别力**。
    public var onHasNodeDragCandidate: (() -> Bool)?
    /// P1c 第 3 片：节点拖动的位移转发。(translation, phase)
    /// ⛔ 传的是 **`translation`** 不是 `location` —— 位移换算全程不碰屏幕投影（D134c / D134d）。
    public var onNodeDrag: ((CGPoint, GesturePhase) -> Void)?
    /// D140b/iPad 屏幕边缘防漏兜底：手势识别器收到单指/多指 `.began` 事件时触发，避免边缘系统手势延后 `touchesBegan`。
    public var onSingleTouchDown: ((CGPoint) -> Void)?
    public var onMultiTouchDown: (() -> Void)?

    /// Drawing 模式开关。true 时单指点击 fire onTap（落锚）。**不影响**单指 Pan / 两指缩放（1a-iv D32）。
    public var drawingMode: Bool = false
    /// RFC-C 十字光标模式开关（Coordinator 长按进入时设 true、点击退出时设 false）。
    /// true 时：单指拖动 → onCrosshairMove（不平移）；两指/捏合抑制（整图冻结）；单指点击 → onCrosshairExit。
    /// **false→true 转换立即 supersede 进行中的单指 pan**（发残量 + .cancelled 给 onPan）——防长按前已激活的
    /// 小幅 pan 的终止事件被 crosshairMode 早返吞掉、致 engine pan/deceleration 状态悬空（codex R5-M1）。
    public var crosshairMode: Bool = false {
        didSet {
            if crosshairMode && !oldValue { supersedeSinglePanForMultitouch(in: attachedView) }
        }
    }

    // 弱引用：两指仲裁需跨识别器读对方实时值；view 持有识别器，weak 避免 arbiter↔recognizer 环。
    private weak var pinchRecognizer: UIPinchGestureRecognizer?
    private weak var twoFingerPanRecognizer: UIPanGestureRecognizer?
    private weak var singlePanRecognizer: UIPanGestureRecognizer?   // 两指起手时确定性取消单指（R10 finding-1）
    private weak var longPressRecognizer: UILongPressGestureRecognizer?
    private weak var tapRecognizer: UITapGestureRecognizer?
    // 已挂载的目标视图（weak）；attach 幂等性判定用（R6 finding-2）。
    private weak var attachedView: UIView?

    var singlePanRecognizerForTesting: UIPanGestureRecognizer? { singlePanRecognizer }
    var twoFingerPanRecognizerForTesting: UIPanGestureRecognizer? { twoFingerPanRecognizer }
    var pinchRecognizerForTesting: UIPinchGestureRecognizer? { pinchRecognizer }
    var longPressRecognizerForTesting: UILongPressGestureRecognizer? { longPressRecognizer }
    var tapRecognizerForTesting: UITapGestureRecognizer? { tapRecognizer }

    // 单指平移 per-gesture 状态（生命周期决策在纯函数 singlePanStep，本类仅存状态）。
    private var lastSinglePanTranslationX: CGFloat = 0
    private var lastLegendPanTranslationX: CGFloat = 0
    private var singlePanLifecycle: SinglePanLifecycle = .idle
    internal private(set) var lastVerticalSwipeVelocityY: CGFloat = 0
    // 单指路由 latch（P1c 第 3 片 D134）。`.began` 决定，终止相位复位。
    private var singlePanRouteState: SinglePanRoute = .chart
    private var singlePanOrigin: CGPoint?
    private var singlePanMaxDistance: CGFloat = 0
    private var singlePanEmittedHorizontalDelta: CGFloat = 0

    // 两指 per-gesture 状态（生命周期决策在纯函数 twoFingerStep）。
    private var twoFingerState = TwoFingerState()

    public override init() { super.init() }

    /// 在目标视图上创建并挂载 5 个识别器，全部以 self 为 delegate。
    /// **幂等（R6 finding-2）**：同 view 重复调用 no-op；换 view 时先卸载本 arbiter 装的旧识别器并复位状态，
    /// 防重复 attach 装两套识别器导致回调翻倍（pan delta / deceleration / tap / 切周期重复）。
    public func attach(to view: UIView) {
        if attachedView === view { return }                 // 同 view 幂等
        if let old = attachedView {                          // 换 view：卸载本 arbiter 的旧识别器
            for r in (old.gestureRecognizers ?? []) where r.delegate === self {
                old.removeGestureRecognizer(r)
            }
        }
        resetGestureState()

        let singleTouchTypes = ChartPencilGesturePolicy.allowedUIKitTouchTypes(
            for: ChartPencilGesturePolicy.singleTouchAllowedKinds
        )
        let multiTouchTypes = ChartPencilGesturePolicy.allowedUIKitTouchTypes(
            for: ChartPencilGesturePolicy.multiTouchAllowedKinds
        )

        let single = UIPanGestureRecognizer(target: self, action: #selector(handleSinglePan(_:)))
        single.maximumNumberOfTouches = 1
        single.allowedTouchTypes = singleTouchTypes
        single.delegate = self

        let twoFinger = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFinger.minimumNumberOfTouches = 2
        twoFinger.maximumNumberOfTouches = 2
        twoFinger.allowedTouchTypes = multiTouchTypes
        twoFinger.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = multiTouchTypes
        pinch.delegate = self

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.allowedTouchTypes = singleTouchTypes
        longPress.allowableMovement = ChartPencilGesturePolicy.longPressAllowableMovement
        longPress.delegate = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.allowedTouchTypes = singleTouchTypes
        tap.delegate = self

        // 两指优先级（spec L95）：靠 maxTouches=1（单指）/ minTouches=2（两指）+ 委托对 pan+pan 返回 false（互斥）覆盖
        // **干净两指起手**——两指同时落 → 两指/pinch 识别器赢。
        // ⚠️ 不用 `single.require(toFail: twoFinger/pinch)`：那会让正常单指拖动一直卡 `.possible` 等两指失败，毁掉
        //   图表主交互单指滚动的响应性（R9 finding-2）。**交错起手（先 1 指微动再落第 2 指）的两指优先级**为
        //   device-tuning 残留（运行时 UX，真机/Catalyst 验收；静态无法两全于单指响应性，见 plan 设计约束 #4）。

        view.addGestureRecognizer(single)
        view.addGestureRecognizer(twoFinger)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(tap)

        pinchRecognizer = pinch
        twoFingerPanRecognizer = twoFinger
        singlePanRecognizer = single
        longPressRecognizer = longPress
        tapRecognizer = tap
        attachedView = view
    }

    /// 两指/pinch 起手时确定性接管：取消进行中的单指 pan（R10 finding-1；不用 require(toFail:) 故不伤单指响应）。
    /// **同步**关闭生命周期（R11 finding）：经纯函数 `singlePanSupersede` 直接发 `.cancelled` + 复位状态，
    /// **不依赖** `isEnabled` toggle 的回调投递；toggle 仅作防御性物理取消（其后续 .cancelled 命中 idle 被吞，不双发）。
    private func supersedeSinglePanForMultitouch(in view: UIView?) {
        if singlePanRouteState == .legendScroll {
            let loc = singlePanRecognizer?.location(in: view) ?? .zero
            let transX = singlePanRecognizer?.translation(in: view).x ?? lastLegendPanTranslationX
            let deltaX = panIncrement(current: transX, last: lastLegendPanTranslationX)
            _ = onHandleLegendPan?(loc, deltaX, .cancelled)
            singlePanRouteState = .chart
            lastLegendPanTranslationX = 0
            resetSinglePanTracking()
            if let s = singlePanRecognizer, s.isEnabled { s.isEnabled = false; s.isEnabled = true }
            return
        }
        if singlePanRouteState == .legendCandidate {
            singlePanRouteState = .chart
            lastLegendPanTranslationX = 0
            resetSinglePanTracking()
            if let s = singlePanRecognizer, s.isEnabled { s.isEnabled = false; s.isEnabled = true }
            return
        }
        // D138：拖节点时第二根手指落下 ⇒ **就地定住**，走与抬手**同一条**收尾路径。
        // ⛔ 不走 singlePanSupersede —— 那是图表平移的收尾，会给 onPan 发 .cancelled。
        if singlePanRouteState == .nodeDrag {
            let t = singlePanRecognizer?.translation(in: view) ?? .zero
            onNodeDrag?(t, .ended)                   // .ended 而非 .cancelled：定住不是作废
            singlePanRouteState = .chart
            resetSinglePanTracking()
            if let s = singlePanRecognizer, s.isEnabled { s.isEnabled = false; s.isEnabled = true }
            return
        }
        // 读单指识别器当前累积，结算时补末段残量（R13 finding-2 不丢接管前位移）。
        // 注意顺序：translation 必须在下方 isEnabled toggle 取消识别器之前读取（此处为 toggle 前，cumulative 为实时有效值）。
        let cumulative = singlePanRecognizer?.translation(in: view) ?? .zero
        let swipePolicy = verticalPeriodSwipePolicyProvider?() ?? .standard
        let interactiveEnabled = (isInteractiveVerticalDragEnabled?()
            ?? PeriodSwipeLabPreferences.isInteractiveDragEnabled()) && swipePolicy.allowInteractiveVerticalDrag
        let step = singlePanSupersede(lifecycle: singlePanLifecycle, cumulative: cumulative,
                                      lastTranslationX: lastSinglePanTranslationX,
                                      enableInteractiveVerticalDrag: interactiveEnabled)
        singlePanLifecycle = step.lifecycle
        lastSinglePanTranslationX = step.lastTranslationX
        for e in step.emissions { onPan?(e.deltaX, e.velocityX, e.phase) }
        if let drag = step.verticalDrag { onVerticalDrag?(drag) }
        resetSinglePanTracking()
        if let s = singlePanRecognizer, s.isEnabled { s.isEnabled = false; s.isEnabled = true }
    }

    private func resetSinglePanTracking() {
        singlePanOrigin = nil
        singlePanMaxDistance = 0
        singlePanEmittedHorizontalDelta = 0
    }

    /// 复位 per-gesture 状态（attach 切 view 时调，防跨 view/代次状态串）。
    private func resetGestureState() {
        lastSinglePanTranslationX = 0
        lastLegendPanTranslationX = 0
        singlePanLifecycle = .idle
        singlePanRouteState = .chart
        resetSinglePanTracking()
        twoFingerState = TwoFingerState()
    }

    // MARK: - State → GesturePhase（平凡映射；possible 无业务相位）

    private func phase(from state: UIGestureRecognizer.State) -> GesturePhase? {
        switch state {
        case .began: return .began
        case .changed: return .changed
        case .ended: return .ended
        case .cancelled, .failed: return .cancelled
        case .possible: return nil
        @unknown default: return nil
        }
    }

    // MARK: - Handlers

    @objc private func handleSinglePan(_ g: UIPanGestureRecognizer) {
        guard let ph = phase(from: g.state) else { return }
        let velocity = g.velocity(in: g.view)
        handleSinglePanForTesting(
            phase: ph,
            location: g.location(in: g.view),
            translation: g.translation(in: g.view),
            velocityX: velocity.x,
            velocityY: velocity.y
        )
    }

    func handleSinglePanForTesting(
        phase ph: GesturePhase,
        location: CGPoint,
        translation: CGPoint,
        velocityX: CGFloat = 0,
        velocityY: CGFloat = 0
    ) {
        // RFC-C：crosshairMode 下单指 = 移动光标（整图冻结，不发 onPan/切周期）
        if crosshairMode {
            if ph == .began || ph == .changed { onCrosshairMove?(location) }
            if ph == .ended || ph == .cancelled { resetSinglePanTracking() }
            return
        }
        if ph == .began {
            singlePanOrigin = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            singlePanMaxDistance = 0
            singlePanEmittedHorizontalDelta = 0
        }
        if translation.x.isFinite && translation.y.isFinite {
            singlePanMaxDistance = max(singlePanMaxDistance, hypot(translation.x, translation.y))
        } else {
            singlePanMaxDistance = .infinity
        }
        let legendOrigin = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        let legendAccepted = (ph == .began) ? (onHandleLegendPan?(legendOrigin, translation.x, .began) ?? false) : false
        if legendAccepted {
            lastLegendPanTranslationX = 0
        }
        let candidateAccepted = (ph == .began && !legendAccepted) ? (onHasNodeDragCandidate?() ?? false) : false
        let routeBeforeStep = singlePanRouteState
        let routeStep = singlePanRouteStep(
            phase: ph,
            cumulative: translation,
            candidateAccepted: candidateAccepted,
            legendScrollAccepted: legendAccepted,
            current: singlePanRouteState)
        singlePanRouteState = routeStep.route
        if routeStep.forwardToLegendScroll {
            if ph != .began {
                let deltaX = panIncrement(current: translation.x, last: lastLegendPanTranslationX)
                lastLegendPanTranslationX = (ph == .ended || ph == .cancelled) ? 0 : translation.x
                _ = onHandleLegendPan?(location, deltaX, ph)
            }
            if ph == .ended || ph == .cancelled { resetSinglePanTracking() }
            return
        }
        if routeStep.forwardToNodeDrag {
            onNodeDrag?(translation, ph)
            if ph == .ended || ph == .cancelled { resetSinglePanTracking() }
            return                                   // ⛔ 整个手势不进 singlePanStep
        }
        guard routeStep.shouldFallThroughToChart else {
            if ph == .ended || ph == .cancelled {
                lastLegendPanTranslationX = 0
                let origin = singlePanOrigin
                let maxDistance = singlePanMaxDistance
                let emittedDelta = singlePanEmittedHorizontalDelta
                let lifecycleBeforeEnd = singlePanLifecycle
                resetSinglePanTracking()
                maybeRecoverTapAfterSinglePan(
                    phase: ph,
                    routeBeforeEnd: routeBeforeStep,
                    lifecycleBeforeEnd: lifecycleBeforeEnd,
                    origin: origin,
                    maxDistance: maxDistance,
                    totalEmittedHorizontalDelta: emittedDelta,
                    velocityX: velocityX,
                    periodSwipe: nil,
                    verticalDrag: nil
                )
            }
            return
        }
        if ph == .began {
            lastVerticalSwipeVelocityY = 0
        }
        let swipePolicy = verticalPeriodSwipePolicyProvider?() ?? .standard
        let interactiveEnabled = (isInteractiveVerticalDragEnabled?()
            ?? PeriodSwipeLabPreferences.isInteractiveDragEnabled()) && swipePolicy.allowInteractiveVerticalDrag
        let midStrokeEnabled = (isMidStrokeVerticalSwipeEnabled?()
            ?? PeriodSwipeLabPreferences.isMidStrokeSwipeEnabled()) && swipePolicy.allowMidStrokeTrigger
        let lifecycleBeforeStep = singlePanLifecycle
        let step = singlePanStep(phase: ph,
                                 cumulative: translation,
                                 velocityX: velocityX,
                                 velocityY: velocityY,
                                 lifecycle: singlePanLifecycle,
                                 lastTranslationX: lastSinglePanTranslationX,
                                 enableInteractiveVerticalDrag: interactiveEnabled,
                                 enableMidStrokeVerticalSwipe: midStrokeEnabled,
                                 verticalSwipePolicy: swipePolicy)
        singlePanLifecycle = step.lifecycle
        lastSinglePanTranslationX = step.lastTranslationX
        for e in step.emissions {
            singlePanEmittedHorizontalDelta = (singlePanEmittedHorizontalDelta.isFinite && e.deltaX.isFinite)
                ? singlePanEmittedHorizontalDelta + abs(e.deltaX)
                : .infinity
            onPan?(e.deltaX, e.velocityX, e.phase)
        }
        if let drag = step.verticalDrag {
            onVerticalDrag?(drag)
        }
        if let dir = step.periodSwipe {
            lastVerticalSwipeVelocityY = velocityY
            onVerticalSwipe?(dir)
            lastVerticalSwipeVelocityY = 0
        }   // RFC-C 单指竖滑切周期
        if ph == .ended || ph == .cancelled {
            let origin = singlePanOrigin
            let maxDistance = singlePanMaxDistance
            let emittedDelta = singlePanEmittedHorizontalDelta
            resetSinglePanTracking()
            maybeRecoverTapAfterSinglePan(
                phase: ph,
                routeBeforeEnd: routeBeforeStep,
                lifecycleBeforeEnd: lifecycleBeforeStep,
                origin: origin,
                maxDistance: maxDistance,
                totalEmittedHorizontalDelta: emittedDelta,
                velocityX: velocityX,
                periodSwipe: step.periodSwipe,
                verticalDrag: step.verticalDrag
            )
        }
    }

    // 两指 pan 与 pinch 两识别器都喂入同一 twoFingerStep 状态机（顺序无关）；各读对方实时值。
    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        if crosshairMode { return }                                           // RFC-C：光标模式整图冻结
        guard let ph = phase(from: g.state) else { return }
        if ph == .began { supersedeSinglePanForMultitouch(in: g.view) }   // 第 2 指落 → 取消单指（R10 finding-1）
        let scale = pinchRecognizer?.scale ?? 1.0
        let focus = pinchRecognizer?.location(in: g.view) ?? g.location(in: g.view)
        emitTwoFinger(twoFingerStep(source: .pan, phase: ph, scale: scale, translation: g.translation(in: g.view),
                                    state: twoFingerState), focus: focus)
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        if crosshairMode { return }                                           // RFC-C：光标模式不缩放
        guard let ph = phase(from: g.state) else { return }
        if ph == .began { supersedeSinglePanForMultitouch(in: g.view) }   // 捏合起手 → 取消单指（R10 finding-1）
        let translation = twoFingerPanRecognizer?.translation(in: g.view) ?? .zero
        emitTwoFinger(twoFingerStep(source: .pinch, phase: ph, scale: g.scale, translation: translation,
                                    state: twoFingerState), focus: g.location(in: g.view))
    }

    private func emitTwoFinger(_ result: TwoFingerStepResult, focus: CGPoint) {
        twoFingerState = result.state
        switch result.emission {
        case .pinch(let s, let p): onPinch?(s, focus, p)
        case .switchPeriod(let dir): onTwoFingerSwipe?(dir)
        case .none: break
        }
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard let ph = phase(from: g.state) else { return }
        onLongPress?(g.location(in: g.view), ph)
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        handleTapForTesting(at: g.location(in: g.view))
    }

    func handleTapForTesting(at point: CGPoint) {
        // tap-anywhere：远端光标存在时优先退（先于图例与 drawing，spec-R3-M1）；图例展开/收起其次；onTap 仍为 drawing 锚点回调。
        switch CrosshairTapResolver.resolve(localCrosshairMode: crosshairMode,
                                            drawingMode: drawingMode,
                                            remoteOwnerPresent: onShouldExitRemoteCrosshair?() ?? false) {
        case .exitLocal, .requestGlobalExit:
            onCrosshairExit?()
        case .drawingAnchor:
            if onHandleLegendTap?(point) == true { return }
            onTap?(point)
        case .noop:
            if onHandleLegendTap?(point) == true { return }
            onNonDrawingTap?()
            onChartTap?(point)
        }
    }

    private func maybeRecoverTapAfterSinglePan(
        phase: GesturePhase,
        routeBeforeEnd: SinglePanRoute,
        lifecycleBeforeEnd: SinglePanLifecycle,
        origin: CGPoint?,
        maxDistance: CGFloat,
        totalEmittedHorizontalDelta: CGFloat,
        velocityX: CGFloat,
        periodSwipe: SwipeDirection?,
        verticalDrag: VerticalDragEmission?
    ) {
        guard drawingMode,
              !crosshairMode,
              let origin,
              origin.x.isFinite,
              origin.y.isFinite else {
            return
        }
        guard shouldRecoverMicroSlipAsTap(
            phase: phase,
            routeBeforeEnd: routeBeforeEnd,
            lifecycleBeforeEnd: lifecycleBeforeEnd,
            maxDistance: maxDistance,
            totalEmittedHorizontalDelta: totalEmittedHorizontalDelta,
            velocityX: velocityX,
            periodSwipe: periodSwipe,
            verticalDrag: verticalDrag,
            allowTinyHorizontalRecovery: true
        ) else {
            return
        }
        handleTapForTesting(at: origin)
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        guard gestureRecognizer === singlePanRecognizer,
              event.type == .touches,
              let view = attachedView else {
            return true
        }
        let activeTouches = (event.allTouches ?? []).filter {
            $0.phase != .ended && $0.phase != .cancelled
        }
        if activeTouches.count == 1, let touch = activeTouches.first, touch.phase == .began {
            let touchKind: ChartTouchKind = switch touch.type {
            case .direct: .direct
            case .pencil: .pencil
            default: .indirect
            }
            if ChartPencilGesturePolicy.acceptsSingleTouchCandidate(touchKind) {
                onSingleTouchDown?(touch.location(in: view))
            }
        } else if activeTouches.count > 1 {
            onMultiTouchDown?()
        }
        return true
    }

    /// 长按+Pan 共存（spec 仲裁表）；Pinch+两指Pan 共存（供 classifyTwoFingerGesture 同时拿 scale+translation 仲裁）；
    /// **单指Pan+两指Pan 共存**（R15 finding-1：让两指 pan 在单指已识别时仍能 `.began` → 触发 `supersedeSinglePanForMultitouch`
    /// 同步取消单指、确定性接管；否则委托互斥会挡死两指 began 使切周期无法发生）。
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                  shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let pair = [gestureRecognizer, other]
        let hasLongPress = pair.contains { $0 is UILongPressGestureRecognizer }
        let hasPinch = pair.contains { $0 is UIPinchGestureRecognizer }
        let hasPan = pair.contains { $0 is UIPanGestureRecognizer }
        let hasSinglePan = pair.contains { $0 === singlePanRecognizer }
        let hasTwoFingerPan = pair.contains { $0 === twoFingerPanRecognizer }
        if hasLongPress && hasPan { return true }
        if hasPinch && hasPan { return true }
        if hasSinglePan && hasTwoFingerPan { return true }   // 让两指 pan 能 began 触发 supersede 接管
        return false
    }
}
#endif
