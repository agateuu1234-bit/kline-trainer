// Kline Trainer Swift Contracts — E5a TrainingEngine 核心（Wave 2 顺位 2）
// Spec: kline_trainer_modules_v1.4.md §E5 (L1581-1639, preview L1690-1705)
//     + kline_trainer_plan_v1.5.md §4.2/§10.1（最大回撤、现价、初始周期组合 L777）
// 范围（E5a 顺位 2）：init + 运行时状态 + accessors + onSceneActivated（scenePhase 中继）+ preview。
// E5b（顺位 3，本文件后半）：buy/sell/holdOrObserve/switchPeriodCombo + buyEnabled/sellEnabled
//   + 局终自动强平（§4.2.1 入口 1b）。
//   activateDrawingTool/deleteDrawing 延后 Wave 2 顺位 7 C8（画线激活编排需 C8 viewport，用户 2026-06-06 裁决）。
// 设计判定见 docs/superpowers/plans/2026-06-05-pr-e5a-trainingengine-core.md（E5a）
//   + docs/superpowers/plans/2026-06-06-pr-e5b-trainingengine-actions.md（E5b D1-D9）。

#if canImport(Observation)
import Observation
#endif
import CoreGraphics

public enum PaneToggleOutcome: Equatable, Sendable {
    case switched(PaneDisplayMode)
    case stayedSingleOnlyOnePeriod
}

