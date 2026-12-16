// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift
// Kline Trainer Swift Contracts — U2 训练页 SwiftUI 薄壳（Wave 2 顺位 9；Wave 3 顺位 7 扩：仓位 X/5 + 结束本局手动强平 + 交易 Toast/触觉；Wave 3 顺位 8 扩：Replay 结束分流非持久结算窗）
// Spec: kline_trainer_modules_v1.4.md §U2 L2049-2068（scenePhase 中继）
//     + kline_trainer_plan_v1.5.md §6.2（顶栏 / 双 K 线区 / 交易按钮 / 自动结束）。
//
// 决议（D1/D2/D4/D5/D9/D10/D11）：
// - D1 init 扩 (lifecycle:, onExit:, onSessionEnded:)（modules §U2 示意，outline §124 权威接线）。
// - D2 Normal/Review 不呈现 SettlementView：结束调 finalizeForSettlement → recordId? 经 onSessionEnded 上交顺位 11。
//   **Wave 3 顺位 8（D-replay-route）**：结束路由按 mode 分流（routeEndOfSession）——Replay 取非持久 in-memory
//   payload（lifecycle.replaySettlementRecord）经 onReplaySettlement 上交 AppRouter 呈现结算窗（RFC §4.5，不入账）；
//   Normal 仍走 onSessionEnded。
// - D4 自动结束检测 tick>=maxTick 且 shouldShowSettlement()（Review 抑制）；D5 didFinalize 一次性闸门。
// - D9（RFC-A 改）：点买/卖弹**数量框** TradeBoxView（active-panel overlay，非旧 5 档条/模态 PositionPicker）；按股数下单、显示==提交（.id 绑 strip 请求重置）；buyEnabled=可买≥1手(fee-aware)，失败仍走 TradeFeedback toast。D10 交易按钮仅 Normal/Replay，持有/观察随持仓切文案。
// - D11 #if canImport(UIKit)：嵌 ChartContainerView（UIViewRepresentable）故同门；host 不编译，Catalyst 编译闸门。
// - D6 手动结束按钮 + D8 仓位 X/5：**Wave 3 顺位 7 已兑现**（结束本局确认弹窗→engine.forceCloseManually→runFinalize；
//   顶栏 currentPositionTier；交易失败 Toast + 成功 .heavy 触觉，plan §6.2.4 / RFC §4.1/§4.4a/§4.4b）。
// - 延后（D7 画线面板）：顺位 4（U2-R2）。

#if canImport(UIKit)
import SwiftUI

// 1a-iii 切片1/2 Task2：类型行 overlay 命中屏蔽——三个 PreferenceKey，值均 CGRect?、defaultValue = nil
// （overlay 隐藏时无 descendant 设置 preference → 值回落 nil，codex 计划-R3-medium）。切片2 起：
// 上下两个面板都上报 frame（DrawingUpperPanelFrameKey/DrawingLowerPanelFrameKey），供 refreshShields()
// 与 overlay frame 求交、装两个面板的盾（旧 DrawingPanelFrameKey 改名为 DrawingLowerPanelFrameKey）。
struct DrawingShieldFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}
struct DrawingUpperPanelFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}
struct DrawingLowerPanelFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}
struct SingleZoomedPanelFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

/// task-8 spike：把「画线/改样式/删除即存」的两条 autosave 触发（既有 `drawingsRevision` + 本片新增
/// `defaultStyle`，D94）抽成一个具名 ViewModifier——两条一起抽，避免「两条触发分居两处」的漂移，
/// 同时供 headless `ImageRenderer` 宿主验证 `.onChange` 是否真的触发（见
/// `DrawingLayoutInvariantTests.swift:9-28` 记录的平台限制）。生产行为与拆分前逐字相同。
struct DrawingAutosaveTriggersModifier: ViewModifier {
    let engine: TrainingEngine
    let lifecycle: TrainingSessionLifecycle

    func body(content: Content) -> some View {
        content
            .onChange(of: engine.drawingsRevision) { _, _ in
                lifecycle.autosave(immediate: true)                 // §4.6：画线/改样式/删除即存（不推 tick，D9）
            }
            .onChange(of: engine.drawingSession.defaultStyle) { _, _ in
                // D94：本局默认是局内状态，与画线改动同等待遇（旁边那条是 drawingsRevision）。
                // ⚠️ 价值是**收窄崩溃窗口** —— 用户主动退出/切后台已由 scenePhase 的
                //    flushForBackground 覆盖，别把本条的作用写夸张。
                lifecycle.autosave(immediate: true)
            }
    }
}

public struct TrainingView: View {
    internal let lifecycle: TrainingSessionLifecycle
    internal let onExit: () -> Void
    internal let onSessionEnded: (Int64?) -> Void
    internal let onReplaySettlement: (TrainingRecord) -> Void
    internal let teardownHooks: TrainingTeardownHooks
    internal let isRootModalActive: Bool
    internal let deviceFamily: AppDeviceFamily

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("klineTrainer.landscapeHandedness") private var landscapeHandednessRaw: String = LandscapeHandedness.rightHanded.rawValue
    @AppStorage("klineTrainer.padPortraitStylePanelSide")
    private var padPortraitStylePanelSideRaw: String = DrawingLandscapeDockSide.trailing.rawValue
    @State private var viewportSize: CGSize = .zero
    @State private var rootSafeAreaInsets = EdgeInsets()
    @State private var windowHorizontalSafeArea: LandscapeHorizontalInsets = AppOrientationController.currentWindowHorizontalSafeAreaInsets()
    @State private var windowBottomSafeArea: CGFloat = AppOrientationController.currentWindowBottomSafeAreaInset()
    @State private var landscapeIslandEdge: LandscapeDynamicIslandEdge = AppOrientationController.currentLandscapeIslandEdge()
    @State private var didFinalize = false
    @State internal var finalizeFailed = false
    @State internal var finalizing = false      // R1-H2：in-flight 门，阻重试双击/并发 finalize Task
    @State internal var replaySettlementFailed = false  // 新需求10(A6)：replay 结算失败 → 可重试 alert
    @State private var tradeStrip: TradeStripRequest?
    @State private var typeRowExpanded = true      // 画线类型行收/展
    // 1a-iii 切片2 Task3：常驻样式面板替代长按卡片；面板上/下半区位置（Task4 已接 ⇅ 真行为——onTogglePosition
    // 在 .top/.bottom 间切换，DrawingStylePanel 据此镜像「参数/类型行」两大块顺序）。
    @State private var stylePanelPosition: DrawingStylePanelPosition = .bottom
    @State private var multiGridVerticalDock: MultiGridVerticalDockPlacement? = nil
    @State private var landscapeStylePanelSide: DrawingLandscapeDockSide = .trailing
    @State private var landscapeDualUpperPanelWidth: CGFloat? = nil
    @State private var landscapePanelsContainerWidth: CGFloat? = nil
    @State private var toast = ToastState()      // §B.1：latest-wins 调度核（host-tested）
    private struct PendingDraftPeriodSwitch {
        enum Target {
            case combo(direction: PeriodDirection, swipe: SwipeDirection?, velocityY: CGFloat)
            case singlePane(Period)
            case togglePane(PanelId)
        }
        let target: Target
        let canFinish: Bool
    }

    @State private var confirmingEnd = false
    @State private var confirmingDeleteDrawing = false      // 1b-i PR-4：🗑 的删除确认框
    @State private var confirmingDeletePolylineNode = false // P1c-6：折线节点选中时 🗑 弹三选一确认框
    @State private var pendingDraftPeriodSwitch: PendingDraftPeriodSwitch?
    @State internal var backFailed = false      // §4.7a/§4.6：返回保存失败 → alert 重试/放弃（不丢数据）
    @State internal var exitInFlight = false   // 退出路径 in-flight 门（对齐 finalizing 模式）：阻返回/放弃双击并发触发 onExit
    // Q13（codex R2-high）：安全退出**什么都没保住**时的诚实提示（既没落盘、磁盘上也没有旧存档）。
    @State internal var cannotPreserveOnExit = false
    // 「保不住」的成因决定说法与建议（Opus 对抗评审 + codex R5-medium）：三种成因的补救动作互不相同，
    // 压成一种就必然对另两种说假话。
    // ⚠️ 「清理存储空间」这条建议的性质**按目的而定**（2026-09-06 订正，见 cannotPreserveCopy）：
    //    对「找回被删掉的训练组文件」无效 —— 腾空间不会让它回来；
    //    对「让入账写得进去」**可能**有效 —— ⚠️ 不是「看到提示就说明存储满了」：`.trainingSetMissing`
    //    那支存在「写库刚刚成功、只是数据文件被淘汰」的路径（Kimi R15-low），所以文案里一律带「若」。
    //    ⛔ 本段曾写着「文件被清理 / 存档读不出来时，清理存储空间都是无效建议」，那是只按前一个
    //    目的下的结论；照旧文去改会把 `.trainingSetMissing` 支的新文案当违规改回去（Kimi R8-medium）。
    @State internal var cannotPreserveReason: TrainingSessionCoordinator.CheckpointStatus = .none
    // Q13（codex R2-medium）：弃局**没做成**时的诚实提示（清槽失败 → 会话仍在，绝不能假装已退出）。
    // ⛔ 承载**来源**而非 Bool（codex R6-high）：两个弹窗的「放弃」都会失败，丢掉来源就只能猜一个回。
    //    猜错的代价不对称 —— 把中途返回的用户送进结算弹窗，一点「重试」就把没打完的局入账。
    @State private var discardFailedFrom: DiscardFailureOrigin? = nil
    @State private var crosshairOwner: PanelId? = nil  // RFC-C：当前持十字光标的面板（跨面板互斥，同时只一个图有光标）
    @State private var crosshairSyncBridge = CrosshairSyncBridge()
    @State private var drawingTapBridge = ChartDrawingTapBridge()
    @State private var periodSwipeController = PeriodSwipeTransitionController()
    // review-redesign Task 13：复盘「结束」保存弹窗 + 专用失败态（不复用 backFailed——那会误走
    // lifecycle.back()=review no-op saveProgress，丢已 drain 的 saved）。
    @State private var confirmingEndReview = false
    internal enum ReviewEndAction { case back, save, discard }
    @State internal var reviewFailedAction: ReviewEndAction?
    @State private var drawingSettingsPresented = false
    @State private var showsIndicatorSheet = false
    @State private var showsPeriodSheet = false
    @State private var lastPadGridSyncKey: PadGridLayoutSyncKey? = nil
    @State private var showsAppearanceSheet = false
    @State private var isTradeBoxTextFieldFocused = false

    public init(lifecycle: TrainingSessionLifecycle,
                onExit: @escaping () -> Void,
                onSessionEnded: @escaping (Int64?) -> Void,
                onReplaySettlement: @escaping (TrainingRecord) -> Void,
                teardownHooks: TrainingTeardownHooks? = nil,
                isRootModalActive: Bool = false,
                deviceFamily: AppDeviceFamily = AppOrientationController.currentDeviceFamily) {
        self.lifecycle = lifecycle
        self.onExit = onExit
        self.onSessionEnded = onSessionEnded
        self.onReplaySettlement = onReplaySettlement
        self.isRootModalActive = isRootModalActive
        self.deviceFamily = deviceFamily
        self.teardownHooks = teardownHooks ?? TrainingTeardownHooks(
            beginTeardown: { UUID() },
            cancelTeardown: { _ in },
            completeExit: { _ in onExit() },
            handleSessionEnded: { id, _ in onSessionEnded(id) },
            presentReplaySettlement: { record, _ in onReplaySettlement(record) }
        )
    }

    internal var engine: TrainingEngine { lifecycle.engine }

    private var layoutConfig: TrainingLayoutConfiguration {
        TrainingLayoutConfiguration.resolve(
            containerSize: viewportSize,
            isRegularWidthAndHeight: horizontalSizeClass == .regular && verticalSizeClass == .regular,
            deviceFamily: deviceFamily
        )
    }

    private var landscapeHandedness: LandscapeHandedness {
        LandscapeHandedness(rawValue: landscapeHandednessRaw) ?? .rightHanded
    }

    private var padPortraitStylePanelSide: DrawingLandscapeDockSide {
        DrawingLandscapeDockSide(rawValue: padPortraitStylePanelSideRaw) ?? .trailing
    }

    private var effectiveSafeLeading: CGFloat {
        max(rootSafeAreaInsets.leading, windowHorizontalSafeArea.leading)
    }

    private var effectiveSafeTrailing: CGFloat {
        max(rootSafeAreaInsets.trailing, windowHorizontalSafeArea.trailing)
    }

    private var horizontalSafeLeading: CGFloat {
        layoutConfig.isCompactLandscape ? effectiveSafeLeading : 0
    }

    private var horizontalSafeTrailing: CGFloat {
        layoutConfig.isCompactLandscape ? effectiveSafeTrailing : 0
    }

    private var chartHorizontalInsets: LandscapeHorizontalInsets {
        TrainingLayoutConfiguration.chartHorizontalInsets(
            isCompactLandscape: layoutConfig.isCompactLandscape,
            safeLeading: effectiveSafeLeading,
            safeTrailing: effectiveSafeTrailing,
            islandEdge: landscapeIslandEdge
        )
    }

    private var effectiveSafeBottom: CGFloat {
        max(rootSafeAreaInsets.bottom, windowBottomSafeArea)
    }

