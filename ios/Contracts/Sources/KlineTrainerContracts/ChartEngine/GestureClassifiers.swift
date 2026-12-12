// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/GestureClassifiers.swift
// Kline Trainer Swift Contracts — C7 手势分类/换算纯函数 + 值类型
// Spec: kline_trainer_modules_v1.4.md §C7（L1351-1406）+ kline_trainer_plan_v1.5.md §手势方案
// Plan: docs/superpowers/plans/2026-05-23-pr-c7-gesture-arbiter.md

import CoreGraphics

/// 单指竖滑切周期的最小净竖移（pt）；高于此阈值或满足同向高速轻拂即切周期。
let verticalSwitchThreshold: CGFloat = 36
let verticalFlickMinDistance: CGFloat = 16
let verticalFlickVelocityThreshold: CGFloat = 420

/// 单指竖滑切周期的策略配置（普通态 vs 受保护态；与业务模式完全解耦）。
public struct VerticalPeriodSwipePolicy: Equatable, Sendable {
    public let minVerticalDistance: CGFloat
    public let verticalDominanceRatio: CGFloat
    public let allowShortFlick: Bool
    public let allowMidStrokeTrigger: Bool
    public let allowInteractiveVerticalDrag: Bool

    public init(
        minVerticalDistance: CGFloat,
        verticalDominanceRatio: CGFloat,
        allowShortFlick: Bool,
        allowMidStrokeTrigger: Bool,
        allowInteractiveVerticalDrag: Bool
    ) {
        self.minVerticalDistance = minVerticalDistance
        self.verticalDominanceRatio = verticalDominanceRatio
        self.allowShortFlick = allowShortFlick
        self.allowMidStrokeTrigger = allowMidStrokeTrigger
        self.allowInteractiveVerticalDrag = allowInteractiveVerticalDrag
    }

    public static let standard = VerticalPeriodSwipePolicy(
        minVerticalDistance: verticalSwitchThreshold,
        verticalDominanceRatio: 0,
        allowShortFlick: true,
        allowMidStrokeTrigger: true,
        allowInteractiveVerticalDrag: true
    )

    public static let guarded = VerticalPeriodSwipePolicy(
        minVerticalDistance: 72,
        verticalDominanceRatio: 1.8,
        allowShortFlick: false,
        allowMidStrokeTrigger: false,
        allowInteractiveVerticalDrag: false
    )
}

func shouldCommitVerticalPeriodSwipe(
    translation: CGPoint,
    velocityY: CGFloat,
    policy: VerticalPeriodSwipePolicy = .standard
) -> Bool {
    guard translation.x.isFinite, translation.y.isFinite, velocityY.isFinite else { return false }
    if policy.verticalDominanceRatio > 0 {
        guard abs(translation.y) > abs(translation.x) * policy.verticalDominanceRatio else {
            return false
        }
    }
    if abs(translation.y) >= policy.minVerticalDistance { return true }
    guard policy.allowShortFlick else { return false }
    return abs(translation.y) >= verticalFlickMinDistance
        && abs(velocityY) >= verticalFlickVelocityThreshold
        && (translation.y * velocityY) > 0
}

func shouldCommitVerticalPeriodSwipe(translationY: CGFloat, velocityY: CGFloat) -> Bool {
    shouldCommitVerticalPeriodSwipe(
        translation: CGPoint(x: 0, y: translationY),
        velocityY: velocityY,
        policy: .standard
    )
}

/// 手势生命周期相位（spec §C7）。映射自 UIGestureRecognizer.State，本类型跨平台。
public enum GesturePhase: Equatable, Sendable {
    case began, changed, ended, cancelled
}

/// 两指手势意图（spec §C7 v1.1）。
public enum TwoFingerIntent: Equatable, Sendable {
    case switchPeriod(SwipeDirection)
    case pinch
    case ignore
}

