// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift
// Spec: docs/superpowers/specs/2026-07-10-drawing-tools-P1b-split-addendum.md §3.1（P1b-1a-ii）
// 母 spec: docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md §2 / §3 / §10
//
// D39 共享状态容器：底栏（1a-iii）与 ChartContainerView.Coordinator **共同消费**的单一真相。
//   —— 状态**不得**再留在各面板 Coordinator 私有（否则 updateUIView 会撤销工具选择，codex R15-high；
//      且下面板清不掉上面板的 pending，codex R31-high）。1b-i 的 selectedDrawingID / selectedPanel 进**同一容器**。
// D42 全局画线会话：drawingModeActive **不属于任何单一面板**；上下两面板都能落锚，
//   归属由**被点击的那个面板**决定（与 activePanel＝下单目标面板**无关**）。
// D31（前半）：discardPendingAnchors() —— **只丢 pending 锚**，保留 activeDrawingTool / drawingModeActive。
// D38：commit 后**不退出**画线模式、**不清**工具 → 支持连续画。
//
// 跨平台：@MainActor + @Observable，仅依赖 Models 值类型；无 UIKit → host swift test 全覆盖。
// D44（见 plan）：pending 锚由本容器直接持有，**不再**经 DrawingToolManager（toggle 非 set / enabledTools
//   闸门会让 addAnchor 撞 precondition / completedDrawings 重复增长三处硬伤）。DrawingObject 的
//   派生/归一化/可用性语义（D59，切片2）经 `withStyle` 统一把关（语义单点），commitPending 不再自行派生。

import CoreGraphics   // ← 1a-iii Task2：PanelShield.rect(CGRect)
import Foundation
import Observation

/// **访问级别是 load-bearing 的（codex plan-R5-high）**：类与**状态**是 `public`（只读，`private(set)`），
/// 但**所有 mutator 一律 internal**（`activate` / `deactivate` / `addAnchor` / `discardPendingAnchors` /
/// `commitPending` / `setDefaultStyle` / `beginNodeDrag` / `updateNodeDragPayload` / `endNodeDrag`
/// 前面**没有** `public`，别手贱加上）。理由：`TrainingEngine.drawingSession` 是 `public let`，
/// 若 mutator 也 public，包外任何 client 都能 `engine.drawingSession.deactivate()` —— 绕过
/// `beginDrawingSession` / `endDrawingSessionIfActive` 这两个**唯一会同时更新两个面板 reducer** 的入口，
/// 于是「会话关了但面板还在 .drawing」/「会话开着但面板是 autoTracking」**又回来了**，正是本期要消灭的漂移。
/// 包内调用者只有两个：`TrainingEngine`（会话开关）与 `ChartContainerView.Coordinator`（落锚/提交），
/// D209（P5）：复盘模式双层画线来源归属（原训练期 `.original` 只读 vs 复盘新画 `.review` 可变）。
/// 放在 `DrawingSession`（UI 瞬态所属文件），不改跨模块 `Models.swift`。
public enum DrawingLayer: Equatable, Sendable { case original, review }

/// 均由 Task 4 的源码守卫钉死；测试经 `@testable import` 照常可调。
@MainActor
@Observable
public final class DrawingSession {
    /// D42：全局画线会话开关。浮动钮（本期）/ 底栏「画图」钮（1a-iii）切换它。
    public private(set) var drawingModeActive: Bool = false

    /// D39：当前工具。**提交一条线后保持不变**（D38 连续画线）。
    public private(set) var activeDrawingTool: DrawingToolType?

    /// D57（1b-i）：画线态/选择态显式区分。取代母 spec 用 `activeDrawingTool == nil` 编码——
    /// nil 编码会让 `restoreDrawingSessionAfterPeriodChange` 的 guard 在选择态早退→裂脑（codex R1）。
    /// 会话存活期间 `activeDrawingTool` 恒非 nil；nil 重回唯一含义「没有会话」。
    public enum DrawingSessionMode: Equatable, Sendable { case draw, select }
    public private(set) var mode: DrawingSessionMode = .draw

    /// D41（1b-i PR-3）：选中态是 **`(selectedPanel, selectedDrawingID)` 二元组**，与 `activeDrawingTool`
    /// 同源存在本容器里（底栏、样式面板、tap 处理读写**同一份**，任何一方都不得私存副本）。
    /// **只带 id 不带 panel 会出错**：D29 周期绑定下，一条线会随切周期从 `selectedPanel` 迁到**另一个**
    /// 面板——它全局仍在 `drawings` 里，id-only 判据会让它在用户没选的那个面板里继续高亮、继续可操作。
    /// **D55：瞬时 UI 状态，绝不落盘**（`DrawingObject` 不新增字段，本容器不进任何存储路径）。
    public private(set) var selectedDrawingID: DrawingID?
    public private(set) var selectedPanel: PanelId?
    /// D209（P5）：选中画线所属层（`.original` / `.review`）；未选中时为 nil。瞬时 UI 状态，不落盘。
    public private(set) var selectedLayer: DrawingLayer?
    /// D209（P5）：UI-only 视图覆盖开关「全部显示」（长按底栏第 6 键切换）；不落盘、不改 `hiddenOriginalIds`。
    public private(set) var revealingHiddenOriginals: Bool = false
    /// P1c-6（Q20/4A）：`.select` 模式下当前被点击选中的节点下标（全 5 工具通用）；换线/空白/拖动/退画线均清空。
    public private(set) var selectedNodeIndex: Int?
    /// D174 2A：`.draw` 模式下最近一次被拖动的节点下标（仅作用于 `.draw` 渲染同心圆 `◎`，换线/清选即清；不影响 `.select` 单节点删除门）。
    private(set) var drawModeFocusedNodeIndex: Int?

