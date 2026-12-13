// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift
// Spec: docs/superpowers/specs/2026-09-21-drawing-tools-P1c-2-nodes-design.md（D107 / D111 / D121–D124 / D131）
//
// 选中态节点的**决策层**：把锚点投影成「真节点 / 代理标记 / 什么都不画」三选一，并提供节点命中。
// 工具无关 —— 本类型不认识任何具体工具；线可不可见由调用方经 `DrawingTool.isVisible` 传入。
// 跨平台：仅 CoreGraphics（与 DrawingTool / HorizontalLineTool 一致，无 UIKit）→ host swift test 全覆盖。

import CoreGraphics

@MainActor
public enum DrawingNodeGeometry {

    /// D124：节点**视觉**直径基准（pt，对应最细线 `thickness == 1` 的 1.5pt）。
    /// 粗线按同比例放大见 `visualDiameter(forThickness:)`。
    public static let visualDiameter: CGFloat = 7

    /// 按线宽与最细档（`thickness == 1`，7pt / 1.5pt）的相同比例缩放节点视觉直径，
    /// 使粗线选中与待落点圆点仍清晰可辨，且最大档半径（≈8.17pt）仍小于 `hitRadius`（11pt）。
    public static func visualDiameter(forThickness thickness: Int) -> CGFloat {
        let baseWidth = HorizontalLineTool.lineWidth(forThickness: DrawingDefaultStyle.thicknessRange.lowerBound)
        let width = HorizontalLineTool.lineWidth(forThickness: thickness)
        return visualDiameter * (width / baseWidth)
    }

    /// D124：节点**命中**半径（pt）。与线的命中容差（8pt，`HorizontalLineTool.swift:24`）**各自一份** ——
    /// 两者量纲不同：线是一维带宽，节点是二维圆盘。11 ≥ 8 保证「节点附近凡线命中的点、节点也命中」。
    public static let hitRadius: CGFloat = 11
    /// iPad/桌面端放大手指/Pencil 命中半径（含贴近右缘最后一根 K 线的节点）。
    public static let padHitRadius: CGFloat = 20

    public static func hitRadius(for deviceFamily: AppDeviceFamily) -> CGFloat {
        switch deviceFamily {
        case .phone: hitRadius
        case .padOrDesktop: padHitRadius
        }
    }

    /// 折线草稿态 tap 切换 ◎ 焦点的命中半径：保持紧致 11pt，避免 iPad 20pt 半径在快速紧凑连点时误吞新锚点。
    public static func polylineDraftTapHitRadius(for deviceFamily: AppDeviceFamily) -> CGFloat {
        hitRadius
    }

    /// D122 / P3：本构建**画得出节点**的工具表（9 个含 `.text`）。
    /// 与 `toolsWithoutNodes`（`.cycle`, `.fib`）构成对 `DrawingToolType.implemented`（11 个）的互斥完备分区（由 `nodeTableIsSetEquality` 钉死）。
    public static let toolsWithNodes: Set<DrawingToolType> = [
        .horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .timeRuler, .text,
    ]

    /// D11：文字标注尾巴尖的统一节点下标（仅投影 `drawing.tailAnchor`，绝不碰 `anchors[0]`/`anchors[1]`）。
    public static let textTailNodeIndex = 0

    /// P2b 无节点工具表（D175：周期线 / 斐波那契通过竖线拖拽直接编辑，不渲染节点圆点）。
    public static let toolsWithoutNodes: Set<DrawingToolType> = [.cycle, .fib]

    /// 一个节点记号。一般工具下 `index` 恒为该锚点在 `drawing.anchors` 里的**原下标**（D131 / §3.5）；
    /// 例外（D11 / P3）：`.text` 工具走显式早分流，仅投影 `drawing.tailAnchor`（当 `textForm != .plain` 时产出 `index == textTailNodeIndex`）。
    public enum NodeMark: Equatable {
        /// 真节点：锚点落在主图横向范围内，**可拖（第 3 片）、可命中**。
        case real(index: Int, at: CGPoint)
        /// 代理标记：锚点被视口甩出屏幕，在对应边框画一个**不可拖、不可命中**的提示。
        case proxy(index: Int, at: CGPoint, pointingLeft: Bool)
    }

    private static func projectAnchor(
        _ anchor: DrawingAnchor,
        index: Int,
        frame: CGRect,
        startIndex: Int,
        mapper: CoordinateMapper
    ) -> NodeMark? {
        // D132 第 2 条：锚点自身画不出来就不产生任何记号。
        let y = mapper.priceToY(anchor.price)
        guard y.isFinite, y >= frame.minY, y <= frame.maxY else { return nil }
        // ⛔⛔ 溢出保护（evaluation R3-high）：`indexToX` 内部是 `index - viewport.startIndex` 的 Int 减法。
        let (_, overflowed) = anchor.candleIndex.subtractingReportingOverflow(startIndex)
        if overflowed {
            let left = anchor.candleIndex < 0          // 极远的过去 → 左；极远的未来 → 右
            return .proxy(index: index, at: CGPoint(x: left ? frame.minX : frame.maxX, y: y),
                          pointingLeft: left)
        }
        let x = mapper.indexToX(anchor.candleIndex)      // ⛔ 不 clamp（T4 钉死）
        guard x.isFinite else { return nil }
        if x < frame.minX { return .proxy(index: index, at: CGPoint(x: frame.minX, y: y), pointingLeft: true) }
        if x > frame.maxX { return .proxy(index: index, at: CGPoint(x: frame.maxX, y: y), pointingLeft: false) }
        return .real(index: index, at: CGPoint(x: x, y: y))
    }

