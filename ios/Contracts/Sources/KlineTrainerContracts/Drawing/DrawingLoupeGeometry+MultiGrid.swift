// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+MultiGrid.swift
// 多宫格模式放大镜智能避让定位几何（横屏按列数、竖屏按行数且不随左右手）。

import CoreGraphics
import Foundation

extension DrawingLoupeLayout {
    /// 计算多宫格（`1×1`..`3×3`）下画线吸附放大镜在容器坐标系中的目标矩形：
    /// - 横屏（`containerOrientation == .landscape`）按 `template.columns` 决定：
    ///   - 1 列：沿用横屏单屏 `1/3` 宽、全高避让规则；
    ///   - 2 列：占对侧 `1/2` 宽、全高（左列画→右半屏，右列画→左半屏）；
    ///   - 3 列：占 `1/3` 宽、全高（左/右列画→中间列；中间列画→右手在最左列、左手在最右列）。
    /// - 竖屏（`containerOrientation == .portrait`）按 `template.rows` 决定（不跟随左右手）：
    ///   - 1 行：沿用竖屏单屏 `1/3` 高、全宽避让规则；
    ///   - 2 行：占对侧 `1/2` 高、全宽（上行画→下半屏，下行画→上半屏）；
    ///   - 3 行：占 `1/3` 高、全宽（下行画→中间行，中行画→最上面一行，上行画→中间行）。
    public static func multiGridLoupeFrame(
        template: MultiGridTemplate,
        sourcePanel: PanelId,
        containerBounds: CGRect,
        containerOrientation: MultiGridOrientation? = nil,
        handedness: LandscapeHandedness = .rightHanded,
        fingerPointInPanel: CGPoint? = nil,
        previousCorner: LoupeCorner? = nil,
        topSafeInset: CGFloat = 24,
        horizontalLeadingInset: CGFloat = 0,
        horizontalTrailingInset: CGFloat = 0
    ) -> CGRect? {
        multiGridLoupeResolution(
            template: template,
            sourcePanel: sourcePanel,
            containerBounds: containerBounds,
            containerOrientation: containerOrientation,
            handedness: handedness,
            fingerPointInPanel: fingerPointInPanel,
            previousCorner: previousCorner,
            topSafeInset: topSafeInset,
            horizontalLeadingInset: horizontalLeadingInset,
            horizontalTrailingInset: horizontalTrailingInset
        )?.frame
    }

    static func multiGridLoupeResolution(
        template: MultiGridTemplate,
        sourcePanel: PanelId,
        containerBounds: CGRect,
        containerOrientation: MultiGridOrientation? = nil,
        handedness: LandscapeHandedness = .rightHanded,
        fingerPointInPanel: CGPoint? = nil,
        previousCorner: LoupeCorner? = nil,
        topSafeInset: CGFloat = 24,
        horizontalLeadingInset: CGFloat = 0,
        horizontalTrailingInset: CGFloat = 0
    ) -> (frame: CGRect, corner: LoupeCorner?)? {
        guard isValidPositiveSingleRect(containerBounds),
              containerBounds.maxX.isFinite, containerBounds.maxY.isFinite,
              let slotIndex = template.panelIds.firstIndex(of: sourcePanel) else {
            return nil
        }

        let leading = positiveFiniteValue(horizontalLeadingInset)
        let trailing = positiveFiniteValue(horizontalTrailingInset)
        let safeRect = CGRect(
            x: containerBounds.minX + leading,
            y: containerBounds.minY,
            width: containerBounds.size.width - leading - trailing,
            height: containerBounds.size.height
        )
        guard isValidPositiveSingleRect(safeRect),
              safeRect.maxX.isFinite, safeRect.maxY.isFinite,
              safeRect.size.width > horizontalInset * 2,
              safeRect.size.height > horizontalInset * 2 else {
            return nil
        }

        let resolvedOrientation = containerOrientation
            ?? (safeRect.size.width > safeRect.size.height ? .landscape : .portrait)
        let column = slotIndex % template.columns
        let row = slotIndex / template.columns

        switch resolvedOrientation {
        case .landscape:
            return landscapeMultiGridLoupeFrame(
                columns: template.columns,
                sourceColumn: column,
                safeRect: safeRect,
                handedness: handedness,
                fingerPointInPanel: fingerPointInPanel,
                previousCorner: previousCorner
            )
        case .portrait:
            return portraitMultiGridLoupeFrame(
                rows: template.rows,
                sourceRow: row,
                safeRect: safeRect,
                fingerPointInPanel: fingerPointInPanel,
                previousCorner: previousCorner,
                topSafeInset: topSafeInset
            )
        }
    }

