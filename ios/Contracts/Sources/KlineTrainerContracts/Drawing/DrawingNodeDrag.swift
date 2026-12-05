// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift
// Spec: docs/superpowers/specs/2026-09-28-drawing-tools-P1c-3-node-drag-design.md（D134d / D137）
//
// 节点拖动的**纯几何决策层**：手指位移 → 锚点增量，以及夹取（幂等投影）。
// 工具无关的部分与 DrawingNodeGeometry 并排；跨平台仅 CoreGraphics（无 UIKit）⇒ host swift test 全覆盖。

import CoreGraphics

@MainActor
public enum DrawingNodeDrag {

    /// 一次拖动位移换算出的**锚点增量**。⛔ 两个分量都直接在锚点的量纲里，绝不经过屏幕投影。
    public struct AnchorDelta: Equatable, Sendable {
        public let price: Double
        public let index: Int
    }

    /// D134d：位移 → 锚点增量。**全程不碰屏幕投影**。
    ///
    /// ⛔ **绝不写成「原锚点投影 + translation 再反算」**：`priceToY` 把结果对齐到整像素
    /// （`Geometry.swift:143-148`）而 `yToPrice`（`:165`）不带舍入 ⇒ 往返**不是恒等**。
    /// 实测（spec D134d）：displayScale=3 / 高 401 / 价区 10…23.7 下，200 个合法价位往返最大偏差
    /// 0.0057；单点 15.123456 → 15.124688，`==` 为 false。后果：纯横拖静默改价、拖回原处恢复不了
    /// ⇒ 门 ⑥ 永远触发不了 ⇒ 白写一次盘并挤掉深度 1 撤销栈里那条真编辑。
    ///
    /// **符号**：`priceToY` 里 y 随价位**递减**（`raw = maxY - ratio × height`）⇒ 前面这个负号
    /// **是必须的**，⛔ 写掉它线会朝反方向跑。
    ///
    /// `candleStep <= 0`（空图表）→ `nil`：除法会产出 inf/NaN，而 `Int(NaN)` 是 **trap**（进程崩）。
    /// 既有 `handleDrawingTap` 有同款守卫（`ChartContainerView.swift:349`，另见 `:291` / `:307`）。
    public static func anchorDelta(translation: CGPoint, mapper: CoordinateMapper) -> AnchorDelta? {
        let step = mapper.viewport.geometry.candleStep
        let height = mapper.viewport.mainChartFrame.height
        guard step > 0, height > 0 else { return nil }
        let span = mapper.viewport.priceRange.max - mapper.viewport.priceRange.min
        guard span > 0, span.isFinite else { return nil }
        // translation.y == 0 ⇒ 乘 0 ⇒ 逐位为 0（幂等的地基）
        let priceDelta = -Double(translation.y) * span / Double(height)
        guard priceDelta.isFinite else { return nil }
        let rawIndex = (translation.x / step).rounded(.toNearestOrAwayFromZero)
        guard rawIndex.isFinite, abs(rawIndex) < CGFloat(Int.max / 2) else { return nil }
        return AnchorDelta(price: priceDelta, index: Int(rawIndex))
    }

    /// D137 的**唯一后置条件**：该锚点在 `marks()` 里产出 `.real`。
    ///
    /// ⛔ **不要退回「`visibleGeometry != nil`」**：`.straight` 的几何完全不看锚点 x
    /// （`HorizontalLineTool.swift:54-55`）⇒ 锚点被夹到右缘之外时**线照常可见**，而 `marks`
    /// 会把越界的 x 转成 `.proxy`（`DrawingNodeGeometry.swift:71-72`）、`hitTestNode` 又把 proxy
    /// 排除在命中集合之外（`:104`）⇒ **线还在、黑点却再也抓不住**。那条判据在 `.straight` 上
    /// 被**空洞地满足**（spec 第 12 轮实证）。
    ///
    /// 本条**蕴含**另外两件事：① 线可见（`marks` 在 `isVisible == false` 时直接返回空数组，`:41`）；
    /// ② 节点还抓得住（D131：命中集合 ≡ 渲染集合里的 `.real`）。
    public static func producesRealNode(anchor: DrawingAnchor, in drawing: DrawingObject,
                                        anchorIndex: Int, mapper: CoordinateMapper,
                                        tool: any DrawingTool) -> Bool {
        guard let candidate = candidateWithReplacedAnchor(anchor, in: drawing, anchorIndex: anchorIndex)
        else { return false }
        let marks = DrawingNodeGeometry.marks(
            for: candidate, mapper: mapper,
            isVisible: tool.isVisible(drawing: candidate, mapper: mapper),
            maxAnchors: tool.requiredAnchors.upperBound)
        return marks.contains { if case .real(let i, _) = $0 { return i == anchorIndex }; return false }
    }

    /// A1：检查 `[DrawingAnchor]` 中替换第 `anchorIndex` 项后在视口内是否产生 `.real` 节点（D131/D137 同源）。
    public static func producesRealPendingNode(anchor: DrawingAnchor, in anchors: [DrawingAnchor],
                                               anchorIndex: Int, mapper: CoordinateMapper) -> Bool {
        guard anchors.indices.contains(anchorIndex) else { return false }
        var copy = anchors
        copy[anchorIndex] = anchor
        let marks = DrawingPendingGeometry.elements(anchors: copy, mapper: mapper).marks
        return marks.contains { if case .real(let i, _) = $0 { return i == anchorIndex }; return false }
    }