/// 两指意图分类（spec L1363-1368）。scale 偏离 1.0 超 2% 判 pinch；否则垂直分量显著（dy > dx*1.2）判切周期方向；其余忽略。
///
/// **verify-and-correct（R12 finding）**：spec 字面 `abs(scale - 1.0) > 0.02` 在 IEEE754 Double 下，`1.02 - 1.0` 舍入到
/// 略大于 `0.02` → 恰好 2% 边界（scale==1.02 / 0.98）被误判为 pinch（codex `swift -e` 实证）。这里用**对称显式边界**
/// 表达同一意图（>2% 偏离判 pinch），使恰好 2% 边界确定为**非 pinch**、避免减法舍入。等价于 spec 意图，仅消除 FP 边界 wart
/// （C1a xToIndex verify-and-correct 同类先例；非功能性改写——真实连续 scale 不会落在 measure-zero 的精确边界）。
public func classifyTwoFingerGesture(translation: CGPoint, scale: CGFloat) -> TwoFingerIntent {
    if scale > 1.02 || scale < 0.98 { return .pinch }
    let dx = abs(translation.x); let dy = abs(translation.y)
    if dy > dx * 1.2 { return .switchPeriod(translation.y < 0 ? .up : .down) }
    return .ignore
}

/// 单指平移意图（spec §C7 v1.2）。
public enum SingleFingerPanIntent: Equatable, Sendable {
    case horizontal(delta: CGFloat)             // 触发平移（delta = 入参 translation.x，累积或增量由调用方语义决定）
    case vertical                                // 忽略
    case ambiguous                               // 等待更多数据
}

/// 单指平移分类（spec L1377-1385 逐字）。两轴均低于 minThreshold 时等待；
/// 水平/垂直分量超 1.5 倍判明确方向；其余等待。
public func classifySingleFingerPan(translation: CGPoint,
                                    minThreshold: CGFloat = 8) -> SingleFingerPanIntent {
    let dx = abs(translation.x)
    let dy = abs(translation.y)
    if dx < minThreshold && dy < minThreshold { return .ambiguous }
    if dx > dy * 1.5 { return .horizontal(delta: translation.x) }
    if dy > dx * 1.5 { return .vertical }
    return .ambiguous
}

/// 累积平移 → 帧间增量。`UIPanGestureRecognizer.translation(in:)` 是整手势累积值，
/// 而下游 `Reducer.offsetApplied(deltaPixels:)` 按增量累加，故 arbiter 必须发增量。
/// 逐帧调用：`delta = panIncrement(current: 当前累积.x, last: 上一帧累积.x)`，调用后更新 last。
public func panIncrement(current: CGFloat, last: CGFloat) -> CGFloat {
    current - last
}

// MARK: - 单指平移生命周期状态机（纯函数，修正 R2 finding：垂直/ambiguous 不得触碰 reducer pan 状态）

/// 单指平移一次回调应发出的事件。
struct SinglePanEmission: Equatable, Sendable {
    let deltaX: CGFloat
    let velocityX: CGFloat
    let phase: GesturePhase
}

/// 单指平移生命周期态（修正 R9 finding-1：垂直意图须 latch，不得后续翻成 pan）。
enum SinglePanLifecycle: Equatable, Sendable {
    case idle               // 方向未定，仍可锁定水平 / 拒绝为垂直
    case horizontalActive   // 已锁定水平平移
    case verticalRejected   // 已判定垂直，本手势剩余全程忽略（latch）
    case verticalCommitted  // 划中过阈值已触发切周期，本手势剩余全程静默直至抬手/取消
}

/// 单指竖滑实时跟手事件（仅启用实时跟手预设时由 `.verticalRejected` 分支产出）。
public enum VerticalDragEmission: Equatable, Sendable {
    case updated(translationY: CGFloat, velocityY: CGFloat)
    case ended(translationY: CGFloat, velocityY: CGFloat)
    case cancelled
}

/// 单指平移生命周期一步的纯决策结果。`emissions` 按序发（0/1/2 个）——终止带残量时发 2 个（先 .changed 后终止）。
struct SinglePanStep: Equatable, Sendable {
    let emissions: [SinglePanEmission]   // [] = 本步不触发任何 onPan 回调
    let lifecycle: SinglePanLifecycle    // 本手势更新后的生命周期态
    let lastTranslationX: CGFloat        // 下一步增量基线
    let periodSwipe: SwipeDirection?     // 非 nil = 单指竖滑切周期（仅 .ended 终止且净竖移达阈值）
    let verticalDrag: VerticalDragEmission?

    init(
        emissions: [SinglePanEmission],
        lifecycle: SinglePanLifecycle,
        lastTranslationX: CGFloat,
        periodSwipe: SwipeDirection?,
        verticalDrag: VerticalDragEmission? = nil
    ) {
        self.emissions = emissions
        self.lifecycle = lifecycle
        self.lastTranslationX = lastTranslationX
        self.periodSwipe = periodSwipe
        self.verticalDrag = verticalDrag
    }
}