    /// PR-4（PD1）：某面板**最近一次真实渲染所用**的坐标映射器，由
    /// `ChartContainerView.Coordinator.rebuildRenderState` 在写完 `view.renderState` 后发布。
    /// **必须是渲染真的用过的那一个**，不能在别处重新推导：`RenderStateBuilder.make` 在
    /// 「最后一根可见 K 线是进行中聚合」时会重算 `priceRange`，重推出来的视口与屏幕上的不一致
    /// → 几何门与渲染/命中分叉（正是 D40 要消灭的那类缺陷）。
    /// `@ObservationIgnored` 是 **load-bearing**：平移/惯性期间每帧都写，若参与 observation 会在
    /// `updateUIView` 里造成 写 → 失效 → 再 `updateUIView` 的循环（`TrainingEngine.swift:70` 同一条陷阱）。
    @ObservationIgnored private var viewportMappers: [Int: CoordinateMapper] = [:]

    func setViewportMapper(_ m: CoordinateMapper, panel: PanelId) {
        viewportMappers[panel.slotIndex] = m
    }

    /// codex R2-M2 fix：某面板此刻**没有**有效渲染视口时把它的 mapper 失效——不留旧值。
    /// 不清的话，几何门（`DrawingEditRouter.selectionGeometryVisible`）会拿上一帧的陈旧视口
    /// 误判「此刻仍可见」，而失败方向不安全：`canDelete`/`canEditStyle` 可能放行，
    /// `deleteSelected` 因此可能删掉一条其实当下判不了几何的线（不可逆）。
    func clearViewportMapper(panel: PanelId) {
        viewportMappers[panel.slotIndex] = nil
    }

    func viewportMapper(for panel: PanelId) -> CoordinateMapper? {
        viewportMappers[panel.slotIndex]
    }

    /// PR-4（PD2）：选中线此刻在它所属面板上**几何可见**吗。
    /// ⚠️ **这是给置灰用的提示，不是门。** 真正的门是 `DrawingEditRouter` 在**写入那一刻**
    /// 用 `viewportMapper(for:)` 现算的那次 `visibleGeometry`（D65 R13-F1：确认框有时间窗，
    /// 只在点 🗑 那一刻判几何是时序 bug）。本标志短暂陈旧最坏只是控件亮/灰晚一帧，
    /// **写入永远不会因此放行**。
    /// 观察语义：**值没变就不写**——`@Observable` 的 setter 无条件通知，每帧无条件写会造成
    /// 「写 → SwiftUI 失效 → 再 update → 再写」的循环。
    public private(set) var selectionGeometryVisible: Bool = false

    func setSelectionGeometryVisible(_ v: Bool) {
        guard selectionGeometryVisible != v else { return }
        selectionGeometryVisible = v
    }

    /// D135c：**拖动进行中，点击不改选中**。
    /// 「B 在 A 的拖动进行中被选中」结构上不可表达 ⇒「两条拖动重叠」「陈旧回调提交了别人的拖动」
    /// 这两个问题**写不出来**（spec 第 7 / 9 / 10 轮连出三条，两条 high，根源都是它）。
    /// ⛔ 两个入口**各自保留自己的守卫**调本谓词，不得合并成一个带参数的函数
    ///（与本文件 `setSelection` / `setCommittedSelection` 共用 `assignSelection` 但各自守卫的既有纪律同形）。
    private func tapSelectionAllowed() -> Bool { nodeDragOwner == nil }

    /// D54：建立选中。**fail-closed**：非选择态 / 无会话一律拒——这让「画线态里挂着一个选中」
    /// 这个坏状态**不可表达**（而不是靠每个调用点自觉先 setMode）。internal（同容器 mutator 纪律）。
    /// **空 id 同样拒**（1b-i PR-3 whole-branch fix，同 D66「id 唯一非空是写入边界不变量」）：
    /// resume 路径（`TrainingEngine.swift:178` 整体赋值 `self.drawings = seededLossy.drawings`）不经
    /// `appendDrawing` 的 `!id.isEmpty` 门 → 磁盘上一条坏 id 的线可解码进 `drawings`，若放行会让
    /// 渲染 dispatch 按 `drawing.id == selectedDrawingID` 逐条判、把**所有**空 id 的线一起高亮。
    func setRevealingHiddenOriginals(_ value: Bool) {
        revealingHiddenOriginals = value
    }

    func resetReviewRevealOverride() {
        revealingHiddenOriginals = false
    }

    func setSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {
        guard tapSelectionAllowed() else { return }                 // D135c：拖动进行中点击不改选中
        guard drawingModeActive, mode == .select, !id.isEmpty else { return }
        assignSelection(id: id, panel: panel, layer: layer)
    }

    /// D82（自动选中 spec §2.3）：**提交路径专用**。画线态下能产生选中的**唯一**入口。
    /// 守卫与 `setSelection` **互斥**：那边只认 `.select`，这边只认 `.draw`；两者的并集
    /// 恰好等于允许的全集。于是「画线态靠 hitTest 挂上一个选中」这条路**结构上不存在**，
    /// `ChartContainerView` 的 `.draw` 分支里不需要写任何防御性代码。
    /// ⚠️ **不得**把两个入口合并成一个带 mode 参数的函数（spec §2.3 明令）—— 那会让
    ///    「哪个 mode 允许」重新变成调用点的责任，也就是这条 D82 要消灭的东西。
    /// `!id.isEmpty` 与 `setSelection` 同理由（见其头注：resume 路径不经 `appendDrawing` 的门）。
    /// `selectionGeometryVisible = true` 与 `setSelection` 同理由（spec §2.4）：能走到这一步，
    /// **同一次调用**里已经对这条线跑过 `HorizontalLineTool.visibleGeometry != nil`
    /// （`DrawingEditRouter.commitPendingAndSelect` 的第 ② 步）——过了那道门即证明此刻几何可见。
    /// internal（同容器 mutator 纪律，见文件顶部大注释：mutator 一旦 public，包外就能绕过
    /// `beginDrawingSession` / `endDrawingSessionIfActive` 这两个唯一收口点）。
    func setCommittedSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {
        guard tapSelectionAllowed() else { return }                 // D135c：画线态不可能有拖动态，对称保留
        guard drawingModeActive, mode == .draw, !id.isEmpty else { return }
        assignSelection(id: id, panel: panel, layer: layer)
        // A1.5：关闭连续画线时，在建立选中之后原子切入 .select（保留刚提交的选中；
        // 不可调用 setMode(.select)，否则会把刚建立的选中清空，且违反 setMode 单点调用守卫）。
        if !continuousDrawingEnabled {
            mode = .select
        }
    }

