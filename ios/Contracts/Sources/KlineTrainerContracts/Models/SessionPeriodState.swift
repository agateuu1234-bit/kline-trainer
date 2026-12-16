import Foundation

public enum PaneDisplayMode: Codable, Equatable, Hashable, Sendable {
    case dual
    case single(PanelId)
    case multiGrid(MultiGridTemplate)

    private enum CodingKeys: String, CodingKey {
        case kind
        case panel
        case template
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "dual":
            self = .dual
        case "single":
            let panel = try c.decode(PanelId.self, forKey: .panel)
            self = .single(panel)
        case "multiGrid":
            let template = try c.decode(MultiGridTemplate.self, forKey: .template)
            self = .multiGrid(template)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown PaneDisplayMode kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .dual:
            try c.encode("dual", forKey: .kind)
        case .single(let panel):
            try c.encode("single", forKey: .kind)
            try c.encode(panel, forKey: .panel)
        case .multiGrid(let template):
            try c.encode("multiGrid", forKey: .kind)
            try c.encode(template, forKey: .template)
        }
    }

    public var isMultiPanel: Bool {
        switch self {
        case .dual:
            return true
        case .single:
            return false
        case .multiGrid(let template):
            return template.cellCount >= 2
        }
    }

    public var isMultiGrid: Bool {
        if case .multiGrid = self {
            return true
        }
        return false
    }

    public var visiblePanels: [PanelId] {
        switch self {
        case .dual:
            return [.upper, .lower]
        case .single(let panel):
            return [panel]
        case .multiGrid(let template):
            return template.panelIds
        }
    }

    public var visiblePanelCount: Int {
        visiblePanels.count
    }

    public var multiGridTemplate: MultiGridTemplate? {
        switch self {
        case .multiGrid(let template):
            return template
        case .dual, .single:
            return nil
        }
    }
}

public struct SessionPeriodPaneState: Codable, Equatable, Sendable {
    public var periodOrder: [Period]
    public var paneMode: PaneDisplayMode
    public var activePanel: PanelId
    public var singlePaneReturnSide: PanelId
    public var multiGridConfig: MultiGridLayoutConfig?
    public var multiGridWindowStartIndex: Int?
    public var globalPeriodOrderBaseline: [Period]?
    public var globalMultiGridConfigBaseline: MultiGridLayoutConfig?

    public init(
        periodOrder: [Period],
        paneMode: PaneDisplayMode,
        activePanel: PanelId,
        singlePaneReturnSide: PanelId,
        multiGridConfig: MultiGridLayoutConfig? = nil,
        multiGridWindowStartIndex: Int? = nil,
        globalPeriodOrderBaseline: [Period]? = nil,
        globalMultiGridConfigBaseline: MultiGridLayoutConfig? = nil
    ) {
        self.periodOrder = periodOrder
        self.paneMode = paneMode
        self.activePanel = activePanel
        self.singlePaneReturnSide = singlePaneReturnSide
        self.multiGridConfig = multiGridConfig
        self.multiGridWindowStartIndex = multiGridWindowStartIndex
        self.globalPeriodOrderBaseline = globalPeriodOrderBaseline
        self.globalMultiGridConfigBaseline = globalMultiGridConfigBaseline
    }