    /// 三选一决策（§3.3 那张表）。⛔ **真节点的 x 绝不 clamp** —— 恒等于 `indexToX(candleIndex)`。
    /// 「锚点绑定的 K 线永不改变」是持久化不变量；把节点画在不属于它的 K 线上会让拖动语义失真（D123）。
    /// `maxAnchors`：该工具**真正消费**的锚点数上界，调用方从 `DrawingTool.requiredAnchors.upperBound` 取。
    /// ⛔ 除 `.text` 的 D11 `tailAnchor` 早分流外，本函数不认识具体工具 —— 只收一个数字，与 `isVisible: Bool` 同构（D132 第 1 条）。
    public static func marks(for drawing: DrawingObject, mapper: CoordinateMapper,
                             isVisible: Bool, maxAnchors: Int) -> [NodeMark] {
        guard isVisible, toolsWithNodes.contains(drawing.toolType) else { return [] }
        let frame = mapper.viewport.mainChartFrame
        let startIndex = mapper.viewport.startIndex

        // D11：文字标注仅对带框形式的可空 tailAnchor 投影可拖尾巴节点；禁读 anchors[0]/anchors[1]。
        if drawing.toolType == .text {
            guard drawing.textForm != .plain, let tail = drawing.tailAnchor else { return [] }
            return projectAnchor(tail, index: textTailNodeIndex, frame: frame,
                                 startIndex: startIndex, mapper: mapper).map { [$0] } ?? []
        }

        // D132 第 1 条：只投影该工具**真正消费**的那几个锚点。
        return drawing.anchors.prefix(max(0, maxAnchors)).enumerated().compactMap { (i, anchor) -> NodeMark? in
            projectAnchor(anchor, index: i, frame: frame, startIndex: startIndex, mapper: mapper)
        }
    }

    /// D212（P5）：为复盘只读选中（`.original` 层）投影锚点记号：涵盖全 11 个工具（含 `.cycle`/`.fib`）
    /// 与 `.text`（文本框 `anchors[0]` 及非 `.plain` 形态的 `tailAnchor`）。绝不被 `hitTestNode` 消费。
    public static func readOnlyAnchorMarks(
        for drawing: DrawingObject,
        mapper: CoordinateMapper,
        isVisible: Bool,
        maxAnchors: Int
    ) -> [NodeMark] {
        guard isVisible else { return [] }
        let frame = mapper.viewport.mainChartFrame
        let startIndex = mapper.viewport.startIndex

        if drawing.toolType == .text {
            var out: [NodeMark] = []
            if let mainAnchor = drawing.anchors.first,
               let mark = projectAnchor(mainAnchor, index: 0, frame: frame, startIndex: startIndex, mapper: mapper) {
                out.append(mark)
            }
            if drawing.textForm != .plain, let tail = drawing.tailAnchor,
               let mark = projectAnchor(tail, index: textTailNodeIndex, frame: frame, startIndex: startIndex, mapper: mapper) {
                out.append(mark)
            }
            return out
        }

        return drawing.anchors.prefix(max(0, maxAnchors)).enumerated().compactMap { (i, anchor) -> NodeMark? in
            projectAnchor(anchor, index: i, frame: frame, startIndex: startIndex, mapper: mapper)
        }
    }

    /// **内层**（纯）：在一组 `(原下标, 坐标)` 里找离 `point` 最近且在 `radius` 内的那个，返回**原下标**。
    /// 距离相等时取**原下标较小**者 —— ⛔ 不得依赖数组顺序 / 字典序（确定性由 N7 钉死）。
    /// 不认识视口，故可直接喂任意坐标 ⇒ 水平线只有 1 个锚点也测得了「两个节点靠得很近」（§8.3）。
    public static func nearestNode(to point: CGPoint,
                                   among nodes: [(index: Int, at: CGPoint)],
                                   radius: CGFloat) -> Int? {
        var best: (index: Int, d2: CGFloat)?
        for n in nodes {
            let dx = n.at.x - point.x, dy = n.at.y - point.y
            let d2 = dx * dx + dy * dy
            guard d2 <= radius * radius else { continue }
            if let b = best, !(d2 < b.d2 || (d2 == b.d2 && n.index < b.index)) { continue }
            best = (n.index, d2)
        }
        return best?.index
    }

    /// **外层**：先按**与渲染共用的判据**（`marks`）筛出可见真实节点，再交给内层。
    /// ⇒ **命中集合 ≡ 渲染集合**（D131）：出屏锚点与代理标记一律不可命中。
    /// 返回值是该锚点在 `drawing.anchors` 里的**原下标**（⛔ 不是筛选后数组的位置）。
    /// ⚠️ 本片只提供本函数，**不接任何手势**；第 3 片接拖动时必须自己定「先问节点还是先问线」（Q19）。
    public static func hitTestNode(point: CGPoint, drawing: DrawingObject, mapper: CoordinateMapper,
                                   isVisible: Bool, maxAnchors: Int,
                                   hitRadius: CGFloat = DrawingNodeGeometry.hitRadius) -> Int? {
        // ⛔ `maxAnchors` 必须**原样透传**给 `marks` —— 写死任何常数都会让命中集合与渲染集合分叉（D131）
        let visible: [(index: Int, at: CGPoint)] = marks(for: drawing, mapper: mapper,
                                                         isVisible: isVisible, maxAnchors: maxAnchors)
            .compactMap { mark -> (index: Int, at: CGPoint)? in
                guard case let .real(i, p) = mark else { return nil }   // 代理标记不进命中集合
                return (index: i, at: p)
            }
        return nearestNode(to: point, among: visible, radius: hitRadius)
    }
}
