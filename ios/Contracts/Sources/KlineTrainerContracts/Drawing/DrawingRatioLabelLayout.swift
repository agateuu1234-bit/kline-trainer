import CoreGraphics
import Foundation

/// 比例线单行待排输入（由黄金率/波浪尺 `visibleGeometry` 映射生成）
public struct RatioLabelItem: Equatable, Sendable {
    public let ratio: Double
    public let price: Double
    public let lineY: CGFloat
    public let lineMinX: CGFloat
    public let lineMaxX: CGFloat
    public let priority: Int

    public init(
        ratio: Double,
        price: Double,
        lineY: CGFloat,
        lineMinX: CGFloat,
        lineMaxX: CGFloat,
        priority: Int
    ) {
        self.ratio = ratio
        self.price = price
        self.lineY = lineY
        self.lineMinX = lineMinX
        self.lineMaxX = lineMaxX
        self.priority = priority
    }
}

/// 单行两列对齐（比例 + 股价）排版结果（供 UIKit 机械绘制与 host 单测共用）
public struct RatioLabelRowPlacement: Equatable, Sendable {
    public let ratioText: String
    public let priceText: String
    public let ratioOrigin: CGPoint
    public let priceOrigin: CGPoint
    public let rowBounds: CGRect

    public init(
        ratioText: String,
        priceText: String,
        ratioOrigin: CGPoint,
        priceOrigin: CGPoint,
        rowBounds: CGRect
    ) {
        self.ratioText = ratioText
        self.priceText = priceText
        self.ratioOrigin = ratioOrigin
        self.priceOrigin = priceOrigin
        self.rowBounds = rowBounds
    }
}

/// 从 `DrawingObject` 抽取出的整组待排比例线数据
public struct RatioLabelBatch: Equatable, Sendable {
    public let mode: LabelMode
    public let subType: LineSubType
    public let items: [RatioLabelItem]

    public init(mode: LabelMode, subType: LineSubType, items: [RatioLabelItem]) {
        self.mode = mode
        self.subType = subType
        self.items = items
    }
}

/// 黄金率 / 波浪尺共用「比例 + 股价」两列对齐纯函数排版引擎（D170）
public enum DrawingRatioLabelLayout {
    nonisolated public static let columnGap: CGFloat = 6
    nonisolated public static let horizontalGap: CGFloat = 4
    nonisolated public static let rayVerticalGap: CGFloat = 2
    nonisolated public static let minRowSpacing: CGFloat = 1

    /// 比主字体小 4pt，最小夹取 9pt，保持比例标注清晰但不喧宾夺主
    nonisolated public static func ratioFontSize(from rawFontSize: Int) -> CGFloat {
        max(9, DrawingLabelLayout.sanitizedFontSize(rawFontSize) - 4)
    }