/// 单指平移生命周期纯决策。arbiter handler 把识别器原始值喂入、据返回更新状态并发回调。
/// 关键不变量：
/// - 仅 `horizontalActive` 才产出 pan emissions；`idle`(等待) / `verticalRejected`(已拒) 全程 emissions == []（R2 finding）；
/// - **垂直一旦判定即 latch 为 `verticalRejected`**，后续即便累积满足水平分类器也不再发回调（R9 finding-1）；
/// - `.began` **复位并立即按当前累积分类**（R14 finding：UIKit `.began` 可能已过阈值带 translation，防 `.began→.ended` 漏 flick）；`idle .changed` 同样分类；水平锁定时发 `.began`（消费者 panStarted）、基线设当前累积（deadzone 不计入 offset）；
/// - 终止（R7 finding-2）：`horizontalActive` 时若末段有残量，**先发 `.changed`(残量) 再发终止相位**，残量精确应用一次不丢。
/// - **1a-iv D32：本函数与画线状态完全无关** —— 画线模式下单指横滑照常平移、竖直甩动照常出 `periodSwipe`。
///   旧的 `drawingTakesOver` 截获参数已连同 `DrawingModePanPolicy` / `panPolicyInDrawingMode` 原子删除，
///   使「画线吞掉平移」这一状态**不可表达**（结构守卫 `DrawingGestureSourceGuardTests` 钉死）。
func singlePanStep(phase: GesturePhase,
                   cumulative: CGPoint,
                   velocityX: CGFloat,
                   velocityY: CGFloat = 0,
                   lifecycle: SinglePanLifecycle,
                   lastTranslationX: CGFloat,
                   minThreshold: CGFloat = 8,
                   enableInteractiveVerticalDrag: Bool = false,
                   enableMidStrokeVerticalSwipe: Bool = false,
                   verticalSwipePolicy: VerticalPeriodSwipePolicy = .standard) -> SinglePanStep {
    let effectiveInteractive = enableInteractiveVerticalDrag && verticalSwipePolicy.allowInteractiveVerticalDrag
    let effectiveMidStroke = enableMidStrokeVerticalSwipe && verticalSwipePolicy.allowMidStrokeTrigger

    func verticalStep(retainedTranslationX: CGFloat) -> SinglePanStep {
        if effectiveInteractive {
            return SinglePanStep(
                emissions: [],
                lifecycle: .verticalRejected,
                lastTranslationX: retainedTranslationX,
                periodSwipe: nil,
                verticalDrag: .updated(translationY: cumulative.y, velocityY: velocityY)
            )
        }
        if effectiveMidStroke,
           cumulative.x.isFinite,
           cumulative.y.isFinite,
           (verticalSwipePolicy.verticalDominanceRatio <= 0 || abs(cumulative.y) > abs(cumulative.x) * verticalSwipePolicy.verticalDominanceRatio),
           abs(cumulative.y) >= verticalSwipePolicy.minVerticalDistance {
            let dir: SwipeDirection = cumulative.y < 0 ? .up : .down
            return SinglePanStep(
                emissions: [],
                lifecycle: .verticalCommitted,
                lastTranslationX: retainedTranslationX,
                periodSwipe: dir
            )
        }
        return SinglePanStep(
            emissions: [],
            lifecycle: .verticalRejected,
            lastTranslationX: retainedTranslationX,
            periodSwipe: nil
        )
    }

    // 空闲态按当前累积分类（`.began` 与 idle `.changed` 共用）：水平→锁定+发 `.began`(panStarted)、基线设当前累积（deadzone 不计入）；
    // 垂直→latch verticalRejected（或划中即发时直落 verticalCommitted）；ambiguous→保持 idle 等待。
    func classifyFromIdle() -> SinglePanStep {
        switch classifySingleFingerPan(translation: cumulative, minThreshold: minThreshold) {
        case .horizontal:
            return SinglePanStep(emissions: [SinglePanEmission(deltaX: 0, velocityX: velocityX, phase: .began)],
                                 lifecycle: .horizontalActive, lastTranslationX: cumulative.x, periodSwipe: nil)
        case .vertical:
            return verticalStep(retainedTranslationX: 0)
        case .ambiguous:
            return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: 0, periodSwipe: nil)
        }
    }
    switch phase {
    case .began:
        // 复位 + 立即分类（R14 finding：UIKit `.began` 可能已带过阈值 translation，防 `.began`→`.ended` 直达漏 flick）
        return classifyFromIdle()
    case .changed:
        switch lifecycle {
        case .horizontalActive:
            let delta = panIncrement(current: cumulative.x, last: lastTranslationX)
            // 零 delta（识别器重复回调 x 不变）→ 不发，避免下游 offsetApplied(0) 空 bump revision（R13 finding-1）
            if delta == 0 {
                return SinglePanStep(emissions: [], lifecycle: .horizontalActive, lastTranslationX: lastTranslationX, periodSwipe: nil)
            }
            return SinglePanStep(
                emissions: [SinglePanEmission(deltaX: delta, velocityX: velocityX, phase: .changed)],
                lifecycle: .horizontalActive, lastTranslationX: cumulative.x, periodSwipe: nil)
        case .verticalRejected:
            return verticalStep(retainedTranslationX: lastTranslationX)
        case .verticalCommitted:
            return SinglePanStep(
                emissions: [],
                lifecycle: .verticalCommitted,
                lastTranslationX: lastTranslationX,
                periodSwipe: nil
            )
        case .idle:
            return classifyFromIdle()
        }
    case .ended, .cancelled:
        if lifecycle == .horizontalActive {
            let residual = panIncrement(current: cumulative.x, last: lastTranslationX)
            let v: CGFloat = phase == .ended ? velocityX : 0
            var emissions: [SinglePanEmission] = []
            if residual != 0 {   // 末段残量先补 offset（R7 finding-2），再发终止
                emissions.append(SinglePanEmission(deltaX: residual, velocityX: v, phase: .changed))
            }
            emissions.append(SinglePanEmission(deltaX: 0, velocityX: v, phase: phase))
            return SinglePanStep(emissions: emissions, lifecycle: .idle, lastTranslationX: cumulative.x, periodSwipe: nil)
        }
        if lifecycle == .verticalCommitted {
            return SinglePanStep(
                emissions: [],
                lifecycle: .idle,
                lastTranslationX: lastTranslationX,
                periodSwipe: nil
            )
        }
        // 竖直已锁定 + 正常结束 + 满足位移或同向轻拂速度阈值 → 单指竖滑切周期（一甩一档；.cancelled 不发）
        if lifecycle == .verticalRejected {
            if effectiveInteractive {
                let dragEmission: VerticalDragEmission = (phase == .ended)
                    ? .ended(translationY: cumulative.y, velocityY: velocityY)
                    : .cancelled
                return SinglePanStep(
                    emissions: [],
                    lifecycle: .idle,
                    lastTranslationX: lastTranslationX,
                    periodSwipe: nil,
                    verticalDrag: dragEmission
                )
            }
            if phase == .ended,
               shouldCommitVerticalPeriodSwipe(translation: cumulative, velocityY: velocityY, policy: verticalSwipePolicy) {
                let dir: SwipeDirection = cumulative.y < 0 ? .up : .down
                return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: lastTranslationX, periodSwipe: dir)
            }
            return SinglePanStep(
                emissions: [],
                lifecycle: .idle,
                lastTranslationX: lastTranslationX,
                periodSwipe: nil
            )
        }
        return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: lastTranslationX, periodSwipe: nil)  // idle → 复位
    }
}