    private var landscapeBottomSafeInset: CGFloat {
        guard layoutConfig.isCompactLandscape else { return 0 }
        return TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: effectiveSafeBottom)
    }

    private var effectiveBottomBarHeight: CGFloat {
        BottomBarMetrics.height(isCompactLandscape: layoutConfig.isCompactLandscape) + landscapeBottomSafeInset
    }

    private func refreshLandscapeIslandEdge() {
        landscapeIslandEdge = AppOrientationController.currentLandscapeIslandEdge()
        windowHorizontalSafeArea = AppOrientationController.currentWindowHorizontalSafeAreaInsets()
        windowBottomSafeArea = AppOrientationController.currentWindowBottomSafeAreaInset()
    }

    private func handleLandscapeDrawingTouch(panel: PanelId, at point: CGPoint, panelSize: CGSize) {
        let nextSide = DrawingStylePanelLayout.resolvedLandscapeDockSide(
            isCompactLandscape: layoutConfig.isCompactLandscape,
            drawingModeActive: engine.drawingSession.drawingModeActive,
            panel: panel,
            touchXInPanel: point.x,
            panelWidth: panelSize.width,
            containerWidth: landscapePanelsContainerWidth,
            paneMode: engine.paneMode,
            dualPaneAxis: layoutConfig.dualPaneAxis,
            upperPanelWidth: landscapeDualUpperPanelWidth,
            currentSide: landscapeStylePanelSide
        )
        if nextSide != landscapeStylePanelSide {
            landscapeStylePanelSide = nextSide
        }

        if engine.drawingSession.drawingModeActive,
           layoutConfig.dualPaneAxis == .vertical,
           case .multiGrid(let template) = engine.paneMode,
           let nextDock = DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
               template: template,
               sourcePanel: panel
           ) {
            if multiGridVerticalDock != nextDock {
                multiGridVerticalDock = nextDock
            }
            return
        }

        let nextPosition = DrawingStylePanelLayout.resolvedVerticalDockPosition(
            drawingModeActive: engine.drawingSession.drawingModeActive,
            touch: VerticalDockTouchContext(
                panel: panel,
                touchYInPanel: point.y,
                panelHeight: panelSize.height,
                paneMode: engine.paneMode,
                dualPaneAxis: layoutConfig.dualPaneAxis
            ),
            currentPosition: stylePanelPosition
        )
        if nextPosition != stylePanelPosition {
            stylePanelPosition = nextPosition
        }
    }
    private var activePanel: PanelId { engine.activePanel }
    private var activePanelBinding: Binding<PanelId> {
        Binding(get: { engine.activePanel }, set: { engine.setActivePanel($0) })
    }
    // D10：交易按钮组可见性用权威能力谓词 `canBuySell()`（Normal/Replay=true、Review=false），而非硬编码
    // `mode != .review`——与按钮自身 `buyEnabled/sellEnabled` 同源（二者均 guard canBuySell），杜绝谓词漂移
    // （code-review Task3 Important；同 Task1 shouldShowSettlement 范式）。
    private var showsTradeButtons: Bool { engine.flow.canBuySell() }
    // B4：复盘控件条可见性——canAdvance=true（Review）且 canBuySell=false（非交易态），两谓词合取。
    // 与 showsTradeButtons 互斥：正常/Replay 时 canBuySell=true → showsReviewControls=false；
    // Review 时 canBuySell=false + canAdvance=true → showsReviewControls=true。
    private var showsReviewControls: Bool { engine.flow.canAdvance() && !engine.flow.canBuySell() }
    // review-redesign Task 13：画线门控与交易门控解耦——复盘不可交易(showsTradeButtons==false)但仍可画线
    // （routeDrawingCommit/appendReviewDrawing 写 reviewDrawings 层，Task 10 已接线）。买卖条仍严格仅
    // showsTradeButtons（不受本谓词影响）。
    // D26/codex R22-high：原 showsDrawingTools 同时门控浮动钮与 activePanel 高亮 → 拆成两个谓词。
    // 浮动钮只在复盘（训练/replay 改用「画图」钮 + 两行底栏）。
    private var showsDrawingShell: Bool { showsTradeButtons || engine.flow.mode == .review }
    // activePanel 红框**保留原语义**（showsTradeButtons || review）——绝不可改 review-only，
    // 否则训练/replay 丢掉「当前对哪个面板下单」的唯一提示（下错面板 autosave 不可逆）。
    private var showsActivePanelHighlight: Bool { showsTradeButtons || engine.flow.mode == .review }

    /// 某 panel 当前下单周期（codex R2-high：买卖条捕获/比对用）。
    private var isExplicitPadSingleCell: Bool {
        PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: deviceFamily,
            containerSize: viewportSize,
            config: engine.sessionMultiGridConfig
        )
    }

    private func currentPeriod(of id: PanelId) -> Period {
        engine.period(of: id)
    }

    private var visiblePanelPeriods: [(panel: PanelId, period: Period)] {
        engine.paneMode.visiblePanels.map { ($0, currentPeriod(of: $0)) }
    }

    private func syncPadGridLayout(isExplicitTrigger: Bool) {
        let isCompactH = horizontalSizeClass == .compact
        let settings = lifecycle.coordinator.settings.settings
        let effectiveOrder = engine.availableSessionPeriodOrder
        let fallbackPane = settings.periodPaneConfig.defaultPaneMode

        if deviceFamily != .padOrDesktop {
            guard engine.paneMode.isMultiGrid else { return }
            let phoneContainer = (viewportSize.width > 0 && viewportSize.height > 0)
                ? viewportSize
                : CGSize(width: 390, height: 844)
            let resolved = MultiGridLayoutResolver.resolve(
                deviceFamily: deviceFamily,
                containerSize: phoneContainer,
                isCompactHorizontalSizeClass: isCompactH,
                config: engine.sessionMultiGridConfig,
                availableOrder: effectiveOrder,
                fallbackPaneMode: fallbackPane,
                anchorPeriod: currentPeriod(of: engine.activePanel),
                preferredWindowStart: engine.multiGridWindowStartIndex
            )
            engine.applyPadGridLayout(resolved)
            return
        }

        let containerSize = viewportSize
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        let syncKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: deviceFamily,
            containerSize: containerSize,
            isCompactHorizontalSizeClass: isCompactH,
            config: engine.sessionMultiGridConfig,
            availableOrder: effectiveOrder,
            fallbackPaneMode: fallbackPane
        )

        let resolved = MultiGridLayoutResolver.resolve(
            deviceFamily: deviceFamily,
            containerSize: containerSize,
            isCompactHorizontalSizeClass: isCompactH,
            config: engine.sessionMultiGridConfig,
            availableOrder: effectiveOrder,
            fallbackPaneMode: fallbackPane,
            anchorPeriod: currentPeriod(of: engine.activePanel),
            preferredWindowStart: engine.multiGridWindowStartIndex
        )

        if PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: resolved,
            currentPaneMode: engine.paneMode,
            lastSyncKey: lastPadGridSyncKey,
            currentSyncKey: syncKey,
            isExplicitTrigger: isExplicitTrigger,
            config: engine.sessionMultiGridConfig,
            isTemporarilyZoomedFromMultiGrid: engine.isTemporarilyZoomedFromMultiGrid
        ) {
            lastPadGridSyncKey = syncKey
            engine.applyPadGridLayout(resolved)
        } else {
            lastPadGridSyncKey = syncKey
        }
    }

    // P1b-1a-ii D42：画线会话是**全局**的（不属于任何面板）——按钮选中态与 toggle 都读/写唯一真相
    // `engine.drawingSession`。旧的「按 activePanel 互斥」模型（toggleDrawingExclusive）已退役。
    private var isDrawingActive: Bool {
        engine.drawingSession.drawingModeActive
    }
    // P1b-1a-iii 回归修复（HIGH，codex adversarial review，6a84fa5 引入）：样式面板「是否会出现」的判据
    // 唯一权威定义——此前同一表达式在 ChartPanelsContainer（计算属性）与本文件三个生命周期 onChange
    // （各自硬编码调用 setStylePanelVisible(true)）里存在两份互不联动的拷贝：复盘态本该算出 false
    // （showsTradeButtons==false，overlay 从不挂载），但三个 onChange 从不知道这件事，仍无条件把两面板
    // 摁进 .pending——此后没有任何 onPreferenceChange 会再触发 refreshShields() 来解开它，复盘每一次
    // tap 都被 ChartContainerView.handleDrawingTap 拒收（session.shield[k] ?? .unshielded 读到的是
    // .pending），复盘画线永久失效。收敛为单一定义：ChartPanelsContainer 与三个 onChange（见
    // syncPanelShields()）都读这一处。
    private var stylePanelWillBeVisible: Bool { showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine) }
    private func toggleDrawing() {
        // 交易边界（codex rebased-R1-high）：进/出画线**同步**作废未确认买卖框——不依赖会被 SwiftUI
        // coalesce 掉的 .onChange（drawingModeActive 若在一次 update 内 false→true→false，onChange 看不到净变化）。
        // 这是画线模式唯一的 UI 开/关入口（画图钮/退出钮/复盘浮动钮都走它）。下方 .onChange 保留作纵深。
        tradeStrip = nil
        showsPeriodSheet = false
        showsAppearanceSheet = false
        pendingDraftPeriodSwitch = nil
        _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
        // 1a-iii 切片2 Task2 Step5a（codex 计划-R9-F3/R10-F1）：每次**进入**画线，面板默认展开
        // （spec §2.1）。drawingModeActive 此刻仍是**切换前**的值，故 `!active` == 「即将进入」。
        // 退出方向不动展开态（避免与退出动画/清理抢状态）——「记住工具与样式」是另一回事（session.defaultStyle）。
        if !engine.drawingSession.drawingModeActive { typeRowExpanded = true }
        if !engine.drawingSession.drawingModeActive { clearAllCrosshairs() }
        engine.toggleDrawingMode()
    }

    // P1b-1a-iii 回归修复：三个仍可能在样式面板可见期间触发的生命周期 onChange
    // （drawingModeActive/typeRowExpanded/stylePanelPosition）唯一共用的盾更新实现——按
    // stylePanelWillBeVisible 分流：面板确实会出现 → setStylePanelVisible(true)（两面板 .pending，
    // 交给 ChartPanelsContainer.refreshShields() 按几何收敛，fail-closed）；面板根本不会出现（如复盘）
    // → clearAllShields()（absent 等价放行是正确语义——没有面板可能挡住 tap，继续摁着 .pending 只会
    // 堵死后续画线，且没有任何 onPreferenceChange 会来解开它）。真正的卸载语义（.onDisappear）不经此
    // 方法，仍无条件调 clearAllShields()。
    private func syncPortraitMultiGridDock() {
        guard layoutConfig.dualPaneAxis == .vertical,
              case .multiGrid(let template) = engine.paneMode,
              template.rows >= 2 else {
            if multiGridVerticalDock != nil {
                multiGridVerticalDock = nil
            }
            return
        }
        let isCurrentValid: Bool = {
            guard let current = multiGridVerticalDock else { return false }
            if template.rows == 2 {
                return (current.targetRow == 0 && current.edge == .bottomOfRow)
                    || (current.targetRow == 1 && current.edge == .topOfRow)
            }
            return (current.targetRow == 0 && current.edge == .bottomOfRow)
                || (current.targetRow == 1 && current.edge == .centerOfRow)
        }()
        if !isCurrentValid {
            multiGridVerticalDock = DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: activePanel
            )
        }
    }

    private func syncPanelShields() {
        syncPortraitMultiGridDock()
        if stylePanelWillBeVisible {
            if engine.paneMode.isMultiGrid {
                engine.drawingSession.setStylePanelPending(panels: engine.paneMode.visiblePanels)
            } else {
                engine.drawingSession.setStylePanelVisible(true)
            }
        } else {
            engine.drawingSession.clearAllShields()
        }
    }

    // codex/W3-review-redesign-Task10：body 原是单个巨型 modifier 链——加一条 `.onChange` 后编译器
    // "unable to type-check this expression in reasonable time"（Catalyst build-for-testing 实测超时失败）。
    // 拆成 `trainingContent`（VStack + 全部 onAppear/onChange） + `body`（alert/confirmationDialog/toast/overlay）
    // 两段各自独立类型检查，纯行为中性重构（无逻辑改动，仅表达式分割）。
    public var body: some View {
        attachDraftPeriodSwitchAlert(to: trainingContent)
        // Q13：本弹窗曾在**三件事**上与同文件紧邻的另外两个弹窗不一致，现已全部对齐：
        //   ① **缺非破坏性出口** —— 未支持数据 / 磁盘满等持续性失败下，「重试」撞同一道门必然再失败，
        //      用户手上只剩一个**会删数据**的按钮，等于被界面推向不可逆丢失；
        //   ② **破坏性按钮标成了 `.cancel`** —— iOS 因此不会把它渲染成红色，看起来像"安全的那个"；
        //   ③ **文案与行为相反** —— 原文说「进度保留至最近存档」，而「放弃」走 `discardSession()` →
        //      `pendingRepo.clearPending()`，**永久删除整局 pending**（含本可靠新版本救回的数据）。
        //   ⇒ 对齐对象：replay 的「结算失败」弹窗（非破坏性出口走 `back()`）与「保存进度失败」弹窗
        //     （破坏性按钮标 `.destructive`）。本次**不改任何行为逻辑**，只是把出口补齐、把话说实。
        .alert("结算入账失败", isPresented: $finalizeFailed) {
            Button("重试") { runFinalize() }
            // 退出本局 = **非破坏性**出口，且**不依赖正在坏掉的那条存储路**（codex R1-high）。
            // ⛔ 不用 `lifecycle.back()`：它必须 `saveProgress` **成功**才 `endSession`，而本弹窗
            //    最现实的触发原因**正是写盘失败**（磁盘满 / DB 损坏 / IO）—— 那条出口会在最需要它的
            //    时候恰好也坏掉，把用户弹进「保存进度失败」（只剩再写一次 或 破坏性弃局），
            //    等于仍然没有安全出口。
            // ⇒ 改用 `exitPreservingProgress()`：尽力落盘，**失败也照样安全退出**
            //   （`endSession` 是纯内存收尾、不写盘），磁盘上最近一次自动存档原样留存；**永不弃局**。
            Button("退出本局", role: .cancel) {
                performExitPreservingProgress()
            }
            // 放弃本局 = durable discard（fence→清 pending→关 reader→回首页，§4.7e）。
            // ⚠️ 标 `.destructive` 而非 `.cancel`：它**真的会永久删除整局 pending**，iOS 据此渲染成红色。
            // ⛔ 别为了"安全"把它改成不弃局 —— 用户确实想扔掉这一局时必须扔得干净，
            //    否则每次开 App 都会被同一个结算不了的坏局纠缠。
            Button("放弃本局", role: .destructive) {
                performDiscard { discardFailedFrom = .settlementFailure }
            }
        } message: {
            // ⚠️ 指路必须对（codex R1-medium）：正常局的 pending **不在历史记录里**（历史记录放的是
            //    已入账的 `TrainingRecord`，而本局恰恰是没入账才走到这个弹窗），它从**首页那个主按钮**
            //    回去 —— `HomeContent.swift:59` 逐字 `hasPending ? "继续训练" : "开始训练"`。
            //    ⛔ 别照抄 replay 弹窗的「历史记录」：那个绑在一条已入账记录上，语境不同。
            Text("本局结果尚未写入历史记录。可重试入账；或退出本局（保留进度，可在首页「继续训练」返回；若此刻无法写入，则保留到最近一次自动存档）；或放弃本局（本局进度将被丢弃）。")
        }
        // 新需求10(A6)：replay 结算失败（fence/payload/clear 中任一步抛）→ 保留 session+槽（可重试），
        // 用户可显式选择重试（幂等）或退出本局（codex R3-F1：lifecycle.back() durable 落终态槽，
        // 而非 onSessionEnded(nil)；fence 已置 terminating → autosave 协程死，槽仅剩旧检查点，
        // 须显式 saveProgress 把终态 durable 落槽，保障「暂存进度保留，可在历史记录返回训练」承诺）。
        // Q13（codex R2-high）：安全退出什么都没保住时的诚实提示。
        // ⚠️ 「知道了」在**下一轮 MainActor** 里把结算弹窗弹回来（与同文件既有重弹先例同时序）：
        //    在一个 alert 正被关闭的同一次刷新里置另一个 alert 的 isPresented 有被吞的风险；
        //    一旦被吞，会话还活着但 didFinalize 已置位 ⇒ maybeAutoEnd 不再触发 ⇒ 结算弹窗永远回不来。
        // ⚠️ 关掉它要把结算失败弹窗**重新弹回来** —— 否则用户回到训练页、屏幕上什么都没有，
        //    会以为刚才那一下"没反应"，比不给出口更糟。
        .alert("暂时退不出本局", isPresented: $cannotPreserveOnExit) {
            Button("知道了", role: .cancel) { Task { @MainActor in finalizeFailed = true } }
        } message: {
            // ⚠️ 三支说法必须分开（Opus 对抗评审 + codex R5-medium）：把原因写死成其中一种，
            //    另两种情形下就是假话，而且随附建议也会失效（文件已被清理 / 存档读不出来时，
            //    腾出存储空间都不会让它回来 —— 让用户白忙一场还以为自己没救回来）。
            Text(cannotPreserveCopy)
        }
        // Q13（codex R2-medium）：弃局没做成时的诚实提示（会话仍在，未离开本局）。
        .alert("放弃未完成", isPresented: Binding(
            get: { discardFailedFrom != nil },
            set: { if !$0 { discardFailedFrom = nil } }
        )) {
            Button("知道了", role: .cancel) {
                // ⚠️ 关掉它必须把**发起它的那个**弹窗弹回来（codex R6-high）。
                //    什么都不弹 → 用户回到训练页、屏幕上什么都没有，以为刚才那下没反应；
                //    一律回结算弹窗 → 中途返回的用户拿到「重试入账」按钮，而 runFinalize()
                //    不过 didFinalize / forceCloseManually() 任何一道终局门。
                let origin = discardFailedFrom
                Task { @MainActor in
                    switch origin?.alertToRestore {
                    case .settlementFailure: finalizeFailed = true
                    case .saveProgressFailure: backFailed = true
                    case nil: break
                    }
                }
            }
        } message: {
            Text("清除本局存档时出错，本局没有被放弃，你仍在这一局里。可稍后再试。")
        }
        .alert("结算失败", isPresented: $replaySettlementFailed) {
            Button("重试") { runReplaySettlement() }
            Button("退出本局", role: .cancel) {
                performBackExit { replaySettlementFailed = true }
            }
        } message: {
            Text("本局结算未能完成。可重试，或退出本局（暂存进度保留，可在历史记录返回训练）。")
        }
        .alert("保存进度失败", isPresented: $backFailed) {
            Button("重试") {
                performBackExit { backFailed = true }
            }
            Button("放弃", role: .destructive) {
                performDiscard { discardFailedFrom = .saveProgressFailure }
            }
        } message: {
            Text("当前进度未能写入存档。可重试保存，或放弃本局退出。")
        }
        .alert("结束本局训练", isPresented: $confirmingEnd) {
            Button("否", role: .cancel) {}
            Button("是", role: .destructive) { endManually() }
        } message: {
            Text("确定要提前结束本局训练并进入结算吗？")
        }
        // 1b-i PR-4（spec §1.1 #5）：删除必须确认。**几何在这里重算**（`deleteSelected` 内部调
        // `canDelete`）——弹框期间惯性/自动推进可能把线带出屏，只在点 🗑 那一刻判是时序 bug（D65 R13-F1）。
        .confirmationDialog("确定删除划线？", isPresented: $confirmingDeleteDrawing,
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
                DrawingEditRouter.deleteSelected(engine: engine)
            }
            Button("取消", role: .cancel) {}
        }
        // P1c-6（N7/N9/3A）：折线选中特定节点且锚数 > 2 时 🗑 弹三选一；否则回落上面的普通删除确认框。
        .confirmationDialog("删除选项", isPresented: $confirmingDeletePolylineNode,
                            titleVisibility: .visible) {
            Button("删除选中节点", role: .destructive) { DrawingEditRouter.deleteSelectedNode(engine: engine) }
            Button("删除整条划线", role: .destructive) { DrawingEditRouter.deleteSelected(engine: engine) }
            Button("取消", role: .cancel) {}
        }
        // review-redesign Task 13：复盘「结束」仅在有净改动时弹（ReviewEndPrompt.shouldPrompt 门控于 action 内）。
        .alert("结束复盘", isPresented: $confirmingEndReview) {
            Button("取消", role: .cancel) {}
            Button("不保存", role: .destructive) { performReviewEnd(.discard) }
            Button("保存") { performReviewEnd(.save) }
        } message: {
            Text("是否保存本次复盘记录？")
        }
        // 专用 review 失败态（不复用 backFailed）：重试调**同一个**失败的动作，放弃=丢弃工作副本退出
        // （已保存的复盘存档不受影响）。
        .alert("复盘保存失败", isPresented: Binding(
            get: { reviewFailedAction != nil },
            set: { if !$0 { reviewFailedAction = nil } })) {
            Button("重试") {
                if let action = reviewFailedAction {
                    reviewFailedAction = nil
                    performReviewEnd(action)
                }
            }
            // codex whole-branch R2（medium）：不用 `try? endReviewDiscard`——若其内部 clearWorking 抛错，
            // endSession 从未执行，会话/reader 泄漏。改用 `abandonReview`：恒收尾会话，清档失败也不阻断退出。
            Button("放弃", role: .destructive) {
                reviewFailedAction = nil
                performAbandonReview()
            }
        } message: {
            Text("复盘进度未能写入。可重试，或放弃本次复盘改动退出（已保存的复盘存档不受影响）。")
        }
        .toastOverlay(toast.message)             // §B.1 复用呈现壳（消费 ToastState.message）
    }

    private var activeChartSkin: AppChartSkin {
        lifecycle.coordinator.settings.settings.chartSkin
    }

    private var effectiveAppScheme: AppColorScheme {
        activeChartSkin.effectiveColorScheme(for: colorScheme == .dark ? .dark : .light)
    }

    private var activePreferredUIStyle: ColorScheme? {
        guard let fixed = activeChartSkin.fixedColorScheme else { return nil }
        return fixed == .dark ? .dark : .light
    }

    private var activeSkinPalette: AppPalette {
        AppPalette.palette(for: effectiveAppScheme, skin: activeChartSkin)
    }

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: activeChartSkin, mode: engine.copySanitizationMode)
    }

    /// body 前半段（拆分见 body 顶部注释）：主内容 VStack + 全部 onAppear/onChange 中继。
    private var trainingContent: some View {
        attachSecondaryObservers(to: attachAppearanceObservers(to: trainingObservedContent))
            .preferredColorScheme(activePreferredUIStyle)
    }

    private func attachAppearanceObservers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: lifecycle.coordinator.settings.settings.candleGlyphStyle) { _, newStyle in
                engine.candleGlyphStyle = newStyle
            }
            .onChange(of: lifecycle.coordinator.settings.settings.subChartBarStyle) { _, newStyle in
                engine.subChartBarStyle = newStyle
            }
            .onChange(of: lifecycle.coordinator.settings.settings.chartSkin) { _, newSkin in
                engine.chartSkin = newSkin
                periodSwipeController.chartSkin = newSkin
            }
            .onChange(of: lifecycle.coordinator.settings.settings.copySanitizationMode) { _, newMode in
                engine.copySanitizationMode = newMode
            }
            .onChange(of: lifecycle.coordinator.settings.settings.padSubChartCapacityConfig) { _, nextCapacity in
                engine.padSubChartCapacityConfig = nextCapacity
            }
    }

    private var trainingObservedContent: some View {
        trainingStackWithOverlays
        .onAppear {
            engine.candleGlyphStyle = lifecycle.coordinator.settings.settings.candleGlyphStyle
            engine.subChartBarStyle = lifecycle.coordinator.settings.settings.subChartBarStyle
            engine.copySanitizationMode = lifecycle.coordinator.settings.settings.copySanitizationMode
            engine.padSubChartCapacityConfig = lifecycle.coordinator.settings.settings.padSubChartCapacityConfig
            let initialSkin = lifecycle.coordinator.settings.settings.chartSkin
            engine.chartSkin = initialSkin
            periodSwipeController.chartSkin = initialSkin
            periodSwipeController.dualPaneAxis = layoutConfig.dualPaneAxis
            refreshLandscapeIslandEdge()
            syncPadGridLayout(isExplicitTrigger: false)
            maybeAutoEnd()                                                       // M2：resume-at-maxTick
            // review-redesign Task 13：进复盘时若 Task 6 已自动清掉损坏 saved 存档，一次性 toast 告知。
            if engine.flow.mode == .review && lifecycle.coordinator.pendingReviewCorruptToast {
                presentToast("复盘存档损坏已清除，可重新复盘保存")
                lifecycle.coordinator.clearPendingReviewCorruptToast()
            }
        }
        .onChange(of: layoutConfig.dualPaneAxis) { _, newAxis in
            periodSwipeController.dualPaneAxis = newAxis
            refreshLandscapeIslandEdge()
        }
        .onChange(of: layoutConfig.isCompactLandscape) { _, _ in
            periodSwipeController.cancelTransition()
            drawingSettingsPresented = false
            refreshLandscapeIslandEdge()
            syncPanelShields()
        }
        .onChange(of: activePanel) { _, _ in
            // RFC-B(codex R1-medium 修)：切分段钮(下单目标 panel)即清掉打开的买卖档位条——
            // 否则条内捕获的 strip.panel 会过期（条显示在旧 panel、成交也按旧 panel），
            // 切目标后再选档会对错 panel 下单（autosave 后不可逆）。切目标=取消未确认下单。
            tradeStrip = nil
            // P1b-1a-ii D42/R30-medium：**不再**取消画线。activePanel 是「下单目标面板」，
            // 与画线会话无关；切它不产生新落锚，故 drawingModeActive / activeDrawingTool /
            // pending 锚**全部原封保留**（丢 pending 只发生在「下一次落锚 tap 落在别的面板」时）。
        }
        // codex R2-high：周期也能被两指上下滑手势改（switchPeriodCombo 改 panel.period，activePanel 不变）→
        // 同样清掉打开的买卖条，防对新周期下单。与上面的执行时守卫(onPick)双保险。
        .onChange(of: engine.upperPanel.period) { _, _ in tradeStrip = nil; drawingSettingsPresented = false; lifecycle.autosave(immediate: false) }
        .onChange(of: engine.lowerPanel.period) { _, _ in tradeStrip = nil; drawingSettingsPresented = false; lifecycle.autosave(immediate: false) }
        // codex branch-R3-high / plan-R9-high（交易安全）：画线模式**任一方向切换**都作废未确认买卖框。
        // 不只清「进画线」——退出也清：否则一个跨 round-trip 幸存的陈旧 tradeStrip 会在退出后（!drawingModeActive）
        // remount，同 tick/period 下被 TradeConfirmGuard 放行成交。清 nil 恒安全（本就不该跨画线切换留着买卖框）。
        .onChange(of: engine.drawingSession.drawingModeActive) { _, _ in
            tradeStrip = nil
            drawingSettingsPresented = false
            showsIndicatorSheet = false
            showsAppearanceSheet = false
            pendingDraftPeriodSwitch = nil
            // P1b-1a-iii 回归修复：盾的收敛/清空判据统一交给 syncPanelShields()（唯一权威实现，定义处
            // 大注释详述复盘死锁的根因）——tradeStrip 清空仍保持无条件（两个方向都清，见
            // TrainingViewShellSourceGuardTests.tradeBoundary/drawingModeOnChangeStaysUnconditional）。
            syncPanelShields()
        }
        // 收起/展开类型行同样可能改变样式面板是否出现的判据，统一走 syncPanelShields()。
        .onChange(of: typeRowExpanded) { _, _ in
            syncPanelShields()
        }
        // 1a-iii 切片2 Task4：切面板上/下半区即重置所有盾——旧位置的盾若残留，那半边 K 线会变成
        // 「怎么点都画不了线」的死区（nil-preference 自动重算是第一层，本行是明确的生命周期第二层）。
        // ⭐codex 计划-R16-F1：这里绝不能用 settleWithNoShields()（测试逃生舱）。
        //   切位置正是几何尚未重新收敛的时刻——把两面板标记「已收敛」等于在最需要保护的瞬间
        //   关掉 fail-closed：新位置的面板已可见、盾还没算出来，此时的 tap 会穿透并 autosave 幽灵线。
        //   syncPanelShields() 在面板确实会出现时置两面板 .pending 并保持未收敛，直到 refreshShields()
        //   见到 overlay + 两个面板 frame 齐备才开闸；面板根本不会出现（如复盘）则直接清空，不留裸奔窗口。
        .onChange(of: stylePanelPosition) { _, _ in
            syncPanelShields()
        }
        .onChange(of: landscapeStylePanelSide) { _, _ in
            syncPanelShields()
        }
        .onChange(of: padPortraitStylePanelSideRaw) { _, _ in
            syncPanelShields()
        }
        .onChange(of: engine.drawingSession.isPolylineDraftActive) { _, _ in
            drawingSettingsPresented = false
            syncPanelShields()
        }
        .onChange(of: engine.drawingSession.isTextEditingActive) { _, _ in
            syncPanelShields()
        }
        .onChange(of: engine.tick.globalTickIndex) { _, _ in
            tradeStrip = nil                                    // codex R3-high：tick 推进(含持有/观察)即作废未确认买卖条，防按新 tick 价成交
            drawingSettingsPresented = false
            lifecycle.autosave(immediate: false)                // §4.6：tick 推进按 N 节流（review 恒 no-op，shouldPersistProgress==false）
            if engine.flow.mode == .review { lifecycle.autosaveReview(engine: engine) }   // Task 13：复盘步进即存
            maybeAutoEnd()
        }                                                       // D4/D5
    }

    private func attachSecondaryObservers<Content: View>(to content: Content) -> some View {
        content
        .onChange(of: engine.drawingSession.nodeDragOwner != nil) { _, isDragging in
            if isDragging { drawingSettingsPresented = false }
        }
        // P5：仅监听只读选中布尔合取项（而非 selectedLayer/selectedDrawingID），防止 stylePanelVisible 保持 true→true 时
        // 误调 syncPanelShields() 把两面板重新锁死在 .pending（画完线自动选中或切工具清选中时 ChartPanelsContainer 不重跑 .task(id:)）。
        .onChange(of: DrawingEditRouter.isReadOnlySelection(engine: engine)) { _, _ in
            syncPanelShields()
        }
        .onChange(of: multiGridVerticalDock) { _, _ in
            syncPanelShields()
        }
        .onChange(of: engine.paneMode) { _, _ in
            syncPortraitMultiGridDock()
            tradeStrip = nil
            drawingSettingsPresented = false
            clearAllCrosshairs()
            lifecycle.autosave(immediate: true)
        }
        .onChange(of: engine.periodStateRevision) { _, _ in
            tradeStrip = nil
            drawingSettingsPresented = false
            clearAllCrosshairs()
            lifecycle.autosave(immediate: false)
        }
        .onChange(of: viewportSize) { _, _ in
            refreshLandscapeIslandEdge()
            syncPadGridLayout(isExplicitTrigger: false)
        }
        .onChange(of: horizontalSizeClass) { _, _ in
            syncPadGridLayout(isExplicitTrigger: false)
        }
        .onChange(of: engine.sessionMultiGridConfig) { _, _ in
            syncPadGridLayout(isExplicitTrigger: false)
        }
        .onChange(of: engine.sessionPeriodOrder) { _, _ in
            syncPadGridLayout(isExplicitTrigger: false)
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(newPhase)
        }
        .modifier(DrawingAutosaveTriggersModifier(engine: engine, lifecycle: lifecycle))
        .onChange(of: engine.reviewDrawingsRevision) { _, _ in
            // P5：覆盖 reviewDrawings 新增/编辑/删除 与 hiddenOriginalIds 隐藏/恢复（全显/全隐 UI 覆盖不改它）。
            lifecycle.autosaveReview(engine: engine)
        }
        .onChange(of: lifecycle.coordinator.autosaveErrorGeneration) { _, _ in
            // §B.2 + codex-13a-F1：观察失败**计数**（非错误值）——每次失败都递增 → 重复同一错误也 surface，
            // 持久故障（如磁盘满每 tick 失败）保持可见，非首条 toast 过期即静默。非阻塞、不 teardown
            // （与 finalize 失败 blocking alert 区分）。shouldShowToast 过滤 .internalError 等。
            if let e = lifecycle.coordinator.autosaveBannerError, e.shouldShowToast {
                presentToast(e.userMessage)
            }
        }
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            refreshLandscapeIslandEdge()
            DispatchQueue.main.async {
                refreshLandscapeIslandEdge()
            }
        }
        #endif
        // 1a-iii 切片2 Task2：view 消失（导航退出）也显式清盾——三重防御的第三处（几何未齐 fail-closed +
        // 两个 onChange + 本处），生命周期上不留残留 shield 死区。
        .onDisappear {
            clearAllCrosshairs()
            pendingDraftPeriodSwitch = nil
            engine.drawingSession.setDraftSwitchAlertShieldActive(false)
            periodSwipeController.cancelTransition()
            engine.drawingSession.clearAllShields()
            engine.drawingSession.clearTextInputShields()
        }
    }

    private var trainingStackWithOverlays: some View {
        Color.clear
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                viewportSize = newSize
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .background {
                Color.clear
                    .onGeometryChange(for: EdgeInsets.self) { proxy in
                        proxy.safeAreaInsets
                    } action: { newInsets in
                        rootSafeAreaInsets = newInsets
                    }
                    .ignoresSafeArea(.container, edges: .horizontal)
                    .allowsHitTesting(false)
            }
            .overlay {
                VStack(spacing: 0) {
                    topBar
                    chartPanels
                    bottomBarContent
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])
                .overlay(alignment: .bottomTrailing) { drawingSettingsOverlay }
            }
        .toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)
        .statusBarHidden(layoutConfig.isCompactLandscape)
        .background((activeChartSkin.usesOpaqueCanvasBackground ? activeSkinPalette.background.swiftUIColor : Color.clear).ignoresSafeArea())
        .background(
            TrainingKeyboardShortcutBridge(
                context: keyboardShortcutContext,
                onAction: handleKeyboardShortcutAction
            )
        )
        .sheet(isPresented: $showsIndicatorSheet) {
            TrainingIndicatorQuickSheet(settings: lifecycle.coordinator.settings, engine: engine)
        }
        .sheet(isPresented: $showsPeriodSheet) {
            TrainingPeriodQuickSheet(
                engine: engine,
                globalConfig: lifecycle.coordinator.settings.settings.periodPaneConfig,
                globalMultiGridConfig: lifecycle.coordinator.settings.settings.multiGridLayoutConfig,
                chartSkin: activeChartSkin,
                settings: lifecycle.coordinator.settings,
                onFlushAutosave: { lifecycle.autosave(immediate: true) },
                onMultiGridConfigChanged: { _ in syncPadGridLayout(isExplicitTrigger: true) }
            )
        }
        .sheet(isPresented: $showsAppearanceSheet) {
            TrainingAppearanceQuickSheet(settings: lifecycle.coordinator.settings)
        }
    }

    @ViewBuilder
    private var bottomBarContent: some View {
        if showsDrawingShell && isDrawingActive {
                if DrawingEditRouter.isPolylineDraftBarActive(engine: engine) {
                    PolylineDraftBottomBar(
                        cancelEnabled: DrawingEditRouter.canCancelPolylineDraft(engine: engine),
                        finishEnabled: DrawingEditRouter.canFinishPolylineDraft(engine: engine),
                        undoEnabled: DrawingEditRouter.canUndoPolylineAnchor(engine: engine),
                        redoEnabled: DrawingEditRouter.canRedoPolylineAnchor(engine: engine),
                        onCancel: { DrawingEditRouter.cancelPolylineDraft(engine: engine) },
                        onFinish: { DrawingEditRouter.finishPolylineDraft(engine: engine) },
                        onUndo: { DrawingEditRouter.undoPolylineAnchor(engine: engine) },
                        onRedo: { DrawingEditRouter.redoPolylineAnchor(engine: engine) },
                        landscapeHandedness: landscapeHandedness,
                        onToggleLandscapeHandedness: toggleLandscapeHandedness,
                        horizontalSafeLeading: horizontalSafeLeading,
                        horizontalSafeTrailing: horizontalSafeTrailing,
                        isCompactLandscape: layoutConfig.isCompactLandscape,
                        isSpaciousWidth: layoutConfig.isSpaciousBottomBar,
                        bottomSafeInset: landscapeBottomSafeInset
                    )
                } else {
                    DrawingBottomBar(
                        typeRowExpanded: drawingTypeRowExpandedBinding,
                        typeEnabled: DrawingEditRouter.typeButtonEnabled(engine: engine),
                        lockEnabled: DrawingEditRouter.lockButtonEnabled(engine: engine),
                        lockIsOn: DrawingEditRouter.lockIsOn(engine: engine),
                        onToggleLock: { commitDrawingBarAction { DrawingEditRouter.toggleLockSelected(engine: engine) } },
                        deleteEnabled: DrawingEditRouter.deleteButtonEnabled(engine: engine),
                        onDelete: {
                            if DrawingEditRouter.shouldOfferSingleNodeDelete(engine: engine) {
                                confirmingDeletePolylineNode = true
                            } else {
                                confirmingDeleteDrawing = true
                            }
                        },
                        undoEnabled: DrawingEditRouter.undoButtonEnabled(engine: engine),
                        onUndo: { commitDrawingBarAction { DrawingEditRouter.undo(engine: engine) } },
                        redoEnabled: DrawingEditRouter.redoButtonEnabled(engine: engine),
                        onRedo: { commitDrawingBarAction { DrawingEditRouter.redo(engine: engine) } },
                        showsHideKey: engine.flow.mode == .review,
                        hideKeyShowsUnhide: DrawingEditRouter.hideButtonShowsUnhide(engine: engine),
                        hideTapEnabled: DrawingEditRouter.hideButtonEnabled(engine: engine),
                        bulkHideMenuEnabled: DrawingEditRouter.bulkHideMenuEnabled(engine: engine),
                        hideAllOriginalsEnabled: DrawingEditRouter.hideAllOriginalsEnabled(engine: engine),
                        restoreAllOriginalsEnabled: DrawingEditRouter.restoreAllOriginalsEnabled(engine: engine),
                        revealHiddenOriginalsEnabled: DrawingEditRouter.revealHiddenOriginalsEnabled(engine: engine),
                        revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals,
                        onToggleHide: { commitDrawingBarAction { DrawingEditRouter.toggleHideSelectedOriginal(engine: engine) } },
                        onHideAllOriginals: { commitDrawingBarAction { DrawingEditRouter.hideAllReviewOriginals(engine: engine) } },
                        onRestoreAllOriginals: { commitDrawingBarAction { DrawingEditRouter.restoreAllReviewOriginals(engine: engine) } },
                        onSetRevealingHiddenOriginals: { revealing in
                            drawingSettingsPresented = false
                            DrawingEditRouter.setRevealingHiddenOriginals(revealing, engine: engine)
                        },
                        settingsEnabled: DrawingEditRouter.drawingSettingsEnabled(engine: engine),
                        onToggleSettings: {
                            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
                            drawingSettingsPresented.toggle()
                        },
                        horizontalSafeLeading: horizontalSafeLeading,
                        horizontalSafeTrailing: horizontalSafeTrailing,
                        isCompactLandscape: layoutConfig.isCompactLandscape,
                        isSpaciousWidth: layoutConfig.isSpaciousBottomBar,
                        bottomSafeInset: landscapeBottomSafeInset,
                        landscapeHandedness: landscapeHandedness,
                        onToggleLandscapeHandedness: toggleLandscapeHandedness
                    )
                }
            } else if showsTradeButtons {
                TradeActionBar(
                    content: TradeActionBarContent(
                        price: engine.currentPrice,
                        chartSkin: activeChartSkin,
                        copySanitizationMode: engine.copySanitizationMode
                    ),
                    upperPeriod: engine.upperPanel.period,
                    lowerPeriod: engine.lowerPanel.period,
                    activePanel: activePanelBinding,
                    paneMode: engine.paneMode,
                    visiblePanelPeriods: visiblePanelPeriods,
                    chartSkin: activeChartSkin,
                    copySanitizationMode: engine.copySanitizationMode,
                    buyEnabled: engine.buyEnabled,
                    sellEnabled: engine.sellEnabled,
                    holdLabel: sanitizer.primaryAdvanceTitle(hasPosition: engine.position.shares > 0),
                    isCompactLandscape: layoutConfig.isCompactLandscape,
                    isSpaciousWidth: layoutConfig.isSpaciousBottomBar,
                    padActionButtonWidth: layoutConfig.padTradeActionButtonWidth,
                    landscapeHandedness: landscapeHandedness,
                    onToggleLandscapeHandedness: toggleLandscapeHandedness,
                    horizontalSafeLeading: horizontalSafeLeading,
                    horizontalSafeTrailing: horizontalSafeTrailing,
                    bottomSafeInset: landscapeBottomSafeInset,
                    onBuy:  { tradeStrip = TradeStripRequest(panel: activePanel, action: .buy, period: currentPeriod(of: activePanel), tick: engine.tick.globalTickIndex) },
                    onSell: { tradeStrip = TradeStripRequest(panel: activePanel, action: .sell, period: currentPeriod(of: activePanel), tick: engine.tick.globalTickIndex) },
                    onHold: { engine.holdOrObserve(panel: activePanel) })
            } else if showsReviewControls {
                reviewControlBarView
            }
    }

    @ViewBuilder
    private var drawingSettingsOverlay: some View {
        if drawingSettingsPresented,
           showsDrawingShell,
           isDrawingActive,
           !DrawingEditRouter.isPolylineDraftBarActive(engine: engine) {
                DrawingSettingsPopover(
                    continuousDrawingEnabled: engine.drawingSession.continuousDrawingEnabled,
                    snapEnabled: engine.drawingSession.snapEnabled,
                    snapTargets: engine.drawingSession.snapTargets,
                    magnification: engine.drawingSession.loupeMagnification,
                    previewSource: engine.drawingSession.previewSource(for: activePanel),
                    effectiveScheme: effectiveAppScheme,
                    chartSkin: activeChartSkin,
                    copySanitizationMode: engine.copySanitizationMode,
                    onSetContinuousDrawingEnabled: { DrawingEditRouter.setContinuousDrawingEnabled($0, engine: engine) },
                    onSetSnapEnabled: { DrawingEditRouter.setSnapEnabled($0, engine: engine) },
                    onSetSnapTargets: { DrawingEditRouter.setSnapTargets($0, engine: engine) },
                    onSetMagnification: { DrawingEditRouter.setLoupeMagnification($0, engine: engine) },
                    onDismiss: { drawingSettingsPresented = false },
                    isCompactLandscape: layoutConfig.isCompactLandscape,
                    bottomBarTotalHeight: effectiveBottomBarHeight,
                    anchorLeading: (layoutConfig.isCompactLandscape || layoutConfig.isSpaciousBottomBar)
                        && landscapeHandedness == .leftHanded
                )
        }
    }

    private var drawingTypeRowExpandedBinding: Binding<Bool> {
        Binding(
            get: { typeRowExpanded },
            set: { newValue in
                commitDrawingBarAction { typeRowExpanded = newValue }
            }
        )
    }

    private func commitDrawingBarAction(_ action: () -> Void) {
        _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
        drawingSettingsPresented = false
        action()
    }

    private func toggleLandscapeHandedness() {
        landscapeHandednessRaw = landscapeHandedness.toggled.rawValue
    }

    private var reviewControlBarView: some View {
        // B4：复盘控件条——仅 Review 可步进态显示（canAdvance && !canBuySell）。
        // Task 8：训练底栏样式重设计——[上图|下图]分段器选中面板即「下一根」步进的目标面板。
        ReviewControlBar(showsJumpToEnd: engine.flow.canJumpToEnd(),
                         price: engine.currentPrice,
                         upperPeriod: engine.upperPanel.period,
                         lowerPeriod: engine.lowerPanel.period,
                         activePanel: activePanelBinding,
                         paneMode: engine.paneMode,
                         visiblePanelPeriods: visiblePanelPeriods,
                         chartSkin: activeChartSkin,
                         copySanitizationMode: engine.copySanitizationMode,
                         isCompactLandscape: layoutConfig.isCompactLandscape,
                         isSpaciousWidth: layoutConfig.isSpaciousBottomBar,
                         landscapeHandedness: landscapeHandedness,
                         onToggleLandscapeHandedness: toggleLandscapeHandedness,
                         horizontalSafeLeading: horizontalSafeLeading,
                         horizontalSafeTrailing: horizontalSafeTrailing,
                         bottomSafeInset: landscapeBottomSafeInset) { action in
            switch action {
            case .step:      engine.stepReviewForward(panel: activePanel)   // 逐根步进（Task 4 panel 重载）
            case .jumpToEnd: engine.jumpToEnd()            // 快进到结尾（B2）
            }
        }
    }

    private var topBar: some View {
        let rec = lifecycle.activeRecord
        // Task 9：review 顶栏读 ReviewLedger 截至当前 tick 的运行值（替换 #136 R4「隐藏最终成绩」行为——
        // 复盘现在全程显示运行 P&L，非结局才揭示）。ops fold 已由 Task 6 入口校验保证干净，
        // 逐帧 try? 仅保编译期非 throw，永不触发 nil 兜底。normal/replay 仍直接用 engine 派生值。
        let isReview = engine.flow.mode == .review
        let ledger: ReviewLedgerState? = isReview
            ? (try? ReviewLedger.state(atTick: engine.tick.globalTickIndex, ops: engine.tradeOperations,
                                       initialCapital: engine.initialCapital,
                                       markPriceAtTick: { engine.markPrice(atTick: $0) }))
            : nil
        let bar = TrainingTopBarContent(
            totalCapital: ledger?.totalCapital ?? engine.currentTotalCapital,
            initialCapital: engine.initialCapital,
            averageCost: ledger?.averageCost ?? engine.position.averageCost,
            shares: ledger?.shares ?? engine.position.shares,
            returnRate: ledger?.returnRate ?? engine.returnRate,
            positionTier: ledger?.positionTier ?? engine.currentPositionTier,
            stockName: rec?.stockName, stockCode: rec?.stockCode,
            chartSkin: activeChartSkin,
            copySanitizationMode: engine.copySanitizationMode)
        return Group {
            if layoutConfig.isCompactLandscape {
                TrainingCompactLandscapeTopBar(
                    content: bar,
                    colorScheme: colorScheme,
                    chartSkin: activeChartSkin,
                    copySanitizationMode: engine.copySanitizationMode,
                    showsDrawingShell: showsDrawingShell,
                    isDrawingActive: isDrawingActive,
                    showsTradeButtons: showsTradeButtons,
                    isReview: isReview,
                    showsManualRotationButton: layoutConfig.showsManualRotationButton,
                    horizontalSafeLeading: horizontalSafeLeading,
                    horizontalSafeTrailing: horizontalSafeTrailing,
                    onBack: { handleTopBarBack(isReview: isReview) },
                    onRotateToPortrait: {
                        AppOrientationController.shared.toggleManualOrientation(isCurrentlyLandscape: true)
                    },
                    onOpenPeriodSheet: openPeriodSheet,
                    onOpenIndicatorSheet: openIndicatorSheet,
                    onOpenAppearanceSheet: openAppearanceSheet,
                    onToggleDrawing: { toggleDrawing() },
                    onEndSession: { handleTopBarEnd(isReview: isReview) }
                )
            } else if layoutConfig.isWideTopBar {
                wideTopBar(bar: bar, isReview: isReview)
            } else {
                portraitTopBar(bar: bar, isReview: isReview)
            }
        }
        .overlay(alignment: .bottom) { topBarDrawingEdgeOverlay }
    }

    private func handleTopBarBack(isReview: Bool) {
        if isReview { performReviewEnd(.back); return }
        performBackExit { backFailed = true }
    }

    private func openPeriodSheet() {
        tradeStrip = nil
        drawingSettingsPresented = false
        showsIndicatorSheet = false
        showsAppearanceSheet = false
        showsPeriodSheet = true
    }

    private func openIndicatorSheet() {
        tradeStrip = nil
        drawingSettingsPresented = false
        showsPeriodSheet = false
        showsAppearanceSheet = false
        showsIndicatorSheet = true
    }

    private func openAppearanceSheet() {
        tradeStrip = nil
        drawingSettingsPresented = false
        showsPeriodSheet = false
        showsIndicatorSheet = false
        showsAppearanceSheet = true
    }

    private func handleTopBarEnd(isReview: Bool) {
        if showsTradeButtons {
            confirmingEnd = true
        } else if isReview {
            if ReviewEndPrompt.shouldPrompt(netChanged: lifecycle.reviewNetChanged()) {
                confirmingEndReview = true
            } else {
                performReviewEnd(.discard)
            }
        }
    }

    private func portraitTopBar(bar: TrainingTopBarContent, isReview: Bool) -> some View {
        let isPadTopBar = layoutConfig.formFactor == .largeTabletOrDesktop
        return VStack(spacing: 6) {
            HStack(spacing: isPadTopBar ? 10 : 6) {
                Button("返回") {
                    handleTopBarBack(isReview: isReview)
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                if layoutConfig.showsManualRotationButton {
                    topBarManualRotationButton
                }
                Text(bar.stockNameDisplay)
                    .font(isPadTopBar ? .subheadline.weight(.medium) : .callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(isPadTopBar ? 0.85 : 0.75)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if !isDrawingActive {
                    topBarIconButton(systemName: "clock", label: sanitizer.topBarPeriodAccessibilityLabel, isPad: isPadTopBar, action: openPeriodSheet)
                        .accessibilityIdentifier("trainingPeriodButton")
                    if !isPadTopBar { Spacer().frame(width: 4) }
                    topBarIconButton(systemName: "chart.xyaxis.line", label: "指标", isPad: isPadTopBar, action: openIndicatorSheet)
                        .accessibilityIdentifier("trainingIndicatorButton")
                    if !isPadTopBar { Spacer().frame(width: 4) }
                    topBarIconButton(systemName: "paintpalette", label: sanitizer.appearanceButtonAccessibilityLabel, isPad: isPadTopBar, action: openAppearanceSheet)
                        .accessibilityIdentifier("trainingAppearanceButton")
                    if !isPadTopBar { Spacer().frame(width: showsDrawingShell ? 6 : 12) }
                }
                if showsDrawingShell && !isDrawingActive {
                    topBarIconButton(systemName: "pencil.tip.crop.circle", label: "画图", isPad: isPadTopBar, action: toggleDrawing)
                    Spacer().frame(width: isPadTopBar ? 8 : 16)
                }
                topBarEndOrExitControl(isReview: isReview, isPad: isPadTopBar)
            }
            // 方案A 横向均匀分布：每格 worst-case 定宽（留够极限值）+ 格间等距 Spacer 把剩余空间均匀摊到间隙；
            // 浮动盈亏不再独吞剩余（定宽 92），自适应屏宽（宽屏间隙等比增大）。Σ定宽320+min间隙 ≤ 375pt 内容宽。
            HStack(alignment: .top, spacing: 0) {
                metricCell(sanitizer.topBarTotalCapitalLabel, bar.totalCapital, width: 80)
                Spacer(minLength: 4)
                metricCell(sanitizer.topBarAverageCostLabel, bar.holdingCostPerShare, width: 56)
                Spacer(minLength: 4)
                metricCell(sanitizer.topBarSharesLabel, bar.sharesText, width: 64)
                Spacer(minLength: 4)
                metricCell(sanitizer.topBarPositionLabel, bar.positionShort, width: 28)
                Spacer(minLength: 4)
                pnlCell(amount: bar.sessionPnLAmount, percent: bar.sessionPnLPercent, sign: bar.sessionPnLSign)
            }
        }
        .padding(.horizontal, isPadTopBar ? 16 : 12)
        .padding(.vertical, 7)
    }

    private func wideTopBar(bar: TrainingTopBarContent, isReview: Bool) -> some View {
        let isPadTopBar = layoutConfig.formFactor == .largeTabletOrDesktop
        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Button("返回") {
                    handleTopBarBack(isReview: isReview)
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                if layoutConfig.showsManualRotationButton {
                    topBarManualRotationButton
                }
                Text(bar.stockNameDisplay)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(alignment: .top, spacing: 12) {
                metricCell(sanitizer.topBarTotalCapitalLabel, bar.totalCapital, width: 80)
                metricCell(sanitizer.topBarAverageCostLabel, bar.holdingCostPerShare, width: 60)
                metricCell(sanitizer.topBarSharesLabel, bar.sharesText, width: 64)
                metricCell(sanitizer.topBarPositionLabel, bar.positionShort, width: 32)
                pnlCell(amount: bar.sessionPnLAmount, percent: bar.sessionPnLPercent, sign: bar.sessionPnLSign)
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                if !isDrawingActive {
                    topBarIconButton(systemName: "clock", label: sanitizer.topBarPeriodAccessibilityLabel, isPad: isPadTopBar, action: openPeriodSheet)
                        .accessibilityIdentifier("trainingPeriodButton")
                    topBarIconButton(systemName: "chart.xyaxis.line", label: "指标", isPad: isPadTopBar, action: openIndicatorSheet)
                        .accessibilityIdentifier("trainingIndicatorButton")
                    topBarIconButton(systemName: "paintpalette", label: sanitizer.appearanceButtonAccessibilityLabel, isPad: isPadTopBar, action: openAppearanceSheet)
                        .accessibilityIdentifier("trainingAppearanceButton")
                }
                if showsDrawingShell && !isDrawingActive {
                    topBarIconButton(systemName: "pencil.tip.crop.circle", label: "画图", isPad: isPadTopBar, action: toggleDrawing)
                }
                topBarEndOrExitControl(isReview: isReview, isPad: isPadTopBar)
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var topBarManualRotationButton: some View {
        let isCurrentlyLandscape = layoutConfig.orientation == .landscape
        return Button(isCurrentlyLandscape ? "↩ 竖屏" : "↻ 横屏") {
            AppOrientationController.shared.toggleManualOrientation(isCurrentlyLandscape: isCurrentlyLandscape)
        }
        .font(.caption.weight(.medium))
        .buttonStyle(.bordered)
        .controlSize(layoutConfig.formFactor == .largeTabletOrDesktop ? .small : .mini)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(isCurrentlyLandscape ? "切换竖屏" : "切换横屏")
        .accessibilityIdentifier("trainingOrientationToggleButton")
    }

    @ViewBuilder
    private func topBarIconButton(
        systemName: String,
        label: String,
        isPad: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: isPad ? 20 : 16, weight: .medium))
                .frame(width: isPad ? 38 : 26, height: isPad ? 34 : 26)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func topBarEndOrExitControl(isReview: Bool, isPad: Bool) -> some View {
        let endTint: Color = activeChartSkin == .normal
            ? .red
            : activeSkinPalette.skinTokens.chrome.destructiveActionTint.swiftUIColor
        if showsDrawingShell && isDrawingActive {
            topBarHorizontalAction("退出", tint: nil, accessibility: "退出画线", isPad: isPad, action: { toggleDrawing() })
        } else if showsTradeButtons {
            topBarHorizontalAction("结束", tint: endTint, accessibility: sanitizer.topBarEndTrainingAccessibilityLabel, isPad: isPad, action: { confirmingEnd = true })
        } else if isReview {
            // Task 13：复盘「结束」——有净改动才弹保存确认，无改动直接丢弃退出。
            topBarHorizontalAction("结束", tint: endTint, accessibility: sanitizer.topBarEndReviewAccessibilityLabel, isPad: isPad, action: { handleTopBarEnd(isReview: true) })
        } else {
            Color.clear.frame(width: 36, height: 1)
        }
    }

    @ViewBuilder
    private func topBarHorizontalAction(
        _ title: String,
        tint: Color?,
        accessibility: String,
        isPad: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isPad {
            Button(action: action) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(tint)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(accessibility)
        } else {
            Button(title, action: action)
                .font(.callout)
                .tint(tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel(accessibility)
        }
    }

    @ViewBuilder
    private var topBarDrawingEdgeOverlay: some View {
        if isDrawingActive && engine.paneMode == .dual {
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        guard let routed = DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
                            fromTopBarLocation: location,
                            barWidth: geo.size.width,
                            dualAxis: layoutConfig.dualPaneAxis,
                            dividerThickness: 1
                        ) else { return }
                        drawingTapBridge.forwardTap(to: routed.panel, point: routed.point)
                    }
            }
            .frame(height: DrawingEdgeTapPolicy.topEdgeSlop)
        }
    }

    private static let metricRowH: CGFloat = 44   // 顶栏指标行固定高（容标签+浮动盈亏两行）；有界=不与图表抢空间

    /// 单值指标格：标签顶部齐头 + 数值在固定行高内上下居中；各格同 metricRowH → 等高、标签齐平。
    private func metricCell(_ label: String, _ value: String, width: CGFloat?) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value).font(.system(size: 12).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: Self.metricRowH, alignment: .top)   // 固定有界高，label 顶 / value 居中
    }

    /// 浮动盈亏格（弹性末格）：标签顶 + 金额一行 / 百分比一行；盈红亏绿平中性（红涨绿跌）。同 metricRowH 固定高。
    private func pnlCell(amount: String, percent: String, sign: Int) -> some View {
        let palette = UIChartPalette.palette(for: effectiveAppScheme, skin: activeChartSkin)
        let color: Color = sign > 0 ? Color(uiColor: palette.profitRed) : (sign < 0 ? Color(uiColor: palette.lossGreen) : .secondary)
        // 方案A：定宽 92 留够 worst-case「+¥12,345,678」（不再 maxWidth:.infinity 吃光剩余）。
        // minimumScaleFactor 0.5 = 任意窄屏安全网（受支持设备 375pt+ 满刻度即放得下、永不触发缩放，codex r4）。
        return VStack(spacing: 1) {
            Text(sanitizer.topBarSessionPnLLabel).font(.system(size: 9)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(amount).font(.system(size: 12).weight(.semibold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.5)
            Text(percent).font(.system(size: 11).weight(.semibold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.5)
            Spacer(minLength: 0)
        }
        .frame(width: 92, height: Self.metricRowH, alignment: .top)
    }

    /// 1a-iii 切片1 Task2：上下两个图表面板容器 + 类型行 overlay（不占 VStack 高度）。
    /// codex 计划-R2-high：overlay 必须挂在「仅上下 K 线面板」的容器、**不是**整个 `trainingContent`
    /// （否则 `.bottom` 对齐到含底栏的整栈底、盖住 DrawingBottomBar、遮住①类型键）。
    /// Task3：正文抽成 `ChartPanelsContainer`——hosted 布局不变量测试直接渲染这个**同一份**容器测本体
    /// frame 三态不变（抽共享、不复制，见 Render/DrawingLayoutInvariantTests.swift）。
    private var chartPanels: some View {
        ChartPanelsContainer(engine: engine, stylePanelVisible: stylePanelWillBeVisible,
                             scheme: effectiveAppScheme,
                             chartSkin: activeChartSkin,
                             stylePanelPosition: stylePanelPosition,
                             // D86：派生值**每次求值现算**（`panelStyle` 内部按 `session.mode` 分流：
                             // 画线态恒取本局默认；选择态有选中取那条线、无选中取默认）。
                             style: DrawingEditRouter.panelStyle(engine: engine),
                             styleEnabled: DrawingEditRouter.styleControlsEnabled(engine: engine),
                             toolType: DrawingEditRouter.panelToolType(engine: engine),
                             textStyle: DrawingEditRouter.panelTextStyle(engine: engine),
                             onStyleChange: { mutate in
                                 // D86：显示 / 置灰 / 写入三件事**统一按 `session.mode` 分流**，
                                 // UI 层**不得再自己判**。这里原先那个
                                 // `if selectedDrawingID != nil { … } else { … }` 是**第二份判据**，
                                 // 早晚与 `panelStyle` / `styleControlsEnabled` 漂移 → 必须删掉（spec §6.2）。
                                 // codex 整支 R3 的纪律不变：只转发**变更意图**（mutation 闭包），
                                 // 「现取当前真值 + 合并」交给 DrawingEditRouter，不许在这里先读一份快照。
                                 DrawingEditRouter.applyPanelStyleMutation(mutate, engine: engine)
                             },
                             onTextStyleChange: { mutate in
                                 DrawingEditRouter.applyPanelTextStyleMutation(mutate, engine: engine)
                             },
                             onSelectTool: { tool in DrawingEditRouter.selectOrToggleTool(tool, engine: engine) },
                             onTogglePosition: {
                                 if layoutConfig.isCompactLandscape || layoutConfig.dualPaneAxis == .horizontal {
                                     landscapeStylePanelSide = landscapeStylePanelSide.toggled
                                 } else if case .multiGrid(let template) = engine.paneMode, template.rows >= 2 {
                                     let current = multiGridVerticalDock
                                         ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                                             template: template,
                                             sourcePanel: activePanel
                                         )
                                         ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
                                     multiGridVerticalDock = DrawingStylePanelLayout.toggledPortraitMultiGridDock(
                                         template: template,
                                         current: current
                                     )
                                 } else {
                                     stylePanelPosition = (stylePanelPosition == .bottom ? .top : .bottom)
                                 }
                             },
                             showsTextInputBar: showsDrawingShell && isDrawingActive && engine.drawingSession.isTextEditingActive,
                             onSelectSinglePanePeriod: { handleSelectSinglePanePeriod($0) },
                             allowsReturnToDual: !isExplicitPadSingleCell,
                             onReturnToDual: isExplicitPadSingleCell ? nil : {
                                 tradeStrip = nil
                                 drawingSettingsPresented = false
                                 if case .single(let visible) = engine.paneMode {
                                     handleTogglePane(for: visible)
                                 }
                             },
                             periodSwipeController: periodSwipeController,
                             deviceFamily: deviceFamily,
                             dualPaneAxis: layoutConfig.dualPaneAxis,
                             isCompactLandscape: layoutConfig.isCompactLandscape,
                             singlePanePeriodBarHeight: layoutConfig.singlePanePeriodBarHeight,
                             landscapeStylePanelSide: landscapeStylePanelSide,
                             padPortraitStylePanelSide: padPortraitStylePanelSide,
                             onTogglePadPortraitHorizontalSide: {
                                 padPortraitStylePanelSideRaw = padPortraitStylePanelSide.toggled.rawValue
                             },
                             suppressStylePanelForLoupe: DrawingStylePanelLayout.shouldSuppressForLoupe(
                                 isCompactLandscape: layoutConfig.isCompactLandscape,
                                 drawingModeActive: engine.drawingSession.drawingModeActive,
                                 isLoupeActive: engine.drawingSession.isLoupeActive,
                                 paneMode: engine.paneMode,
                                 dualPaneAxis: layoutConfig.dualPaneAxis,
                                 deviceFamily: deviceFamily
                             ),
                             horizontalLeadingInset: chartHorizontalInsets.leading,
                             horizontalTrailingInset: chartHorizontalInsets.trailing,
                             bottomBarHeight: effectiveBottomBarHeight,
                             landscapeHandedness: landscapeHandedness,
                             multiGridVerticalDock: multiGridVerticalDock,
                             onHorizontalDualMetricsChanged: { upperWidth, totalWidth in
                                 landscapeDualUpperPanelWidth = upperWidth
                                 landscapePanelsContainerWidth = totalWidth
                             },
                             multiGridPanel: { template in
                                 AnyView(
                                     MultiGridChartContainer(
                                         template: template,
                                         paneMode: engine.paneMode,
                                         activePanel: activePanel,
                                         showsActivePanelHighlight: showsActivePanelHighlight,
                                         chartSkin: activeChartSkin,
                                         cellPeriod: { currentPeriod(of: $0) },
                                         onActivateCell: { engine.setActivePanel($0) },
                                         onTogglePane: isExplicitPadSingleCell ? nil : { handleTogglePane(for: $0) },
                                         cellContent: { panel($0) }
                                     )
                                 )
                             },
                             singlePanel: { AnyView(panel($0)) },
                             upperPanel: { panel(.upper) }, lowerPanel: { panel(.lower) })
            .defersSystemGestures(on: isDrawingActive ? .all : [.leading, .trailing])
    }

    private func panel(_ id: PanelId) -> some View {
        ChartContainerView(panel: id, engine: engine, crosshairOwner: $crosshairOwner,
                           drawingTapBridge: drawingTapBridge,
                           onTogglePane: isExplicitPadSingleCell ? nil : { handleTogglePane(for: id) },
                           onActivatePanel: { if engine.paneMode.isMultiPanel { engine.setActivePanel(id) } },
                           periodSwipeController: periodSwipeController,
                           dualPaneAxis: layoutConfig.dualPaneAxis,
                           drawingCallbacks: ChartDrawingInteractionCallbacks(
                               onDrawingTouchPoint: { touchPanel, point, panelSize in
                                   handleLandscapeDrawingTouch(panel: touchPanel, at: point, panelSize: panelSize)
                               },
                               onRequestPeriodSwitch: { dir, swipe, velocityY in
                                   requestPeriodSwitchIfNeeded(.combo(direction: dir, swipe: swipe, velocityY: velocityY))
                               }
                           ))
            .crosshairSyncBridge(crosshairSyncBridge)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 内联买卖小条：仅当该面板被点开时悬浮贴底（conjoint guard 含 showsTradeButtons，
            // 防 Normal 置位的 tradeStrip 在模式翻转至 Review/会话结束后悬空，spec §5.3 L3）。
            .overlay(alignment: .bottom) {
                if showsTradeButtons, !engine.drawingSession.drawingModeActive,
                   let strip = tradeStrip, strip.panel == id {
                    TradeBoxView(
                        action: strip.action, price: engine.currentPrice,
                        cash: engine.cashBalance, holding: engine.position.shares,
                        fees: engine.fees, initialQty: 0,
                        isCompactLandscape: layoutConfig.isCompactLandscape,
                        chartSkin: activeChartSkin,
                        copySanitizationMode: engine.copySanitizationMode,
                        onConfirm: { shares in
                            // codex plan-R1/R3-high：confirm transition 走可测 apply——画线中 onProceed(performTrade) 绝不触发。
                            TradeConfirmGuard.apply(
                                drawingModeActive: engine.drawingSession.drawingModeActive,
                                periodTickStillValid: tradeStripStillValid(capturedPeriod: strip.period,
                                                                           currentPeriod: currentPeriod(of: id),
                                                                           capturedTick: strip.tick,
                                                                           currentTick: engine.tick.globalTickIndex),
                                onProceed: { performTrade(strip.action, panel: id, shares: shares) })
                            isTradeBoxTextFieldFocused = false
                            tradeStrip = nil   // 两条路径都收起买卖框（成交与否都关框）
                        },
                        onCancel: {
                            isTradeBoxTextFieldFocused = false
                            tradeStrip = nil
                        },
                        onQtyFocusChanged: { focused in
                            isTradeBoxTextFieldFocused = focused
                        })
                    // codex R-plan-21-1：SwiftUI @State 由视图身份保持，不因 action/panel 变化重置。
                    // 同 panel 上 买入→卖出 切换若不绑身份，旧 qty 会残留进新框并可被提交。
                    // 把身份绑到 strip 请求 → 请求(panel/action/tick)变即新身份 → qty @State 重置为 initialQty(0)。
                    // 键用纯函数（host 可测身份随请求变化）。
                    .id(TradeBoxContent.boxIdentity(panel: strip.panel, action: strip.action, tick: strip.tick))
                }
            }
            .overlay {
                if !engine.paneMode.isMultiGrid,
                   TrainingPanelHighlight.shouldShowRedBorder(
                    showsActivePanelHighlight: showsActivePanelHighlight,
                    paneMode: engine.paneMode,
                    panel: id,
                    activePanel: activePanel,
                    isTemporarilyZoomedFromMultiGrid: engine.isTemporarilyZoomedFromMultiGrid
                ) {
                    let accent = activeChartSkin == .normal
                        ? Color.red
                        : activeSkinPalette.skinTokens.chrome.activePanelAccent.swiftUIColor
                    Rectangle().strokeBorder(accent.opacity(0.45), lineWidth: 2).allowsHitTesting(false)
                }
            }
    }

    private var hasBlockingDrawingModal: Bool {
        confirmingDeleteDrawing
            || confirmingDeletePolylineNode
            || pendingDraftPeriodSwitch != nil
            || drawingSettingsPresented
    }

    private var hasBlockingKeyboardModal: Bool {
        finalizeFailed
            || replaySettlementFailed
            || confirmingEnd
            || hasBlockingDrawingModal
            || backFailed
            || exitInFlight
            || cannotPreserveOnExit
            || discardFailedFrom != nil
            || confirmingEndReview
            || reviewFailedAction != nil
            || showsIndicatorSheet
            || showsPeriodSheet
            || showsAppearanceSheet
            || isRootModalActive
    }

    private var isKeyboardTextInputActive: Bool {
        isTradeBoxTextFieldFocused || engine.drawingSession.isTextEditingActive
    }

    private var keyboardShortcutContext: TrainingKeyboardShortcutContext {
        TrainingKeyboardShortcutContext(
            canAdvance: engine.flow.canAdvance(),
            canBuySell: showsTradeButtons,
            canBuy: engine.buyEnabled,
            canSell: engine.sellEnabled,
            paneMode: engine.paneMode,
            isTradeBoxOpen: tradeStrip != nil,
            hasCrosshair: crosshairOwner != nil,
            isDrawingActive: isDrawingActive,
            isTextInputActive: isKeyboardTextInputActive,
            hasBlockingModalOrAlert: hasBlockingKeyboardModal
        )
    }

    private func handleKeyboardShortcutAction(_ action: TrainingKeyboardAction) {
        switch action {
        case .holdOrObserve:
            engine.holdOrObserve(panel: activePanel)
        case .stepReviewForward:
            engine.stepReviewForward(panel: activePanel)
        case .switchPeriod(let direction):
            handleKeyboardPeriodSwitch(direction)
        case .openTradeBox(let tradeAction):
            tradeStrip = TradeStripRequest(
                panel: activePanel,
                action: tradeAction,
                period: currentPeriod(of: activePanel),
                tick: engine.tick.globalTickIndex
            )
        case .dismissTradeBox:
            isTradeBoxTextFieldFocused = false
            tradeStrip = nil
        case .dismissCrosshair:
            clearAllCrosshairs()
        case .exitDrawingMode:
            if isDrawingActive {
                toggleDrawing()
            }
        case .selectActivePanel(let panel):
            engine.setActivePanel(panel)
        }
    }

    private func clearAllCrosshairs() {
        crosshairOwner = nil
        crosshairSyncBridge.clear()
    }

    private func handleTogglePane(for panel: PanelId) {
        guard !isExplicitPadSingleCell else { return }
        if requestPeriodSwitchIfNeeded(.togglePane(panel)) { return }
        performTogglePane(for: panel)
    }

    private func performTogglePane(for panel: PanelId) {
        tradeStrip = nil
        drawingSettingsPresented = false
        clearAllCrosshairs()
        periodSwipeController.cancelTransition()
        if engine.togglePaneMode(for: panel) == .stayedSingleOnlyOnePeriod {
            presentToast("当前训练集仅 1 个可用周期，保持单屏显示")
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            engine.onSceneActivated()
            if let e = lifecycle.coordinator.autosaveBannerError, e.shouldShowToast {
                presentToast(e.userMessage)
            }
        case .inactive, .background:
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)
            Task {
                await lifecycle.flushForBackground()
                if engine.flow.mode == .review { await lifecycle.flushReviewForBackground(engine: engine) }
            }
        @unknown default:
            break
        }
    }

    private func handleSelectSinglePanePeriod(_ period: Period) {
        if requestPeriodSwitchIfNeeded(.singlePane(period)) { return }
        tradeStrip = nil
        drawingSettingsPresented = false
        clearAllCrosshairs()
        engine.selectSinglePanePeriod(period)
        lifecycle.autosave(immediate: true)
    }

    private func handleKeyboardPeriodSwitch(_ direction: PeriodDirection) {
        if requestPeriodSwitchIfNeeded(.combo(direction: direction, swipe: nil, velocityY: 0)) { return }
        periodSwipeController.cancelTransition()
        engine.switchPeriodCombo(direction: direction)
    }

    // R2：存在未完成划线草稿时切周期弹出二次确认（完成并切换 / 放弃草稿并切换 / 取消）。
    private func attachDraftPeriodSwitchAlert<Content: View>(to content: Content) -> some View {
        content.alert("当前有未完成的划线草稿", isPresented: Binding(
            get: { pendingDraftPeriodSwitch != nil },
            set: {
                if !$0 {
                    pendingDraftPeriodSwitch = nil
                    engine.drawingSession.setDraftSwitchAlertShieldActive(false)
                }
            }
        ), presenting: pendingDraftPeriodSwitch) { draft in
            if draft.canFinish {
                Button("完成并切换") {
                    pendingDraftPeriodSwitch = nil
                    engine.drawingSession.setDraftSwitchAlertShieldActive(false)
                    guard DrawingEditRouter.finishPolylineDraft(engine: engine) else { return }
                    executePeriodSwitch(draft.target)
                }
            }
            Button("放弃草稿并切换", role: .destructive) {
                pendingDraftPeriodSwitch = nil
                engine.drawingSession.setDraftSwitchAlertShieldActive(false)
                if case .togglePane = draft.target {
                    engine.drawingSession.discardPendingAnchors()
                }
                executePeriodSwitch(draft.target)
            }
            Button("取消", role: .cancel) {
                pendingDraftPeriodSwitch = nil
                engine.drawingSession.setDraftSwitchAlertShieldActive(false)
            }
        } message: { draft in
            if draft.canFinish {
                Text("切换周期前，可以选择先完成当前折线，或放弃未完成的草稿。")
            } else {
                Text("当前草稿不足 2 个锚点，无法直接完成；切换周期将放弃当前未完成的草稿。")
            }
        }
    }

    private func requestPeriodSwitchIfNeeded(_ target: PendingDraftPeriodSwitch.Target) -> Bool {
        guard DrawingEditRouter.hasUnfinishedDraft(engine: engine) else { return false }
        switch target {
        case .combo(let direction, _, _):
            guard engine.canSwitchPeriodCombo(direction: direction) else { return false }
        case .singlePane(let period):
            guard engine.canSelectSinglePanePeriod(period) else { return false }
        case .togglePane(let panel):
            guard !isExplicitPadSingleCell else { return false }
            guard engine.togglePaneRequiresDraftConfirmation(for: panel) else { return false }
        }
        engine.drawingSession.setDraftSwitchAlertShieldActive(true)
        pendingDraftPeriodSwitch = PendingDraftPeriodSwitch(
            target: target,
            canFinish: DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: engine)
        )
        return true
    }

    private func executePeriodSwitch(_ target: PendingDraftPeriodSwitch.Target) {
        switch target {
        case .combo(let direction, let swipe, let velocityY):
            if let swipe {
                periodSwipeController.performAnimatedSwitch(swipe: swipe, engine: engine, velocityY: velocityY)
            } else {
                periodSwipeController.cancelTransition()
                engine.switchPeriodCombo(direction: direction)
            }
        case .singlePane(let period):
            tradeStrip = nil
            drawingSettingsPresented = false
            clearAllCrosshairs()
            engine.selectSinglePanePeriod(period)
            lifecycle.autosave(immediate: true)
        case .togglePane(let panel):
            performTogglePane(for: panel)
        }
    }

    // 交易动作执行：调 engine.buy/sell → TradeFeedback（纯值决策）→ 触觉/Toast（壳执行）。
    private func performTrade(_ action: TradeAction, panel: PanelId, shares: Int) {
        let result: Result<TradeOperation, AppError>
        switch action {
        case .buy:  result = engine.buy(panel: panel, shares: shares)
        case .sell: result = engine.sell(panel: panel, shares: shares)
        }
        if case .success = result { lifecycle.autosave(immediate: true) }
        let feedback = TradeFeedback(
            result: result,
            chartSkin: activeChartSkin,
            copySanitizationMode: engine.copySanitizationMode
        )
        if feedback.firesHaptic { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
        if let message = feedback.toastMessage { presentToast(message) }
    }

    // latest-wins 自动消失 Toast（驱动 host-tested ToastState；计时留壳层，不 host 测）。
    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }

    // 手动结束（plan §6.2.2 / RFC §4.4a）：强平 + settlement-safe 自检（engine）→ 安全则复用 runFinalize（D3）。
    // 返 false（Review/disabled/非有限财务量安全降级）→ no-op 不路由。didFinalize 置位防重入。
    private func endManually() {
        guard !didFinalize else { return }
        guard engine.forceCloseManually() else { return }
        didFinalize = true
        routeEndOfSession()
    }

    // D4/D5：判定下放 host-测 lifecycle.shouldAutoFinalize；壳仅持一次性 didFinalize + 触发 finalize。
    // .onAppear（resume-at-maxTick）与 .onChange(globalTickIndex)（步进至末态）双触发，!didFinalize 门保证仅一次。
    private func maybeAutoEnd() {
        guard lifecycle.shouldAutoFinalize(didFinalize: didFinalize) else { return }
        didFinalize = true
        routeEndOfSession()
    }

    // §4.7a 失败保留：finalize 抛错 → 保留 session（不 onSessionEnded(nil) 拆毁）→ alert 重试/放弃。
    // didFinalize 保持 true：阻 .onChange 重入；重试是显式用户动作（alert 按钮）再次调用本方法。
    // finalizing in-flight 门（R1-H2）：阻重试双击产生并发 finalize Task（port 幂等兜数据层，
    // 此门兜 UI 层——防 onSessionEnded 双发/alert 与 settlement 路由交错）。@MainActor 串行置位无 race。
    // replay 的 finalizeForSettlement 是不抛的早返 nil（shouldSaveRecord()==false）→ 仍走
    // onSessionEnded(nil) = 正常 retreat 路径，不受本 alert 影响。
    /// 「暂时退不出本局」的文案 —— 按**保不住的成因**分支。
    /// ⛔ 三支不得合并：**能给的出路不同**，说错等于把用户支去做无效操作。逐支现状（2026-09-06 订正）：
    ///   · `.none`（一次都没存成）        → 清存储再重试入账；放弃**多半**也失败（⛔ 不是必然：成因未必是
    ///     存储，见下方 R10-low）；可关掉 App 重开（这一局丢失）
    ///   · `.unreadable`（存档读不出来）  → 重试入账；放弃**也可能**失败；可关掉 App 重开（这一局丢失）
    ///   · `.trainingSetMissing`（文件没了）→ 清存储再重试入账；放弃**带条件**；⛔ 不给「关掉 App」
    ///     （它的存档还在，重开会引到一个打不开的「继续训练」）
    /// ⛔ 本行曾概括为「能腾空间 / 不能腾空间 / 只能重试」，那是按「找回文件」这一个目的下的旧分工；
    ///    订正后三支里有两支都建议清存储（目的是让**入账**写得进去）⇒ 旧概括会误导后人改回去（Kimi R9-low）。
    private var cannotPreserveCopy: String {
        switch cannotPreserveReason {
        case .trainingSetMissing:
            // ⛔ 这一支**不给**「关闭 App」那条出路（与另外两支不同）：它的存档还在，关掉重开后首页
            //    会显示「继续训练」，而点进去会因为训练组数据文件已不在而失败 —— 那是把人引到一个
            //    坏状态里，又是一句半真话。（守卫 trainingSetMissingBranchMustNotSuggestClosingApp 钉死）
            // ⛔ 也**不得对「放弃本局」下全称断言**（两个方向都不行，Kimi R1-medium）：
            //    `exitPreservingProgress` 里 `saveProgress` **成功**也会继续查 status，而本状态只要求
            //    **读**成功 + 文件不在 ⇒ 存在「写库刚刚成功、只是文件没了」的真实路径，那时放弃是真出路。
            //    说「一定能成」会骗人，说「同样会失败」会把人从走得通的路前吓退 ⇒ 只能带条件地讲。
            return "本局的存档还在，但它依赖的训练组数据文件已被清理掉了 —— 现在退出的话这一局将无法继续，所以没有退出。可以再回来重试入账；若刚才是存储写满导致的，请先清理设备存储空间。也可以在上一个提示里选择「放弃本局」——如果存储此刻仍写不进去，放弃也会失败，那就等清理完再试。"
        case .unreadable:
            return "本局的存档读取失败（存档文件可能已损坏）—— 没法确认退出后还能不能回到这一局，所以没有退出。可重试入账。存档出问题时「放弃本局」也可能失败；若你确实不要这一局了，可以直接关闭 App 再重新打开 —— 这一局会丢失。"
        case .none, .usable:
            // `.usable` 结构上到不了这里（能用就不会走「保不住」这支），但 switch 必须穷尽；
            // 归到最保守的一支：不承诺存档存在。
            // ⛔ 这一支**不得**把「放弃本局」写成出路（真机验收 2026-09-05 暴露）：
            //    `discardSession()` 走 `pendingRepo.clearPending()`，**必须写库** —— 存储正是坏的那一样东西
            //    ⇒ 三个按钮全部走不通，用户被困在一个没有出口的循环里。
            //    真实出路是关掉 App 重开：内存里这一局随进程一起没了，人一定出得来（代价是这一局丢失，
            //    必须一并说清）。⚠️ **别写死「回到开始训练」**（Kimi R16-low）：`.none` 还包含
            //    「pending 在、但属于**别的**会话」这一子情形（Coordinator 的 sessionKey 比对），
            //    那时首页按钮仍是「继续训练」（指向别的局）。文案只承诺「这一局会丢失」，那是两种
            //    子情形下都成立的；⛔ 加固成「回到开始训练」就又是成因外推。
            //    ⚠️ 本支（`.none`）曾断言「写库持续失败中 ⇒ 放弃必然也失败」。**那也是成因外推**
            //    （Kimi R10-low）：`saveProgress` 会因 `loadedDrawingsLossy.reconciled` 检出重复/空 id
            //    而抛 `.dbCorrupted`（fail-closed，Coordinator:671）——那时存储健康、本局从未写成 pending
            //    ⇒ status 同样是 `.none`，而 `clearPending()` 会成功。⇒ 三支一律**带条件**讲，
            //    连「成因是存储写满」这半句也不例外（本文案已改为「若是存储写满导致的」）。
            //    而 `.trainingSetMissing` 那支存在「写库刚刚成功、只是文件没了」的路径 ⇒ 那里
            //    只能带条件讲。⛔ 别再把两支的结论互相套用（这一处我来回错了两稿：先漏了
            //    「进本弹窗说明写库失败过」，又把它误推成「此刻仍失败」——**时态**错了）。
            return "本局还没有过任何自动存档 —— 现在退出会把这一局全部丢失，所以没有退出。若是存储写满导致的，请先清理设备存储空间，再回来重试入账。⚠️ 如果确实写不进存储，「放弃本局」也会失败；若你确实不要这一局了，可以直接关闭 App 再重新打开 —— 这一局会丢失。"
        }
    }

    private func runFinalize() {
        runTokenizedFinalize()
    }

    // 顺位 8（RFC §4.5）：结束路由分流。Replay → runReplaySettlement（async，含 fence+clear）；
    // Normal → runFinalize（字节不变）。Review 不可达此方法（shouldAutoFinalize 抑制 + forceCloseManually 对 Review 返 false）。
    private func routeEndOfSession() {
        guard engine.flow.mode == .replay else { runFinalize(); return }
        runReplaySettlement()
    }

    // 新需求10(A6)：replay 终局 async（fence→构建 payload→清槽）。失败=保留 session+槽（不 onSessionEnded(nil)），
    // 弹可重试 alert（镜像 runFinalize）。didFinalize 已由 maybeAutoEnd/endManually 置 true，防 onChange 重入；
    // 重试=显式 alert 按钮再调本方法（fence/payload/clear 均幂等）。
    private func runReplaySettlement() {
        runTokenizedReplaySettlement()
    }

    // review-redesign Task 13：复盘退出统一入口（返回/结束-保存/结束-不保存三个动作共用），捕获**具体
    // 动作**供失败重试——绝不重试成 lifecycle.back()（那是 review no-op saveProgress，会丢已 drain 的 saved）。
    private func performReviewEnd(_ action: ReviewEndAction) {
        performTokenizedReviewEnd(action)
    }

    private struct TradeStripRequest: Identifiable {
        let panel: PanelId
        let action: TradeAction
        let period: Period          // codex R2-high：捕获开条时下单周期
        let tick: Int               // codex R3-high：捕获开条时 globalTickIndex（防 tick 推进后按新价成交）
        var id: String { "\(panel)-\(action)" }
    }
}