    /// 整支评审 M1：`producesRealNode` 的 17 字段手抄（见下方实现）此前只能靠它自己的 `Bool`
    /// 返回值间接验证——而大多数字段（`thickness`/`colorToken`/`text`/… 共 9 个）不影响几何/
    /// 可见性判定，漏传它们时 `Bool` 返回值不会变，判别力恒为零。抽成具名 helper，production
    /// 与下面的 `...ForTesting` 入口**调同一份**，测试才能真的看见手抄构造出来的完整对象，
    /// 而不是另造一份与 production 脱节、会各自漂移的副本。
    private static func candidateWithReplacedAnchor(_ anchor: DrawingAnchor, in drawing: DrawingObject,
                                                     anchorIndex: Int) -> DrawingObject? {
        guard drawing.anchors.indices.contains(anchorIndex) else { return nil }
        var anchors = drawing.anchors
        anchors[anchorIndex] = anchor
        return candidateWithAnchors(anchors, in: drawing)
    }

    private static func candidateWithAnchors(_ anchors: [DrawingAnchor], in drawing: DrawingObject) -> DrawingObject {
        // ⚠️ `DrawingObject` **没有** `withAnchors`（实测）⇒ 就地用完整成员 init 逐字段拷贝，
        //    照 `setDrawingLocked`（`TrainingEngine.swift:1230` 起）的范式。
        //    ⛔ 不要为此给 `DrawingObject` 加新 API（YAGNI，且会扩大本片对 Models 的改动面）。
        //    ⚠️ `period` **显式传** `drawing.period`：init 的默认行为是从 `anchors.first?.period` 现取，
        //       候选锚点若周期不同会静默改掉整条线的周期。
        DrawingObject(
            id: drawing.id, toolType: drawing.toolType, anchors: anchors,
            isExtended: drawing.isExtended, panelPosition: drawing.panelPosition,
            revealTick: drawing.revealTick, period: drawing.period,
            lineSubType: drawing.lineSubType, lineStyle: drawing.lineStyle,
            thickness: drawing.thickness, colorToken: drawing.colorToken,
            labelMode: drawing.labelMode, locked: drawing.locked,
            text: drawing.text, fontSize: drawing.fontSize,
            textColorToken: drawing.textColorToken, textForm: drawing.textForm,
            tailAnchor: drawing.tailAnchor)
    }

    /// 测试入口（照 `handleDrawingTapForTesting` 的先例）：暴露 `producesRealNode` 内部那份
    /// 17 字段手抄构造出来的完整对象，供往返恒等测试用。⛔ 不是另一份构造逻辑——调用的是
    /// 生产代码里**同一个** `candidateWithReplacedAnchor`。
    static func candidateWithReplacedAnchorForTesting(_ anchor: DrawingAnchor, in drawing: DrawingObject,
                                                       anchorIndex: Int) -> DrawingObject? {
        candidateWithReplacedAnchor(anchor, in: drawing, anchorIndex: anchorIndex)
    }

    /// D134d + D137：把一次位移变成**已夹取**的新锚点。
    ///
    /// ⭐⭐ **夹取是一个幂等的投影**：候选若已满足后置条件 ⇒ **原样返回、一个字节不改**；
    /// 只有不满足时才修正。幂等性直接给出三条保证：零位移恒等 / 纯横拖不改价 / 拖走再拖回逐位
    /// 恢复。⛔ **绝不无条件夹**：可见性按**像素舍入之后**的 y 判（`priceToY` 先舍入、`marks` 再比较），
    /// 比「价位落在 priceRange 内」更宽。实测（spec D137）：价位 23.701 已超区间上限，投影 y = -0.0293
    /// 舍入到 -0.0 ⇒ 仍是 `.real`；无条件夹会把它改成 23.7，**即使手指纵向一动没动**。
    ///
    /// 修正时**必须在像素舍入之后的坐标空间里选边界**，⛔ 不得直接用 `startIndex + visibleCount - 1`：
    /// 实测 candleStep=4.0025 / pixelShift=4 / 右缘 320.2 时，第 79 根舍入到 320.3333 已越界，
    /// 合法最大下标是 78。
    ///
    /// 返回 `nil` = 连边界都找不到合法位置（fail-closed；调用方丢弃本帧，⛔ 不得写出不合法锚点）。
    public static func draggedAnchor(drawing: DrawingObject, anchorIndex: Int, translation: CGPoint,
                                     mapper: CoordinateMapper, tool: any DrawingTool) -> DrawingAnchor? {
        guard drawing.anchors.indices.contains(anchorIndex) else { return nil }
        return draggedAnchorCore(
            old: drawing.anchors[anchorIndex],
            translation: translation,
            mapper: mapper,
            producesReal: {
                producesRealNode(anchor: $0, in: drawing, anchorIndex: anchorIndex, mapper: mapper, tool: tool)
            }
        )
    }

    /// A1：对 `[DrawingAnchor]` 折线草稿节点执行与 `draggedAnchor` 同源的 D134d 位移与 D137 `.real` 夹取。
    public static func draggedPendingAnchor(anchors: [DrawingAnchor], anchorIndex: Int,
                                            translation: CGPoint, mapper: CoordinateMapper) -> DrawingAnchor? {
        guard anchors.indices.contains(anchorIndex) else { return nil }
        return draggedAnchorCore(
            old: anchors[anchorIndex],
            translation: translation,
            mapper: mapper,
            producesReal: {
                producesRealPendingNode(anchor: $0, in: anchors, anchorIndex: anchorIndex, mapper: mapper)
            }
        )
    }

