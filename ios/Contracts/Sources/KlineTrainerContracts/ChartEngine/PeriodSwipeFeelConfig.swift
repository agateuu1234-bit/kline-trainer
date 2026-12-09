// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeFeelConfig.swift
// D1.6.2: 切周期竖滑动效实验室配置（6 套预设 + 3 档倍率 + 横滑惯性对照 + 统一触觉总开关）

import CoreGraphics
import Foundation

public enum PeriodSwipePreset: String, CaseIterable, Codable, Sendable {
    case baseline
    case wenhuaReplica
    case wenhuaSteady
    case dampedSpring
    case interactiveDrag
    case parallaxLayered

    public var numberPrefix: String {
        switch self {
        case .baseline: return "1"
        case .wenhuaReplica: return "2"
        case .wenhuaSteady: return "3"
        case .dampedSpring: return "4"
        case .interactiveDrag: return "5"
        case .parallaxLayered: return "6"
        }
    }

    public var displayTitle: String {
        switch self {
        case .baseline: return "极速直切"
        case .wenhuaReplica: return "瞬切跟手（推荐）"
        case .wenhuaSteady: return "沉稳平推"
        case .dampedSpring: return "柔和弹性"
        case .interactiveDrag: return "实时拖拽"
        case .parallaxLayered: return "景深层叠"
        }
    }

    public var shortDescription: String {
        switch self {
        case .baseline:
            return "抬手即刻快速切入下一周期，节奏干脆利落"
        case .wenhuaReplica:
            return "手指滑过触发线即刻响应，不等抬手、顺滑干脆"
        case .wenhuaSteady:
            return "节奏更舒缓的平推切换，新旧周期交替清晰从容"
        case .dampedSpring:
            return "顺着甩动力度柔和回弹落位，手感轻柔自然"
        case .interactiveDrag:
            return "画面紧贴手指上下移动，支持中途收回与首尾橡皮筋回弹"
        case .parallaxLayered:
            return "旧图微暗慢退、新图贴边顶入，过渡更有空间层次"
        }
    }

    public var isBaseline: Bool { self == .baseline }
    public var isInteractiveDrag: Bool { self == .interactiveDrag }
    public var triggersMidStroke: Bool { self == .wenhuaReplica }
}

public enum HorizontalInertiaPreset: String, CaseIterable, Codable, Sendable {
    case baseline
    case wenhuaSilky
    case ultraGlide

    public var displayLabel: String {
        switch self {
        case .baseline: return "干脆短停"
        case .wenhuaSilky: return "经典顺滑"
        case .ultraGlide: return "轻盈长滑"
        }
    }

    public var friction: CGFloat {
        switch self {
        case .baseline: return 0.94
        case .wenhuaSilky: return 0.9835
        case .ultraGlide: return 0.990
        }
    }
}

public enum PeriodSwipeSpeedScale: String, CaseIterable, Codable, Sendable {
    case standard1x = "1.0"
    case slower135x = "1.35"
    case ultraSlow17x = "1.7"

    public var multiplier: Double {
        switch self {
        case .standard1x: return 1.0
        case .slower135x: return 1.35
        case .ultraSlow17x: return 1.7
        }
    }

    public var displayLabel: String {
        switch self {
        case .standard1x: return "标准"
        case .slower135x: return "舒缓"
        case .ultraSlow17x: return "慢放"
        }
    }
}

public struct PeriodSwipeSpringSpec: Equatable, Sendable {
    public let mass: CGFloat
    public let dampingRatio: CGFloat
    public let targetDuration: TimeInterval
    public let maxNormalizedVelocity: CGFloat

    public init(
        mass: CGFloat,
        dampingRatio: CGFloat,
        targetDuration: TimeInterval,
        maxNormalizedVelocity: CGFloat
    ) {
        self.mass = mass
        self.dampingRatio = dampingRatio
        self.targetDuration = targetDuration
        self.maxNormalizedVelocity = maxNormalizedVelocity
    }

    /// CoreAnimation 亚像素稳定判据自然角频率 ω0 = 8.0 / (ζ · max(T, 0.12))
    public var omega0: Double {
        let safeZeta = max(Double(dampingRatio), 0.1)
        let safeDuration = max(targetDuration, 0.12)
        return 8.0 / (safeZeta * safeDuration)
    }