    private enum CodingKeys: String, CodingKey {
        case periodOrder
        case paneMode
        case activePanel
        case singlePaneReturnSide
        case multiGridConfig
        case multiGridWindowStartIndex
        case globalPeriodOrderBaseline
        case globalMultiGridConfigBaseline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.periodOrder = try c.decode([Period].self, forKey: .periodOrder)
        self.paneMode = try c.decode(PaneDisplayMode.self, forKey: .paneMode)
        self.activePanel = try c.decode(PanelId.self, forKey: .activePanel)
        self.singlePaneReturnSide = try c.decode(PanelId.self, forKey: .singlePaneReturnSide)
        self.multiGridConfig = try c.decodeIfPresent(MultiGridLayoutConfig.self, forKey: .multiGridConfig)
        self.multiGridWindowStartIndex = try c.decodeIfPresent(Int.self, forKey: .multiGridWindowStartIndex)
        self.globalPeriodOrderBaseline = try c.decodeIfPresent([Period].self, forKey: .globalPeriodOrderBaseline)
        self.globalMultiGridConfigBaseline = try c.decodeIfPresent(
            MultiGridLayoutConfig.self,
            forKey: .globalMultiGridConfigBaseline
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(periodOrder, forKey: .periodOrder)
        try c.encode(paneMode, forKey: .paneMode)
        try c.encode(activePanel, forKey: .activePanel)
        try c.encode(singlePaneReturnSide, forKey: .singlePaneReturnSide)
        try c.encodeIfPresent(multiGridConfig, forKey: .multiGridConfig)
        try c.encodeIfPresent(multiGridWindowStartIndex, forKey: .multiGridWindowStartIndex)
        try c.encodeIfPresent(globalPeriodOrderBaseline, forKey: .globalPeriodOrderBaseline)
        try c.encodeIfPresent(globalMultiGridConfigBaseline, forKey: .globalMultiGridConfigBaseline)
    }
}

public enum SessionPeriodPlanner {

    public static func availableOrder(
        from desiredOrder: [Period],
        allCandles: [Period: [KLineCandle]]
    ) -> [Period] {
        var seen = Set<Period>()
        let filtered = desiredOrder.filter { period in
            seen.insert(period).inserted && !(allCandles[period] ?? []).isEmpty
        }
        if !filtered.isEmpty {
            return filtered
        }
        let commonFiltered = PeriodPaneConfig.commonPreset.filter { !(allCandles[$0] ?? []).isEmpty }
        if !commonFiltered.isEmpty {
            return commonFiltered
        }
        return PeriodPaneConfig.allPeriodsSmallToLarge.filter { !(allCandles[$0] ?? []).isEmpty }
    }

    public static func adjacentPairs(from order: [Period]) -> [PeriodPair] {
        PeriodPaneConfig.adjacentPairs(for: order)
    }

    public static func pairForReturningToDual(
        currentPeriod: Period,
        preferredSide: PanelId,
        order: [Period]
    ) -> (pair: PeriodPair, landedPanel: PanelId)? {
        guard order.count >= 2 else { return nil }
        guard let idx = order.firstIndex(of: currentPeriod) else {
            return (PeriodPair(upper: order[0], lower: order[1]), .upper)
        }
        if idx == 0 {
            return (PeriodPair(upper: order[0], lower: order[1]), .upper)
        }
        if idx == order.count - 1 {
            return (PeriodPair(upper: order[idx - 1], lower: order[idx]), .lower)
        }
        if preferredSide == .upper {
            return (PeriodPair(upper: order[idx], lower: order[idx + 1]), .upper)
        } else {
            return (PeriodPair(upper: order[idx - 1], lower: order[idx]), .lower)
        }
    }

    public static func adjacentNeighbor(
        to target: Period,
        in order: [Period]
    ) -> Period {
        guard order.count >= 2, let idx = order.firstIndex(of: target) else {
            return order.first ?? target
        }
        if idx + 1 < order.count {
            return order[idx + 1]
        }
        return order[idx - 1]
    }

    public static func resolveInitialSessionState(
        config: PeriodPaneConfig,
        multiGridConfig: MultiGridLayoutConfig? = nil,
        allCandles: [Period: [KLineCandle]],
        savedPending: SessionPeriodPaneState?,
        isResume: Bool = false,
        deviceFamily: AppDeviceFamily = .padOrDesktop,
        fallbackUpper: Period,
        fallbackLower: Period
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let normalizedConfig = config.normalized()
        let configAvailable = availableOrder(from: normalizedConfig.enabledOrder, allCandles: allCandles)

        guard isResume else {
            return resolveFreshSession(
                config: normalizedConfig,
                multiGridConfig: multiGridConfig,
                available: configAvailable,
                fallbackUpper: fallbackUpper,
                fallbackLower: fallbackLower
            )
        }

        if let saved = savedPending {
            return resolveSavedSessionResume(
                saved: saved,
                normalizedConfig: normalizedConfig,
                configAvailable: configAvailable,
                multiGridConfig: multiGridConfig,
                deviceFamily: deviceFamily,
                fallbackUpper: fallbackUpper,
                fallbackLower: fallbackLower,
                allCandles: allCandles
            )
        }

        return resolveLegacyV119Resume(
            configAvailable: configAvailable,
            globalEnabledOrder: normalizedConfig.enabledOrder,
            multiGridConfig: multiGridConfig,
            deviceFamily: deviceFamily,
            fallbackUpper: fallbackUpper,
            fallbackLower: fallbackLower,
            allCandles: allCandles
        )
    }

