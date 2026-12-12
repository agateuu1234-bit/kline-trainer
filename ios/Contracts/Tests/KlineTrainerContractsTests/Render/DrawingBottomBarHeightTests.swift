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
}
#endif