    public var stiffness: CGFloat {
        let w = CGFloat(omega0)
        return mass * w * w
    }

    public var damping: CGFloat {
        2.0 * dampingRatio * sqrt(stiffness * mass)
    }

    public func normalizedInitialVelocity(
        gestureVelocityY: CGFloat,
        travelDistance: CGFloat
    ) -> CGFloat {
        guard gestureVelocityY.isFinite,
              travelDistance.isFinite,
              abs(travelDistance) > 1 else {
            return 0
        }
        let raw = gestureVelocityY / travelDistance
        return min(maxNormalizedVelocity, max(-maxNormalizedVelocity, raw))
    }
}

public enum PeriodSwipeTimingMode: Equatable, Sendable {
    case cubicBezier(PeriodTimingControlPoints, duration: TimeInterval)
    case spring(PeriodSwipeSpringSpec)
}

public struct PeriodSwipeParallaxSpec: Equatable, Sendable {
    public let outgoingTranslationFactor: CGFloat
    public let outgoingDimAlpha: CGFloat
    public let edgeShadowOpacity: CGFloat
    public let dividerLineWidth: CGFloat

    public init(
        outgoingTranslationFactor: CGFloat,
        outgoingDimAlpha: CGFloat,
        edgeShadowOpacity: CGFloat,
        dividerLineWidth: CGFloat
    ) {
        self.outgoingTranslationFactor = outgoingTranslationFactor
        self.outgoingDimAlpha = outgoingDimAlpha
        self.edgeShadowOpacity = edgeShadowOpacity
        self.dividerLineWidth = dividerLineWidth
    }
}

public struct PeriodSwipeAnimationProfile: Equatable, Sendable {
    public let preset: PeriodSwipePreset
    public let duration: TimeInterval
    public let bounceDuration: TimeInterval
    public let timingMode: PeriodSwipeTimingMode
    public let parallax: PeriodSwipeParallaxSpec?
    public let hapticsEnabled: Bool

    public init(
        preset: PeriodSwipePreset,
        duration: TimeInterval,
        bounceDuration: TimeInterval,
        timingMode: PeriodSwipeTimingMode,
        parallax: PeriodSwipeParallaxSpec?,
        hapticsEnabled: Bool
    ) {
        self.preset = preset
        self.duration = duration
        self.bounceDuration = bounceDuration
        self.timingMode = timingMode
        self.parallax = parallax
        self.hapticsEnabled = hapticsEnabled
    }

    public static func baseline(velocityY: CGFloat = 0) -> PeriodSwipeAnimationProfile {
        let duration = PeriodSwipeTransitionLayout.transitionDuration(velocityY: velocityY)
        return PeriodSwipeAnimationProfile(
            preset: .baseline,
            duration: duration,
            bounceDuration: PeriodSwipeTransitionLayout.defaultBounceDuration,
            timingMode: .cubicBezier(PeriodSwipeTransitionLayout.timingControlPoints, duration: duration),
            parallax: nil,
            hapticsEnabled: false
        )
    }
}

public struct PeriodSwipeFeelConfig: Equatable, Sendable {
    public let preset: PeriodSwipePreset
    public let speedScale: PeriodSwipeSpeedScale
    public let hapticsEnabled: Bool
    public let horizontalInertia: HorizontalInertiaPreset

    public static let defaultConfig = PeriodSwipeFeelConfig(
        preset: .wenhuaReplica,
        speedScale: .standard1x,
        hapticsEnabled: true,
        horizontalInertia: .wenhuaSilky
    )

    public init(
        preset: PeriodSwipePreset = PeriodSwipeFeelConfig.defaultConfig.preset,
        speedScale: PeriodSwipeSpeedScale = PeriodSwipeFeelConfig.defaultConfig.speedScale,
        hapticsEnabled: Bool = PeriodSwipeFeelConfig.defaultConfig.hapticsEnabled,
        horizontalInertia: HorizontalInertiaPreset = PeriodSwipeFeelConfig.defaultConfig.horizontalInertia
    ) {
        self.preset = preset
        self.speedScale = speedScale
        self.hapticsEnabled = hapticsEnabled
        self.horizontalInertia = horizontalInertia
    }

