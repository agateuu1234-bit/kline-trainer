import CoreGraphics
import Foundation

/// Logical orientation key used for independent iPad multi-grid layout persistence.
public enum MultiGridOrientation: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case portrait
    case landscape
}

/// Strictly bounded set of 7 supported iPad multi-grid layout templates (`1×1` through `3×3`).
/// `2×4` and `3×4` are intentionally omitted and never supported.
public enum MultiGridTemplate: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case grid1x1 = "1x1"
    case grid1x2 = "1x2"
    case grid2x1 = "2x1"
    case grid2x2 = "2x2"
    case grid2x3 = "2x3"
    case grid3x2 = "3x2"
    case grid3x3 = "3x3"

    public var rows: Int {
        switch self {
        case .grid1x1, .grid1x2: return 1
        case .grid2x1, .grid2x2, .grid2x3: return 2
        case .grid3x2, .grid3x3: return 3
        }
    }

    public var columns: Int {
        switch self {
        case .grid1x1, .grid2x1: return 1
        case .grid1x2, .grid2x2, .grid3x2: return 2
        case .grid2x3, .grid3x3: return 3
        }
    }

    public var cellCount: Int {
        rows * columns
    }

    public var panelIds: [PanelId] {
        Array(PanelId.allSlots.prefix(cellCount))
    }

    public var displayTitle: String {
        "\(rows)×\(columns)"
    }

    /// Graceful fallback when available/enabled periods `count < rows * cols`.
    /// Picks the largest compatible template with `cellCount <= count`, preferring matching aspect
    /// when `self` is non-square and falling back to `orientation` aspect on square templates.
    public func fallback(
        forAvailablePeriodCount count: Int,
        orientation: MultiGridOrientation
    ) -> MultiGridTemplate {
        guard count > 1 else { return .grid1x1 }
        if cellCount <= count {
            return self
        }
        let prefersWide: Bool
        if columns != rows {
            prefersWide = columns > rows
        } else {
            prefersWide = (orientation == .landscape)
        }
        let candidates = Self.allCases.filter { $0.cellCount <= count }
        return candidates.max { lhs, rhs in
            if lhs.cellCount != rhs.cellCount {
                return lhs.cellCount < rhs.cellCount
            }
            return lhs.aspectMatchScore(prefersWide: prefersWide)
                < rhs.aspectMatchScore(prefersWide: prefersWide)
        } ?? .grid1x1
    }

    /// Clamps grid columns for Split View / medium iPad windows while keeping as many cells as fit.
    public func clampedForMaxColumns(
        _ maxColumns: Int,
        orientation: MultiGridOrientation
    ) -> MultiGridTemplate {
        let clampedCap = max(1, maxColumns)
        if columns <= clampedCap {
            return self
        }
        let prefersWide = (orientation == .landscape)
        let candidates = Self.allCases.filter {
            $0.columns <= clampedCap && $0.cellCount <= self.cellCount
        }
        return candidates.max { lhs, rhs in
            if lhs.cellCount != rhs.cellCount {
                return lhs.cellCount < rhs.cellCount
            }
            return lhs.aspectMatchScore(prefersWide: prefersWide)
                < rhs.aspectMatchScore(prefersWide: prefersWide)
        } ?? .grid1x1
    }

    private func aspectMatchScore(prefersWide: Bool) -> Int {
        if prefersWide {
            if columns > rows { return 2 }
            if columns == rows { return 1 }
            return 0
        } else {
            if rows > columns { return 2 }
            if columns == rows { return 1 }
            return 0
        }
    }
}

/// Independent iPad portrait/landscape multi-grid template preference.
/// `nil` inherits the legacy `PeriodPaneConfig.defaultPaneMode` single/dual configuration losslessly.
public struct MultiGridLayoutConfig: Codable, Equatable, Hashable, Sendable {
    public var portraitTemplate: MultiGridTemplate?
    public var landscapeTemplate: MultiGridTemplate?

    public init(
        portraitTemplate: MultiGridTemplate? = nil,
        landscapeTemplate: MultiGridTemplate? = nil
    ) {
        self.portraitTemplate = portraitTemplate
        self.landscapeTemplate = landscapeTemplate
    }

    public static let `default` = MultiGridLayoutConfig(
        portraitTemplate: nil,
        landscapeTemplate: nil
    )

