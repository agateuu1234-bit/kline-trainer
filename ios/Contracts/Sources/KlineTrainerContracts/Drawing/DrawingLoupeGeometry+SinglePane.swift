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
        let hasValidContainer = isValidPositiveSingleRect(containerBounds)
        let leading = (horizontalLeadingInset.isFinite && horizontalLeadingInset > 0) ? horizontalLeadingInset : 0
        let trailing = (horizontalTrailingInset.isFinite && horizontalTrailingInset > 0) ? horizontalTrailingInset : 0
        let barH = (topBarHeight.isFinite && topBarHeight > 0) ? topBarHeight : 0

        let baseX = containerBounds.minX + leading
        let baseY = containerBounds.minY + barH
        let availW = containerBounds.size.width - leading - trailing
        let availH = containerBounds.size.height - barH
        let hasValidSafeArea = hasValidContainer
            && baseX.isFinite && baseY.isFinite
            && availW.isFinite && availH.isFinite
            && availW > 0 && availH > 0

        if let frame = panelFrame, isValidPositiveSingleRect(frame) {
            if !hasValidContainer {
                return frame
            }
            if hasValidSafeArea {
                let safeBounds = CGRect(x: baseX, y: baseY, width: availW, height: availH)
                if safeBounds.insetBy(dx: -2, dy: -2).contains(frame) {
                    return frame
                }
            }
        }

        guard hasValidSafeArea else { return nil }
        return CGRect(x: baseX, y: baseY, width: availW, height: availH)
    }

    private static func isValidPositiveSingleRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
            && rect.size.width > 0 && rect.size.height > 0
    }

    private static func portraitSinglePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        topSafeInset: CGFloat,
        previousCorner: LoupeCorner?
    ) -> (frame: CGRect, corner: LoupeCorner) {
        guard panelFrame.size.width > horizontalInset * 2 else {
            return (.zero, .topFullWidth)
        }
        let resolvedTopInset = (topSafeInset.isFinite && topSafeInset > 0) ? topSafeInset : 24
        let topClearance = max(resolvedTopInset + 4, 28)
        let loupeWidth = panelFrame.size.width - horizontalInset * 2
        let availableVertical = panelFrame.size.height - topClearance - bottomInset
        guard availableVertical.isFinite, availableVertical > 0 else {
            return (.zero, .topFullWidth)
        }
        let loupeHeight = min(floor(panelFrame.size.height / 3.0), availableVertical)
        guard loupeWidth.isFinite, loupeHeight.isFinite, loupeWidth > 0, loupeHeight > 0 else {
            return (.zero, .topFullWidth)
        }

        let midY = panelFrame.size.height * 0.5
        let hysteresis: CGFloat = 20
        let placement = resolvedPortraitPlacement(
            fingerPointInPanel: fingerPointInPanel,
            midY: midY,
            hysteresis: hysteresis,
            previousCorner: previousCorner
        )
        let minAllowedY = panelFrame.minY + topClearance
        let maxAllowedY = panelFrame.maxY - bottomInset - loupeHeight
        let x = panelFrame.minX + horizontalInset
        let y: CGFloat
        switch placement {
        case .topFullWidth, .topLeft, .topRight:
            y = min(minAllowedY, max(panelFrame.minY, maxAllowedY))
        case .bottomFullWidth:
            y = max(minAllowedY, maxAllowedY)
        }
        guard x.isFinite, y.isFinite, (x + loupeWidth).isFinite, (y + loupeHeight).isFinite else {
            return (.zero, .topFullWidth)
        }
        return (CGRect(x: x, y: y, width: loupeWidth, height: loupeHeight), placement)
    }

    private static func landscapeSinglePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        previousCorner: LoupeCorner?
    ) -> (frame: CGRect, corner: LoupeCorner) {
        guard panelFrame.size.width > horizontalInset * 2,
              panelFrame.size.height > horizontalInset * 2 else {
            return (.zero, .topLeft)
        }
        let hysteresis: CGFloat = 20
        let fingerGap: CGFloat = 8
        let maxWidth = panelFrame.size.width - horizontalInset * 2
        let deadbandSafeMaxWidth = floor(panelFrame.size.width * 0.5 - horizontalInset - hysteresis - fingerGap)
        let oneThirdWidth = floor(panelFrame.size.width / 3.0)
        let loupeWidth = deadbandSafeMaxWidth > 0
            ? min(oneThirdWidth, min(maxWidth, deadbandSafeMaxWidth))
            : min(oneThirdWidth, maxWidth)
        let loupeHeight = panelFrame.size.height - horizontalInset * 2
        guard loupeWidth.isFinite, loupeHeight.isFinite, loupeWidth > 0, loupeHeight > 0 else {
            return (.zero, .topLeft)
        }

        let midX = panelFrame.size.width * 0.5
        let corner = resolvedSinglePaneCorner(
            fingerPointInPanel: fingerPointInPanel,
            midX: midX,
            hysteresis: hysteresis,
            previousCorner: previousCorner
        )
        let y = panelFrame.minY + horizontalInset
        let x: CGFloat
        switch corner {
        case .topLeft, .topFullWidth, .bottomFullWidth:
            x = panelFrame.minX + horizontalInset
        case .topRight:
            x = panelFrame.maxX - horizontalInset - loupeWidth
        }
        guard x.isFinite, y.isFinite, (x + loupeWidth).isFinite, (y + loupeHeight).isFinite else {
            return (.zero, .topLeft)
        }
        return (CGRect(x: x, y: y, width: loupeWidth, height: loupeHeight), corner)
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