    public var effectiveSpeedMultiplier: Double {
        preset == .baseline ? 1.0 : speedScale.multiplier
    }

    public var effectiveHapticsEnabled: Bool {
        preset != .baseline && hapticsEnabled
    }

    public var effectiveHorizontalBoundaryHapticsEnabled: Bool {
        hapticsEnabled
    }

    public func animationProfile(velocityY: CGFloat = 0) -> PeriodSwipeAnimationProfile {
        let absV = velocityY.isFinite ? abs(Double(velocityY)) : 0
        let scale = effectiveSpeedMultiplier
        switch preset {
        case .baseline:
            return .baseline(velocityY: velocityY)
        case .wenhuaReplica:
            let boost = absV > 900 ? min(0.015, (absV - 900) / 50_000.0) : 0
            let base = min(0.180, max(0.165, 0.180 - boost))
            let duration = base * scale
            return PeriodSwipeAnimationProfile(
                preset: .wenhuaReplica,
                duration: duration,
                bounceDuration: 0.24 * scale,
                timingMode: .cubicBezier(
                    PeriodTimingControlPoints(c1x: 0.0, c1y: 0.0, c2x: 0.58, c2y: 1.0),
                    duration: duration
                ),
                parallax: nil,
                hapticsEnabled: effectiveHapticsEnabled
            )
        case .wenhuaSteady:
            let boost = absV > 800 ? min(0.020, (absV - 800) / 45_000.0) : 0
            let base = min(0.32, max(0.28, 0.30 - boost))
            let duration = base * scale
            return PeriodSwipeAnimationProfile(
                preset: .wenhuaSteady,
                duration: duration,
                bounceDuration: 0.28 * scale,
                timingMode: .cubicBezier(
                    PeriodTimingControlPoints(c1x: 0.22, c1y: 1.0, c2x: 0.36, c2y: 1.0),
                    duration: duration
                ),
                parallax: nil,
                hapticsEnabled: effectiveHapticsEnabled
            )
        case .dampedSpring:
            let boost = absV > 900 ? min(0.030, (absV - 900) / 35_000.0) : 0
            let base = min(0.42, max(0.36, 0.39 - boost))
            let duration = base * scale
            let spring = PeriodSwipeSpringSpec(
                mass: 1.0,
                dampingRatio: 0.92,
                targetDuration: duration,
                maxNormalizedVelocity: 12.0
            )
            return PeriodSwipeAnimationProfile(
                preset: .dampedSpring,
                duration: duration,
                bounceDuration: 0.30 * scale,
                timingMode: .spring(spring),
                parallax: nil,
                hapticsEnabled: effectiveHapticsEnabled
            )
        case .interactiveDrag:
            let targetDuration = 0.26 * scale
            let spring = PeriodSwipeSpringSpec(
                mass: 1.0,
                dampingRatio: 0.92,
                targetDuration: targetDuration,
                maxNormalizedVelocity: 12.0
            )
            return PeriodSwipeAnimationProfile(
                preset: .interactiveDrag,
                duration: targetDuration,
                bounceDuration: 0.28 * scale,
                timingMode: .spring(spring),
                parallax: nil,
                hapticsEnabled: effectiveHapticsEnabled
            )
        case .parallaxLayered:
            let boost = absV > 850 ? min(0.020, (absV - 850) / 42_000.0) : 0
            let base = min(0.35, max(0.30, 0.32 - boost))
            let duration = base * scale
            return PeriodSwipeAnimationProfile(
                preset: .parallaxLayered,
                duration: duration,
                bounceDuration: 0.29 * scale,
                timingMode: .cubicBezier(
                    PeriodTimingControlPoints(c1x: 0.16, c1y: 1.0, c2x: 0.30, c2y: 1.0),
                    duration: duration
                ),
                parallax: PeriodSwipeParallaxSpec(
                    outgoingTranslationFactor: 0.38,
                    outgoingDimAlpha: 0.22,
                    edgeShadowOpacity: 0.16,
                    dividerLineWidth: 1.0
                ),
                hapticsEnabled: effectiveHapticsEnabled
            )
        }
    }
}