    /// 两个入口**共用的赋值体**（spec §2.3：若要消重，只允许抽一个 `private` 的赋值 helper，
    /// **两个入口各自保留自己的守卫**）。抽出来让「两个入口的函数体一致」由**构造**保证，
    /// 而不是靠两份三行代码日后不漂移这个承诺。
    private func assignSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {
        endNodeDrag()                              // D135c：「换了选中 ⇒ 不可能有节点拖动」，语义恒等式由构造保证
        selectedDrawingID = id
        selectedPanel = panel
        selectedLayer = layer ?? .original
        selectedNodeIndex = nil
        drawModeFocusedNodeIndex = nil
        selectionGeometryVisible = true            // 命中即证明此刻几何可见（hitTest 内部就是 visibleGeometry != nil，D40）
        clearTextEdit()
    }

    /// D54：清空选中。**二元组整体清**（只清 id 会留下半个二元组）。
    /// ⚠️ 判据一律是**状态**（态变了 / 结构性不可见 / id 不在 `drawings` 里），
    /// **绝不是**「某个写入 API 返回了 false」（D64；写入 API 的接线属 PR-4）。
    func clearSelection() {
        endNodeDrag()                              // D135c：「没有选中 ⇒ 不可能有节点拖动」，节点只存在于选中的线上
        selectedDrawingID = nil
        selectedPanel = nil
        selectedLayer = nil
        selectedNodeIndex = nil
        drawModeFocusedNodeIndex = nil
        selectionGeometryVisible = false           // 没有选中就没有可操作对象（🗑 与样式控件一并回灰）
        clearTextEdit()
    }

    /// P1c-6（Q20）：设置当前选中节点下标（fail-closed：仅在 `.select` 且已选中某条线、下标非负且无节点拖动进行中时有效）。
    func setSelectedNodeIndex(_ index: Int?) {
        guard let index else {
            clearSelectedNode()
            return
        }
        guard tapSelectionAllowed(),
              drawingModeActive,
              mode == .select,
              selectedDrawingID != nil,
              index >= 0 else { return }
        selectedNodeIndex = index
    }

    func clearSelectedNode() {
        selectedNodeIndex = nil
    }

    /// D57：切换画线/选择态。切 `.select` 保留 activeDrawingTool、丢 pending（半成品多锚线不跨态存活）。
    /// D54 clause 2（1b-i PR-3）：**任何一次态切换都清空选中** —— 切回 `.draw` 时必须清（画线态不该有选中）；
    /// 切进 `.select` 时本来就没有可清的，无条件清让不变量「`mode == .draw` ⟹ 选中为空」由构造保证。
    /// internal（同容器 mutator 纪律）。
    func setMode(_ m: DrawingSessionMode) {
        mode = m
        clearSelection()
        discardPendingAnchors()
    }

    /// 未成形画线的锚点暂存（多锚工具用；.horizontal 落一锚即提交）。
    public private(set) var pendingAnchors: [DrawingAnchor] = []

    /// D31/D42：pending 锚的**归属面板** = 落锚时被点击的面板。**与 activePanel 无关**。
    public private(set) var pendingAnchorPanel: PanelId?

    /// P1c-6（Q4/D159）：折线是否处于 4 键画制草稿态。首锚落下置 true；
    /// 回退至 0 锚仍为 true（Q4=1A）；完成/取消/跨面板/切工具/退画线/切周期置 false。
    public private(set) var isPolylineDraftActive: Bool = false

    /// A1：折线草稿内存步骤模型（与主 DrawsDelta 栈严格隔离）。
    public enum PolylineDraftStep: Equatable, Sendable {
        case append(DrawingAnchor)
        case move(index: Int, from: DrawingAnchor, to: DrawingAnchor)
    }

    public private(set) var pendingDraftUndoStack: [PolylineDraftStep] = []
    public private(set) var pendingDraftRedoStack: [PolylineDraftStep] = []
    public private(set) var polylineDraftFocusedNodeIndex: Int?

    public var canUndoPolylineDraftStep: Bool { !pendingDraftUndoStack.isEmpty }
    public var canRedoPolylineDraftStep: Bool { !pendingDraftRedoStack.isEmpty }

    /// 兼容旧测试与切周期检查的只读投影（提取草稿 redo 栈里的 `.append` 锚点）。
    public var pendingRedoAnchors: [DrawingAnchor] {
        pendingDraftRedoStack.compactMap {
            if case .append(let anchor) = $0 { return anchor }
            return nil
        }
    }

    /// A1：草稿节点拖动占槽时的非空 ID 哨兵（仿照 `TextTool.draftPreviewID`），绝不写入 `engine.drawings`。
    nonisolated public static let polylineDraftPreviewID: DrawingID = "__polyline_draft_preview__"

    /// D135（P1c 第 3 片）：节点拖动的**瞬时态**，与 `pendingAnchors` 同族 —— 瞬时、**绝不落盘**、
    /// 退出画线即清。⛔ 拖动期间**不碰** `engine.drawings`：`drawingsRevision` 每 +1 就触发一次
    /// `autosave(immediate: true)`（`UI/TrainingView.swift:49-50`）⇒ 逐帧写正式数组 = 每秒约 60 次写盘。
    ///
    public enum NodeDragMode: Sendable, Equatable {
        case singleAnchor
        case cycleSpacing
        case translateAll
        case timeRulerHorizontal
        case textTail
        case textTranslate
        case polylineDraftAnchor
    }

