// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift
// 等高测试（1a-iii 切片1 Task1 fix）：TradeActionBar / DrawingBottomBar / ReviewControlBar 三个互斥
// swap 的底栏必须在同一固定宽度下测得同一高度——三者现在都显式钉同一个 BottomBarMetrics.height 常量，
// 所以本测试是确定性的（不再依赖任何一侧「配方相同→天然等高」的假设，那个假设已被 Catalyst 真机测量证伪）。
// 测量技术：UIHostingController + 强制 layout 后 sizeThatFits(in:)——三者的高度都被外层 `.frame(height:)`
// 钉死，无论用哪种测量技术读，结果都应与钉的常量一致，因此沿用既有测量 helper 不变。
// 只在 Catalyst 通道跑（真实 UIKit 渲染出布局）；host `swift test` 不编译本文件（无 UIKit）。
#if canImport(UIKit)
import Testing
import SwiftUI
import UIKit
@testable import KlineTrainerContracts

@Suite("三个互斥 swap 底栏等高（Catalyst 真渲染，防「切换底栏顶起图表」回归）")
struct DrawingBottomBarHeightTests {

    @MainActor
    private func measuredHeight<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let host = UIHostingController(rootView: view.frame(width: width))
        host.view.bounds = CGRect(x: 0, y: 0, width: width, height: 0)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    @MainActor
    private func tradeActionBarHeight(width: CGFloat) -> CGFloat {
        let bar = TradeActionBar(
            content: TradeActionBarContent(price: 100),
            upperPeriod: .m60,
            lowerPeriod: .daily,
            activePanel: .constant(.upper),
            buyEnabled: true,
            sellEnabled: true,
            holdLabel: "持有",
            onBuy: {}, onSell: {}, onHold: {})
        return measuredHeight(bar, width: width)
    }

    @MainActor
    private func drawingBottomBarHeight(width: CGFloat) -> CGFloat {
        let bar = DrawingBottomBar(typeRowExpanded: .constant(false),
                                   lockEnabled: false, lockIsOn: false, onToggleLock: {},
                                   deleteEnabled: false, onDelete: {},
                                   undoEnabled: false, onUndo: {},
                                   redoEnabled: false, onRedo: {})
        return measuredHeight(bar, width: width)
    }

    @MainActor
    private func reviewControlBarHeight(width: CGFloat) -> CGFloat {
        let bar = ReviewControlBar(showsJumpToEnd: true, price: 100,
                                    upperPeriod: .m60, lowerPeriod: .daily,
                                    activePanel: .constant(.upper), onAction: { _ in })
        return measuredHeight(bar, width: width)
    }

    @MainActor
    private func polylineDraftBottomBarHeight(width: CGFloat) -> CGFloat {
        let bar = PolylineDraftBottomBar(
            cancelEnabled: true,
            finishEnabled: false,
            undoEnabled: true,
            redoEnabled: false,
            onCancel: {},
            onFinish: {},
            onUndo: {},
            onRedo: {}
        )
        return measuredHeight(bar, width: width)
    }

    @Test("宽度 375pt（iPhone SE 竖屏）：正常与隐身皮肤 TradeActionBar 等高且不溢出")
    @MainActor
    func tradeActionBarPortrait_375() {
        let normalBar = TradeActionBar(
            content: TradeActionBarContent(price: 11.49, chartSkin: .normal, copySanitizationMode: .default),
            upperPeriod: .m60,
            lowerPeriod: .daily,
            activePanel: .constant(.upper),
            chartSkin: .normal,
            copySanitizationMode: .default,
            buyEnabled: true,
            sellEnabled: false,
            holdLabel: "观察",
            onBuy: {}, onSell: {}, onHold: {}
        )
        let stealthBar = TradeActionBar(
            content: TradeActionBarContent(price: 9.60, chartSkin: .biReport, copySanitizationMode: .neutralTerms),
            upperPeriod: .m60,
            lowerPeriod: .daily,
            activePanel: .constant(.upper),
            chartSkin: .biReport,
            copySanitizationMode: .neutralTerms,
            buyEnabled: true,
            sellEnabled: false,
            holdLabel: "观测",
            onBuy: {}, onSell: {}, onHold: {}
        )
        let normalSize = measuredSize(normalBar, width: 375)
        let stealthSize = measuredSize(stealthBar, width: 375)
        #expect(normalSize.width <= 375.5)
        #expect(stealthSize.width <= 375.5)
        #expect(abs(normalSize.height - BottomBarMetrics.height) <= 0.5)
        #expect(abs(stealthSize.height - BottomBarMetrics.height) <= 0.5)
    }