@MainActor
@Observable
public final class TrainingEngine {
    // 运行时状态（对外只读；写入留给 E5b 动作 PR）
    public private(set) var tick: TickEngine
    public private(set) var position: PositionManager
    public private(set) var cashBalance: Double
    public private(set) var drawdown: DrawdownAccumulator
    public private(set) var markers: [TradeMarker]
    public private(set) var drawings: [DrawingObject]
    /// D56（1b-i）：内容级 dirty 计数器。**每一个**改动 `drawings` 的引擎 API 都 `+= 1`（append/delete(at:)/
    /// 后续 update/delete(id:)）。TrainingView 的 autosave 触发器盯它（换掉 `drawings.count`，
    /// 否则原地改样式不改长度→永不落盘）。**只覆盖 `drawings`，不覆盖 `reviewDrawings`**（复盘本期不改样式）。
    /// 运行时计数器，不进存储（初值 0，每次装载从 0 起算，绝对值无语义）。
    public private(set) var drawingsRevision: Int = 0
    /// 深度 1 的撤销栈（D25：不跨画线会话保留，故**绝不落盘**）。
    /// **存引擎不存 DrawingSession** 的两条理由（D74）：
    ///   ① 撤销要在 `drawings` 上按**精确下标**操作，那是引擎的私有存储；
    ///   ② 入栈点必须与写入点同处 —— 四个写入 API 全在引擎里，放这儿「写了却忘了入栈」
    ///      在结构上不可能发生。放 UI 层则每个调用点都要记得入栈，1b-i 的 D56 已经证明
    ///      「靠调用方记得」是错的。
    /// ⚠️ 存储属性必须留在**类体本身**——同文件 extension（`:735` 起）不能新增存储属性（Swift 硬限制），
    ///    只能加计算属性/方法；本片其余撤销代码（`canUndoDrawing`/`recordDrawingUndoDelta` 等）仍留在
    ///    那个 extension 里，靠同文件 `private` 可见性访问这个字段。
    private var drawingUndoEntry: DrawingUndoEntry?
    /// D102：「一次动作」作用域的中间态。`nil` = 当前没有打开的作用域。
    /// ⚠️ 用**一个可选结构**而不是几个平行布尔/可选量 —— 「作用域没开却存着 defaultBefore」
    ///    这类坏状态因此不可表达。
    /// ⚠️ 存储属性同上一条理由必须留在**类体本身**——本包的 `performDrawingAction` /
    ///    `recordDrawingUndoDelta` 仍留在 `:745` 起的 extension 里，靠同文件 `private` 可见性访问。
    private struct DrawingActionScope {
        let tool: DrawingToolType?
        let defaultBefore: DrawingDefaultStyle
        let textDefaultBefore: DrawingTextDefaultStyle
        var delta: DrawingUndoEntry.DrawingsDelta?
        var aborted: Bool
    }
    private var drawingActionScope: DrawingActionScope?
    /// P1a Task 12（Z1）：加载来的完整有损画线集（含 unknownRaw 原始字节）。`drawings` 是其已知投影
    /// （`loadedDrawingsLossy.drawings`）。coordinator save 路径经 `loadedDrawingsLossy.reconciled(currentKnown:)`
    /// 重发，使加载 blob 里未识别（未来版本）的条穿过 autosave/resume-save/commit 全路径存活。
    public private(set) var loadedDrawingsLossy = LossyDrawingArray(elements: [])
    /// review-redesign Task 5 最小 shim + **Task 10 落地**：复盘 session 的工作画线集，供 coordinator
    /// 持久化净改动判定（`ReviewNetChange.changed(working: engine.reviewDrawings, committed:)`）读取，
    /// 也是复盘新画线的唯一写入面——`appendReviewDrawing`/`removeReviewDrawing`；`ChartContainerView`
    /// commit 路径经 `routeDrawingCommit` 按 `flow.mode == .review` 路由至此，不污染 committed `drawings`
    /// （committed `drawings` 在 review 中只读）。
    public private(set) var reviewDrawings: [DrawingObject] = []
    /// P1a Task 12（Z1）：复盘加载来的完整有损画线集（同 `loadedDrawingsLossy`，复盘侧）；`reviewDrawings`
    /// 是其已知投影。
    public private(set) var loadedReviewLossy = LossyDrawingArray(elements: [])
    /// P1a Task 12（Z1）：复盘加载来的隐藏原训练线 id 集（§11.5/D12）。save 路径原样传回，
    /// 不得被默认 `[]` 覆盖已加载的隐藏态（codex R11-high）。P5（D210）：`setReviewOriginalHidden` 与复盘撤销栈读写本数组。
    public private(set) var loadedReviewHiddenIds: [DrawingID] = []
    /// P5（D210）：复盘持久化状态版本号（`reviewDrawings` / `loadedReviewHiddenIds` 变更时递增），触发复盘工作态自动保存与重绘。
    public private(set) var reviewDrawingsRevision: Int = 0
    /// codex WB R7 finding 1：复盘加载来的 wrapper 顶层未知 key（原样字节，同 `loadedReviewHiddenIds`
    /// 范式）。save 路径原样传回、原样拼回磁盘，不得被默认 `[]` 覆盖已加载的未来数据。
    public private(set) var loadedReviewUnknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry] = []
    /// P1b-1a-ii D39：画线共享状态容器 —— 画线模式 / 工具 / pending 锚的**唯一真相**。
    /// 浮动钮（本期）与底栏画线工具栏（1a-iii）**共同消费**同一个实例；Coordinator 只读不存。
    /// **不变量**：`drawingSession.drawingModeActive == true` ⇔ 上下两面板 `interactionMode` 均为 `.drawing`
    /// （由 `beginDrawingSession` / `endDrawingSessionIfActive` 两个收口点维持，见 D45）。
    /// 会话是**局内瞬态**，不持久化；每局 `TrainingEngine.make` 新建 → 不会跨局泄漏。
    public let drawingSession = DrawingSession()
    /// 轨道 B2：局内实时生效的技术指标配置（随双入口同步读写，开局/恢复时从 SettingsStore 注入）。
    public var chartIndicatorConfig: ChartIndicatorConfig = .default {
        didSet {
            if oldValue.main.nakedMode && !chartIndicatorConfig.main.nakedMode {
                indicatorCycleState.mainMode = ChartIndicatorCycleState.initial(for: chartIndicatorConfig).mainMode
            }
            reconcileIndicatorCycleState()
        }
    }
    /// B2.6 §1.4: 局内点击轮播临时会话态（跨面板共享，配置变更时自动安全收敛）。
    public var indicatorCycleState: ChartIndicatorCycleState = ChartIndicatorCycleState.initial(for: .default)
    /// WP-A1：局内主图 K 线形态样式（仅作用于主图与放大镜视觉渲染，不影响真实 OHLC 撮合与读数）。
    public var candleGlyphStyle: CandleGlyphStyle = .default
    /// WP-A1b：局内副图柱状/连续形态样式。
    public var subChartBarStyle: SubChartBarStyle = .default
    /// WP-A2：局内图表主题皮肤。
    public var chartSkin: AppChartSkin = .default
    /// WP-A3：局内界面术语风格（仅非正常红绿盘皮肤下生效）。
    public var copySanitizationMode: CopySanitizationMode = .default

    public var effectiveChartIndicatorConfig: ChartIndicatorConfig {
        chartIndicatorConfig.applying(cycleState: indicatorCycleState)
    }

    public func reconcileIndicatorCycleState() {
        let reconciled = indicatorCycleState.reconciled(to: chartIndicatorConfig)
        if indicatorCycleState != reconciled {
            indicatorCycleState = reconciled
        }
    }

    /// B2.6 §1.4: 点击主图区域推进一档主图轮播（全叠加 → 单指标 → 裸K → 全叠加），跨面板同步。
    public func cycleMainIndicator() {
        reconcileIndicatorCycleState()
        var next = indicatorCycleState
        next.advanceMain(config: chartIndicatorConfig)
        if indicatorCycleState != next {
            indicatorCycleState = next
        }
    }

    /// B2.6 §1.4: 点击第 `configuredSlotIndex` 个配置的副图槽位推进其自选列表轮播，跨面板同步。
    public func cycleSubChartIndicator(configuredSlotIndex: Int) {
        reconcileIndicatorCycleState()
        var next = indicatorCycleState
        next.advanceSubSlot(configuredSlotIndex, config: chartIndicatorConfig)
        if indicatorCycleState != next {
            indicatorCycleState = next
        }
    }
    @Observable
    @MainActor
    final class ObservablePanelSlot {
        var state: PanelViewState?
        init(_ state: PanelViewState? = nil) {
            self.state = state
        }
    }

    /// 轨道 B2：非观测指标序列缓存（避免同帧/微操滑动重复全量重算）。
    @ObservationIgnored public var indicatorCache = PanelIndicatorCache()
    /// WP-A1：非观测平均 K 线增量缓存（保证 120Hz 滚动/缩放/十字星 O(1) 零分配视觉切片）。
    @ObservationIgnored public var heikinAshiCache = HeikinAshiCache()
    public private(set) var upperPanel: PanelViewState
    public private(set) var lowerPanel: PanelViewState
    @ObservationIgnored let extraPanelSlots: [PanelId: ObservablePanelSlot] = Dictionary(
        uniqueKeysWithValues: PanelId.allSlots.dropFirst(2).map { ($0, ObservablePanelSlot()) }
    )
    /// D1: session-scoped period order, pane display mode, active panel, and return-side preference.
    public private(set) var sessionPeriodOrder: [Period]
    public private(set) var paneMode: PaneDisplayMode
    public private(set) var activePanel: PanelId
    public private(set) var singlePaneReturnSide: PanelId
    public var sessionMultiGridConfig: MultiGridLayoutConfig
    public private(set) var multiGridWindowStartIndex: Int
    public private(set) var multiGridZoomRestoreState: MultiGridZoomRestoreState?
    public var isTemporarilyZoomedFromMultiGrid: Bool { multiGridZoomRestoreState != nil }
    public var padSubChartCapacityConfig: PadSubChartCapacityConfig = .default
    public var sessionGlobalPeriodOrderBaseline: [Period]?
    public var sessionGlobalMultiGridConfigBaseline: MultiGridLayoutConfig?
    public private(set) var periodStateRevision: Int = 0
    /// WP-A7：局内瞬态每面板分时模式（`.off` / `.oneDay` / `.fiveDay`），不进 AppDB，切换底层周期时自动归零。
    public private(set) var panelIntradayModes: [PanelId: IntradayChartMode] = [:]
    public private(set) var tradeOperations: [TradeOperation]

    public var visibleSinglePanePeriod: Period? {
        guard case .single(let panel) = paneMode else { return nil }
        return period(of: panel)
    }
    public var availableSessionPeriodOrder: [Period] {
        SessionPeriodPlanner.availableOrder(from: sessionPeriodOrder, allCandles: allCandles)
    }

    public var availablePeriodsInCurrentSet: Set<Period> {
        Set(allCandles.compactMap { $0.value.isEmpty ? nil : $0.key })
    }

    // 构造后不变量
    public let flow: TrainingFlowController
    public let allCandles: [Period: [KLineCandle]]
    public let fees: FeeSnapshot
    public let initialCapital: Double
    public let ledgerMode: LedgerSemanticMode
    public let playableStartTick: Int
    public internal(set) var lastForceCloseFailure: LedgerFailureReason?

    private let animators: (upper: DecelerationAnimator, lower: DecelerationAnimator)
    @ObservationIgnored private let decelerationDriverFactory: (@escaping @MainActor (CGFloat) -> Bool) -> FrameDriving
    @ObservationIgnored var extraAnimators: [PanelId: DecelerationAnimator] = [:]

    /// C8b：渲染路径缓存的最近 bounds（按面板）。`activateDrawingTool` 算 candleRange 复用
    /// （spec `activateDrawingTool` 签名无 bounds 参数 → 缓存，D1）。`@ObservationIgnored`：
    /// 渲染层 `recordRenderBounds` 写入不得触发观察重建（否则 updateUIView 写 → 重渲染循环）。
    @ObservationIgnored private var lastRenderedBounds: (upper: CGRect, lower: CGRect) = (.zero, .zero)
    @ObservationIgnored var extraRenderedBounds: [PanelId: CGRect] = [:]

    /// 顺位 3 pinch per-gesture 状态（设计 D6）：`.began` 捕获（base visibleCount, scaleAtBegan）；
    /// `.ended/.cancelled` 清空。scaleAtBegan 用于锁定点归一（D4，消 ±2% 死区）。
    @ObservationIgnored private var pinchBase:
        (upper: (base: Int, scaleAtBegan: CGFloat)?, lower: (base: Int, scaleAtBegan: CGFloat)?) = (nil, nil)
    @ObservationIgnored var extraPinchBase: [PanelId: (base: Int, scaleAtBegan: CGFloat)] = [:]

    /// 按周期记住的期望视野根数（ephemeral，随双指捏合更新；双屏竖滑留屏与切到短历史周期再切回时均保持各周期自身缩放偏好）。
    @ObservationIgnored private var preferredVisibleCountByPeriod: [Period: Int] = [:]

    /// R1b-wire（D9/D10）：进行中减速/bounce 的 numeric 边界 + 是否允许 overscroll（bounce=true/decel=false）。
    /// onUpdate 据此 floor（bounce 放最老边 overscroll）或 full（decel 硬停两边）clamp；interruptDeceleration 归一用。
    /// `@ObservationIgnored`：纯 numeric（无像素，D1）；endPan 写入不得触发观察重建（同 lastRenderedBounds）。
    struct ActiveDecel: Equatable, Sendable {
        let bounds: RenderStateBuilder.OffsetBounds
        let allowOverscroll: Bool
    }
    @ObservationIgnored private var activeBounds: (upper: ActiveDecel?, lower: ActiveDecel?) = (nil, nil)
    @ObservationIgnored var extraActiveBounds: [PanelId: ActiveDecel] = [:]

    /// R1b-drag（D1）：单指 drag 期**未阻尼累计意图位移**（raw）。`beginPan` seed=归一后 offset；
    /// `applyPanOffset` 累加；`endPan`/`cancelPan` 清 nil；`recordRenderBounds` resize 时重同步（E5）。
    /// `@ObservationIgnored`：纯 numeric（同 activeBounds 模式）。
    @ObservationIgnored private var dragRaw: (upper: CGFloat?, lower: CGFloat?) = (nil, nil)
    @ObservationIgnored var extraDragRaw: [PanelId: CGFloat] = [:]

    /// 横滑触边标识（`.min` 最新端 / `.max` 最老端），供统一触觉总开关派发单次轻震。
    public enum HorizontalBoundaryEdge: Equatable, Sendable {
        case min
        case max
    }

    /// D1.6.2 横滑惯性阻尼读取缝（默认 nil → 保持 0.94；UI Coordinator 注入读取动效设置 `0.94`/`0.9835`/`0.990`）。
    @ObservationIgnored public var horizontalFrictionProvider: (() -> CGFloat)?
    /// D1.6.2 横滑拖拽或惯性甩到左/右边界回弹时触发一次（同一边界不连震）。
    @ObservationIgnored public var onHorizontalBoundaryBounce: ((PanelId, HorizontalBoundaryEdge) -> Void)?
    @ObservationIgnored private var activeHorizontalOverscrollEdge: (upper: HorizontalBoundaryEdge?, lower: HorizontalBoundaryEdge?) = (nil, nil)
    @ObservationIgnored var extraHorizontalOverscrollEdge: [PanelId: HorizontalBoundaryEdge] = [:]

    /// 构造运行时引擎（D9 校验边界契约）。
    ///
    /// **`allCandles` 必须是已校验数据。** 训练组数据的「可恢复」校验（空 `[:]` / 缺 `.m3` /
    /// `c.period != key` / `.m3` 未覆盖 `maxTick`）是 **reader 层**的职责：`TrainingSetReader.read()`
    /// 与 `DefaultTrainingSetDataVerifier` 已对损坏/空数据抛 `AppError.trainingSet`，在 E6 构造本引擎
    /// **之前**就把可恢复错误呈现给用户。E6（顺位 4/5）必须只用 reader-已校验的 candle 构造引擎，
    /// 并 **重新校验**（而非信任）P5 缓存数据。
    ///
    /// 因此下方 `precondition`/`preconditionFailure` 是**末线不变量执行**：触发即表示 E6/调用方
    /// 违反「传入已校验数据」契约（程序 bug），与 `NormalFlow` 的 trap-on-caller-bug 同风格——
    /// 不是可恢复的运行时数据错误，故不 `throws`（spec init 非 throwing，modules L1607-1616）。
    ///
    /// **access = internal（final-R7-F1）：** `make` 是唯一 **public** 构造路径（校验全部数据派生不变量
    /// 并抛可恢复 `AppError`）。`init` 退为 internal trust-boundary（仅 `make`/`preview`/E6/`@testable` 测试
    /// 在模块内调用），杜绝「两条 public 路径、不同不变量」——外部无法绕过 `make` 造出 render-崩溃引擎。
    /// spec（modules L1591/1607）的 `init` 本就无 `public`，本改与之一致。
    init(
        flow: TrainingFlowController,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int,
        initialTick: Int? = nil,                       // R6-F1 resume：PendingTraining.globalTickIndex；nil→flow.initialTick
        initialCapital: Double,
        initialCashBalance: Double,
        initialPosition: PositionManager = .init(),
        initialMarkers: [TradeMarker] = [],
        initialDrawings: [DrawingObject] = [],
        initialDrawingsLossy: LossyDrawingArray? = nil,   // P1a Task 12（Z1）：加载来的完整有损集；nil=纯 initialDrawings 包装
        initialTradeOperations: [TradeOperation] = [],
        initialDrawdown: DrawdownAccumulator = .initial,
        initialUpperPeriod: Period = .m60,             // 默认上区 60m（plan v1.5 L777）；resume 传 PendingTraining.upperPeriod
        initialLowerPeriod: Period = .daily,            // 默认下区 日线；resume 传 PendingTraining.lowerPeriod
        initialSessionPeriodOrder: [Period]? = nil,
        initialPaneMode: PaneDisplayMode = .dual,
        initialActivePanel: PanelId = .lower,
        initialSinglePaneReturnSide: PanelId = .lower,
        initialMultiGridConfig: MultiGridLayoutConfig? = nil,
        initialMultiGridWindowStartIndex: Int? = nil,
        initialGlobalPeriodOrderBaseline: [Period]? = nil,
        initialGlobalMultiGridConfigBaseline: MultiGridLayoutConfig? = nil,
        ledgerMode: LedgerSemanticMode = .v2Legacy,
        playableStartTick: Int? = nil,
        decelerationDriverFactory: @escaping (@escaping @MainActor (CGFloat) -> Bool) -> FrameDriving = { onTick in
            RealFrameDriver(onTick: onTick)
        }
    ) {   // C8b/D5：可注入减速帧驱动（默认真实）
        // 前置不变量（NormalFlow 同风格：trap 调用方 bug，不防御 clamp）
        precondition(maxTick >= 0, "maxTick must be >= 0")
        // R4-F1：fail-fast flow/maxTick 契约，杜绝 TickEngine 静默 clamp 掩盖 record/训练组版本错位。
        precondition(flow.allowedTickRange.upperBound == maxTick,
                     "flow.allowedTickRange.upperBound (\(flow.allowedTickRange.upperBound)) must equal maxTick (\(maxTick))")
        let startTick = initialTick ?? flow.initialTick   // R6-F1：resume 传入则用之，否则 flow.initialTick
        precondition(flow.allowedTickRange.contains(startTick),
                     "resolved initialTick (\(startTick)) must be within allowedTickRange \(flow.allowedTickRange)")
        // R4-F2：原子时钟（v3 .m1 / v2 .m3）是规范驱动周期（reader 不变量：非空数据必含原子序列）；现价只来自原子序列。
        guard let (atomicPeriod, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              !atomic.isEmpty else {
            preconditionFailure("allCandles must contain a non-empty atomic (.m1 or .m3) driving series")
        }
        // R6-F2：原子序列必须覆盖到 maxTick（否则越界 tick 被 price clamp 成陈旧价）。
        // 用 >= 而非 ==：review 模式原子序列为训练组全集，末根 endGlobalIndex 可 > finalTick(=maxTick)。
        precondition(atomic.last!.endGlobalIndex >= maxTick,
                     "\(atomicPeriod.rawValue) 末根 endGlobalIndex (\(atomic.last!.endGlobalIndex)) must be >= maxTick (\(maxTick))")
        // final-R5-F1：原子时钟轴连续从 0（currentPrice 二分依赖）末线不变量。
        precondition(TrainingEngine.isContiguousAtomicAxis(atomic, period: atomicPeriod),
                     "\(atomicPeriod.rawValue) global tick axis must be contiguous from 0 (globalIndex==endGlobalIndex==index)")
        // final-R4-F2 + R9-F1：钱字段 finite + 非负末线不变量（与 make() 同强度；make 已对数据派生失败抛
        // 可恢复 AppError；直调 init = trust-boundary，非 finite/负值视为调用方 bug）。
        precondition(initialCapital.isFinite && initialCapital >= 0
                     && initialCashBalance.isFinite && initialCashBalance >= 0
                     && initialDrawdown.peakCapital.isFinite && initialDrawdown.peakCapital >= 0
                     && initialDrawdown.maxDrawdown.isFinite && initialDrawdown.maxDrawdown >= 0,
                     "money fields (capital/cash/drawdown) must be finite and non-negative")

        self.flow = flow
        self.allCandles = allCandles
        self.fees = flow.feeSnapshot                 // D1
        self.initialCapital = initialCapital
        self.ledgerMode = ledgerMode
        self.playableStartTick = Self.validatedPlayableStartTick(playableStartTick, flow: flow, startTick: startTick)

        self.tick = TickEngine(maxTick: maxTick, initialTick: startTick)  // D5（前置已保证 startTick 在范围内，无 clamp）
        self.position = initialPosition
        self.cashBalance = initialCashBalance
        let startPrice = TrainingEngine.price(in: allCandles, atTick: startTick)
        self.drawdown = LedgerKernel.seededDrawdown(
            initialCapital: initialCapital, initialCashBalance: initialCashBalance,
            initialPosition: initialPosition, markPrice: startPrice, initialDrawdown: initialDrawdown, mode: ledgerMode)
        self.markers = initialMarkers
        // P1a Task 12（Z1）：`loadedDrawingsLossy` = 携带的完整有损集（含 unknownRaw）；`drawings` 是其已知投影。
        // 用局部变量而非读回 `self.loadedDrawingsLossy`（@Observable 宏访问器需 self 全初始化后才可读）。
        // `try!`（codex whole-branch High fix，`encodeKnown` 现在 throws）：本 init 是 spec 规定的
        // trust-boundary（非 throwing，L88 上方注释——不可恢复的运行时数据错误不在此 throw，同风格
        // trap）。`initialDrawings` 此处恒为 `make()` 默认空数组或已解码（finite 保证）数据；此分支只在
        // `initialDrawingsLossy == nil` 时求值，生产 3 处调用点均传了非 nil `initialDrawingsLossy`
        // （resume/review 均走 DB 解码后的 lossy），故此路径实际不可能非有限值触发。
        let seededLossy = initialDrawingsLossy ?? (try! LossyDrawingArray(drawings: initialDrawings))
        self.loadedDrawingsLossy = seededLossy
        self.drawings = seededLossy.drawings
        self.tradeOperations = initialTradeOperations

        // D7：初始周期组合默认 上区 60m / 下区 日线（plan v1.5 L777）；resume 传入保存的组合（R6）。
        // visibleCount seed 80（顺位 3 D5；zoom ephemeral 不持久，resume 重建恒 80）。
        self.upperPanel = PanelViewState(period: initialUpperPeriod, interactionMode: .autoTracking,
                                         visibleCount: RenderStateBuilder.defaultVisibleCount,
                                         offset: 0, revision: 0)
        self.lowerPanel = PanelViewState(period: initialLowerPeriod, interactionMode: .autoTracking,
                                         visibleCount: RenderStateBuilder.defaultVisibleCount,
                                         offset: 0, revision: 0)
        let resolvedOrder = initialSessionPeriodOrder ?? PeriodPaneConfig.commonPreset
        self.sessionPeriodOrder = resolvedOrder
        self.paneMode = initialPaneMode
        let visiblePanels = initialPaneMode.visiblePanels
        self.activePanel = visiblePanels.contains(initialActivePanel)
            ? initialActivePanel
            : (visiblePanels.first ?? .upper)
        self.singlePaneReturnSide = [.upper, .lower].contains(initialSinglePaneReturnSide)
            ? initialSinglePaneReturnSide
            : .lower
        self.sessionMultiGridConfig = initialMultiGridConfig ?? .default
        self.sessionGlobalPeriodOrderBaseline = initialGlobalPeriodOrderBaseline
        self.sessionGlobalMultiGridConfigBaseline = initialGlobalMultiGridConfigBaseline
        let resolvedAvailable = SessionPeriodPlanner.availableOrder(from: resolvedOrder, allCandles: allCandles)
        let templateCellCount = initialPaneMode.multiGridTemplate?.cellCount ?? 2
        let maxStart = max(0, resolvedAvailable.count - templateCellCount)
        let clampedStart = min(max(0, initialMultiGridWindowStartIndex ?? 0), maxStart)
        self.multiGridWindowStartIndex = clampedStart
        self.decelerationDriverFactory = decelerationDriverFactory
        self.animators = (
            upper: DecelerationAnimator(makeDriver: decelerationDriverFactory),
            lower: DecelerationAnimator(makeDriver: decelerationDriverFactory))
        seedMultiGridSlotStatesIfNeeded(
            template: initialPaneMode.multiGridTemplate,
            availableOrder: resolvedAvailable,
            windowStartIndex: clampedStart,
            fallbackPeriod: initialUpperPeriod
        )
        // C8b：减速每帧 delta 必经 reducer offsetApplied（spec §C2 闸门 #2 F2，禁直写 offset）。
        // self 此时已全初始化（animators 为最后一个无默认值的存储属性；lastRenderedBounds 有默认值）。
        // R1b-wire（D9）：减速/bounce 每帧 delta 经 floor-or-full clamp（bounce floor 放 overscroll / decel full 硬停）。
        self.animators.upper.onUpdate = { [weak self] delta in self?.floorOrFullClampedOffsetDelta(delta, panel: .upper) }
        self.animators.lower.onUpdate = { [weak self] delta in self?.floorOrFullClampedOffsetDelta(delta, panel: .lower) }
        self.animators.upper.onBoundaryCrossed = { [weak self] isMaxEdge in
            self?.onHorizontalBoundaryBounce?(.upper, isMaxEdge ? .max : .min)
        }
        self.animators.lower.onBoundaryCrossed = { [weak self] isMaxEdge in
            self?.onHorizontalBoundaryBounce?(.lower, isMaxEdge ? .max : .min)
        }
    }

    /// `make` 的构造输入：工厂内部据此**先验 maxTick 再建 flow**，杜绝外部传入会 trap 的非法 flow——
    /// NormalFlow/ReplayFlow 的 `0...maxTick` 在 maxTick<0 时一读即 trap，而协议不暴露原始 maxTick，
    /// 无法不 trap 地预判（codex final-R8-F1）。maxTick 由此输入单一派生，结构上无 flow/maxTick 错位。
    public enum FlowInput {
        case normal(fees: FeeSnapshot, maxTick: Int)
        case review(record: TrainingRecord, startTick: Int)
        case replay(fees: FeeSnapshot, maxTick: Int)
    }

    /// E6 推荐的**可恢复**、**唯一 public** 构造路径（D9 / Stage6 codex final-F1/R7/R8）。
    ///
    /// 所有**数据派生**输入（FlowInput 的 maxTick/record + candle + resume `startTick` + 钱 + 面板）都来自
    /// reader/cache/PendingTraining 边界，可能空/陈旧/损坏。本工厂**内部建 flow（先验 maxTick）**并逐项
    /// 校验，失败抛 `AppError.trainingSet(.emptyData)`（`isRecoverable==true`，由 UI 呈现），而非让 `init`
    /// 末线 `precondition` 把数据错误变进程 trap。E6（顺位 4/5）经此构造 + 对 P5 缓存数据**重新校验**。
    public static func make(
        _ input: FlowInput,
        allCandles: [Period: [KLineCandle]],
        initialTick: Int? = nil,
        initialCapital: Double,
        initialCashBalance: Double,
        initialPosition: PositionManager = .init(),
        initialMarkers: [TradeMarker] = [],
        initialDrawings: [DrawingObject] = [],
        initialDrawingsLossy: LossyDrawingArray? = nil,   // P1a Task 12（Z1）：加载来的完整有损集
        initialTradeOperations: [TradeOperation] = [],
        initialDrawdown: DrawdownAccumulator = .initial,
        initialUpperPeriod: Period = .m60,
        initialLowerPeriod: Period = .daily,
        initialSessionPeriodOrder: [Period]? = nil,
        initialPaneMode: PaneDisplayMode = .dual,
        initialActivePanel: PanelId = .lower,
        initialSinglePaneReturnSide: PanelId = .lower,
        initialMultiGridConfig: MultiGridLayoutConfig? = nil,
        initialMultiGridWindowStartIndex: Int? = nil,
        initialGlobalPeriodOrderBaseline: [Period]? = nil,
        initialGlobalMultiGridConfigBaseline: MultiGridLayoutConfig? = nil,
        ledgerMode: LedgerSemanticMode = .v2Legacy,
        playableStartTick: Int? = nil
    ) throws -> TrainingEngine {
        // 内部建 flow，先验 maxTick>=0 —— 杜绝外部非法 flow 在读 allowedTickRange 时 trap（final-R8-F1）。
        let maxTick: Int
        let flow: TrainingFlowController
        switch input {
        case .normal(let fees, let mt):
            guard mt >= 0 else { throw AppError.trainingSet(.emptyData) }   // 损坏 maxTick
            maxTick = mt; flow = NormalFlow(fees: fees, maxTick: mt)
        case .replay(let fees, let mt):
            guard mt >= 0 else { throw AppError.trainingSet(.emptyData) }
            maxTick = mt; flow = ReplayFlow(feeSnapshotFromOriginal: fees, maxTick: mt)
        case .review(let record, let startTick):
            // codex plan-R3-F3：startTick 越界（损坏 record/metadata）→ 可恢复 trainingSet 错误，非 ClosedRange trap
            guard startTick >= 0, record.finalTick >= startTick else {
                throw AppError.trainingSet(.emptyData)
            }
            maxTick = record.finalTick
            flow = ReviewFlow(record: record, startTick: startTick)
        }
        // flow 由 validated maxTick 建成 → allowedTickRange 安全、无 flow/maxTick 错位（R4-F1 由构造保证）。
        // final-R9-F2：佣金率 finite + 非负——负率 + 免5关闭会让 TradeCalculator 算出负佣金/虚增购买力。
        // 统一查 flow.feeSnapshot（normal/replay 来自 input fees、review 来自 record.feeSnapshot）。
        guard flow.feeSnapshot.commissionRate.isFinite, flow.feeSnapshot.commissionRate >= 0 else {
            throw AppError.trainingSet(.emptyData)
        }
        guard let (atomicPeriod, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              !atomic.isEmpty else {
            throw AppError.trainingSet(.emptyData)            // 空 / 缺原子时钟驱动序列
        }
        guard let last = atomic.last, last.endGlobalIndex >= maxTick else {
            throw AppError.trainingSet(.emptyData)            // 原子序列未覆盖 maxTick（版本/数据残缺）
        }
        let startTick = initialTick ?? flow.initialTick
        guard flow.allowedTickRange.contains(startTick) else {
            throw AppError.trainingSet(.emptyData)            // 陈旧 resume tick 超出范围（训练组被替换）
        }
        // 原子全局 tick 轴必须连续从 0（第 i 根 globalIndex==endGlobalIndex==i）——`currentPrice` 二分
        // （取首个 endGlobalIndex>=tick）直接依赖此轴：有 gap（如 [0,10]）会把 tick 1..9 定到未来 candle
        // 污染总资金/收益率/回撤（codex final-R4/R5-F1）。这是 E5a 自己代码依赖的轴不变量。
        // 更深的内容校验（OHLC 有限 / warmup）属 reader 绑定的 TrainingSetDataVerifying，
        // 由 E6 构造前调用（其 verifyNonEmpty(reader:) 取 reader 非内存 dict，无法在此复用）。
        guard TrainingEngine.isContiguousAtomicAxis(atomic, period: atomicPeriod) else {
            throw AppError.trainingSet(.emptyData)            // 原子轴非连续（gap / 乱序 / period 错）
        }
        guard TrainingEngine.isStrictlyIncreasingAtomicDatetime(atomic) else {
            throw AppError.trainingSet(.emptyData)            // 原子序列 datetime 非严格递增（损坏 / 非 GRDB 源）
        }
        // 钱字段 finite + 非负——`startTotal`/`currentTotalCapital`/`returnRate`/drawdown 数学的前置；
        // resume 状态可能 NaN/Inf 污染（codex final-R4-F2）。
        guard initialCapital.isFinite, ledgerMode == .v3Versioned ? initialCapital > 0 : initialCapital >= 0,
              initialCashBalance.isFinite, initialCashBalance >= 0,
              initialDrawdown.peakCapital.isFinite, initialDrawdown.peakCapital >= 0,
              initialDrawdown.maxDrawdown.isFinite, initialDrawdown.maxDrawdown >= 0,
              playableStartTick.map({ $0 >= 0 && $0 <= startTick }) ?? true else {
            throw AppError.trainingSet(.emptyData)
        }
        // final-R6-F1：两个面板周期必须有非空 candle 数据——`buildRenderState` 读 `allCandles[panel.period]!`
        // （modules L1441 强解包），缺数据会崩。E5a 自身「面板↔candle」状态一致性。
        guard let up = allCandles[initialUpperPeriod], !up.isEmpty,
              let low = allCandles[initialLowerPeriod], !low.isEmpty else {
            throw AppError.trainingSet(.emptyData)            // 面板周期无 candle 数据
        }
        return TrainingEngine(
            flow: flow, allCandles: allCandles, maxTick: maxTick, initialTick: initialTick,
            initialCapital: initialCapital, initialCashBalance: initialCashBalance,
            initialPosition: initialPosition, initialMarkers: initialMarkers,
            initialDrawings: initialDrawings, initialDrawingsLossy: initialDrawingsLossy,
            initialTradeOperations: initialTradeOperations,
            initialDrawdown: initialDrawdown,
            initialUpperPeriod: initialUpperPeriod,
            initialLowerPeriod: initialLowerPeriod,
            initialSessionPeriodOrder: initialSessionPeriodOrder,
            initialPaneMode: initialPaneMode,
            initialActivePanel: initialActivePanel,
            initialSinglePaneReturnSide: initialSinglePaneReturnSide,
            initialMultiGridConfig: initialMultiGridConfig,
            initialMultiGridWindowStartIndex: initialMultiGridWindowStartIndex,
            initialGlobalPeriodOrderBaseline: initialGlobalPeriodOrderBaseline,
            initialGlobalMultiGridConfigBaseline: initialGlobalMultiGridConfigBaseline,
            ledgerMode: ledgerMode, playableStartTick: playableStartTick)
    }

    // MARK: - 派生 accessor（只读纯值计算属性；买卖可用门见 E5b / D4）

    /// 现价：`tick.globalTickIndex` 处的 `markPrice`（D2 / codex R4-F2）。
    public var currentPrice: Double {
        markPrice(atTick: tick.globalTickIndex)
    }

    /// review-redesign Task 6：复盘引擎播种 `reviewDrawings`（committed 基线 或 resume 的 working 画线集）
    /// 的生产入口（由 coordinator `buildReviewEngine` 调用）。Task 5 的 `setReviewDrawingsForTesting`
    /// 仅 DEBUG 测试专用，本方法是唯一生产路径。Task 10 补真实画线路由（appendReviewDrawing 等）后仍保留
    /// 本 setter 作初始播种入口。**P1a Task 12（Z1）**：携带完整有损集 + 加载来的隐藏 id 集（`hiddenIds`），
    /// 使 save 路径（`persistReviewWorkingIfChanged`/`commitReview`）能经 `loadedReviewLossy.reconciled(currentKnown:)`
    /// 重发，保住加载 blob 里未识别的条 + 原样传回 hiddenIds（不覆盖成 `[]`，codex R11-high）。
    func setReviewLossy(_ l: LossyDrawingArray, hiddenIds: [DrawingID] = [],
                        unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry] = []) {
        loadedReviewLossy = l
        loadedReviewHiddenIds = hiddenIds
        loadedReviewUnknownTopLevel = unknownTopLevel
        reviewDrawings = l.drawings
        clearDrawingUndoStack()
        reviewDrawingsRevision += 1
    }
    /// 兼容旧调用（纯已知，无 unknownRaw/hiddenIds）：包成 lossy 走 `setReviewLossy` 唯一实现。
    func setReviewDrawings(_ ds: [DrawingObject]) throws { setReviewLossy(try LossyDrawingArray(drawings: ds)) }

    /// 规范 mark price（Task 9 收口）：global tick `t` 处 `.m3` 收盘价，越界 clamp 到端根、非 nil。
    /// `currentPrice`／`ReviewLedger.state` 的 `markPriceAtTick`／finalize 三处共用同一入口，杜绝重复实现漂移。
    public func markPrice(atTick t: Int) -> Double {
        TrainingEngine.price(in: allCandles, atTick: t)
    }

    /// 本局实时总资金 = 现金 + 持仓市值（plan v1.5 L914）。
    public var currentTotalCapital: Double {
        cashBalance + Double(position.shares) * currentPrice
    }

    /// 持仓成本（plan v1.5 L909）。
    public var holdingCost: Double { position.holdingCost }

    /// 本局至今净收益率（plan v1.5 L917）。
    public var returnRate: Double {
        if ledgerMode == .v3Versioned { return versionedReturnRate }
        return initialCapital == 0 ? 0 : (currentTotalCapital - initialCapital) / initialCapital
    }

    /// 最大回撤：透传 accumulator —— **非负绝对额，单位元**，运行时形态（modules L510/L1636）。
    /// 注意：`TrainingRecord.maxDrawdown` 是比率（如 -0.12），由 E6 finalize 换算（modules L537-538，D3）；
    /// 本 accessor 不做换算，调用方勿当比率使用。
    public var maxDrawdown: Double { drawdown.maxDrawdown }

    /// 当前持仓档位 X/5（0...5），read-only computed（RFC §4.4b / §4.1）。
    /// 基准 = 持仓市值 / 当前总资金（与顶栏「总资金 = 现金 + 持仓市值」同口径，plan v1.5 L914），
    /// round（四舍五入）非 floor（反映用户意图档位）。**派生非状态**：每次从 live 状态算
    /// （buy 以总资金、sell 以持仓为基准，无单一持久 tier 字段）。顺位 7 顶栏「仓位 X/5」显示。
    /// **非有限守卫（codex plan R1）**：`shares × price` 在极端有限价下可溢出至 inf → `inf/inf=NaN`，
    /// `Int(NaN)` 会 trap 崩溃。`total > 0` 不挡 `+inf`（inf>0 为真），故须显式 `isFinite` 守卫
    /// （与 `forceCloseOnEnd` 的 `price.isFinite`、init 的 finite money 前置同风格）→ 退化 0/5 不崩。
    public var currentPositionTier: Int {
        LedgerKernel.computePositionTier(holdingValue: Double(position.shares) * currentPrice, total: currentTotalCapital)
    }

    /// 严格估值可用时的 UI 仓位档位；估值不可用时返回 `nil`（呈现 `"—"` 而非误导性 `0/5`）。
    public var availablePositionTier: Int? {
        guard case .finite(let total) = currentEquityValuation, total >= 0 else { return nil }
        return LedgerKernel.computePositionTier(holdingValue: Double(position.shares) * currentPrice, total: total)
    }

    /// 当前实时估值与下单价均有限且正（UI 交易按钮/快捷键/买卖框 fail-closed 门）。
    public var hasFiniteTradeValuation: Bool {
        guard currentPrice.isFinite, currentPrice > 0 else { return false }
        if case .finite = currentEquityValuation {
            return true
        }
        return false
    }

    // MARK: - 动作可用性门（E5b / D1）

    /// 买入按钮可用：当前模式允许交易 **且** fee-aware 至少能买 1 手（RFC-A D3）。
    public var buyEnabled: Bool {
        guard flow.canBuySell() else { return false }
        // RFC-A：能买至少 1 手即使能（fee-aware）。
        return TradeCalculator.maxBuyableShares(cash: cashBalance, price: currentPrice, fees: fees)
            >= TradeCalculator.shareLotSize
    }

    /// 卖出按钮可用：当前模式允许交易 **且** 有持仓（plan v1.5 L733 空仓灰置）。
    public var sellEnabled: Bool {
        flow.canBuySell() && position.shares > 0
    }

    // MARK: - 周期组合切换（E5b / D8）

    // MARK: - D1 周期顺序 / 单双屏切换 / 活跃面板（红框）

    private var requiredDrawingPanels: [PanelId] {
        paneMode.visiblePanels
    }

    private func armRequiredPanelsForDrawing(_ tool: DrawingToolType) {
        for panel in requiredDrawingPanels {
            armPanelForDrawing(tool, panel: panel)
        }
    }

    private func areRequiredPanelsArmedForDrawing() -> Bool {
        requiredDrawingPanels.allSatisfy { isDrawingActive(on: $0) }
    }

    public func intradayMode(of panel: PanelId) -> IntradayChartMode {
        panelIntradayModes[panel] ?? .off
    }

    public func setIntradayMode(_ mode: IntradayChartMode, for panel: PanelId) {
        let resolvedPanel = paneMode.visiblePanels.contains(panel) ? panel : activePanel
        let previous = intradayMode(of: resolvedPanel)
        guard previous != mode else { return }
        if mode == .off {
            panelIntradayModes.removeValue(forKey: resolvedPanel)
        } else {
            panelIntradayModes[resolvedPanel] = mode
            if drawingSession.drawingModeActive {
                endDrawingSessionIfActive()
            }
        }
        stopDecelerationIfInstantiated(for: resolvedPanel)
        periodStateRevision &+= 1
    }

    public func cycleIntradayMode(for panel: PanelId) {
        let resolvedPanel = paneMode.visiblePanels.contains(panel) ? panel : activePanel
        setIntradayMode(intradayMode(of: resolvedPanel).nextCycleMode, for: resolvedPanel)
    }

    public func effectiveStepPeriod(for panel: PanelId) -> Period {
        if intradayMode(of: panel).isActive,
           let atomic = TrainingSetPeriodSemantics.resolveAtomicPeriod(in: allCandles) {
            return atomic
        }
        return period(of: panel)
    }

    private func clearIntradayMode(for panel: PanelId) {
        panelIntradayModes.removeValue(forKey: panel)
    }

    public func setActivePanel(_ panel: PanelId) {
        guard paneMode.isMultiPanel,
              paneMode.visiblePanels.contains(panel),
              activePanel != panel else { return }
        activePanel = panel
        periodStateRevision &+= 1
    }

    @discardableResult
    public func togglePaneMode(for panel: PanelId) -> PaneToggleOutcome {
        let available = availableSessionPeriodOrder
        switch paneMode {
        case .dual:
            return enterSinglePane(panel)
        case .single(let visiblePanel):
            if let restore = multiGridZoomRestoreState {
                return restoreFromMultiGridTemporaryZoom(restore, currentVisiblePanel: visiblePanel)
            }
            return returnToDualPane(from: visiblePanel, available: available)
        case .multiGrid(let template):
            return enterMultiGridTemporaryZoom(panel, from: template)
        }
    }

    public func canSelectSinglePanePeriod(_ target: Period) -> Bool {
        guard case .single(let visiblePanel) = paneMode else { return false }
        guard availableSessionPeriodOrder.contains(target) else { return false }
        guard !(allCandles[target] ?? []).isEmpty else { return false }
        if intradayMode(of: visiblePanel).isActive && target == period(of: visiblePanel) {
            return true
        }
        if isTemporarilyZoomedFromMultiGrid || (visiblePanel != .upper && visiblePanel != .lower) {
            return target != period(of: visiblePanel)
        }
        return resolvedSinglePanePair(visiblePanel: visiblePanel, target: target) != nil
    }

    public func selectSinglePanePeriod(_ target: Period) {
        guard case .single(let visiblePanel) = paneMode else { return }
        guard availableSessionPeriodOrder.contains(target) else { return }
        guard !(allCandles[target] ?? []).isEmpty else { return }
        if intradayMode(of: visiblePanel).isActive && target == period(of: visiblePanel) {
            setIntradayMode(.off, for: visiblePanel)
            return
        }
        clearIntradayMode(for: visiblePanel)
        if isTemporarilyZoomedFromMultiGrid || (visiblePanel != .upper && visiblePanel != .lower) {
            commitSingleVisiblePanelPeriodChange(panel: visiblePanel, target: target)
            return
        }
        guard let next = resolvedSinglePanePair(visiblePanel: visiblePanel, target: target) else { return }
        commitPeriodPairChange(nextUpper: next.upper, nextLower: next.lower)
    }

    func resolvedSinglePanePair(visiblePanel: PanelId, target: Period) -> (upper: Period, lower: Period)? {
        let available = availableSessionPeriodOrder
        let currentVisible = period(of: visiblePanel)
        guard target != currentVisible else { return nil }
        let hiddenPanel: PanelId = (visiblePanel == .upper) ? .lower : .upper
        let currentHidden = period(of: hiddenPanel)
        let desiredHidden: Period
        if available.count < 2 {
            desiredHidden = target
        } else if currentHidden == target {
            desiredHidden = SessionPeriodPlanner.adjacentNeighbor(to: target, in: available)
        } else {
            desiredHidden = currentHidden
        }
        let nextUpper = (visiblePanel == .upper) ? target : desiredHidden
        let nextLower = (visiblePanel == .upper) ? desiredHidden : target
        return (nextUpper, nextLower)
    }

    // 与 switchPeriodCombo 末尾保持同步（DrawingGestureSourceGuardTests 要求 switchPeriodCombo 内联 D31 切片）。
    private func commitPeriodPairChange(nextUpper: Period, nextLower: Period) {
        guard nextUpper != upperPanel.period || nextLower != lowerPanel.period else { return }
        if drawingSession.isTextEditingActive {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()
        if nextUpper != upperPanel.period {
            clearIntradayMode(for: .upper)
            upperPanel.period = nextUpper
            _ = upperPanel.reduce(.periodComboSwitched)
            resetOffsetAfterAutoTracking(.upper)
            reconcileVisibleCountForCurrentPeriod(.upper)
        }
        if nextLower != lowerPanel.period {
            clearIntradayMode(for: .lower)
            lowerPanel.period = nextLower
            _ = lowerPanel.reduce(.periodComboSwitched)
            resetOffsetAfterAutoTracking(.lower)
            reconcileVisibleCountForCurrentPeriod(.lower)
        }
        periodStateRevision &+= 1
        restoreDrawingSessionAfterPeriodChange()
    }

    private func enterSinglePane(_ panel: PanelId) -> PaneToggleOutcome {
        let previousVisible = paneMode.visiblePanels
        let hidden: PanelId = (panel == .upper) ? .lower : .upper
        if drawingSession.activeTextEdit?.panel == hidden {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopDecelerationIfInstantiated(for: hidden)
        setActiveBounds(nil, panel: hidden)
        cleanupHiddenSlots(previousVisible: previousVisible, nextVisible: [panel], clearRenderedBounds: false)
        paneMode = .single(panel)
        activePanel = panel
        singlePaneReturnSide = panel
        periodStateRevision &+= 1
        drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)
        return .switched(.single(panel))
    }

    private func returnToDualPane(from visiblePanel: PanelId, available: [Period]) -> PaneToggleOutcome {
        guard available.count >= 2 else {
            if paneMode != .single(.upper) || activePanel != .upper || singlePaneReturnSide != .upper {
                paneMode = .single(.upper)
                activePanel = .upper
                singlePaneReturnSide = .upper
                periodStateRevision &+= 1
                drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)
            }
            return .stayedSingleOnlyOnePeriod
        }
        let currentVisiblePeriod = period(of: visiblePanel)
        guard let pairing = SessionPeriodPlanner.pairForReturningToDual(
            currentPeriod: currentVisiblePeriod,
            preferredSide: singlePaneReturnSide,
            order: available
        ) else {
            return .stayedSingleOnlyOnePeriod
        }
        let upperChanged = pairing.pair.upper != upperPanel.period
        let lowerChanged = pairing.pair.lower != lowerPanel.period
        let visibleChanged = (pairing.landedPanel != visiblePanel) ||
            (pairing.landedPanel == .upper ? upperChanged : lowerChanged)
        if drawingSession.isTextEditingActive && (upperChanged || lowerChanged) {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        let previousVisible = paneMode.visiblePanels
        if upperChanged {
            resetPanelForDualReturn(.upper, newPeriod: pairing.pair.upper)
        }
        if lowerChanged {
            resetPanelForDualReturn(.lower, newPeriod: pairing.pair.lower)
        }
        cleanupHiddenSlots(previousVisible: previousVisible, nextVisible: [.upper, .lower], clearRenderedBounds: false)
        paneMode = .dual
        activePanel = pairing.landedPanel
        singlePaneReturnSide = pairing.landedPanel
        periodStateRevision &+= 1
        drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)
        rearmDrawingAfterReturningToDual(visibleChanged: visibleChanged)
        return .switched(.dual)
    }

    private func resetPanelForDualReturn(_ panel: PanelId, newPeriod: Period) {
        stopDecelerationIfInstantiated(for: panel)
        setActiveBounds(nil, panel: panel)
        setPanelPeriod(newPeriod, panel: panel)
        _ = reduce(.periodComboSwitched, on: panel)
        resetOffsetAfterAutoTracking(panel)
        reconcileVisibleCountForCurrentPeriod(panel)
    }

    private func rearmDrawingAfterReturningToDual(visibleChanged: Bool) {
        guard drawingSession.drawingModeActive, let tool = drawingSession.activeDrawingTool else { return }
        if visibleChanged {
            drawingSession.clearPreviewSources()
            let hasPending = !drawingSession.pendingAnchors.isEmpty
                || drawingSession.isPolylineDraftActive
                || !drawingSession.pendingRedoAnchors.isEmpty
            if hasPending {
                drawingSession.discardPendingAnchors()
            }
            drawingSession.endNodeDrag()
            drawingSession.clearSelection()
        }
        // Arm any visible panel that already has valid non-zero bounds; a newly mounted
        // panel with zero bounds will auto-arm inside recordRenderBounds once laid out.
        armVisiblePanelsIfActive(tool: tool, panels: paneMode.visiblePanels)
    }

    func armVisiblePanelsIfActive(tool: DrawingToolType, panels: [PanelId]) {
        for targetPanel in panels {
            let b = renderBounds(targetPanel)
            if b.width > 0, b.height > 0, !isDrawingActive(on: targetPanel) {
                armPanelForDrawing(tool, panel: targetPanel)
            }
        }
    }

    public func applySessionPeriodOrder(_ desiredOrder: [Period]) {
        let baseState = sessionPeriodPaneState
        let resolved = SessionPeriodPlanner.reconcileAfterOrderChange(
            newOrder: desiredOrder,
            currentState: baseState,
            upper: upperPanel.period,
            lower: lowerPanel.period,
            allCandles: allCandles
        )
        multiGridZoomRestoreState = nil
        applyReconciledPeriodPaneState(resolved)
    }

    public func resetSessionPeriodOrderToGlobal(_ globalConfig: PeriodPaneConfig) {
        let resolved = SessionPeriodPlanner.resolveInitialSessionState(
            config: globalConfig,
            multiGridConfig: sessionMultiGridConfig,
            allCandles: allCandles,
            savedPending: nil,
            isResume: false,
            fallbackUpper: upperPanel.period,
            fallbackLower: lowerPanel.period
        )
        multiGridZoomRestoreState = nil
        applyReconciledPeriodPaneState(resolved)
    }

    private func applyReconciledPeriodPaneState(
        _ resolved: (state: SessionPeriodPaneState, upper: Period, lower: Period)
    ) {
        let previousVisible = paneMode.visiblePanels
        let upperChanged = resolved.upper != upperPanel.period
        let lowerChanged = resolved.lower != lowerPanel.period
        let orderChanged = resolved.state.periodOrder != sessionPeriodOrder
        let modeChanged = resolved.state.paneMode != paneMode
        let activeChanged = resolved.state.activePanel != activePanel
        let returnSideChanged = resolved.state.singlePaneReturnSide != singlePaneReturnSide
        let resolvedStart = resolved.state.multiGridWindowStartIndex ?? multiGridWindowStartIndex
        let startChanged = resolvedStart != multiGridWindowStartIndex

        var multiGridSlotPeriods: [PanelId: Period] = [:]
        var multiGridSlotsChanged = false
        if let template = resolved.state.paneMode.multiGridTemplate {
            let available = SessionPeriodPlanner.availableOrder(
                from: resolved.state.periodOrder,
                allCandles: allCandles
            )
            multiGridSlotPeriods = SessionPeriodPlanner.resolvedSlotPeriods(
                template: template,
                availableOrder: available,
                windowStartIndex: resolvedStart,
                fallbackPeriod: resolved.upper
            )
            for panel in template.panelIds {
                if let p = multiGridSlotPeriods[panel], p != period(of: panel) {
                    multiGridSlotsChanged = true
                }
            }
        }

        guard upperChanged || lowerChanged || orderChanged || modeChanged
                || activeChanged || returnSideChanged || startChanged || multiGridSlotsChanged else {
            return
        }
        let anyPeriodChanged = upperChanged || lowerChanged || multiGridSlotsChanged
        if drawingSession.isTextEditingActive && (anyPeriodChanged || modeChanged) {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        if anyPeriodChanged || modeChanged {
            stopAllDeceleration()
        }
        cleanupHiddenSlots(
            previousVisible: previousVisible,
            nextVisible: resolved.state.paneMode.visiblePanels,
            clearRenderedBounds: modeChanged
        )
        if let template = resolved.state.paneMode.multiGridTemplate {
            for panel in template.panelIds {
                if let nextPeriod = multiGridSlotPeriods[panel], nextPeriod != period(of: panel) || panel == .upper && upperChanged || panel == .lower && lowerChanged {
                    setPanelPeriod(nextPeriod, panel: panel)
                    _ = reduce(.periodComboSwitched, on: panel)
                    resetOffsetAfterAutoTracking(panel)
                    reconcileVisibleCountForCurrentPeriod(panel)
                }
            }
            if template.cellCount == 1, lowerChanged {
                setPanelPeriod(resolved.lower, panel: .lower)
                _ = reduce(.periodComboSwitched, on: .lower)
                resetOffsetAfterAutoTracking(.lower)
                reconcileVisibleCountForCurrentPeriod(.lower)
            }
        } else {
            if upperChanged {
                clearIntradayMode(for: .upper)
                upperPanel.period = resolved.upper
                _ = upperPanel.reduce(.periodComboSwitched)
                resetOffsetAfterAutoTracking(.upper)
                reconcileVisibleCountForCurrentPeriod(.upper)
            }
            if lowerChanged {
                clearIntradayMode(for: .lower)
                lowerPanel.period = resolved.lower
                _ = lowerPanel.reduce(.periodComboSwitched)
                resetOffsetAfterAutoTracking(.lower)
                reconcileVisibleCountForCurrentPeriod(.lower)
            }
        }
        sessionPeriodOrder = resolved.state.periodOrder
        paneMode = resolved.state.paneMode
        let visiblePanels = paneMode.visiblePanels
        activePanel = visiblePanels.contains(resolved.state.activePanel)
            ? resolved.state.activePanel
            : (visiblePanels.first ?? .upper)
        singlePaneReturnSide = [.upper, .lower].contains(resolved.state.singlePaneReturnSide)
            ? resolved.state.singlePaneReturnSide
            : .lower
        if let nextConfig = resolved.state.multiGridConfig {
            sessionMultiGridConfig = nextConfig
        }
        if let nextPeriodBaseline = resolved.state.globalPeriodOrderBaseline {
            sessionGlobalPeriodOrderBaseline = nextPeriodBaseline
        }
        if let nextGridBaseline = resolved.state.globalMultiGridConfigBaseline {
            sessionGlobalMultiGridConfigBaseline = nextGridBaseline
        }
        multiGridWindowStartIndex = resolvedStart
        periodStateRevision &+= 1

        drawingSession.reconcileVisiblePanels(visiblePanels)
        if drawingSession.drawingModeActive {
            if anyPeriodChanged || modeChanged {
                restoreDrawingSessionAfterPeriodChange()
            } else if paneMode.isMultiPanel, let tool = drawingSession.activeDrawingTool {
                for targetPanel in visiblePanels {
                    let b = renderBounds(targetPanel)
                    if b.width > 0, b.height > 0, !isDrawingActive(on: targetPanel) {
                        armPanelForDrawing(tool, panel: targetPanel)
                    }
                }
            }
        }
    }

    internal func previewSingleSlotState(for panel: PanelId, nextPeriod: Period) -> PanelViewState {
        let current = panelState(for: panel)
        guard nextPeriod != current.period else { return current }
        var mode = current.interactionMode
        var offset: CGFloat = current.offset
        switch mode {
        case .autoTracking:
            offset = 0
        case .freeScrolling:
            mode = .autoTracking
            offset = 0
        case .drawing:
            offset = 0
        }
        var visibleCount = preferredVisibleCountByPeriod[nextPeriod] ?? effectiveVisibleCount(current)
        if let revealed = revealedCandleCount(for: nextPeriod) {
            let maxAllowed = PinchZoomModel.effectiveMaxVisibleCount(revealedCount: revealed)
            visibleCount = min(visibleCount, maxAllowed)
        }
        return PanelViewState(
            period: nextPeriod,
            interactionMode: mode,
            visibleCount: visibleCount,
            offset: offset,
            revision: current.revision
        )
    }

    /// 只读计算若沿指定方向切换周期后的面板视图状态副本（零副作用、零领域事件，供交互拖拽预览快照使用）。
    public func previewPanelStatesAfterStep(_ direction: PeriodDirection) -> (upper: PanelViewState, lower: PanelViewState)? {
        let next: (upper: Period, lower: Period)
        switch paneMode {
        case .dual:
            guard let pair = SessionPeriodPlanner.stepDual(
                currentUpper: upperPanel.period,
                currentLower: lowerPanel.period,
                direction: direction,
                order: sessionPeriodOrder,
                allCandles: allCandles
            ) else { return nil }
            next = (pair.upper, pair.lower)
        case .single(let visiblePanel):
            guard let target = SessionPeriodPlanner.stepSingle(
                current: period(of: visiblePanel),
                direction: direction,
                order: sessionPeriodOrder,
                allCandles: allCandles
            ),
                  let resolved = resolvedSinglePanePair(visiblePanel: visiblePanel, target: target) else { return nil }
            next = resolved
        case .multiGrid:
            return nil
        }
        guard next.upper != upperPanel.period || next.lower != lowerPanel.period else { return nil }

        var previewUpper = previewSingleSlotState(for: .upper, nextPeriod: next.upper)
        var previewLower = previewSingleSlotState(for: .lower, nextPeriod: next.lower)
        if let migration = captureDualSurvivingMigration(nextUpper: next.upper, nextLower: next.lower) {
            let clampedVisible: Int
            if let revealed = revealedCandleCount(for: migration.survivingPeriod) {
                clampedVisible = min(migration.visibleCount, PinchZoomModel.effectiveMaxVisibleCount(revealedCount: revealed))
            } else {
                clampedVisible = migration.visibleCount
            }
            let preserveOffset = migration.wasFreeScrolling || (migration.wasDrawing && migration.offset != 0)
            let destOffset = preserveOffset ? migration.offset : 0
            let previewState = previewSingleSlotState(
                for: migration.destinationPanel,
                nextPeriod: migration.survivingPeriod
            )
            let destMode: ChartInteractionMode = preserveOffset ? .freeScrolling : previewState.interactionMode
            let destState = PanelViewState(
                period: migration.survivingPeriod,
                interactionMode: destMode,
                visibleCount: clampedVisible,
                offset: destOffset,
                revision: panelState(migration.destinationPanel).revision
            )
            if migration.destinationPanel == .upper {
                previewUpper = destState
            } else {
                previewLower = destState
            }
        }
        return (previewUpper, previewLower)
    }

    /// 单指竖滑切换周期：按本局自定义 `sessionPeriodOrder` 滑动（不强制 upper < lower）。
    /// - 边界 / 非相邻或无数据 → no-op（不碰 pending 锚）。
    /// - 命中且周期真变 → 切面板周期 + 派发 `.periodComboSwitched` + offset 归零 + 画线善后。
    public func switchPeriodCombo(direction: PeriodDirection) {
        guard let next = resolvePeriodComboStepPair(direction: direction) else { return }
        // D31 判据与 .periodComboSwitched 保持在函数体内以满足 DrawingGestureSourceGuardTests 静态切片。
        guard next.upper != upperPanel.period || next.lower != lowerPanel.period else { return }
        if drawingSession.isTextEditingActive {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()
        let migration = captureDualSurvivingMigration(nextUpper: next.upper, nextLower: next.lower)
        if next.upper != upperPanel.period {
            clearIntradayMode(for: .upper)
            upperPanel.period = next.upper
            _ = upperPanel.reduce(.periodComboSwitched)
            resetOffsetAfterAutoTracking(.upper)
            reconcileVisibleCountForCurrentPeriod(.upper)
        }
        if next.lower != lowerPanel.period {
            clearIntradayMode(for: .lower)
            lowerPanel.period = next.lower
            _ = lowerPanel.reduce(.periodComboSwitched)
            resetOffsetAfterAutoTracking(.lower)
            reconcileVisibleCountForCurrentPeriod(.lower)
        }
        if let migration {
            applyDualSurvivingMigration(migration)
        }
        periodStateRevision &+= 1
        restoreDrawingSessionAfterPeriodChange()
    }

    private struct DualSurvivingViewportMigration {
        let destinationPanel: PanelId
        let enteringPanel: PanelId
        let survivingPeriod: Period
        let visibleCount: Int
        let offset: CGFloat
        let wasFreeScrolling: Bool
        let wasDrawing: Bool
    }

    private func captureDualSurvivingMigration(
        nextUpper: Period,
        nextLower: Period
    ) -> DualSurvivingViewportMigration? {
        guard case .dual = paneMode else { return nil }
        let sourcePanel: PanelId
        let destinationPanel: PanelId
        let enteringPanel: PanelId
        if nextUpper == lowerPanel.period && nextLower != lowerPanel.period {
            sourcePanel = .lower
            destinationPanel = .upper
            enteringPanel = .lower
        } else if nextLower == upperPanel.period && nextUpper != upperPanel.period {
            sourcePanel = .upper
            destinationPanel = .lower
            enteringPanel = .upper
        } else {
            return nil
        }
        let sourceState = panelState(sourcePanel)
        return DualSurvivingViewportMigration(
            destinationPanel: destinationPanel,
            enteringPanel: enteringPanel,
            survivingPeriod: sourceState.period,
            visibleCount: effectiveVisibleCount(sourceState),
            offset: sourceState.offset,
            wasFreeScrolling: sourceState.interactionMode == .freeScrolling,
            wasDrawing: drawingSession.drawingModeActive
        )
    }

    private func applyDualSurvivingMigration(_ migration: DualSurvivingViewportMigration) {
        let clampedVisible: Int
        if let revealed = revealedCandleCount(for: migration.survivingPeriod) {
            let maxAllowed = PinchZoomModel.effectiveMaxVisibleCount(revealedCount: revealed)
            clampedVisible = min(migration.visibleCount, maxAllowed)
        } else {
            clampedVisible = migration.visibleCount
        }
        preferredVisibleCountByPeriod[migration.survivingPeriod] = clampedVisible

        let preserveOffset = migration.wasFreeScrolling || (migration.wasDrawing && migration.offset != 0)
        if preserveOffset {
            // .autoTracking 下的 .zoomApplied 会强制把 offset 归零，必须先进入 .freeScrolling。
            _ = reduce(.panStarted, on: migration.destinationPanel)
            _ = reduce(.zoomApplied(visibleCount: clampedVisible, offset: migration.offset), on: migration.destinationPanel)
            normalizeOffsetForCurrentBounds(panel: migration.destinationPanel)
            _ = reduce(.panStarted, on: migration.enteringPanel)
            propagateLinkage(fromLeader: migration.destinationPanel)
            normalizeOffsetForCurrentBounds(panel: migration.enteringPanel)
        } else if effectiveVisibleCount(panelState(migration.destinationPanel)) != clampedVisible {
            _ = reduce(.zoomApplied(visibleCount: clampedVisible, offset: 0), on: migration.destinationPanel)
        }
    }

    /// D31（P1b-1a-iv）：周期切换**真的变了**之后的画线会话善后（周期未变时绝不被调用）。
    private func restoreDrawingSessionAfterPeriodChange() {
        drawingSession.clearPreviewSources()
        guard drawingSession.drawingModeActive, let tool = drawingSession.activeDrawingTool else { return }
        if !drawingSession.pendingAnchors.isEmpty || drawingSession.isPolylineDraftActive || !drawingSession.pendingRedoAnchors.isEmpty {
            drawingSession.discardPendingAnchors()
        }
        drawingSession.endNodeDrag()
        drawingSession.clearSelection()
        armRequiredPanelsForDrawing(tool)
        if !areRequiredPanelsArmedForDrawing() {
            endDrawingSessionIfActive()
        }
    }

    // MARK: - 持有 / 观察（E5b）

    /// 持有(有仓)/观察(空仓)：仅推进 tick（plan v1.5 L944「直接推进 1 根当前周期 K 线」），
    /// 无成交、无 marker/operation。review 现 canAdvance()==true（新需求10 复盘可步进），
    /// advanceAndAccount 在 review 下无成交、无 forceClose（capability matrix L836）。
    /// 被点击/指令面板对应的有效交易面板：仅当 `requested` 处于当前可见面板集合时按其周期执行，
    /// 否则自动回落至当前活跃红框格 `activePanel`（D2b-1 活跃红框防越界）。
    func effectiveTradePanel(_ requested: PanelId) -> PanelId {
        paneMode.visiblePanels.contains(requested) ? requested : activePanel
    }

    public func holdOrObserve(panel: PanelId) {
        guard flow.canAdvance() else { return }
        advanceAndAccount(panel: effectiveTradePanel(panel))
    }

    // MARK: - 新需求10：复盘步进（B2）

    /// 复盘「快进到结尾」。仅 canJumpToEnd()（Review）生效；设 tick=maxTick + 镜头吸附 autoTracking。
    /// 无成交、无 marker；无 forceClose（复盘无持仓）。K线/标记随 currentIdx 自动全揭示。
    public func jumpToEnd() {
        guard flow.canJumpToEnd() else { return }
        stopAllDeceleration()
        tick.reset(to: tick.maxTick)
        for slot in allSlotIdsWithStates {
            _ = reduce(.tradeTriggered, on: slot)
            resetOffsetAfterAutoTracking(slot)
        }
        endDrawingSessionIfActive()      // D45
        drawdown.update(currentCapital: currentTotalCapital)
    }

    /// 复盘「下一根」逐根推进。**在当前可见面板中选更细（stepsForPeriod 更小的正数步）的周期步进**，
    /// 而非 activePanel（复盘隐藏了周期选择条，activePanel 停在粗周期时会一击跳过过多 K 线）。
    /// 耗尽面板（stepsForPeriod==0）绝不被选中；皆耗尽时（已到结尾）no-op。
    public func stepReviewForward() {
        guard flow.canAdvance() else { return }
        let chosen = paneMode.visiblePanels
            .compactMap { panel -> (panel: PanelId, steps: Int)? in
                let steps = stepsForPeriod(effectiveStepPeriod(for: panel))
                return steps > 0 ? (panel, steps) : nil
            }
            .min { $0.steps < $1.steps }?
            .panel
        guard let target = chosen else { return }
        advanceAndAccount(panel: target)
    }

    /// 复盘按指定面板步进一根（红框所选周期）。单格仅用当前可见格；多格优先用 `requested`（若不可见则回落 `activePanel`），
    /// 所选耗尽则按可见格顺序回落到首个可步进格；皆耗尽=到结尾 no-op。直接调用 `advanceAndAccount(panel:)`，不改动 `activePanel`。
    public func stepReviewForward(panel requested: PanelId) {
        guard flow.canAdvance() else { return }
        let visible = paneMode.visiblePanels
        guard !visible.isEmpty else { return }
        if visible.count == 1 {
            let v = visible[0]
            if stepsForPeriod(effectiveStepPeriod(for: v)) > 0 {
                advanceAndAccount(panel: v)
            }
            return
        }
        let target = visible.contains(requested) ? requested : activePanel
        if stepsForPeriod(effectiveStepPeriod(for: target)) > 0 {
            advanceAndAccount(panel: target)
            return
        }
        if let fallback = visible.first(where: { $0 != target && stepsForPeriod(effectiveStepPeriod(for: $0)) > 0 }) {
            advanceAndAccount(panel: fallback)
        }
    }

    // MARK: - 私有：步进 + 联动 + 记账（buy/sell/holdOrObserve 共用）

    /// 指定面板当前绑定的周期。
    public func period(of panel: PanelId) -> Period {
        panelState(for: panel).period
    }

    /// 步进量（plan v1.5 §4.1）：该周期首个 `endGlobalIndex > currentTick` 的 K 线的
    /// `endGlobalIndex - currentTick`；无后续 K 线 → 0（已到该周期末尾）。
    /// 用 `?? []`（D9）：缺数据 → 0 步=不推进，不 crash（比 spec 强解包防御）。
    private func stepsForPeriod(_ period: Period) -> Int {
        let candles = allCandles[period] ?? []
        let current = tick.globalTickIndex
        let idx = candles.partitioningIndex { $0.endGlobalIndex > current }
        guard idx < candles.count else { return 0 }
        return candles[idx].endGlobalIndex - current
    }

    /// 所有面板硬切 autoTracking（D4，plan v1.5 L235）→ 推进 tick → 更新回撤 → 局终强平（Task 6 接入）。
    private func advanceAndAccount(panel: PanelId) {
        stopAllDeceleration()                       // D7：立即中断 free-scrolling 惯性（spec L235）
        for slot in allSlotIdsWithStates {
            _ = reduce(.tradeTriggered, on: slot)
            resetOffsetAfterAutoTracking(slot)        // D8：autoTracking ⇒ offset==0
        }
        endDrawingSessionIfActive()                 // D45
        let prevTick = tick.globalTickIndex
        _ = tick.advance(steps: stepsForPeriod(effectiveStepPeriod(for: panel)))
        drawdown = nextDrawdownAfterAdvance(fromExclusive: prevTick)
        forceCloseIfEnded()
    }

    /// 成交时刻（D5）：成交 tick 的原子 candle datetime；超末根夹取末根，缺数据 0。
    private func candleDatetime(atTick target: Int) -> Int64 {
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles ?? []
        guard let last = atomic.last else { return 0 }
        let idx = atomic.partitioningIndex { $0.endGlobalIndex >= target }
        return idx < atomic.count ? atomic[idx].datetime : last.datetime
    }

    // MARK: - RFC-A 按股数交易入口（A1）

    /// 按股数买入：当前 tick 价成交 → 记 marker/operation(entryTick) → 推进 → 联动 → 局终强平。
    /// 失败(模式不允许 / quoteBuy 校验失败)返 `.failure(.trade(...))`，**不** mutate、**不** advance（D9）。
    public func buy(panel: PanelId, shares: Int) -> Result<TradeOperation, AppError> {
        guard flow.canBuySell() else { return .failure(.trade(.disabled)) }
        if ledgerMode == .v3Versioned { return executeV3Buy(panel: panel, shares: shares) }
        let tradePanel = effectiveTradePanel(panel)
        let price = currentPrice
        let entryTick = tick.globalTickIndex
        let p = effectiveStepPeriod(for: tradePanel)
        let cashBefore = cashBalance
        switch TradeCalculator.quoteBuy(cash: cashBefore, shares: shares, price: price, fees: fees) {
        case .failure(let reason):
            return .failure(.trade(reason))
        case .success(let quote):
            position.buy(shares: quote.shares, totalCost: quote.totalCost)
            cashBalance -= quote.totalCost
            markers.append(TradeMarker(globalTick: entryTick, price: price, direction: .buy))
            // D4：positionTier 仅记录展示，由占比反推（cashBefore>0 已由 quote 成功保证）
            let tier = TradeCalculator.tierForFraction(cashBefore > 0 ? quote.totalCost / cashBefore : 1)
            let op = TradeOperation(
                globalTick: entryTick, period: p, direction: .buy, price: price,
                shares: quote.shares, positionTier: tier,
                commission: quote.commission, stampDuty: 0,
                totalCost: quote.totalCost, createdAt: candleDatetime(atTick: entryTick))
            tradeOperations.append(op)
            advanceAndAccount(panel: tradePanel)
            return .success(op)
        }
    }

    /// 按股数卖出：当前 tick 价成交 → 记 marker/operation(entryTick) → 推进 → 联动 → 局终强平。
    /// R-plan-14-1：经集中契约的 quoteSell(cash:…)——success 已保证「输出有限 + cashBalance+proceeds≥0」，
    /// 故下方直接 mutate（与 TradeBoxContent 同一可执行性判定，UI/engine 不再发散）。
    public func sell(panel: PanelId, shares: Int) -> Result<TradeOperation, AppError> {
        guard flow.canBuySell() else { return .failure(.trade(.disabled)) }
        if ledgerMode == .v3Versioned { return executeV3Sell(panel: panel, shares: shares) }
        let tradePanel = effectiveTradePanel(panel)
        let price = currentPrice
        let entryTick = tick.globalTickIndex
        let p = effectiveStepPeriod(for: tradePanel)
        let holdingBefore = position.shares
        switch TradeCalculator.quoteSell(cash: cashBalance, holding: holdingBefore, shares: shares, price: price, fees: fees) {
        case .failure(let reason):
            return .failure(.trade(reason))
        case .success(let quote):
            position.sell(shares: quote.shares)
            cashBalance += quote.proceeds               // quoteSell 已保证 cashBalance+proceeds 有限且 ≥0
            markers.append(TradeMarker(globalTick: entryTick, price: price, direction: .sell))
            let tier = TradeCalculator.tierForFraction(
                holdingBefore > 0 ? Double(quote.shares) / Double(holdingBefore) : 1)
            let op = TradeOperation(
                globalTick: entryTick, period: p, direction: .sell, price: price,
                shares: quote.shares, positionTier: tier,
                commission: quote.commission, stampDuty: quote.stampDuty,
                totalCost: quote.proceeds, createdAt: candleDatetime(atTick: entryTick))
            tradeOperations.append(op)
            advanceAndAccount(panel: tradePanel)
            return .success(op)
        }
    }

    // MARK: - 局终自动强平（E5b / §4.2.1 入口 1b / D7）

    /// 推进到 `>= maxTick` 且仍有持仓 → 按末根 .m3 收盘价强制全平（plan v1.5 L751）。
    /// 幂等：强平后 shares==0，再次到顶 guard 短路。
    private func forceCloseIfEnded() {
        guard tick.globalTickIndex >= tick.maxTick, position.shares > 0 else { return }
        performForceClose()
    }

    /// 手动 on-demand 强平（RFC §4.4a）：用户点「结束本局」时调用，去掉 `>= maxTick` 门。
    /// 前置 `flow.canBuySell()`（Normal/Replay ✅，Review ❌；opus R1-L4：「结束按钮」capability
    /// 行的 intentional load-bearing proxy，恰与「买卖按钮」行同值）。按当前 tick 价、不推进 tick。
    /// 幂等：空仓短路。**返回 `isSettlementSafe`** —— 顺位 7 caller 的路由信号（只在确认平仓**且**
    /// finalize 用到的全部派生财务量有限时才返 true；否则 false，caller 不路由结算）。
    /// **Review/disabled 恒返 false**（codex R3-medium：Review 禁手动结束，flat Review 不得误报可结算）。
    /// ended UI 态 / 结算路由本身归顺位 7/8，非 engine 契约。
    @discardableResult
    public func forceCloseManually() -> Bool {
        guard flow.canBuySell() else { return false }   // R3-medium：Review/disabled 永不经手动结束达成可结算
        if position.shares > 0 {
            _ = performForceClose()
        } else if ledgerMode == .v3Versioned {
            lastForceCloseFailure = isVersionedSettlementSafe ? nil : .nonFiniteTerminalMetrics
        }
        return isSettlementSafe
    }

    /// 诊断是否处于「强平将致可用现金为负」阻断态：既认运行期已捕获的 `lastForceCloseFailure`，
    /// 也认从持久化恢复的终盘 `.v3Versioned` 活跃持仓态（经纯函数 `prepareV3ForceClose` 派生，零状态变异）。
    public var isTerminalNegativeCashOnForceClose: Bool {
        if lastForceCloseFailure == .negativeCashOnForceClose {
            return true
        }
        guard ledgerMode == .v3Versioned,
              tick.globalTickIndex >= tick.maxTick,
              flow.canBuySell(),
              position.shares > 0 else {
            return false
        }
        if case .failure(.negativeCashOnForceClose) = prepareV3ForceClose(
            price: currentPrice,
            tickAtClose: tick.globalTickIndex
        ) {
            return true
        }
        return false
    }

    /// 终态结算安全谓词（codex plan R3/R4/R5）：持仓已平 **且** finalize 持久化用到的引擎级派生量全有限
    /// —— `currentTotalCapital`（→ totalCapital/profit）、`returnRate`（→ 收益率；`initialCapital` 极小如
    /// 1e-308 时 `(total-initial)/initial` 会溢出 inf，codex R5#2）、`drawdown`（→ maxDrawdown）。
    /// 任一非有限即 false → caller 不路由结算（**安全降级**），避免 finalize 持久化 NaN/inf。
    /// 注：污染源（init 派生 startTotal / advance drawdown / reader 病态价）根治归顺位 10；本谓词
    /// 仅做 engine 级诚实门。**finalize 真正持久化的输出**（含 maxDrawdown 比率换算）的完整 fail-closed
    /// 校验 + auto/manual 双路强制 = RFC §4.7 「单事务 finalization port」= 顺位 10a/10b（见 Scope 边界 3）。
    /// 另含 `currentTotalCapital >= 0`（codex R6#2）：与引擎**既有非负资金不变量**（init 前置
    /// `cashBalance >= 0`）一致。低面值清仓（如 100 股 ×0.01，最低佣金 5 → proceeds 负）会让 cash 转负；
    /// 该 mutation 是否允许（负债 / floor / 拒绝）= **预先存在的 spec 级语义决定，归顺位 10 + 治理 residual**；
    /// 本谓词只保证「结算门不把负资金态误报为可结算」。
    private var isSettlementSafe: Bool {
        if ledgerMode == .v3Versioned { return isVersionedSettlementSafe }
        return position.shares == 0
            && currentTotalCapital.isFinite
            && currentTotalCapital >= 0
            && returnRate.isFinite
            && drawdown.peakCapital.isFinite
            && drawdown.maxDrawdown.isFinite
    }

    /// 强平共用体（局终自动 + 手动 on-demand 共用，仅触发门不同 → 杜绝两套强平逻辑漂移）：
    /// 按 `currentPrice` 全量清仓 → 记 sell marker/operation(.tier5) → `drawdown.update` 把
    /// 已扣费 realized 总资金并入回撤（否则末根手续费造成的回撤被低报）。caller 须先验 `shares > 0`。
    /// 走 E3 `forceCloseOnEnd`（裸 SellQuote，holding==position.shares 满足入口 1b caller 不变量）。
    /// **整笔原子性（codex plan R2/R4）**：先算完整终态 `newCash = cashBalance + proceeds` 并校验
    /// quote 各被写字段 **+ newCash** 全有限，**全有限才提交任一 mutation**；否则整笔原子 no-op 返 false。
    /// 覆盖三类病态：①price≤0/非有限 → forceCloseOnEnd 返全零报价（shares==0 短路）；②有限极端价
    /// → `makeSellQuote` 的 notional/proceeds 溢出 inf/NaN（quote 字段守）；③两有限值相加溢出
    /// （`cashBalance + proceeds` → inf，newCash 守）。杜绝把非有限写进 cash/record / 留半平仓态。
    func commitVersionedTrade(_ prepared: PreparedVersionedTrade, price: Double, advancePanel: PanelId?) -> TradeOperation {
        position = prepared.nextPosition
        cashBalance = prepared.nextCash
        markers.append(TradeMarker(globalTick: prepared.operation.globalTick, price: price, direction: prepared.operation.direction))
        tradeOperations.append(prepared.operation)
        LedgerKernel.updateDrawdownIfAvailable(&drawdown, cash: cashBalance, shares: position.shares, markPrice: price, mode: .v3Versioned)
        if let advancePanel { advanceAndAccount(panel: advancePanel) } else { lastForceCloseFailure = nil }
        return prepared.operation
    }

    @discardableResult
    private func performForceClose() -> Bool {
        if ledgerMode == .v3Versioned { return executeV3ForceClose() }
        let price = currentPrice
        let quote = TradeCalculator.forceCloseOnEnd(
            holding: position.shares, averageCost: position.averageCost, price: price, fees: fees)
        let newCash = cashBalance + quote.proceeds
        guard quote.shares > 0,
              quote.proceeds.isFinite, quote.commission.isFinite, quote.stampDuty.isFinite,
              newCash.isFinite
        else { return false }   // 报价溢出 / cash 和溢出 → 校验在 mutation 之前 → 整笔原子 no-op
        let tickAtClose = tick.globalTickIndex
        position.sell(shares: quote.shares)
        cashBalance = newCash                       // 用预校验过的终值（codex R4：mutation 前已验完整终态）
        markers.append(TradeMarker(globalTick: tickAtClose, price: price, direction: .sell))
        let atomicPeriod = TrainingSetPeriodSemantics.resolveAtomicPeriod(in: allCandles) ?? .m3
        tradeOperations.append(TradeOperation(
            globalTick: tickAtClose, period: atomicPeriod, direction: .sell, price: price,
            shares: quote.shares, positionTier: .tier5,
            commission: quote.commission, stampDuty: quote.stampDuty,
            totalCost: quote.proceeds, createdAt: candleDatetime(atTick: tickAtClose)))
        drawdown.update(currentCapital: currentTotalCapital)
        return true
    }

    // MARK: - 场景生命周期中继（D6）

    /// 由 U2 TrainingView 顶层 `.onChange(of: scenePhase)` 触发（modules L1625-1629）。
    /// 仅中继到减速动画 reset，不触碰业务状态。
    public func onSceneActivated() {
        animators.upper.resetOnSceneActive()
        animators.lower.resetOnSceneActive()
        for anim in extraAnimators.values {
            anim.resetOnSceneActive()
        }
    }

    /// 现价查找（静态，供 init seeding 与实例 `currentPrice` 复用）：`.m3` 驱动序列中首个
    /// `endGlobalIndex >= target` 的 K 线收盘价；超末根夹取末根（D2）。`.m3` 与全局 tick 1:1，
    /// 避免聚合周期 close 取到未来价（codex R4-F2）。init 已保证 `.m3` 非空。
    /// 从 meta.start_datetime 推训练起始点 tick：第一根 `datetime >= startDatetime` 的 `.m3` 下标。
    /// `.m3` 轴连续（globalIndex==endGlobalIndex==index），故下标 == global tick。
    /// 不变量：返回 0 **当且仅当** `startDatetime <= m3[0].datetime`；degenerate（start 超所有 m3）
    /// → 钳到 `maxTick`（保 `0...maxTick` + 不变量，valid 数据不触发）。空 m3 → 0（make 已先验非空）。
    nonisolated static func startTick(forStartDatetime startDatetime: Int64,
                                      in allCandles: [Period: [KLineCandle]]) -> Int {
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles) else { return 0 }
        let idx = atomic.partitioningIndex { $0.datetime >= startDatetime }
        return min(idx, atomic.count - 1)
    }

    private static func price(in allCandles: [Period: [KLineCandle]], atTick target: Int) -> Double {
        let candles = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles ?? []
        guard let last = candles.last else { return 0 }
        let idx = candles.partitioningIndex { $0.endGlobalIndex >= target }
        return idx < candles.count ? candles[idx].close : last.close
    }

    /// 原子全局 tick 轴不变量：第 i 根 `period == atomicPeriod` 且 `globalIndex == endGlobalIndex == i`
    /// （连续从 0、无 gap）。`currentPrice` 的二分（首个 `endGlobalIndex >= tick`）依赖此轴——
    /// gap/乱序会把 tick 定到未来 candle（codex final-R5-F1）。`make` 校验为可恢复、`init` 为末线不变量。
    private static func isContiguousAtomicAxis(_ atomic: [KLineCandle], period atomicPeriod: Period) -> Bool {
        for (i, c) in atomic.enumerated() {
            guard c.period == atomicPeriod, c.globalIndex == i, c.endGlobalIndex == i else { return false }
        }
        return true
    }

    /// persistence-scope RFC 纵深防御：原子 datetime 严格递增（synthesize 的 partitioningIndex{datetime>=X}
    /// 谓词单调性前提）。reader 是生产主校验；此为 fake/非 GRDB 源喂 make 的普适末线——消除未定义行为，
    /// 不保证窗口正确性（窗口越界由 synthesize 的 min(rawStart,tick) clamp 兜底为 bounded-GIGO）。
    private static func isStrictlyIncreasingAtomicDatetime(_ atomic: [KLineCandle]) -> Bool {
        for i in atomic.indices.dropFirst() {
            guard atomic[i].datetime > atomic[i - 1].datetime else { return false }
        }
        return true
    }
}

// MARK: - C8b 交互编排（C7 手势接线下游 + 画线激活 H1 production handler）
// 同文件 extension：可访问 `private let animators` / `public private(set) var drawings`（setter 文件作用域）/
// `lastRenderedBounds`（Swift `private`/`private(set)` setter 文件作用域；免破坏 E5a init internal 的 trust boundary）。

extension TrainingEngine {

    // MARK: 私有/内部 helper（面板/动画/bounds 取址 + 经 reducer 的 offset 派发）

    func panelState(_ panel: PanelId) -> PanelViewState {
        panelState(for: panel)
    }

    func setPanelPeriod(_ period: Period, panel: PanelId) {
        if self.period(of: panel) != period {
            clearIntradayMode(for: panel)
        }
        switch panel {
        case .upper:
            upperPanel.period = period
        case .lower:
            lowerPanel.period = period
        default:
            var s = panelState(for: panel)
            s.period = period
            extraPanelSlots[panel]?.state = s
        }
    }

    func setMultiGridZoomRestoreStateValue(_ state: MultiGridZoomRestoreState?) {
        multiGridZoomRestoreState = state
    }

    func commitSingleVisiblePanelPeriodChange(panel: PanelId, target: Period) {
        guard target != period(of: panel) else { return }
        if drawingSession.isTextEditingActive {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()
        setPanelPeriod(target, panel: panel)
        _ = reduce(.periodComboSwitched, on: panel)
        resetOffsetAfterAutoTracking(panel)
        reconcileVisibleCountForCurrentPeriod(panel)
        periodStateRevision &+= 1
        restoreDrawingSessionAfterPeriodChange()
    }

    func setPaneModeValue(_ mode: PaneDisplayMode) {
        paneMode = mode
    }

    func setActivePanelValue(_ panel: PanelId) {
        activePanel = panel
    }

    func setMultiGridWindowStartIndexValue(_ index: Int) {
        multiGridWindowStartIndex = index
    }

    func bumpPeriodStateRevision() {
        periodStateRevision &+= 1
    }

    func restoreDrawingSessionAfterPeriodChangeInternal() {
        restoreDrawingSessionAfterPeriodChange()
    }

    func renderBounds(_ panel: PanelId) -> CGRect {
        switch panel {
        case .upper: return lastRenderedBounds.upper
        case .lower: return lastRenderedBounds.lower
        default: return extraRenderedBounds[panel] ?? .zero
        }
    }

    func clearRenderBounds(for panel: PanelId) {
        switch panel {
        case .upper: lastRenderedBounds.upper = .zero
        case .lower: lastRenderedBounds.lower = .zero
        default: extraRenderedBounds.removeValue(forKey: panel)
        }
    }

    func isAnimatorDecelerating(for panel: PanelId) -> Bool {
        switch panel {
        case .upper: return animators.upper.isDecelerating
        case .lower: return animators.lower.isDecelerating
        default: return extraAnimators[panel]?.isDecelerating == true
        }
    }

    private func animator(for panel: PanelId) -> DecelerationAnimator {
        switch panel {
        case .upper: return animators.upper
        case .lower: return animators.lower
        default:
            if let existing = extraAnimators[panel] {
                return existing
            }
            let created = DecelerationAnimator(makeDriver: decelerationDriverFactory)
            created.onUpdate = { [weak self] delta in
                self?.floorOrFullClampedOffsetDelta(delta, panel: panel)
            }
            created.onBoundaryCrossed = { [weak self] isMaxEdge in
                self?.onHorizontalBoundaryBounce?(panel, isMaxEdge ? .max : .min)
            }
            extraAnimators[panel] = created
            return created
        }
    }

    private var allInstantiatedAnimatorPanels: [PanelId] {
        var result: [PanelId] = [.upper, .lower]
        let extras = extraAnimators.keys.sorted { $0.slotIndex < $1.slotIndex }
        result.append(contentsOf: extras)
        return result
    }

    /// 把 ChartAction 派给对应面板的 reducer（统一面板 mutate 入口）。
    @discardableResult
    func reduce(_ action: ChartAction, on panel: PanelId) -> ChartReduceEffect {
        switch panel {
        case .upper: return upperPanel.reduce(action)
        case .lower: return lowerPanel.reduce(action)
        default:
            var s = panelState(for: panel)
            let effect = s.reduce(action)
            extraPanelSlots[panel]?.state = s
            return effect
        }
    }

    /// 减速 onUpdate + 单指 pan `.changed` 共用：每帧 delta 经 reducer offsetApplied
    /// （三态均 += delta + bump，spec L1123-1129）。
    private func applyOffsetDelta(_ delta: CGFloat, panel: PanelId) {
        _ = reduce(.offsetApplied(deltaPixels: delta), on: panel)
    }

    // MARK: RFC #4 — 多图 pan 时间对齐联动（D5/D6/D8）

    /// 可见从面板集合（单屏为空，双屏为另一面板，多宫格为其余可见格）。
    private func followers(of panel: PanelId) -> [PanelId] {
        paneMode.visiblePanels.filter { $0 != panel }
    }

    /// leader 帧后：把所有可见 follower 右缘对齐到 leader 右缘的同一 global tick（单向，经现有 .offsetApplied）。
    /// 只由具名 gesture 函数调用；无 bounds/空 candle 的单格自动跳过。
    private func propagateLinkage(fromLeader leader: PanelId) {
        let fPanels = followers(of: leader)
        guard !fPanels.isEmpty else { return }
        let lBounds = renderBounds(leader)
        let lCandles = allCandles[period(of: leader)] ?? []
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles ?? []
        guard lBounds.width > 0, !lCandles.isEmpty else { return }
        guard let targetCoverageEnd = PanLinkage.rightEdgeCoverageEnd(
            offset: panelState(leader).offset, candles: lCandles, atomic: atomic,
            rawVisible: panelState(leader).visibleCount, bounds: lBounds, tick: tick.globalTickIndex
        ) else { return }
        for f in fPanels {
            let fBounds = renderBounds(f)
            let fCandles = allCandles[period(of: f)] ?? []
            guard fBounds.width > 0, !fCandles.isEmpty else { continue }
            let fTarget = PanLinkage.followerOffset(
                targetCoverageEnd: targetCoverageEnd, candles: fCandles, atomic: atomic,
                rawVisible: panelState(f).visibleCount, bounds: fBounds, tick: tick.globalTickIndex
            )
            let fCur = panelState(f).offset
            if fTarget != fCur { applyOffsetDelta(fTarget - fCur, panel: f) }
        }
    }

    /// WP-A4：联动屏目标 K 线越出可视安全区时，通过 `.panStarted` + `applyOffsetDelta`
    /// 温和滚入目标 K 线居中可见（单向操作目标面板，不调用 `propagateLinkage`、绝不泄露未来 K 线）。
    @discardableResult
    public func scrollPanelToRevealCandle(index targetIndex: Int, renderBounds bounds: CGRect, panel: PanelId) -> Bool {
        guard !drawingSession.drawingModeActive else { return false }
        let candles = allCandles[period(of: panel)] ?? []
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles
        let state = panelState(panel)
        guard let targetOffset = CrosshairAutoScrollPlanner.targetOffsetIfOutOfBounds(
            targetIndex: targetIndex,
            panelState: state,
            candles: candles,
            tick: tick.globalTickIndex,
            bounds: bounds,
            atomic: atomic
        ) else {
            return false
        }
        animator(for: panel).stop()
        setActiveBounds(nil, panel: panel)
        _ = reduce(.panStarted, on: panel)
        applyOffsetDelta(targetOffset - state.offset, panel: panel)
        return true
    }

    // MARK: R1b-wire offset clamp（D9：drag full / decel·bounce floor-or-full / reducer 无界 D2）

    private func activeBoundsFor(_ panel: PanelId) -> ActiveDecel? {
        switch panel {
        case .upper: return activeBounds.upper
        case .lower: return activeBounds.lower
        default: return extraActiveBounds[panel]
        }
    }
    func setActiveBounds(_ v: ActiveDecel?, panel: PanelId) {
        switch panel {
        case .upper: activeBounds.upper = v
        case .lower: activeBounds.lower = v
        default: extraActiveBounds[panel] = v
        }
    }
    private func dragRawFor(_ panel: PanelId) -> CGFloat? {
        switch panel {
        case .upper: return dragRaw.upper
        case .lower: return dragRaw.lower
        default: return extraDragRaw[panel]
        }
    }
    func setDragRaw(_ v: CGFloat?, panel: PanelId) {
        switch panel {
        case .upper: dragRaw.upper = v
        case .lower: dragRaw.lower = v
        default: extraDragRaw[panel] = v
        }
    }
    private func overscrollEdgeFor(_ panel: PanelId) -> HorizontalBoundaryEdge? {
        switch panel {
        case .upper: return activeHorizontalOverscrollEdge.upper
        case .lower: return activeHorizontalOverscrollEdge.lower
        default: return extraHorizontalOverscrollEdge[panel]
        }
    }
    func setOverscrollEdge(_ edge: HorizontalBoundaryEdge?, panel: PanelId) {
        switch panel {
        case .upper: activeHorizontalOverscrollEdge.upper = edge
        case .lower: activeHorizontalOverscrollEdge.lower = edge
        default: extraHorizontalOverscrollEdge[panel] = edge
        }
    }

    /// 减速/bounce 每帧 delta（onUpdate）：按 bounceEdges 对称放行 `.min` / `.max` 越界，否则全区间硬钳。
    private func floorOrFullClampedOffsetDelta(_ delta: CGFloat, panel: PanelId) {
        guard let a = activeBoundsFor(panel) else { applyOffsetDelta(delta, panel: panel); return }
        let cur = panelState(panel).offset
        let next = cur + delta
        let allowMinOverscroll = a.allowOverscroll && (a.bounds.bounceEdges.contains(.min) || cur < a.bounds.minOffset)
        let allowMaxOverscroll = a.allowOverscroll && (a.bounds.bounceEdges.contains(.max) || cur > a.bounds.maxOffset)
        var target = next
        if !allowMinOverscroll { target = max(a.bounds.minOffset, target) }
        if !allowMaxOverscroll { target = min(a.bounds.maxOffset, target) }
        if target != cur { applyOffsetDelta(target - cur, panel: panel) }
        propagateLinkage(fromLeader: panel)
    }

    /// 中断进行中减速/bounce（新交互起手：beginPan/activateDrawingTool/pinch.began，D10）：停 + 仅当**活跃** run 时
    /// 把 overscroll 归界内。`isDecelerating`-guard：动画已 settle/cancel（activeBounds 残留旧几何）时不 clamp，防 stale 误钳。
    @discardableResult
    private func interruptDeceleration(panel: PanelId) -> Bool {
        guard isAnimatorDecelerating(for: panel) else { return false }
        animator(for: panel).stop()
        guard let act = activeBoundsFor(panel) else { return false }
        let cur = panelState(panel).offset
        let clamped = min(max(cur, act.bounds.minOffset), act.bounds.maxOffset)
        guard clamped != cur else { return false }
        _ = reduce(.offsetApplied(deltaPixels: clamped - cur), on: panel)   // overscroll(>max) 归 maxOffset
        return true
    }

    /// 停所有已实例化面板减速（D7：硬切 autoTracking / 画线激活前调）。
    func stopAllDeceleration() {
        animators.upper.stop()
        animators.lower.stop()
        for anim in extraAnimators.values {
            anim.stop()
        }
    }

    /// 停指定已实例化面板的减速（不会惰性创建尚未交互的格子动画器）。
    func stopDecelerationIfInstantiated(for panel: PanelId) {
        switch panel {
        case .upper: animators.upper.stop()
        case .lower: animators.lower.stop()
        default: extraAnimators[panel]?.stop()
        }
    }

    @discardableResult
    func settleDeceleration(initiatedBy panel: PanelId) -> Bool {
        var clamped = false
        for slot in allInstantiatedAnimatorPanels {
            if interruptDeceleration(panel: slot) {
                clamped = true
            }
        }
        if clamped { propagateLinkage(fromLeader: panel) }
        return clamped
    }

    func resetOffsetAfterAutoTracking(_ panel: PanelId) {
        let off = panelState(panel).offset
        if off != 0 { _ = reduce(.offsetApplied(deltaPixels: -off), on: panel) }
    }

    public func beginPan(panel: PanelId) {
        settleDeceleration(initiatedBy: panel)                // R1b-wire D10：停 + 归一中途 overscroll（H3），再 seed/.panStarted
        setOverscrollEdge(nil, panel: panel)
        setDragRaw(panelState(panel).offset, panel: panel)   // R1b-drag D1：raw 基线=归一后 offset∈[0,maxOffset]（E1）
        _ = reduce(.panStarted, on: panel)
        for f in followers(of: panel) {
            _ = reduce(.panStarted, on: f)                   // RFC #4 D7：follower 转 freeScrolling（drawing 态 .none 自然不动）
        }
        propagateLinkage(fromLeader: panel)                  // RFC #4：起手对齐一次（含 interrupt-clamp 后新右缘，H1）
    }

    /// onPan `.changed`（旧签名，无界）。**internal（codex R2-M2）**：B4 后 offset>maxOffset 渲成 overscroll 间隙，
    /// 故不再暴露 public 无界 mutation 路径（生产 Coordinator 用带 bounds 的新重载；仅模块内测试 @testable 调本签名）。
    func applyPanOffset(deltaPixels: CGFloat, panel: PanelId) {
        applyOffsetDelta(deltaPixels, panel: panel)
    }

    /// onPan `.changed`（**public** gesture API）：传渲染 `renderBounds`（engine 内部算 offset 边界）。
    /// 有效几何下双边对称 RubberBand 阻尼（含无滚动空间）；仅空/退化几何硬钳 `[minOffset, maxOffset]` 并同步钳住 `dragRaw`。
    public func applyPanOffset(deltaPixels: CGFloat, renderBounds: CGRect, panel: PanelId) {
        let ob = RenderStateBuilder.offsetBounds(engine: self, panel: panel, bounds: renderBounds)
        let cur = panelState(panel).offset
        let raw0 = dragRawFor(panel) ?? cur
        let raw = raw0 + deltaPixels
        let target: CGFloat
        let newEdge: HorizontalBoundaryEdge?
        if ob.bounceEdges.isEmpty {
            target = min(max(raw, ob.minOffset), ob.maxOffset)
            setDragRaw(target, panel: panel)
            newEdge = nil
        } else if raw < ob.minOffset {
            setDragRaw(raw, panel: panel)
            let mainW = ChartPanelFrames.split(in: renderBounds).mainChart.width
            target = ob.minOffset - RubberBand.damp(over: ob.minOffset - raw, dimension: mainW)
            newEdge = .min
        } else if raw > ob.maxOffset {
            setDragRaw(raw, panel: panel)
            let mainW = ChartPanelFrames.split(in: renderBounds).mainChart.width
            target = ob.maxOffset + RubberBand.damp(over: raw - ob.maxOffset, dimension: mainW)
            newEdge = .max
        } else {
            setDragRaw(raw, panel: panel)
            target = raw
            newEdge = nil
        }
        let previousEdge = overscrollEdgeFor(panel)
        if newEdge != previousEdge {
            setOverscrollEdge(newEdge, panel: panel)
            if let newEdge {
                onHorizontalBoundaryBounce?(panel, newEdge)
            }
        }
        if target != cur { applyOffsetDelta(target - cur, panel: panel) }
        propagateLinkage(fromLeader: panel)
    }

    /// onPan `.ended`（旧签名，无界 plain decel）。
    func endPan(velocity: CGFloat, panel: PanelId) {
        setActiveBounds(nil, panel: panel)
        setOverscrollEdge(nil, panel: panel)
        if case .startDeceleration(let v) = reduce(.panEnded(velocity: velocity), on: panel) {
            animator(for: panel).start(initialVelocity: v, frictionOverride: horizontalFrictionProvider?())
        }
    }

    /// onPan `.ended`：双边越界（`offset < minOffset` 或 `offset > maxOffset`）或朝可弹边界甩动时走对称弹簧回弹，
    /// 仅空/退化几何（`bounceEdges.isEmpty`）走 plain decel 硬钳。
    public func endPan(velocity: CGFloat, renderBounds: CGRect, panel: PanelId) {
        setDragRaw(nil, panel: panel)
        setOverscrollEdge(nil, panel: panel)
        let ob = RenderStateBuilder.offsetBounds(engine: self, panel: panel, bounds: renderBounds)
        guard case .startDeceleration(let v) = reduce(.panEnded(velocity: velocity), on: panel) else { return }
        let offset = panelState(panel).offset
        let frictionOverride = horizontalFrictionProvider?()
        let wantsMinBounce = offset < ob.minOffset || (v < 0 && ob.bounceEdges.contains(.min))
        let wantsMaxBounce = offset > ob.maxOffset || (v > 0 && ob.bounceEdges.contains(.max))
        if wantsMinBounce || wantsMaxBounce {
            setActiveBounds(ActiveDecel(bounds: ob, allowOverscroll: true), panel: panel)
            animator(for: panel).start(initialVelocity: v, fromOffset: offset,
                                       minOffset: ob.minOffset, maxOffset: ob.maxOffset,
                                       frictionOverride: frictionOverride)
        } else {
            setActiveBounds(ActiveDecel(bounds: ob, allowOverscroll: false), panel: panel)
            animator(for: panel).start(initialVelocity: v, frictionOverride: frictionOverride)
        }
    }

    /// onPan `.cancelled`（两指接管 / drawing 截获结算后）：结束本次拖动，**不**启动惯性。
    /// 经 reducer `panEnded(0)` bump revision 但**不改 interactionMode**（freeScrolling 维持，offset 冻结于当前值；
    /// 后续两指切周期/交易再硬切 autoTracking）；忽略其 `.startDeceleration(0)` effect（不调 start）。
    public func cancelPan(panel: PanelId) {
        setDragRaw(nil, panel: panel)
        setOverscrollEdge(nil, panel: panel)
        _ = reduce(.panEnded(velocity: 0), on: panel)
        // R1b-drag E4：cancel-于-overscroll（两指接管/画线截获于越界）→ 归一 maxOffset 防残留间隙。
        // 1a-iv（codex plan-R7-high）：夹回后**必须补一次联动** —— 与 settleDeceleration(initiatedBy:) 同理，
        // 正常拖动每帧都会 propagate，唯独这次「取消时的最后修正」不会；画线态 follower 会跟随 leader
        // （Task 1 视口解冻）后，不补就是两面板时间轴错位、而画线会话仍开着。
        let ob = RenderStateBuilder.offsetBounds(engine: self, panel: panel, bounds: renderBounds(panel))
        let cur = panelState(panel).offset
        let clamped = min(max(cur, ob.minOffset), ob.maxOffset)
        if clamped != cur {
            _ = reduce(.offsetApplied(deltaPixels: clamped - cur), on: panel)
            propagateLinkage(fromLeader: panel)
        }
    }

    // MARK: pinch 缩放手势派发（C7 arbiter onPinch 回调下游；RFC §4.4d + 设计 D6）

    /// onPinch 全相位入口。autoTracking = 右锚缩放（offset 置 0，user 2026-06-13 裁决 A）；
    /// freeScrolling = focus 不变量（pinch 中点 candle x 不动，PinchZoomModel.rezoomOffset）；
    /// drawing = freeScrolling 同路径（1a-iv 视口解冻；画线时捏合不得右锚跳回最新）。
    /// scale 为识别器 per-gesture 累积值，按 `.began` 时刻 scaleAtBegan 归一（D4）。
    public func applyPinch(scale: CGFloat, focusX: CGFloat, phase: GesturePhase, panel: PanelId) {
        switch phase {
        case .began:
            handlePinchBegan(scale: scale, panel: panel)
        case .changed:
            handlePinchChanged(scale: scale, focusX: focusX, panel: panel)
        case .ended, .cancelled:
            setPinchBase(nil, panel: panel)
        }
    }

    private func handlePinchBegan(scale: CGFloat, panel: PanelId) {
        settleDeceleration(initiatedBy: panel)   // R1b-wire D10：同 beginPan 先例，停 + 归一中途 overscroll
        setDragRaw(nil, panel: panel)
        let currentBounds = renderBounds(panel)
        if currentBounds.width > 0, currentBounds.height > 0 {
            let beforeOffset = panelState(panel).offset
            normalizeOffsetForCurrentBounds(panel: panel)
            if panelState(panel).offset != beforeOffset {
                propagateLinkage(fromLeader: panel)
            }
        }
        setPinchBase(seedPinchBase(scale: scale, panel: panel), panel: panel)
    }

    private func handlePinchChanged(scale: CGFloat, focusX: CGFloat, panel: PanelId) {
        // R2-L1：非有限/非正 scale → 真无操作（不派发、状态零改动；防御在 engine 不在模型）
        guard scale.isFinite, scale > 0 else { return }
        let bounds = renderBounds(panel)
        guard bounds.width > 0, bounds.height > 0 else { return }   // 未渲染过 → no-op
        // 自愈（D6）：base 缺失或非法（began 携非法 scale）→ 以当前值+当前 scale 重 seed；
        // 重 seed 后首拍 effectiveScale=1 → target==current → 跳过，无跳变。
        var base = pinchBaseFor(panel) ?? seedPinchBase(scale: scale, panel: panel)
        if !(base.scaleAtBegan.isFinite && base.scaleAtBegan > 0) {
            base = seedPinchBase(scale: scale, panel: panel)
        }
        setPinchBase(base, panel: panel)
        let ps = panelState(panel)
        let revealedCount = revealedCandleCount(for: ps.period)
        let target = PinchZoomModel.targetVisibleCount(
            base: base.base,
            effectiveScale: scale / base.scaleAtBegan,
            revealedCount: revealedCount
        )
        guard target != effectiveVisibleCount(ps) else { return }   // N 不变 → 跳过（不 bump）
        switch ps.interactionMode {
        // 1a-iv：.drawing 与 .freeScrolling 同走 focus 不变量（捏合中点的 candle x 不动）。
        // 画线模式下用户很可能已经平移到历史区间，右锚缩放会把视口跳回最新、把刚画的线甩出屏幕。
        case .freeScrolling, .drawing:
            applyFocusPreservingPinch(ps: ps, bounds: bounds, focusX: focusX, target: target, panel: panel)
        case .autoTracking:
            _ = reduce(.zoomApplied(visibleCount: target, offset: 0), on: panel)   // reducer 右锚显式置 0
            setPreferredVisibleCount(target, panel: panel)
        }
    }

    private func applyFocusPreservingPinch(
        ps: PanelViewState,
        bounds: CGRect,
        focusX: CGFloat,
        target: Int,
        panel: PanelId
    ) {
        assert(bounds.origin == .zero, "focus 数学假设 view-local bounds 原点 .zero（R1-L6）")
        let candles = allCandles[ps.period] ?? []
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles
        guard !candles.isEmpty,
              let cIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
                  candles: candles, tick: tick.globalTickIndex, atomic: atomic) else { return }
        let vp = RenderStateBuilder.makeViewport(
            panelState: ps, candles: candles, tick: tick.globalTickIndex, bounds: bounds, atomic: atomic)
        guard vp.geometry.candleStep.isFinite, vp.geometry.candleStep > 0 else { return }
        let rawOffset = PinchZoomModel.rezoomOffset(
            viewport: vp, currentIdx: cIdx, focusX: focusX, newCount: target, mainWidth: vp.mainChartFrame.width)
        let targetBounds = RenderStateBuilder.offsetBounds(
            mainFrameWidth: vp.mainChartFrame.width, rawVisible: target,
            candleCount: candles.count, currentIdx: cIdx)
        let offset = min(max(rawOffset, targetBounds.minOffset), targetBounds.maxOffset)
        _ = reduce(.zoomApplied(visibleCount: target, offset: offset), on: panel)
        setPreferredVisibleCount(target, panel: panel)
    }

    /// 有效 visibleCount（≤0 → 80 fallback；engine init 已 seed 80，此处纯防御，D5/R1-L7）。
    private func effectiveVisibleCount(_ ps: PanelViewState) -> Int {
        ps.visibleCount > 0 ? ps.visibleCount : RenderStateBuilder.defaultVisibleCount
    }

    private func seedPinchBase(scale: CGFloat, panel: PanelId) -> (base: Int, scaleAtBegan: CGFloat) {
        (base: effectiveVisibleCount(panelState(panel)), scaleAtBegan: scale)
    }

    private func pinchBaseFor(_ panel: PanelId) -> (base: Int, scaleAtBegan: CGFloat)? {
        switch panel {
        case .upper: return pinchBase.upper
        case .lower: return pinchBase.lower
        default: return extraPinchBase[panel]
        }
    }

    func setPinchBase(_ v: (base: Int, scaleAtBegan: CGFloat)?, panel: PanelId) {
        switch panel {
        case .upper: pinchBase.upper = v
        case .lower: pinchBase.lower = v
        default: extraPinchBase[panel] = v
        }
    }

    private func preferredVisibleCountFor(period: Period) -> Int {
        preferredVisibleCountByPeriod[period] ?? RenderStateBuilder.defaultVisibleCount
    }

    private func preferredVisibleCountFor(_ panel: PanelId) -> Int {
        preferredVisibleCountFor(period: period(of: panel))
    }

    private func setPreferredVisibleCount(_ value: Int, panel: PanelId) {
        preferredVisibleCountByPeriod[period(of: panel)] = value
    }

    private func revealedCandleCount(for period: Period) -> Int? {
        guard let candles = allCandles[period], !candles.isEmpty else { return nil }
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles
        guard let cIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
            candles: candles, tick: tick.globalTickIndex, atomic: atomic
        ) else { return nil }
        return cIdx + 1
    }

    /// 切周期后按新周期已揭示根数动态收紧或恢复 `visibleCount`：
    /// - 新周期根数较少时钳紧到 `effectiveMaxVisibleCount(revealedCount:)`，消除大面积左侧空白；
    /// - 切回根数充足的周期时按 `preferredVisibleCount` 恢复用户的期望视野密度。
    func reconcileVisibleCountForCurrentPeriod(_ panel: PanelId) {
        let ps = panelState(panel)
        guard let revealed = revealedCandleCount(for: ps.period) else { return }
        let maxAllowed = PinchZoomModel.effectiveMaxVisibleCount(revealedCount: revealed)
        let target = min(preferredVisibleCountFor(panel), maxAllowed)
        guard target != effectiveVisibleCount(ps) else { return }
        let targetOffset: CGFloat = (ps.interactionMode == .autoTracking) ? 0 : ps.offset
        _ = reduce(.zoomApplied(visibleCount: target, offset: targetOffset), on: panel)
    }

    // MARK: bounds 记录（渲染路径每次 updateUIView 调）

    /// ChartContainerView.updateUIView 调：缓存该面板最近渲染 bounds，供 `activateDrawingTool` 算 range（D1）。
    public func recordRenderBounds(_ bounds: CGRect, panel: PanelId) {
        let previous = renderBounds(panel)
        switch panel {
        case .upper: lastRenderedBounds.upper = bounds
        case .lower: lastRenderedBounds.lower = bounds
        default: extraRenderedBounds[panel] = bounds
        }
        // R1b-wire（codex branch-diff M1 + R2-M1）：bounds 变（resize/旋转）→ 按**新**几何归一 stale offset。
        // 冻结 activeBounds（中途 bounce）**或** settled/drag-ended 的 offset 在新几何下可能 >新 maxOffset，
        // B4 会渲成持久 overscroll 间隙直到下次手势。归一**不 gate on isDecelerating**（R2-M1：offset 可在无 animator 时 stale）；
        // 若有 active run 额外 stop+清 activeBounds。bounds 未变（常态每帧）→ no-op，不扰正常 bounce。承袭父 §B5「几何变更 → stop+归一 edge」。
        guard previous != bounds else { return }
        if isAnimatorDecelerating(for: panel) {
            animator(for: panel).stop()
            setActiveBounds(nil, panel: panel)
        }
        normalizeOffsetForCurrentBounds(panel: panel)
        // R1b-drag E5：resize 中途 active drag → 重同步 dragRaw 到归一后 offset（防下一帧 delta 基于 stale raw 跳变）。
        if dragRawFor(panel) != nil { setDragRaw(panelState(panel).offset, panel: panel) }
        // D1: When toggling into multi-panel mode or resizing during drawing mode, auto-arm newly mounted visible panel once its bounds become non-zero.
        if drawingSession.drawingModeActive,
           paneMode.isMultiPanel,
           paneMode.visiblePanels.contains(panel),
           bounds.width > 0, bounds.height > 0,
           !isDrawingActive(on: panel),
           let tool = drawingSession.activeDrawingTool {
            armPanelForDrawing(tool, panel: panel)
        }
    }

    /// 按**当前** bounds 把 offset 夹回合法区间（resize/旋转后的 stale offset 归一）。
    func normalizeOffsetForCurrentBounds(panel: PanelId) {
        let fresh = RenderStateBuilder.offsetBounds(engine: self, panel: panel, bounds: renderBounds(panel))
        let cur = panelState(panel).offset
        let clamped = min(max(cur, fresh.minOffset), fresh.maxOffset)
        if clamped != cur { _ = reduce(.offsetApplied(deltaPixels: clamped - cur), on: panel) }
    }

    // MARK: 画线激活 H1 production handler（spec §C1b 闸门 #4 F3 + effect 合约 L1026-1032）

    /// 画线工具激活（spec `activateDrawingTool`；C8b 加 `panel` 参数，D2）。
    /// **顺序契约（spec Reducer effect L1026-1032，闸门 #2 F2）**：
    ///   ① `animator.stop()`（防 stale 漂移；必须在算 range 之前——停后无新帧可改 offset）
    ///   ② 基于当前（已冻结）面板状态算 candleRange（复用 C8a `visibleCandleRange`）
    ///   ③ 派 `setDrawingSnapshot`（同步无漂移 → 进 drawing；理论 stale → 留 autoTracking）
    internal func armPanelForDrawing(_ tool: DrawingToolType, panel: PanelId) {
        // R1b-wire R2-C1：interrupt 提顶（在捕获 baseRev 前）。其归一 `offsetApplied` 会 bump revision；若放在
        // `reduce(.activateDrawing)` 之后则 baseRev 失配 setDrawingSnapshot 的 staleness 闸门 → 永不进 drawing。
        // 提顶使 baseRev 捕获归一后 revision；含 stop（防 stale 漂移，原 ① 裸 stop 删除）+ 归一 overscroll（M3）。
        interruptDeceleration(panel: panel)
        guard case .requestDrawingSnapshotAfterStoppingAnimator(let t, let baseRev) =
                reduce(.activateDrawing(tool), on: panel) else {
            return   // 已在 drawing（.none）等 → no-op（interrupt 在 drawing 期无 animator 在跑 → no-op）
        }
        let ps = panelState(panel)                                    // 当前=已冻结+已归一 offset
        let range = RenderStateBuilder.visibleCandleRange(
            panelState: ps,
            candles: allCandles[ps.period] ?? [],
            tick: tick.globalTickIndex,
            bounds: renderBounds(panel),
            atomic: TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles)
        _ = reduce(.setDrawingSnapshot(tool: t, baseRevision: baseRev, candleRange: range), on: panel)   // baseRev==revision ✓
    }

    /// 删除已完成绘线（spec `deleteDrawing(at:)`）。越界 trap（caller bug，与 spec precondition 同风格）。
    func deleteDrawing(at index: Int) {
        precondition(drawings.indices.contains(index), "deleteDrawing index out of bounds")
        drawings.remove(at: index)
        // D79 第一层：本方法**绕过撤销栈**直接改数组，且会让栈里已存的下标全部失准。
        // 它不是「用户动作」（零生产调用点），入栈没有语义 —— **作废**是唯一正确的表态。
        clearDrawingUndoStack()
        drawingsRevision += 1
    }

    /// D51（1b-i）：**id 寻址**的删除写入面。选中态存的就是 id；下标会因任何增删漂移，竞态下删错线。
    /// **访问级别 internal + 源码守卫**（与 `updateDrawingStyle` D62 完全对称）：删除比改样式**更**危险
    /// （不可逆、本期无 undo），边界只能更严。几何门（离屏线不许删）在 UI 删除路由——引擎没有 mapper，
    /// **判不了几何、也不声称挡几何**（D65 R13-F1）；路由必须在**确认框点「删除」之后**重算再调本方法。
    /// 只 enforce viewport 无关的三项，任一不过 → 零改动 + `drawingsRevision` 不递增 + 返 `false`：
    ///   ⓪ 非复盘模式（D34 纵深防御，SD-7：复盘里 `drawings` = 已归档 record 的原训练线，删它不可逆；
    ///      复盘侧删除走 `removeReviewDrawing(at:)`，本期复盘不获得删原训练线的能力 → 不 over-reject）
    ///   ① id 非空且**恰好**匹配一条（D66）
    ///   ② 目标 `locked == false`（D60）
    /// ⚠️ **不含**未来未知枚举值分量（D61）：删整条不产生"部分抹除"（raw 随之整体移除），是用户主动处置，
    ///    与"顺手抹字节"性质不同 —— **未锁定的**高版本线选得中、改不动、但删得掉。`locked` + 携带未来数据
    ///    这个角落（既改不动也删不掉，`finalize` 会因该线仍带未来数据而 throw、这一局归不了档）本 PR
    ///    不解决——本 PR 之前更差（根本没有删除 API），留待 PR-4/spec 在删除 UI 落地时一并处置。
    @discardableResult
    func deleteDrawing(id: DrawingID) -> Bool {
        guard !id.isEmpty else { return false }
        if flow.mode == .review {
            let matches = reviewDrawings.indices.filter { reviewDrawings[$0].id == id }
            guard matches.count == 1, let i = matches.first else { return false }
            guard !reviewDrawings[i].locked else { return false }
            let removed = reviewDrawings[i]
            reviewDrawings.remove(at: i)
            recordDrawingUndoDelta(.removed(before: removed, at: i))
            reviewDrawingsRevision += 1
            return true
        }
        let matches = drawings.indices.filter { drawings[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }
        guard !drawings[i].locked else { return false }
        let removed = drawings[i]
        drawings.remove(at: i)
        recordDrawingUndoDelta(.removed(before: removed, at: i))      // D75
        drawingsRevision += 1
        return true
    }

    /// 追加一条 committed 画线进 `engine.drawings`（RFC §4.4c）。`engine.drawings` 是唯一渲染 +
    /// 持久化真相（`@Observable` 数组突变自动触发重渲染，同 `deleteDrawing`；进入 finalize/pending
    /// 持久化路径）。顺位 4 `DrawingInputController` 在 `manager.commit()` 后调本方法，使
    /// `manager.completedDrawings → engine.drawings` 单一真相（manager 仅作输入暂存）。
    /// **review-redesign Task 10**：本方法保持不变（normal/replay 仍走它）——review 模式改经
    /// `routeDrawingCommit`/`appendReviewDrawing` 写 `reviewDrawings`，不再直接调本方法。
    /// **whole-branch codex R2-high：返回值 load-bearing** —— 未来做「删旧线 + append 新线」式编辑
    /// （1b-i）的调用者必须先看返回值：返 `false`（被拒）时绝不能已经把旧线删了，否则静默丢线。
    @discardableResult
    func appendDrawing(_ drawing: DrawingObject) -> Bool {
        guard isPeriodConsistent(drawing) else { return false }  // 1a-iv fail-closed：坏数据不入库
        guard isRenderableSubType(drawing) else { return false }  // D67：仅对水平工具拒 .segment 等恒不可渲染值（见 helper）
        guard !drawing.id.isEmpty, !drawings.contains(where: { $0.id == drawing.id }) else { return false }     // D66：id 非空 + 与目标数组唯一
        drawings.append(drawing)
        recordDrawingUndoDelta(.inserted(after: drawing, at: drawings.count - 1))   // D75
        drawingsRevision += 1
        return true
    }

    /// D50（1b-i）：**唯一**的画线样式编辑写入面。原地替换单个数组元素——流程里**没有"删"那一步**，
    /// 故 1a-iv 交接①「编辑路径 append 返 false 时绝不能已删原线」在本形状下不可表达（矛盾状态被消灭，
    /// 而不是靠调用者按正确顺序操作）。
    /// **访问级别 internal（D62）**：几何门（`visibleGeometry`）只能在持 mapper 的 UI 层，引擎判不了；
    /// 若本 API public，包外就能绕过那道门落一条渲染不出的线并被 autosave。唯一合法调用者 = 包内那条
    /// 已先验几何的 UI 编辑路由（PR-4）；源码守卫 N15 钉死调用点数量。
    /// **若干道 viewport 无关的门（下列任意一道不过 ）→ 零改动 + `drawingsRevision` 不递增 + 返 `false`**：
    ///   ⓪ 非复盘模式（D34 纵深防御，SD-7）：复盘里 `drawings` 就是已归档 record 的原训练线，
    ///      改它不可逆；复盘新画线走 `reviewDrawings`，本期复盘不获得编辑能力 → 这道门不 over-reject
    ///   ① id 非空且**恰好**匹配一条（D66；≥2 条是坏状态，绝不"改第一条碰到的"）
    ///   ② 目标 `locked == false`（D60；本构建产不出 locked=true，只挡高版本解码来的）
    ///   ③ 目标**既不携带未来未知枚举值、也不携带未来顶层字段**（D61 + codex plan-R13-F1）：判据是
    ///   raw-aware 的 `hasKnownFutureEnumValues` + `hasKnownFutureFields`（看磁盘原始字节，不是 fallback
    ///   后的解码值）。前者已含 `!entries.isEmpty`——**绝不可**写成 `knownFutureEnumPayloads()` 的
    ///   id-membership（会误灰所有已加载线）。**删除面不查这两个门**（删整条不产生"部分抹除"，
    ///   且它是这类线唯一的解封手段）。
    ///   ④ `withStyle` 语义成立（D59：派生①②/归一化/可用性单点；水平线 `.segment` 恒不可渲染 → 拒）
    @discardableResult
    func updateDrawingStyle(id: DrawingID, style: DrawingDefaultStyle) -> Bool {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        let lossy = isReview ? loadedReviewLossy : loadedDrawingsLossy
        guard !id.isEmpty else { return false }                                   // ①（D66 非空）
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }      // ①（D66 唯一）
        let old = target[i]
        guard !old.locked else { return false }                                    // ②（D60）
        // ②b 工具门（D61 同族，codex plan-R11-F1；位置由 R15-F2 从 withStyle 挪来）：本构建没写出样式
        //     矩阵的工具，我们不懂它的样式语义 → **只挡编辑，不挡新建/提交**。`.trend`/`.text` 是**已知**
        //     枚举 case，高版本写的这类线解码后一切"正常"、raw-aware 门看不见 →没这道门就会被按横线假设改写。
        guard DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }
        // ③（D61 + codex plan-R13-F1）：**两个 raw-aware 门并列**，命中即拒（spec 原文语义：
        //   携带本构建不支持的未来数据的线，一律不给改样式；用户可整条删除，删除面**不查**这两个门）。
        //   `hasKnownFutureEnumValues` 看"已知 key 的未来**值**"（已含 `!entries.isEmpty`，**绝不可**写成
        //   `knownFutureEnumPayloads()` 的 id-membership → 会误灰所有已加载线）；
        //   `hasKnownFutureFields` 看"`knownDiskKeys` 之外的未来**字段**"（它们能改变已知 key 的含义）。
        //   ⚠️ **不做「先归并、看结果」的可修复判定**：那条路（允许用户换个颜色把未来值覆盖掉以解封
        //   finalize）在 2026-07-27 由 user 裁决**退回保守版**——它牵扯"哪些 key 用户改得到 / raw 里字色跟不
        //   跟随线色 / 选的新值是否等于 fallback"等一连串细分，且在本切片**没有任何用户可见效果**（要 PR-4
        //   接上 UI 才碰得到）。留待 PR-4 之前作为独立议题定稿。
        guard !lossy.hasKnownFutureEnumValues(liveIds: [id]),
              !lossy.hasKnownFutureFields(liveIds: [id]) else { return false }
        guard let updated = old.withStyle(style) else { return false }             // ④（D59/D58 引擎支）
        // D80（1b-ii PR-1）：**内容未变 = 零副作用**。样式控件在「当前值」上仍可点，
        // 重复点同一个颜色会走到这里且 `updated == old`。原先无条件 `drawingsRevision += 1`，
        // 会让这个 no-op 触发一次无谓 autosave；更严重的是 PR-2 把入栈挂在本成功路径上时，
        // 它会把深度 1 撤销栈里唯一那条**真编辑**挤掉、不可恢复（codex R3-F2）。
        // 判据用 `DrawingObject.==`（含除 id 外全部内容分量，`locked` 也在内，Models.swift:366-375）。
        // 统一之后「`drawingsRevision` 递增 ⟺ 内容真的变了」成为不变量，PR-2 的入栈条件恰好等于它。
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))   // D75
            drawingsRevision += 1
        }
        return true
    }

    /// D69（1b-ii PR-1）：`locked` 的**语义性写入唯一入口**。
    /// 门列表刻意与 `updateDrawingStyle` 不同，逐条理由见 spec §1.1 的对照表：
    ///   ⓪ review 门（D34 纵深）、① id 非空 + 全局唯一（D66）—— **保留**；
    ///   ② locked 门（D60）—— **豁免**。带上它就永远解不开锁，这是本 API 存在的全部理由；
    ///   ②b 工具门、③ D61 raw-aware 两道门 —— **不带**。锁定不解释任何样式语义，只翻一个布尔；
    ///      原始字节由保存路径既有的 `mergeKnownFields` 逐 key 保全（D70，Task 2 举证）。
    ///   ④ `withStyle` 语义闸 —— **不经过**（该函数明写「本函数不碰 locked」）。
    /// **内容未变 = 零副作用**（D80）：返回 `true`，但 `drawingsRevision` 不递增、不触发 autosave。
    /// ⚠️ 参数内部名必须是 `newLocked` 而不是 `locked`，且必须就地构造、不抽 helper ——
    ///    否则 Task 4 的守卫（`TrainingEngine.swift` 里非拷贝直传的 `locked:` 恰好 1 处）会误判。
    @discardableResult
    func setDrawingLocked(id: DrawingID, locked newLocked: Bool) -> Bool {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        guard !id.isEmpty else { return false }                                // ①（D66 非空）
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }  // ①（D66 唯一）
        let old = target[i]
        guard old.locked != newLocked else { return true }                     // D80：内容未变 → 零副作用
        // ⚠️ 参数内部名必须仍是 `newLocked`、且必须**就地构造不抽 helper** ——
        //    L12 守卫（TrainingEngineDrawingSessionTests.swift:992）数的是
        //    「非拷贝直传的 `locked:` 写入恰好 1 处」，抽 helper 会让它误判。
        //    引入 `let updated` 不影响它（仍是就地构造，`locked: newLocked` 字面仍在本函数体内）。
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: old.anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode,
            locked: newLocked,                                                 // ← 唯一真正改动的字段
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor)
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))   // D75
            drawingsRevision += 1
        }
        return true
    }

    /// D136（P1c 第 3 片）：`drawings` 的**第 5 个**写入面 —— 改某条线的某个锚点。
    /// 唯一生产调用点 = 节点拖动的收尾路径（`ChartContainerView.Coordinator`）。
    ///
    /// **门列表**（逐条对照既有写入面重新论证，⛔ 不照抄）：
    ///   ⓪ 非复盘（D34 纵深，同 `updateDrawingStyle` / `deleteDrawing(id:)`）
    ///   ① id 非空 + 全局**恰好**一条（D66）
    ///   ② `!old.locked`（D60）——⚠️ 这是**第二层**，第一层在探针（D139）
    ///   ②b 工具门（本构建不懂其样式语义的工具，同样不懂它的锚点语义）
    ///   ③ raw-aware 两道（D61）：改锚点是「部分改写」，与删整条性质不同
    ///   ④ `anchorIndex` 在范围内 —— Swift 数组越界是 **trap**，`do/catch` 接不住
    ///   ⑤ `anchor.period == old.period`（D29 + N8）：混周期锚点 = 后续 candleIndex 被按错误周期解释
    ///   ⑥ **内容未变 ⇒ 返 `true` 且零副作用**（D80）
    ///
    /// ⛔ **本接口不含、也不声称含几何门** —— 引擎没有 mapper（同 `deleteDrawing(id:)` 头注）。
    /// 夹回边界发生在界面层（D137）。
    @discardableResult
    func updateDrawingAnchor(id: DrawingID, anchorIndex: Int, anchor: DrawingAnchor) -> Bool {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        let lossy = isReview ? loadedReviewLossy : loadedDrawingsLossy
        guard !id.isEmpty else { return false }                                // ①
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }  // ①
        let old = target[i]
        guard !old.locked else { return false }                                // ②
        guard DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }  // ②b
        guard !lossy.hasKnownFutureEnumValues(liveIds: [id]),
              !lossy.hasKnownFutureFields(liveIds: [id]) else { return false }   // ③
        guard old.anchors.indices.contains(anchorIndex) else { return false }  // ④
        guard anchor.period == old.period else { return false }                // ⑤
        var anchors = old.anchors
        anchors[anchorIndex] = anchor
        // 逐字段拷贝，只换 anchors。⚠️ `isExtended` 由 lineSubType 派生、**不由锚点派生**
        //（`Models.swift:260` / `:320-322`）⇒ 拷贝即可；`period` **显式传 old.period**
        //（⛔ 不让 init 从 anchors.first 现取——那会让门 ⑤ 变成摆设）。
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor)
        // ⑥ D80：**短路的条件是「相等」**（生产范式 `guard updated != old else { return true }`，`:1219`）。
        // ⛔ 写反成「不相等就短路」会恰好覆盖所有真正改变锚点的拖动 ⇒ 松手报成功却没写、线当场弹回。
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    /// P2b（D180）：原子替换整组锚点（周期线整移、时间尺同步水平拉动），一次调用 = 撤销栈 1 条 `.replaced`。
    /// 6 道守卫与 `updateDrawingAnchor` 对齐；仅多要求 `anchors.count == old.anchors.count` 与全部同周期。
    @discardableResult
    func updateDrawingAnchors(id: DrawingID, anchors: [DrawingAnchor]) -> Bool {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        let lossy = isReview ? loadedReviewLossy : loadedDrawingsLossy
        guard !id.isEmpty else { return false }
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }
        let old = target[i]
        guard !old.locked else { return false }
        guard DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }
        guard !lossy.hasKnownFutureEnumValues(liveIds: [id]),
              !lossy.hasKnownFutureFields(liveIds: [id]) else { return false }
        guard anchors.count == old.anchors.count else { return false }
        guard anchors.allSatisfy({ $0.period == old.period }) else { return false }
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor)
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    /// P1c-6（N7–N10 / 3A）：删除折线的单个锚点，重连剩余节点并记一条 `.replaced` 进主撤销栈。
    /// 门控（任意不满足 → false + drawingsRevision 零增量）：
    ///   ⓪ 非复盘模式
    ///   ① id 非空且唯一匹配
    ///   ② locked == false
    ///   ②b 仅 .polyline 且 isEditableToolType
    ///   ③ 无已知未来未知枚举值或未知顶层字段
    ///   ④ 3A：删前 `anchors.count > 2`（不得留下单锚折线）且 `anchorIndex` 越界保护
    @discardableResult
    func removeDrawingAnchor(id: DrawingID, anchorIndex: Int) -> Bool {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        let lossy = isReview ? loadedReviewLossy : loadedDrawingsLossy
        guard !id.isEmpty else { return false }
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return false }
        let old = target[i]
        guard !old.locked else { return false }
        guard old.toolType == .polyline,
              DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }
        guard !lossy.hasKnownFutureEnumValues(liveIds: [id]),
              !lossy.hasKnownFutureFields(liveIds: [id]) else { return false }
        guard old.anchors.count > 2, old.anchors.indices.contains(anchorIndex) else { return false }

        var anchors = old.anchors
        anchors.remove(at: anchorIndex)
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor
        )
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    private func editableTextDrawingIndex(id: DrawingID) -> Int? {
        let isReview = (flow.mode == .review)
        let target = isReview ? reviewDrawings : drawings
        let lossy = isReview ? loadedReviewLossy : loadedDrawingsLossy
        guard !id.isEmpty else { return nil }
        let matches = target.indices.filter { target[$0].id == id }
        guard matches.count == 1, let i = matches.first else { return nil }
        let old = target[i]
        guard !old.locked,
              old.toolType == .text,
              DrawingStyleAvailability.isEditableToolType(.text) else { return nil }
        guard !lossy.hasKnownFutureEnumValues(liveIds: [id]),
              !lossy.hasKnownFutureFields(liveIds: [id]) else { return nil }
        return i
    }

    /// P3（D189）：原子更新文字标注文本（6 道门 + 非空/纯空白拒写 + D80 未变短路）。
    @discardableResult
    func updateDrawingText(id: DrawingID, text: String) -> Bool {
        guard let i = editableTextDrawingIndex(id: id) else { return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let isReview = (flow.mode == .review)
        let old = isReview ? reviewDrawings[i] : drawings[i]
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: old.anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor
        )
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    /// P3（D189）：原子更新文字标注样式与尾巴（允许历史越界字号在不变前提下仅改色/形式）。
    @discardableResult
    func updateDrawingTextStyle(
        id: DrawingID,
        fontSize: Int,
        textColorToken: DrawingColorToken,
        textForm: TextForm,
        tailAnchor: DrawingAnchor?
    ) -> Bool {
        guard let i = editableTextDrawingIndex(id: id) else { return false }
        let isReview = (flow.mode == .review)
        let old = isReview ? reviewDrawings[i] : drawings[i]
        if let tailAnchor {
            guard tailAnchor.period == old.period, tailAnchor.price.isFinite else { return false }
        }
        if fontSize != old.fontSize {
            guard DrawingTextDefaultStyle.uiFontSizeRange.contains(fontSize) else { return false }
        }
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: old.anchors,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: textColorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: fontSize,
            textColorToken: textColorToken, textForm: textForm,
            tailAnchor: tailAnchor
        )
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    /// P3（D189）：原子更新文字标注主锚与尾巴几何（D80 未变短路）。
    @discardableResult
    func updateDrawingTextGeometry(id: DrawingID, anchor: DrawingAnchor, tailAnchor: DrawingAnchor?) -> Bool {
        guard let i = editableTextDrawingIndex(id: id) else { return false }
        let isReview = (flow.mode == .review)
        let old = isReview ? reviewDrawings[i] : drawings[i]
        guard anchor.period == old.period, anchor.price.isFinite else { return false }
        if let tailAnchor {
            guard tailAnchor.period == old.period, tailAnchor.price.isFinite else { return false }
        }
        let updated = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: [anchor],
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: tailAnchor
        )
        guard updated != old else { return true }
        if isReview {
            reviewDrawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            reviewDrawingsRevision += 1
        } else {
            drawings[i] = updated
            recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))
            drawingsRevision += 1
        }
        return true
    }

    /// review-redesign Task 10 + P5 D16：复盘新画线唯一写入面——追加进 `reviewDrawings`（不触碰 `drawings`，
    /// 并拒绝与 `drawings` 或 `reviewDrawings` 重名的 id）。
    @discardableResult
    func appendReviewDrawing(_ drawing: DrawingObject) -> Bool {
        guard isPeriodConsistent(drawing) else { return false }  // 1a-iv fail-closed：坏数据不入库
        guard isRenderableSubType(drawing) else { return false }  // D67：仅对水平工具拒 .segment 等恒不可渲染值（见 helper）
        guard !drawing.id.isEmpty,
              !drawings.contains(where: { $0.id == drawing.id }),
              !reviewDrawings.contains(where: { $0.id == drawing.id }) else { return false } // D16/D66
        reviewDrawings.append(drawing)
        recordDrawingUndoDelta(.inserted(after: drawing, at: reviewDrawings.count - 1))
        reviewDrawingsRevision += 1
        return true
    }

    /// 1a-iv（codex plan-R4/R5-high）：新画线入库的**单一校验点**。锚必须全部同 period，且 `period` 字段
    /// 与锚一致 —— 否则就是坐标系错乱的坏数据（`belongsToPanel` 按 `drawing.period` 归属面板，
    /// 锚却按各自 period 的 candleIndex 解释）。
    /// **空锚故意放行（codex plan-R8-medium）**：空锚对象既画不出也命不中（渲染侧 `visibleGeometry`
    /// 已 fail-closed），它**不属于**本期要防的那类坏数据；而 append 是 public 面，把「空锚」也拒掉等于给
    /// 「已解码 / 已编辑的既有对象经 append 回写时被静默丢弃」开了口子 —— 数据丢失比一条画不出的空线严重得多。
    /// 本判据因此只回答一个问题：**锚之间、以及锚与 `period` 字段，是否自洽**。
    /// **只管新增写入**：resume（init 的 `self.drawings = …`）与复盘装载（`reviewDrawings = l.drawings`）
    /// 是整体赋值、不经这里 —— 在历史数据装载路径上 fail-closed 会静默吞掉用户已画好的线（见「已知残留 3」）。
    private func isPeriodConsistent(_ d: DrawingObject) -> Bool {
        guard let p = d.anchors.first?.period else { return true }   // 空锚：行为与 1a-iv 之前逐字一致
        return d.anchors.allSatisfy { $0.period == p } && d.period == p
    }

    /// D67 子类可渲染判据（append 家族单一真相）。
    /// **whole-branch codex re-attest R1**：`horizontalLineSubTypeEnabled` 明写「本期只实现水平线」
    /// （`.segment` 恒灰）——那条规则**只对水平工具成立**。此前 append 对**所有** toolType 无条件套它，
    /// 会把合法的非水平 `.segment`（如 P1c 的 `.trend` 线段）在共享引擎边界静默拒 →
    /// `routeDrawingCommit` 又吞返回值 → 静默丢线。故把横规则限定在 `.horizontal`；非水平工具的
    /// 子类矩阵属 P1c、不在本期此横规则内（helper 头注同一 YAGNI 立场），此期不产非水平线故行为等价。
    /// **纵深防御降级的记录（PR-1 Opus 终审 Minor ②，1b-i 切片2 裁决：append 侧不补门）**：
    /// ⚠️ 别与**编辑面**的工具门（`isEditableToolType`，codex plan-R11-F1）混为一谈——那道门是"改写保守"，
    /// 这里是"进来宽松"，两者刻意不对称（拒绝进来 = 丢数据；放行改写 = 污染高版本数据）。本 helper 限定横规则后，
    /// append 边界不再顺带拦「本期未实现的工具」。这**今天不是洞**：会话/提交侧已 fail-close 到唯一实现的
    /// 水平线（`DrawingSession.activate` 只被顶栏画图钮以 `.horizontal` 调用），decode/resume 走整组赋值
    /// 不经 append。补一道「只许 implemented 工具」的门反而会**重犯 PR-1 那个 over-reject**
    /// （把只对某类型成立的规则套到所有类型 → 对 P1c 的合法数据静默拒），故按 YAGNI 不补，
    /// 留待 P1c 定义完整的 toolType × lineSubType 矩阵时一并处理。
    private func isRenderableSubType(_ d: DrawingObject) -> Bool {
        DrawingStyleAvailability.isRenderableSubType(d.lineSubType, toolType: d.toolType)
    }

    /// `deleteDrawing(at:)` 的 `reviewDrawings` 对应版本（复盘侧删除）。越界 trap，同风格。
    func removeReviewDrawing(at index: Int) {
        precondition(reviewDrawings.indices.contains(index), "removeReviewDrawing index out of bounds")
        reviewDrawings.remove(at: index)
        clearDrawingUndoStack()
        reviewDrawingsRevision += 1
    }

    /// P5（D210）：单条原训练线永久隐藏 / 显示。只操作 `loadedReviewHiddenIds`，绝不触碰 `drawings`（原训练线只读）。
    @discardableResult
    public func setReviewOriginalHidden(_ id: DrawingID, hidden: Bool, recordUndo: Bool = true) -> Bool {
        guard flow.mode == .review, !id.isEmpty else { return false }
        guard drawings.contains(where: { $0.id == id }) else { return false }
        let before = loadedReviewHiddenIds
        let after = hidden ? (before.contains(id) ? before : before + [id]) : before.filter { $0 != id }
        guard after != before else { return false }
        loadedReviewHiddenIds = after
        reviewDrawingsRevision += 1
        if recordUndo {
            recordReviewHiddenUndoDelta(.init(before: before, after: after))
        }
        return true
    }

    /// P5.1：批量持久隐藏 / 恢复本局全周期原训练线。只操作 `loadedReviewHiddenIds`，绝不触碰 `drawings`（原训练线只读）。
    /// - `hidden == true`：将 `drawings` 中全部非空且未隐藏的原训练线 ID 追加写入 `loadedReviewHiddenIds`（保序去重，保留既有隐藏子集顺序以支持单步精确撤销）。
    /// - `hidden == false`：清空 `loadedReviewHiddenIds`。
    /// - 零净变化时返回 `false`，不递增 `reviewDrawingsRevision` 且不覆盖撤销栈。
    @discardableResult
    public func setAllReviewOriginalsHidden(_ hidden: Bool, recordUndo: Bool = true) -> Bool {
        guard flow.mode == .review else { return false }
        let before = loadedReviewHiddenIds
        let after: [DrawingID]
        if hidden {
            var seen = Set(before)
            var next = before
            for drawing in drawings where !drawing.id.isEmpty {
                if seen.insert(drawing.id).inserted {
                    next.append(drawing.id)
                }
            }
            after = next
        } else {
            after = []
        }
        guard after != before else { return false }
        loadedReviewHiddenIds = after
        reviewDrawingsRevision += 1
        if recordUndo {
            recordReviewHiddenUndoDelta(.init(before: before, after: after))
        }
        return true
    }

    /// review-redesign Task 10：画线提交路由单一真相——`review` 模式写 `reviewDrawings`，其余
    /// （normal/replay）写 `drawings`。UIKit commit 路径（`ChartContainerView.handleDrawingTap`）调用
    /// 本方法而非直接判 `flow.mode`，使路由逻辑落在平台无关引擎层，可被 host `swift test` 覆盖
    /// （承载 commit 手势的 UIKit 文件本身在纯 macOS host 不编译）。
    /// **关键不变量**：review commit 绝不写 `drawings`（不污染原训练记录）。
    /// review-redesign Task 3：路由前先盖戳 `revealTick = tick.globalTickIndex`（提交那一刻的全局
    /// tick），使 `RenderStateBuilder.make` 的渐显判据（`revealTick <= tick`）对这条画线生效。
    /// **为何这里吞掉 append 的返回值是安全的（PR-1 Opus 终审 Minor ①，1b-i 切片2 补记）**：
    /// 本路由是**纯 append** 语义——被拒 = no-op（一条线没进库），**不存在"已删原线"的中间态**，故丢弃
    /// 返回值不会造成静默数据丢失（最坏是这一次提交没生效，用户再点一次即可；其唯一调用点
    /// `handleDrawingTap` 已先验 `visibleGeometry`，真被引擎拒的只可能是坏数据）。
    /// ⚠️ **但编辑路径绝不可扩到这里**（1b-i 切片2 的 `updateDrawingStyle` 是**原地替换**、不经本路由）：
    /// 一旦有人把「删旧 + append 新」式编辑接进本函数，吞掉的 `false` 就变成**静默丢线**
    /// （codex WB R2-high 原始 finding 的形状）。要扩本路由，必须同时消费返回值并在失败时回滚。
    func routeDrawingCommit(_ drawing: DrawingObject) {
        let stamped = DrawingObject(
            id: drawing.id, toolType: drawing.toolType, anchors: drawing.anchors,
            isExtended: drawing.isExtended, panelPosition: drawing.panelPosition,
            revealTick: tick.globalTickIndex,               // 仅盖 revealTick
            period: drawing.period, lineSubType: drawing.lineSubType, lineStyle: drawing.lineStyle,
            thickness: drawing.thickness, colorToken: drawing.colorToken, labelMode: drawing.labelMode,
            locked: drawing.locked, text: drawing.text, fontSize: drawing.fontSize,
            textColorToken: drawing.textColorToken, textForm: drawing.textForm, tailAnchor: drawing.tailAnchor)
        if flow.mode == .review {
            appendReviewDrawing(stamped)
        } else {
            appendDrawing(stamped)
        }
    }

    /// 提交当前 drawing：dispatch reducer `.drawingCommitted` 退出 `.drawing` → `.autoTracking`
    /// （RFC §4.4 总纲注记：画线激活-FSM handler 家族，user 2026-06-13 裁决 supersede neck）。
    /// 封装 snapshot.frozen.baseRevision 细节（caller 不碰 revision）。非 drawing 态 no-op（幂等）。
    /// 不改 `drawings`（数据投影是 `appendDrawing` 的职责）；不 bump revision（reducer 契约）。
    /// **全局会话开着时 = 结束整场会话**（codex whole-branch R3-high）：画线在本期起是全局的，
    /// 「让某个面板退出画线 FSM」这件事在新模型里**就等于**「结束这场画线会话」——不存在只让一个面板
    /// 退出、另一个还留在 .drawing 的合法状态。
    /// 这里**绝不能 no-op**：`activateDrawingTool(...)` 之后跟一句 `commitDrawing(panel:)` 是本包既有的
    /// 公共用法，若静默什么都不做，调用者就被永久卡在画线模式里出不去（比漂移更糟）。
    /// 会话没开时：保持原有的面板级 FSM 语义（reducer handler 家族的既有契约，FSM 测试覆盖）。
    public func commitDrawing(panel: PanelId) {
        if drawingSession.drawingModeActive { endDrawingSessionIfActive(); return }
        commitDrawingUnchecked(panel: panel)
    }

    /// 取消当前 drawing：dispatch reducer `.drawingCancelled` 退出 `.drawing` → `.autoTracking`。
    /// 非 drawing 态 no-op。无数据投影。
    /// 会话开着时同 `commitDrawing`：等于结束整场会话（绝不 no-op，否则调用者卡死在画线模式）。
    public func cancelDrawing(panel: PanelId) {
        if drawingSession.drawingModeActive { endDrawingSessionIfActive(); return }
        cancelDrawingUnchecked(panel: panel)
    }

    /// 面板级提交的**原始实现**（不看会话，直接退 reducer 的 .drawing）。
    /// 仅供会话收口路径与「会话未开」的面板级 FSM 语义使用。
    private func commitDrawingUnchecked(panel: PanelId) {
        guard case .drawing(let snap) = panelState(panel).interactionMode else { return }
        _ = reduce(.drawingCommitted(baseRevision: snap.frozen.baseRevision), on: panel)
    }

    /// 面板级取消的**原始实现**（不看会话，直接退 reducer 的 .drawing）。
    /// 仅供会话收口路径使用：调用者必须自己保证会话真相已经处理好。
    func cancelDrawingUnchecked(panel: PanelId) {
        guard case .drawing(let snap) = panelState(panel).interactionMode else { return }
        _ = reduce(.drawingCancelled(baseRevision: snap.frozen.baseRevision), on: panel)
    }

    // MARK: P1b-1a-ii：全局画线会话（D42；review-redesign Task 4 的「按 activePanel 互斥」模型已退役）

    /// 指定面板当前是否处于画线态（面板级 FSM 查询；**不是**「能不能画」的判据——
    /// 那个判据是唯一的 `drawingSession.drawingModeActive`）。
    public func isDrawingActive(on panel: PanelId) -> Bool {
        if case .drawing = panelState(panel).interactionMode { return true }
        return false
    }

    /// 取消画线：**整场收干净**（全局会话 + 全部槽位），任何情况下都不会静默 no-op。
    public func cancelDrawingAllPanels() {
        stopAllDeceleration()
        let slots = allSlotIdsWithStates
        for slot in slots {
            setActiveBounds(nil, panel: slot)
        }
        let wasActive = drawingSession.drawingModeActive
        drawingSession.deactivate()                 // 幂等：先落会话真相
        if wasActive != drawingSession.drawingModeActive { clearDrawingUndoStack() }
        for slot in slots {
            cancelDrawingUnchecked(panel: slot)
            normalizeOffsetForCurrentBounds(panel: slot)
        }
    }

    /// D42 浮动钮唯一入口：全局开/关画线会话（**不属于任何面板**，与 activePanel 无关）。
    public func toggleDrawingMode() {
        if drawingSession.drawingModeActive {
            endDrawingSessionIfActive()
        } else {
            beginDrawingSession(tool: .horizontal)   // 本期只有水平线（工具选择在 1a-iii）
        }
    }

    /// 画线激活（兼容面）。**本期起画线是全局会话**：不再存在「只在某一个面板画线」这回事，
    /// 故本方法等价于开启全局画线会话（两个面板一起进 .drawing + 置会话真相）。
    /// `panel` 参数保留仅为源码兼容（全局会话覆盖两个面板），语义上被忽略。
    /// 直接武装单个面板的原始能力保留在 internal 的 `armPanelForDrawing`（仅会话收口路径与 FSM 测试使用）——
    /// 公共面不再能造出「面板在 .drawing 但会话没开」的裂脑状态。
    public func activateDrawingTool(_ tool: DrawingToolType, panel: PanelId) {
        beginDrawingSession(tool: tool)
    }

    /// 开会话：**两个面板**一起进 `.drawing`（D42：上下都能画）+ 置真相。
    /// **事务性（commit-last，codex plan-R9-high）**：先武装两个面板，**两个都真的进了 `.drawing` 才**置
    /// `drawingModeActive`；有任何一个没进（`armPanelForDrawing` 依赖 `renderBounds`/reducer 态，
    /// 理论上可能不生效）→ **回滚**，绝不留下「铅笔钮亮着、点图却没反应」的卡死态。
    /// 顺序不能反：先置真相再武装，中间一旦失败就是坏状态；先武装再置真相，失败时干净回滚。
    public func beginDrawingSession(tool: DrawingToolType) {
        // fail-closed：只放行「真的能提交」的工具。放进来一个 shouldCommit 永远为 false 的工具 =
        // 用户进了画线模式、点了半天、一条线也画不出来、只能取消（codex whole-branch R2-high）。
        guard DrawingToolType.implemented.contains(tool) else { return }
        armRequiredPanelsForDrawing(tool)
        guard areRequiredPanelsArmedForDrawing() else {
            let wasActive = drawingSession.drawingModeActive
            cancelDrawingAllPanels()          // 回滚（此刻会话仍未开 → fail-closed 守卫放行）
            drawingSession.deactivate()       // 幂等；确保工具/pending 不残留
            if wasActive != drawingSession.drawingModeActive { clearDrawingUndoStack() }   // D103
            return
        }
        let wasActive = drawingSession.drawingModeActive
        drawingSession.activate(tool: tool)   // 两面板都武装好了，才认会话开启
        // ⚠️ D103：`activate` 对 `drawingModeActive` 是**幂等**的（DrawingSession.swift:202 第一行就置 true）。
        //    会话已开时再调一次 begin 会走到这里却**没有翻转** —— 无条件清栈会悄悄抹掉一条有效撤销记录
        //    （用户什么都没做，↩ 就灰了）。N-Q5 就是把那种实现直接测红的档。
        if wasActive != drawingSession.drawingModeActive { clearDrawingUndoStack() }
    }

    /// 结束会话：清真相 + 两面板退出 `.drawing`。幂等（未开会话时全 no-op）。
    /// **D45 单一收口点**：所有会把面板硬切回 `.autoTracking` 的动作（`.tradeTriggered` /
    /// `.periodComboSwitched`）末尾都调它 —— 否则「全局开关还 true、面板已被打回 autoTracking」
    /// 就是一条静默漂移（铅笔钮亮着但点图没反应）。母 spec 终局是画线模式下底栏换成画线工具栏
    /// （1a-iii）→ 那时买卖钮不存在，本路径自然不可达；本期以「下单即隐式退出画线」收敛。
    public func endDrawingSessionIfActive() {
        guard drawingSession.drawingModeActive else { return }
        stopAllDeceleration()
        let slots = allSlotIdsWithStates
        for slot in slots {
            setActiveBounds(nil, panel: slot)
        }
        let wasActive = drawingSession.drawingModeActive
        drawingSession.deactivate()
        if wasActive != drawingSession.drawingModeActive { clearDrawingUndoStack() }   // D103
        for slot in slots {
            cancelDrawingUnchecked(panel: slot)
            normalizeOffsetForCurrentBounds(panel: slot)
        }
    }

    // MARK: 撤销栈（1b-ii 撤销 PR）—— D74 存引擎 / D75 入栈点 / D101 入栈条件
    // ⚠️ 存储属性 `drawingUndoEntry` 本身声明在类体里（`:30` 附近，extension 不能加存储属性）；
    //    本 extension 与它同文件，靠 `private` 的同文件可见性直接读写。

    /// ④↩ 亮的条件（D78 + P5 D211）：栈非空**且**栈顶尚未被撤销（活跃态与复盘态统一启用，复盘态经 `applyUndoEntry` 按层路由至 `reviewDrawings` / `loadedReviewHiddenIds`）。
    /// ⚠️ **与选中态无关、与几何无关** —— 撤销是会话级操作，不需要选中任何线，也不需要那条线
    ///    此刻看得见。这是本片唯一**不**共享 `selectionGeometryVisible` 的底栏判据，属**刻意不对称**，
    ///    后人不要"顺手统一"（D78 逐字）。
    var canUndoDrawing: Bool { drawingUndoEntry.map { !$0.isUndone } ?? false }

    /// ⑤↪ 亮的条件（D78）：存在一个**已被撤销**的栈顶。理由同上，刻意不对称。
    var canRedoDrawing: Bool { drawingUndoEntry?.isUndone ?? false }

    /// 清空撤销栈。**两类调用者共用同一个函数**（语义都是"栈作废"）：
    ///   ① 会话状态**真翻转**时（D74 / D103，见 begin/end/cancel 三处）；
    ///   ② 有人绕过栈直接改了 `drawings`、让已存下标失准时（D79 第一层，Task 4）。
    /// ⚠️ 整支终审 Minor-3：第二句 `drawingActionScope?.aborted = true` 防的是「作废发生在一个
    ///    **已打开的**『一次动作作用域』内部」这种情况——若不 abort，`performDrawingAction` 收尾时
    ///    会无条件用它移位前捕获的 delta 建一条**新**记录，把这次作废原样推翻。今天不可达（生产代码
    ///    里没有任何调用点会在作用域内部触发清栈），但这是根因作废（D79 第一层）与动作归并（D102）
    ///    两层之间唯一一条没被组合验证过的缝，补一行堵死它。
    private func clearDrawingUndoStack() { drawingUndoEntry = nil; drawingActionScope?.aborted = true }

    /// D102：把 `body` 里发生的写入合并成**一条**撤销记录。
    ///
    /// **为什么需要它**：自动选中片（D86）让画线态的一次改样式变成**两处写入** ——
    /// 先写「本局默认」（`DrawingSession`），再 best-effort 改「那条线」（引擎）。
    /// 入栈点在引擎的四个写入 API 里（D74/D75），它**看不见**前面那次默认写入；
    /// 照原样各入一条，深度 1 的栈会让第二条把第一条挤掉 —— 正是交接 §10.1 点名的坏结果。
    ///
    /// **为什么不把入栈搬到路由层**：D74 的理由「入栈必须与写入同处，否则'写了却忘了入栈'
    /// 要靠人记」一个字都没过时（1b-i 的 D56 已经证明过一次）。本作用域是在**不破坏**那条理由
    /// 的前提下，补上「一次动作可以跨两个写入面」这件 spec 当时没有的事。
    ///
    /// **唯一调用点** = `DrawingEditRouter.applyPanelStyleMutation`（守卫 U-G5 钉死）。
    /// 其余三条动作路径（删线 / 锁定 / 画线提交）**不包作用域**，写入 API 直接自成一条记录。
    func performDrawingAction(_ body: () -> Void) {
        // 嵌套 = 「哪一层算一个动作」无法定义 → fail-closed：整个外层动作作废，绝不 crash。
        guard drawingActionScope == nil else {
            drawingActionScope?.aborted = true
            body()
            return
        }
        drawingActionScope = DrawingActionScope(
            tool: drawingSession.activeDrawingTool,
            defaultBefore: drawingSession.defaultStyle,
            textDefaultBefore: drawingSession.textDefaultStyle,
            delta: nil,
            aborted: false
        )
        body()
        let scope = drawingActionScope
        drawingActionScope = nil

        guard let scope, !scope.aborted else { clearDrawingUndoStack(); return }
        let after = drawingSession.defaultStyle
        let defaultChanged = (after != scope.defaultBefore)
        let textDefaultAfter = drawingSession.textDefaultStyle
        let textDefaultChanged = (textDefaultAfter != scope.textDefaultBefore)

        // D101：`drawings` 没变就不入栈 —— 只改了本局默认的动作**撤不回来**，这是已接受残留。
        guard let delta = scope.delta else {
            // 仅当同一工具（或同为 nil 基线）后续又独立改了默认样式，才让栈顶 defaultDelta 失效；
            // 切到别的工具改它的记忆样式不得清掉此前这条线的 defaultDelta。
            if defaultChanged, drawingUndoEntry?.defaultDelta?.tool == scope.tool {
                drawingUndoEntry?.defaultDelta = nil
            }
            if textDefaultChanged {
                drawingUndoEntry?.textDefaultDelta = nil
            }
            return
        }
        // ⚠️ 实参顺序 = 声明顺序 `drawingsDelta` → `isUndone` → `defaultDelta` → `textDefaultDelta`（codex plan-R1）。
        drawingUndoEntry = DrawingUndoEntry(
            drawingsDelta: delta,
            isUndone: false,
            defaultDelta: defaultChanged
                ? DrawingDefaultStyleDelta(before: scope.defaultBefore, after: after, tool: scope.tool) : nil,
            textDefaultDelta: textDefaultChanged
                ? DrawingTextDefaultStyleDelta(before: scope.textDefaultBefore, after: textDefaultAfter) : nil)
    }

    /// 入栈单点。**唯一**被四个写入 API 的成功路径调用（D75）。
    /// **位置纪律**：必须紧贴 `drawingsRevision += 1` —— D80 之后
    /// 「`drawingsRevision` 递增 ⟺ `drawings` 内容真的变了」是不变量，而入栈条件**恰好等于**它（D101）。
    /// 同条件同位置 ⇒ 「入栈与 revision 不同步」这个坏状态不可表达，而不是靠实施者两处都记得写。
    private func recordDrawingUndoDelta(_ delta: DrawingUndoEntry.DrawingsDelta) {
        if drawingActionScope != nil {
            // 一个作用域内只允许**一次** `drawings` 改动（D102）。第二次到达 = 我们对
            // 「一个动作」的建模已经与现实脱节 → fail-closed 作废，**绝不 crash**
            // （这条路径在生产里不可达，但 crash 会把一个建模问题变成用户可见的闪退）。
            if drawingActionScope?.delta != nil { drawingActionScope?.aborted = true }
            else { drawingActionScope?.delta = delta }
            return
        }
        // 深度 1：新动作直接覆盖栈顶，redo 位随之清空（D25）。
        drawingUndoEntry = DrawingUndoEntry(drawingsDelta: delta, isUndone: false)
    }

    private func recordReviewHiddenUndoDelta(_ delta: DrawingUndoEntry.HiddenIdsDelta) {
        if drawingActionScope != nil {
            drawingActionScope?.aborted = true
            return
        }
        drawingUndoEntry = DrawingUndoEntry(
            drawingsDelta: nil,
            isUndone: false,
            hiddenOriginalIdsDelta: delta
        )
    }

    /// ④↩：撤销一步。返回 `false` = 没做任何事（空栈 / 栈顶已撤销 / 陈旧栈项）。
    /// **不接受任何外部参数** —— 这个签名本身就是信任边界（D76 / D79 第三条）。
    @discardableResult
    func undoDrawing() -> Bool {
        guard var entry = drawingUndoEntry, !entry.isUndone else { return false }
        guard applyUndoEntry(entry, direction: .undo) else { return false }   // 失败时它内部已作废栈
        entry.isUndone = true
        drawingUndoEntry = entry
        return true
    }

    /// ⑤↪：前进一步。**恒用 `after` 快照，绝不从当前默认样式 / 当前选中态重算**（D25 / D76）。
    @discardableResult
    func redoDrawing() -> Bool {
        guard var entry = drawingUndoEntry, entry.isUndone else { return false }
        guard applyUndoEntry(entry, direction: .redo) else { return false }
        entry.isUndone = false
        drawingUndoEntry = entry
        return true
    }

    /// undo / redo 的**唯一**执行单点（D79 第三条：它俩共用这一个私有函数）。
    ///
    /// **为什么不复用四个写入 API**（本片最容易做错的一处，D76 逐条）：
    ///   · `insert(at:)` 根本不存在 —— `appendDrawing` 只能 append，用它撤销删除会把线放到数组末尾
    ///     = **z-order 变了**，之后在同一位置单击选中的不再是原来那条（D25 / D33 / D40 点名的正是这个）；
    ///   · `updateDrawingStyle` 会被 D60 的 locked 门与 D61 的 raw-aware 门挡住 →
    ///     「撤销一条带未来数据线的锁定」直接走不通。
    /// **那些门为什么可以不走**：它们防的是**外部传进来的坏数据**；而 before / after 是引擎自己刚才
    /// 吐出来的、**已经过完整门列表**的快照。
    ///
    /// **D79 第二层：前置条件逐 case 写死，任一不成立 → 返 `false`、`drawings` 不动、
    /// `drawingsRevision` 不递增、并把整个撤销栈作废**（fail-closed，不留半吊子状态）。
    /// ⚠️ Swift 数组越界是 **trap（进程直接崩）**，`do/catch` 接不住；不越界但身份对不上时，则是
    ///    **删掉 / 改写了另一条线**，然后 `drawingsRevision += 1` 让这个坏状态被 autosave 固化。
    ///    所以校验必须在**任何一次突变之前**跑完。
    ///
    /// ⚠️ **本函数自身绝不入栈**（D79 第三条）：不调 `recordDrawingUndoDelta`，也不经过四个写入 API。
    ///    否则「撤销一次锁定」会把这次撤销本身又推进栈里，第二次点 ↩ 的行为无法定义。
    private func applyUndoEntry(_ entry: DrawingUndoEntry, direction: DrawingUndoDirection) -> Bool {
        let isReview = (flow.mode == .review)
        if entry.hiddenOriginalIdsDelta != nil && !isReview {
            clearDrawingUndoStack(); return false
        }
        if let d = entry.drawingsDelta {
            if isReview {
                switch (d, direction) {
                case (.inserted(let obj, let index), .undo), (.removed(let obj, let index), .redo):
                    guard reviewDrawings.indices.contains(index), reviewDrawings[index].id == obj.id else {
                        clearDrawingUndoStack(); return false
                    }
                    reviewDrawings.remove(at: index)

                case (.inserted(let obj, let index), .redo), (.removed(let obj, let index), .undo):
                    guard (0...reviewDrawings.count).contains(index),
                          !drawings.contains(where: { $0.id == obj.id }),
                          !reviewDrawings.contains(where: { $0.id == obj.id }) else {
                        clearDrawingUndoStack(); return false
                    }
                    reviewDrawings.insert(obj, at: index)

                case (.replaced(let before, let after, let index), _):
                    let target = (direction == .undo) ? before : after
                    guard reviewDrawings.indices.contains(index), reviewDrawings[index].id == target.id else {
                        clearDrawingUndoStack(); return false
                    }
                    reviewDrawings[index] = target
                }
            } else {
                switch (d, direction) {

                // 目标操作：remove(at: index)
                case (.inserted(let obj, let index), .undo), (.removed(let obj, let index), .redo):
                    guard drawings.indices.contains(index), drawings[index].id == obj.id else {
                        clearDrawingUndoStack(); return false
                    }
                    drawings.remove(at: index)

                // 目标操作：insert(obj, at: index)
                case (.inserted(let obj, let index), .redo), (.removed(let obj, let index), .undo):
                    guard (0...drawings.count).contains(index),
                          !drawings.contains(where: { $0.id == obj.id })          // 防 D66 的重复 id
                    else { clearDrawingUndoStack(); return false }
                    drawings.insert(obj, at: index)

                // 目标操作：drawings[index] = obj
                case (.replaced(let before, let after, let index), _):
                    let target = (direction == .undo) ? before : after
                    guard drawings.indices.contains(index), drawings[index].id == target.id else {
                        clearDrawingUndoStack(); return false
                    }
                    drawings[index] = target
                }
            }
        }
        if let h = entry.hiddenOriginalIdsDelta {
            loadedReviewHiddenIds = (direction == .undo) ? h.before : h.after
        }

        // D102：本局默认与那条线是**同一个动作**的两半，一并回滚 / 一并重做。
        // 写它会经 `DrawingSession.defaultStyle` 的 @Observable 变化触发 autosave
        // （TrainingView 的 DrawingAutosaveTriggersModifier，D94）—— 本片不新增任何触发器。
        if let dd = entry.defaultDelta {
            drawingSession.setDefaultStyle(direction == .undo ? dd.before : dd.after, for: dd.tool)
        }
        if let tdd = entry.textDefaultDelta {
            drawingSession.setTextDefaultStyle(direction == .undo ? tdd.before : tdd.after)
        }
        if isReview {
            reviewDrawingsRevision += 1
        } else {
            drawingsRevision += 1     // 照常触发 autosave（D56：与四个写入 API 同一个 dirty 信号）
        }
        return true
    }
}

