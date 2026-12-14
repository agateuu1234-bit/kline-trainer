// Kline Trainer Swift Contracts — C6 绘线渲染层 extension
// Spec: kline_trainer_modules_v1.4.md §C6 + design doc §3.2
// Wave 1 PR C6: real dispatch loop over [DrawingObject] keyed by DrawingToolType.
// Wave 1 callsites pass `tools: [:]` so for-loop continues every iteration (no paint).
// Wave 3 callsites register concrete tool implementations and render begins.

#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {
    /// C6 绘线渲染 dispatch loop. spec §C6 + design §3.2.
    /// Missing tool in `tools` dict → silently skip (Wave 1 default path).
    /// `period` 保留作 Wave 3 跨周期价格映射用；当前 Wave 1 不消费（@MainActor 隔离由
    /// KLineView UIView 继承，与 sibling extensions（Crosshair/Candles/Volume/MACD）一致不重声明）。
    func drawDrawings(ctx: CGContext,
                      mapper: CoordinateMapper,
                      drawings: [DrawingObject],
                      period: Period,
                      scheme: AppColorScheme,
                      skin: AppChartSkin = .default,
                      selectedDrawingID: DrawingID?,
                      editingTextDrawingID: DrawingID? = nil,
                      timeRulerDays: [DrawingID: Int] = [:],
                      nodelessDragPreview: NodelessDragPreview? = nil,
                      ghostDrawingIDs: Set<DrawingID> = [],
                      tools: [DrawingToolType: any DrawingTool]) {
        Self.drawDrawings(ctx: ctx,
                          mapper: mapper,
                          drawings: drawings,
                          period: period,
                          scheme: scheme,
                          skin: skin,
                          selectedDrawingID: selectedDrawingID,
                          editingTextDrawingID: editingTextDrawingID,
                          timeRulerDays: timeRulerDays,
                          nodelessDragPreview: nodelessDragPreview,
                          ghostDrawingIDs: ghostDrawingIDs,
                          tools: tools)
    }

    static func drawDrawings(ctx: CGContext,
                             mapper: CoordinateMapper,
                             drawings: [DrawingObject],
                             period: Period,
                             scheme: AppColorScheme,
                             skin: AppChartSkin = .default,
                             selectedDrawingID: DrawingID?,
                             editingTextDrawingID: DrawingID? = nil,
                             timeRulerDays: [DrawingID: Int] = [:],
                             nodelessDragPreview: NodelessDragPreview? = nil,
                             ghostDrawingIDs: Set<DrawingID> = [],
                             tools: [DrawingToolType: any DrawingTool]) {
        for drawing in drawings {
            guard let tool = tools[drawing.toolType] else { continue }
            let isGhost = ghostDrawingIDs.contains(drawing.id)
            if isGhost {
                ctx.saveGState()
                ctx.setAlpha(0.30)
            }
            defer {
                if isGhost { ctx.restoreGState() }
            }
            let isSelected = drawing.id == selectedDrawingID
            let activePreview = (nodelessDragPreview?.drawingID == drawing.id) ? nodelessDragPreview : nil
            // D55：逐条按 id 派发选中态。`selectedDrawingID` 已在 `RenderStateBuilder.make` 过了
            // 二元组门（只有 `selectedPanel` 那个面板才拿得到非 nil），此处不再判 panel。
            if let activePreview {
                if let cycleTool = tool as? CycleLineTool {
                    cycleTool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme,
                                     skin: skin, isSelected: isSelected, preview: activePreview)
                } else if let fibTool = tool as? FibonacciTimeTool {
                    fibTool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme,
                                   skin: skin, isSelected: isSelected, preview: activePreview)
                } else {
                    tool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme,
                                skin: skin, isSelected: isSelected)
                }
            } else if drawing.toolType == .text,
                      let textTool = tool as? TextTool,
                      drawing.id == DrawingSession.textDraftPreviewID || drawing.id == editingTextDrawingID {
                textTool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme,
                                skin: skin, isSelected: isSelected, allowEmptyPlaceholder: true)
            } else {
                tool.render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme,
                            skin: skin, isSelected: isSelected)
            }

            // KLineView+Drawing.swift —— tool.render 之后画价格标签。UIKit 层【零决策】：画不画/文字/色/对齐全在 labelContent，
            // 位置全在 labelRect，本块只负责机械绘制（文字绘制范式同 KLineView+Markers.swift:46-51 / KLineView+Crosshair.swift:112-123）。
            if drawing.toolType == .horizontal,
               let g = HorizontalLineTool.visibleGeometry(for: drawing, mapper: mapper) {   // nil = segment/超界射线/价格超出可见区间（fail-closed，codex branch-R3）
                if let content = DrawingLabelLayout.labelContent(for: drawing, lineVisible: true) {
                    let rgba = DrawingColorResolver.resolve(content.colorToken, scheme: scheme, skin: skin)
                    let color = UIColor(red: CGFloat(rgba.red), green: CGFloat(rgba.green), blue: CGFloat(rgba.blue), alpha: CGFloat(rgba.alpha))
                    // fontSize 先 clamp 再进 UIKit（codex branch-R5 medium）：持久化的 fontSize 是任意 Int，
                    // 负数 / 极大值原样喂给 UIFont + size(withAttributes:) 会让 CoreText 崩溃/卡死/极慢——
                    // 而 labelRect 的 fail-closed 守卫在【测量之后】才跑。故 sanitize 必须是本块第一次碰 fontSize。
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)),
                        .foregroundColor: color,
                    ]
                    let textSize = (content.text as NSString).size(withAttributes: attrs)
                    if let rect = DrawingLabelLayout.labelRect(mode: content.mode, lineY: g.y, lineXRange: (g.minX, g.maxX),
                                                               textSize: textSize, mainChartFrame: mapper.viewport.mainChartFrame) {
                        UIGraphicsPushContext(ctx)
                        (content.text as NSString).draw(at: rect.origin, withAttributes: attrs)
                        UIGraphicsPopContext()
                    }
                }
            } else if let batch = DrawingRatioLabelLayout.batch(for: drawing, mapper: mapper) {
                let rgba = DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme, skin: skin)
                let color = UIColor(red: CGFloat(rgba.red), green: CGFloat(rgba.green), blue: CGFloat(rgba.blue), alpha: CGFloat(rgba.alpha))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(
                        ofSize: DrawingRatioLabelLayout.ratioFontSize(from: drawing.fontSize),
                        weight: .regular
                    ),
                    .foregroundColor: color,
                ]
                let rows = DrawingRatioLabelLayout.layout(
                    items: batch.items,
                    mode: batch.mode,
                    subType: batch.subType,
                    mainChartFrame: mapper.viewport.mainChartFrame
                ) { ($0 as NSString).size(withAttributes: attrs) }
                if !rows.isEmpty {
                    UIGraphicsPushContext(ctx)
                    defer { UIGraphicsPopContext() }
                    for row in rows {
                        (row.ratioText as NSString).draw(at: row.ratioOrigin, withAttributes: attrs)
                        (row.priceText as NSString).draw(at: row.priceOrigin, withAttributes: attrs)
                    }
                }
            } else if drawing.toolType == .cycle || drawing.toolType == .fib,
                      drawing.labelMode == .show {
                let items: [VerticalLineLabelItem]
                if drawing.toolType == .cycle,
                   let geom = CycleLineTool.visibleGeometry(drawing: drawing, mapper: mapper, preview: activePreview) {
                    items = geom.lines.map { VerticalLineLabelItem(lineX: $0.x, text: "\($0.ordinalK)") }
                } else if drawing.toolType == .fib,
                          let geom = FibonacciTimeTool.visibleGeometry(drawing: drawing, mapper: mapper, preview: activePreview) {
                    items = geom.lines.map { VerticalLineLabelItem(lineX: $0.x, text: "\($0.offset)") }
                } else {
                    items = []
                }
                if !items.isEmpty {
                    let rgba = DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme, skin: skin)
                    let color = UIColor(red: CGFloat(rgba.red), green: CGFloat(rgba.green), blue: CGFloat(rgba.blue), alpha: CGFloat(rgba.alpha))
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)),
                        .foregroundColor: color,
                    ]
                    let labels = DrawingVerticalLabelLayout.layout(
                        items: items,
                        mainChartFrame: mapper.viewport.mainChartFrame
                    ) { ($0 as NSString).size(withAttributes: attrs) }
                    if !labels.isEmpty {
                        UIGraphicsPushContext(ctx)
                        defer { UIGraphicsPopContext() }
                        for label in labels {
                            (label.text as NSString).draw(at: label.rect.origin, withAttributes: attrs)
                        }
                    }
                }
            } else if drawing.toolType == .timeRuler,
                      let geom = TimeRulerTool.visibleGeometry(drawing: drawing, mapper: mapper) {
                let days = timeRulerDays[drawing.id] ?? TimeRulerMetrics.fallbackDays(bars: geom.barCount, period: period)
                let text = TimeRulerMetrics.formattedText(bars: geom.barCount, days: days)
                let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
                let color = UIColor(red: CGFloat(rgba.red), green: CGFloat(rgba.green), blue: CGFloat(rgba.blue), alpha: CGFloat(rgba.alpha))
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)),
                    .foregroundColor: color,
                ]
                let textSize = (text as NSString).size(withAttributes: attrs)
                if let rect = TimeRulerMetrics.labelRect(geometry: geom, textSize: textSize,
                                                         mainChartFrame: mapper.viewport.mainChartFrame) {
                    UIGraphicsPushContext(ctx)
                    (text as NSString).draw(at: rect.origin, withAttributes: attrs)
                    UIGraphicsPopContext()
                }
            }
        }
    }

    /// P1c 第 2 片（D121 / D131）：选中态的节点与代理标记。
    /// **必须由 `KLineView.draw` 在 `drawMarkers` 与 `drawAxisLabels` 之后单独调用** ——
    /// 交易标记是半径 5pt 的实心圆（`KLineView+Markers.swift:30`/`:44`，直径 10pt > 节点 7pt），
    /// 画在节点之后会把它整个盖掉；而取消变蓝之后节点是**唯一的图内选中反馈**，被盖住等于没有。
    /// **工具无关** —— 决策全在 `DrawingNodeGeometry`、绘制全在 `DrawingNodeRenderer`，
    /// 本层只负责问一次「这条线画不画得出来」并转发。⛔ 不得在此写死任何 `toolType`。
    func drawSelectionNodes(ctx: CGContext,
                            mapper: CoordinateMapper,
                            drawings: [DrawingObject],
                            scheme: AppColorScheme,
                            selectedDrawingID: DrawingID?,
                            selectedNodeIndex: Int? = nil,
                            selectedDrawingIsReadOnly: Bool = false,
                            tools: [DrawingToolType: any DrawingTool]) {
        guard let id = selectedDrawingID else { return }
        // 数组序即 z-order，重复 id 时取**最后一条**（与既有约定一致：后画的在上）
        guard let drawing = drawings.last(where: { $0.id == id }),
              let tool = tools[drawing.toolType] else { return }
        let isVisible = tool.isVisible(drawing: drawing, mapper: mapper)
        let maxAnchors = tool.requiredAnchors.upperBound   // D132 第 1 条：按该工具真正消费的锚数截断
        let diameter = DrawingNodeGeometry.visualDiameter(forThickness: drawing.thickness)
        if selectedDrawingIsReadOnly {
            let marks = DrawingNodeGeometry.readOnlyAnchorMarks(
                for: drawing, mapper: mapper, isVisible: isVisible, maxAnchors: maxAnchors)
            DrawingNodeRenderer.drawReadOnly(
                ctx: ctx, marks: marks, clipTo: mapper.viewport.mainChartFrame, diameter: diameter)
            return
        }
        let marks = DrawingNodeGeometry.marks(
            for: drawing, mapper: mapper,
            isVisible: isVisible,
            maxAnchors: maxAnchors)
        // D125：裁剪只作用于节点与代理标记 —— `DrawingNodeRenderer.draw` 内部自带
        // saveGState/clip/restoreGState，故别处画的线**一点不受影响**。
        DrawingNodeRenderer.draw(ctx: ctx, marks: marks, scheme: scheme,
                                 clipTo: mapper.viewport.mainChartFrame,
                                 diameter: diameter,
                                 selectedNodeIndex: selectedNodeIndex)
    }

    /// P1c-4（D147 / D106）：正在落点中的 pending 锚与连线预览。
    func drawPendingDrawing(ctx: CGContext,
                            mapper: CoordinateMapper,
                            pendingAnchors: [DrawingAnchor],
                            scheme: AppColorScheme,
                            colorToken: DrawingColorToken,
                            thickness: Int,
                            lineStyle: LineStyle,
                            selectedNodeIndex: Int? = nil) {
        let effectiveSelected = selectedNodeIndex ?? (pendingAnchors.isEmpty ? nil : pendingAnchors.count - 1)
        Self.drawPendingElements(
            ctx: ctx,
            mapper: mapper,
            pendingAnchors: pendingAnchors,
            scheme: scheme,
            skin: renderState.chartSkin,
            colorToken: colorToken,
            thickness: thickness,
            lineStyle: lineStyle,
            selectedNodeIndex: effectiveSelected
        )
    }

    /// A1：共享草稿线段 + 节点 + 聚焦环绘制助手（主图与放大镜画布共用，零重复）。
    static func drawPendingElements(ctx: CGContext,
                                    mapper: CoordinateMapper,
                                    pendingAnchors: [DrawingAnchor],
                                    scheme: AppColorScheme,
                                    skin: AppChartSkin = .default,
                                    colorToken: DrawingColorToken,
                                    thickness: Int,
                                    lineStyle: LineStyle,
                                    selectedNodeIndex: Int?,
                                    includeNodes: Bool = true) {
        let elements = DrawingPendingGeometry.elements(anchors: pendingAnchors, mapper: mapper)
        if !elements.segments.isEmpty {
            let rgba = DrawingColorResolver.resolve(colorToken, scheme: scheme, skin: skin)
            ctx.saveGState()
            ctx.clip(to: mapper.viewport.mainChartFrame)
            ctx.setStrokeColor(red: CGFloat(rgba.red),
                               green: CGFloat(rgba.green),
                               blue: CGFloat(rgba.blue),
                               alpha: CGFloat(rgba.alpha))
            ctx.setLineWidth(HorizontalLineTool.lineWidth(forThickness: thickness))
            let dash = HorizontalLineTool.dashPattern(for: lineStyle)
            ctx.setLineDash(phase: 0, lengths: dash)
            for seg in elements.segments {
                ctx.move(to: seg.start)
                ctx.addLine(to: seg.end)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        if includeNodes {
            DrawingNodeRenderer.draw(ctx: ctx, marks: elements.marks, scheme: scheme,
                                     clipTo: mapper.viewport.mainChartFrame,
                                     diameter: DrawingNodeGeometry.visualDiameter(forThickness: thickness),
                                     selectedNodeIndex: selectedNodeIndex)
        }
    }
}

#endif