    public enum NodeDragPayload: Sendable, Equatable {
        case single(DrawingAnchor)
        case all([DrawingAnchor])
        case textGeometry(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?)
        case polylineDraft(original: DrawingAnchor, current: DrawingAnchor)
    }

    /// **按「写入频率」拆两半**（⭐ 不是把同一个事实存两份：归属是**每次手势**一个事实，
    /// 当前锚点/多锚载荷是**每帧**一个事实，两者不相交）：
    public struct NodeDragOwner: Equatable, Sendable {
        public let panel: PanelId
        public let drawingID: DrawingID
        public let anchorIndex: Int
        /// D134e：盾判据要用的**按下点**（本面板局部坐标）
        public let grabPoint: CGPoint
        public let mode: NodeDragMode
        public init(panel: PanelId, drawingID: DrawingID, anchorIndex: Int, grabPoint: CGPoint,
                    mode: NodeDragMode = .singleAnchor) {
            self.panel = panel; self.drawingID = drawingID
            self.anchorIndex = anchorIndex; self.grabPoint = grabPoint
            self.mode = mode
        }
    }

    /// **参与 observation**：每次拖动只写 2 次（占槽 / 清槽）⇒ 建得起 SwiftUI 依赖、又不会造成
    /// 「写 → 失效 → 再更新 → 再写」的循环。D135d 的五个 `...Enabled` 谓词读的就是它。
    public private(set) var nodeDragOwner: NodeDragOwner?

    /// **`@ObservationIgnored` 是 load-bearing 的**：每帧都写，理由与 `viewportMappers`（`:57-59`）逐字相同。
    @ObservationIgnored public private(set) var nodeDragPayload: NodeDragPayload?
    /// 无节点工具拖动时的瞬态累计横向像素位移（仅渲染期平滑预览；松手由 nodeDragPayload 整数落盘）。
    @ObservationIgnored public private(set) var nodeDragTranslationX: CGFloat?
    /// P4 周期线拖动期间的量化 K 线索引增量（仅渲染放大镜量化中心用）。
    @ObservationIgnored public private(set) var nodeDragQuantizedCandleDelta: Int?
    /// P4/P6 局内 K 线高低点磁吸开关（支持 init 注入及开局 seedGlobalDefaults，仅作用于当局）。
    public struct LoupePreviewSource: Equatable, Sendable {
        public let viewport: ChartViewport
        public let visibleCandles: ArraySlice<KLineCandle>
        public let displayScale: CGFloat

        public init(viewport: ChartViewport, visibleCandles: ArraySlice<KLineCandle>, displayScale: CGFloat) {
            self.viewport = viewport
            self.visibleCandles = visibleCandles
            self.displayScale = displayScale
        }
    }

    public private(set) var snapEnabled: Bool = true
    public private(set) var snapTargets: DrawingSnapTargets = .all
    public private(set) var loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification
    /// A1.5 局内连续画线开关（支持 init 注入及开局 seedGlobalDefaults，仅作用于当局）。
    public private(set) var continuousDrawingEnabled: Bool = true
    /// P4 局部放大镜瞬态快照；`@ObservationIgnored` 防 60fps 拖帧触发 SwiftUI body 重排，经 `loupeObserver` 直连 UIKit 重绘。
    @ObservationIgnored public private(set) var activeLoupeState: DrawingLoupeState?
    /// 局部放大镜是否处于活跃态（仅在 nil <-> non-nil 跃迁时更新，零 60fps 拖帧重排；供横屏单屏自动避让样式面板）。
    public private(set) var isLoupeActive: Bool = false
    @ObservationIgnored private var previewSources: [PanelId: LoupePreviewSource] = [:]
    @ObservationIgnored private var loupeObserverToken: UUID?
    @ObservationIgnored private var loupeObserver: ((DrawingLoupeState?) -> Void)?

    /// 兼容只读视图：单锚返回该锚；多锚 `.all` 返回首锚；`.textGeometry` 返回气泡主锚；`.polylineDraft` 返回当前预览锚。
    public var nodeDragCurrent: DrawingAnchor? {
        switch nodeDragPayload {
        case .single(let a):              return a
        case .all(let arr):               return arr.first
        case .textGeometry(let a, _):     return a
        case .polylineDraft(_, let a):    return a
        case nil:                         return nil
        }
    }

    /// 占槽。**两半同时赋值**（G15 钉死「同生同死」）。
    func beginNodeDrag(_ owner: NodeDragOwner, payload: NodeDragPayload) {
        selectedNodeIndex = nil
        drawModeFocusedNodeIndex = (mode == .draw && (owner.mode == .singleAnchor || owner.mode == .timeRulerHorizontal))
            ? owner.anchorIndex : nil
        nodeDragOwner = owner
        nodeDragPayload = payload
    }

    /// 每帧更新。⛔ 没占槽时 no-op —— fail-closed：「有 payload 没有 owner」这个坏状态不可表达。
    func updateNodeDragPayload(_ payload: NodeDragPayload) {
        guard nodeDragOwner != nil else { return }
        nodeDragPayload = payload
    }

    /// 每帧更新无节点拖线累计横向像素位移（仅占槽中生效，fail-closed）。
    func setNodeDragTranslationX(_ x: CGFloat?) {
        guard nodeDragOwner != nil else { return }
        nodeDragTranslationX = x
    }

    func setSnapEnabled(_ enabled: Bool) {
        snapEnabled = enabled
    }

    func setSnapTargets(_ targets: DrawingSnapTargets) {
        snapTargets = targets
    }

    func setLoupeMagnification(_ magnification: CGFloat) {
        loupeMagnification = DrawingDragSnap.normalizedLoupeMagnification(magnification)
    }

    func setContinuousDrawingEnabled(_ enabled: Bool) {
        continuousDrawingEnabled = enabled
    }