/// 多指接管时**同步**关闭单指生命周期的纯决策（R11 finding：正确性不得依赖 `isEnabled` toggle 的 .cancelled 回调投递）。
/// `horizontalActive` → 先补末段残量 `.changed`(若非零，R13 finding-2 不丢接管前位移) 再发 `.cancelled` 关闭；
/// `verticalRejected` → 启用实时拖拽时发 `.cancelled`，否则无 emission 复位为 `.idle`。
func singlePanSupersede(lifecycle: SinglePanLifecycle,
                        cumulative: CGPoint,
                        lastTranslationX: CGFloat,
                        enableInteractiveVerticalDrag: Bool = false) -> SinglePanStep {
    if lifecycle == .verticalCommitted {
        return SinglePanStep(
            emissions: [],
            lifecycle: .idle,
            lastTranslationX: 0,
            periodSwipe: nil
        )
    }
    if lifecycle == .verticalRejected {
        return SinglePanStep(
            emissions: [],
            lifecycle: .idle,
            lastTranslationX: 0,
            periodSwipe: nil,
            verticalDrag: enableInteractiveVerticalDrag ? .cancelled : nil
        )
    }
    guard lifecycle == .horizontalActive else {
        return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: 0, periodSwipe: nil)
    }
    let residual = panIncrement(current: cumulative.x, last: lastTranslationX)
    var emissions: [SinglePanEmission] = []
    if residual != 0 { emissions.append(SinglePanEmission(deltaX: residual, velocityX: 0, phase: .changed)) }
    emissions.append(SinglePanEmission(deltaX: 0, velocityX: 0, phase: .cancelled))
    return SinglePanStep(emissions: emissions, lifecycle: .idle, lastTranslationX: 0, periodSwipe: nil)
}