public enum PeriodSwipeLabPreferences {
    public static let presetKey = "d16.2.periodSwipe.preset"
    public static let speedScaleKey = "d16.2.periodSwipe.speedScale"
    public static let hapticsKey = "d16.2.periodSwipe.hapticsEnabled"
    public static let horizontalInertiaKey = "d16.2.horizontalInertia.preset"

    public static func currentConfig(userDefaults: UserDefaults = .standard) -> PeriodSwipeFeelConfig {
        let preset = userDefaults.string(forKey: presetKey)
            .flatMap(PeriodSwipePreset.init(rawValue:)) ?? PeriodSwipeFeelConfig.defaultConfig.preset
        let speedScale = userDefaults.string(forKey: speedScaleKey)
            .flatMap(PeriodSwipeSpeedScale.init(rawValue:)) ?? PeriodSwipeFeelConfig.defaultConfig.speedScale
        let haptics = (userDefaults.object(forKey: hapticsKey) as? Bool)
            ?? PeriodSwipeFeelConfig.defaultConfig.hapticsEnabled
        let horizontalInertia = userDefaults.string(forKey: horizontalInertiaKey)
            .flatMap(HorizontalInertiaPreset.init(rawValue:)) ?? PeriodSwipeFeelConfig.defaultConfig.horizontalInertia
        return PeriodSwipeFeelConfig(
            preset: preset,
            speedScale: speedScale,
            hapticsEnabled: haptics,
            horizontalInertia: horizontalInertia
        )
    }

    public static func isInteractiveDragEnabled(userDefaults: UserDefaults = .standard) -> Bool {
        currentConfig(userDefaults: userDefaults).preset.isInteractiveDrag
    }

    public static func isMidStrokeSwipeEnabled(userDefaults: UserDefaults = .standard) -> Bool {
        currentConfig(userDefaults: userDefaults).preset.triggersMidStroke
    }

    public static func currentHorizontalFriction(userDefaults: UserDefaults = .standard) -> CGFloat {
        currentConfig(userDefaults: userDefaults).horizontalInertia.friction
    }

    public static func save(_ config: PeriodSwipeFeelConfig, userDefaults: UserDefaults = .standard) {
        userDefaults.set(config.preset.rawValue, forKey: presetKey)
        userDefaults.set(config.speedScale.rawValue, forKey: speedScaleKey)
        userDefaults.set(config.hapticsEnabled, forKey: hapticsKey)
        userDefaults.set(config.horizontalInertia.rawValue, forKey: horizontalInertiaKey)
    }
}

public enum PeriodSwipeInteractivePhysics {
    /// 实时跟手位移换算：有目标时 1:1 跟手；无目标（首尾边界）采用受限尺度橡皮筋阻尼。
    public static func effectiveDragOffset(
        translationY: CGFloat,
        hasTargetForDragDirection: Bool,
        containerHeight: CGFloat
    ) -> CGFloat {
        guard translationY.isFinite, containerHeight.isFinite, containerHeight > 0 else { return 0 }
        if hasTargetForDragDirection {
            return translationY
        }
        let boundedDimension = max(containerHeight, 120) * 0.30
        let damped = RubberBand.damp(over: abs(translationY), dimension: boundedDimension)
        return translationY < 0 ? -damped : damped
    }

    /// 交互式拖拽松手提交判决：边界永远不提交；有目标按 28% 位移进度（且未强反向回拉）或 >= 320pt/s 甩动速度提交。
    public static func shouldCommitRelease(
        translationY: CGFloat,
        velocityY: CGFloat,
        containerHeight: CGFloat,
        hasTargetForCandidateDirection: Bool
    ) -> Bool {
        guard hasTargetForCandidateDirection,
              translationY != 0,
              translationY.isFinite,
              velocityY.isFinite,
              containerHeight.isFinite,
              containerHeight > 0 else {
            return false
        }
        let distance = abs(translationY)
        let velocityAlongCandidate = translationY < 0 ? -velocityY : velocityY
        return (distance / containerHeight >= 0.28 && velocityAlongCandidate >= -180)
            || (velocityAlongCandidate >= 320 && distance >= 12)
    }
}