    private static func resolveSavedSessionResume(
        saved: SessionPeriodPaneState,
        normalizedConfig: PeriodPaneConfig,
        configAvailable: [Period],
        multiGridConfig: MultiGridLayoutConfig?,
        deviceFamily: AppDeviceFamily,
        fallbackUpper: Period,
        fallbackLower: Period,
        allCandles: [Period: [KLineCandle]]
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let available = availableOrder(from: saved.periodOrder, allCandles: allCandles)
        let upperValid = !(allCandles[fallbackUpper] ?? []).isEmpty ? fallbackUpper : (available.first ?? fallbackUpper)
        let lowerValid = !(allCandles[fallbackLower] ?? []).isEmpty ? fallbackLower : (available.last ?? fallbackLower)

        let globalMultiGrid = multiGridConfig ?? .default
        let globalEnabledOrder = normalizedConfig.enabledOrder
        let multiGridChangedInGlobal: Bool
        if deviceFamily == .padOrDesktop {
            if let baseGrid = saved.globalMultiGridConfigBaseline {
                multiGridChangedInGlobal = (baseGrid != globalMultiGrid)
            } else {
                multiGridChangedInGlobal = (globalMultiGrid != .default) && (saved.multiGridConfig != globalMultiGrid)
            }
        } else {
            multiGridChangedInGlobal = false
        }

        let savedSessionPeriodOrderCustomized: Bool
        if let baseOrder = saved.globalPeriodOrderBaseline {
            let baseAvailable = availableOrder(from: baseOrder, allCandles: allCandles)
            savedSessionPeriodOrderCustomized = (available != baseAvailable)
        } else {
            savedSessionPeriodOrderCustomized = false
        }

        let periodChangedInGlobal: Bool
        if let baseOrder = saved.globalPeriodOrderBaseline {
            periodChangedInGlobal = (baseOrder != globalEnabledOrder) && !savedSessionPeriodOrderCustomized
        } else {
            periodChangedInGlobal = multiGridChangedInGlobal
                || (globalEnabledOrder != PeriodPaneConfig.default.enabledOrder && configAvailable != available)
        }

        let resolvedPeriodBaseline = periodChangedInGlobal
            ? globalEnabledOrder
            : saved.globalPeriodOrderBaseline
        let resolvedMultiGridBaseline = multiGridChangedInGlobal
            ? (deviceFamily == .padOrDesktop ? globalMultiGrid : saved.globalMultiGridConfigBaseline)
            : saved.globalMultiGridConfigBaseline

        if deviceFamily == .phone,
           case .multiGrid(let savedTemplate) = saved.paneMode {
            let normalizedPhone = normalizeRestoredMultiGridForPhone(
                saved: saved,
                savedTemplate: savedTemplate,
                available: available,
                fallbackConfig: normalizedConfig,
                fallbackUpper: upperValid,
                allCandles: allCandles
            )
            if periodChangedInGlobal {
                var syncedState = normalizedPhone.state
                syncedState.globalPeriodOrderBaseline = resolvedPeriodBaseline
                return reconcileAfterOrderChange(
                    newOrder: configAvailable,
                    currentState: syncedState,
                    upper: normalizedPhone.upper,
                    lower: normalizedPhone.lower,
                    allCandles: allCandles
                )
            }
            return normalizedPhone
        }

        let targetOrder = periodChangedInGlobal ? configAvailable : available
        let targetMultiGrid: MultiGridLayoutConfig? = multiGridChangedInGlobal
            ? (globalMultiGrid == .default ? nil : globalMultiGrid)
            : saved.multiGridConfig

        if multiGridChangedInGlobal,
           globalMultiGrid == .default,
           saved.paneMode.isMultiGrid || saved.multiGridConfig != nil {
            let activeSavedPeriod: Period
            switch saved.paneMode {
            case .multiGrid(let savedTemplate):
                activeSavedPeriod = resolvedSlotPeriods(
                    template: savedTemplate,
                    availableOrder: available,
                    windowStartIndex: saved.multiGridWindowStartIndex ?? 0,
                    fallbackPeriod: upperValid
                )[saved.activePanel] ?? upperValid
            case .single(let side):
                activeSavedPeriod = (side == .lower) ? lowerValid : upperValid
            case .dual:
                activeSavedPeriod = (saved.activePanel == .upper) ? upperValid : lowerValid
            }
            let targetMode: PaneDisplayMode = (normalizedConfig.defaultPaneMode == .single || targetOrder.count < 2)
                ? .single(.upper)
                : .dual
            let targetActive: PanelId = (targetMode == .dual) ? .lower : .upper
            let revertedState = SessionPeriodPaneState(
                periodOrder: saved.periodOrder,
                paneMode: targetMode,
                activePanel: targetActive,
                singlePaneReturnSide: targetActive,
                multiGridConfig: nil,
                multiGridWindowStartIndex: nil,
                globalPeriodOrderBaseline: resolvedPeriodBaseline,
                globalMultiGridConfigBaseline: resolvedMultiGridBaseline
            )
            return reconcileAfterOrderChange(
                newOrder: targetOrder,
                currentState: revertedState,
                upper: activeSavedPeriod,
                lower: activeSavedPeriod,
                allCandles: allCandles
            )
        }

        let currentState = SessionPeriodPaneState(
            periodOrder: saved.periodOrder,
            paneMode: saved.paneMode,
            activePanel: saved.activePanel,
            singlePaneReturnSide: saved.singlePaneReturnSide,
            multiGridConfig: targetMultiGrid,
            multiGridWindowStartIndex: saved.multiGridWindowStartIndex
                ?? ((targetMultiGrid != nil && deviceFamily == .padOrDesktop) ? 0 : nil),
            globalPeriodOrderBaseline: resolvedPeriodBaseline,
            globalMultiGridConfigBaseline: resolvedMultiGridBaseline
        )
        return reconcileAfterOrderChange(
            newOrder: targetOrder,
            currentState: currentState,
            upper: upperValid,
            lower: lowerValid,
            allCandles: allCandles
        )
    }