    private static func landscapeMultiGridLoupeFrame(
        columns: Int,
        sourceColumn: Int,
        safeRect: CGRect,
        handedness: LandscapeHandedness,
        fingerPointInPanel: CGPoint?,
        previousCorner: LoupeCorner?
    ) -> (frame: CGRect, corner: LoupeCorner?)? {
        switch columns {
        case 1:
            let hysteresis: CGFloat = 20
            let maxWidth = safeRect.size.width - horizontalInset * 2
            let loupeHeight = safeRect.size.height - horizontalInset * 2
            guard maxWidth > 0, loupeHeight > 0 else { return nil }
            let deadbandSafeMaxWidth = floor(safeRect.size.width * 0.5 - horizontalInset - hysteresis - 8)
            let oneThirdWidth = floor(safeRect.size.width / 3.0)
            let loupeWidth = min(
                oneThirdWidth,
                deadbandSafeMaxWidth > 0 ? min(maxWidth, deadbandSafeMaxWidth) : maxWidth
            )
            guard loupeWidth > 0 else { return nil }
            let corner = resolvedSinglePaneCorner(
                fingerPointInPanel: fingerPointInPanel,
                midX: safeRect.size.width * 0.5,
                hysteresis: hysteresis,
                previousCorner: previousCorner
            )
            let x = corner == .topRight
                ? safeRect.maxX - horizontalInset - loupeWidth
                : safeRect.minX + horizontalInset
            let rect = CGRect(
                x: x,
                y: safeRect.minY + horizontalInset,
                width: loupeWidth,
                height: loupeHeight
            )
            return isValidPositiveSingleRect(rect) ? (rect, corner) : nil

        case 2:
            let targetColumn = (sourceColumn == 0) ? 1 : 0
            guard let rect = bandLoupeRect(
                safeRect: safeRect,
                index: targetColumn,
                count: 2,
                alongColumns: true
            ) else { return nil }
            return (rect, nil)

        default:
            let targetColumn: Int
            switch sourceColumn {
            case 0, 2:
                targetColumn = 1
            default:
                targetColumn = (handedness == .rightHanded) ? 0 : 2
            }
            guard let rect = bandLoupeRect(
                safeRect: safeRect,
                index: targetColumn,
                count: 3,
                alongColumns: true
            ) else { return nil }
            return (rect, nil)
        }
    }

    private static func portraitMultiGridLoupeFrame(
        rows: Int,
        sourceRow: Int,
        safeRect: CGRect,
        fingerPointInPanel: CGPoint?,
        previousCorner: LoupeCorner?,
        topSafeInset: CGFloat
    ) -> (frame: CGRect, corner: LoupeCorner?)? {
        switch rows {
        case 1:
            let topClearance = max(positiveFiniteValue(topSafeInset, fallback: 24) + 4, 28)
            let loupeWidth = safeRect.size.width - horizontalInset * 2
            let availableVertical = safeRect.size.height - topClearance - bottomInset
            let loupeHeight = min(floor(safeRect.size.height / 3.0), availableVertical)
            guard loupeWidth > 0, availableVertical > 0, loupeHeight > 0 else {
                return nil
            }
            let corner = resolvedPortraitPlacement(
                fingerPointInPanel: fingerPointInPanel,
                midY: safeRect.size.height * 0.5,
                hysteresis: 20,
                previousCorner: previousCorner
            )
            let minAllowedY = safeRect.minY + topClearance
            let maxAllowedY = safeRect.maxY - bottomInset - loupeHeight
            let y = corner == .bottomFullWidth
                ? max(minAllowedY, maxAllowedY)
                : min(minAllowedY, max(safeRect.minY, maxAllowedY))
            let rect = CGRect(
                x: safeRect.minX + horizontalInset,
                y: y,
                width: loupeWidth,
                height: loupeHeight
            )
            return isValidPositiveSingleRect(rect) ? (rect, corner) : nil

        case 2:
            let targetRow = (sourceRow == 0) ? 1 : 0
            guard let rect = bandLoupeRect(
                safeRect: safeRect,
                index: targetRow,
                count: 2,
                alongColumns: false
            ) else { return nil }
            return (rect, nil)

        default:
            let targetRow: Int
            switch sourceRow {
            case 2:
                targetRow = 1
            case 1:
                targetRow = 0
            default:
                targetRow = 1
            }
            guard let rect = bandLoupeRect(
                safeRect: safeRect,
                index: targetRow,
                count: 3,
                alongColumns: false
            ) else { return nil }
            return (rect, nil)
        }
    }

    private static func bandLoupeRect(
        safeRect: CGRect,
        index: Int,
        count: Int,
        alongColumns: Bool
    ) -> CGRect? {
        guard count > 0, index >= 0, index < count else { return nil }
        let band: CGRect
        if alongColumns {
            let bandWidth = safeRect.size.width / CGFloat(count)
            band = CGRect(
                x: safeRect.minX + CGFloat(index) * bandWidth,
                y: safeRect.minY,
                width: bandWidth,
                height: safeRect.size.height
            )
        } else {
            let bandHeight = safeRect.size.height / CGFloat(count)
            band = CGRect(
                x: safeRect.minX,
                y: safeRect.minY + CGFloat(index) * bandHeight,
                width: safeRect.size.width,
                height: bandHeight
            )
        }
        let insetRect = band.insetBy(dx: horizontalInset, dy: horizontalInset)
        return isValidPositiveSingleRect(insetRect) ? insetRect : nil
    }
}
