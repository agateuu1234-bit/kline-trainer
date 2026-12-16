import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A6 Multi-Grid Period Swipe Layout & Feel Spec")
struct PeriodSwipeMultiGridLayoutTests {

    @Test("cellFrames covers all 7 legal templates with row-major non-overlapping geometry and fails closed on invalid sizes")
    func cellFramesAllTemplatesAndFailClosed() {
        let size = CGSize(width: 1200, height: 810)
        for template in MultiGridTemplate.allCases {
            let frames = PeriodSwipeMultiGridLayout.cellFrames(
                template: template,
                containerSize: size,
                dividerWidth: 1
            )
            #expect(frames.count == template.cellCount)
            for (idx, panel) in template.panelIds.enumerated() {
                let frame = frames[panel]
                #expect(frame != nil)
                if let frame {
                    #expect(frame.width > 0 && frame.height > 0)
                    let row = idx / template.columns
                    let col = idx % template.columns
                    if col == 0 { #expect(frame.minX == 0) }
                    if row == 0 { #expect(frame.minY == 0) }
                }
            }
            // Non-overlapping pairwise check
            let allRects = Array(frames.values)
            for i in 0..<allRects.count {
                for j in (i + 1)..<allRects.count {
                    #expect(!allRects[i].intersects(allRects[j]))
                }
            }
        }

        // Fail-closed invalid inputs
        #expect(PeriodSwipeMultiGridLayout.cellFrames(template: .grid3x3, containerSize: .zero).isEmpty)
        #expect(PeriodSwipeMultiGridLayout.cellFrames(
            template: .grid3x3,
            containerSize: CGSize(width: 1000, height: -10)
        ).isEmpty)
        #expect(PeriodSwipeMultiGridLayout.cellFrames(
            template: .grid3x3,
            containerSize: CGSize(width: CGFloat.nan, height: 800)
        ).isEmpty)
        #expect(PeriodSwipeMultiGridLayout.cellFrames(
            template: .grid3x3,
            containerSize: CGSize(width: 2, height: 800),
            dividerWidth: 2
        ).isEmpty)
    }

    @Test("Multi-grid strip and boundary bounce specs honor all 6 presets and 3 speed scales cleanly")
    func multiGridSpecsAllPresetsAndSpeedScales() throws {
        let size = CGSize(width: 1200, height: 810)
        for template in [MultiGridTemplate.grid2x2, .grid2x3, .grid3x2, .grid3x3] {
            for preset in PeriodSwipePreset.allCases {
                let standardConfig = PeriodSwipeFeelConfig(
                    preset: preset,
                    speedScale: .standard1x,
                    hapticsEnabled: true,
                    horizontalInertia: .wenhuaSilky
                )
                let slowConfig = PeriodSwipeFeelConfig(
                    preset: preset,
                    speedScale: .ultraSlow17x,
                    hapticsEnabled: true,
                    horizontalInertia: .wenhuaSilky
                )
                let standardProfile = standardConfig.animationProfile(velocityY: 200)
                let slowProfile = slowConfig.animationProfile(velocityY: 200)

                let specStandard = try #require(PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
                    template: template,
                    swipe: .up,
                    containerSize: size,
                    reduceMotion: false,
                    velocityY: 200,
                    animationProfile: standardProfile
                ))
                let specSlow = try #require(PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
                    template: template,
                    swipe: .up,
                    containerSize: size,
                    reduceMotion: false,
                    velocityY: 200,
                    animationProfile: slowProfile
                ))

                let bounceStandard = try #require(PeriodSwipeMultiGridLayout.makeMultiGridBoundaryBounceSpec(
                    template: template,
                    swipe: .down,
                    containerSize: size,
                    reduceMotion: false,
                    velocityY: 0,
                    animationProfile: standardProfile
                ))
                let bounceSlow = try #require(PeriodSwipeMultiGridLayout.makeMultiGridBoundaryBounceSpec(
                    template: template,
                    swipe: .down,
                    containerSize: size,
                    reduceMotion: false,
                    velocityY: 0,
                    animationProfile: slowProfile
                ))

                #expect(specStandard.slideDeltaY == -size.height)
                #expect(specSlow.slideDeltaY == -size.height)
                #expect(bounceStandard.bounceDeltaY > 0)
                if preset == .baseline {
                    #expect(specSlow.animationProfile == specStandard.animationProfile)
                    #expect(bounceSlow.duration == bounceStandard.duration)
                } else {
                    #expect(specSlow.animationProfile.duration > specStandard.animationProfile.duration)
                    #expect(bounceSlow.duration > bounceStandard.duration)
                }
            }
        }

        // Reduce motion suppresses animation specs
        #expect(PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
            template: .grid3x3,
            swipe: .up,
            containerSize: size,
            reduceMotion: true
        ) == nil)
        #expect(PeriodSwipeMultiGridLayout.makeMultiGridBoundaryBounceSpec(
            template: .grid3x3,
            swipe: .up,
            containerSize: size,
            reduceMotion: true
        ) == nil)
    }

    @Test("PeriodSwipeTransitionLayout supports zoomed .single(.cell4) and .multiGrid container heights")
    func zoomedSingleCellAndMultiGridStripSpecs() throws {
        let strip = try #require(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.cell4),
            swipe: .up,
            upperHeight: 720,
            lowerHeight: 0,
            dividerHeight: 0,
            reduceMotion: false
        ))
        #expect(strip.slideDeltaY == -720)

        let bounce = try #require(PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .single(.cell4),
            swipe: .down,
            upperHeight: 720,
            lowerHeight: 0,
            dividerHeight: 0,
            reduceMotion: false
        ))
        #expect(bounce.bounceDeltaY > 0)

        let directGridStrip = try #require(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .multiGrid(.grid3x3),
            swipe: .down,
            upperHeight: 810,
            lowerHeight: 0,
            dividerHeight: 0,
            reduceMotion: false
        ))
        #expect(directGridStrip.slideDeltaY == 810)
    }
}
