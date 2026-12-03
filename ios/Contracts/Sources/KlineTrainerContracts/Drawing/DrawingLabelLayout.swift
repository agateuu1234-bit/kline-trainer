// DrawingLabelLayout.swift —— 价格标签矩形（纯函数，host 可测）。
// 「不压线」= 标签底边贴在线上方 gap 处；「右缘不溢出」= 右对齐时右边界裁到主图右缘内。
// Foundation 显式导入：`labelContent` 用 `String(format:)`（Foundation API），不依赖 CoreGraphics 的传递导入
// （Swift import file-scoped；同 target 内 CrosshairLayout.swift / AxisGridLayout.swift 同款写法）。
import Foundation
import CoreGraphics

public enum DrawingLabelLayout {
    private static let gap: CGFloat = 2   // 标签与线的间隙

    /// 标注支持的字号范围（pt）。`DrawingObject.fontSize` 是**持久化的任意 Int**——损坏 / 未来版本的 blob
    /// 可能写入负数或极大值。必须在创建 UIFont / 测量文字【之前】clamp（codex branch-R5 medium）：
    /// 否则 CoreText 会以荒谬字号排版，可能崩溃 / 卡死 / 极慢，而 `labelRect` 的 fail-closed 守卫
    /// 在测量【之后】才跑，来不及拦。默认 14 落在范围内 → 视觉零变化。
    public static let supportedFontSizes: ClosedRange<Int> = 8...48
    nonisolated public static func sanitizedFontSize(_ raw: Int) -> CGFloat {
        CGFloat(min(max(raw, supportedFontSizes.lowerBound), supportedFontSizes.upperBound))
    }

    public static func labelRect(mode: LabelMode, lineY: CGFloat,
                                 lineXRange: (minX: CGFloat, maxX: CGFloat),
                                 textSize: CGSize, mainChartFrame: CGRect) -> CGRect? {
        let x: CGFloat
        switch mode {
        case .hidden:       return nil
        case .show, .left:  x = lineXRange.minX                    // 锚线左端（水平线只 隐藏/左/右，.show 归左）
        case .right:        x = lineXRange.maxX - textSize.width   // 锚线右端
        }
        return placed(x: x, lineY: lineY, textSize: textSize, mainChartFrame: mainChartFrame)
    }

    // 严格双侧 fit 检查（codex branch-R4 medium）：x 方向溢出仍按原逻辑 clamp/fail-closed；
    // y 方向不再 clamp——上方放不下就试下方，上下都放不下（保 gap 前提下）→ fail-closed 不画，
    // 绝不能把标签压在用户的画线上（损坏的 fontSize 不得遮蔽画线）。
    private static func placed(x: CGFloat, lineY: CGFloat, textSize: CGSize, mainChartFrame: CGRect) -> CGRect? {
        // 宽度放不下 → fail-closed（x clamp 区间会反转）
        guard textSize.width <= mainChartFrame.width else { return nil }
        let clampedX = min(max(x, mainChartFrame.minX), mainChartFrame.maxX - textSize.width)

        // 上方：底边贴在线上方 gap 处（不压线）
        let aboveY = lineY - gap - textSize.height
        if aboveY >= mainChartFrame.minY {
            return CGRect(x: clampedX, y: aboveY, width: textSize.width, height: textSize.height)
        }
        // 下方：顶边贴在线下方 gap 处（不压线）
        let belowY = lineY + gap
        if belowY + textSize.height <= mainChartFrame.maxY {
            return CGRect(x: clampedX, y: belowY, width: textSize.width, height: textSize.height)
        }
        // 上下都放不下（保 gap 不压线的前提下）→ fail-closed 不画（codex branch-R4-medium：
        // 宁可不画标注，也不能把标签盖在用户的画线上——损坏的 fontSize 不得遮蔽画线）。
        return nil
    }
}

