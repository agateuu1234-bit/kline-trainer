import CoreGraphics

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

struct SinglePanKinematics: Equatable, Sendable {
    let cumulative: CGPoint
    let velocityX: CGFloat
    let velocityY: CGFloat
}

struct SinglePanVerticalOptions: Equatable, Sendable {
    var enableInteractiveVerticalDrag: Bool = false
    var enableMidStrokeVerticalSwipe: Bool = false
    var policy: VerticalPeriodSwipePolicy = .standard

    var isInteractiveVerticalDragEnabled: Bool {
        enableInteractiveVerticalDrag && policy.allowInteractiveVerticalDrag
    }
}

func isDominantVerticalSwipe(_ translation: CGPoint, dominanceRatio: CGFloat) -> Bool {
    guard dominanceRatio > 0 else { return true }
    return abs(translation.y) > abs(translation.x) * dominanceRatio
}

func shouldCommitVerticalPeriodSwipe(
    translation: CGPoint,
    velocityY: CGFloat,
    policy: VerticalPeriodSwipePolicy = .standard
) -> Bool {
    guard translation.x.isFinite, translation.y.isFinite, velocityY.isFinite else { return false }
    guard isDominantVerticalSwipe(translation, dominanceRatio: policy.verticalDominanceRatio) else {
        return false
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

func resolveVerticalRejectedStep(
    kinematics: SinglePanKinematics,
    retainedTranslationX: CGFloat,
    options: SinglePanVerticalOptions
) -> SinglePanStep {
    if options.isInteractiveVerticalDragEnabled {
        return SinglePanStep(
            emissions: [],
            lifecycle: .verticalRejected,
            lastTranslationX: retainedTranslationX,
            periodSwipe: nil,
            verticalDrag: .updated(translationY: kinematics.cumulative.y, velocityY: kinematics.velocityY)
        )
    }
    let canTriggerMidStroke = options.enableMidStrokeVerticalSwipe && options.policy.allowMidStrokeTrigger
    if canTriggerMidStroke,
       kinematics.cumulative.x.isFinite,
       kinematics.cumulative.y.isFinite,
       isDominantVerticalSwipe(kinematics.cumulative, dominanceRatio: options.policy.verticalDominanceRatio),
       abs(kinematics.cumulative.y) >= options.policy.minVerticalDistance {
        let dir: SwipeDirection = kinematics.cumulative.y < 0 ? .up : .down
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

func classifySinglePanFromIdle(
    kinematics: SinglePanKinematics,
    minThreshold: CGFloat,
    options: SinglePanVerticalOptions
) -> SinglePanStep {
    switch classifySingleFingerPan(translation: kinematics.cumulative, minThreshold: minThreshold) {
    case .horizontal:
        return SinglePanStep(
            emissions: [SinglePanEmission(deltaX: 0, velocityX: kinematics.velocityX, phase: .began)],
            lifecycle: .horizontalActive,
            lastTranslationX: kinematics.cumulative.x,
            periodSwipe: nil
        )
    case .vertical:
        return resolveVerticalRejectedStep(kinematics: kinematics, retainedTranslationX: 0, options: options)
    case .ambiguous:
        return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: 0, periodSwipe: nil)
    }
}

func stepChangedSinglePan(
    kinematics: SinglePanKinematics,
    lifecycle: SinglePanLifecycle,
    lastTranslationX: CGFloat,
    minThreshold: CGFloat,
    options: SinglePanVerticalOptions
) -> SinglePanStep {
    switch lifecycle {
    case .horizontalActive:
        let delta = panIncrement(current: kinematics.cumulative.x, last: lastTranslationX)
        if delta == 0 {
            return SinglePanStep(emissions: [], lifecycle: .horizontalActive, lastTranslationX: lastTranslationX, periodSwipe: nil)
        }
        return SinglePanStep(
            emissions: [SinglePanEmission(deltaX: delta, velocityX: kinematics.velocityX, phase: .changed)],
            lifecycle: .horizontalActive,
            lastTranslationX: kinematics.cumulative.x,
            periodSwipe: nil
        )
    case .verticalRejected:
        return resolveVerticalRejectedStep(kinematics: kinematics, retainedTranslationX: lastTranslationX, options: options)
    case .verticalCommitted:
        return SinglePanStep(emissions: [], lifecycle: .verticalCommitted, lastTranslationX: lastTranslationX, periodSwipe: nil)
    case .idle:
        return classifySinglePanFromIdle(kinematics: kinematics, minThreshold: minThreshold, options: options)
    }
}

func finishSinglePan(
    phase: GesturePhase,
    kinematics: SinglePanKinematics,
    lifecycle: SinglePanLifecycle,
    lastTranslationX: CGFloat,
    options: SinglePanVerticalOptions
) -> SinglePanStep {
    switch lifecycle {
    case .horizontalActive:
        let residual = panIncrement(current: kinematics.cumulative.x, last: lastTranslationX)
        let v: CGFloat = phase == .ended ? kinematics.velocityX : 0
        var emissions: [SinglePanEmission] = []
        if residual != 0 {
            emissions.append(SinglePanEmission(deltaX: residual, velocityX: v, phase: .changed))
        }
        emissions.append(SinglePanEmission(deltaX: 0, velocityX: v, phase: phase))
        return SinglePanStep(emissions: emissions, lifecycle: .idle, lastTranslationX: kinematics.cumulative.x, periodSwipe: nil)
    case .verticalCommitted, .idle:
        return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: lastTranslationX, periodSwipe: nil)
    case .verticalRejected:
        return finishVerticalRejectedPan(phase: phase, kinematics: kinematics, lastTranslationX: lastTranslationX, options: options)
    }
}

func finishVerticalRejectedPan(
    phase: GesturePhase,
    kinematics: SinglePanKinematics,
    lastTranslationX: CGFloat,
    options: SinglePanVerticalOptions
) -> SinglePanStep {
    if options.isInteractiveVerticalDragEnabled {
        let dragEmission: VerticalDragEmission = (phase == .ended)
            ? .ended(translationY: kinematics.cumulative.y, velocityY: kinematics.velocityY)
            : .cancelled
        return SinglePanStep(
            emissions: [],
            lifecycle: .idle,
            lastTranslationX: lastTranslationX,
            periodSwipe: nil,
            verticalDrag: dragEmission
        )
    }
    let canCommit = phase == .ended && shouldCommitVerticalPeriodSwipe(
        translation: kinematics.cumulative,
        velocityY: kinematics.velocityY,
        policy: options.policy
    )
    let dir: SwipeDirection? = canCommit ? (kinematics.cumulative.y < 0 ? .up : .down) : nil
    return SinglePanStep(emissions: [], lifecycle: .idle, lastTranslationX: lastTranslationX, periodSwipe: dir)
}
