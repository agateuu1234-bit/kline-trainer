import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A5 MultiGridLayoutConfig, Templates, Fallback & Split View Resolution")
struct MultiGridLayoutConfigTests {

    @Test("Strictly 7 legal templates with accurate dimensions and PanelId mapping")
    func legalSevenTemplatesOnly() {
        #expect(MultiGridTemplate.allCases.count == 7)
        let expected: [(MultiGridTemplate, Int, Int, Int, [PanelId])] = [
            (.grid1x1, 1, 1, 1, [.upper]),
            (.grid1x2, 1, 2, 2, [.upper, .lower]),
            (.grid2x1, 2, 1, 2, [.upper, .lower]),
            (.grid2x2, 2, 2, 4, [.upper, .lower, .cell2, .cell3]),
            (.grid2x3, 2, 3, 6, [.upper, .lower, .cell2, .cell3, .cell4, .cell5]),
            (.grid3x2, 3, 2, 6, [.upper, .lower, .cell2, .cell3, .cell4, .cell5]),
            (.grid3x3, 3, 3, 9, [.upper, .lower, .cell2, .cell3, .cell4, .cell5, .cell6, .cell7, .cell8]),
        ]
        for (template, rows, cols, cells, panels) in expected {
            #expect(template.rows == rows)
            #expect(template.columns == cols)
            #expect(template.cellCount == cells)
            #expect(template.panelIds == panels)
        }
        #expect(MultiGridTemplate(rawValue: "2x4") == nil)
        #expect(MultiGridTemplate(rawValue: "3x4") == nil)
    }

    @Test("decodeTolerant ignores unknown raw templates such as 2x4 and 3x4")
    func tolerantDecodeRejectsInvalidTemplates() {
        let json = #"{"portraitTemplate":"2x4","landscapeTemplate":"3x4"}"#
        let decoded = MultiGridLayoutConfig.decodeTolerant(from: json)
        #expect(decoded.portraitTemplate == nil)
        #expect(decoded.landscapeTemplate == nil)

        let partial = #"{"portraitTemplate":"3x2","landscapeTemplate":"2x4"}"#
        let partialDecoded = MultiGridLayoutConfig.decodeTolerant(from: partial)
        #expect(partialDecoded.portraitTemplate == .grid3x2)
        #expect(partialDecoded.landscapeTemplate == nil)

        #expect(MultiGridLayoutConfig.decodeTolerant(from: nil) == .default)
        #expect(MultiGridLayoutConfig.decodeTolerant(from: "not-json") == .default)
    }

    @Test("Independent portrait/landscape config roundtrip & legacy nil fallback")
    func independentOrientationConfigAndLegacyFallback() throws {
        let legacy = AppSettings.default
        #expect(legacy.multiGridLayoutConfig == .default)
        #expect(legacy.multiGridLayoutConfig.resolvedDesiredTemplate(for: .portrait, fallbackPaneMode: .dual) == .grid2x1)
        #expect(legacy.multiGridLayoutConfig.resolvedDesiredTemplate(for: .landscape, fallbackPaneMode: .dual) == .grid1x2)
        #expect(legacy.multiGridLayoutConfig.resolvedDesiredTemplate(for: .landscape, fallbackPaneMode: .single) == .grid1x1)

        var cfg = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        cfg.setTemplate(.grid3x2, for: .portrait)
        let encoded = try #require(cfg.encodeJSONString())
        let decoded = MultiGridLayoutConfig.decodeTolerant(from: encoded)
        #expect(decoded.portraitTemplate == .grid3x2)
        #expect(decoded.landscapeTemplate == .grid3x3)
    }