    private static func draggedAnchorCore(old: DrawingAnchor, translation: CGPoint, mapper: CoordinateMapper,
                                          producesReal: (DrawingAnchor) -> Bool) -> DrawingAnchor? {
        guard let d = anchorDelta(translation: translation, mapper: mapper) else { return nil }
        let (rawIndex, overflow) = old.candleIndex.addingReportingOverflow(d.index)
        let candidateIndex = overflow ? (d.index > 0 ? Int.max : Int.min) : rawIndex
        let candidate = DrawingAnchor(period: old.period, candleIndex: candidateIndex,
                                      price: old.price + d.price)
        // ① 幂等：已经合法就原样返回
        if producesReal(candidate) {
            return candidate
        }
        // ② 不合法才修正：先把价位调到最近的合法值，再把下标调到最近的合法下标
        let priced = clampPrice(candidate, mapper: mapper)
        return clampIndex(priced, mapper: mapper, producesReal: producesReal)
    }

    /// 价位方向的修正：在 `[priceRange.min, priceRange.max]` 内二分找最接近候选、且 y 落在框内的值。
    /// ⚠️ 判据用 `priceToY` **舍入之后**的结果比较（与 `marks` 同一判据），⛔ 不比较价位本身。
    ///
    /// ⚠️ **本函数与简报草稿的差异**：草稿版 lo/hi 更新分支是反的（对着一个 y **随价位递减**的函数，
    /// 却按「递增函数」的方向二分）⇒ 会收敛到**错误的那一侧**边界。实测钉死（脚本重放同一 candleStep /
    /// frame / priceRange）：`target = frame.minY`（应收敛到 price ≈ priceRange.max = 23.7）时，
    /// 反向版本收敛到 10.0（= priceRange.min，整整跑到对面）；`target = frame.maxY` 时反向版本又收敛
    /// 到 23.7。两侧都错，且给定的 `clampKeepsNodeReal` 测试**测不出来**——因为两侧本身都满足
    /// 「投影仍在 [minY,maxY] 内」而产出 `.real`，判据只问「还是不是 .real」，不问「夹到了哪一侧」。
    /// 这正是本片反复强调的「空洞成立」在这个函数内部的翻版：外部测试的判别力覆盖不到内部方向。
    private static func clampPrice(_ a: DrawingAnchor, mapper: CoordinateMapper) -> DrawingAnchor {
        let frame = mapper.viewport.mainChartFrame
        let y = mapper.priceToY(a.price)
        guard !(y.isFinite && y >= frame.minY && y <= frame.maxY) else { return a }
        let target = y < frame.minY ? frame.minY : frame.maxY
        var lo = mapper.viewport.priceRange.min, hi = mapper.viewport.priceRange.max
        // 目标 y 对应的价位方向：y 越小价位越大 ⇒ y 是价位的**递减**函数。
        // 标准二分（递减函数找 f(p)=target）：my < target ⇒ p 已经太大 ⇒ 收窄上界 hi；
        // 否则 p 还不够大 ⇒ 收窄下界 lo。
        var best = mapper.yToPrice(target)
        for _ in 0..<64 {                       // 定次数二分：避免浮点比较写出死循环
            let mid = (lo + hi) / 2
            let my = mapper.priceToY(mid)
            if my.isFinite && my >= frame.minY && my <= frame.maxY { best = mid }
            if my < target { hi = mid } else { lo = mid }
        }
        return DrawingAnchor(period: a.period, candleIndex: a.candleIndex, price: best)
    }

    /// 下标方向的修正：**在像素舍入之后的空间里**，从候选往回找最近的合法下标。
    /// ⛔ 不得直接用 `startIndex + visibleCount - 1`（实测它可能已越界，见本类型头注）。
    private static func clampIndex(_ a: DrawingAnchor, mapper: CoordinateMapper,
                                   producesReal: (DrawingAnchor) -> Bool) -> DrawingAnchor? {
        if producesReal(a) { return a }
        let vp = mapper.viewport
        let lo = vp.startIndex, hi = vp.startIndex + max(0, vp.visibleCount - 1)
        guard lo <= hi else { return nil }
        let start = min(max(a.candleIndex, lo), hi)
        // 从夹进窗口的那个下标出发，向**窗口内**双向扫，取第一个真正产出 .real 的
        for step in 0...(hi - lo) {
            for cand in [start - step, start + step] where cand >= lo && cand <= hi {
                let t = DrawingAnchor(period: a.period, candleIndex: cand, price: a.price)
                if producesReal(t) { return t }
            }
        }
        return nil                               // fail-closed：整个窗口都没有合法位置
    }

    // MARK: - P2b 统一拖动载荷调度（D179）

    /// 计算像素舍入后仍落在 `[frame.minX, frame.maxX]` 内的可见索引闭区间；视口极窄时返回 nil。
    private static func visibleIndexBounds(mapper: CoordinateMapper) -> ClosedRange<Int>? {
        let vp = mapper.viewport
        let frame = vp.mainChartFrame
        guard frame.width > 0, vp.visibleCount > 0 else { return nil }
        let lo = vp.startIndex
        let hi = vp.startIndex + max(0, vp.visibleCount - 1)
        guard lo <= hi else { return nil }
        func fits(_ idx: Int) -> Bool {
            guard !idx.subtractingReportingOverflow(vp.startIndex).overflow else { return false }
            let x = mapper.indexToX(idx)
            return x.isFinite && x >= frame.minX && x <= frame.maxX
        }
        var minFit: Int?
        var curLo = lo
        while curLo <= hi {
            if fits(curLo) { minFit = curLo; break }
            curLo += 1
        }
        guard let vMin = minFit else { return nil }
        var maxFit = vMin
        var curHi = hi
        while curHi >= vMin {
            if fits(curHi) { maxFit = curHi; break }
            curHi -= 1
        }
        return vMin...maxFit
    }

