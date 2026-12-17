// Kline Trainer Swift Contracts — C1c KLineRenderState
// Spec: kline_trainer_modules_v1.4.md §六 C1c (L1219-1229) + §十 Wave 0 C1 三件拆分 (L2126-2130)
// 与 KLineView.draw(_:) 派发链一一对应；所有字段 Equatable + Sendable 自动合成。
//
// codex R2 finding 2 修复（v3）：spec L1219-1229 字面用 `let`；改回 `let` 保持
// public API source-stable（tightening 后期不破 caller）。C8 Wave 2 ChartContainerView
// 每次构造完整 KLineRenderState 注入，不 partial mutate。
//
// 注：drawings 字段类型使用 Models.swift 中已存在的 DrawingObject（spec §C6 L1295+）。

import Foundation
import CoreGraphics

public struct ResolvedMarker: Equatable, Sendable {
    public let candleIndex: Int
    public let direction: TradeDirection

    public init(candleIndex: Int, direction: TradeDirection) {
        self.candleIndex = candleIndex
        self.direction = direction
    }
}

public struct NodelessDragPreview: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case translateAll
        case cycleSpacing
    }

    public let drawingID: DrawingID
    public let mode: Mode
    public let baseAnchor0Index: Int
    public let baseAnchor1Index: Int?
    public let translationX: CGFloat

    public init(drawingID: DrawingID,
                mode: Mode,
                baseAnchor0Index: Int,
                baseAnchor1Index: Int? = nil,
                translationX: CGFloat) {
        self.drawingID = drawingID
        self.mode = mode
        self.baseAnchor0Index = baseAnchor0Index
        self.baseAnchor1Index = baseAnchor1Index
        self.translationX = translationX
    }
}

public struct KLineRenderState: Equatable, Sendable {
    public let panel: PanelViewState
    public let frames: ChartPanelFrames
    public let viewport: ChartViewport
    public let visibleCandles: ArraySlice<KLineCandle>
    public let volumeRange: NonDegenerateRange
    public let macdRange: NonDegenerateRange
    public let markers: [TradeMarker]
    public let drawings: [DrawingObject]
    public let crosshairPoint: CGPoint?
    public let previousCloseBeforeVisible: Double?   // RFC-C：可见首根前一根收盘（涨跌基准；切片外，codex R2-M）
    /// D41/D55（1b-i PR-3）：本面板此刻**被选中**的那条线的 id。**瞬时 UI 状态、不进任何存储路径**。
    /// `RenderStateBuilder.make` **只在渲染 `selectedPanel` 那个面板时**才带值，其余面板恒 nil
    /// （选中是 `(panel, id)` 二元组；只按 id 判会让切周期迁走的线在用户没选的面板里继续高亮）。
    public let selectedDrawingID: DrawingID?
    /// P1c-6（Q20）：仅在 `selectedDrawingID` 所属面板且选中某个节点时带值，其余恒 nil。
    public let selectedNodeIndex: Int?
    /// D147（P1c-4）：本面板此刻可见且正在绘制中的 pending 锚与按当前工具投影后的暂态预览样式。
    public let pendingAnchors: [DrawingAnchor]
    public let pendingStyle: DrawingDefaultStyle
    public let pendingSelectedNodeIndex: Int?
    public let resolvedMarkers: [ResolvedMarker]?
    public let timeRulerDays: [DrawingID: Int]
    public let nodelessDragPreview: NodelessDragPreview?
    /// P3：本面板正在原位文字重编辑的那条 `.text` 标注 id（供输入态高亮与虚线区分）。
    public let editingTextDrawingID: DrawingID?
    /// 轨道 B2：主图动态叠加折线与图例/副图动态渲染数据（`mainOverlayData == .empty` 表示裸K模式，`nil` 仅作设置页预览回落）。
    public let mainOverlayData: MainChartOverlayData?
    public let subCharts: [SubChartRenderData]
    public let indicatorLegend: IndicatorLegendData?
    /// P5（D212）：复盘 UI-only「全部显示」时半透明虚影渲染的原训练线 id 集合。
    public let ghostDrawingIDs: Set<DrawingID>
    /// P5（D212）：当前面板选中态属于复盘只读 `.original` 原训练线时为 `true`，渲染灰色空心只读节点。
    public let selectedDrawingIsReadOnly: Bool
    /// WP-A1：当前生效的 K 线多形态视觉样式。
    public let candleGlyphStyle: CandleGlyphStyle
    /// WP-A1：平均 K 线（Heikin-Ashi）视觉渲染专用序列；非 `.heikinAshi` 形态时为 `nil`（严格与真实 OHLC `visibleCandles` 隔离）。
    public let visualCandles: ArraySlice<KLineCandle>?
    /// WP-A1b：当前生效的副图柱状/连续形态样式。
    public let subChartBarStyle: SubChartBarStyle
    /// WP-A2：当前生效的图表主题皮肤。
    public let chartSkin: AppChartSkin
    /// WP-A4：跨屏联动十字光标对齐目标（仅联动屏非主控态承载；`nil` 表示无联动光标）。
    public let syncedCrosshair: SyncedCrosshairTarget?
    /// WP-A7：当日分时 / 五日分时完整渲染态（非分时模式为 `nil`）。
    public let intradayState: IntradayRenderState?
    /// WP-A8：可见范围成交量分布（VPVR；关闭、无有效量或分时模式下为 `nil`）。
    public let vpvrState: VpvrRenderState?