    private static func normalizeRestoredMultiGridForPhone(
        saved: SessionPeriodPaneState,
        savedTemplate: MultiGridTemplate,
        available: [Period],
        fallbackConfig: PeriodPaneConfig,
        fallbackUpper: Period,
        allCandles: [Period: [KLineCandle]]
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let activeSavedPeriod = resolvedSlotPeriods(
            template: savedTemplate,
            availableOrder: available,
            windowStartIndex: saved.multiGridWindowStartIndex ?? 0,
            fallbackPeriod: fallbackUpper
        )[saved.activePanel] ?? fallbackUpper
        let targetMode: PaneDisplayMode = (fallbackConfig.defaultPaneMode == .single || available.count < 2)
            ? .single(.upper)
            : .dual
        let targetActive: PanelId = (targetMode == .dual) ? .lower : .upper
        let normalizedState = SessionPeriodPaneState(
            periodOrder: saved.periodOrder,
            paneMode: targetMode,
            activePanel: targetActive,
            singlePaneReturnSide: targetActive,
            multiGridConfig: saved.multiGridConfig,
            multiGridWindowStartIndex: saved.multiGridWindowStartIndex,
            globalPeriodOrderBaseline: saved.globalPeriodOrderBaseline,
            globalMultiGridConfigBaseline: saved.globalMultiGridConfigBaseline
        )
        return reconcileAfterOrderChange(
            newOrder: available,
            currentState: normalizedState,
            upper: activeSavedPeriod,
            lower: activeSavedPeriod,
            allCandles: allCandles
        )
    }