    @Test("Fallback matrix for N = 9, 6 (v2), 5, 4, 3, 2, 1")
    func periodCountFallbackMatrix() {
        // N = 9 preserves 3x3
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 9, orientation: .landscape) == .grid3x3)
        // N = 6 (v2 legacy) falls back from 3x3 to 6-cell template matching orientation
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 6, orientation: .landscape) == .grid2x3)
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 6, orientation: .portrait) == .grid3x2)
        // Non-square template keeps aspect preference when still compatible
        #expect(MultiGridTemplate.grid2x3.fallback(forAvailablePeriodCount: 6, orientation: .portrait) == .grid2x3)
        // N = 5 -> max <= 5 is 2x2
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 5, orientation: .landscape) == .grid2x2)
        // N = 4 -> 2x2
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 4, orientation: .portrait) == .grid2x2)
        // N = 3 -> largest <= 3 is 2-cell matching orientation
        #expect(MultiGridTemplate.grid2x2.fallback(forAvailablePeriodCount: 3, orientation: .landscape) == .grid1x2)
        #expect(MultiGridTemplate.grid2x2.fallback(forAvailablePeriodCount: 3, orientation: .portrait) == .grid2x1)
        // N = 2 -> 2-cell matching aspect/orientation
        #expect(MultiGridTemplate.grid2x3.fallback(forAvailablePeriodCount: 2, orientation: .portrait) == .grid1x2)
        #expect(MultiGridTemplate.grid3x2.fallback(forAvailablePeriodCount: 2, orientation: .landscape) == .grid2x1)
        // N = 1 or 0 -> always 1x1
        #expect(MultiGridTemplate.grid3x3.fallback(forAvailablePeriodCount: 1, orientation: .landscape) == .grid1x1)
        #expect(MultiGridTemplate.grid2x2.fallback(forAvailablePeriodCount: 0, orientation: .portrait) == .grid1x1)
    }

    @Test("Split View narrow, Slide Over, medium 2-col, explicit 1x1 invariant, cross-orientation 2-cell, and iPhone ignore")
    func splitViewAndDeviceResolution() {
        let all9 = PeriodPaneConfig.allPeriodsSmallToLarge
        let fullCfg = MultiGridLayoutConfig(portraitTemplate: .grid3x2, landscapeTemplate: .grid3x3)

        // iPhone always ignores multi-grid configuration
        let phoneLandscape = MultiGridLayoutResolver.resolve(
            deviceFamily: .phone,
            containerSize: CGSize(width: 844, height: 390),
            isCompactHorizontalSizeClass: true,
            config: fullCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(!phoneLandscape.usesMultiGrid)
        #expect(!phoneLandscape.degradedForSplitView)
        #expect(phoneLandscape.effectivePaneMode == .dual)

        // Split View narrow windows (320 / 375 / 438pt or compact) degrade 3x3 cleanly to dual
        for narrowWidth in [CGFloat(320), 375, 438] {
            let res = MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: narrowWidth, height: 1024),
                isCompactHorizontalSizeClass: true,
                config: fullCfg,
                availableOrder: all9,
                fallbackPaneMode: .dual
            )
            #expect(!res.usesMultiGrid)
            #expect(res.degradedForSplitView)
            #expect(res.effectivePaneMode == .dual)
            #expect(res.effectiveTemplate == .grid2x1)
        }

        // Explicit 1x1 invariant: stays single at EVERY window size including 320pt Split View / Slide Over
        let singleCfg = MultiGridLayoutConfig(portraitTemplate: .grid1x1, landscapeTemplate: .grid1x1)
        let narrowSingle = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 320, height: 768),
            isCompactHorizontalSizeClass: true,
            config: singleCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(!narrowSingle.usesMultiGrid)
        #expect(!narrowSingle.degradedForSplitView)
        #expect(narrowSingle.effectiveTemplate == .grid1x1)
        #expect(narrowSingle.effectivePaneMode == .single(.upper))

        // Medium Split View (678pt width, regular sizeClass) clamps 3x3 to max 2 columns -> 3x2
        let medium = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 678, height: 900),
            isCompactHorizontalSizeClass: false,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3),
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(medium.usesMultiGrid)
        #expect(!medium.degradedForSplitView)
        #expect(medium.effectiveTemplate == .grid3x2)
        #expect(medium.effectivePaneMode == .multiGrid(.grid3x2))

        // Explicit cross-orientation 2-cell (portrait 1x2) keeps multiGrid(1x2) layout with usesMultiGrid == false
        let crossCfg = MultiGridLayoutConfig(portraitTemplate: .grid1x2, landscapeTemplate: .grid2x1)
        let crossPortrait = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 834, height: 1112),
            isCompactHorizontalSizeClass: false,
            config: crossCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(!crossPortrait.usesMultiGrid)
        #expect(!crossPortrait.degradedForSplitView)
        #expect(crossPortrait.effectiveTemplate == .grid1x2)
        #expect(crossPortrait.effectivePaneMode == .multiGrid(.grid1x2))
    }

    @Test("PadGridSyncDecision preserves manual dual<->single toggles in normal AND degraded Split View")
    func manualTogglePreservationInSplitView() {
        let all9 = PeriodPaneConfig.allPeriodsSmallToLarge
        let fullCfg = MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        let narrowSize = CGSize(width: 375, height: 1024)
        let wideSize = CGSize(width: 1024, height: 1366)

        let narrowKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: narrowSize,
            isCompactHorizontalSizeClass: true,
            config: fullCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        let narrowResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: narrowSize,
            isCompactHorizontalSizeClass: true,
            config: fullCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(narrowResolved.degradedForSplitView)

        // Initial apply triggers
        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: narrowResolved,
            currentPaneMode: .multiGrid(.grid3x3),
            lastSyncKey: nil,
            currentSyncKey: narrowKey,
            isExplicitTrigger: false
        ))

        // Manual toggle .dual -> .single(.upper) -> .dual with unchanged narrowKey MUST NOT re-apply
        #expect(!PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: narrowResolved,
            currentPaneMode: .single(.upper),
            lastSyncKey: narrowKey,
            currentSyncKey: narrowKey,
            isExplicitTrigger: false
        ))
        #expect(!PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: narrowResolved,
            currentPaneMode: .dual,
            lastSyncKey: narrowKey,
            currentSyncKey: narrowKey,
            isExplicitTrigger: false
        ))

        // Widening Split View changes syncKey -> automatically restores 3x3 multi-grid
        let wideKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: wideSize,
            isCompactHorizontalSizeClass: false,
            config: fullCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        let wideResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: wideSize,
            isCompactHorizontalSizeClass: false,
            config: fullCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: wideResolved,
            currentPaneMode: .single(.upper),
            lastSyncKey: narrowKey,
            currentSyncKey: wideKey,
            isExplicitTrigger: false
        ))
    }

    @Test("PadGridSyncDecision restores inherited dual after rotating from explicit 1x1 while preserving manual single toggles")
    func padGridSyncDecisionExplicit1x1ToInheritedRotation() {
        let all9 = PeriodPaneConfig.allPeriodsSmallToLarge
        let mixedCfg = MultiGridLayoutConfig(portraitTemplate: .grid1x1, landscapeTemplate: nil)
        let portraitSize = CGSize(width: 768, height: 1024)
        let landscapeSize = CGSize(width: 1024, height: 768)

        let portraitKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: portraitSize,
            isCompactHorizontalSizeClass: false,
            config: mixedCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        let landscapeKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: landscapeSize,
            isCompactHorizontalSizeClass: false,
            config: mixedCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        let landscapeResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: landscapeSize,
            isCompactHorizontalSizeClass: false,
            config: mixedCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(landscapeResolved.effectivePaneMode == .dual)

        // (a) Rotating from explicit portrait 1x1 (.single(.upper)) to landscape inherit (.dual) MUST apply
        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: landscapeResolved,
            currentPaneMode: .single(.upper),
            lastSyncKey: portraitKey,
            currentSyncKey: landscapeKey,
            isExplicitTrigger: false,
            config: mixedCfg
        ))

        // (b) Manual toggle .dual -> .single(.upper) in landscape inherit with unchanged key stays preserved
        #expect(!PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: landscapeResolved,
            currentPaneMode: .single(.upper),
            lastSyncKey: landscapeKey,
            currentSyncKey: landscapeKey,
            isExplicitTrigger: false,
            config: mixedCfg
        ))

        // (c) Initial mount (lastSyncKey == nil) with inherited .single(.lower) stays preserved
        #expect(!PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: landscapeResolved,
            currentPaneMode: .single(.lower),
            lastSyncKey: nil,
            currentSyncKey: landscapeKey,
            isExplicitTrigger: false,
            config: mixedCfg
        ))

        // (d) Legacy both-inherit config keeps manual .single(.upper) across rotation
        let legacyCfg = MultiGridLayoutConfig.default
        let legacyPortraitKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: portraitSize,
            isCompactHorizontalSizeClass: false,
            config: legacyCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        let legacyLandscapeKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: landscapeSize,
            isCompactHorizontalSizeClass: false,
            config: legacyCfg,
            availableOrder: all9,
            fallbackPaneMode: .dual
        )
        #expect(!PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: landscapeResolved,
            currentPaneMode: .single(.upper),
            lastSyncKey: legacyPortraitKey,
            currentSyncKey: legacyLandscapeKey,
            isExplicitTrigger: false,
            config: legacyCfg
        ))

        // isExplicitSingleCell distinguishes explicit 1x1 from inherited / split-view / phone
        #expect(PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: portraitSize,
            config: mixedCfg
        ))
        #expect(!PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: landscapeSize,
            config: mixedCfg
        ))
        #expect(!PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 320, height: 900),
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        ))
        #expect(!PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .phone,
            containerSize: portraitSize,
            config: mixedCfg
        ))
    }

    @Test("PaneDisplayMode and SessionPeriodPaneState Codable roundtrip preserves legacy and multiGrid payloads")
    func sessionPeriodPaneStateCodableRoundtrip() throws {
        // Legacy payload without multiGrid fields decodes with nil defaults
        let legacyJSON = """
        {
          "periodOrder": ["60m", "daily"],
          "paneMode": { "kind": "dual" },
          "activePanel": "lower",
          "singlePaneReturnSide": "lower"
        }
        """
        let legacyDecoded = try JSONDecoder().decode(
            SessionPeriodPaneState.self,
            from: #require(legacyJSON.data(using: .utf8))
        )
        #expect(legacyDecoded.paneMode == .dual)
        #expect(legacyDecoded.multiGridConfig == nil)
        #expect(legacyDecoded.multiGridWindowStartIndex == nil)

        // Multi-grid roundtrip preserves config and windowStartIndex
        let cfg = MultiGridLayoutConfig(portraitTemplate: .grid3x2, landscapeTemplate: .grid3x3)
        let modern = SessionPeriodPaneState(
            periodOrder: PeriodPaneConfig.allPeriodsSmallToLarge,
            paneMode: .multiGrid(.grid3x3),
            activePanel: .cell8,
            singlePaneReturnSide: .lower,
            multiGridConfig: cfg,
            multiGridWindowStartIndex: 0
        )
        let data = try JSONEncoder().encode(modern)
        let modernDecoded = try JSONDecoder().decode(SessionPeriodPaneState.self, from: data)
        #expect(modernDecoded == modern)
        #expect(modernDecoded.paneMode.visiblePanels.count == 9)
        #expect(modernDecoded.paneMode.isMultiPanel)
        #expect(!PaneDisplayMode.multiGrid(.grid1x1).isMultiPanel)
    }
}
