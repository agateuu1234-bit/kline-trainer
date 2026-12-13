// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+SinglePane.swift
// 单屏模式放大镜安全角自适应定位几何（iPhone 与 iPad/桌面端统一）。

import CoreGraphics
import Foundation

public enum LoupeCorner: Equatable, Sendable {
    case topLeft
    case topRight
    case topFullWidth
    case bottomFullWidth
}

extension DrawingLoupeLayout {
    /// 单周期放大镜定位几何（iPhone 与 iPad/桌面端统一）：
    /// - 竖屏（`width <= height`）：占满面板全宽（左右各留 `horizontalInset = 6pt`），高度为单周期总高的 `1/3`（受顶部安全留白与 `bottomInset` 约束），按 `midY` 上下避让并带 `20pt` 滞回。
    /// - 横屏（`width > height`）：占满单周期全高（上下各留 `horizontalInset = 6pt`），宽度为面板宽的 `1/3`（兼顾中线防遮手上限），按 `midX` 左右避让并带 `20pt` 滞回。
    /// - `deviceFamily` 参数保留以维持公有 API 源码兼容。
    public static func singlePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        topSafeInset: CGFloat = 24,
        previousCorner: LoupeCorner? = nil,
        deviceFamily _: AppDeviceFamily = .phone
    ) -> (frame: CGRect, corner: LoupeCorner) {
        guard isValidPositiveSingleRect(panelFrame) else {
            return (.zero, .topFullWidth)
        }
        if panelFrame.size.width > panelFrame.size.height {
            return landscapeSinglePaneLoupeFrame(
                panelFrame: panelFrame,
                fingerPointInPanel: fingerPointInPanel,
                previousCorner: previousCorner
            )
        }
        return portraitSinglePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: fingerPointInPanel,
            topSafeInset: topSafeInset,
            previousCorner: previousCorner
        )
    }

    /// 校验 SwiftUI 上报的单屏面板几何是否与当前容器安全区及单屏周期条高度一致；
    /// 若在 180°/90° 旋转瞬间残留旧测量值、越过安全区或缺失测量值，按 `containerBounds` 与安全区确定性重建单屏有效区域。
    public static func resolvedSinglePanelFrame(
        panelFrame: CGRect?,
        containerBounds: CGRect,
        horizontalLeadingInset: CGFloat = 0,
        horizontalTrailingInset: CGFloat = 0,
        topBarHeight: CGFloat = 0
    ) -> CGRect? {
        let validPanel = panelFrame.flatMap { isValidPositiveSingleRect($0) ? $0 : nil }
        guard let safeBounds = resolvedSafeBounds(
            containerBounds: containerBounds,
            leading: positiveFiniteValue(horizontalLeadingInset),
            trailing: positiveFiniteValue(horizontalTrailingInset),
            barHeight: positiveFiniteValue(topBarHeight)
        ) else {
            return isValidPositiveSingleRect(containerBounds) ? nil : validPanel
        }
        if let validPanel, safeBounds.insetBy(dx: -2, dy: -2).contains(validPanel) {
            return validPanel
        }
        return safeBounds
    }

    private static func positiveFiniteValue(_ value: CGFloat, fallback: CGFloat = 0) -> CGFloat {
        (value.isFinite && value > 0) ? value : fallback
    }

    private static func resolvedSafeBounds(
        containerBounds: CGRect,
        leading: CGFloat,
        trailing: CGFloat,
        barHeight: CGFloat
    ) -> CGRect? {
        guard isValidPositiveSingleRect(containerBounds) else { return nil }
        let safeRect = CGRect(
            x: containerBounds.minX + leading,
            y: containerBounds.minY + barHeight,
            width: containerBounds.size.width - leading - trailing,
            height: containerBounds.size.height - barHeight
        )
        return isValidPositiveSingleRect(safeRect) ? safeRect : nil
    }

    private static func validatedLoupeRect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect? {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        guard isValidPositiveSingleRect(rect), (x + width).isFinite, (y + height).isFinite else {
            return nil
        }
        return rect
    }

    private static func isValidPositiveSingleRect(_ rect: CGRect) -> Bool {
        let coords = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
        return !rect.isNull
            && coords.allSatisfy(\.isFinite)
            && rect.size.width > 0
            && rect.size.height > 0
    }

    private static func portraitSinglePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        topSafeInset: CGFloat,
        previousCorner: LoupeCorner?
    ) -> (frame: CGRect, corner: LoupeCorner) {
        let topClearance = max(positiveFiniteValue(topSafeInset, fallback: 24) + 4, 28)
        let loupeWidth = panelFrame.size.width - horizontalInset * 2
        let availableVertical = panelFrame.size.height - topClearance - bottomInset
        let loupeHeight = min(floor(panelFrame.size.height / 3.0), availableVertical)
        guard loupeWidth > 0, availableVertical > 0, loupeHeight > 0 else {
            return (.zero, .topFullWidth)
        }
        let placement = resolvedPortraitPlacement(
            fingerPointInPanel: fingerPointInPanel,
            midY: panelFrame.size.height * 0.5,
            hysteresis: 20,
            previousCorner: previousCorner
        )
        let minAllowedY = panelFrame.minY + topClearance
        let maxAllowedY = panelFrame.maxY - bottomInset - loupeHeight
        let y = placement == .bottomFullWidth
            ? max(minAllowedY, maxAllowedY)
            : min(minAllowedY, max(panelFrame.minY, maxAllowedY))
        guard let rect = validatedLoupeRect(
            x: panelFrame.minX + horizontalInset,
            y: y,
            width: loupeWidth,
            height: loupeHeight
        ) else {
            return (.zero, .topFullWidth)
        }
        return (rect, placement)
    }

    private static func landscapeSinglePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        previousCorner: LoupeCorner?
    ) -> (frame: CGRect, corner: LoupeCorner) {
        let hysteresis: CGFloat = 20
        let maxWidth = panelFrame.size.width - horizontalInset * 2
        let loupeHeight = panelFrame.size.height - horizontalInset * 2
        guard maxWidth > 0, loupeHeight > 0 else {
            return (.zero, .topLeft)
        }
        let deadbandSafeMaxWidth = floor(panelFrame.size.width * 0.5 - horizontalInset - hysteresis - 8)
        let oneThirdWidth = floor(panelFrame.size.width / 3.0)
        let loupeWidth = min(
            oneThirdWidth,
            deadbandSafeMaxWidth > 0 ? min(maxWidth, deadbandSafeMaxWidth) : maxWidth
        )
        let corner = resolvedSinglePaneCorner(
            fingerPointInPanel: fingerPointInPanel,
            midX: panelFrame.size.width * 0.5,
            hysteresis: hysteresis,
            previousCorner: previousCorner
        )
        let x = corner == .topRight
            ? panelFrame.maxX - horizontalInset - loupeWidth
            : panelFrame.minX + horizontalInset
        guard let rect = validatedLoupeRect(
            x: x,
            y: panelFrame.minY + horizontalInset,
            width: loupeWidth,
            height: loupeHeight
        ) else {
            return (.zero, .topLeft)
        }
        return (rect, corner)
    }

    private static func resolvedPortraitPlacement(
        fingerPointInPanel: CGPoint?,
        midY: CGFloat,
        hysteresis: CGFloat,
        previousCorner: LoupeCorner?
    ) -> LoupeCorner {
        guard let finger = fingerPointInPanel, finger.x.isFinite, finger.y.isFinite else {
            return .topFullWidth
        }
        switch previousCorner {
        case .bottomFullWidth:
            return (finger.y > midY + hysteresis) ? .topFullWidth : .bottomFullWidth
        case .topFullWidth:
            return (finger.y < midY - hysteresis) ? .bottomFullWidth : .topFullWidth
        case nil, .topLeft, .topRight:
            return (finger.y < midY) ? .bottomFullWidth : .topFullWidth
        }
    }

    private static func resolvedSinglePaneCorner(
        fingerPointInPanel: CGPoint?,
        midX: CGFloat,
        hysteresis: CGFloat,
        previousCorner: LoupeCorner?
    ) -> LoupeCorner {
        guard let finger = fingerPointInPanel, finger.x.isFinite, finger.y.isFinite else {
            return .topLeft
        }
        switch previousCorner {
        case nil, .topFullWidth, .bottomFullWidth:
            return (finger.x < midX) ? .topRight : .topLeft
        case .topRight:
            return (finger.x > midX + hysteresis) ? .topLeft : .topRight
        case .topLeft:
            return (finger.x < midX - hysteresis) ? .topRight : .topLeft
        }
    }
}