    public static func resolvedSlotPeriods(
        template: MultiGridTemplate,
        availableOrder: [Period],
        windowStartIndex: Int,
        fallbackPeriod: Period
    ) -> [PanelId: Period] {
        guard !availableOrder.isEmpty else {
            var emptyMap: [PanelId: Period] = [:]
            for panel in template.panelIds {
                emptyMap[panel] = fallbackPeriod
            }
            return emptyMap
        }
        let maxStart = max(0, availableOrder.count - template.cellCount)
        let clampedStart = min(max(0, windowStartIndex), maxStart)
        var result: [PanelId: Period] = [:]
        for (offset, panel) in template.panelIds.enumerated() {
            let idx = min(clampedStart + offset, availableOrder.count - 1)
            result[panel] = availableOrder[idx]
        }
        return result
    }

    public static func stepMultiGrid(
        template: MultiGridTemplate,
        windowStartIndex: Int,
        direction: PeriodDirection,
        order: [Period],
        allCandles: [Period: [KLineCandle]]
    ) -> (nextStartIndex: Int, periods: [Period])? {
        let cellCount = template.cellCount
        guard cellCount > 0, order.count > cellCount else { return nil }
        let delta = (direction == .toLarger) ? 1 : -1
        let maxStart = order.count - cellCount
        let nextStart = windowStartIndex + delta
        guard (0...maxStart).contains(nextStart) else { return nil }
        let slice = Array(order[nextStart..<(nextStart + cellCount)])
        guard slice.allSatisfy({ !(allCandles[$0] ?? []).isEmpty }) else { return nil }
        return (nextStart, slice)
    }

    public static func stepDual(
        currentUpper: Period,
        currentLower: Period,
        direction: PeriodDirection,
        order: [Period],
        allCandles: [Period: [KLineCandle]]
    ) -> PeriodPair? {
        guard order.count >= 2 else { return nil }
        guard let index = (0..<(order.count - 1)).first(where: {
            order[$0] == currentUpper && order[$0 + 1] == currentLower
        }) else {
            return nil
        }
        let delta = (direction == .toLarger) ? 1 : -1
        let targetIndex = index + delta
        guard targetIndex >= 0, targetIndex + 1 < order.count else {
            return nil
        }
        let nextUpper = order[targetIndex]
        let nextLower = order[targetIndex + 1]
        guard !(allCandles[nextUpper] ?? []).isEmpty,
              !(allCandles[nextLower] ?? []).isEmpty else {
            return nil
        }
        return PeriodPair(upper: nextUpper, lower: nextLower)
    }

    public static func stepSingle(
        current: Period,
        direction: PeriodDirection,
        order: [Period],
        allCandles: [Period: [KLineCandle]]
    ) -> Period? {
        guard let index = order.firstIndex(of: current) else { return nil }
        let delta = (direction == .toLarger) ? 1 : -1
        let targetIndex = index + delta
        guard order.indices.contains(targetIndex) else { return nil }
        let candidate = order[targetIndex]
        guard !(allCandles[candidate] ?? []).isEmpty else { return nil }
        return candidate
    }

    public static func reconcileAfterOrderChange(
        newOrder: [Period],
        currentState: SessionPeriodPaneState,
        upper: Period,
        lower: Period,
        allCandles: [Period: [KLineCandle]]
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let available = availableOrder(from: newOrder, allCandles: allCandles)
        guard let firstAvailable = available.first else {
            let fallbackState = SessionPeriodPaneState(
                periodOrder: newOrder,
                paneMode: currentState.paneMode,
                activePanel: currentState.activePanel,
                singlePaneReturnSide: currentState.singlePaneReturnSide,
                multiGridConfig: currentState.multiGridConfig,
                multiGridWindowStartIndex: currentState.multiGridWindowStartIndex,
                globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
            )
            return (fallbackState, upper, lower)
        }
        if available.count < 2 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                multiGridConfig: currentState.multiGridConfig,
                multiGridWindowStartIndex: currentState.multiGridWindowStartIndex != nil ? 0 : nil,
                globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
            )
            return (state, firstAvailable, firstAvailable)
        }