    private enum CodingKeys: String, CodingKey {
        case portraitTemplate
        case landscapeTemplate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPortrait = try container.decodeIfPresent(String.self, forKey: .portraitTemplate)
        let rawLandscape = try container.decodeIfPresent(String.self, forKey: .landscapeTemplate)
        self.portraitTemplate = rawPortrait.flatMap(MultiGridTemplate.init(rawValue:))
        self.landscapeTemplate = rawLandscape.flatMap(MultiGridTemplate.init(rawValue:))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(portraitTemplate?.rawValue, forKey: .portraitTemplate)
        try container.encodeIfPresent(landscapeTemplate?.rawValue, forKey: .landscapeTemplate)
    }

    public func template(for orientation: MultiGridOrientation) -> MultiGridTemplate? {
        switch orientation {
        case .portrait: return portraitTemplate
        case .landscape: return landscapeTemplate
        }
    }

    public mutating func setTemplate(
        _ template: MultiGridTemplate?,
        for orientation: MultiGridOrientation
    ) {
        switch orientation {
        case .portrait: portraitTemplate = template
        case .landscape: landscapeTemplate = template
        }
    }

    public func resolvedDesiredTemplate(
        for orientation: MultiGridOrientation,
        fallbackPaneMode: DefaultPaneMode
    ) -> MultiGridTemplate {
        if let explicit = template(for: orientation) {
            return explicit
        }
        switch fallbackPaneMode {
        case .single:
            return .grid1x1
        case .dual:
            return orientation == .landscape ? .grid1x2 : .grid2x1
        }
    }

    public func encodeJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeTolerant(from jsonString: String?) -> MultiGridLayoutConfig {
        guard let jsonString,
              let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MultiGridLayoutConfig.self, from: data) else {
            return .default
        }
        return decoded
    }
}

/// Sync-key inputs triggering automatic iPad multi-grid layout resolution in `TrainingView`.
/// Intentionally excludes `periodStateRevision` so manual `.dual <-> .single` toggles stay preserved.
public struct PadGridLayoutSyncKey: Equatable, Sendable {
    public let orientation: MultiGridOrientation
    public let desiredTemplate: MultiGridTemplate
    public let isCompactHorizontalSizeClass: Bool
    public let maxAllowedColumns: Int?
    public let availableOrder: [Period]

    public init(
        orientation: MultiGridOrientation, desiredTemplate: MultiGridTemplate,
        isCompactHorizontalSizeClass: Bool, maxAllowedColumns: Int?, availableOrder: [Period]
    ) {
        self.orientation = orientation
        self.desiredTemplate = desiredTemplate
        self.isCompactHorizontalSizeClass = isCompactHorizontalSizeClass
        self.maxAllowedColumns = maxAllowedColumns
        self.availableOrder = availableOrder
    }
}

/// Deterministic layout resolution result consumed by `TrainingEngine.applyPadGridLayout(_:)` and previews.
public struct ResolvedPadGridLayout: Equatable, Sendable {
    public let desiredTemplate: MultiGridTemplate
    public let effectiveTemplate: MultiGridTemplate
    public let effectivePaneMode: PaneDisplayMode
    public let usesMultiGrid: Bool
    public let degradedForSplitView: Bool
    public let assignedPeriods: [Period]
    public let resolvedWindowStartIndex: Int
    public let anchorPeriod: Period?

    public init(
        desiredTemplate: MultiGridTemplate, effectiveTemplate: MultiGridTemplate,
        effectivePaneMode: PaneDisplayMode, usesMultiGrid: Bool, degradedForSplitView: Bool,
        assignedPeriods: [Period], resolvedWindowStartIndex: Int, anchorPeriod: Period?
    ) {
        self.desiredTemplate = desiredTemplate
        self.effectiveTemplate = effectiveTemplate
        self.effectivePaneMode = effectivePaneMode
        self.usesMultiGrid = usesMultiGrid
        self.degradedForSplitView = degradedForSplitView
        self.assignedPeriods = assignedPeriods
        self.resolvedWindowStartIndex = resolvedWindowStartIndex
        self.anchorPeriod = anchorPeriod
    }
}