#if DEBUG
extension TrainingEngine {
    /// preview fixture 的 base K 线根数；maxTick 由它派生，保证 tick 不越界（codex R3-F2）。
    private static let previewCandleCount = 8

    /// Preview Fixture（取代 MockTrainingEngine；modules L1687-1705）。
    /// D8：内联构造最小 fixture，不新增公共 fixture 面；maxTick = previewCandleCount-1（非 spec 字面 1000）。
    public static func preview(mode: TrainingMode = .normal) -> TrainingEngine {
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let candles = previewCandles()
        let maxTick = previewCandleCount - 1            // 末根 endGlobalIndex；tick 不越界
        let flow: TrainingFlowController
        switch mode {
        case .normal: flow = NormalFlow(fees: fees, maxTick: maxTick)
        case .review: flow = ReviewFlow(record: previewRecord(fees: fees, finalTick: maxTick), startTick: 0)
        case .replay: flow = ReplayFlow(feeSnapshotFromOriginal: fees, maxTick: maxTick)
        }
        return TrainingEngine(
            flow: flow,
            allCandles: candles,
            maxTick: maxTick,
            initialCapital: 100_000,
            initialCashBalance: 100_000)
    }

    /// codex R4-F3/R5-F2：合法 fixture —— 每根 c.period==key、含非空 `.m3` 驱动序列，
    /// 并为默认面板周期 `.m60`/`.daily` 提供合法聚合（endGlobalIndex ≤ m3Max=7）。
    private static func previewCandles() -> [Period: [KLineCandle]] {
        func candle(_ p: Period, start: Int, end: Int, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? end : start
            return KLineCandle(period: p, datetime: Int64(dtIdx) * 3600,
                               open: 10, high: 11, low: 9, close: close,
                               volume: 1000, amount: nil, ma66: nil,
                               bollUpper: nil, bollMid: nil, bollLower: nil,
                               macdDiff: nil, macdDea: nil, macdBar: nil,
                               globalIndex: p == .m3 ? start : nil, endGlobalIndex: end)
        }
        let m3 = (0..<previewCandleCount).map { candle(.m3, start: $0, end: $0, close: 10 + Double($0) * 0.1) }
        let m60 = [candle(.m60, start: 0, end: 3, close: 10.3),
                   candle(.m60, start: 4, end: 7, close: 10.7)]
        let daily = [candle(.daily, start: 0, end: 7, close: 10.7)]
        return [.m3: m3, .m60: m60, .daily: daily]
    }