/// 上下面板容器 + 类型行 overlay + 命中屏蔽的共享实现（1a-iii 切片1 Task3 抽出）：生产 `TrainingView.chartPanels`
/// 与 hosted 布局不变量测试（Render/DrawingLayoutInvariantTests.swift 直接渲染本容器测 frame 三态不变）
/// 共用同一份 VStack/overlay/PreferenceKey 接线，防止几何断言测的是一份复制品、
/// 悄悄跟生产接线漂移（抽共享、不复制）。上下面板内容由调用方注入（生产传真 K 线面板，hosted 测试传等尺寸占位）。
struct ChartPanelsContainer<Upper: View, Lower: View>: View {
    let engine: TrainingEngine
    // 1a-iii 切片2 Task2（实测发现，见 Task2 report）：样式面板「是否应当可见」不经 `.onAppear`/
    // `.onDisappear` 侧写——原稿用 onAppear/onDisappear 置位 `.pending`/清空——host-真机上可行，但
    // hosted 测试用的 `ImageRenderer.uiImage` 在完成一次离屏渲染、内部两轮布局收敛 GeometryReader 后，
    // 会把临时渲染上下文整体拆除，**这次拆除本身也会触发 `.onDisappear`**（即便 typeRowExpanded 仍是
    // true、overlay 逻辑上从未真正"消失"）——把刚算好的 `.rect` 覆写回空字典，四个新测试全部假红
    // （shieldRectOf 恒 nil）。
    // P1b-1a-iii 回归修复（HIGH，6a84fa5 引入）：本参数原是容器自己的纯计算属性
    // `showsTradeButtons && isDrawingActive && typeRowExpanded`；TrainingView 的三个生命周期 onChange
    // 却各自硬编码调用 setStylePanelVisible(true)，从不读这条判据——复盘态（showsTradeButtons==false）
    // 本容器算出 false（overlay 从不挂载），但三个 onChange 不知道这件事仍无条件把两面板摁进 .pending，
    // 此后再没有任何 onPreferenceChange 触发 refreshShields() 来解开它，复盘画线永久失效（codex
    // adversarial review HIGH）。收敛为单一定义：`TrainingView.stylePanelWillBeVisible` 是唯一权威计算处，
    // call site（`TrainingView.chartPanels` + 本文件下方三个测试外壳）各自算好结果后作为本参数传入——
    // 本容器与 TrainingView 三个生命周期 onChange（经 `syncPanelShields()`）读的是同一个值，不再各自维护
    // 第二份「样式面板会不会出现」的猜测。
    let stylePanelVisible: Bool
    let scheme: AppColorScheme                    // 1a-iii 切片2 Task3：样式面板色板取色（DrawingColorResolver）
    var chartSkin: AppChartSkin = .default
    let stylePanelPosition: DrawingStylePanelPosition   // 上/下半区（Task4 已接 ⇅ 真行为：refreshShields() 按当前位置求交两面板）
    let style: DrawingDefaultStyle                 // D49（1b-i PR-4）：面板派生值**每次求值现算**（调用方算）
    let styleEnabled: Bool                          // D65（1b-i PR-4）：改样式可用谓词（UI 版）
    let toolType: DrawingToolType                   // D148（P1c-4）：面板作用域工具类型
    var textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle()
    /// codex 整支 R3：传**变更意图**（mutation 闭包），不是完整对象——纯转发，见 `DrawingStyleParams.onChange`。
    let onStyleChange: (@escaping (inout DrawingDefaultStyle) -> Void) -> Void
    var onTextStyleChange: (@escaping (inout DrawingTextDefaultStyle) -> Void) -> Void = { _ in }
    let onSelectTool: (DrawingToolType) -> Void    // D151：类型行工具点击分发
    let onTogglePosition: () -> Void               // ⇅ 回调（替代已删的 onLongPressType）
    var showsTextInputBar: Bool = false
    var onSelectSinglePanePeriod: ((Period) -> Void)?
    var allowsReturnToDual: Bool = true
    var onReturnToDual: (() -> Void)?
    var periodSwipeController: PeriodSwipeTransitionController? = nil
    var deviceFamily: AppDeviceFamily = .phone
    var dualPaneAxis: DualPaneLayoutAxis = .vertical
    var isCompactLandscape: Bool = false
    var singlePanePeriodBarHeight: CGFloat = SinglePanePeriodBarMetrics.height
    var landscapeStylePanelSide: DrawingLandscapeDockSide = .trailing
    var padPortraitStylePanelSide: DrawingLandscapeDockSide = .trailing
    var onTogglePadPortraitHorizontalSide: (() -> Void)?
    var suppressStylePanelForLoupe: Bool = false
    var horizontalLeadingInset: CGFloat = 0
    var horizontalTrailingInset: CGFloat = 0
    var bottomBarHeight: CGFloat = BottomBarMetrics.height
    var landscapeHandedness: LandscapeHandedness = .rightHanded
    var multiGridVerticalDock: MultiGridVerticalDockPlacement? = nil
    var onHorizontalDualMetricsChanged: ((CGFloat?, CGFloat?) -> Void)? = nil
    var multiGridPanel: ((MultiGridTemplate) -> AnyView)? = nil
    var singlePanel: ((PanelId) -> AnyView)? = nil
    @ViewBuilder let upperPanel: () -> Upper
    @ViewBuilder let lowerPanel: () -> Lower
    @State private var upperPanelChartFrame: CGRect?
    @State private var lowerPanelChartFrame: CGRect?
    @State private var zoomedSinglePanelChartFrame: CGRect?
    @State private var multiGridPanelFrames: [PanelId: CGRect] = [:]
    @State private var stylePanelChartFrame: CGRect?
    @State private var textInputChartFrame: CGRect?
    @State private var panelsAreaWidth: CGFloat = 0

