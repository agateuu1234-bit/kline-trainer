import Testing
@testable import KlineTrainerContracts

struct AppOrientationPolicyTests {
    @Test func scopeAllowsLandscapeOnlyWhenTrainingActiveAndNoAnalyticsOrModal() {
        let combinations: [(Bool, Bool, Bool, AppOrientationScope)] = [
            (false, false, false, .portraitOnly),
            (false, false, true, .portraitOnly),
            (false, true, false, .portraitOnly),
            (false, true, true, .portraitOnly),
            (true, false, false, .trainingAllowLandscape),
            (true, false, true, .portraitOnly),
            (true, true, false, .portraitOnly),
            (true, true, true, .portraitOnly),
        ]

        for (isTrainingActive, isAnalyticsPresented, hasActiveModal, expected) in combinations {
            let actual = AppOrientationPolicy.scope(
                isTrainingActive: isTrainingActive,
                isAnalyticsPresented: isAnalyticsPresented,
                hasActiveModal: hasActiveModal
            )
            #expect(actual == expected)
        }
    }

    @Test func initialStateIsPortraitOnlyAutomatic() {
        let state = AppOrientationState()
        #expect(state.scope == .portraitOnly)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func setScopePortraitOnlyWhenAlreadyPortraitOnlyIsNoOp() {
        var state = AppOrientationState()
        let requested = state.setScope(.portraitOnly)
        #expect(requested == nil)
        #expect(state.scope == .portraitOnly)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func enteringTrainingAllowLandscapeEnablesAutoRotationWithoutGeometryRequest() {
        var state = AppOrientationState()
        let requested = state.setScope(.trainingAllowLandscape)
        #expect(requested == nil)
        #expect(state.scope == .trainingAllowLandscape)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .allButUpsideDown)
    }

    @Test func manualToggleFromPortraitInTrainingForcesLandscape() {
        var state = AppOrientationState()
        _ = state.setScope(.trainingAllowLandscape)

        let requested = state.requestManualToggle(isCurrentlyLandscape: false)
        #expect(requested == .landscapeRight)
        #expect(state.manualPreference == .forcedLandscape)
        #expect(state.supportedOrientations == .landscape)
    }

    @Test func manualToggleFromLandscapeInTrainingForcesPortrait() {
        var state = AppOrientationState()
        _ = state.setScope(.trainingAllowLandscape)

        let requested = state.requestManualToggle(isCurrentlyLandscape: true)
        #expect(requested == .portrait)
        #expect(state.manualPreference == .forcedPortrait)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func manualToggleInPortraitOnlyIsNoOp() {
        var state = AppOrientationState()
        let requested = state.requestManualToggle(isCurrentlyLandscape: false)
        #expect(requested == nil)
        #expect(state.scope == .portraitOnly)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func exitingTrainingResetsManualPreferenceAndRequestsPortrait() {
        var state = AppOrientationState()
        _ = state.setScope(.trainingAllowLandscape)
        _ = state.requestManualToggle(isCurrentlyLandscape: false)

        let requested = state.setScope(.portraitOnly)
        #expect(requested == .portrait)
        #expect(state.scope == .portraitOnly)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func exitingAutoRotatedTrainingRequestsPortraitEvenWithoutManualToggle() {
        var state = AppOrientationState()
        _ = state.setScope(.trainingAllowLandscape)

        let requested = state.setScope(.portraitOnly)
        #expect(requested == .portrait)
        #expect(state.scope == .portraitOnly)
        #expect(state.manualPreference == .automatic)
        #expect(state.supportedOrientations == .portrait)
    }

    @Test func padOrDesktopAlwaysResolvesAllOrientationsAcrossAllStates() {
        let combinations: [(Bool, Bool, Bool)] = [
            (false, false, false),
            (false, false, true),
            (false, true, false),
            (false, true, true),
            (true, false, false),
            (true, false, true),
            (true, true, false),
            (true, true, true)
        ]
        for (isTrainingActive, isAnalyticsPresented, hasActiveModal) in combinations {
            let actual = AppOrientationPolicy.scope(
                isTrainingActive: isTrainingActive,
                isAnalyticsPresented: isAnalyticsPresented,
                hasActiveModal: hasActiveModal,
                deviceFamily: .padOrDesktop
            )
            #expect(actual == .allOrientations)
        }
    }

    @Test func allOrientationsStateAllowsAllFourOrientationsAndSupportsManualToggle() {
        var state = AppOrientationState()
        let enterRequested = state.setScope(.allOrientations)
        #expect(enterRequested == nil)
        #expect(state.scope == .allOrientations)
        #expect(state.supportedOrientations == .all)
        #expect(OrientationMaskOptions.all.contains(.portrait))
        #expect(OrientationMaskOptions.all.contains(.portraitUpsideDown))
        #expect(OrientationMaskOptions.all.contains(.landscapeLeft))
        #expect(OrientationMaskOptions.all.contains(.landscapeRight))

        // On iPad full-screen mode, manual rotation toggles work even with Portrait Lock on.
        #expect(state.requestManualToggle(isCurrentlyLandscape: false) == .landscapeRight)
        #expect(state.supportedOrientations == .landscape)
        #expect(state.requestManualToggle(isCurrentlyLandscape: true) == .portrait)
        #expect(state.supportedOrientations == .portrait)
        #expect(state.resetManualPreference() == true)
        #expect(state.supportedOrientations == .all)
        #expect(state.resetManualPreference() == false)
        #expect(state.setScope(.allOrientations) == nil)

        let exitRequested = state.setScope(.portraitOnly)
        #expect(exitRequested == .portrait)
        #expect(state.scope == .portraitOnly)
        #expect(state.supportedOrientations == .portrait)
    }
}