    private static func shiftedAnchors(_ anchors: [DrawingAnchor], by delta: Int) -> [DrawingAnchor]? {
        var result: [DrawingAnchor] = []
        result.reserveCapacity(anchors.count)
        for a in anchors {
            let (idx, overflow) = a.candleIndex.addingReportingOverflow(delta)
            guard !overflow else { return nil }
            result.append(DrawingAnchor(period: a.period, candleIndex: idx, price: a.price))
        }
        return result
    }

    /// 按 `owner.mode` 计算完整拖动载荷；几何退化或越界不可恢复时 fail-closed 返回 `nil`。
    static func computePayload(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        translation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool
    ) -> DrawingSession.NodeDragPayload? {
        switch owner.mode {
        case .singleAnchor:
            guard let anchor = draggedAnchor(
                drawing: drawing, anchorIndex: owner.anchorIndex,
                translation: translation, mapper: mapper, tool: tool
            ) else { return nil }
            return .single(anchor)

        case .timeRulerHorizontal:
            guard drawing.toolType == .timeRuler,
                  drawing.anchors.count >= 2,
                  owner.anchorIndex == 0 || owner.anchorIndex == 1,
                  let d = anchorDelta(translation: translation, mapper: mapper),
                  let visBounds = visibleIndexBounds(mapper: mapper)
            else { return nil }
            let movedIdx = owner.anchorIndex
            let otherIdx = 1 - movedIdx
            let movedOld = drawing.anchors[movedIdx]
            let otherOld = drawing.anchors[otherIdx]

            let rawPriceAnchor = DrawingAnchor(period: movedOld.period, candleIndex: movedOld.candleIndex,
                                               price: movedOld.price + d.price)
            let syncedPrice = clampPrice(rawPriceAnchor, mapper: mapper).price

            let (rawIdx, ov) = movedOld.candleIndex.addingReportingOverflow(d.index)
            let unclamped = ov ? (d.index > 0 ? Int.max : Int.min) : rawIdx
            var candIdx = min(max(unclamped, visBounds.lowerBound), visBounds.upperBound)
            if candIdx == otherOld.candleIndex {
                let sign = d.index >= 0 ? 1 : -1
                if visBounds.contains(otherOld.candleIndex + sign) {
                    candIdx = otherOld.candleIndex + sign
                } else if visBounds.contains(otherOld.candleIndex - sign) {
                    candIdx = otherOld.candleIndex - sign
                } else if movedOld.candleIndex != otherOld.candleIndex {
                    candIdx = movedOld.candleIndex
                } else {
                    return nil
                }
            }
            guard candIdx != otherOld.candleIndex else { return nil }
            let newA0 = DrawingAnchor(
                period: drawing.anchors[0].period,
                candleIndex: movedIdx == 0 ? candIdx : drawing.anchors[0].candleIndex,
                price: syncedPrice
            )
            let newA1 = DrawingAnchor(
                period: drawing.anchors[1].period,
                candleIndex: movedIdx == 1 ? candIdx : drawing.anchors[1].candleIndex,
                price: syncedPrice
            )
            let candObj = candidateWithAnchors([newA0, newA1], in: drawing)
            guard tool.isVisible(drawing: candObj, mapper: mapper) else { return nil }
            return .all([newA0, newA1])

        case .cycleSpacing:
            guard drawing.toolType == .cycle,
                  drawing.anchors.count >= 2,
                  let d = anchorDelta(translation: translation, mapper: mapper),
                  let visBounds = visibleIndexBounds(mapper: mapper)
            else { return nil }
            let a0 = drawing.anchors[0]
            let a1Old = drawing.anchors[1]
            let (rawIdx, ov) = a1Old.candleIndex.addingReportingOverflow(d.index)
            let unclamped = ov ? (d.index > 0 ? Int.max : Int.min) : rawIdx
            var cand1 = min(max(unclamped, visBounds.lowerBound), visBounds.upperBound)
            if cand1 == a0.candleIndex {
                let sign = d.index >= 0 ? 1 : -1
                if visBounds.contains(a0.candleIndex + sign) {
                    cand1 = a0.candleIndex + sign
                } else if visBounds.contains(a0.candleIndex - sign) {
                    cand1 = a0.candleIndex - sign
                } else if a1Old.candleIndex != a0.candleIndex {
                    cand1 = a1Old.candleIndex
                } else {
                    return nil
                }
            }
            guard cand1 != a0.candleIndex else { return nil }
            let newA1 = DrawingAnchor(period: a1Old.period, candleIndex: cand1, price: a1Old.price)
            return .single(newA1)

        case .translateAll:
            guard (drawing.toolType == .cycle || drawing.toolType == .fib),
                  !drawing.anchors.isEmpty,
                  let d = anchorDelta(translation: translation, mapper: mapper)
            else { return nil }
            func validShift(_ anchors: [DrawingAnchor]) -> Bool {
                let candObj = candidateWithAnchors(anchors, in: drawing)
                return tool.isVisible(drawing: candObj, mapper: mapper)
            }
            if let direct = shiftedAnchors(drawing.anchors, by: d.index), validShift(direct) {
                return direct.count == 1 ? .single(direct[0]) : .all(direct)
            }
            guard validShift(drawing.anchors) else { return nil }
            let sign = d.index >= 0 ? 1 : -1
            var lo = 0
            var hi = abs(d.index)
            var best = 0
            while lo <= hi {
                let mid = lo + (hi - lo) / 2
                if let cand = shiftedAnchors(drawing.anchors, by: sign * mid), validShift(cand) {
                    best = mid
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            guard let bounded = shiftedAnchors(drawing.anchors, by: sign * best), validShift(bounded)
            else { return nil }
            return bounded.count == 1 ? .single(bounded[0]) : .all(bounded)

        case .textTail:
            guard drawing.toolType == .text,
                  drawing.textForm != .plain,
                  let baseAnchor = drawing.anchors.first,
                  let oldTail = drawing.tailAnchor,
                  let d = anchorDelta(translation: translation, mapper: mapper)
            else { return nil }
            let (rawIdx, ov) = oldTail.candleIndex.addingReportingOverflow(d.index)
            let candIdx = ov ? (d.index > 0 ? Int.max : Int.min) : rawIdx
            let candidate = DrawingAnchor(period: oldTail.period, candleIndex: candIdx, price: oldTail.price + d.price)
            guard let finalTail = clampTextTail(candidate, in: drawing, mapper: mapper, tool: tool)
            else { return nil }
            return .textGeometry(anchor: baseAnchor, tailAnchor: finalTail)

        case .textTranslate:
            guard drawing.toolType == .text,
                  let oldAnchor = drawing.anchors.first,
                  let d = anchorDelta(translation: translation, mapper: mapper),
                  let visBounds = visibleIndexBounds(mapper: mapper)
            else { return nil }
            let (rawIdx, ov) = oldAnchor.candleIndex.addingReportingOverflow(d.index)
            let unclampedIdx = ov ? (d.index > 0 ? Int.max : Int.min) : rawIdx
            let candPriceAnchor = DrawingAnchor(period: oldAnchor.period, candleIndex: oldAnchor.candleIndex,
                                                price: oldAnchor.price + d.price)
            let clampedPrice = clampPriceToVisibleFrame(candPriceAnchor.price, mapper: mapper)
            let candIdx = min(max(unclampedIdx, visBounds.lowerBound), visBounds.upperBound)
            let clampedAnchor = DrawingAnchor(period: oldAnchor.period, candleIndex: candIdx, price: clampedPrice)

            let anchorOnly = candidateWithAnchors([clampedAnchor], in: drawing)
            guard tool.isVisible(drawing: anchorOnly, mapper: mapper) else { return nil }

            let (netIdx, netOv) = clampedAnchor.candleIndex.subtractingReportingOverflow(oldAnchor.candleIndex)
            guard !netOv else { return nil }
            let netPrice = clampedAnchor.price - oldAnchor.price
            let shiftedTail: DrawingAnchor?
            if let oldTail = drawing.tailAnchor {
                let (tIdx, tOv) = oldTail.candleIndex.addingReportingOverflow(netIdx)
                let safeTailIdx = tOv ? (netIdx > 0 ? Int.max : Int.min) : tIdx
                shiftedTail = DrawingAnchor(period: oldTail.period, candleIndex: safeTailIdx,
                                            price: oldTail.price + netPrice)
            } else {
                shiftedTail = nil
            }
            return .textGeometry(anchor: clampedAnchor, tailAnchor: shiftedTail)

        case .polylineDraftAnchor:
            return nil
        }
    }

    // MARK: - P4.1 丝滑拖动 + K 线 OHLC 磁吸（D197）

    /// 按 P4.1 规则对拖动做微死区垂直丝滑跟随、OHLC 磁吸与连续放大镜焦点计算；不改动既有 `computePayload` 连续数学签名。
    static func resolvePayload(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        translation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        snapEnabled: Bool,
        snapTargets: DrawingSnapTargets = .all
    ) -> ResolvedNodeDrag? {
        guard translation.x.isFinite, translation.y.isFinite else { return nil }
        let effectiveY = DrawingDragSnap.smoothedVerticalTranslation(translation.y)
        let smoothedTranslation = CGPoint(x: translation.x, y: effectiveY)
        let allowSnap = snapEnabled && !snapTargets.isEmpty && effectiveY != 0

        switch owner.mode {
        case .singleAnchor:
            return resolveSingleAnchor(
                drawing: drawing, owner: owner,
                rawTranslation: translation, smoothedTranslation: smoothedTranslation,
                mapper: mapper, tool: tool,
                visibleCandles: visibleCandles, startIndex: startIndex,
                allowSnap: allowSnap, snapTargets: snapTargets
            )
        case .timeRulerHorizontal:
            return resolveTimeRuler(
                drawing: drawing, owner: owner,
                rawTranslation: translation, smoothedTranslation: smoothedTranslation,
                mapper: mapper, tool: tool,
                visibleCandles: visibleCandles, startIndex: startIndex,
                allowSnap: allowSnap, snapTargets: snapTargets
            )
        case .textTail:
            return resolveTextTail(
                drawing: drawing, owner: owner,
                rawTranslation: translation, smoothedTranslation: smoothedTranslation,
                mapper: mapper, tool: tool,
                visibleCandles: visibleCandles, startIndex: startIndex,
                allowSnap: allowSnap, snapTargets: snapTargets
            )
        case .textTranslate:
            guard let payload = computePayload(
                drawing: drawing, owner: owner, translation: translation, mapper: mapper, tool: tool
            ) else { return nil }
            return ResolvedNodeDrag(payload: payload)
        case .cycleSpacing, .translateAll:
            return resolveNodeless(
                drawing: drawing, owner: owner, translation: translation, mapper: mapper, tool: tool
            )
        case .polylineDraftAnchor:
            return nil
        }
    }

    private static func continuousFocalIndex(
        baseX: CGFloat,
        rawTranslationX: CGFloat,
        mapper: CoordinateMapper
    ) -> Double {
        let vp = mapper.viewport
        let step = vp.geometry.candleStep
        guard baseX.isFinite, rawTranslationX.isFinite, step.isFinite, step > 0,
              vp.pixelShift.isFinite else {
            return Double(vp.startIndex)
        }
        let rawIdx = Double(vp.startIndex) + Double((baseX + rawTranslationX - vp.pixelShift) / step)
        guard rawIdx.isFinite else { return Double(vp.startIndex) }
        if let bounds = visibleIndexBounds(mapper: mapper) {
            return min(max(rawIdx, Double(bounds.lowerBound)), Double(bounds.upperBound))
        }
        let lo = Double(vp.startIndex)
        let hi = Double(vp.startIndex + max(0, vp.visibleCount - 1))
        return min(max(rawIdx, lo), hi)
    }

    /// A1：折线草稿节点 P4.1 拖动解析（复用 1.5pt 微死区、OHLC 磁吸与连续放大镜焦点；不继承 `.horizontal` `grabPoint.x` 分支）。
    static func resolvePendingPayload(
        anchors: [DrawingAnchor],
        anchorIndex: Int,
        translation: CGPoint,
        mapper: CoordinateMapper,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        snapEnabled: Bool,
        snapTargets: DrawingSnapTargets = .all
    ) -> ResolvedNodeDrag? {
        guard anchors.indices.contains(anchorIndex),
              translation.x.isFinite, translation.y.isFinite else { return nil }
        let effectiveY = DrawingDragSnap.smoothedVerticalTranslation(translation.y)
        let smoothedTranslation = CGPoint(x: translation.x, y: effectiveY)
        let allowSnap = snapEnabled && !snapTargets.isEmpty && effectiveY != 0
        guard let smoothedAnchor = draggedPendingAnchor(
            anchors: anchors, anchorIndex: anchorIndex, translation: smoothedTranslation, mapper: mapper
        ) else { return nil }
        let base = anchors[anchorIndex]
        let baseX = mapper.indexToX(base.candleIndex)
        return resolveSingleAnchorCore(
            base: base,
            baseX: baseX,
            focalBaseX: baseX,
            anchorIndex: anchorIndex,
            smoothedAnchor: smoothedAnchor,
            rawTranslation: translation,
            smoothedTranslation: smoothedTranslation,
            mapper: mapper,
            visibleCandles: visibleCandles,
            startIndex: startIndex,
            allowSnap: allowSnap,
            snapTargets: snapTargets,
            snapCandidateCandleIndex: { $0.candleIndex },
            producesReal: { producesRealPendingNode(anchor: $0, in: anchors, anchorIndex: anchorIndex, mapper: mapper) },
            wrapPayload: { .polylineDraft(original: base, current: $0) }
        )
    }

    private static func resolveSingleAnchor(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        rawTranslation: CGPoint,
        smoothedTranslation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        allowSnap: Bool,
        snapTargets: DrawingSnapTargets
    ) -> ResolvedNodeDrag? {
        guard drawing.anchors.indices.contains(owner.anchorIndex),
              let smoothedPayload = computePayload(
                  drawing: drawing, owner: owner, translation: smoothedTranslation, mapper: mapper, tool: tool
              ),
              case .single(let smoothedAnchor) = smoothedPayload else { return nil }

        let base = drawing.anchors[owner.anchorIndex]
        let baseX = (drawing.toolType == .horizontal) ? owner.grabPoint.x : mapper.indexToX(base.candleIndex)
        return resolveSingleAnchorCore(
            base: base,
            baseX: baseX,
            focalBaseX: baseX,
            anchorIndex: owner.anchorIndex,
            smoothedAnchor: smoothedAnchor,
            rawTranslation: rawTranslation,
            smoothedTranslation: smoothedTranslation,
            mapper: mapper,
            visibleCandles: visibleCandles,
            startIndex: startIndex,
            allowSnap: allowSnap,
            snapTargets: snapTargets,
            snapCandidateCandleIndex: { (drawing.toolType == .horizontal) ? smoothedAnchor.candleIndex : $0.candleIndex },
            producesReal: { producesRealNode(anchor: $0, in: drawing, anchorIndex: owner.anchorIndex, mapper: mapper, tool: tool) },
            wrapPayload: { .single($0) }
        )
    }

    private static func resolveSingleAnchorCore(
        base: DrawingAnchor,
        baseX: CGFloat,
        focalBaseX: CGFloat,
        anchorIndex: Int,
        smoothedAnchor: DrawingAnchor,
        rawTranslation: CGPoint,
        smoothedTranslation: CGPoint,
        mapper: CoordinateMapper,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        allowSnap: Bool,
        snapTargets: DrawingSnapTargets,
        snapCandidateCandleIndex: (DrawingSnapMatch) -> Int,
        producesReal: (DrawingAnchor) -> Bool,
        wrapPayload: (DrawingAnchor) -> DrawingSession.NodeDragPayload
    ) -> ResolvedNodeDrag {
        let candidatePoint = CGPoint(
            x: baseX + rawTranslation.x,
            y: mapper.priceToY(base.price) + smoothedTranslation.y
        )

        var finalAnchor = smoothedAnchor
        var finalMatch: DrawingSnapMatch?
        if allowSnap,
           let match = DrawingDragSnap.nearestPriceSnap(
               targetPoint: candidatePoint,
               visibleCandles: visibleCandles,
               startIndex: startIndex,
               mapper: mapper,
               targets: snapTargets
           ) {
            let snapped = DrawingAnchor(
                period: base.period,
                candleIndex: snapCandidateCandleIndex(match),
                price: match.price
            )
            if producesReal(snapped) {
                finalAnchor = snapped
                finalMatch = match
            }
        }

        let focalIndex = continuousFocalIndex(
            baseX: focalBaseX,
            rawTranslationX: rawTranslation.x,
            mapper: mapper
        )
        return ResolvedNodeDrag(
            payload: wrapPayload(finalAnchor),
            snapMatch: finalMatch,
            loupeFocus: DrawingLoupeFocus(
                focalCandleIndex: focalIndex,
                focalPrice: smoothedAnchor.price,
                draggingNodeIndex: anchorIndex
            )
        )
    }

    private static func resolveTimeRuler(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        rawTranslation: CGPoint,
        smoothedTranslation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        allowSnap: Bool,
        snapTargets: DrawingSnapTargets
    ) -> ResolvedNodeDrag? {
        guard drawing.anchors.count >= 2,
              owner.anchorIndex == 0 || owner.anchorIndex == 1,
              let smoothedPayload = computePayload(
                  drawing: drawing, owner: owner, translation: smoothedTranslation, mapper: mapper, tool: tool
              ),
              case .all(let smoothedAnchors) = smoothedPayload,
              smoothedAnchors.count >= 2 else { return nil }

        let movedOld = drawing.anchors[owner.anchorIndex]
        let otherOld = drawing.anchors[1 - owner.anchorIndex]
        let baseX = mapper.indexToX(movedOld.candleIndex)
        let candidatePoint = CGPoint(
            x: baseX + rawTranslation.x,
            y: mapper.priceToY(movedOld.price) + smoothedTranslation.y
        )

        var finalAnchors = smoothedAnchors
        var finalMatch: DrawingSnapMatch?
        if allowSnap,
           let match = DrawingDragSnap.nearestPriceSnap(
               targetPoint: candidatePoint,
               visibleCandles: visibleCandles,
               startIndex: startIndex,
               mapper: mapper,
               targets: snapTargets
           ),
           match.candleIndex != otherOld.candleIndex,
           let visBounds = visibleIndexBounds(mapper: mapper),
           visBounds.contains(match.candleIndex) {
            let cand0 = DrawingAnchor(
                period: drawing.anchors[0].period,
                candleIndex: owner.anchorIndex == 0 ? match.candleIndex : otherOld.candleIndex,
                price: match.price
            )
            let cand1 = DrawingAnchor(
                period: drawing.anchors[1].period,
                candleIndex: owner.anchorIndex == 1 ? match.candleIndex : otherOld.candleIndex,
                price: match.price
            )
            if tool.isVisible(drawing: candidateWithAnchors([cand0, cand1], in: drawing), mapper: mapper) {
                finalAnchors = [cand0, cand1]
                finalMatch = match
            }
        }

        let focalIndex = continuousFocalIndex(
            baseX: baseX,
            rawTranslationX: rawTranslation.x,
            mapper: mapper
        )
        return ResolvedNodeDrag(
            payload: .all(finalAnchors),
            snapMatch: finalMatch,
            loupeFocus: DrawingLoupeFocus(
                focalCandleIndex: focalIndex,
                focalPrice: smoothedAnchors[owner.anchorIndex].price,
                draggingNodeIndex: owner.anchorIndex
            )
        )
    }

    private static func resolveTextTail(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        rawTranslation: CGPoint,
        smoothedTranslation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool,
        visibleCandles: ArraySlice<KLineCandle>,
        startIndex: Int,
        allowSnap: Bool,
        snapTargets: DrawingSnapTargets
    ) -> ResolvedNodeDrag? {
        guard let oldTail = drawing.tailAnchor,
              let smoothedPayload = computePayload(
                  drawing: drawing, owner: owner, translation: smoothedTranslation, mapper: mapper, tool: tool
              ),
              case .textGeometry(let baseAnchor, let smoothedTail?) = smoothedPayload else { return nil }

        let baseX = mapper.indexToX(oldTail.candleIndex)
        let candidatePoint = CGPoint(
            x: baseX + rawTranslation.x,
            y: mapper.priceToY(oldTail.price) + smoothedTranslation.y
        )

        var finalTail = smoothedTail
        var finalMatch: DrawingSnapMatch?
        if allowSnap,
           let match = DrawingDragSnap.nearestPriceSnap(
               targetPoint: candidatePoint,
               visibleCandles: visibleCandles,
               startIndex: startIndex,
               mapper: mapper,
               targets: snapTargets
           ) {
            let snapped = DrawingAnchor(period: oldTail.period, candleIndex: match.candleIndex, price: match.price)
            if textTailProducesReal(snapped, in: drawing, mapper: mapper, tool: tool) {
                finalTail = snapped
                finalMatch = match
            }
        }

        let focalIndex = continuousFocalIndex(
            baseX: baseX,
            rawTranslationX: rawTranslation.x,
            mapper: mapper
        )
        return ResolvedNodeDrag(
            payload: .textGeometry(anchor: baseAnchor, tailAnchor: finalTail),
            snapMatch: finalMatch,
            loupeFocus: DrawingLoupeFocus(
                focalCandleIndex: focalIndex,
                focalPrice: smoothedTail.price,
                draggingNodeIndex: DrawingNodeGeometry.textTailNodeIndex
            )
        )
    }

    private static func resolveNodeless(
        drawing: DrawingObject,
        owner: DrawingSession.NodeDragOwner,
        translation: CGPoint,
        mapper: CoordinateMapper,
        tool: any DrawingTool
    ) -> ResolvedNodeDrag? {
        guard let payload = computePayload(
            drawing: drawing, owner: owner, translation: translation, mapper: mapper, tool: tool
        ) else { return nil }

        guard drawing.toolType == .cycle, CycleLineTool.triggersLoupeOnDrag else {
            return ResolvedNodeDrag(payload: payload)
        }

        let delta: Int
        let baseFocusIndex: Int
        switch (owner.mode, payload) {
        case (.cycleSpacing, .single(let nextA1)):
            let oldA1 = drawing.anchors.count >= 2 ? drawing.anchors[1].candleIndex : nextA1.candleIndex
            delta = nextA1.candleIndex - oldA1
            baseFocusIndex = oldA1
        case (.translateAll, .all(let nextAnchors)):
            let old0 = drawing.anchors.first?.candleIndex ?? 0
            let next0 = nextAnchors.first?.candleIndex ?? old0
            delta = next0 - old0
            baseFocusIndex = cycleNearestSegmentIndex(
                drawing: drawing, grabX: owner.grabPoint.x, delta: 0, mapper: mapper
            ) ?? old0
        case (.translateAll, .single(let next0)):
            let old0 = drawing.anchors.first?.candleIndex ?? next0.candleIndex
            delta = next0.candleIndex - old0
            baseFocusIndex = cycleNearestSegmentIndex(
                drawing: drawing, grabX: owner.grabPoint.x, delta: 0, mapper: mapper
            ) ?? old0
        default:
            delta = 0
            baseFocusIndex = drawing.anchors.first?.candleIndex ?? mapper.viewport.startIndex
        }

        let continuousCycleFocal = continuousFocalIndex(
            baseX: mapper.indexToX(baseFocusIndex),
            rawTranslationX: translation.x,
            mapper: mapper
        )
        let priceRange = mapper.viewport.priceRange
        let midPrice = (priceRange.min + priceRange.max) * 0.5
        return ResolvedNodeDrag(
            payload: payload,
            snapMatch: nil,
            quantizedCandleDelta: delta,
            loupeFocus: DrawingLoupeFocus(
                focalCandleIndex: continuousCycleFocal,
                focalPrice: midPrice,
                draggingNodeIndex: nil,
                showCycleVerticalGuide: true
            )
        )
    }

    private static func cycleNearestSegmentIndex(
        drawing: DrawingObject,
        grabX: CGFloat,
        delta: Int,
        mapper: CoordinateMapper
    ) -> Int? {
        guard drawing.toolType == .cycle,
              let geom = CycleLineTool.visibleGeometry(drawing: drawing, mapper: mapper),
              let nearest = geom.lines.min(by: { abs($0.x - grabX) < abs($1.x - grabX) })
        else { return nil }
        return nearest.candleIndex + delta
    }

    private static func candidateWithTail(_ tail: DrawingAnchor, in drawing: DrawingObject) -> DrawingObject {
        DrawingObject(
            id: drawing.id, toolType: drawing.toolType, anchors: drawing.anchors,
            isExtended: drawing.isExtended, panelPosition: drawing.panelPosition,
            revealTick: drawing.revealTick, period: drawing.period,
            lineSubType: drawing.lineSubType, lineStyle: drawing.lineStyle,
            thickness: drawing.thickness, colorToken: drawing.colorToken,
            labelMode: drawing.labelMode, locked: drawing.locked,
            text: drawing.text, fontSize: drawing.fontSize,
            textColorToken: drawing.textColorToken, textForm: drawing.textForm,
            tailAnchor: tail
        )
    }

    private static func clampPriceToVisibleFrame(_ price: Double, mapper: CoordinateMapper) -> Double {
        let frame = mapper.viewport.mainChartFrame
        let y = mapper.priceToY(price)
        if y.isFinite && y >= frame.minY && y <= frame.maxY { return price }
        let target = y < frame.minY ? frame.minY : frame.maxY
        var lo = mapper.viewport.priceRange.min, hi = mapper.viewport.priceRange.max
        var best = mapper.yToPrice(target)
        for _ in 0..<64 {
            let mid = (lo + hi) / 2
            let my = mapper.priceToY(mid)
            if my.isFinite && my >= frame.minY && my <= frame.maxY { best = mid }
            if my < target { hi = mid } else { lo = mid }
        }
        return best
    }

    private static func textTailProducesReal(_ tail: DrawingAnchor, in drawing: DrawingObject,
                                             mapper: CoordinateMapper, tool: any DrawingTool) -> Bool {
        let cand = candidateWithTail(tail, in: drawing)
        let marks = DrawingNodeGeometry.marks(
            for: cand, mapper: mapper,
            isVisible: tool.isVisible(drawing: cand, mapper: mapper),
            maxAnchors: tool.requiredAnchors.upperBound
        )
        return marks.contains { if case .real(DrawingNodeGeometry.textTailNodeIndex, _) = $0 { return true }; return false }
    }

    private static func clampTextTail(_ candidate: DrawingAnchor, in drawing: DrawingObject,
                                      mapper: CoordinateMapper, tool: any DrawingTool) -> DrawingAnchor? {
        if textTailProducesReal(candidate, in: drawing, mapper: mapper, tool: tool) {
            return candidate
        }
        let priced = DrawingAnchor(period: candidate.period, candleIndex: candidate.candleIndex,
                                   price: clampPriceToVisibleFrame(candidate.price, mapper: mapper))
        if textTailProducesReal(priced, in: drawing, mapper: mapper, tool: tool) {
            return priced
        }
        let vp = mapper.viewport
        let lo = vp.startIndex, hi = vp.startIndex + max(0, vp.visibleCount - 1)
        guard lo <= hi else { return nil }
        let start = min(max(priced.candleIndex, lo), hi)
        for step in 0...(hi - lo) {
            for cand in [start - step, start + step] where cand >= lo && cand <= hi {
                let t = DrawingAnchor(period: priced.period, candleIndex: cand, price: priced.price)
                if textTailProducesReal(t, in: drawing, mapper: mapper, tool: tool) { return t }
            }
        }
        return nil
    }
}
