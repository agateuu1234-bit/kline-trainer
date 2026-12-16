// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+MultiGrid.swift
// 多宫格模式放大镜智能避让定位几何（横屏按列数、竖屏按行数且不随左右手）。

import CoreGraphics
import Foundation

extension DrawingLoupeLayout {
    struct MultiGridLoupeRequest {
        let template: MultiGridTemplate
        let sourcePanel: PanelId
        let containerBounds: CGRect
        let containerOrientation: MultiGridOrientation?
        let handedness: LandscapeHandedness
        let fingerPointInPanel: CGPoint?
        let previousCorner: LoupeCorner?
        let topSafeInset: CGFloat
        let horizontalLeadingInset: CGFloat
        let horizontalTrailingInset: CGFloat
    }

    struct MultiGridBandLoupeResult {
        let frame: CGRect
        let corner: LoupeCorner?
    }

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
            MultiGridLoupeRequest(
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
            )
        )?.frame
    }

    static func multiGridLoupeResolution(_ request: MultiGridLoupeRequest) -> MultiGridBandLoupeResult? {
        guard isValidPositiveSingleRect(request.containerBounds),
              request.containerBounds.maxX.isFinite, request.containerBounds.maxY.isFinite,
              let slotIndex = request.template.panelIds.firstIndex(of: request.sourcePanel),
              let safeRect = validatedSafeRect(
                containerBounds: request.containerBounds,
                leadingInset: request.horizontalLeadingInset,
                trailingInset: request.horizontalTrailingInset
              ) else {
            return nil
        }

        let resolvedOrientation = request.containerOrientation
            ?? (safeRect.size.width > safeRect.size.height ? .landscape : .portrait)
        let column = slotIndex % request.template.columns
        let row = slotIndex / request.template.columns

        switch resolvedOrientation {
        case .landscape:
            return landscapeMultiGridLoupeFrame(
                columns: request.template.columns,
                sourceColumn: column,
                safeRect: safeRect,
                handedness: request.handedness,
                request: request
            )
        case .portrait:
            return portraitMultiGridLoupeFrame(
                rows: request.template.rows,
                sourceRow: row,
                safeRect: safeRect,
                request: request
            )
        }
    }

    private static func validatedSafeRect(
        containerBounds: CGRect,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) -> CGRect? {
        let leading = positiveFiniteValue(leadingInset)
        let trailing = positiveFiniteValue(trailingInset)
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
        return safeRect
    }

    private static func landscapeMultiGridLoupeFrame(
        columns: Int,
        sourceColumn: Int,
        safeRect: CGRect,
        handedness: LandscapeHandedness,
        request: MultiGridLoupeRequest
    ) -> MultiGridBandLoupeResult? {
        if columns == 1 {
            return singleColumnLandscapeLoupeFrame(safeRect: safeRect, request: request)
        }
        let count = (columns == 2) ? 2 : 3
        let targetColumn = (columns == 2)
            ? (sourceColumn == 0 ? 1 : 0)
            : threeColumnLandscapeTargetColumn(sourceColumn: sourceColumn, handedness: handedness)
        guard let rect = bandLoupeRect(
            safeRect: safeRect,
            index: targetColumn,
            count: count,
            alongColumns: true
        ) else {
            return nil
        }
        return MultiGridBandLoupeResult(frame: rect, corner: nil)
    }

    private static func threeColumnLandscapeTargetColumn(
        sourceColumn: Int,
        handedness: LandscapeHandedness
    ) -> Int {
        switch sourceColumn {
        case 0, 2:
            return 1
        default:
            return (handedness == .rightHanded) ? 0 : 2
        }
    }

    private static func singleColumnLandscapeLoupeFrame(
        safeRect: CGRect,
        request: MultiGridLoupeRequest
    ) -> MultiGridBandLoupeResult? {
        let hysteresis: CGFloat = 20
        let maxWidth = safeRect.size.width - horizontalInset * 2
        let loupeHeight = safeRect.size.height - horizontalInset * 2
        guard maxWidth > 0, loupeHeight > 0 else { return nil }
        let deadbandSafeMaxWidth = floor(safeRect.size.width * 0.5 - horizontalInset - hysteresis - 8)
        let cap = deadbandSafeMaxWidth > 0 ? min(maxWidth, deadbandSafeMaxWidth) : maxWidth
        let loupeWidth = min(floor(safeRect.size.width / 3.0), cap)
        guard loupeWidth > 0 else { return nil }
        let corner = resolvedSinglePaneCorner(
            fingerPointInPanel: request.fingerPointInPanel,
            midX: safeRect.size.width * 0.5,
            hysteresis: hysteresis,
            previousCorner: request.previousCorner
        )
        let x = (corner == .topRight)
            ? safeRect.maxX - horizontalInset - loupeWidth
            : safeRect.minX + horizontalInset
        let rect = CGRect(
            x: x,
            y: safeRect.minY + horizontalInset,
            width: loupeWidth,
            height: loupeHeight
        )
        return isValidPositiveSingleRect(rect) ? MultiGridBandLoupeResult(frame: rect, corner: corner) : nil
    }

    private static func portraitMultiGridLoupeFrame(
        rows: Int,
        sourceRow: Int,
        safeRect: CGRect,
        request: MultiGridLoupeRequest
    ) -> MultiGridBandLoupeResult? {
        if rows == 1 {
            return singleRowPortraitLoupeFrame(safeRect: safeRect, request: request)
        }
        let count = (rows == 2) ? 2 : 3
        let targetRow = (rows == 2)
            ? (sourceRow == 0 ? 1 : 0)
            : threeRowPortraitTargetRow(sourceRow: sourceRow)
        guard let rect = bandLoupeRect(
            safeRect: safeRect,
            index: targetRow,
            count: count,
            alongColumns: false
        ) else {
            return nil
        }
        return MultiGridBandLoupeResult(frame: rect, corner: nil)
    }

    private static func threeRowPortraitTargetRow(sourceRow: Int) -> Int {
        switch sourceRow {
        case 2:
            return 1
        case 1:
            return 0
        default:
            return 1
        }
    }

    private static func singleRowPortraitLoupeFrame(
        safeRect: CGRect,
        request: MultiGridLoupeRequest
    ) -> MultiGridBandLoupeResult? {
        let topClearance = max(positiveFiniteValue(request.topSafeInset, fallback: 24) + 4, 28)
        let loupeWidth = safeRect.size.width - horizontalInset * 2
        let availableVertical = safeRect.size.height - topClearance - bottomInset
        let loupeHeight = min(floor(safeRect.size.height / 3.0), availableVertical)
        guard loupeWidth > 0, availableVertical > 0, loupeHeight > 0 else {
            return nil
        }
        let corner = resolvedPortraitPlacement(
            fingerPointInPanel: request.fingerPointInPanel,
            midY: safeRect.size.height * 0.5,
            hysteresis: 20,
            previousCorner: request.previousCorner
        )
        let minAllowedY = safeRect.minY + topClearance
        let maxAllowedY = safeRect.maxY - bottomInset - loupeHeight
        let y = (corner == .bottomFullWidth)
            ? max(minAllowedY, maxAllowedY)
            : min(minAllowedY, max(safeRect.minY, maxAllowedY))
        let rect = CGRect(
            x: safeRect.minX + horizontalInset,
            y: y,
            width: loupeWidth,
            height: loupeHeight
        )
        return isValidPositiveSingleRect(rect) ? MultiGridBandLoupeResult(frame: rect, corner: corner) : nil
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
