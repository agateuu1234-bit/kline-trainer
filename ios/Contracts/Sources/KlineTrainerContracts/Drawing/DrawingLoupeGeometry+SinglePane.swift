// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+SinglePane.swift
// 单屏模式放大镜安全角自适应定位几何。

import CoreGraphics
import Foundation

public enum LoupeCorner: Equatable, Sendable {
    case topLeft
    case topRight
}

extension DrawingLoupeLayout {
    public static func singlePaneLoupeFrame(
        panelFrame: CGRect,
        fingerPointInPanel: CGPoint?,
        topSafeInset: CGFloat = 24,
        previousCorner: LoupeCorner? = nil
    ) -> (frame: CGRect, corner: LoupeCorner) {
        guard panelFrame.minX.isFinite, panelFrame.minY.isFinite,
              panelFrame.width.isFinite, panelFrame.height.isFinite,
              panelFrame.width > horizontalInset * 2 else {
            return (.zero, .topLeft)
        }
        let resolvedTopInset = (topSafeInset.isFinite && topSafeInset > 0) ? topSafeInset : 24
        let maxWidth = panelFrame.width - horizontalInset * 2
        let hysteresis: CGFloat = 20
        let isLandscapePanel = panelFrame.width > panelFrame.height
        let loupeWidth: CGFloat
        if isLandscapePanel {
            let fingerGap: CGFloat = 8
            let deadbandSafeMaxWidth = floor(panelFrame.width * 0.5 - horizontalInset - hysteresis - fingerGap)
            let landscapeWidthCap = min(maxWidth, max(0, deadbandSafeMaxWidth))
            let landscapePreferredWidth = min(max(150, floor(panelFrame.width * 0.45)), 380)
            loupeWidth = landscapeWidthCap > 0
                ? min(landscapePreferredWidth, landscapeWidthCap)
                : min(landscapePreferredWidth, maxWidth)
        } else {
            loupeWidth = min(max(150, floor(panelFrame.width * 0.46)), maxWidth)
        }
        let availableVertical = panelFrame.height - max(resolvedTopInset + 4, 28) - bottomInset
        let loupeHeight = isLandscapePanel
            ? min(max(220, floor(panelFrame.height * 0.78)), min(340, max(0, availableVertical)))
            : min(max(110, floor(panelFrame.height * 0.30)), max(0, availableVertical))
        guard loupeWidth.isFinite, loupeHeight.isFinite, loupeWidth > 0, loupeHeight > 0 else {
            return (.zero, .topLeft)
        }

        let midX = panelFrame.width * 0.5
        let corner = resolvedSinglePaneCorner(
            fingerPointInPanel: fingerPointInPanel,
            midX: midX,
            hysteresis: hysteresis,
            previousCorner: previousCorner
        )

        let minAllowedY = panelFrame.minY + max(resolvedTopInset + 4, 28)
        let maxAllowedY = panelFrame.maxY - bottomInset - loupeHeight
        let y = min(minAllowedY, max(panelFrame.minY, maxAllowedY))
        let x: CGFloat
        switch corner {
        case .topLeft:
            x = panelFrame.minX + horizontalInset
        case .topRight:
            x = panelFrame.maxX - horizontalInset - loupeWidth
        }
        return (CGRect(x: x, y: y, width: loupeWidth, height: loupeHeight), corner)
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
        case nil:
            return (finger.x < midX) ? .topRight : .topLeft
        case .topRight:
            return (finger.x > midX + hysteresis) ? .topLeft : .topRight
        case .topLeft:
            return (finger.x < midX - hysteresis) ? .topRight : .topLeft
        }
    }
}