/// Host-testable decision gate controlling whether `TrainingView` commits a resolved layout.
public enum PadGridSyncDecision {
    public static func shouldApplyResolvedLayout(
        resolved: ResolvedPadGridLayout,
        currentPaneMode: PaneDisplayMode,
        lastSyncKey: PadGridLayoutSyncKey?,
        currentSyncKey: PadGridLayoutSyncKey,
        isExplicitTrigger: Bool,
        config: MultiGridLayoutConfig? = nil,
        isTemporarilyZoomedFromMultiGrid: Bool = false
    ) -> Bool {
        if isExplicitTrigger {
            return true
        }
        if isTemporarilyZoomedFromMultiGrid {
            return lastSyncKey != currentSyncKey
        }
        if let config,
           config.template(for: currentSyncKey.orientation) == nil,
           !currentPaneMode.isMultiGrid {
            guard let previousKey = lastSyncKey else {
                return false
            }
            if previousKey.orientation != currentSyncKey.orientation {
                return config.template(for: previousKey.orientation) != nil
            }
            return previousKey.desiredTemplate != currentSyncKey.desiredTemplate
        }
        if lastSyncKey != currentSyncKey {
            return true
        }
        if resolved.usesMultiGrid && currentPaneMode != resolved.effectivePaneMode {
            return true
        }
        return false
    }

    public static func isExplicitSingleCell(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        config: MultiGridLayoutConfig
    ) -> Bool {
        guard deviceFamily == .padOrDesktop,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return false
        }
        let orientation = MultiGridLayoutResolver.orientation(for: containerSize)
        return config.template(for: orientation) == .grid1x1
    }
}

/// Deterministic multi-grid resolver implementing Spec §2.3 Rules A/B/C and window slicing.
public enum MultiGridLayoutResolver {

    public static func orientation(for containerSize: CGSize) -> MultiGridOrientation {
        guard containerSize.width.isFinite, containerSize.height.isFinite else {
            return .portrait
        }
        return containerSize.width >= containerSize.height ? .landscape : .portrait
    }

    public static func makeSyncKey(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        isCompactHorizontalSizeClass: Bool,
        config: MultiGridLayoutConfig,
        availableOrder: [Period],
        fallbackPaneMode: DefaultPaneMode
    ) -> PadGridLayoutSyncKey {
        let orient = orientation(for: containerSize)
        let desired = config.resolvedDesiredTemplate(for: orient, fallbackPaneMode: fallbackPaneMode)
        let maxCols = MultiGridAdaptivePolicy.maxAllowedColumns(
            deviceFamily: deviceFamily,
            containerSize: containerSize,
            isCompactHorizontalSizeClass: isCompactHorizontalSizeClass
        )
        return PadGridLayoutSyncKey(
            orientation: orient,
            desiredTemplate: desired,
            isCompactHorizontalSizeClass: isCompactHorizontalSizeClass,
            maxAllowedColumns: maxCols,
            availableOrder: availableOrder
        )
    }

    public static func resolve(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        isCompactHorizontalSizeClass: Bool,
        config: MultiGridLayoutConfig,
        availableOrder: [Period],
        fallbackPaneMode: DefaultPaneMode,
        anchorPeriod: Period? = nil,
        preferredWindowStart: Int = 0
    ) -> ResolvedPadGridLayout {
        let orient = orientation(for: containerSize)
        if deviceFamily == .phone {
            return resolveForPhone(
                orientation: orient,
                availableOrder: availableOrder,
                fallbackPaneMode: fallbackPaneMode,
                anchorPeriod: anchorPeriod,
                preferredWindowStart: preferredWindowStart
            )
        }

        let desiredTemplate = config.resolvedDesiredTemplate(
            for: orient,
            fallbackPaneMode: fallbackPaneMode
        )
        let selection = resolvePadTemplateSelection(
            deviceFamily: deviceFamily,
            containerSize: containerSize,
            isCompactHorizontalSizeClass: isCompactHorizontalSizeClass,
            orientation: orient,
            desiredTemplate: desiredTemplate,
            availableCount: availableOrder.count
        )
        let slice = slicePeriods(
            availableOrder: availableOrder,
            cellCount: selection.effectiveTemplate.cellCount,
            anchorPeriod: anchorPeriod,
            preferredWindowStart: preferredWindowStart
        )
        return ResolvedPadGridLayout(
            desiredTemplate: desiredTemplate,
            effectiveTemplate: selection.effectiveTemplate,
            effectivePaneMode: selection.effectivePaneMode,
            usesMultiGrid: selection.usesMultiGrid,
            degradedForSplitView: selection.degradedForSplitView,
            assignedPeriods: slice.periods,
            resolvedWindowStartIndex: slice.startIndex,
            anchorPeriod: anchorPeriod
        )
    }