    private static func previewRecord(fees: FeeSnapshot, finalTick: Int) -> TrainingRecord {
        TrainingRecord(id: 1, trainingSetFilename: "preview.sqlite", createdAt: 0,
                       stockCode: "000001", stockName: "预览股",
                       startYear: 2020, startMonth: 1,
                       totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
                       buyCount: 0, sellCount: 0, feeSnapshot: fees, finalTick: finalTick)
    }
}
#endif

#if DEBUG
extension TrainingEngine {
    /// R1b-drag 测试专用：读 dragRaw（生命周期断言）。
    func debug_dragRawFor(_ panel: PanelId) -> CGFloat? { dragRawFor(panel) }

    /// review-redesign Task 5 测试专用：注入 `reviewDrawings`（Task 10 真实路由落地后仍保留——
    /// 供测试直接置状态，不经 `appendReviewDrawing`/`routeDrawingCommit` 手势路径）。
    func setReviewDrawingsForTesting(_ drawings: [DrawingObject]) { reviewDrawings = drawings }

    /// 仅测试：直接置换 `drawings`，绕过全部写入门。用于构造生产入口**造不出**的坏状态
    /// （N21c：两条同 id → update/delete 必须 fail 而不是"打第一条"）。
    /// 不动 `drawingsRevision`（它只由真实写入面递增；测试自己记录基线）。
    /// ⚠️ D79 第一层：整体换掉 `drawings` 会让栈里已存的下标必然错位。**必须作废栈** ——
    ///    不作废的话，任何「先种一个非空栈、再注入一批线」的测试都会造出一个下标必然错位的
    ///    引擎却全绿，正是本仓的假绿套路（N-N3a 就是钉这一条的）。
    func injectDrawingsForTesting(_ ds: [DrawingObject]) {
        drawings = ds
        clearDrawingUndoStack()
    }

    /// 仅测试：**只读**栈顶，用来断言"入栈了什么"（N-N4 要求断言**栈内容**，不是只断言行为）。
    var drawingUndoEntryForTesting: DrawingUndoEntry? { drawingUndoEntry }

    /// 仅测试：直接种一条栈项，用来构造生产入口**造不出**的坏状态
    /// （N-N2 的三个陈旧栈 case：越界 / id 对不上 / insert 时 id 已存在）。
    /// ⚠️ `Sources/` 中调用点必须恒为 **0**（Task 3 的守卫 U-G3 钉死）。
    func injectDrawingUndoEntryForTesting(_ entry: DrawingUndoEntry?) { drawingUndoEntry = entry }
}
#endif