// MARK: - 两指手势生命周期状态机（纯函数，修正 R3 finding：意图须锁定，不得跨回调重分类）

/// 两指手势一次应发出的事件（focus 由 arbiter 从识别器补）。
enum TwoFingerEmission: Equatable, Sendable {
    case pinch(scale: CGFloat, phase: GesturePhase)
    case switchPeriod(SwipeDirection)
}

/// 事件来源识别器（pinch 与两指 pan 同时识别，各发各的 began/changed/ended）。
enum TwoFingerSource: Equatable, Sendable { case pinch, pan }

/// 两指手势生命周期状态。跟踪两识别器是否在按（`pinchDown`/`panDown`）+ 是否锁定 pinch（`locked`）
/// + 延后结算时已记下的终止 phase（`pendingTerminal`，`.cancelled` 压倒 `.ended`）
/// + 延后时已捕获的切周期方向（`pendingSwipe`，防滞后识别器结算时 translation 已失效，R7 finding-1）。
struct TwoFingerState: Equatable, Sendable {
    var pinchDown = false
    var panDown = false
    var locked = false
    var pendingTerminal: GesturePhase? = nil
    var pendingSwipe: SwipeDirection? = nil
    var lastPinchScale: CGFloat = 1.0    // 最近一次 pinch 源报告的 scale；pan 源/终止结算复用，防 stale（R10 finding-2）
}

/// `twoFingerStep` 返回。
struct TwoFingerStepResult: Equatable, Sendable {
    let emission: TwoFingerEmission?
    let state: TwoFingerState
}

