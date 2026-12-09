// ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeFeelConfigTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

struct PeriodSwipeFeelConfigTests {
    @Test("D1.6.2 preset catalog exposes all 6 presets with wenhuaReplica and wenhuaSilky as default")
    func presetCatalogAndDefault() {
        #expect(PeriodSwipePreset.allCases == [
            .baseline,
            .wenhuaReplica,
            .wenhuaSteady,
            .dampedSpring,
            .interactiveDrag,
            .parallaxLayered
        ])
        #expect(PeriodSwipeFeelConfig.defaultConfig.preset == .wenhuaReplica)
        #expect(PeriodSwipeFeelConfig.defaultConfig.speedScale == .standard1x)
        #expect(PeriodSwipeFeelConfig.defaultConfig.hapticsEnabled == true)
        #expect(PeriodSwipeFeelConfig.defaultConfig.horizontalInertia == .wenhuaSilky)
        #expect(PeriodSwipePreset.wenhuaReplica.triggersMidStroke == true)
        #expect(PeriodSwipePreset.baseline.triggersMidStroke == false)
        #expect(PeriodSwipePreset.wenhuaSteady.triggersMidStroke == false)
        #expect(HorizontalInertiaPreset.allCases == [.baseline, .wenhuaSilky, .ultraGlide])
        #expect(HorizontalInertiaPreset.baseline.friction == 0.94)
        #expect(HorizontalInertiaPreset.wenhuaSilky.friction == 0.9835)
        #expect(HorizontalInertiaPreset.ultraGlide.friction == 0.990)

        let forbiddenCustomerTokens = ["文华", "现网", "实验室", "对照组", "easeOut", "0.1", "0.3", "0.9", "ζ", "1.0x", "1.35x", "1.7x"]
        for preset in PeriodSwipePreset.allCases {
            for token in forbiddenCustomerTokens {
                #expect(!preset.displayTitle.contains(token), "Preset title leaked \(token): \(preset.displayTitle)")
                #expect(!preset.shortDescription.contains(token), "Preset desc leaked \(token): \(preset.shortDescription)")
            }
        }
        for inertia in HorizontalInertiaPreset.allCases {
            for token in forbiddenCustomerTokens {
                #expect(!inertia.displayLabel.contains(token), "Inertia label leaked \(token): \(inertia.displayLabel)")
            }
        }
        for scale in PeriodSwipeSpeedScale.allCases {
            for token in forbiddenCustomerTokens {
                #expect(!scale.displayLabel.contains(token), "Scale label leaked \(token): \(scale.displayLabel)")
            }
        }
    }

    @Test("D1.6.2 wenhuaReplica profile matches measured 0.18s iOS easeOut curve and honors speed multipliers")
    func wenhuaReplicaProfileAndHorizontalMasterHaptic() {
        let rep1x = PeriodSwipeFeelConfig(
            preset: .wenhuaReplica,
            speedScale: .standard1x,
            hapticsEnabled: true,
            horizontalInertia: .wenhuaSilky
        ).animationProfile(velocityY: 0)
        let rep135x = PeriodSwipeFeelConfig(
            preset: .wenhuaReplica,
            speedScale: .slower135x,
            hapticsEnabled: true
        ).animationProfile(velocityY: 0)
        #expect(abs(rep1x.duration - 0.180) < 1e-6)
        #expect(abs(rep135x.duration - 0.180 * 1.35) < 1e-6)
        #expect(rep1x.hapticsEnabled == true)
        #expect(rep1x.parallax == nil)
        if case .cubicBezier(let points, let dur) = rep1x.timingMode {
            #expect(points.c1x == Float(0.0))
            #expect(points.c1y == Float(0.0))
            #expect(points.c2x == Float(0.58))
            #expect(points.c2y == Float(1.0))
            #expect(abs(dur - 0.180) < 1e-6)
        } else {
            Issue.record("Expected cubicBezier timingMode for wenhuaReplica")
        }

        // Single master toggle controls horizontal boundary haptics even when vertical preset is .baseline.
        let baseHapticOn = PeriodSwipeFeelConfig(
            preset: .baseline,
            speedScale: .standard1x,
            hapticsEnabled: true,
            horizontalInertia: .baseline
        )
        #expect(baseHapticOn.effectiveHapticsEnabled == false)
        #expect(baseHapticOn.effectiveHorizontalBoundaryHapticsEnabled == true)

        let baseHapticOff = PeriodSwipeFeelConfig(
            preset: .baseline,
            speedScale: .standard1x,
            hapticsEnabled: false,
            horizontalInertia: .baseline
        )
        #expect(baseHapticOff.effectiveHorizontalBoundaryHapticsEnabled == false)
    }

    @Test("D1.6.2 speed scale multiplies non-baseline presets and leaves baseline A/B control invariant and muted")
    func speedScaleAndBaselineExemption() {
        for scale in PeriodSwipeSpeedScale.allCases {
            let baselineProfile = PeriodSwipeFeelConfig(
                preset: .baseline,
                speedScale: scale,
                hapticsEnabled: true
            ).animationProfile(velocityY: 0)
            #expect(abs(baselineProfile.duration - PeriodSwipeTransitionLayout.defaultDuration) < 1e-6)
            #expect(abs(baselineProfile.bounceDuration - PeriodSwipeTransitionLayout.defaultBounceDuration) < 1e-6)
            #expect(baselineProfile.hapticsEnabled == false)
            #expect(baselineProfile.parallax == nil)
        }

        let slow1x = PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .standard1x, hapticsEnabled: true)
            .animationProfile(velocityY: 0)
        let slow135x = PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .slower135x, hapticsEnabled: true)
            .animationProfile(velocityY: 0)
        let slow17x = PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .ultraSlow17x, hapticsEnabled: false)
            .animationProfile(velocityY: 0)

        #expect(slow1x.duration >= 0.28 && slow1x.duration <= 0.32)
        #expect(abs(slow135x.duration - slow1x.duration * 1.35) < 1e-5)
        #expect(abs(slow17x.duration - slow1x.duration * 1.70) < 1e-5)
        #expect(slow1x.hapticsEnabled == true)
        #expect(slow17x.hapticsEnabled == false)
    }

    @Test("D1.6.2 spring profile derives analytical omega0 with duration floor and parallax profile provides scrim")
    func springAndParallaxProfiles() {
        let springConfig = PeriodSwipeFeelConfig(
            preset: .dampedSpring,
            speedScale: .standard1x,
            hapticsEnabled: true
        )
        let springProfile = springConfig.animationProfile(velocityY: -1200)
        if case .spring(let spec) = springProfile.timingMode {
            #expect(spec.mass == 1.0)
            #expect(abs(spec.dampingRatio - 0.92) < 1e-6)
            #expect(spec.targetDuration >= 0.36 && spec.targetDuration <= 0.42)
            let expectedOmega0 = 8.0 / (0.92 * max(spec.targetDuration, 0.12))
            #expect(abs(spec.omega0 - expectedOmega0) < 1e-6)
            let clamped = spec.normalizedInitialVelocity(gestureVelocityY: -12000, travelDistance: 100)
            #expect(abs(clamped) <= spec.maxNormalizedVelocity)
        } else {
            Issue.record("Expected .spring timingMode for dampedSpring preset")
        }

        let parallaxProfile = PeriodSwipeFeelConfig(
            preset: .parallaxLayered,
            speedScale: .standard1x,
            hapticsEnabled: true
        ).animationProfile(velocityY: 0)
        #expect(parallaxProfile.duration >= 0.30 && parallaxProfile.duration <= 0.35)
        #expect(parallaxProfile.parallax?.outgoingTranslationFactor == 0.38)
        #expect(parallaxProfile.parallax?.outgoingDimAlpha == 0.22)
        #expect(parallaxProfile.parallax?.dividerLineWidth == 1.0)
        #expect(parallaxProfile.hapticsEnabled == true)

        let mutedParallax = PeriodSwipeFeelConfig(
            preset: .parallaxLayered,
            speedScale: .standard1x,
            hapticsEnabled: false
        ).animationProfile(velocityY: 0)
        #expect(mutedParallax.hapticsEnabled == false)
    }

    @Test("D1.6.2 UserDefaults persistence reads/writes live config and falls back safely on invalid raw values")
    func userDefaultsPersistenceAndFallback() {
        let suiteName = "com.klinetrainer.tests.d162.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == .defaultConfig)

        let custom = PeriodSwipeFeelConfig(
            preset: .parallaxLayered,
            speedScale: .ultraSlow17x,
            hapticsEnabled: false,
            horizontalInertia: .baseline
        )
        PeriodSwipeLabPreferences.save(custom, userDefaults: defaults)
        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == custom)
        #expect(PeriodSwipeLabPreferences.isMidStrokeSwipeEnabled(userDefaults: defaults) == false)
        #expect(PeriodSwipeLabPreferences.currentHorizontalFriction(userDefaults: defaults) == 0.94)

        defaults.set("unknown_preset", forKey: PeriodSwipeLabPreferences.presetKey)
        defaults.set("9.9x", forKey: PeriodSwipeLabPreferences.speedScaleKey)
        defaults.set("unknown_inertia", forKey: PeriodSwipeLabPreferences.horizontalInertiaKey)
        let fallback = PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults)
        #expect(fallback.preset == PeriodSwipeFeelConfig.defaultConfig.preset)
        #expect(fallback.speedScale == PeriodSwipeFeelConfig.defaultConfig.speedScale)
        #expect(fallback.hapticsEnabled == false)
        #expect(fallback.horizontalInertia == PeriodSwipeFeelConfig.defaultConfig.horizontalInertia)
        #expect(PeriodSwipeLabPreferences.isMidStrokeSwipeEnabled(userDefaults: defaults) == true)
        #expect(PeriodSwipeLabPreferences.currentHorizontalFriction(userDefaults: defaults) == 0.9835)

        let ultra = PeriodSwipeFeelConfig(
            preset: .wenhuaReplica,
            speedScale: .standard1x,
            hapticsEnabled: true,
            horizontalInertia: .ultraGlide
        )
        PeriodSwipeLabPreferences.save(ultra, userDefaults: defaults)
        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == ultra)
        #expect(PeriodSwipeLabPreferences.currentHorizontalFriction(userDefaults: defaults) == 0.990)
    }

    @Test("D1.6.2 PeriodSwipeInteractivePhysics applies bounded rubber-band and release commit rules")
    func interactiveDragPhysics() {
        let h: CGFloat = 400
        let unbounded = PeriodSwipeInteractivePhysics.effectiveDragOffset(
            translationY: -95,
            hasTargetForDragDirection: true,
            containerHeight: h
        )
        #expect(unbounded == -95)

        // Boundary overdrag uses RubberBand.damp with effective dimension = max(h, 120) * 0.30 -> strictly < 0.30 * h.
        let boundaryOffset = PeriodSwipeInteractivePhysics.effectiveDragOffset(
            translationY: -600,
            hasTargetForDragDirection: false,
            containerHeight: h
        )
        #expect(boundaryOffset < 0)
        #expect(abs(boundaryOffset) < h * 0.30)

        // Short height respects 120pt dimension floor -> asymptote = 120 * 0.30 = 36pt.
        let tinyBoundary = PeriodSwipeInteractivePhysics.effectiveDragOffset(
            translationY: 1_000,
            hasTargetForDragDirection: false,
            containerHeight: 40
        )
        #expect(tinyBoundary > 0 && tinyBoundary < 36)

        // Boundary NEVER commits regardless of flick velocity.
        #expect(!PeriodSwipeInteractivePhysics.shouldCommitRelease(
            translationY: -200,
            velocityY: -2_000,
            containerHeight: h,
            hasTargetForCandidateDirection: false
        ))

        // Distance >= 28% without strong reverse flick commits.
        #expect(PeriodSwipeInteractivePhysics.shouldCommitRelease(
            translationY: -115, // 28.75% of 400
            velocityY: -50,
            containerHeight: h,
            hasTargetForCandidateDirection: true
        ))

        // Distance >= 28% BUT reversed back >= 180 pt/s cancels commit.
        #expect(!PeriodSwipeInteractivePhysics.shouldCommitRelease(
            translationY: -120,
            velocityY: 220, // moving opposite to upward candidate
            containerHeight: h,
            hasTargetForCandidateDirection: true
        ))

        // Quick flick >= 320 pt/s with >= 12pt displacement commits early.
        #expect(PeriodSwipeInteractivePhysics.shouldCommitRelease(
            translationY: 20,
            velocityY: 450,
            containerHeight: h,
            hasTargetForCandidateDirection: true
        ))
    }
}