    private static func resolveForPhone(
        orientation orient: MultiGridOrientation,
        availableOrder: [Period],
        fallbackPaneMode: DefaultPaneMode,
        anchorPeriod: Period?,
        preferredWindowStart: Int
    ) -> ResolvedPadGridLayout {
        let desired: MultiGridTemplate = (fallbackPaneMode == .single)
            ? .grid1x1
            : (orient == .landscape ? .grid1x2 : .grid2x1)
        let effective: MultiGridTemplate = (availableOrder.count <= 1 || desired == .grid1x1)
            ? .grid1x1
            : desired
        let paneMode: PaneDisplayMode = (effective == .grid1x1) ? .single(.upper) : .dual
        let slice = slicePeriods(
            availableOrder: availableOrder,
            cellCount: effective.cellCount,
            anchorPeriod: anchorPeriod,
            preferredWindowStart: preferredWindowStart
        )
        return ResolvedPadGridLayout(
            desiredTemplate: desired,
            effectiveTemplate: effective,
            effectivePaneMode: paneMode,
            usesMultiGrid: false,
            degradedForSplitView: false,
            assignedPeriods: slice.periods,
            resolvedWindowStartIndex: slice.startIndex,
            anchorPeriod: anchorPeriod
        )
    }

    private struct PadTemplateSelection {
        let effectiveTemplate: MultiGridTemplate
        let effectivePaneMode: PaneDisplayMode
        let usesMultiGrid: Bool
        let degradedForSplitView: Bool
    }

    private static func resolvePadTemplateSelection(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        isCompactHorizontalSizeClass: Bool,
        orientation orient: MultiGridOrientation,
        desiredTemplate: MultiGridTemplate,
        availableCount: Int
    ) -> PadTemplateSelection {
        // Rule A: Explicit 1x1 or <=1 period stays single at EVERY window size (incl. Split View).
        if desiredTemplate == .grid1x1 || availableCount <= 1 {
            return PadTemplateSelection(
                effectiveTemplate: .grid1x1,
                effectivePaneMode: .single(.upper),
                usesMultiGrid: false,
                degradedForSplitView: false
            )
        }
        guard let maxCols = MultiGridAdaptivePolicy.maxAllowedColumns(
            deviceFamily: deviceFamily,
            containerSize: containerSize,
            isCompactHorizontalSizeClass: isCompactHorizontalSizeClass
        ) else {
            // Rule B: Narrow Split View / Slide Over window degrades to standard 2-pane.
            let twoPaneTemplate: MultiGridTemplate = (orient == .landscape) ? .grid1x2 : .grid2x1
            return PadTemplateSelection(
                effectiveTemplate: twoPaneTemplate,
                effectivePaneMode: .dual,
                usesMultiGrid: false,
                degradedForSplitView: desiredTemplate.cellCount >= 4
            )
        }
        // Rule C: Medium/Full iPad window.
        let clamped = desiredTemplate.clampedForMaxColumns(maxCols, orientation: orient)
        let fellBack = clamped.fallback(forAvailablePeriodCount: availableCount, orientation: orient)
        if fellBack == .grid1x1 {
            return PadTemplateSelection(
                effectiveTemplate: fellBack,
                effectivePaneMode: .single(.upper),
                usesMultiGrid: false,
                degradedForSplitView: false
            )
        }
        if fellBack.cellCount >= 4 {
            return PadTemplateSelection(
                effectiveTemplate: fellBack,
                effectivePaneMode: .multiGrid(fellBack),
                usesMultiGrid: true,
                degradedForSplitView: false
            )
        }
        let isNaturalTwoCell = (orient == .landscape && fellBack == .grid1x2)
            || (orient == .portrait && fellBack == .grid2x1)
        return PadTemplateSelection(
            effectiveTemplate: fellBack,
            effectivePaneMode: isNaturalTwoCell ? .dual : .multiGrid(fellBack),
            usesMultiGrid: false,
            degradedForSplitView: false
        )
    }

    private static func slicePeriods(
        availableOrder: [Period],
        cellCount: Int,
        anchorPeriod: Period?,
        preferredWindowStart: Int
    ) -> (startIndex: Int, periods: [Period]) {
        guard !availableOrder.isEmpty, cellCount > 0 else {
            return (0, [])
        }
        let clampedCellCount = min(cellCount, availableOrder.count)
        let maxStart = max(0, availableOrder.count - clampedCellCount)
        var start = min(max(0, preferredWindowStart), maxStart)

        if let anchorPeriod,
           let anchorIdx = availableOrder.firstIndex(of: anchorPeriod) {
            if anchorIdx < start {
                start = anchorIdx
            } else if anchorIdx >= start + clampedCellCount {
                start = min(maxStart, anchorIdx - clampedCellCount + 1)
            }
        }
        let end = min(availableOrder.count, start + clampedCellCount)
        return (start, Array(availableOrder[start..<end]))
    }
}