    public init(panel: PanelViewState,
                frames: ChartPanelFrames,
                viewport: ChartViewport,
                visibleCandles: ArraySlice<KLineCandle>,
                volumeRange: NonDegenerateRange,
                macdRange: NonDegenerateRange,
                markers: [TradeMarker],
                drawings: [DrawingObject],
                crosshairPoint: CGPoint?,
                previousCloseBeforeVisible: Double? = nil,
                selectedDrawingID: DrawingID? = nil,
                selectedNodeIndex: Int? = nil,
                pendingAnchors: [DrawingAnchor] = [],
                pendingStyle: DrawingDefaultStyle = DrawingDefaultStyle(),
                pendingSelectedNodeIndex: Int? = nil,
                resolvedMarkers: [ResolvedMarker]? = nil,
                timeRulerDays: [DrawingID: Int] = [:],
                nodelessDragPreview: NodelessDragPreview? = nil,
                editingTextDrawingID: DrawingID? = nil,
                mainOverlayData: MainChartOverlayData? = nil,
                subCharts: [SubChartRenderData] = [],
                indicatorLegend: IndicatorLegendData? = nil,
                ghostDrawingIDs: Set<DrawingID> = [],
                selectedDrawingIsReadOnly: Bool = false,
                candleGlyphStyle: CandleGlyphStyle = .default,
                visualCandles: ArraySlice<KLineCandle>? = nil,
                subChartBarStyle: SubChartBarStyle = .default,
                chartSkin: AppChartSkin = .default,
                syncedCrosshair: SyncedCrosshairTarget? = nil,
                intradayState: IntradayRenderState? = nil,
                vpvrState: VpvrRenderState? = nil) {
        self.panel = panel
        self.frames = frames
        self.viewport = viewport
        self.visibleCandles = visibleCandles
        self.volumeRange = volumeRange
        self.macdRange = macdRange
        self.markers = markers
        self.drawings = drawings
        self.crosshairPoint = crosshairPoint
        self.previousCloseBeforeVisible = previousCloseBeforeVisible
        self.selectedDrawingID = selectedDrawingID
        self.selectedNodeIndex = selectedNodeIndex
        self.pendingAnchors = pendingAnchors
        self.pendingStyle = pendingStyle
        self.pendingSelectedNodeIndex = pendingSelectedNodeIndex
        self.resolvedMarkers = resolvedMarkers
        self.timeRulerDays = timeRulerDays
        self.nodelessDragPreview = nodelessDragPreview
        self.editingTextDrawingID = editingTextDrawingID
        self.mainOverlayData = mainOverlayData
        self.subCharts = subCharts
        self.indicatorLegend = indicatorLegend
        self.ghostDrawingIDs = ghostDrawingIDs
        self.selectedDrawingIsReadOnly = selectedDrawingIsReadOnly
        self.candleGlyphStyle = candleGlyphStyle
        self.visualCandles = visualCandles
        self.subChartBarStyle = subChartBarStyle
        self.chartSkin = chartSkin
        self.syncedCrosshair = syncedCrosshair
        self.intradayState = intradayState
        self.vpvrState = vpvrState
    }

    public static let empty: KLineRenderState = .init(
        panel: PanelViewState(
            period: .m3,
            interactionMode: .autoTracking,
            visibleCount: 0,
            offset: 0,
            revision: 0
        ),
        frames: ChartPanelFrames(
            mainChart: .zero,
            volumeChart: .zero,
            macdChart: .zero
        ),
        viewport: ChartViewport(
            startIndex: 0,
            visibleCount: 0,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 0, candleWidth: 0, gap: 0),
            priceRange: PriceRange(min: 0, max: 1),
            mainChartFrame: .zero
        ),
        visibleCandles: [],
        // 注：`NonDegenerateRange.make(values: [])` 在 empty array 时落入 fallback range 0.0...1.0
        // （Geometry.swift L56-63）。Wave 1 C4 Volume/MACD 渲染必须用 `visibleCandles.isEmpty`
        // 判 "no-data"，**不**用 range 值做 emptiness 判断（`.empty` 的 range 是合法的 0.0...1.0
        // 非退化值，不是 sentinel）。
        volumeRange: NonDegenerateRange.make(values: []),
        macdRange: NonDegenerateRange.make(values: []),
        markers: [],
        drawings: [],
        crosshairPoint: nil
    )
}