    @ViewBuilder
    private var conveyorOverlay: some View {
        if let periodSwipeController {
            PeriodConveyorOverlayView(controller: periodSwipeController)
                .allowsHitTesting(false)
        }
    }

    private var usesHorizontalSideDock: Bool {
        isCompactLandscape || dualPaneAxis == .horizontal
    }

    private var usesPadVerticalMidlineDock: Bool {
        deviceFamily == .padOrDesktop && engine.paneMode == .dual && dualPaneAxis == .vertical
    }

    private var portraitMultiGridRowDockTemplate: MultiGridTemplate? {
        guard deviceFamily == .padOrDesktop,
              !isCompactLandscape,
              dualPaneAxis == .vertical,
              case .multiGrid(let template) = engine.paneMode,
              template.rows >= 2 else {
            return nil
        }
        return template
    }

    private var usesPadPortraitSideLock: Bool {
        deviceFamily == .padOrDesktop && !usesHorizontalSideDock
    }

    private var stylePanelOverlayAlignment: Alignment {
        if usesHorizontalSideDock {
            return landscapeStylePanelSide == .leading ? .bottomLeading : .bottomTrailing
        }
        if usesPadPortraitSideLock {
            switch (stylePanelPosition, padPortraitStylePanelSide) {
            case (.top, .leading): return .topLeading
            case (.top, .trailing): return .topTrailing
            case (.bottom, .leading): return .bottomLeading
            case (.bottom, .trailing): return .bottomTrailing
            }
        }
        return stylePanelPosition == .top ? .top : .bottom
    }