/// 两指生命周期纯决策。pinch 与两指 pan 两识别器**交错**调用、各喂对方实时值（scale / translation），
/// 并传 `source` 标识本次回调来自哪个识别器。关键不变量：
/// - 一旦 `classifyTwoFingerGesture == .pinch`，**锁定** intent，后续 `.changed` 全发 pinch、**不再可能切周期**（R3）；
/// - 已锁定 pinch 在终止相位**始终**发 `pinch(.ended/.cancelled)`，无论末帧 scale（不丢生命周期，R3）；
/// - 切周期仅在**未锁定** 且终止时垂直发一次（R3）；
/// - **真顺序无关**（R5 finding-2）：终止结算仅当 `pinchDown` 与 `panDown` 双双归 false 才发生；
///   一个识别器先终止只清自己的 down 标志、延后结算，滞后识别器的 `.changed/.ended` 不会重启手势或泄漏切周期。
func twoFingerStep(source: TwoFingerSource, phase: GesturePhase, scale: CGFloat, translation: CGPoint,
                   state: TwoFingerState) -> TwoFingerStepResult {
    var st = state
    func setDown(_ v: Bool) { switch source { case .pinch: st.pinchDown = v; case .pan: st.panDown = v } }
    switch phase {
    case .began:
        setDown(true)
        // R15 finding-2：.began 可能已带过阈值 scale（快速捏合）→ 立即按当前值分类，防 .began→.ended 无 .changed 漏 pinch
        if !st.locked, classifyTwoFingerGesture(translation: translation, scale: scale) == .pinch {
            st.locked = true
            st.lastPinchScale = scale
            return TwoFingerStepResult(emission: .pinch(scale: scale, phase: .began), state: st)
        }
        return TwoFingerStepResult(emission: nil, state: st)
    case .changed:
        setDown(true)   // .changed 蕴含本识别器活跃
        if st.locked {
            // 仅 pinch 源、或 pinch 仍在按时（scale 为 pinch 实时有效值）才发 pinch.changed 并记 lastPinchScale；
            // pinch 已抬起后 pan 源的 scale 是 stale（默认 1.0）→ 抑制，避免缩放跳变（R10 finding-2）
            if source == .pinch || st.pinchDown {
                st.lastPinchScale = scale
                return TwoFingerStepResult(emission: .pinch(scale: scale, phase: .changed), state: st)
            }
            return TwoFingerStepResult(emission: nil, state: st)
        }
        if classifyTwoFingerGesture(translation: translation, scale: scale) == .pinch {
            st.locked = true
            st.lastPinchScale = scale
            return TwoFingerStepResult(emission: .pinch(scale: scale, phase: .began), state: st)
        }
        return TwoFingerStepResult(emission: nil, state: st)   // 切周期延后到终止判定
    case .ended, .cancelled:
        // 本识别器从未参与（never began，如 .failed→.cancelled 的旁观 pinch）→ 完全忽略，不污染生命周期（R8 finding-1）
        let thisSourceWasDown = (source == .pinch) ? st.pinchDown : st.panDown
        guard thisSourceWasDown else { return TwoFingerStepResult(emission: nil, state: st) }
        setDown(false)
        if source == .pinch { st.lastPinchScale = scale }   // pinch 自身终止 scale 有效 → 记下供结算（R10 finding-2）
        // 合并终止意图：任一识别器 .cancelled 则整手势视为 cancelled（压倒 .ended），见 R6 finding-1
        let effectivePhase: GesturePhase = (phase == .cancelled || st.pendingTerminal == .cancelled) ? .cancelled : .ended
        // 本次终止回调时（translation 仍有效）捕获切周期方向；与已记 pendingSwipe 取首个非空（R7 finding-1）
        var swipe = st.pendingSwipe
        if swipe == nil, !st.locked,
           case .switchPeriod(let dir) = classifyTwoFingerGesture(translation: translation, scale: scale) {
            swipe = dir
        }
        // 另一识别器仍在按 → 记下 pending 终止 phase + 已捕获的切周期方向，延后结算（R5 finding-2 + R6 + R7 finding-1）
        if st.pinchDown || st.panDown {
            st.pendingTerminal = effectivePhase
            st.pendingSwipe = swipe
            return TwoFingerStepResult(emission: nil, state: st)
        }
        // 至此本识别器确曾参与（thisSourceWasDown）且两 down 皆归零 → 结算
        let reset = TwoFingerState()
        if st.locked {
            // 锁定 pinch：用合并后的 effectivePhase 关闭生命周期（中断的 pinch 不得误报成功，R6 finding-1）；
            // scale 用 lastPinchScale（pinch 源最后有效值），不用结算回调可能 stale 的 scale（R10 finding-2）
            return TwoFingerStepResult(emission: .pinch(scale: st.lastPinchScale, phase: effectivePhase), state: reset)
        }
        // 切周期是离散成功动作：仅正常结束（非 cancelled）才发；用 defer 时捕获的方向（防滞后帧 translation 失效，R7 finding-1）
        if effectivePhase == .ended, let dir = swipe {
            return TwoFingerStepResult(emission: .switchPeriod(dir), state: reset)
        }
        return TwoFingerStepResult(emission: nil, state: reset)
    }
}

// MARK: - 单指路由（P1c 第 3 片 D134）：节点拖动 vs 图表手势

/// 本次单指手势整体走哪条路（含顶部主图图例水平/垂直方向意图仲裁 `.legendCandidate`）。
enum SinglePanRoute: Equatable, Sendable { case chart, nodeDrag, legendCandidate, legendScroll }

/// 单指路由一步的纯决策结果。⭐ **所有路由决策都在这里定**，仲裁器只负责照着做：
///   · `forwardToNodeDrag` = 本次回调要不要转发给节点拖动；
///   · `forwardToLegendScroll` = 本次回调要不要转发给顶部主图图例横向滚动；
///   · `shouldFallThroughToChart` = 本次回调是否直接进入主图表手势状态机；
///   · `route` = 更新后的 per-gesture 路由（终止相位复位为 `.chart`）。
struct SinglePanRouteStep: Equatable, Sendable {
    let forwardToNodeDrag: Bool
    let forwardToLegendScroll: Bool
    let shouldFallThroughToChart: Bool
    let route: SinglePanRoute

