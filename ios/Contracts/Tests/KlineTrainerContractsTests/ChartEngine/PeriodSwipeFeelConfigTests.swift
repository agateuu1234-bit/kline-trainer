// ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeFeelConfigTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

struct PeriodSwipeFeelConfigTests {
    @Test("D1.6.2 preset catalog exposes all 5 presets with wenhuaSteady as default")
    func presetCatalogAndDefault() {
        #expect(PeriodSwipePreset.allCases == [
            .baseline,
            .wenhuaSteady,
            .dampedSpring,
            .interactiveDrag,
            .parallaxLayered
        ])
        #expect(PeriodSwipeFeelConfig.defaultConfig.preset == .wenhuaSteady)
        #expect(PeriodSwipeFeelConfig.defaultConfig.speedScale == .standard1x)
        #expect(PeriodSwipeFeelConfig.defaultConfig.hapticsEnabled == true)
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
            hapticsEnabled: false
        )
        PeriodSwipeLabPreferences.save(custom, userDefaults: defaults)
        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == custom)

        defaults.set("unknown_preset", forKey: PeriodSwipeLabPreferences.presetKey)
        defaults.set("9.9x", forKey: PeriodSwipeLabPreferences.speedScaleKey)
        let fallback = PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults)
        #expect(fallback.preset == PeriodSwipeFeelConfig.defaultConfig.preset)
        #expect(fallback.speedScale == PeriodSwipeFeelConfig.defaultConfig.speedScale)
        #expect(fallback.hapticsEnabled == false)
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