    func setPreviewSource(_ source: LoupePreviewSource?, panel: PanelId) {
        if let source {
            previewSources[panel] = source
        } else {
            previewSources.removeValue(forKey: panel)
        }
    }

    func previewSource(for preferredPanel: PanelId = .upper) -> LoupePreviewSource? {
        if let exact = previewSources[preferredPanel] { return exact }
        for slot in PanelId.allSlots where slot != preferredPanel {
            if let source = previewSources[slot] { return source }
        }
        return nil
    }

    func clearPreviewSources() {
        previewSources.removeAll()
    }

    func setNodeDragQuantizedCandleDelta(_ delta: Int?) {
        guard nodeDragOwner != nil else { return }
        nodeDragQuantizedCandleDelta = delta
    }

    func setActiveLoupeState(_ state: DrawingLoupeState?) {
        activeLoupeState = state
        let active = (state != nil)
        if isLoupeActive != active {
            isLoupeActive = active
        }
        loupeObserver?(state)
    }

    func setLoupeObserver(token: UUID, _ observer: ((DrawingLoupeState?) -> Void)?) {
        loupeObserverToken = token
        loupeObserver = observer
    }

    func clearLoupeObserver(token: UUID) {
        guard loupeObserverToken == token else { return }
        loupeObserverToken = nil
        loupeObserver = nil
    }

    /// 清槽。**两半同时清**（G15）。幂等。
    func endNodeDrag() {
        nodeDragOwner = nil
        nodeDragPayload = nil
        nodeDragTranslationX = nil
        nodeDragQuantizedCandleDelta = nil
        setActiveLoupeState(nil)
    }