    @Test("宽度 390pt：四个底栏等高（≤0.5pt 容差）")
    @MainActor
    func equalHeight_390() {
        let trade = tradeActionBarHeight(width: 390)
        let drawing = drawingBottomBarHeight(width: 390)
        let review = reviewControlBarHeight(width: 390)
        let polyDraft = polylineDraftBottomBarHeight(width: 390)
        #expect(abs(trade - drawing) <= 0.5, "TradeActionBar=\(trade) DrawingBottomBar=\(drawing) @390pt")
        #expect(abs(trade - review) <= 0.5, "TradeActionBar=\(trade) ReviewControlBar=\(review) @390pt")
        #expect(abs(trade - polyDraft) <= 0.5, "TradeActionBar=\(trade) PolylineDraftBottomBar=\(polyDraft) @390pt")
    }

    @Test("宽度 430pt：四个底栏等高（≤0.5pt 容差）")
    @MainActor
    func equalHeight_430() {
        let trade = tradeActionBarHeight(width: 430)
        let drawing = drawingBottomBarHeight(width: 430)
        let review = reviewControlBarHeight(width: 430)
        let polyDraft = polylineDraftBottomBarHeight(width: 430)
        #expect(abs(trade - drawing) <= 0.5, "TradeActionBar=\(trade) DrawingBottomBar=\(drawing) @430pt")
        #expect(abs(trade - review) <= 0.5, "TradeActionBar=\(trade) ReviewControlBar=\(review) @430pt")
        #expect(abs(trade - polyDraft) <= 0.5, "TradeActionBar=\(trade) PolylineDraftBottomBar=\(polyDraft) @430pt")
    }

    @Test("横屏宽度 734pt：四个底栏等高且等于 BottomBarMetrics.height（≤0.5pt 容差）")
    @MainActor
    func equalHeight_734() {
        let trade = tradeActionBarHeight(width: 734)
        let drawing = drawingBottomBarHeight(width: 734)
        let review = reviewControlBarHeight(width: 734)
        let polyDraft = polylineDraftBottomBarHeight(width: 734)
        #expect(abs(trade - BottomBarMetrics.height) <= 0.5, "TradeActionBar=\(trade) @734pt")
        #expect(abs(trade - drawing) <= 0.5, "TradeActionBar=\(trade) DrawingBottomBar=\(drawing) @734pt")
        #expect(abs(trade - review) <= 0.5, "TradeActionBar=\(trade) ReviewControlBar=\(review) @734pt")
        #expect(abs(trade - polyDraft) <= 0.5, "TradeActionBar=\(trade) PolylineDraftBottomBar=\(polyDraft) @734pt")
    }

    @MainActor
    private func measuredSize<V: View>(_ view: V, width: CGFloat) -> CGSize {
        let host = UIHostingController(rootView: view.frame(width: width))
        host.view.bounds = CGRect(x: 0, y: 0, width: width, height: 0)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    @Test("横屏单行顶栏在 667/734/852/932 宽度下均保持 40pt 固定高且不超出容器宽度")
    @MainActor
    func compactLandscapeTopBarFitsWidthAndFixedHeight() {
        let content = TrainingTopBarContent(
            totalCapital: 123_456.78,
            initialCapital: 100_000,
            averageCost: 14.32,
            shares: 2_300,
            returnRate: 0.2345,
            positionTier: 3,
            stockName: "贵州茅台",
            stockCode: "600519"
        )
        for width in [CGFloat(667), CGFloat(734), CGFloat(852), CGFloat(932)] {
            let bar = TrainingCompactLandscapeTopBar(
                content: content,
                colorScheme: .light,
                showsDrawingShell: true,
                isDrawingActive: false,
                showsTradeButtons: true,
                isReview: false,
                showsManualRotationButton: true,
                onBack: {},
                onRotateToPortrait: {},
                onOpenPeriodSheet: {},
                onOpenIndicatorSheet: {},
                onToggleDrawing: {},
                onEndSession: {}
            )
            let size = measuredSize(bar, width: width)
            #expect(size.width <= width + 0.5, "TopBar width=\(size.width) exceeded container=\(width)")
            #expect(abs(size.height - TrainingLayoutConfiguration.compactLandscapeTopBarHeight) <= 0.5,
                    "TopBar height=\(size.height) != \(TrainingLayoutConfiguration.compactLandscapeTopBarHeight)")
        }
    }