        switch currentState.paneMode {
        case .single(let side):
            return reconcileSinglePane(
                side: side,
                available: available,
                firstAvailable: firstAvailable,
                upper: upper,
                lower: lower,
                currentState: currentState
            )
        case .dual:
            return reconcileDualPane(
                available: available,
                firstAvailable: firstAvailable,
                upper: upper,
                lower: lower,
                currentState: currentState
            )
        case .multiGrid(let template):
            let previousAvailable = availableOrder(from: currentState.periodOrder, allCandles: allCandles)
            return reconcileMultiGridPane(
                template: template,
                available: available,
                previousAvailable: previousAvailable,
                firstAvailable: firstAvailable,
                upper: upper,
                lower: lower,
                currentState: currentState
            )
        }
    }
}

private extension SessionPeriodPlanner {
    static func resolveLegacyV119Resume(
        configAvailable: [Period],
        globalEnabledOrder: [Period],
        multiGridConfig: MultiGridLayoutConfig?,
        deviceFamily: AppDeviceFamily,
        fallbackUpper: Period,
        fallbackLower: Period,
        allCandles: [Period: [KLineCandle]]
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let targetPair = PeriodPair(upper: fallbackUpper, lower: fallbackLower)
        let commonAvailable = availableOrder(from: PeriodPaneConfig.commonPreset, allCandles: allCandles)
        let hasPadMultiGrid = (deviceFamily == .padOrDesktop) && (multiGridConfig != nil && multiGridConfig != .default)
        let order = hasPadMultiGrid
            ? configAvailable
            : (adjacentPairs(from: configAvailable).contains(targetPair) ? configAvailable : commonAvailable)

        let upperHasData = !(allCandles[fallbackUpper] ?? []).isEmpty
        let lowerHasData = !(allCandles[fallbackLower] ?? []).isEmpty
        let state = SessionPeriodPaneState(
            periodOrder: order,
            paneMode: .dual,
            activePanel: .lower,
            singlePaneReturnSide: .lower,
            multiGridConfig: hasPadMultiGrid ? multiGridConfig : nil,
            multiGridWindowStartIndex: hasPadMultiGrid ? 0 : nil,
            globalPeriodOrderBaseline: hasPadMultiGrid ? globalEnabledOrder : nil,
            globalMultiGridConfigBaseline: hasPadMultiGrid ? multiGridConfig : nil
        )
        if order.count >= 2 && upperHasData && lowerHasData {
            return (state, fallbackUpper, fallbackLower)
        }
        return reconcileAfterOrderChange(
            newOrder: order,
            currentState: state,
            upper: upperHasData ? fallbackUpper : (order.first ?? fallbackUpper),
            lower: lowerHasData ? fallbackLower : (order.last ?? fallbackLower),
            allCandles: allCandles
        )
    }

    static func reconcileSinglePane(
        side: PanelId,
        available: [Period],
        firstAvailable: Period,
        upper: Period,
        lower: Period,
        currentState: SessionPeriodPaneState
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let currentRaw = (side == .upper) ? upper : lower
        let resolvedVisible = available.contains(currentRaw) ? currentRaw : firstAvailable
        let otherRaw = (side == .upper) ? lower : upper
        let resolvedOther = available.contains(otherRaw) && otherRaw != resolvedVisible
            ? otherRaw
            : adjacentNeighbor(to: resolvedVisible, in: available)
        let resolvedUpper = (side == .upper) ? resolvedVisible : resolvedOther
        let resolvedLower = (side == .upper) ? resolvedOther : resolvedVisible
        let state = SessionPeriodPaneState(
            periodOrder: available,
            paneMode: .single(side),
            activePanel: side,
            singlePaneReturnSide: currentState.singlePaneReturnSide,
            multiGridConfig: currentState.multiGridConfig,
            multiGridWindowStartIndex: currentState.multiGridWindowStartIndex,
            globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
            globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
        )
        return (state, resolvedUpper, resolvedLower)
    }