    nonisolated public static func formatRatio(_ ratio: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), ratio)
    }

    nonisolated public static func formatPrice(_ price: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), price)
    }

    /// 抽取 `.golden` / `.wave` 的待排比例线；隐藏态、不支持的样式组合或几何退化一律 fail-closed 返回 `nil`。
    nonisolated public static func batch(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> RatioLabelBatch? {
        guard drawing.toolType == .golden || drawing.toolType == .wave else { return nil }
        guard drawing.labelMode == .left || drawing.labelMode == .right else { return nil }
        guard DrawingStyleAvailability.uiLabelModeEnabled(
            drawing.labelMode,
            lineSubType: drawing.lineSubType,
            toolType: drawing.toolType
        ) else {
            return nil
        }

        let items: [RatioLabelItem]
        switch drawing.toolType {
        case .golden:
            guard let g = GoldenRatioTool.visibleGeometry(for: drawing, mapper: mapper) else {
                return nil
            }
            let interiorLines = g.lines.filter { !$0.isBaseline }
            guard !interiorLines.isEmpty else { return nil }
            items = interiorLines.map {
                RatioLabelItem(
                    ratio: $0.ratio,
                    price: $0.price,
                    lineY: $0.y,
                    lineMinX: $0.start.x,
                    lineMaxX: $0.end.x,
                    priority: $0.priority
                )
            }
        case .wave:
            guard let g = WaveRulerTool.visibleGeometry(for: drawing, mapper: mapper),
                  !g.lines.isEmpty else {
                return nil
            }
            items = g.lines.map {
                RatioLabelItem(
                    ratio: $0.ratio,
                    price: $0.price,
                    lineY: $0.y,
                    lineMinX: $0.start.x,
                    lineMaxX: $0.end.x,
                    priority: $0.priority
                )
            }
        default:
            return nil
        }

        return RatioLabelBatch(mode: drawing.labelMode, subType: drawing.lineSubType, items: items)
    }

    /// 计算两列对齐布局：
    /// - 股价列永远靠近线体；`.right`（股价在左，比例在右），`.left`（比例在左，股价在右）；两列均列内右对齐。
    /// - `.segment` 与横线垂直居中，超出框边缘时夹回框内；`.ray` 优先贴线上方，顶边不够退回下方，双侧皆无法维持间距则 fail-closed 跳过。
    /// - 两线过近时按 `priority` 升序优先保留重要档位，绝不把标签推离原线。
    nonisolated public static func layout(
        items: [RatioLabelItem],
        mode: LabelMode,
        subType: LineSubType,
        mainChartFrame: CGRect,
        measure: (String) -> CGSize
    ) -> [RatioLabelRowPlacement] {
        guard mode == .left || mode == .right else { return [] }
        guard subType == .segment || subType == .ray else { return [] }
        guard !items.isEmpty,
              mainChartFrame.width > 0, mainChartFrame.height > 0,
              mainChartFrame.minX.isFinite, mainChartFrame.minY.isFinite,
              mainChartFrame.maxX.isFinite, mainChartFrame.maxY.isFinite else {
            return []
        }

        struct MeasuredCandidate {
            let item: RatioLabelItem
            let ratioText: String
            let priceText: String
            let ratioSize: CGSize
            let priceSize: CGSize
            let rowHeight: CGFloat
        }

        var measured: [MeasuredCandidate] = []
        measured.reserveCapacity(items.count)

        for item in items {
            guard item.ratio.isFinite, item.price.isFinite,
                  item.lineY.isFinite, item.lineMinX.isFinite, item.lineMaxX.isFinite else {
                continue
            }
            let ratioText = formatRatio(item.ratio)
            let priceText = formatPrice(item.price)
            let rSize = measure(ratioText)
            let pSize = measure(priceText)
            guard isValidSize(rSize), isValidSize(pSize) else { continue }
            let rowH = max(rSize.height, pSize.height)
            guard rowH <= mainChartFrame.height else { continue }
            measured.append(MeasuredCandidate(
                item: item,
                ratioText: ratioText,
                priceText: priceText,
                ratioSize: rSize,
                priceSize: pSize,
                rowHeight: rowH
            ))
        }

        guard !measured.isEmpty else { return [] }

        let maxRatioWidth = measured.map(\.ratioSize.width).max() ?? 0
        let maxPriceWidth = measured.map(\.priceSize.width).max() ?? 0
        let blockWidth = maxRatioWidth + columnGap + maxPriceWidth
        guard blockWidth > 0, blockWidth <= mainChartFrame.width else { return [] }

        // 按优先级升序排列（priority 越小越先保留）；同优先级按 lineY 升序保持稳定
        let prioritized = measured.sorted {
            if $0.item.priority != $1.item.priority { return $0.item.priority < $1.item.priority }
            return $0.item.lineY < $1.item.lineY
        }

        struct AcceptedRow {
            let lineY: CGFloat
            let placement: RatioLabelRowPlacement
        }

        var accepted: [AcceptedRow] = []

        for cand in prioritized {
            let blockX = computeBlockX(
                mode: mode,
                subType: subType,
                lineMinX: cand.item.lineMinX,
                lineMaxX: cand.item.lineMaxX,
                blockWidth: blockWidth,
                frame: mainChartFrame
            )

            guard let rowTop = computeRowTop(
                subType: subType,
                lineY: cand.item.lineY,
                rowHeight: cand.rowHeight,
                frame: mainChartFrame
            ) else {
                continue
            }

            let bounds = CGRect(x: blockX, y: rowTop, width: blockWidth, height: cand.rowHeight)
            let collides = accepted.contains { existing in
                let other = existing.placement.rowBounds
                let yOverlap = bounds.minY < other.maxY + minRowSpacing && other.minY < bounds.maxY + minRowSpacing
                let xOverlap = bounds.minX < other.maxX && other.minX < bounds.maxX
                return yOverlap && xOverlap
            }
            if collides { continue }

            let ratioY = rowTop + (cand.rowHeight - cand.ratioSize.height) / 2
            let priceY = rowTop + (cand.rowHeight - cand.priceSize.height) / 2

            let ratioX: CGFloat
            let priceX: CGFloat
            switch (subType, mode) {
            case (.segment, .left):
                // .segment + .left：比例在外侧(左)，股价在内侧(右贴线)，各自列内右对齐
                ratioX = blockX + maxRatioWidth - cand.ratioSize.width
                priceX = blockX + maxRatioWidth + columnGap + maxPriceWidth - cand.priceSize.width
            default:
                // .segment + .right / .ray + .left / .ray + .right：股价在内侧(左贴线/起点)，比例在外侧(右)，各自列内右对齐
                priceX = blockX + maxPriceWidth - cand.priceSize.width
                ratioX = blockX + maxPriceWidth + columnGap + maxRatioWidth - cand.ratioSize.width
            }

            let placement = RatioLabelRowPlacement(
                ratioText: cand.ratioText,
                priceText: cand.priceText,
                ratioOrigin: CGPoint(x: ratioX, y: ratioY),
                priceOrigin: CGPoint(x: priceX, y: priceY),
                rowBounds: bounds
            )
            accepted.append(AcceptedRow(lineY: cand.item.lineY, placement: placement))
        }

        return accepted.sorted { $0.lineY < $1.lineY }.map(\.placement)
    }

    nonisolated private static func isValidSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    nonisolated private static func computeBlockX(
        mode: LabelMode,
        subType: LineSubType,
        lineMinX: CGFloat,
        lineMaxX: CGFloat,
        blockWidth: CGFloat,
        frame: CGRect
    ) -> CGFloat {
        let rawX: CGFloat
        switch (subType, mode) {
        case (.segment, .right):
            rawX = lineMaxX + horizontalGap
        case (.segment, .left):
            rawX = lineMinX - horizontalGap - blockWidth
        case (.ray, .right):
            rawX = frame.maxX - horizontalGap - blockWidth
        case (.ray, .left):
            rawX = lineMinX + horizontalGap
        default:
            rawX = frame.minX
        }
        return min(max(rawX, frame.minX), frame.maxX - blockWidth)
    }

    nonisolated private static func computeRowTop(
        subType: LineSubType,
        lineY: CGFloat,
        rowHeight: CGFloat,
        frame: CGRect
    ) -> CGFloat? {
        switch subType {
        case .segment:
            let centered = lineY - rowHeight / 2
            return min(max(centered, frame.minY), frame.maxY - rowHeight)
        case .ray:
            let aboveTop = lineY - rayVerticalGap - rowHeight
            if aboveTop >= frame.minY, aboveTop + rowHeight <= frame.maxY {
                return aboveTop
            }
            let belowTop = lineY + rayVerticalGap
            if belowTop >= frame.minY, belowTop + rowHeight <= frame.maxY {
                return belowTop
            }
            return nil
        default:
            return nil
        }
    }
}