    init(
        forwardToNodeDrag: Bool,
        forwardToLegendScroll: Bool = false,
        shouldFallThroughToChart: Bool = false,
        route: SinglePanRoute
    ) {
        self.forwardToNodeDrag = forwardToNodeDrag
        self.forwardToLegendScroll = forwardToLegendScroll
        self.shouldFallThroughToChart = shouldFallThroughToChart
        self.route = route
    }
}

/// D134 + 图例方向意图仲裁纯决策：在 `.legendCandidate` 状态使用与图表完全一致的 `classifySingleFingerPan` 分流。
func singlePanRouteStep(
    phase: GesturePhase,
    cumulative: CGPoint = .zero,
    candidateAccepted: Bool,
    legendScrollAccepted: Bool = false,
    current: SinglePanRoute
) -> SinglePanRouteStep {
    func classifyLegendIntent() -> SinglePanRouteStep {
        switch classifySingleFingerPan(translation: cumulative) {
        case .horizontal:
            return SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: true,
                shouldFallThroughToChart: false,
                route: .legendScroll
            )
        case .vertical:
            return SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: true,
                route: .chart
            )
        case .ambiguous:
            return SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: false,
                route: .legendCandidate
            )
        }
    }

    switch phase {
    case .began:
        if legendScrollAccepted {
            return classifyLegendIntent()
        }
        return candidateAccepted
            ? SinglePanRouteStep(
                forwardToNodeDrag: true,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: false,
                route: .nodeDrag
            )
            : SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: true,
                route: .chart
            )
    case .changed:
        switch current {
        case .legendCandidate:
            return classifyLegendIntent()
        case .legendScroll:
            return SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: true,
                shouldFallThroughToChart: false,
                route: .legendScroll
            )
        case .nodeDrag:
            return SinglePanRouteStep(
                forwardToNodeDrag: true,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: false,
                route: .nodeDrag
            )
        case .chart:
            return SinglePanRouteStep(
                forwardToNodeDrag: false,
                forwardToLegendScroll: false,
                shouldFallThroughToChart: true,
                route: .chart
            )
        }
    case .ended, .cancelled:
        return SinglePanRouteStep(
            forwardToNodeDrag: current == .nodeDrag,
            forwardToLegendScroll: current == .legendScroll,
            shouldFallThroughToChart: current == .chart,
            route: .chart
        )
    }
}

/// 微滑防吞点：单指 pan 若最终未走实水平平移 / 未走实竖滑切周期 / 未接管节点或图例滚动，
/// 且全程距 touch-down 起点位移 <= 18pt、未触发实质平移，则结束时恢复为一次轻点。
let microSlipTapMaxDistance: CGFloat = 18
let microSlipHorizontalMaxEmittedDelta: CGFloat = 4
let microSlipHorizontalMaxVelocityX: CGFloat = 500

func shouldRecoverMicroSlipAsTap(
    phase: GesturePhase,
    routeBeforeEnd: SinglePanRoute,
    lifecycleBeforeEnd: SinglePanLifecycle,
    maxDistance: CGFloat,
    totalEmittedHorizontalDelta: CGFloat,
    velocityX: CGFloat,
    periodSwipe: SwipeDirection?,
    verticalDrag: VerticalDragEmission?,
    allowTinyHorizontalRecovery: Bool
) -> Bool {
    guard phase == .ended,
          periodSwipe == nil,
          verticalDrag == nil,
          maxDistance.isFinite,
          maxDistance >= 0,
          maxDistance <= microSlipTapMaxDistance else {
        return false
    }
    switch routeBeforeEnd {
    case .chart, .legendCandidate:
        break
    case .nodeDrag, .legendScroll:
        return false
    }
    switch lifecycleBeforeEnd {
    case .idle, .verticalRejected:
        return true
    case .horizontalActive:
        guard allowTinyHorizontalRecovery,
              totalEmittedHorizontalDelta.isFinite,
              totalEmittedHorizontalDelta >= 0,
              totalEmittedHorizontalDelta <= microSlipHorizontalMaxEmittedDelta,
              velocityX.isFinite,
              abs(velocityX) < microSlipHorizontalMaxVelocityX else {
            return false
        }
        return true
    case .verticalCommitted:
        return false
    }
}