    static func reconcileDualPane(
        available: [Period],
        firstAvailable: Period,
        upper: Period,
        lower: Period,
        currentState: SessionPeriodPaneState
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let clampedActive: PanelId = [.upper, .lower].contains(currentState.activePanel)
            ? currentState.activePanel
            : .lower
        let pairs = adjacentPairs(from: available)
        if pairs.contains(PeriodPair(upper: upper, lower: lower)) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: clampedActive,
                singlePaneReturnSide: clampedActive,
                multiGridConfig: currentState.multiGridConfig,
                multiGridWindowStartIndex: currentState.multiGridWindowStartIndex,
                globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
            )
            return (state, upper, lower)
        }
        let activeRaw = (clampedActive == .upper) ? upper : lower
        let anchorPeriod = available.contains(activeRaw) ? activeRaw : firstAvailable
        if let repaired = pairForReturningToDual(
            currentPeriod: anchorPeriod,
            preferredSide: clampedActive,
            order: available
        ) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: repaired.landedPanel,
                singlePaneReturnSide: repaired.landedPanel,
                multiGridConfig: currentState.multiGridConfig,
                multiGridWindowStartIndex: currentState.multiGridWindowStartIndex,
                globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
            )
            return (state, repaired.pair.upper, repaired.pair.lower)
        }
        let state = SessionPeriodPaneState(
            periodOrder: available,
            paneMode: .dual,
            activePanel: .lower,
            singlePaneReturnSide: .lower,
            multiGridConfig: currentState.multiGridConfig,
            multiGridWindowStartIndex: currentState.multiGridWindowStartIndex,
            globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
            globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
        )
        return (state, available[0], available[1])
    }

    static func reconcileMultiGridPane(
        template: MultiGridTemplate,
        available: [Period],
        previousAvailable: [Period],
        firstAvailable: Period,
        upper: Period,
        lower: Period,
        currentState: SessionPeriodPaneState
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let inferredOrientation: MultiGridOrientation = (template.columns >= template.rows)
            ? .landscape
            : .portrait
        let effectiveTemplate = template.fallback(
            forAvailablePeriodCount: available.count,
            orientation: inferredOrientation
        )
        let previousFallback = (currentState.activePanel == .lower) ? lower : upper
        let previousSlots = resolvedSlotPeriods(
            template: template,
            availableOrder: previousAvailable,
            windowStartIndex: currentState.multiGridWindowStartIndex ?? 0,
            fallbackPeriod: previousFallback
        )
        let previousActivePeriod = previousSlots[currentState.activePanel] ?? previousFallback
        if effectiveTemplate == .grid1x1 {
            let visible = available.contains(previousActivePeriod)
                ? previousActivePeriod
                : (available.contains(upper) ? upper : firstAvailable)
            let other = adjacentNeighbor(to: visible, in: available)
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                multiGridConfig: currentState.multiGridConfig,
                multiGridWindowStartIndex: 0,
                globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
            )
            return (state, visible, other)
        }
        let maxStart = max(0, available.count - effectiveTemplate.cellCount)
        let rawStart = currentState.multiGridWindowStartIndex ?? available.firstIndex(of: upper) ?? 0
        var clampedStart = min(max(0, rawStart), maxStart)
        if let anchorIdx = available.firstIndex(of: previousActivePeriod),
           !(clampedStart..<(clampedStart + effectiveTemplate.cellCount)).contains(anchorIdx) {
            clampedStart = (anchorIdx < clampedStart)
                ? anchorIdx
                : min(maxStart, anchorIdx - effectiveTemplate.cellCount + 1)
        }
        let resolvedUpper = available[clampedStart]
        let resolvedLower = (clampedStart + 1 < available.count) ? available[clampedStart + 1] : lower
        let visiblePanels = effectiveTemplate.panelIds
        let newSlots = resolvedSlotPeriods(
            template: effectiveTemplate,
            availableOrder: available,
            windowStartIndex: clampedStart,
            fallbackPeriod: firstAvailable
        )
        let clampedActive = visiblePanels.first(where: { newSlots[$0] == previousActivePeriod })
            ?? (visiblePanels.contains(currentState.activePanel) ? currentState.activePanel : nil)
            ?? visiblePanels.first
            ?? .upper
        let returnSide: PanelId = [.upper, .lower].contains(currentState.singlePaneReturnSide)
            ? currentState.singlePaneReturnSide
            : .lower
        let state = SessionPeriodPaneState(
            periodOrder: available,
            paneMode: .multiGrid(effectiveTemplate),
            activePanel: clampedActive,
            singlePaneReturnSide: returnSide,
            multiGridConfig: currentState.multiGridConfig,
            multiGridWindowStartIndex: clampedStart,
            globalPeriodOrderBaseline: currentState.globalPeriodOrderBaseline,
            globalMultiGridConfigBaseline: currentState.globalMultiGridConfigBaseline
        )
        return (state, resolvedUpper, resolvedLower)
    }

    static func pickFreshDualPair(desired: PeriodPair, from pairs: [PeriodPair]) -> PeriodPair {
        if pairs.contains(desired) {
            return desired
        }
        return pairs.first(where: { $0.upper == desired.upper })
            ?? pairs.first(where: { $0.lower == desired.lower })
            ?? pairs.first(where: { $0.upper == desired.lower || $0.lower == desired.upper })
            ?? pairs[0]
    }

    static func resolveFreshSession(
        config: PeriodPaneConfig,
        multiGridConfig: MultiGridLayoutConfig?,
        available: [Period],
        fallbackUpper: Period,
        fallbackLower: Period
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let persistedMultiGridConfig: MultiGridLayoutConfig? = (multiGridConfig == nil || multiGridConfig == .default)
            ? nil
            : multiGridConfig
        let initialWindowStart: Int? = persistedMultiGridConfig != nil ? 0 : nil
        let periodBaseline = config.enabledOrder
        let multiGridBaseline = multiGridConfig ?? .default
        guard let first = available.first else {
            let isSingle = config.defaultPaneMode == .single
            let active: PanelId = isSingle ? .upper : .lower
            let state = SessionPeriodPaneState(
                periodOrder: config.enabledOrder,
                paneMode: isSingle ? .single(.upper) : .dual,
                activePanel: active,
                singlePaneReturnSide: active,
                multiGridConfig: persistedMultiGridConfig,
                multiGridWindowStartIndex: initialWindowStart,
                globalPeriodOrderBaseline: periodBaseline,
                globalMultiGridConfigBaseline: multiGridBaseline
            )
            return (state, fallbackUpper, fallbackLower)
        }
        if available.count == 1 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                multiGridConfig: persistedMultiGridConfig,
                multiGridWindowStartIndex: initialWindowStart,
                globalPeriodOrderBaseline: periodBaseline,
                globalMultiGridConfigBaseline: multiGridBaseline
            )
            return (state, first, first)
        }
        switch config.defaultPaneMode {
        case .dual:
            let pair = pickFreshDualPair(desired: config.defaultDualPair, from: adjacentPairs(from: available))
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: .lower,
                singlePaneReturnSide: .lower,
                multiGridConfig: persistedMultiGridConfig,
                multiGridWindowStartIndex: initialWindowStart,
                globalPeriodOrderBaseline: periodBaseline,
                globalMultiGridConfigBaseline: multiGridBaseline
            )
            return (state, pair.upper, pair.lower)
        case .single:
            let target = available.contains(config.defaultSinglePeriod)
                ? config.defaultSinglePeriod
                : (available.contains(.daily) ? .daily : first)
            let hiddenLower = adjacentNeighbor(to: target, in: available)
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                multiGridConfig: persistedMultiGridConfig,
                multiGridWindowStartIndex: initialWindowStart,
                globalPeriodOrderBaseline: periodBaseline,
                globalMultiGridConfigBaseline: multiGridBaseline
            )
            return (state, target, hiddenLower)
        }
    }
}
