import Foundation

public enum PaneDisplayMode: Codable, Equatable, Hashable, Sendable {
    case dual
    case single(PanelId)

    private enum CodingKeys: String, CodingKey {
        case kind
        case panel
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
        }
    }
}

public struct SessionPeriodPaneState: Codable, Equatable, Sendable {
    public var periodOrder: [Period]
    public var paneMode: PaneDisplayMode
    public var activePanel: PanelId
    public var singlePaneReturnSide: PanelId
    public var layoutMode: DefaultPaneMode

    private enum CodingKeys: String, CodingKey {
        case periodOrder
        case paneMode
        case activePanel
        case singlePaneReturnSide
        case layoutMode
    }

    public init(
        periodOrder: [Period],
        paneMode: PaneDisplayMode,
        activePanel: PanelId,
        singlePaneReturnSide: PanelId,
        layoutMode: DefaultPaneMode = .dual
    ) {
        self.periodOrder = periodOrder
        self.paneMode = paneMode
        self.activePanel = activePanel
        self.singlePaneReturnSide = singlePaneReturnSide
        self.layoutMode = layoutMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.periodOrder = try c.decode([Period].self, forKey: .periodOrder)
        self.paneMode = try c.decode(PaneDisplayMode.self, forKey: .paneMode)
        self.activePanel = try c.decode(PanelId.self, forKey: .activePanel)
        self.singlePaneReturnSide = try c.decode(PanelId.self, forKey: .singlePaneReturnSide)
        self.layoutMode = try c.decodeIfPresent(DefaultPaneMode.self, forKey: .layoutMode) ?? .dual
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
        allCandles: [Period: [KLineCandle]],
        savedPending: SessionPeriodPaneState?,
        isResume: Bool = false,
        fallbackUpper: Period,
        fallbackLower: Period
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let normalizedConfig = config.normalized()
        let configAvailable = availableOrder(from: normalizedConfig.enabledOrder, allCandles: allCandles)

        guard isResume else {
            return resolveFreshSession(
                config: normalizedConfig,
                available: configAvailable,
                fallbackUpper: fallbackUpper,
                fallbackLower: fallbackLower
            )
        }

        if let saved = savedPending {
            let available = availableOrder(from: saved.periodOrder, allCandles: allCandles)
            let upperValid = !(allCandles[fallbackUpper] ?? []).isEmpty ? fallbackUpper : (available.first ?? fallbackUpper)
            let lowerValid = !(allCandles[fallbackLower] ?? []).isEmpty ? fallbackLower : (available.last ?? fallbackLower)
            return reconcileAfterOrderChange(
                newOrder: available,
                currentState: SessionPeriodPaneState(
                    periodOrder: saved.periodOrder,
                    paneMode: saved.paneMode,
                    activePanel: saved.activePanel,
                    singlePaneReturnSide: saved.singlePaneReturnSide,
                    layoutMode: saved.layoutMode
                ),
                upper: upperValid,
                lower: lowerValid,
                allCandles: allCandles
            )
        }

        return resolveLegacyV119Resume(
            configAvailable: configAvailable,
            fallbackUpper: fallbackUpper,
            fallbackLower: fallbackLower,
            allCandles: allCandles
        )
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
            let normalizedPane: PaneDisplayMode = (currentState.layoutMode == .single)
                ? .single(currentState.activePanel)
                : currentState.paneMode
            let fallbackState = SessionPeriodPaneState(
                periodOrder: newOrder,
                paneMode: normalizedPane,
                activePanel: currentState.activePanel,
                singlePaneReturnSide: currentState.singlePaneReturnSide,
                layoutMode: currentState.layoutMode
            )
            return (fallbackState, upper, lower)
        }
        if available.count < 2 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                layoutMode: .single
            )
            return (state, firstAvailable, firstAvailable)
        }

        let effectivePaneMode: PaneDisplayMode = (currentState.layoutMode == .single)
            ? .single(currentState.activePanel)
            : currentState.paneMode
        switch effectivePaneMode {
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
        }
    }
}

private extension SessionPeriodPlanner {
    static func resolveLegacyV119Resume(
        configAvailable: [Period],
        fallbackUpper: Period,
        fallbackLower: Period,
        allCandles: [Period: [KLineCandle]]
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let targetPair = PeriodPair(upper: fallbackUpper, lower: fallbackLower)
        let commonAvailable = availableOrder(from: PeriodPaneConfig.commonPreset, allCandles: allCandles)
        let order = adjacentPairs(from: configAvailable).contains(targetPair)
            ? configAvailable
            : commonAvailable

        let upperHasData = !(allCandles[fallbackUpper] ?? []).isEmpty
        let lowerHasData = !(allCandles[fallbackLower] ?? []).isEmpty
        let state = SessionPeriodPaneState(
            periodOrder: order,
            paneMode: .dual,
            activePanel: .lower,
            singlePaneReturnSide: .lower,
            layoutMode: .dual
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
            layoutMode: currentState.layoutMode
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
        let pairs = adjacentPairs(from: available)
        if pairs.contains(PeriodPair(upper: upper, lower: lower)) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: currentState.activePanel,
                singlePaneReturnSide: currentState.singlePaneReturnSide,
                layoutMode: currentState.layoutMode
            )
            return (state, upper, lower)
        }
        let activeRaw = (currentState.activePanel == .upper) ? upper : lower
        let anchorPeriod = available.contains(activeRaw) ? activeRaw : firstAvailable
        if let repaired = pairForReturningToDual(
            currentPeriod: anchorPeriod,
            preferredSide: currentState.activePanel,
            order: available
        ) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: repaired.landedPanel,
                singlePaneReturnSide: repaired.landedPanel,
                layoutMode: currentState.layoutMode
            )
            return (state, repaired.pair.upper, repaired.pair.lower)
        }
        let state = SessionPeriodPaneState(
            periodOrder: available,
            paneMode: .dual,
            activePanel: .lower,
            singlePaneReturnSide: .lower,
            layoutMode: currentState.layoutMode
        )
        return (state, available[0], available[1])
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
        available: [Period],
        fallbackUpper: Period,
        fallbackLower: Period
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        guard let first = available.first else {
            let isSingle = config.defaultPaneMode == .single
            let active: PanelId = isSingle ? .upper : .lower
            let state = SessionPeriodPaneState(
                periodOrder: config.enabledOrder,
                paneMode: isSingle ? .single(.upper) : .dual,
                activePanel: active,
                singlePaneReturnSide: active,
                layoutMode: config.defaultPaneMode
            )
            return (state, fallbackUpper, fallbackLower)
        }
        if available.count == 1 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper,
                layoutMode: .single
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
                layoutMode: .dual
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
                layoutMode: .single
            )
            return (state, target, hiddenLower)
        }
    }
}
