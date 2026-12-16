import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct TrainingLayoutMetricsTests {
    @Test func compactPortraitResolvesVerticalDualAxisAndPortraitMetrics() {
        let config = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 393, height: 852),
            isRegularWidthAndHeight: false
        )
        #expect(config.formFactor == .compactPhone)
        #expect(config.orientation == .portrait)
        #expect(config.dualPaneAxis == .vertical)
        #expect(config.isCompactLandscape == false)
        #expect(config.topBarHeight == nil)
        #expect(config.singlePanePeriodBarHeight == 30)
        #expect(config.bottomBarHeight == 43)
        #expect(config.showsManualRotationButton == true)
    }

    @Test func compactLandscapeResolvesHorizontalDualAxisAndCompactMetrics() {
        for size in [
            CGSize(width: 852, height: 393),
            CGSize(width: 667, height: 375),
            CGSize(width: 932, height: 430),
        ] {
            let config = TrainingLayoutConfiguration.resolve(
                containerSize: size,
                isRegularWidthAndHeight: false
            )
            #expect(config.formFactor == .compactPhone)
            #expect(config.orientation == .landscape)
            #expect(config.dualPaneAxis == .horizontal)
            #expect(config.isCompactLandscape == true)
            #expect(config.topBarHeight == 34)
            #expect(config.singlePanePeriodBarHeight == 24)
            #expect(config.bottomBarHeight == 36)
            #expect(config.showsManualRotationButton == true)
        }
    }

    @Test func degenerateContainerSizeFallsBackToPortrait() {
        for size in [CGSize.zero, CGSize(width: -10, height: 300), CGSize(width: 400, height: 0)] {
            let config = TrainingLayoutConfiguration.resolve(
                containerSize: size,
                isRegularWidthAndHeight: false
            )
            #expect(config.orientation == .portrait)
            #expect(config.dualPaneAxis == .vertical)
            #expect(config.isCompactLandscape == false)
        }
    }

    @Test func largeTabletOrDesktopResolvesHorizontalDualInLandscapeAndPortraitInVertical() {
        let landscape = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 1024, height: 768),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(landscape.formFactor == .largeTabletOrDesktop)
        #expect(landscape.dualPaneAxis == .horizontal)
        #expect(landscape.isCompactLandscape == false)
        #expect(landscape.topBarHeight == nil)
        #expect(landscape.singlePanePeriodBarHeight == 36)
        #expect(landscape.showsManualRotationButton == true)
        #expect(landscape.isWideTopBar == true)
        #expect(landscape.isSpaciousBottomBar == true)
        #expect(landscape.maxVisibleSubCharts(paneMode: .single(.upper)) == 4)
        #expect(landscape.maxVisibleSubCharts(paneMode: .dual) == 4)

        let portrait = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 744, height: 1133),
            isRegularWidthAndHeight: false,
            deviceFamily: .padOrDesktop
        )
        #expect(portrait.formFactor == .largeTabletOrDesktop)
        #expect(portrait.dualPaneAxis == .vertical)
        #expect(portrait.isCompactLandscape == false)
        #expect(portrait.singlePanePeriodBarHeight == 36)
        #expect(portrait.showsManualRotationButton == true)
        #expect(portrait.isWideTopBar == false)
        #expect(portrait.isSpaciousBottomBar == true)

        let slideOver = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 320, height: 744),
            isRegularWidthAndHeight: false,
            deviceFamily: .padOrDesktop
        )
        #expect(slideOver.formFactor == .largeTabletOrDesktop)
        #expect(slideOver.dualPaneAxis == .vertical)
        #expect(slideOver.isCompactLandscape == false)
        #expect(slideOver.singlePanePeriodBarHeight == 36)
        #expect(slideOver.showsManualRotationButton == true)
        #expect(slideOver.isWideTopBar == false)
        #expect(slideOver.isSpaciousBottomBar == false)
    }

    @Test func subChartCapacityCapsCompactLandscapeDualAtTwoAndAllowsFourInSinglePane() {
        let landscape = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 852, height: 393),
            isRegularWidthAndHeight: false
        )
        #expect(landscape.maxVisibleSubCharts(paneMode: .dual) == 2)
        #expect(landscape.maxVisibleSubCharts(paneMode: .single(.upper)) == 4)
        #expect(landscape.maxVisibleSubCharts(paneMode: .single(.lower)) == 4)

        let portrait = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 393, height: 852),
            isRegularWidthAndHeight: false
        )
        #expect(portrait.maxVisibleSubCharts(paneMode: .dual) == 2)
        #expect(portrait.maxVisibleSubCharts(paneMode: .single(.upper)) == 4)
        #expect(portrait.maxVisibleSubCharts(paneMode: .single(.lower)) == 4)
    }

    @Test func chartHorizontalInsetsProtectOnlyDynamicIslandEdge() {
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 59, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .trailing
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 59)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .none
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: false,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: .nan,
                safeTrailing: -12,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
    }

    @Test func landscapeHandednessTogglesAndExposesLabels() {
        #expect(LandscapeHandedness.rightHanded.toggled == .leftHanded)
        #expect(LandscapeHandedness.leftHanded.toggled == .rightHanded)
        #expect(LandscapeHandedness.rightHanded.toggleButtonTitle == "右手")
        #expect(LandscapeHandedness.leftHanded.toggleButtonTitle == "左手")
        #expect(LandscapeHandedness.rightHanded.toggleAccessibilityLabel == "切换为左手模式")
        #expect(LandscapeHandedness.leftHanded.toggleAccessibilityLabel == "切换为右手模式")
    }

    @Test func drawingStylePanelWidthFitsHalfPaneInDualAndCompactCardInSingle() {
        for width in [CGFloat(667), CGFloat(734), CGFloat(852), CGFloat(932)] {
            let dualWidth = DrawingStylePanelLayout.compactLandscapePanelWidth(
                containerWidth: width,
                paneMode: .dual
            )
            let halfWidth = floor((width - 1) * 0.5)
            #expect(dualWidth >= 220 && dualWidth <= DrawingStylePanelLayout.compactLandscapeTargetWidth)
            #expect(dualWidth <= halfWidth)

            let singleWidth = DrawingStylePanelLayout.compactLandscapePanelWidth(
                containerWidth: width,
                paneMode: .single(.upper)
            )
            #expect(singleWidth == DrawingStylePanelLayout.compactLandscapeTargetWidth)
        }
    }

    @Test func singlePaneStylePanelAutoDodgesActiveTouchWithHysteresis() {
        let width: CGFloat = 800
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 450,
                containerWidth: width,
                currentSide: .trailing
            ) == .leading
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 410,
                containerWidth: width,
                currentSide: .trailing
            ) == .trailing
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 350,
                containerWidth: width,
                currentSide: .leading
            ) == .trailing
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 390,
                containerWidth: width,
                currentSide: .leading
            ) == .leading
        )
        for badX in [CGFloat?.none, CGFloat.nan, CGFloat.infinity] {
            #expect(
                DrawingStylePanelLayout.autoDodgedDockSide(
                    touchXInContainer: badX,
                    containerWidth: width,
                    currentSide: .leading
                ) == .leading
            )
        }
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 200,
                containerWidth: 0,
                currentSide: .trailing
            ) == .trailing
        )
    }

    @Test func compactLandscapeBottomSafeInsetClampsToMax12ptAndRejectsInvalidInputs() {
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: -5) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 0) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 8) == 8)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 12) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 21) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 34) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: .nan) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: .infinity) == 0)
        #expect(TrainingLayoutConfiguration.bottomBarHeight(isCompactLandscape: false) == 43)
        #expect(TrainingLayoutConfiguration.bottomBarHeight(isCompactLandscape: true) == 36)
    }

    @Test("D1.6.1: LandscapeHandedness bottomBarSlotOrder places price adjacent to action buttons symmetrically")
    func bottomBarSlotOrderMirrorsByHandedness() {
        #expect(LandscapeHandedness.rightHanded.bottomBarSlotOrder == [.controls, .price, .actions])
        #expect(LandscapeHandedness.leftHanded.bottomBarSlotOrder == [.actions, .price, .controls])
        #expect(LandscapeHandedness.rightHanded.padBottomBarSlotOrder == [.period, .handednessToggle, .price, .spacer, .actions])
        #expect(LandscapeHandedness.leftHanded.padBottomBarSlotOrder == [.actions, .spacer, .price, .handednessToggle, .period])
    }

    @Test("D1.6.2 containerTouchMetrics maps single pane, horizontal dual pane, and ignores vertical dual")
    func d162ContainerTouchMetrics() {
        let single = DrawingStylePanelLayout.containerTouchMetrics(
            panel: .upper,
            touchXInPanel: 180,
            panelWidth: 700,
            paneMode: .single(.upper),
            dualPaneAxis: .horizontal
        )
        #expect(single?.touchXInContainer == 180)
        #expect(single?.containerWidth == 700)

        let leftDual = DrawingStylePanelLayout.containerTouchMetrics(
            panel: .upper,
            touchXInPanel: 210,
            panelWidth: 360,
            containerWidth: 721,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 360,
            dividerWidth: 1
        )
        #expect(leftDual?.touchXInContainer == 210)
        #expect(leftDual?.containerWidth == 721)

        let rightDual = DrawingStylePanelLayout.containerTouchMetrics(
            panel: .lower,
            touchXInPanel: 120,
            panelWidth: 360,
            containerWidth: 721,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 360,
            dividerWidth: 1
        )
        // lower touch = 360 + 1 + 120 = 481
        #expect(rightDual?.touchXInContainer == 481)
        #expect(rightDual?.containerWidth == 721)

        // Asymmetric or fallback widths still produce consistent container coordinates.
        let inferredRight = DrawingStylePanelLayout.containerTouchMetrics(
            panel: .lower,
            touchXInPanel: 90,
            panelWidth: 350,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 370,
            dividerWidth: 1
        )
        #expect(inferredRight?.touchXInContainer == 461)
        #expect(inferredRight?.containerWidth == 721)

        // Portrait vertical dual pane does not use left/right horizontal dodging.
        let portraitDual = DrawingStylePanelLayout.containerTouchMetrics(
            panel: .lower,
            touchXInPanel: 100,
            panelWidth: 390,
            paneMode: .dual,
            dualPaneAxis: .vertical
        )
        #expect(portraitDual == nil)
    }

    @Test("D1.6.2 resolvedLandscapeDockSide auto-dodges horizontal dual panes with hysteresis and manual coexistence")
    func d162ResolvedLandscapeDockSideDualPane() {
        // Manual toggle places panel on .leading; next touch inside left pane (x=150 < 360.5 - 24) auto-dodges to .trailing.
        let dodgedFromLeftTouch = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: true,
            drawingModeActive: true,
            panel: .upper,
            touchXInPanel: 150,
            panelWidth: 360,
            containerWidth: 721,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 360,
            dividerWidth: 1,
            currentSide: .leading
        )
        #expect(dodgedFromLeftTouch == .trailing)

        // Touch in right pane (360 + 1 + 200 = 561 > 360.5 + 24) auto-dodges to .leading.
        let dodgedFromRightTouch = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: true,
            drawingModeActive: true,
            panel: .lower,
            touchXInPanel: 200,
            panelWidth: 360,
            containerWidth: 721,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 360,
            dividerWidth: 1,
            currentSide: .trailing
        )
        #expect(dodgedFromRightTouch == .leading)

        // Near center divider (+10pt within ±24pt hysteresis): keeps manual/current side without jitter.
        let hysteresisHeld = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: true,
            drawingModeActive: true,
            panel: .lower,
            touchXInPanel: 10, // 361 + 10 = 371 <= 360.5 + 24
            panelWidth: 360,
            containerWidth: 721,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 360,
            dividerWidth: 1,
            currentSide: .trailing
        )
        #expect(hysteresisHeld == .trailing)

        // Not compact landscape or not drawing mode: keeps currentSide.
        let inactive = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: false,
            drawingModeActive: true,
            panel: .lower,
            touchXInPanel: 200,
            panelWidth: 360,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            currentSide: .trailing
        )
        #expect(inactive == .trailing)
    }

    @Test("D1.6.2 shouldSuppressForLoupe covers single and horizontal dual landscape without triggering portrait dual")
    func d162ShouldSuppressForLoupeDualAndVertical() {
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .single(.upper),
            dualPaneAxis: .horizontal
        ))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .horizontal
        ))
        #expect(!DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true,
            drawingModeActive: false,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .horizontal
        ))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .vertical
        ))
        // D2a iPad landscape (non-compact, horizontal dual axis): enables side-dock dodge & loupe suppression
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .horizontal
        ))
        let padDodge = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: false,
            drawingModeActive: true,
            panel: .upper,
            touchXInPanel: 150,
            panelWidth: 500,
            containerWidth: 1001,
            paneMode: .dual,
            dualPaneAxis: .horizontal,
            upperPanelWidth: 500,
            dividerWidth: 1,
            currentSide: .leading
        )
        #expect(padDodge == .trailing)
        let padPanelWidth = DrawingStylePanelLayout.horizontalSideDockedPanelWidth(
            containerWidth: 1133,
            paneMode: .dual,
            isCompactLandscape: false
        )
        #expect(padPanelWidth == 360)
    }

    @Test("D2a iPad Buy/Sell/Hold button widths adapt cleanly across Split View, portrait, and landscape")
    func d2aPadTradeActionButtonWidths() {
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: 560) == 68)
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: 744) == 112)
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: 834) == 112)
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: 1133) == 120)
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: .nan) == 112)
        #expect(TrainingLayoutConfiguration.padTradeActionButtonWidth(containerWidth: 0) == 112)

        let miniPortrait = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 744, height: 1133),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(miniPortrait.padTradeActionButtonWidth == 112)

        let proLandscape = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 1366, height: 1024),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(proLandscape.padTradeActionButtonWidth == 120)
    }

    @Test("D2a iPad portrait dual-pane drawing style panel auto-dodges to opposite chart and suppresses during loupe")
    func d2aPadPortraitDualAutoDodgeAndLoupeSuppression() {
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: .padOrDesktop,
            drawingModeActive: true,
            panel: .upper,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            currentPosition: .top
        ) == .bottom)
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: .padOrDesktop,
            drawingModeActive: true,
            panel: .lower,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            currentPosition: .bottom
        ) == .top)

        // Vertical dual auto-dodge now applies uniformly across phone and iPad; single-pane & inactive keep current position in legacy helper.
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: .phone,
            drawingModeActive: true,
            panel: .upper,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            currentPosition: .top
        ) == .bottom)
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: .padOrDesktop,
            drawingModeActive: true,
            panel: .upper,
            paneMode: .single(.upper),
            dualPaneAxis: .vertical,
            currentPosition: .bottom
        ) == .bottom)
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: .padOrDesktop,
            drawingModeActive: false,
            panel: .lower,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            currentPosition: .bottom
        ) == .bottom)

        // iPad suppresses style panel while loupe is active in portrait dual & portrait single pane.
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            deviceFamily: .padOrDesktop
        ))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .single(.upper),
            dualPaneAxis: .vertical,
            deviceFamily: .padOrDesktop
        ))
        #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: false,
            drawingModeActive: true,
            isLoupeActive: true,
            paneMode: .dual,
            dualPaneAxis: .vertical,
            deviceFamily: .phone
        ))
    }

    @Test("R1 unified vertical dodge covers iPhone & iPad portrait dual and single pane with 24pt hysteresis")
    func unifiedVerticalAutoDodgeAndLoupeSuppression() {
        // Portrait dual pane: upper touch -> .bottom, lower touch -> .top on both phone and pad
        for family in [AppDeviceFamily.phone, .padOrDesktop] {
            #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
                deviceFamily: family, drawingModeActive: true, panel: .upper,
                paneMode: .dual, dualPaneAxis: .vertical, currentPosition: .top
            ) == .bottom)
            #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
                deviceFamily: family, drawingModeActive: true, panel: .lower,
                paneMode: .dual, dualPaneAxis: .vertical, currentPosition: .bottom
            ) == .top)
            #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
                drawingModeActive: true,
                touch: VerticalDockTouchContext(
                    panel: .lower, touchYInPanel: 100, panelHeight: 400,
                    paneMode: .dual, dualPaneAxis: .vertical
                ),
                currentPosition: .bottom
            ) == .top)
        }

        // Portrait single pane: midY = 300, hysteresis = 24
        #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
            touchYInPanel: 325, panelHeight: 600, currentPosition: .bottom
        ) == .top)
        #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
            touchYInPanel: 310, panelHeight: 600, currentPosition: .bottom
        ) == .bottom) // deadband retains
        #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
            touchYInPanel: 275, panelHeight: 600, currentPosition: .top
        ) == .bottom)
        #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
            touchYInPanel: .nan, panelHeight: 600, currentPosition: .top
        ) == .top)
        #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
            touchYInPanel: 100, panelHeight: 0, currentPosition: .bottom
        ) == .bottom)
        #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
            drawingModeActive: true,
            touch: VerticalDockTouchContext(
                panel: .upper, touchYInPanel: 450, panelHeight: 600,
                paneMode: .single(.upper), dualPaneAxis: .vertical
            ),
            currentPosition: .bottom
        ) == .top)
        #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
            drawingModeActive: false,
            touch: VerticalDockTouchContext(
                panel: .upper, touchYInPanel: 450, panelHeight: 600,
                paneMode: .single(.upper), dualPaneAxis: .vertical
            ),
            currentPosition: .bottom
        ) == .bottom)

        // Unified loupe suppression: active across phone & pad, portrait & landscape, dual & single
        for family in [AppDeviceFamily.phone, .padOrDesktop] {
            for axis in [DualPaneLayoutAxis.vertical, .horizontal] {
                for mode in [PaneDisplayMode.dual, .single(.upper)] {
                    #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
                        isCompactLandscape: false, drawingModeActive: true, isLoupeActive: true,
                        paneMode: mode, dualPaneAxis: axis, deviceFamily: family
                    ))
                    #expect(!DrawingStylePanelLayout.shouldSuppressForLoupe(
                        isCompactLandscape: false, drawingModeActive: false, isLoupeActive: true,
                        paneMode: mode, dualPaneAxis: axis, deviceFamily: family
                    ))
                }
            }
        }
    }

    @Test("iPad 竖屏样式面板定宽与左右靠边枚举编码")
    func padPortraitPanelWidthAndSideRoundTrip() {
        #expect(DrawingStylePanelLayout.padPortraitStylePanelTargetWidth == 360)
        #expect(DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: 744) == 360)
        #expect(DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: 1024) == 360)
        #expect(DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: 320) == 304)
        #expect(DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: 0) == 360)
        #expect(DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: .nan) == 360)

        #expect(DrawingLandscapeDockSide(rawValue: DrawingLandscapeDockSide.leading.rawValue) == .leading)
        #expect(DrawingLandscapeDockSide(rawValue: DrawingLandscapeDockSide.trailing.rawValue) == .trailing)
        #expect(DrawingLandscapeDockSide.leading.toggled == .trailing)
    }

    @Test("iPad .zero bounds and 900/960 wideTopBar threshold prevent portrait topBar overflow")
    func padZeroBoundsAndWideTopBarThreshold() {
        let zeroPad = TrainingLayoutConfiguration.resolve(
            containerSize: .zero,
            isRegularWidthAndHeight: false,
            deviceFamily: .padOrDesktop
        )
        #expect(zeroPad.isWideTopBar == false)
        #expect(zeroPad.isSpaciousBottomBar == false)

        let width744 = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 744, height: 1133),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(width744.isWideTopBar == false)
        #expect(width744.isSpaciousBottomBar == true)

        let width834 = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 834, height: 1194),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(width834.isWideTopBar == false)

        let width900 = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 900, height: 1200),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(width900.isWideTopBar == false)

        let width960 = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 960, height: 700),
            isRegularWidthAndHeight: true,
            deviceFamily: .padOrDesktop
        )
        #expect(width960.isWideTopBar == true)
        #expect(width960.isSpaciousBottomBar == true)
    }
}

#if canImport(UIKit)
struct TrainingLayoutMetricsUIKitTests {
    @Test func sharedBottomBarHeightMatchesBottomBarMetricsHeight() {
        #expect(TrainingLayoutConfiguration.sharedBottomBarHeight == BottomBarMetrics.height)
    }

    @Test("D1.6.1-1B compactLandscapeBottomBarHeightMatchesBottomBarMetrics")
    func compactLandscapeBottomBarHeightMatchesBottomBarMetrics() {
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomBarHeight == BottomBarMetrics.compactLandscapeHeight)
        #expect(BottomBarMetrics.height(isCompactLandscape: true) == 36)
        #expect(BottomBarMetrics.height(isCompactLandscape: false) == 43)
    }
}
#endif