    @Test("横屏左右手对称底栏：TradeActionBar 与 ReviewControlBar 在左右手模式下维持 36pt 等高且不溢出")
    @MainActor
    func landscapeSymmetricBottomBarsFitAndKeepFixedHeight() {
        for width in [CGFloat(667), CGFloat(734), CGFloat(852)] {
            for handedness in LandscapeHandedness.allCases {
                let tradeBar = TradeActionBar(
                    content: TradeActionBarContent(price: 123.45),
                    upperPeriod: .m60,
                    lowerPeriod: .daily,
                    activePanel: .constant(.upper),
                    paneMode: .dual,
                    buyEnabled: true,
                    sellEnabled: true,
                    holdLabel: "持有",
                    isCompactLandscape: true,
                    landscapeHandedness: handedness,
                    onToggleLandscapeHandedness: {},
                    onBuy: {},
                    onSell: {},
                    onHold: {}
                )
                let tradeSize = measuredSize(tradeBar, width: width)
                #expect(tradeSize.width <= width + 0.5, "Landscape TradeActionBar width=\(tradeSize.width) > \(width)")
                #expect(abs(tradeSize.height - BottomBarMetrics.compactLandscapeHeight) <= 0.5, "Landscape TradeActionBar height=\(tradeSize.height)")

                let reviewBar = ReviewControlBar(
                    showsJumpToEnd: true,
                    price: 123.45,
                    upperPeriod: .m60,
                    lowerPeriod: .daily,
                    activePanel: .constant(.upper),
                    paneMode: .dual,
                    isCompactLandscape: true,
                    landscapeHandedness: handedness,
                    onToggleLandscapeHandedness: {},
                    onAction: { _ in }
                )
                let reviewSize = measuredSize(reviewBar, width: width)
                #expect(reviewSize.width <= width + 0.5, "Landscape ReviewControlBar width=\(reviewSize.width) > \(width)")
                #expect(abs(reviewSize.height - BottomBarMetrics.compactLandscapeHeight) <= 0.5, "Landscape ReviewControlBar height=\(reviewSize.height)")
            }
        }
    }

    @Test("D1.6.1-1A compactLandscapeFourBottomBarsKeepExactEqualHeightWithSafeInset")
    @MainActor
    func compactLandscapeFourBottomBarsEqualHeight() {
        for width in [CGFloat(667), CGFloat(734), CGFloat(852), CGFloat(932)] {
            for safeInset in [CGFloat(0), CGFloat(12)] {
                let expectedHeight = BottomBarMetrics.compactLandscapeHeight + safeInset
                let trade = measuredHeight(
                    TradeActionBar(
                        content: TradeActionBarContent(price: 123.45),
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: .dual,
                        buyEnabled: true,
                        sellEnabled: true,
                        holdLabel: "持有",
                        isCompactLandscape: true,
                        bottomSafeInset: safeInset,
                        onBuy: {},
                        onSell: {},
                        onHold: {}
                    ),
                    width: width
                )
                let review = measuredHeight(
                    ReviewControlBar(
                        showsJumpToEnd: true,
                        price: 123.45,
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: .dual,
                        isCompactLandscape: true,
                        bottomSafeInset: safeInset,
                        onAction: { _ in }
                    ),
                    width: width
                )
                let drawing = measuredHeight(
                    DrawingBottomBar(
                        typeRowExpanded: .constant(false),
                        lockEnabled: false,
                        lockIsOn: false,
                        onToggleLock: {},
                        deleteEnabled: false,
                        onDelete: {},
                        undoEnabled: false,
                        onUndo: {},
                        redoEnabled: false,
                        onRedo: {},
                        isCompactLandscape: true,
                        bottomSafeInset: safeInset
                    ),
                    width: width
                )
                let polyDraft = measuredHeight(
                    PolylineDraftBottomBar(
                        cancelEnabled: true,
                        finishEnabled: false,
                        undoEnabled: true,
                        redoEnabled: false,
                        onCancel: {},
                        onFinish: {},
                        onUndo: {},
                        onRedo: {},
                        isCompactLandscape: true,
                        bottomSafeInset: safeInset
                    ),
                    width: width
                )
                #expect(abs(trade - expectedHeight) <= 0.5, "TradeActionBar=\(trade) != \(expectedHeight) @\(width)")
                #expect(abs(review - expectedHeight) <= 0.5, "ReviewControlBar=\(review) != \(expectedHeight) @\(width)")
                #expect(abs(drawing - expectedHeight) <= 0.5, "DrawingBottomBar=\(drawing) != \(expectedHeight) @\(width)")
                #expect(abs(polyDraft - expectedHeight) <= 0.5, "PolylineDraftBottomBar=\(polyDraft) != \(expectedHeight) @\(width)")
            }
        }
    }