    private var stylePanelShieldIdentity: AnyHashable {
        usesHorizontalSideDock ? AnyHashable(landscapeStylePanelSide) : AnyHashable(stylePanelPosition)
    }

    private var compactLandscapeStylePanelWidth: CGFloat? {
        if usesHorizontalSideDock {
            return DrawingStylePanelLayout.horizontalSideDockedPanelWidth(
                containerWidth: panelsAreaWidth,
                paneMode: engine.paneMode,
                isCompactLandscape: isCompactLandscape
            )
        }
        if usesPadPortraitSideLock {
            return DrawingStylePanelLayout.padPortraitPanelWidth(containerWidth: panelsAreaWidth)
        }
        return nil
    }

    private var singlePaneTopClearance: CGFloat {
        guard case .single = engine.paneMode,
              !usesHorizontalSideDock,
              stylePanelPosition == .top else {
            return 0
        }
        return singlePanePeriodBarHeight
    }

    private var resolvedStylePanelPosition: DrawingStylePanelPosition {
        guard let template = portraitMultiGridRowDockTemplate else {
            return stylePanelPosition
        }
        let placement = multiGridVerticalDock
            ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: engine.activePanel
            )
            ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        return placement.edge == .bottomOfRow ? .top : .bottom
    }

    @ViewBuilder
    private var stylePanelCard: some View {
        DrawingStylePanel(session: engine.drawingSession, scheme: scheme,
                          chartSkin: chartSkin,
                          position: resolvedStylePanelPosition,
                          style: style, styleEnabled: styleEnabled, toolType: toolType,
                          textStyle: textStyle,
                          onStyleChange: onStyleChange,
                          onTextStyleChange: onTextStyleChange,
                          onSelectTool: onSelectTool, onTogglePosition: onTogglePosition,
                          isCompactLandscape: isCompactLandscape,
                          isHorizontalSideDocked: !isCompactLandscape && dualPaneAxis == .horizontal,
                          isVerticalMidlineDocked: usesPadVerticalMidlineDock || portraitMultiGridRowDockTemplate != nil,
                          isPadPortraitSideLocked: usesPadPortraitSideLock,
                          onToggleHorizontalSide: usesPadPortraitSideLock ? onTogglePadPortraitHorizontalSide : nil,
                          compactLandscapeWidth: compactLandscapeStylePanelWidth)
            .opacity(suppressStylePanelForLoupe ? 0 : 1)
            .allowsHitTesting(!suppressStylePanelForLoupe)
            // ⭐codex 计划-R1-F2：GeometryReader 必须量**未加 padding 的可见面板本体**——
            //   量到的 frame 就是写进 shield（经 refreshShields() 的 .rect case）的盾。先量、后 padding：
            .background(
                GeometryReader { g in
                    Color.clear
                        .preference(key: DrawingShieldFrameKey.self, value: g.frame(in: .named("chart")))
                }
                .id(stylePanelShieldIdentity)
                .id(usesPadPortraitSideLock ? padPortraitStylePanelSide : .trailing)
                .id(portraitMultiGridRowDockTemplate != nil ? multiGridVerticalDock : nil)
            )
            // 真机修复：仅切 .overlay(alignment:) 且面板尺寸不变时，GeometryReader 仅原点变化可能不重跑闭包；
            // 叠加 iOS 16+ 单参 .onGeometryChange(for: CGRect.self) 监听 .named("chart") 坐标原点+尺寸，
            // 杜绝 ⇅/⇄ 切换后 stylePanelChartFrame 滞留旧半区、在另一面板留下隐形残留盾。
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("chart"))
            } action: { newFrame in
                guard stylePanelVisible else { return }
                stylePanelChartFrame = newFrame
                refreshShields()
            }
            // 离屏边距加在测量之后 → 只影响面板摆放位置，不进盾（无看不见的死条）。
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .padding(.top, singlePaneTopClearance)
            .padding(.leading, horizontalLeadingInset)
            .padding(.trailing, horizontalTrailingInset)
            .animation(usesHorizontalSideDock ? .easeInOut(duration: 0.18) : nil, value: landscapeStylePanelSide)
            .animation(usesPadPortraitSideLock ? .easeInOut(duration: 0.18) : nil, value: padPortraitStylePanelSide)
    }

    @ViewBuilder
    private var dualPanelsView: some View {
        let dualLayout = dualPaneAxis == .horizontal
            ? AnyLayout(HStackLayout(spacing: 0))
            : AnyLayout(VStackLayout(spacing: 0))
        dualLayout {
            upperPanelWithFrameTracking
            Divider()
            lowerPanelWithFrameTracking
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if case .single = engine.paneMode {
                singlePanePeriodBar
            }
            ZStack(alignment: .top) {
                switch engine.paneMode {
                case .dual:
                    dualPanelsView
                case .single(.upper):
                    upperPanelWithFrameTracking
                case .single(.lower):
                    lowerPanelWithFrameTracking
                case .single(let visiblePanel):
                    if let singlePanel {
                        AnyView(singlePanel(visiblePanel))
                            .background(GeometryReader { p in Color.clear
                                .preference(key: SingleZoomedPanelFrameKey.self, value: p.frame(in: .named("chart"))) })
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named("chart"))
                            } action: { newFrame in
                                zoomedSinglePanelChartFrame = newFrame
                                refreshShields()
                                refreshTextInputShields()
                            }
                    } else {
                        EmptyView()
                    }
                case .multiGrid(let template):
                    if deviceFamily == .padOrDesktop {
                        multiGridPanel?(template)
                    } else {
                        dualPanelsView
                    }
                }
                conveyorOverlay
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                panelsAreaWidth = newWidth
                onHorizontalDualMetricsChanged?(
                    upperPanelChartFrame?.width,
                    newWidth > 0 ? newWidth : nil
                )
            }
            .clipped()
            .padding(.leading, horizontalLeadingInset)
            .padding(.trailing, horizontalTrailingInset)
        }
        .overlay(alignment: stylePanelOverlayAlignment) {
            stylePanelOverlayContent
        }
        .accessibilityIdentifier("chartPanels")
        .overlay(alignment: .bottom) {
            if showsTextInputBar {
                DrawingTextInputBar(
                    text: Binding(
                        get: { engine.drawingSession.activeTextEdit?.draftText ?? "" },
                        set: { engine.drawingSession.updateTextDraft($0) }
                    ),
                    isKeyboardFocused: Binding(
                        get: { engine.drawingSession.activeTextEdit?.isKeyboardFocused ?? false },
                        set: { focused in
                            engine.drawingSession.setTextKeyboardFocused(focused)
                            if !focused {
                                _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine, keepEditingBarOpen: true)
                            }
                        }
                    ),
                    bottomBarHeight: bottomBarHeight,
                    onSubmitText: {},
                    onDismissTap: { _ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine) }
                )
            }
        }
        .overlay {
            DrawingLoupeHostView(
                session: engine.drawingSession,
                upperFrame: upperPanelChartFrame,
                lowerFrame: lowerPanelChartFrame,
                paneMode: engine.paneMode,
                dualAxis: dualPaneAxis,
                deviceFamily: deviceFamily,
                horizontalLeadingInset: horizontalLeadingInset, horizontalTrailingInset: horizontalTrailingInset,
                singlePanePeriodBarHeight: singlePanePeriodBarHeight,
                handedness: landscapeHandedness,
                zoomedPanelFrame: zoomedSinglePanelChartFrame
            )
            .allowsHitTesting(false)
        }
        // `.coordinateSpace(name: "chart")` 必须包住上述全部 `.overlay(...)`（stylePanelCard 与 DrawingTextInputBar）；
        // 若只包内层主内容而不包 overlay，overlay 里的 `frame(in: .named("chart"))` 会找不到命名空间而回退到 `.global`，
        // 叠加顶栏偏移导致 `.bottom` 下方隐形死区与 `.top` 时下面板顶部 1/8 残盾。
        .coordinateSpace(name: "chart")
        // 三个 frame **任一**变化都重算盾：不假设 preference 的到达顺序（切片1 只在 shield frame 变化时算、
        // 把 panel frame 当已知值读——若 panel frame 后到，盾会被算成 nil 并永远停在那，是一条靠收敛顺序侥幸的隐患）。
        .onPreferenceChange(DrawingUpperPanelFrameKey.self) {
            upperPanelChartFrame = $0
            refreshShields()
            refreshTextInputShields()
        }
        .onPreferenceChange(DrawingLowerPanelFrameKey.self) {
            lowerPanelChartFrame = $0
            refreshShields()
            refreshTextInputShields()
        }
        .onPreferenceChange(MultiGridPanelFramesKey.self) {
            multiGridPanelFrames = $0
            refreshShields()
            refreshTextInputShields()
        }
        .onPreferenceChange(SingleZoomedPanelFrameKey.self) {
            zoomedSinglePanelChartFrame = $0
            refreshShields()
            refreshTextInputShields()
        }
        .onPreferenceChange(DrawingShieldFrameKey.self) {
            stylePanelChartFrame = stylePanelVisible ? $0 : nil
            refreshShields()
        }
        .onPreferenceChange(DrawingTextInputShieldFrameKey.self) {
            textInputChartFrame = $0
            refreshTextInputShields()
        }
        // codex R2-medium：`.pending` 的唯一退出路径是上面三条 onPreferenceChange——但 SwiftUI 只在**新值
        // 与旧值不相等**时才回调它们。切 stylePanelPosition（.top⇄.bottom）在容器高度恰等于「样式面板高 +
        // 16pt 竖直 padding」时（大字号/iPad/横屏可达），overlay 未加 padding 的 frame 在两态下算出**同一个**
        // CGRect（上/下贴边对齐退化成同一位置）——三个 preference 值全都不变，三条 onPreferenceChange 一条都
        // 不触发，refreshShields() 从此再也不会重跑；而 TrainingView.syncPanelShields() 在此之前已把两面板摁
        // 进 `.pending`，于是永远卡住（见 DrawingSession.setStylePanelVisible 文档注释）。`.task(id:)` 在
        // id **变化后**独立重跑，不依赖三个 preference 是否真的变了——几何真变时 preference 那条已经跑过
        // 一次，这里只是无害的幂等重算；几何未变时（本 bug 场景）@State 里缓存的三帧仍是正确值，正是这条
        // 负责用它们把 .pending 收敛掉。两个 id 各自独立触发，覆盖「位置切换」与「面板可见性切换」两类
        // 可能不改几何却需要重新收敛的转场。
        .task(id: stylePanelPosition) { refreshShields() }
        .task(id: multiGridVerticalDock) { refreshShields() }
        .task(id: landscapeStylePanelSide) { refreshShields() }
        .task(id: padPortraitStylePanelSide) { refreshShields() }
        .task(id: suppressStylePanelForLoupe) { refreshShields() }
        .task(id: engine.drawingSession.isLoupeActive) { refreshShields() }
        .task(id: stylePanelVisible) { refreshShields() }
        .onChange(of: stylePanelVisible) { _, visible in
            if !visible {
                stylePanelChartFrame = nil
            }
            refreshShields()
        }
        .task(id: dualPaneAxis) {
            periodSwipeController?.dualPaneAxis = dualPaneAxis
            refreshShields()
            refreshTextInputShields()
        }
        .task(id: showsTextInputBar) { refreshTextInputShields() }
        .onChange(of: engine.paneMode) { _, newMode in
            periodSwipeController?.cancelTransition()
            let visibleSet = Set(newMode.visiblePanels)
            multiGridPanelFrames = multiGridPanelFrames.filter { visibleSet.contains($0.key) }
            switch newMode {
            case .dual:
                zoomedSinglePanelChartFrame = nil
            case .single(.upper):
                lowerPanelChartFrame = nil
                zoomedSinglePanelChartFrame = nil
            case .single(.lower):
                upperPanelChartFrame = nil
                zoomedSinglePanelChartFrame = nil
            case .single:
                upperPanelChartFrame = nil
                lowerPanelChartFrame = nil
            case .multiGrid:
                upperPanelChartFrame = nil
                lowerPanelChartFrame = nil
                zoomedSinglePanelChartFrame = nil
            }
            refreshShields()
            refreshTextInputShields()
        }
    }

    @ViewBuilder
    private var stylePanelOverlayContent: some View {
        // codex 计划-R4-medium：挂载条件必须排除复盘（复盘用浮动铅笔钮），call site 传入的 stylePanelVisible 已排除复盘。
        if stylePanelVisible {
            if usesPadVerticalMidlineDock {
                padVerticalMidlineDockedStylePanel
            } else if let template = portraitMultiGridRowDockTemplate {
                padPortraitMultiGridRowDockedStylePanel(template: template)
            } else {
                stylePanelCard
            }
        }
    }

    private var padVerticalMidlineDockedStylePanel: some View {
        GeometryReader { geo in
            let halfHeight = max(0, (geo.size.height - 1) * 0.5)
            let isLeading = padPortraitStylePanelSide == .leading
            let sideAlignment: HorizontalAlignment = isLeading ? .leading : .trailing
            let topFrameAlignment: Alignment = isLeading ? .bottomLeading : .bottomTrailing
            let bottomFrameAlignment: Alignment = isLeading ? .topLeading : .topTrailing
            VStack(alignment: sideAlignment, spacing: 0) {
                if stylePanelPosition == .top {
                    VStack(alignment: sideAlignment, spacing: 0) {
                        Spacer(minLength: 0)
                        stylePanelCard
                    }
                    .frame(height: halfHeight, alignment: topFrameAlignment)
                    .frame(maxWidth: .infinity, alignment: topFrameAlignment)
                    Spacer(minLength: 0)
                } else {
                    Color.clear
                        .frame(height: halfHeight + 1)
                        .allowsHitTesting(false)
                    stylePanelCard
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bottomFrameAlignment)
        }
    }

    @ViewBuilder
    private func padPortraitMultiGridRowDockedStylePanel(template: MultiGridTemplate) -> some View {
        let placement = multiGridVerticalDock
            ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: engine.activePanel
            )
            ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        let isLeading = padPortraitStylePanelSide == .leading
        let sideAlignment: HorizontalAlignment = isLeading ? .leading : .trailing
        let bottomEdgeAlignment: Alignment = isLeading ? .bottomLeading : .bottomTrailing
        let topEdgeAlignment: Alignment = isLeading ? .topLeading : .topTrailing
        let centerEdgeAlignment: Alignment = isLeading ? .leading : .trailing
        GeometryReader { geo in
            if let anchor = DrawingStylePanelLayout.portraitMultiGridDockOffset(
                template: template,
                placement: placement,
                containerHeight: geo.size.height
            ) {
                VStack(alignment: sideAlignment, spacing: 0) {
                    switch anchor.edge {
                    case .bottomOfRow:
                        VStack(alignment: sideAlignment, spacing: 0) {
                            Spacer(minLength: 0)
                            stylePanelCard
                        }
                        .frame(height: anchor.anchorY, alignment: bottomEdgeAlignment)
                        .frame(maxWidth: .infinity, alignment: bottomEdgeAlignment)
                        Spacer(minLength: 0)
                    case .topOfRow:
                        Color.clear
                            .frame(height: anchor.anchorY)
                            .allowsHitTesting(false)
                        stylePanelCard
                        Spacer(minLength: 0)
                    case .centerOfRow:
                        Color.clear
                            .frame(height: anchor.rowTopY)
                            .allowsHitTesting(false)
                        stylePanelCard
                            .frame(height: anchor.rowHeight, alignment: centerEdgeAlignment)
                            .frame(maxWidth: .infinity, alignment: centerEdgeAlignment)
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: topEdgeAlignment)
            } else {
                stylePanelCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: topEdgeAlignment)
            }
        }
    }

    private var upperPanelWithFrameTracking: some View {
        upperPanel()
            .background(GeometryReader { p in Color.clear
                .preference(key: DrawingUpperPanelFrameKey.self, value: p.frame(in: .named("chart"))) })
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("chart"))
            } action: { newFrame in
                upperPanelChartFrame = newFrame
                onHorizontalDualMetricsChanged?(
                    newFrame.width > 0 ? newFrame.width : nil,
                    panelsAreaWidth > 0 ? panelsAreaWidth : nil
                )
                refreshShields()
                refreshTextInputShields()
            }
    }

    private var lowerPanelWithFrameTracking: some View {
        lowerPanel()
            .background(GeometryReader { p in Color.clear
                .preference(key: DrawingLowerPanelFrameKey.self, value: p.frame(in: .named("chart"))) })
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("chart"))
            } action: { newFrame in
                lowerPanelChartFrame = newFrame
                refreshShields()
                refreshTextInputShields()
            }
    }

    func resolvedReturnToDualAction(for visiblePanel: PanelId) -> (() -> Void)? {
        guard allowsReturnToDual else { return nil }
        return {
            if let onReturnToDual {
                onReturnToDual()
            } else {
                _ = engine.togglePaneMode(for: visiblePanel)
            }
        }
    }

    @ViewBuilder
    var singlePanePeriodBar: some View {
        if case .single(let visiblePanel) = engine.paneMode {
            SinglePanePeriodBar(
                periods: engine.availableSessionPeriodOrder,
                currentPeriod: engine.period(of: visiblePanel),
                onSelectPeriod: { period in
                    if let onSelectSinglePanePeriod {
                        onSelectSinglePanePeriod(period)
                    } else {
                        engine.selectSinglePanePeriod(period)
                    }
                },
                onReturnToDual: resolvedReturnToDualAction(for: visiblePanel),
                isTemporarilyZoomedFromMultiGrid: engine.isTemporarilyZoomedFromMultiGrid,
                barHeight: singlePanePeriodBarHeight,
                horizontalLeadingInset: horizontalLeadingInset,
                horizontalTrailingInset: horizontalTrailingInset
            )
        }
    }

    private func validatedPanelFramesForShields() -> (upper: CGRect?, lower: CGRect?) {
        guard engine.paneMode == .dual else {
            return (upperPanelChartFrame, lowerPanelChartFrame)
        }
        guard let upper = upperPanelChartFrame,
              let lower = lowerPanelChartFrame,
              DrawingLoupeLayout.areDualPanelFramesConsistent(
                  upperFrame: upper,
                  lowerFrame: lower,
                  dualAxis: dualPaneAxis
              )
        else {
            return (nil, nil)
        }
        return (upper, lower)
    }

    @MainActor
    private func refreshTextInputShields() {
        if case .multiGrid = engine.paneMode {
            let visible = engine.paneMode.visiblePanels
            switch DrawingShieldGeometry.resolveMultiGridTextInputShields(
                visiblePanels: visible,
                showsTextInputBar: showsTextInputBar,
                overlayFrame: textInputChartFrame,
                panelFrames: multiGridPanelFrames
            ) {
            case .clearAll:
                engine.drawingSession.clearTextInputShields()
            case .pendingAll:
                engine.drawingSession.setTextInputShieldPending(panels: visible)
            case .resolved(let shields):
                engine.drawingSession.applyResolvedTextInputShields(shields)
            }
            return
        }
        if case .single(let visiblePanel) = engine.paneMode,
           visiblePanel != .upper && visiblePanel != .lower {
            let frames = zoomedSinglePanelChartFrame.map { [visiblePanel: $0] } ?? [:]
            switch DrawingShieldGeometry.resolveMultiGridTextInputShields(
                visiblePanels: [visiblePanel],
                showsTextInputBar: showsTextInputBar,
                overlayFrame: textInputChartFrame,
                panelFrames: frames
            ) {
            case .clearAll:
                engine.drawingSession.clearTextInputShields()
            case .pendingAll:
                engine.drawingSession.setTextInputShieldPending(panels: [visiblePanel])
            case .resolved(let shields):
                engine.drawingSession.applyResolvedTextInputShields(shields)
            }
            return
        }
        let panelFrames = validatedPanelFramesForShields()
        switch DrawingShieldGeometry.resolveTextInputShields(
            paneMode: engine.paneMode,
            showsTextInputBar: showsTextInputBar,
            overlayFrame: textInputChartFrame,
            upperFrame: panelFrames.upper,
            lowerFrame: panelFrames.lower
        ) {
        case .clearAll:
            engine.drawingSession.clearTextInputShields()
        case .hold:
            engine.drawingSession.setTextInputShieldPending(panels: engine.paneMode.visiblePanels)
        case .resolved(let upper, let lower):
            engine.drawingSession.setTextInputShield(upper, panel: .upper)
            engine.drawingSession.setTextInputShield(lower, panel: .lower)
        }
    }

    /// codex 计划-R15-F1/R17-F2 唯一权威实现：判据是「计算所需的几何全部到齐」——不齐时**什么都不写**
    /// （两面板保持 `.pending`，fail-closed），不得在缺帧时写 `.unshielded`（那正是裸奔窗口）。
    /// 判据是**几何相交**，不是「面板停在上/下半区就挡对应面板」——面板变高/上下切/跨越两面板时全自动正确。
    /// `stylePanelVisible == false` → 一次清掉两面板（对齐 `setStylePanelVisible(false)`/`clearAllShields()`
    /// 语义）；`true` 但几何未到齐 → `setStylePanelVisible(true)` 置两面板 `.pending`（fail-closed 窗口）。
    @MainActor
    private func refreshShields() {
        if case .multiGrid = engine.paneMode {
            let visible = engine.paneMode.visiblePanels
            switch DrawingShieldGeometry.resolveMultiGridStyleShields(
                visiblePanels: visible,
                stylePanelVisible: stylePanelVisible && !suppressStylePanelForLoupe,
                overlayFrame: stylePanelChartFrame,
                panelFrames: multiGridPanelFrames
            ) {
            case .clearAll:
                engine.drawingSession.clearAllShields()
            case .pendingAll:
                engine.drawingSession.setStylePanelPending(panels: visible)
            case .resolved(let shields):
                engine.drawingSession.applyResolvedStyleShields(shields)
            }
            return
        }
        if case .single(let visiblePanel) = engine.paneMode,
           visiblePanel != .upper && visiblePanel != .lower {
            let frames = zoomedSinglePanelChartFrame.map { [visiblePanel: $0] } ?? [:]
            switch DrawingShieldGeometry.resolveMultiGridStyleShields(
                visiblePanels: [visiblePanel],
                stylePanelVisible: stylePanelVisible && !suppressStylePanelForLoupe,
                overlayFrame: stylePanelChartFrame,
                panelFrames: frames
            ) {
            case .clearAll:
                engine.drawingSession.clearAllShields()
            case .pendingAll:
                engine.drawingSession.setStylePanelPending(panels: [visiblePanel])
            case .resolved(let shields):
                engine.drawingSession.applyResolvedStyleShields(shields)
            }
            return
        }
        let panelFrames = validatedPanelFramesForShields()
        switch DrawingShieldGeometry.resolveStyleShields(
            paneMode: engine.paneMode,
            stylePanelVisible: stylePanelVisible && !suppressStylePanelForLoupe,
            overlayFrame: stylePanelChartFrame,
            upperFrame: panelFrames.upper,
            lowerFrame: panelFrames.lower
        ) {
        case .clearAll:
            engine.drawingSession.clearAllShields()
        case .pendingAll:
            engine.drawingSession.setStylePanelVisible(true)
        case .resolved(let upper, let lower):
            engine.drawingSession.setShield(upper, panel: .upper)
            engine.drawingSession.setShield(lower, panel: .lower)
        }
    }
}

#if DEBUG
#Preview {
    TrainingView(
        lifecycle: TrainingSessionLifecycle(engine: .preview(), coordinator: .preview()),
        onExit: {},
        onSessionEnded: { _ in },
        onReplaySettlement: { _ in })
}
#endif
#endif
