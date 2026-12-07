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

    public init(
        periodOrder: [Period],
        paneMode: PaneDisplayMode,
        activePanel: PanelId,
        singlePaneReturnSide: PanelId
    ) {
        self.periodOrder = periodOrder
        self.paneMode = paneMode
        self.activePanel = activePanel
        self.singlePaneReturnSide = singlePaneReturnSide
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
                    singlePaneReturnSide: saved.singlePaneReturnSide
                ),
                upper: upperValid,
                lower: lowerValid,
                allCandles: allCandles
            )
        }

        // Legacy v1.19 resume (`isResume == true && savedPending == nil`)
        let targetPair = PeriodPair(upper: fallbackUpper, lower: fallbackLower)
        let commonAvailable = availableOrder(from: PeriodPaneConfig.commonPreset, allCandles: allCandles)
        let order: [Period]
        if adjacentPairs(from: configAvailable).contains(targetPair) {
            order = configAvailable
        } else if adjacentPairs(from: commonAvailable).contains(targetPair) {
            order = commonAvailable
        } else {
            order = commonAvailable
        }

        let upperHasData = !(allCandles[fallbackUpper] ?? []).isEmpty
        let lowerHasData = !(allCandles[fallbackLower] ?? []).isEmpty
        if order.count >= 2 && upperHasData && lowerHasData {
            let state = SessionPeriodPaneState(
                periodOrder: order,
                paneMode: .dual,
                activePanel: .lower,
                singlePaneReturnSide: .lower
            )
            return (state, fallbackUpper, fallbackLower)
        }
        return reconcileAfterOrderChange(
            newOrder: order,
            currentState: SessionPeriodPaneState(
                periodOrder: order,
                paneMode: .dual,
                activePanel: .lower,
                singlePaneReturnSide: .lower
            ),
            upper: upperHasData ? fallbackUpper : (order.first ?? fallbackUpper),
            lower: lowerHasData ? fallbackLower : (order.last ?? fallbackLower),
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
            let fallbackState = SessionPeriodPaneState(
                periodOrder: newOrder,
                paneMode: currentState.paneMode,
                activePanel: currentState.activePanel,
                singlePaneReturnSide: currentState.singlePaneReturnSide
            )
            return (fallbackState, upper, lower)
        }
        if available.count < 2 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper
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
                singlePaneReturnSide: currentState.singlePaneReturnSide
            )
        case .dual:
            return reconcileDualPane(
                available: available,
                firstAvailable: firstAvailable,
                upper: upper,
                lower: lower,
                activePanel: currentState.activePanel,
                singlePaneReturnSide: currentState.singlePaneReturnSide
            )
        }
    }

    private static func reconcileSinglePane(
        side: PanelId,
        available: [Period],
        firstAvailable: Period,
        upper: Period,
        lower: Period,
        singlePaneReturnSide: PanelId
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
            singlePaneReturnSide: singlePaneReturnSide
        )
        return (state, resolvedUpper, resolvedLower)
    }

    private static func reconcileDualPane(
        available: [Period],
        firstAvailable: Period,
        upper: Period,
        lower: Period,
        activePanel: PanelId,
        singlePaneReturnSide: PanelId
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        let pairs = adjacentPairs(from: available)
        let currentPair = PeriodPair(upper: upper, lower: lower)
        if pairs.contains(currentPair) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: activePanel,
                singlePaneReturnSide: singlePaneReturnSide
            )
            return (state, upper, lower)
        }
        let activeRaw = (activePanel == .upper) ? upper : lower
        let anchorPeriod = available.contains(activeRaw) ? activeRaw : firstAvailable
        if let repaired = pairForReturningToDual(
            currentPeriod: anchorPeriod,
            preferredSide: activePanel,
            order: available
        ) {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: repaired.landedPanel,
                singlePaneReturnSide: repaired.landedPanel
            )
            return (state, repaired.pair.upper, repaired.pair.lower)
        }
        let state = SessionPeriodPaneState(
            periodOrder: available,
            paneMode: .dual,
            activePanel: .lower,
            singlePaneReturnSide: .lower
        )
        return (state, available[0], available[1])
    }

    private static func resolveFreshSession(
        config: PeriodPaneConfig,
        available: [Period],
        fallbackUpper: Period,
        fallbackLower: Period
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        guard let first = available.first else {
            let state = SessionPeriodPaneState(
                periodOrder: config.enabledOrder,
                paneMode: .dual,
                activePanel: .lower,
                singlePaneReturnSide: .lower
            )
            return (state, fallbackUpper, fallbackLower)
        }
        if available.count == 1 {
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper
            )
            return (state, first, first)
        }

        switch config.defaultPaneMode {
        case .dual:
            let pairs = adjacentPairs(from: available)
            let chosenPair: PeriodPair
            if pairs.contains(config.defaultDualPair) {
                chosenPair = config.defaultDualPair
            } else if let matchUpper = pairs.first(where: { $0.upper == config.defaultDualPair.upper }) {
                chosenPair = matchUpper
            } else if let matchLower = pairs.first(where: { $0.lower == config.defaultDualPair.lower }) {
                chosenPair = matchLower
            } else if let matchEither = pairs.first(where: {
                $0.upper == config.defaultDualPair.lower || $0.lower == config.defaultDualPair.upper
            }) {
                chosenPair = matchEither
            } else {
                chosenPair = pairs[0]
            }
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .dual,
                activePanel: .lower,
                singlePaneReturnSide: .lower
            )
            return (state, chosenPair.upper, chosenPair.lower)

        case .single:
            let target = available.contains(config.defaultSinglePeriod)
                ? config.defaultSinglePeriod
                : (available.contains(.daily) ? .daily : first)
            let hiddenLower = adjacentNeighbor(to: target, in: available)
            let state = SessionPeriodPaneState(
                periodOrder: available,
                paneMode: .single(.upper),
                activePanel: .upper,
                singlePaneReturnSide: .upper
            )
            return (state, target, hiddenLower)
        }
    }
}
