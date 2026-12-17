import CoreGraphics
import Foundation

/// Pure platform-independent builder for A-share 1-day and 5-day intraday charts (`WP-A7`).
public enum IntradayRenderBuilder {

    private struct DayKey: Equatable, Comparable {
        let year: Int
        let month: Int
        let day: Int

        static func < (lhs: DayKey, rhs: DayKey) -> Bool {
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            if lhs.month != rhs.month { return lhs.month < rhs.month }
            return lhs.day < rhs.day
        }
    }

    private struct DayGroup {
        let dayKey: DayKey
        let startIndex: Int
        let endIndex: Int
        let dateLabel: String
    }

    private struct RawPoint {
        let globalSlot: Int
        let dayIndex: Int
        let close: Double
        let vwap: Double
        let volume: Int64
        let amount: Double?
        let datetime: Int64
        let globalTick: Int
    }

    private struct LayoutFrames {
        let topBarRect: CGRect
        let toggleIconRect: CGRect
        let readoutRect: CGRect
        let mainPlotFrame: CGRect
        let volumePlotFrame: CGRect
        let timeAxisRect: CGRect
    }

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd"
        return f
    }()

    public static func build(
        mode: IntradayChartMode,
        allCandles: [Period: [KLineCandle]],
        tick: Int,
        bounds: CGRect,
        markers: [TradeMarker] = [],
        topBarStyle: MainLegendTopBarStyle = .legendOnly,
        compactMainLegend: Bool = false,
        crosshairInput: CrosshairRenderInput = .init()
    ) -> IntradayRenderState? {
        guard mode.isActive,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              let (atomicPeriod, atomicCandles) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              !atomicCandles.isEmpty,
              tick >= 0 else {
            return nil
        }

        let revealedEndIndex = revealedPrefixEndIndex(in: atomicCandles, upToTick: tick)
        guard let upToIndex = revealedEndIndex else { return nil }
        let revealedCount = upToIndex + 1
        let dayGroups = collectDayGroups(
            atomicCandles: atomicCandles,
            upToIndex: upToIndex,
            maxDays: mode.dayCount
        )
        guard !dayGroups.isEmpty,
              let previousClose = resolvePreviousClose(
                  firstGroup: dayGroups[0],
                  atomicCandles: atomicCandles,
                  dailyCandles: allCandles[.daily] ?? [],
                  tick: tick
              ) else {
            return nil
        }

        let layout = makeLayoutFrames(
            bounds: bounds,
            topBarStyle: topBarStyle,
            compactMainLegend: compactMainLegend
        )
        let slotsPerDay = (atomicPeriod == .m1) ? 240 : 80
        let totalSlots = dayGroups.count * slotsPerDay
        let rawPoints = buildRawPoints(
            dayGroups: dayGroups,
            atomicCandles: atomicCandles,
            atomicPeriod: atomicPeriod,
            slotsPerDay: slotsPerDay
        )
        guard !rawPoints.isEmpty else { return nil }

        let priceRange = symmetricPriceRange(previousClose: previousClose, rawPoints: rawPoints)
        let points = projectPoints(
            rawPoints: rawPoints,
            previousClose: previousClose,
            priceRange: priceRange,
            totalSlots: totalSlots,
            mainPlotFrame: layout.mainPlotFrame
        )
        let days = buildDaySlices(dayGroups: dayGroups, slotsPerDay: slotsPerDay, mainPlotFrame: layout.mainPlotFrame)
        let maxVolume = max(1, points.map(\.volume).max() ?? 1)
        let volumeBars = buildVolumeBars(
            points: points,
            maxVolume: maxVolume,
            totalSlots: totalSlots,
            mainPlotFrame: layout.mainPlotFrame,
            volumePlotFrame: layout.volumePlotFrame
        )
        let priceAxisTicks = buildPriceAxisTicks(
            previousClose: previousClose,
            priceRange: priceRange,
            mainPlotFrame: layout.mainPlotFrame
        )
        let timeAxisTicks = buildTimeAxisTicks(
            mode: mode,
            days: days,
            mainPlotFrame: layout.mainPlotFrame
        )
        let mappedMarkers = projectMarkers(
            markers: markers,
            tick: tick,
            points: points,
            dayGroups: dayGroups,
            atomicCandles: atomicCandles,
            priceRange: priceRange,
            mainPlotFrame: layout.mainPlotFrame
        )

        let baselineY = priceToY(previousClose, priceRange: priceRange, mainPlotFrame: layout.mainPlotFrame)
        let crosshair = resolveCrosshairIfInteractive(
            point: crosshairInput.primaryPoint,
            points: points,
            previousClose: previousClose,
            priceRange: priceRange,
            mainPlotFrame: layout.mainPlotFrame,
            volumePlotFrame: layout.volumePlotFrame
        )
        let synced = (crosshair == nil)
            ? resolveSyncedCrosshair(
                syncedState: crosshairInput.syncedState,
                atomicPeriod: atomicPeriod,
                revealedAtomicCandles: atomicCandles[0..<revealedCount],
                points: points,
                totalSlots: totalSlots,
                layout: layout
            )
            : (x: nil, label: nil, pointIndex: nil, band: nil)

        return IntradayRenderState(
            mode: mode,
            atomicPeriod: atomicPeriod,
            previousClose: previousClose,
            priceRange: priceRange,
            maxVolume: maxVolume,
            totalSlots: totalSlots,
            slotsPerDay: slotsPerDay,
            topBarRect: layout.topBarRect,
            toggleIconRect: layout.toggleIconRect,
            readoutRect: layout.readoutRect,
            mainPlotFrame: layout.mainPlotFrame,
            volumePlotFrame: layout.volumePlotFrame,
            timeAxisRect: layout.timeAxisRect,
            baselineY: baselineY,
            points: points,
            days: days,
            priceAxisTicks: priceAxisTicks,
            timeAxisTicks: timeAxisTicks,
            volumeBars: volumeBars,
            markers: mappedMarkers,
            crosshair: crosshair,
            syncedCrosshairX: synced.x,
            syncedTimeLabel: synced.label,
            syncedPointIndex: synced.pointIndex,
            syncedHighlightBandRect: synced.band
        )
    }

    // MARK: - Interactive Queries

    public static func containsInteractivePoint(_ point: CGPoint, in state: IntradayRenderState) -> Bool {
        guard point.x.isFinite, point.y.isFinite, !state.points.isEmpty else { return false }
        let inX = point.x >= state.mainPlotFrame.minX && point.x <= state.mainPlotFrame.maxX
        guard inX else { return false }
        return point.y >= state.mainPlotFrame.minY && point.y <= state.volumePlotFrame.maxY
    }

    public static func clampedInteractivePoint(_ point: CGPoint, in state: IntradayRenderState) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite,
              state.mainPlotFrame.width > 0,
              state.volumePlotFrame.maxY > state.mainPlotFrame.minY else {
            return nil
        }
        return CGPoint(
            x: min(max(point.x, state.mainPlotFrame.minX), state.mainPlotFrame.maxX),
            y: min(max(point.y, state.mainPlotFrame.minY), state.volumePlotFrame.maxY)
        )
    }

    public static func snappedPointIndex(at x: CGFloat, in state: IntradayRenderState) -> Int? {
        snappedPointIndex(at: x, in: state.points)
    }

    private static func snappedPointIndex(at x: CGFloat, in points: [IntradayPoint]) -> Int? {
        guard !points.isEmpty, x.isFinite else { return nil }
        // Points are strictly ascending in x; binary search nearest neighbor.
        var lo = 0
        var hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].x < x {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo == 0 { return 0 }
        let prev = lo - 1
        return abs(points[prev].x - x) <= abs(points[lo].x - x) ? prev : lo
    }

    // MARK: - Day Grouping & Previous Close

    private static func revealedPrefixEndIndex(
        in atomicCandles: [KLineCandle],
        upToTick tick: Int
    ) -> Int? {
        var lastAllowed: Int?
        for (idx, candle) in atomicCandles.enumerated() {
            if candle.endGlobalIndex <= tick {
                lastAllowed = idx
            } else {
                break
            }
        }
        return lastAllowed
    }

    private static func shanghaiDayKey(for datetime: Int64) -> DayKey {
        let comps = TrainingSetPeriodSemantics.shanghaiCalendar.dateComponents(
            [.year, .month, .day],
            from: Date(timeIntervalSince1970: TimeInterval(datetime))
        )
        return DayKey(year: comps.year ?? 0, month: comps.month ?? 0, day: comps.day ?? 0)
    }

    private static func collectDayGroups(
        atomicCandles: [KLineCandle],
        upToIndex: Int,
        maxDays: Int
    ) -> [DayGroup] {
        guard maxDays > 0, atomicCandles.indices.contains(upToIndex) else { return [] }
        var reversed: [DayGroup] = []
        var idx = upToIndex
        while idx >= 0 && reversed.count < maxDays {
            let key = shanghaiDayKey(for: atomicCandles[idx].datetime)
            let endIdx = idx
            var startIdx = idx
            while startIdx > 0 && shanghaiDayKey(for: atomicCandles[startIdx - 1].datetime) == key {
                startIdx -= 1
            }
            let label = monthDayFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(atomicCandles[startIdx].datetime)))
            reversed.append(DayGroup(dayKey: key, startIndex: startIdx, endIndex: endIdx, dateLabel: label))
            idx = startIdx - 1
        }
        return Array(reversed.reversed())
    }

    private static func resolvePreviousClose(
        firstGroup: DayGroup,
        atomicCandles: [KLineCandle],
        dailyCandles: [KLineCandle],
        tick: Int
    ) -> Double? {
        let firstIdx = firstGroup.startIndex
        if firstIdx > 0 {
            let prev = atomicCandles[firstIdx - 1].close
            if prev.isFinite && prev > 0 { return prev }
        }
        let firstTickBoundary = atomicCandles[firstIdx].globalIndex ?? firstIdx
        var priorDailyClose: Double?
        for daily in dailyCandles {
            guard daily.endGlobalIndex < firstTickBoundary,
                  daily.endGlobalIndex <= tick else { break }
            if shanghaiDayKey(for: daily.datetime) < firstGroup.dayKey,
               daily.close.isFinite, daily.close > 0 {
                priorDailyClose = daily.close
            }
        }
        if let priorDailyClose { return priorDailyClose }
        let openFallback = atomicCandles[firstIdx].open
        return (openFallback.isFinite && openFallback > 0) ? openFallback : nil
    }

    // MARK: - Slot Mapping & VWAP

    private static func intraDaySlot(for datetime: Int64, atomicPeriod: Period) -> Int {
        let comps = TrainingSetPeriodSemantics.shanghaiCalendar.dateComponents(
            [.hour, .minute],
            from: Date(timeIntervalSince1970: TimeInterval(datetime))
        )
        let totalMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let minSlot: Int
        if totalMin <= 11 * 60 + 30 {
            minSlot = min(max(0, totalMin - (9 * 60 + 31)), 119)
        } else {
            minSlot = 120 + min(max(0, totalMin - (13 * 60 + 1)), 119)
        }
        if atomicPeriod == .m1 {
            return minSlot
        }
        return min(max(0, minSlot / 3), 79)
    }

    private static func barTurnover(for candle: KLineCandle) -> Double {
        let vol = Double(candle.volume)
        if let amount = candle.amount,
           amount.isFinite, amount > 0,
           candle.volume > 0 {
            let avg = amount / vol
            if avg >= candle.low * (1.0 - 1e-6) && avg <= candle.high * (1.0 + 1e-6) {
                return amount
            }
        }
        return candle.close * vol
    }

    private static func buildRawPoints(
        dayGroups: [DayGroup],
        atomicCandles: [KLineCandle],
        atomicPeriod: Period,
        slotsPerDay: Int
    ) -> [RawPoint] {
        var result: [RawPoint] = []
        var cumTurnover = 0.0
        var cumVolume = 0.0
        var lastVwap: Double?

        for (dayIdx, group) in dayGroups.enumerated() {
            for atomicIdx in group.startIndex...group.endIndex {
                let c = atomicCandles[atomicIdx]
                guard c.close.isFinite, c.close > 0 else { continue }
                let vol = max(Int64(0), c.volume)
                if vol > 0 {
                    cumTurnover += barTurnover(for: c)
                    cumVolume += Double(vol)
                }
                let vwap: Double
                if cumVolume > 0 {
                    let computed = cumTurnover / cumVolume
                    vwap = (computed.isFinite && computed > 0) ? computed : (lastVwap ?? c.close)
                } else {
                    vwap = lastVwap ?? c.close
                }
                lastVwap = vwap

                let slot = dayIdx * slotsPerDay + intraDaySlot(for: c.datetime, atomicPeriod: atomicPeriod)
                let point = RawPoint(
                    globalSlot: slot,
                    dayIndex: dayIdx,
                    close: c.close,
                    vwap: vwap,
                    volume: vol,
                    amount: c.amount,
                    datetime: c.datetime,
                    globalTick: c.endGlobalIndex
                )
                if let last = result.last, last.globalSlot == slot {
                    result[result.count - 1] = point
                } else {
                    result.append(point)
                }
            }
        }
        return result
    }

    // MARK: - Layout & Projection

    private static func makeLayoutFrames(
        bounds: CGRect,
        topBarStyle: MainLegendTopBarStyle,
        compactMainLegend: Bool
    ) -> LayoutFrames {
        let legendBand = (topBarStyle == .fusedLeadingPeriodTrailingToggle)
            ? IndicatorLegendLayout.resolveFusedMainBand(
                items: [],
                mainFrame: bounds,
                compactMainLegend: compactMainLegend
            )
            : .empty
        let topBarRect = legendBand.topBarRect
        let toggleIconRect = legendBand.toggleIconRect

        let topConsumed = topBarRect.height
        let remainingAfterTop = max(0, bounds.height - topConsumed)
        let readoutHeight: CGFloat = remainingAfterTop >= 76 ? 16 : 0
        let readoutRect = readoutHeight > 0
            ? CGRect(x: bounds.minX, y: bounds.minY + topConsumed, width: bounds.width, height: readoutHeight)
            : .zero

        let timeAxisHeight: CGFloat = (remainingAfterTop - readoutHeight) >= 40 ? 16 : 12
        let gapBetweenPlots: CGFloat = 4
        let plotTotal = max(20, bounds.height - topConsumed - readoutHeight - timeAxisHeight - gapBetweenPlots)
        let mainHeight = max(12, floor(plotTotal * 0.72))
        let volumeHeight = max(8, plotTotal - mainHeight)

        let mainY = bounds.minY + topConsumed + readoutHeight
        let volumeY = mainY + mainHeight + gapBetweenPlots
        let timeY = volumeY + volumeHeight

        return LayoutFrames(
            topBarRect: topBarRect,
            toggleIconRect: toggleIconRect,
            readoutRect: readoutRect,
            mainPlotFrame: CGRect(x: bounds.minX, y: mainY, width: bounds.width, height: mainHeight),
            volumePlotFrame: CGRect(x: bounds.minX, y: volumeY, width: bounds.width, height: volumeHeight),
            timeAxisRect: CGRect(x: bounds.minX, y: timeY, width: bounds.width, height: timeAxisHeight)
        )
    }

    private static func symmetricPriceRange(previousClose: Double, rawPoints: [RawPoint]) -> PriceRange {
        var maxDev = 0.0
        for p in rawPoints {
            maxDev = max(maxDev, abs(p.close - previousClose), abs(p.vwap - previousClose))
        }
        let minHalfSpan = max(previousClose * 0.01, 0.01)
        let halfSpan = max(maxDev * 1.05, minHalfSpan)
        return PriceRange(min: previousClose - halfSpan, max: previousClose + halfSpan)
    }

    private static func slotToX(slot: Int, totalSlots: Int, mainPlotFrame: CGRect) -> CGFloat {
        guard totalSlots > 0 else { return mainPlotFrame.midX }
        return mainPlotFrame.minX + (CGFloat(slot) + 0.5) / CGFloat(totalSlots) * mainPlotFrame.width
    }

    private static func priceToY(_ price: Double, priceRange: PriceRange, mainPlotFrame: CGRect) -> CGFloat {
        let span = priceRange.max - priceRange.min
        guard span.isFinite, span > 0 else { return mainPlotFrame.midY }
        let ratio = CGFloat((priceRange.max - price) / span)
        return mainPlotFrame.minY + min(max(ratio, 0), 1) * mainPlotFrame.height
    }

    private static func projectPoints(
        rawPoints: [RawPoint],
        previousClose: Double,
        priceRange: PriceRange,
        totalSlots: Int,
        mainPlotFrame: CGRect
    ) -> [IntradayPoint] {
        var projected: [IntradayPoint] = []
        projected.reserveCapacity(rawPoints.count)
        var priorClose = previousClose
        for raw in rawPoints {
            let dir: Int
            if raw.close > priorClose { dir = 1 }
            else if raw.close < priorClose { dir = -1 }
            else { dir = 0 }
            priorClose = raw.close

            projected.append(IntradayPoint(
                slotIndex: raw.globalSlot,
                dayIndex: raw.dayIndex,
                x: slotToX(slot: raw.globalSlot, totalSlots: totalSlots, mainPlotFrame: mainPlotFrame),
                priceY: priceToY(raw.close, priceRange: priceRange, mainPlotFrame: mainPlotFrame),
                vwapY: priceToY(raw.vwap, priceRange: priceRange, mainPlotFrame: mainPlotFrame),
                close: raw.close,
                vwap: raw.vwap,
                volume: raw.volume,
                amount: raw.amount,
                datetime: raw.datetime,
                globalTick: raw.globalTick,
                volumeDirection: dir
            ))
        }
        return projected
    }

    private static func buildDaySlices(
        dayGroups: [DayGroup],
        slotsPerDay: Int,
        mainPlotFrame: CGRect
    ) -> [IntradayDaySlice] {
        let count = max(1, dayGroups.count)
        return dayGroups.enumerated().map { idx, group in
            let dividerX: CGFloat? = idx > 0
                ? mainPlotFrame.minX + CGFloat(idx) / CGFloat(count) * mainPlotFrame.width
                : nil
            let centerX = mainPlotFrame.minX + (CGFloat(idx) + 0.5) / CGFloat(count) * mainPlotFrame.width
            return IntradayDaySlice(
                dayIndex: idx,
                dateLabel: group.dateLabel,
                startSlot: idx * slotsPerDay,
                slotCount: slotsPerDay,
                dividerX: dividerX,
                centerX: centerX
            )
        }
    }

    private static func buildVolumeBars(
        points: [IntradayPoint],
        maxVolume: Int64,
        totalSlots: Int,
        mainPlotFrame: CGRect,
        volumePlotFrame: CGRect
    ) -> [IntradayVolumeBar] {
        let ceiling = Double(max(1, maxVolume)) * 1.02
        let slotW = mainPlotFrame.width / CGFloat(max(1, totalSlots))
        let width = max(1.0, slotW * 0.72)
        return points.map { pt in
            let ratio = CGFloat(min(max(0.0, Double(pt.volume) / ceiling), 1.0))
            let barH = pt.volume > 0 ? max(1.0, ratio * volumePlotFrame.height) : 0
            let topY = volumePlotFrame.maxY - barH
            return IntradayVolumeBar(
                x: pt.x - width * 0.5,
                width: width,
                topY: topY,
                bottomY: volumePlotFrame.maxY,
                direction: pt.volumeDirection
            )
        }
    }

    private static func buildPriceAxisTicks(
        previousClose: Double,
        priceRange: PriceRange,
        mainPlotFrame: CGRect
    ) -> [IntradayPriceAxisTick] {
        let halfSpan = (priceRange.max - priceRange.min) * 0.5
        let fractions: [Double] = mainPlotFrame.height < 110
            ? [1.0, 0.0, -1.0]
            : [1.0, 0.5, 0.0, -0.5, -1.0]
        return fractions.map { f in
            let price = previousClose + f * halfSpan
            let pct = previousClose > 0 ? (f * halfSpan / previousClose) * 100.0 : 0.0
            let y = priceToY(price, priceRange: priceRange, mainPlotFrame: mainPlotFrame)
            let dir = f > 0 ? 1 : (f < 0 ? -1 : 0)
            let pctText: String
            if dir == 0 {
                pctText = "0.00%"
            } else {
                pctText = String(format: "%+.2f%%", pct)
            }
            return IntradayPriceAxisTick(
                y: y,
                priceText: String(format: "%.2f", price),
                percentText: pctText,
                direction: dir
            )
        }
    }

    private static func buildTimeAxisTicks(
        mode: IntradayChartMode,
        days: [IntradayDaySlice],
        mainPlotFrame: CGRect
    ) -> [IntradayTimeAxisTick] {
        switch mode {
        case .off:
            return []
        case .oneDay:
            return [
                IntradayTimeAxisTick(x: mainPlotFrame.minX, text: "09:30", alignment: -1),
                IntradayTimeAxisTick(x: mainPlotFrame.midX, text: "11:30/13:00", alignment: 0),
                IntradayTimeAxisTick(x: mainPlotFrame.maxX, text: "15:00", alignment: 1),
            ]
        case .fiveDay:
            return days.map { slice in
                IntradayTimeAxisTick(x: slice.centerX, text: slice.dateLabel, alignment: 0)
            }
        }
    }

    private static func projectMarkers(
        markers: [TradeMarker],
        tick: Int,
        points: [IntradayPoint],
        dayGroups: [DayGroup],
        atomicCandles: [KLineCandle],
        priceRange: PriceRange,
        mainPlotFrame: CGRect
    ) -> [IntradayMarkerPoint] {
        guard !markers.isEmpty, !points.isEmpty, let firstGroup = dayGroups.first else {
            return []
        }
        let firstTick = atomicCandles[firstGroup.startIndex].globalIndex ?? firstGroup.startIndex
        var pointByTick: [Int: IntradayPoint] = [:]
        pointByTick.reserveCapacity(points.count)
        for p in points {
            pointByTick[p.globalTick] = p
        }
        let minY = mainPlotFrame.minY + 4
        let maxY = max(minY, mainPlotFrame.maxY - 4)

        var result: [IntradayMarkerPoint] = []
        for marker in markers where marker.globalTick <= tick && marker.globalTick >= firstTick {
            let matchedPoint: IntradayPoint?
            if let exact = pointByTick[marker.globalTick] {
                matchedPoint = exact
            } else {
                let markerDay = marker.globalTick
                let fallbackIdx = points.lastIndex { pt in
                    pt.globalTick <= markerDay
                }
                matchedPoint = fallbackIdx.flatMap { idx in
                    let candidate = points[idx]
                    guard dayGroups.indices.contains(candidate.dayIndex) else { return nil }
                    let group = dayGroups[candidate.dayIndex]
                    let groupStartTick = atomicCandles[group.startIndex].globalIndex ?? group.startIndex
                    let groupEndTick = atomicCandles[group.endIndex].endGlobalIndex
                    return (markerDay >= groupStartTick && markerDay <= groupEndTick) ? candidate : nil
                }
            }
            guard let pt = matchedPoint, marker.price.isFinite, marker.price > 0 else { continue }
            let rawY = priceToY(marker.price, priceRange: priceRange, mainPlotFrame: mainPlotFrame)
            let clampedY = min(max(rawY, minY), maxY)
            result.append(IntradayMarkerPoint(
                x: pt.x,
                y: clampedY,
                direction: marker.direction,
                globalTick: marker.globalTick
            ))
        }
        return result
    }

    // MARK: - Crosshair & Bidirectional Sync

    private static func resolveCrosshairIfInteractive(
        point: CGPoint?,
        points: [IntradayPoint],
        previousClose: Double,
        priceRange: PriceRange,
        mainPlotFrame: CGRect,
        volumePlotFrame: CGRect
    ) -> IntradayCrosshairResolved? {
        guard let point, point.x.isFinite, point.y.isFinite,
              point.x >= mainPlotFrame.minX, point.x <= mainPlotFrame.maxX,
              point.y >= mainPlotFrame.minY, point.y <= volumePlotFrame.maxY,
              let snappedIdx = snappedPointIndex(at: point.x, in: points) else {
            return nil
        }
        let pt = points[snappedIdx]
        let clampedY = min(max(point.y, mainPlotFrame.minY), mainPlotFrame.maxY)
        let span = priceRange.max - priceRange.min
        let cursorPrice: Double
        if point.y <= mainPlotFrame.maxY, span.isFinite, span > 0, mainPlotFrame.height > 0 {
            let ratio = Double((clampedY - mainPlotFrame.minY) / mainPlotFrame.height)
            cursorPrice = priceRange.max - ratio * span
        } else {
            cursorPrice = pt.close
        }
        let pct = previousClose > 0 ? ((cursorPrice - previousClose) / previousClose) * 100.0 : 0.0
        let pctText = abs(pct) < 1e-9 ? "0.00%" : String(format: "%+.2f%%", pct)
        return IntradayCrosshairResolved(
            snappedPointIndex: snappedIdx,
            point: pt,
            horizontalY: clampedY,
            verticalX: pt.x,
            priceLabelText: String(format: "%.2f", cursorPrice),
            percentLabelText: pctText,
            timeLabelText: CrosshairLayout.formatTimeLabel(pt.datetime)
        )
    }

    private static func resolveSyncedCrosshair(
        syncedState: CrosshairSyncState?,
        atomicPeriod: Period,
        revealedAtomicCandles: ArraySlice<KLineCandle>,
        points: [IntradayPoint],
        totalSlots: Int,
        layout: LayoutFrames
    ) -> (x: CGFloat?, label: String?, pointIndex: Int?, band: CGRect?) {
        guard let syncedState,
              !points.isEmpty,
              let aligned = CrosshairTimeAlignment.align(
                  sourcePeriod: syncedState.sourcePeriod,
                  sourceCandle: syncedState.sourceCandle,
                  sourceIndex: syncedState.sourceIndex,
                  targetPeriod: atomicPeriod,
                  revealedTargetCandles: revealedAtomicCandles
              ) else {
            return (nil, nil, nil, nil)
        }
        guard revealedAtomicCandles.indices.contains(aligned.snappedIndex) else {
            return (nil, nil, nil, nil)
        }
        let alignedTick = revealedAtomicCandles[aligned.snappedIndex].endGlobalIndex
        guard let firstTick = points.first?.globalTick,
              let lastTick = points.last?.globalTick,
              alignedTick >= firstTick,
              alignedTick <= lastTick,
              let ptIdx = points.firstIndex(where: { $0.globalTick == alignedTick })
                ?? points.lastIndex(where: { $0.globalTick <= alignedTick }) else {
            return (nil, nil, nil, nil)
        }
        let pt = points[ptIdx]
        var bandRect: CGRect?
        if let range = aligned.highlightIndexRange {
            let loTick = revealedAtomicCandles.indices.contains(range.lowerBound)
                ? (revealedAtomicCandles[range.lowerBound].globalIndex ?? revealedAtomicCandles[range.lowerBound].endGlobalIndex)
                : range.lowerBound
            let hiTick = revealedAtomicCandles.indices.contains(range.upperBound)
                ? revealedAtomicCandles[range.upperBound].endGlobalIndex
                : range.upperBound
            let tickRange = min(loTick, hiTick)...max(loTick, hiTick)
            let matching = points.filter { tickRange.contains($0.globalTick) }
            if let first = matching.first, let last = matching.last, last.slotIndex > first.slotIndex {
                let halfSlot = (layout.mainPlotFrame.width / CGFloat(max(1, totalSlots))) * 0.5
                let minX = max(layout.mainPlotFrame.minX, first.x - halfSlot)
                let maxX = min(layout.mainPlotFrame.maxX, last.x + halfSlot)
                if maxX > minX {
                    bandRect = CGRect(
                        x: minX,
                        y: layout.mainPlotFrame.minY,
                        width: maxX - minX,
                        height: layout.volumePlotFrame.maxY - layout.mainPlotFrame.minY
                    )
                }
            }
        }
        return (
            x: pt.x,
            label: CrosshairLayout.formatTimeLabel(pt.datetime),
            pointIndex: ptIdx,
            band: bandRect
        )
    }
}