    /// P3：当前活跃文字编辑会话（新建阶段在屏幕下方输入栏预览，编辑阶段修改既有对象）。
    public struct TextEditSession: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case creating(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?, style: DrawingTextDefaultStyle)
            case editing(drawingID: DrawingID, originalText: String)
        }

        public let kind: Kind
        public let panel: PanelId
        public var draftText: String
        public var isKeyboardFocused: Bool

        public init(kind: Kind, panel: PanelId, draftText: String, isKeyboardFocused: Bool) {
            self.kind = kind
            self.panel = panel
            self.draftText = draftText
            self.isKeyboardFocused = isKeyboardFocused
        }
    }

    public static let textDraftPreviewID: DrawingID = TextTool.draftPreviewID

    /// P3：文字标注的会话内记忆默认样式（仅内存，不落盘 `DrawingDefaultStyle`）。
    public private(set) var textDefaultStyle = DrawingTextDefaultStyle()
    public private(set) var activeTextEdit: TextEditSession?
    public var isTextEditingActive: Bool { activeTextEdit != nil }
    private var stagedTextCreation: DrawingObject?

    func setTextDefaultStyle(_ style: DrawingTextDefaultStyle) {
        textDefaultStyle = style
    }

    func stageTextCreation(_ drawing: DrawingObject) {
        stagedTextCreation = drawing
    }

    /// G13：仅通过 `clearSelection()` 清拖，绝不直接调用 `endNodeDrag()`。
    func beginTextCreation(
        panel: PanelId,
        anchor: DrawingAnchor,
        tailAnchor: DrawingAnchor?,
        style: DrawingTextDefaultStyle
    ) {
        guard drawingModeActive, mode == .draw else { return }
        clearSelection()
        discardPendingAnchors()
        activeTextEdit = TextEditSession(
            kind: .creating(anchor: anchor, tailAnchor: tailAnchor, style: style),
            panel: panel,
            draftText: "",
            isKeyboardFocused: true
        )
    }

    func beginTextEditing(drawing: DrawingObject, panel: PanelId, keyboardFocused: Bool) {
        guard drawing.toolType == .text, !drawing.locked else { return }
        let original = drawing.text
        stagedTextCreation = nil
        activeTextEdit = TextEditSession(
            kind: .editing(drawingID: drawing.id, originalText: original),
            panel: panel,
            draftText: original,
            isKeyboardFocused: keyboardFocused
        )
    }

    func updateTextDraft(_ text: String) {
        activeTextEdit?.draftText = text
    }

    func setTextKeyboardFocused(_ focused: Bool) {
        activeTextEdit?.isKeyboardFocused = focused
    }

    func clearTextEdit() {
        activeTextEdit = nil
        stagedTextCreation = nil
        clearTextInputShields()
    }

    /// 1a-iii：当前活跃工具（或未选工具时的全局基线）默认样式（单一真相，提交路径与 UI 读它）。
    public private(set) var defaultStyle = DrawingDefaultStyle()
    /// D174 3A（选项 1）：未访问过的新工具回落基线（供初始化与续训/复盘 `setDefaultStyle` 注入），
    /// 与会话内按工具记住的最近样式字典（切走再切回仍恢复）。
    private var fallbackDefaultStyle = DrawingDefaultStyle()
    private var stylesByTool: [DrawingToolType: DrawingDefaultStyle] = [:]

    /// P6：在开局/续局入口由 TrainingSessionCoordinator 调用，一次性种子 11 工具默认与吸附开关。
    /// 直接写入内部存储字段（不经 `setDefaultStyle(_:)`），既保持 G1 调用点计数，又完整覆盖全部工具。
    func seedGlobalDefaults(_ defaults: DrawingGlobalDefaults) {
        let normalized = defaults.normalized()
        snapEnabled = normalized.snapEnabled
        snapTargets = normalized.snapTargets
        loupeMagnification = normalized.loupeMagnification
        continuousDrawingEnabled = normalized.continuousDrawingEnabled
        textDefaultStyle = normalized.textStyle
        stylesByTool = normalized.geometricStyles
        let targetTool = activeDrawingTool ?? .horizontal
        let seededCurrent = normalized.style(for: targetTool)
        fallbackDefaultStyle = seededCurrent
        defaultStyle = seededCurrent
    }

    /// 1a-iii：写入默认样式。若传入目标工具则写对应工具记忆（无活动工具时写 `fallbackDefaultStyle`）。
    /// internal——包外不得直改。
    func setDefaultStyle(_ style: DrawingDefaultStyle) {
        assignDefaultStyle(style, for: activeDrawingTool)
    }

    func setDefaultStyle(_ style: DrawingDefaultStyle, for tool: DrawingToolType?) {
        assignDefaultStyle(style, for: tool)
    }

    private func assignDefaultStyle(_ style: DrawingDefaultStyle, for tool: DrawingToolType?) {
        if let tool {
            stylesByTool[tool] = style
            if activeDrawingTool == tool {
                defaultStyle = style
            }
        } else {
            fallbackDefaultStyle = style
            defaultStyle = style
        }
    }

    /// 1a-iii 切片2 Task2：某个面板当前的命中屏蔽状态。三态互斥 —— 「面板可见却没有任何屏蔽」这一危险状态
    /// **无法被表达**（它就是 `.pending`，而 `.pending` 一律拒收），故不需要额外的布尔量与守卫（codex 计划-R17-F2）。
    public enum PanelShield: Equatable, Sendable {
        // ⚠️刻意不叫 `.none`：`shield` 是 `[Int: PanelShield]`，取值是 `PanelShield?`，
        //   `shield[0] == .none` 会被 Swift 解析成 `Optional.none`（「字典里没这个 key」），
        //   与「该面板无屏蔽」混为一谈 —— 撞名陷阱，改名规避。
        case unshielded        // 无面板覆盖本面板 → 正常落线
        case pending           // 面板已挂载、真实几何尚未收敛 → **拒收一切 tap**（fail-closed）
        case rect(CGRect)      // 已知覆盖区（**面板局部坐标**）→ 只挡区内，区外正常落线
    }

    /// key `slotIndex` (`0...8`)。缺省与 `isStylePanelShieldActive` 配合在 `isPointShielded(_:on:)` 内 fail-closed。
    public private(set) var shield: [Int: PanelShield] = [:]
    @ObservationIgnored public private(set) var isStylePanelShieldActive: Bool = false

    /// 文本编辑栏对称三态屏蔽（0...8）。
    public private(set) var textInputShieldStates: [Int: PanelShield] = [:]
    @ObservationIgnored public private(set) var isTextInputShieldActive: Bool = false
    @ObservationIgnored public private(set) var textInputShields: [Int: CGRect] = [:]
    @ObservationIgnored public private(set) var isDraftSwitchAlertShieldActive: Bool = false

    func setDraftSwitchAlertShieldActive(_ active: Bool) {
        isDraftSwitchAlertShieldActive = active
    }

    func setStylePanelVisible(_ visible: Bool) {
        if visible {
            setStylePanelPending(panels: [.upper, .lower])
        } else {
            clearAllShields()
        }
    }

    func setStylePanelPending(panels: [PanelId]) {
        isStylePanelShieldActive = true
        let visibleKeys = Set(panels.map(\.slotIndex))
        shield = shield.filter { visibleKeys.contains($0.key) }
        for panel in panels {
            shield[panel.slotIndex] = .pending
        }
    }

    func applyResolvedStyleShields(_ shields: [PanelId: PanelShield]) {
        isStylePanelShieldActive = true
        shield.removeAll()
        for (panel, panelShield) in shields {
            shield[panel.slotIndex] = panelShield
        }
    }

    /// 几何收敛后由 `refreshShields()` 写入某面板的最终状态（`.rect` 或 `.unshielded`）。
    func setShield(_ s: PanelShield, panel: PanelId) {
        shield[panel.slotIndex] = s
    }

    func clearAllShields() {
        isStylePanelShieldActive = false
        shield.removeAll()
    }

    func setTextInputShieldPending(panels: [PanelId]) {
        isTextInputShieldActive = true
        textInputShieldStates.removeAll()
        textInputShields.removeAll()
        for panel in panels {
            textInputShieldStates[panel.slotIndex] = .pending
        }
    }

    func applyResolvedTextInputShields(_ shields: [PanelId: PanelShield]) {
        isTextInputShieldActive = true
        textInputShieldStates.removeAll()
        textInputShields.removeAll()
        for (panel, panelShield) in shields {
            textInputShieldStates[panel.slotIndex] = panelShield
            if case .rect(let rect) = panelShield, !rect.isNull, !rect.isEmpty {
                textInputShields[panel.slotIndex] = rect
            }
        }
    }

    func setTextInputShield(_ rect: CGRect?, panel: PanelId) {
        let key = panel.slotIndex
        if let rect, !rect.isNull, !rect.isEmpty {
            textInputShieldStates[key] = .rect(rect)
            textInputShields[key] = rect
        } else {
            textInputShieldStates[key] = .unshielded
            textInputShields.removeValue(forKey: key)
        }
    }

    func clearTextInputShields() {
        isTextInputShieldActive = false
        textInputShieldStates.removeAll()
        textInputShields.removeAll()
    }

    /// 统一命中屏蔽读口径（tap 与 drag 复核共用；1...9 格一致 fail-closed）。
    func isPointShielded(_ point: CGPoint, on panel: PanelId) -> Bool {
        if isDraftSwitchAlertShieldActive {
            return true
        }
        let key = panel.slotIndex
        switch shield[key] {
        case .pending:
            return true
        case .rect(let rect):
            if rect.contains(point) { return true }
        case .unshielded:
            break
        case nil:
            if isStylePanelShieldActive { return true }
        }
        switch textInputShieldStates[key] {
        case .pending:
            return true
        case .rect(let rect):
            if rect.contains(point) { return true }
        case .unshielded:
            break
        case nil:
            if isTextInputShieldActive { return true }
            if let legacyRect = textInputShields[key], legacyRect.contains(point) {
                return true
            }
        }
        return false
    }

    /// 多宫格缩格或单双屏切换时清除已隐藏格子的状态，防止残留屏蔽区/幽灵选区。
    func reconcileVisiblePanels(_ visiblePanels: [PanelId]) {
        let visibleSet = Set(visiblePanels)
        let visibleKeys = Set(visiblePanels.map(\.slotIndex))
        viewportMappers = viewportMappers.filter { visibleKeys.contains($0.key) }
        shield = shield.filter { visibleKeys.contains($0.key) }
        textInputShieldStates = textInputShieldStates.filter { visibleKeys.contains($0.key) }
        textInputShields = textInputShields.filter { visibleKeys.contains($0.key) }
        for slot in Array(previewSources.keys) where !visibleSet.contains(slot) {
            previewSources.removeValue(forKey: slot)
        }
        if let anchorPanel = pendingAnchorPanel, !visibleSet.contains(anchorPanel) {
            discardPendingAnchors()
        }
        if let edit = activeTextEdit, !visibleSet.contains(edit.panel) {
            clearTextEdit()
        }
        if let selected = selectedPanel, !visibleSet.contains(selected) {
            clearSelection()
        }
    }

    public init(
        snapEnabled: Bool = true,
        snapTargets: DrawingSnapTargets = .all,
        loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
        continuousDrawingEnabled: Bool = true
    ) {
        self.snapEnabled = snapEnabled
        self.snapTargets = snapTargets
        self.loupeMagnification = DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification)
        self.continuousDrawingEnabled = continuousDrawingEnabled
    }

    /// 进入/保持画线会话并选定工具。同工具重复调用**幂等且不丢 pending**；
    /// 换工具则丢弃旧工具的半成品锚（否则会把上一个工具的锚混进新工具）。
    func activate(tool: DrawingToolType) {
        drawingModeActive = true
        mode = .draw                              // ← 在幂等 guard 之前（D57，否则选择态点回同工具态切不回）
        clearSelection()                          // ← D54 clause 2：跟着 mode 走，同样必须在幂等 guard 之前
        guard activeDrawingTool != tool else { return }
        if let previous = activeDrawingTool, stylesByTool[previous] == nil {
            stylesByTool[previous] = defaultStyle
        }
        activeDrawingTool = tool
        defaultStyle = stylesByTool[tool] ?? fallbackDefaultStyle
        discardPendingAnchors()
    }

    /// 结束整场画线会话：关模式 + 清工具 + 丢 pending。幂等。
    /// **唯一**「整场结束」入口（旧 DrawingToolManager.cancel() 的角色）。
    func deactivate() {
        drawingModeActive = false
        activeDrawingTool = nil
        mode = .draw                              // 复位，防下次开会话继承旧态
        clearSelection()                          // D54 clause 1：退出画线模式即清空选中
        discardPendingAnchors()
        clearPreviewSources()
        clearAllShields()   // 1a-iii Task2 模型不变量：退画线无残留盾（防死区拒收后续正常 tap）
        clearTextInputShields()
    }

    /// D31：**只丢 pending 锚** —— activeDrawingTool 与 drawingModeActive 必须存活。
    /// 1a-iv 的「周期组合改变 → 丢 pending」复用本 API，**不得**另写一份取消语义。
    func discardPendingAnchors() {
        pendingAnchors = []
        pendingAnchorPanel = nil
        pendingDraftUndoStack = []
        pendingDraftRedoStack = []
        polylineDraftFocusedNodeIndex = nil
        isPolylineDraftActive = false
        clearTextEdit()
        nodeDragQuantizedCandleDelta = nil
        setActiveLoupeState(nil)
        if nodeDragOwner?.mode == .polylineDraftAnchor {
            endNodeDrag()
        }
    }

    /// 落锚。D42：归属 = 被点击的面板。D31：落在 ≠ pendingAnchorPanel 的面板 →
    /// 先只丢 pending（**保工具**），再在新面板起新锚。
    /// 非画线模式 / 无工具 → no-op（fail-closed：「没有工具却攒着 pending」不可表达）。
    func addAnchor(_ anchor: DrawingAnchor, panel: PanelId) {
        guard drawingModeActive, let tool = activeDrawingTool, mode == .draw else { return }   // 选择态恒不落锚
        if let owner = pendingAnchorPanel, owner != panel {
            discardPendingAnchors()
        }
        pendingAnchors.append(anchor)
        pendingAnchorPanel = panel
        pendingDraftRedoStack.removeAll()
        if tool == .polyline {
            isPolylineDraftActive = true
            pendingDraftUndoStack.append(.append(anchor))
            polylineDraftFocusedNodeIndex = pendingAnchors.count - 1
        }
    }

    /// A1：提交折线草稿某节点的拖动微调（仅 `.ended` 调用；零净位移早返，不压栈也不清空 redo）。
    func commitPolylineDraftNodeMove(index: Int, to newAnchor: DrawingAnchor) {
        guard drawingModeActive, mode == .draw, activeDrawingTool == .polyline,
              isPolylineDraftActive, pendingAnchors.indices.contains(index) else { return }
        let oldAnchor = pendingAnchors[index]
        guard newAnchor != oldAnchor else { return }
        pendingAnchors[index] = newAnchor
        pendingDraftUndoStack.append(.move(index: index, from: oldAnchor, to: newAnchor))
        pendingDraftRedoStack.removeAll()
        polylineDraftFocusedNodeIndex = index
    }

    /// A1：更新折线草稿当前 `◎` 聚焦下标（fail-closed：仅在 `.polyline` 草稿激活态生效）。
    func focusPolylineDraftNode(at index: Int?) {
        guard isPolylineDraftActive else { return }
        if let index {
            guard pendingAnchors.indices.contains(index) else { return }
        }
        polylineDraftFocusedNodeIndex = index
    }

    /// P1c-6 + A1：折线锚点与拖动步骤混合回退（第二套独立撤销栈）。
    /// Q4=1A：即使回退到 0 锚仍保留 `isPolylineDraftActive` 与 `pendingAnchorPanel`。
    @discardableResult
    func undoPendingAnchor() -> Bool {
        guard drawingModeActive, mode == .draw, activeDrawingTool == .polyline, isPolylineDraftActive else {
            return false
        }
        guard let step = pendingDraftUndoStack.last else { return false }
        switch step {
        case .append(let anchor):
            guard pendingAnchors.last == anchor else { return false }
            _ = pendingDraftUndoStack.popLast()
            _ = pendingAnchors.popLast()
            pendingDraftRedoStack.append(.append(anchor))
            polylineDraftFocusedNodeIndex = pendingAnchors.isEmpty ? nil : pendingAnchors.count - 1
            return true
        case .move(let index, let from, let to):
            // 越界步骤按 Spec 语义丢弃消费，不留残余历史项阻塞后续撤销
            _ = pendingDraftUndoStack.popLast()
            guard pendingAnchors.indices.contains(index) else { return false }
            pendingAnchors[index] = from
            pendingDraftRedoStack.append(.move(index: index, from: from, to: to))
            polylineDraftFocusedNodeIndex = index
            return true
        }
    }

    /// P1c-6 + A1：折线锚点与拖动步骤混合前进（从独立前进栈恢复最近回退的步骤）。
    @discardableResult
    func redoPendingAnchor() -> Bool {
        guard drawingModeActive, mode == .draw, activeDrawingTool == .polyline, isPolylineDraftActive else {
            return false
        }
        guard let step = pendingDraftRedoStack.popLast() else { return false }
        switch step {
        case .append(let anchor):
            pendingAnchors.append(anchor)
            pendingDraftUndoStack.append(.append(anchor))
            polylineDraftFocusedNodeIndex = pendingAnchors.count - 1
            return true
        case .move(let index, let from, let to):
            guard pendingAnchors.indices.contains(index) else { return false }
            pendingAnchors[index] = to
            pendingDraftUndoStack.append(.move(index: index, from: from, to: to))
            polylineDraftFocusedNodeIndex = index
            return true
        }
    }

    /// pending → DrawingObject。**DrawingObject 的唯一写入点**：先造裸对象（锚/工具/面板位，与样式无关），
    /// 再经 `withStyle` 统一派生与归一化（D59 切片2语义单点：isExtended 派生 / textColorToken 条件派生 /
    /// labelMode 归一化 / lineSubType 可用性全部由 `withStyle` 承担，本函数不再自行派生任何字段）。
    /// **返回 nil = 该默认样式对本次 toolType 语义上不成立**（如水平线的 `.segment`，或越域 thickness）——
    /// 调用方（`ChartContainerView.handleDrawingTap`）据此不提交，本次画线数据丢弃、不落库。
    /// period 不传 → 由 DrawingObject.init 取 anchors.first.period（D29 周期绑定，不得回退）。
    /// revealTick 由 engine.routeDrawingCommit 盖真值。
    /// **D38：提交后只清 pending —— 工具与会话保持不变（连续画线）**。
    func commitPending(panelPosition: Int) -> DrawingObject? {
        guard mode == .draw else { return nil }
        if let staged = stagedTextCreation {
            stagedTextCreation = nil
            var s = defaultStyle.projected(for: .text)
            s.colorToken = staged.textColorToken
            let base = DrawingObject(
                toolType: staged.toolType,
                anchors: staged.anchors,
                isExtended: false,
                panelPosition: panelPosition,
                revealTick: 0,
                period: staged.period,
                colorToken: staged.textColorToken,
                text: staged.text,
                fontSize: staged.fontSize,
                textColorToken: staged.textColorToken,
                textForm: staged.textForm,
                tailAnchor: staged.tailAnchor
            )
            discardPendingAnchors()
            return base.withStyle(s)
        }
        guard let tool = activeDrawingTool, !pendingAnchors.isEmpty else { return nil }
        // D31（1a-iv）：全锚必须同 period。`DrawingObject.init` 只取 `anchors.first.period`（D29 周期绑定），
        // 混 period 的锚集合存下去 = 后续所有锚的 candleIndex 被按错误周期解释的坏数据。
        // 拒交 + **只丢 pending**（保 activeDrawingTool / drawingModeActive，绝不整场取消）。
        // 多锚工具（`.trend`）在切周期等异常交互下可触达混周期拒交与只丢 pending 保护（D31）。
        guard let anchorPeriod = pendingAnchors.first?.period,
              pendingAnchors.allSatisfy({ $0.period == anchorPeriod }) else {
            discardPendingAnchors()
            return nil
        }
        // D149（Q18）：仅在落线消费点按当前工具投影（不夹取 thickness，保留 withStyle 的 D59 值域闸），
        // 绝不改写 canonical `defaultStyle`。
        let s = defaultStyle.projected(for: tool)
        // D59（切片2）：样式语义闸**单点** —— 派生①②/归一化/可用性全部由 withStyle 承担，
        // 本函数不再自己派生任何字段（否则就有第二份语义，面板归一化一改就漂）。
        // D182：.timeRuler 两端强制共享首锚价位，保证提交即成严格水平时间尺
        var normalizedAnchors = pendingAnchors
        if tool == .timeRuler, normalizedAnchors.count >= 2 {
            let syncedPrice = normalizedAnchors[0].price
            normalizedAnchors[1] = DrawingAnchor(
                period: normalizedAnchors[1].period,
                candleIndex: normalizedAnchors[1].candleIndex,
                price: syncedPrice
            )
        }
        // 基对象只带「与样式无关」的部分：锚 / 工具 / 面板位 / period（由 init 从 anchors 取，D29）。
        let base = DrawingObject(
            toolType: tool,
            anchors: normalizedAnchors,
            isExtended: false,          // 占位：随后由 withStyle 的派生① 覆盖
            panelPosition: panelPosition,
            revealTick: 0)              // 真值由 engine.routeDrawingCommit 盖
        discardPendingAnchors()
        return base.withStyle(s)        // nil = 该样式语义不成立（水平线 .segment）→ 不提交
    }
}