// labelContent：决定「画不画标注 + 画什么文字 + 什么色 + 哪种对齐」。全部决策在此 host 可测纯函数里，
// UIKit dispatch 层只机械绘制（codex plan-R8：决策逻辑不能只活在 #if canImport(UIKit) 的绘制块里）。
public struct DrawingLabelContent: Equatable {
    public let text: String
    public let colorToken: DrawingColorToken
    public let mode: LabelMode          // 只会是 .left / .right（对齐用；.show 归 .left）
}
extension DrawingLabelLayout {
    // lineVisible = 该线是否有可见几何（HorizontalLineTool.lineXRange != nil）——segment / 超界射线为 false。
    public static func labelContent(for drawing: DrawingObject, lineVisible: Bool) -> DrawingLabelContent? {
        guard drawing.toolType == .horizontal else { return nil }   // 本期只水平线接线
        guard lineVisible else { return nil }                       // 线不可见 → 标注也不画（fail-closed 一致）
        let mode: LabelMode
        switch drawing.labelMode {
        case .hidden:       return nil
        case .show, .left:  mode = .left
        case .right:        mode = .right
        }
        let text = String(format: "%.2f", drawing.anchors.first?.price ?? 0)
        return DrawingLabelContent(text: text, colorToken: drawing.textColorToken, mode: mode)
    }
}

// MARK: - P2b 竖线底部标注排版（周期线 / 斐波那契，host 可测纯函数）

public struct VerticalLineLabelItem: Equatable, Sendable {
    public let lineX: CGFloat
    public let text: String

    public init(lineX: CGFloat, text: String) {
        self.lineX = lineX
        self.text = text
    }
}

public struct PlacedVerticalLabel: Equatable, Sendable {
    public let text: String
    public let rect: CGRect

    public init(text: String, rect: CGRect) {
        self.text = text
        self.rect = rect
    }
}

public enum DrawingVerticalLabelLayout {
    private static let bottomInset: CGFloat = 2
    private static let sideGap: CGFloat = 3
    private static let minClearance: CGFloat = 4

    /// 贴主图最底边、默认竖线右侧；贴近右缘且不压线的前提下翻放竖线左侧，
    /// 并发放全局水平去碰撞检测（不与任何已接纳标签水平间距 < 4pt，不挪位篡改对应竖线）。
    public static func layout(items: [VerticalLineLabelItem],
                              mainChartFrame: CGRect,
                              measure: (String) -> CGSize) -> [PlacedVerticalLabel] {
        guard mainChartFrame.width > 0, mainChartFrame.height > 0, !items.isEmpty else { return [] }
        let sorted = items.sorted { $0.lineX < $1.lineX }
        var accepted: [PlacedVerticalLabel] = []

        for item in sorted {
            guard item.lineX.isFinite else { continue }
            let sz = measure(item.text)
            guard sz.width.isFinite, sz.height.isFinite,
                  sz.width > 0, sz.height > 0,
                  sz.width <= mainChartFrame.width,
                  sz.height + bottomInset <= mainChartFrame.height else {
                continue
            }
            let y = mainChartFrame.maxY - bottomInset - sz.height
            let rightX = item.lineX + sideGap
            let x: CGFloat
            if rightX + sz.width <= mainChartFrame.maxX {
                x = rightX
            } else {
                let leftX = item.lineX - sideGap - sz.width
                guard leftX >= mainChartFrame.minX, leftX + sz.width <= mainChartFrame.maxX else {
                    continue
                }
                x = leftX
            }
            guard x >= mainChartFrame.minX else { continue }
            let candRect = CGRect(x: x, y: y, width: sz.width, height: sz.height)
            let collides = accepted.contains { existing in
                !(candRect.maxX + minClearance <= existing.rect.minX ||
                  candRect.minX >= existing.rect.maxX + minClearance)
            }
            guard !collides else { continue }
            accepted.append(PlacedVerticalLabel(text: item.text, rect: candRect))
        }
        return accepted
    }
}