    @Test("横屏紧凑画线面板：常规与文字样式宽度均收敛在 292pt 窄卡内不浪费右区")
    @MainActor
    func compactLandscapeDrawingStylePanelFitsNarrowCard() {
        let session = DrawingSession()
        session.activate(tool: .trend)
        for tool in [DrawingToolType.trend, DrawingToolType.text] {
            let panel = DrawingStylePanel(
                session: session,
                scheme: .light,
                position: .bottom,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: tool,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                isCompactLandscape: true,
                compactLandscapeWidth: DrawingStylePanelLayout.compactLandscapeTargetWidth
            )
            let size = measuredSize(panel, width: DrawingStylePanelLayout.compactLandscapeTargetWidth)
            #expect(size.width <= DrawingStylePanelLayout.compactLandscapeTargetWidth + 1.0,
                    "Compact DrawingStylePanel(\(tool)) width=\(size.width) exceeded 292pt")
            #expect(size.height > 0 && size.height <= 260,
                    "Compact DrawingStylePanel(\(tool)) height=\(size.height)")
        }
    }

    @Test("横屏紧凑下单框 TradeBoxView 在 667x375 宽度下不溢出且保持紧凑高度")
    @MainActor
    func compactLandscapeTradeBoxFitsSELandscape() {
        let view = TradeBoxView(
            action: .buy,
            price: 12.34,
            cash: 100_000,
            holding: 500,
            fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            initialQty: 1_000,
            isCompactLandscape: true,
            onConfirm: { _ in },
            onCancel: {}
        )
        let size = measuredSize(view, width: 667)
        #expect(size.width <= 667 + 0.5)
        #expect(size.height > 0 && size.height <= 180, "Compact TradeBox height=\(size.height)")
    }

    // trashButtonDisabledFollowsPredicate（PR-4，验 🗑 渲染出的 accessibilityTraits 真跟随
    // deleteEnabled）连同它专用的 traits(ofLabel:in:) helper 已删除，原因：
    // 原写法（UIHostingController + layoutIfNeeded()，不挂真 window）在 Catalyst 上真跑，
    // hostedTraits(deleteEnabled:) 恒为 nil——SwiftUI 的无障碍元素没有物化，
    // try #require(...) 前提自足断言如实失败（其余 1712 条测试全绿）。
    // 尝试把 hosting controller 挂进一个真 UIWindow 再遍历（唯一允许的补救尝试）：
    // Catalyst 上裸建 `UIWindow(frame:)` 在这个纯 SPM 测试宿主里没有 UIApplication，
    // 抛 `NSInternalInconsistencyException: NSApplication has not been created yet`，
    // **崩溃整个 xctest 进程**（比原失败更差——xcodebuild 崩溃重启后把几百条本来会过的
    // 测试错误计入 Failing tests）。两条路都不可行，遂整条删除，不留弱化断言顶替。
    @Test("D1.6.1-4A landscapeSymmetricBottomBarFitsDualAndSingleAcrossBothHandedness")
    @MainActor
    func landscapeSymmetricBottomBarFitsDualAndSingleAcrossBothHandedness_D161_4A() {
        for width in [CGFloat(667), CGFloat(734), CGFloat(852), CGFloat(932)] {
            for paneMode in [PaneDisplayMode.dual, .single(.upper)] {
                for handedness in LandscapeHandedness.allCases {
                    let tradeBar = TradeActionBar(
                        content: TradeActionBarContent(price: 1234.56),
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: paneMode,
                        buyEnabled: true,
                        sellEnabled: true,
                        holdLabel: "持有",
                        isCompactLandscape: true,
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {},
                        bottomSafeInset: 12,
                        onBuy: {},
                        onSell: {},
                        onHold: {}
                    )
                    let tradeSize = measuredSize(tradeBar, width: width)
                    #expect(tradeSize.width <= width + 0.5)
                    #expect(abs(tradeSize.height - (BottomBarMetrics.compactLandscapeHeight + 12)) <= 0.5)

                    let reviewBar = ReviewControlBar(
                        showsJumpToEnd: true,
                        price: 1234.56,
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: paneMode,
                        isCompactLandscape: true,
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {},
                        bottomSafeInset: 12,
                        onAction: { _ in }
                    )
                    let reviewSize = measuredSize(reviewBar, width: width)
                    #expect(reviewSize.width <= width + 0.5)
                    #expect(abs(reviewSize.height - (BottomBarMetrics.compactLandscapeHeight + 12)) <= 0.5)
                }
            }
        }
    }

    @Test("iPad 竖横屏底栏（含折线 4 键与左右手切换）：保持 43pt 等高且不溢出")
    @MainActor
    func padSpaciousBottomBarsKeepEqualHeightAcrossHandedness() {
        for width in [CGFloat(744), CGFloat(1024)] {
            for handedness in LandscapeHandedness.allCases {
                let tradeSize = measuredSize(
                    TradeActionBar(
                        content: TradeActionBarContent(price: 1234.56),
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: .dual,
                        buyEnabled: true,
                        sellEnabled: true,
                        holdLabel: "持有",
                        isCompactLandscape: false,
                        isSpaciousWidth: true,
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {},
                        onBuy: {},
                        onSell: {},
                        onHold: {}
                    ),
                    width: width
                )
                let reviewSize = measuredSize(
                    ReviewControlBar(
                        showsJumpToEnd: true,
                        price: 1234.56,
                        upperPeriod: .m60,
                        lowerPeriod: .daily,
                        activePanel: .constant(.upper),
                        paneMode: .dual,
                        isCompactLandscape: false,
                        isSpaciousWidth: true,
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {},
                        onAction: { _ in }
                    ),
                    width: width
                )
                let polyDraftSize = measuredSize(
                    PolylineDraftBottomBar(
                        cancelEnabled: true,
                        finishEnabled: true,
                        undoEnabled: true,
                        redoEnabled: true,
                        onCancel: {},
                        onFinish: {},
                        onUndo: {},
                        onRedo: {},
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {},
                        isCompactLandscape: false,
                        isSpaciousWidth: true
                    ),
                    width: width
                )
                for size in [tradeSize, reviewSize, polyDraftSize] {
                    #expect(size.width <= width + 0.5)
                    #expect(abs(size.height - BottomBarMetrics.height) <= 0.5)
                }
            }
        }
    }

    @MainActor
    private func renderPixels<V: View>(_ view: V, size: CGSize) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let renderer = ImageRenderer(
            content: view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, .light)
        )
        renderer.scale = 1
        let cgImage = try #require(renderer.cgImage)
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, bytes)
    }

    @Test("R3：DrawingBottomBar 在全端多宽度下零溢出、保持等高、宽屏/横屏紧凑归组且左右手对称镜像")
    @MainActor
    func drawingBottomBarHeightsOverflowAndHandednessMirroring() throws {
        let cases: [(width: CGFloat, compactLandscape: Bool, spacious: Bool)] = [
            (390, false, false),
            (430, false, false),
            (560, false, true),
            (734, true, false),
            (1024, false, true),
            (1133, false, true)
        ]

        for scenario in cases {
            for showsHideKey in [false, true] {
                for handedness in LandscapeHandedness.allCases {
                    let bar = DrawingBottomBar(
                        typeRowExpanded: .constant(true),
                        lockEnabled: true,
                        lockIsOn: false,
                        onToggleLock: {},
                        deleteEnabled: true,
                        onDelete: {},
                        undoEnabled: true,
                        onUndo: {},
                        redoEnabled: false,
                        onRedo: {},
                        showsHideKey: showsHideKey,
                        hideKeyShowsUnhide: false,
                        hideTapEnabled: showsHideKey,
                        bulkHideMenuEnabled: showsHideKey,
                        hideAllOriginalsEnabled: showsHideKey,
                        restoreAllOriginalsEnabled: false,
                        revealHiddenOriginalsEnabled: showsHideKey,
                        revealingHiddenOriginals: false,
                        settingsEnabled: true,
                        onToggleSettings: {},
                        isCompactLandscape: scenario.compactLandscape,
                        isSpaciousWidth: scenario.spacious,
                        landscapeHandedness: handedness,
                        onToggleLandscapeHandedness: {}
                    )
                    let size = measuredSize(bar, width: scenario.width)
                    let expectedHeight = BottomBarMetrics.height(isCompactLandscape: scenario.compactLandscape)
                    #expect(size.width <= scenario.width + 0.5,
                            "DrawingBottomBar width=\(size.width) > \(scenario.width) showsHideKey=\(showsHideKey)")
                    #expect(abs(size.height - expectedHeight) <= 0.5,
                            "DrawingBottomBar height=\(size.height) != \(expectedHeight) @\(scenario.width)")
                }
            }
        }

        // 1024pt 宽屏：核心控制键紧凑归组在单侧（与对侧左右手键之间保留 >=250pt 空白间距），并随左右手镜像翻转
        let spaciousWidth: CGFloat = 1024
        let spaciousHeight = BottomBarMetrics.height(isCompactLandscape: false)

        func groupSpan(handedness: LandscapeHandedness) throws -> (leftMin: Int, leftMax: Int, rightMin: Int, rightMax: Int) {
            let bar = DrawingBottomBar(
                typeRowExpanded: .constant(true),
                lockEnabled: true,
                lockIsOn: false,
                onToggleLock: {},
                deleteEnabled: true,
                onDelete: {},
                undoEnabled: true,
                onUndo: {},
                redoEnabled: true,
                onRedo: {},
                showsHideKey: false,
                settingsEnabled: true,
                onToggleSettings: {},
                isCompactLandscape: false,
                isSpaciousWidth: true,
                landscapeHandedness: handedness,
                onToggleLandscapeHandedness: {}
            )
            let img = try renderPixels(bar, size: CGSize(width: spaciousWidth, height: spaciousHeight))
            let midX = img.width / 2
            let midY = img.height / 2
            let bgOffset = (midY * img.width + midX) * 4
            let bgR = Int(img.bytes[bgOffset])
            let bgG = Int(img.bytes[bgOffset + 1])
            let bgB = Int(img.bytes[bgOffset + 2])
            let bgA = Int(img.bytes[bgOffset + 3])

            var activeCols: [Int] = []
            for x in 0..<img.width {
                var colHasInk = false
                for y in 0..<img.height {
                    let off = (y * img.width + x) * 4
                    let diff = max(
                        abs(Int(img.bytes[off]) - bgR),
                        abs(Int(img.bytes[off + 1]) - bgG),
                        abs(Int(img.bytes[off + 2]) - bgB),
                        abs(Int(img.bytes[off + 3]) - bgA)
                    )
                    if diff > 15 {
                        colHasInk = true
                        break
                    }
                }
                if colHasInk { activeCols.append(x) }
            }

            let leftCols = activeCols.filter { $0 < midX }
            let rightCols = activeCols.filter { $0 > midX }
            let leftMin = try #require(leftCols.first)
            let leftMax = try #require(leftCols.last)
            let rightMin = try #require(rightCols.first)
            let rightMax = try #require(rightCols.last)
            return (leftMin, leftMax, rightMin, rightMax)
        }

        let rightHandedSpan = try groupSpan(handedness: .rightHanded)
        let rightGap = rightHandedSpan.rightMin - rightHandedSpan.leftMax
        let rightHandedLeftWidth = rightHandedSpan.leftMax - rightHandedSpan.leftMin
        let rightHandedRightWidth = rightHandedSpan.rightMax - rightHandedSpan.rightMin
        #expect(rightGap >= 250, "右手态居中间距不足以证明控件紧凑归组：gap=\(rightGap)")
        #expect(rightHandedLeftWidth + 80 < rightHandedRightWidth,
                "右手态应左窄（切换键）右宽（聚合控制组）：left=\(rightHandedLeftWidth) right=\(rightHandedRightWidth)")

        let leftHandedSpan = try groupSpan(handedness: .leftHanded)
        let leftGap = leftHandedSpan.rightMin - leftHandedSpan.leftMax
        let leftHandedLeftWidth = leftHandedSpan.leftMax - leftHandedSpan.leftMin
        let leftHandedRightWidth = leftHandedSpan.rightMax - leftHandedSpan.rightMin
        #expect(leftGap >= 250, "左手态居中间距不足以证明控件紧凑归组：gap=\(leftGap)")
        #expect(leftHandedLeftWidth > leftHandedRightWidth + 80,
                "左手态应左宽（聚合控制组）右窄（切换键）：left=\(leftHandedLeftWidth) right=\(leftHandedRightWidth)")
    }

    @Test("R3：DrawingSettingsPopover 随 anchorLeading 在底部左侧/右侧精准对齐")
    @MainActor
    func drawingSettingsPopoverAlignsLeadingOrTrailing() throws {
        func opaqueCardBounds(anchorLeading: Bool) throws -> (minX: Int, maxX: Int) {
            let popover = DrawingSettingsPopover(
                continuousDrawingEnabled: true,
                snapEnabled: true,
                snapTargets: DrawingSnapTargets(),
                magnification: 2.0,
                previewSource: nil,
                effectiveScheme: .light,
                onSetContinuousDrawingEnabled: { _ in },
                onSetSnapEnabled: { _ in },
                onSetSnapTargets: { _ in },
                onSetMagnification: { _ in },
                onDismiss: {},
                isCompactLandscape: false,
                bottomBarTotalHeight: BottomBarMetrics.height,
                anchorLeading: anchorLeading
            )
            let img = try renderPixels(popover, size: CGSize(width: 900, height: 420))
            var opaqueCols: [Int] = []
            for x in 0..<img.width {
                for y in 0..<img.height {
                    let a = img.bytes[(y * img.width + x) * 4 + 3]
                    if a > 20 {
                        opaqueCols.append(x)
                        break
                    }
                }
            }
            return (try #require(opaqueCols.first), try #require(opaqueCols.last))
        }

        let leadingBounds = try opaqueCardBounds(anchorLeading: true)
        #expect(leadingBounds.minX <= 24 && leadingBounds.maxX < 450,
                "anchorLeading=true 时浮层应靠左对齐：\(leadingBounds)")

        let trailingBounds = try opaqueCardBounds(anchorLeading: false)
        #expect(trailingBounds.minX > 450 && trailingBounds.maxX >= 900 - 24,
                "anchorLeading=false 时浮层应靠右对齐：\(trailingBounds)")
    }

    @Test("R2-01/R2-minor：SE 375pt 下 1e306 科学记数 TradeActionBar 与 ReadOnlyUnableToForceCloseBarView 不溢出且文案正确")
    @MainActor
    func r2_seOverflowTradeActionBarAndUnableBarFit() {
        let overflowBar = TradeActionBar(
            content: TradeActionBarContent(price: 1e306),
            upperPeriod: .m60,
            lowerPeriod: .daily,
            activePanel: .constant(.upper),
            buyEnabled: false,
            sellEnabled: false,
            holdLabel: "持有",
            onBuy: {}, onSell: {}, onHold: {}
        )
        let overflowSize = measuredSize(overflowBar, width: 375)
        #expect(overflowSize.width <= 375.5)
        #expect(abs(overflowSize.height - BottomBarMetrics.height) <= 0.5)

        let unableBar = ReadOnlyUnableToForceCloseBarView(
            sharesCount: 100,
            cashBalance: 2.0,
            onBackPreserve: {},
            onDiscard: {}
        )
        #expect(ReadOnlyUnableToForceCloseBarView.backPreserveButtonTitle == "返回并保留本局")
        let unableSize = measuredSize(unableBar, width: 375)
        #expect(unableSize.width <= 375.5)
        #expect(unableSize.height > 20 && unableSize.height <= 90)
    }
}
#endif
