// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §4.1
//
// 平台无关单期权威对齐与全生涯复利净值核心引擎：严格仅 import Foundation，零 `!` 与正负号。

import Foundation

internal enum AnalyticsCareerEngine {
    static let maxCompoundedNAV: Double = 1e12

    // MARK: - Deterministic Filtering & Sorting

    static func validCapitalRecords(_ records: [TrainingRecord]) -> [(id: Int64, record: TrainingRecord)] {
        records
            .compactMap { record -> (id: Int64, record: TrainingRecord)? in
                guard let id = record.id,
                      record.totalCapital.isFinite,
                      record.totalCapital >= 0,
                      record.profit.isFinite,
                      record.returnRate.isFinite,
                      record.maxDrawdown.isFinite,
                      (try? record.resolvedClosingCash()) != nil else {
                    return nil
                }
                return (id: id, record: record)
            }
            .sorted { $0.id < $1.id }
    }

    static func validCareerRecords(_ records: [TrainingRecord]) -> [(id: Int64, record: TrainingRecord)] {
        records
            .compactMap { record -> (id: Int64, record: TrainingRecord)? in
                guard let id = record.id,
                      record.profit.isFinite,
                      record.returnRate.isFinite,
                      record.maxDrawdown.isFinite else {
                    return nil
                }
                return (id: id, record: record)
            }
            .sorted { $0.id < $1.id }
    }

    static func completedRecords(_ records: [TrainingRecord]) -> [(id: Int64, record: TrainingRecord)] {
        records
            .compactMap { record -> (id: Int64, record: TrainingRecord)? in
                guard let id = record.id else { return nil }
                return (id: id, record: record)
            }
            .sorted { $0.id < $1.id }
    }

    static func buildCareerDiagnostics(
        records: [TrainingRecord],
        opsByRecordId: [Int64: [TradeOperation]]
    ) -> AnalyticsTradeDiagnostics {
        let allCompleted = completedRecords(records)
        guard !allCompleted.isEmpty else { return .empty }
        let finiteProfit = allCompleted.reduce(0.0) { partial, item in
            item.record.profit.isFinite ? partial + item.record.profit : partial
        }
        return AnalyticsTradeDiagnostics.build(
            records: allCompleted,
            opsByRecordId: opsByRecordId,
            totalProfit: finiteProfit
        )
    }

    // MARK: - Single-Epoch Capital Mode

    static func buildAuthoritativeEmptyOverview(
        range: AnalyticsRange,
        options: AnalyticsBuildOptions
    ) -> AnalyticsOverviewSummary? {
        guard options.equityMode == .capital,
              range == .all,
              let initial = options.epochInitialCapital,
              initial.isFinite, initial > 0,
              let authBalance = options.authoritativeBalance,
              authBalance.isFinite, authBalance >= 0 else {
            return nil
        }
        let delta = authBalance - initial
        guard delta.isFinite else { return nil }
        let rate = delta / initial
        let profitText = AnalyticsFormatting.formatUnsignedRoundedCurrency(delta)
        return AnalyticsOverviewSummary(
            equityMode: .capital,
            range: range,
            sessionCount: 0,
            isEmpty: true,
            heroPrimaryText: profitText,
            hasAuthoritativeHero: true,
            totalProfitText: profitText,
            totalProfitSign: AnalyticsFormatting.profitSign(delta),
            cumReturnRateText: AnalyticsFormatting.formatUnsignedPercent(rate),
            cumReturnSign: AnalyticsFormatting.profitSign(rate),
            baselineNormalizedY: 0.5,
            winRateText: "0%",
            winRateIsPositive: false,
            profitFactorText: "—",
            expectancyText: "¥ 0",
            expectancySign: .zero,
            hasResetGapInCurve: false
        )
    }

    static func computeDiscontinuitySequences(
        indexed: [AnalyticsIndexedRecord],
        options: AnalyticsBuildOptions
    ) -> Set<Int> {
        guard options.authoritativeBalance == nil, !indexed.isEmpty else { return [] }
        var canonical: Double = {
            if let initial = options.epochInitialCapital, initial.isFinite, initial > 0 {
                return initial
            }
            return max(0, indexed[0].record.totalCapital)
        }()
        var brokenSeqs: Set<Int> = []
        for (offset, item) in indexed.enumerated() {
            let record = item.record
            let isV1 = record.writerVersion == LedgerWriterVersion.v1ExactCash
            let matchesCanonical = isV1
                ? LedgerNumericBounds.exactOpeningCapitalMatches(record.totalCapital, expected: canonical)
                : LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonical)
            let isBroken = !matchesCanonical
            if isBroken, offset > 0 {
                brokenSeqs.insert(item.seq)
            }
            if isV1, let resolved = try? record.resolvedClosingCash() {
                canonical = resolved
            } else if isBroken {
                canonical = (try? record.resolvedClosingCash())
                    ?? max(0, record.totalCapital + record.profit)
            } else {
                canonical = max(0, canonical + record.profit)
            }
        }
        return brokenSeqs
    }

    static func buildCapitalOverviewAndEquity(
        sliced: [AnalyticsIndexedRecord],
        range: AnalyticsRange,
        options: AnalyticsBuildOptions,
        discontinuitySequences: Set<Int> = []
    ) -> (AnalyticsOverviewSummary, [AnalyticsEquityPoint]) {
        let count = sliced.count
        let startCapital = resolveCapitalBaseline(sliced: sliced, range: range, options: options)
        let (totalProfit, anchoredBalance) = resolveCapitalTotals(
            sliced: sliced,
            range: range,
            startCapital: startCapital,
            options: options,
            discontinuitySequences: discontinuitySequences
        )
        let cumRate: Double = {
            guard totalProfit.isFinite else { return .nan }
            return startCapital > 0 ? totalProfit / startCapital : 0
        }()
        let cumSign: ProfitSign = (startCapital > 0 && totalProfit.isFinite) ? AnalyticsFormatting.profitSign(totalProfit) : .zero
        let (winRate, profitFactorText, expectancy) = computeCapitalKPIs(sliced: sliced, totalProfit: totalProfit)
        let (baselineY, points, hasAnyGap) = buildCapitalCurve(
            sliced: sliced,
            startCapital: startCapital,
            anchoredEndBalance: anchoredBalance,
            discontinuitySequences: discontinuitySequences
        )
        let profitText = AnalyticsFormatting.formatUnsignedRoundedCurrency(totalProfit)
        let summary = AnalyticsOverviewSummary(
            equityMode: .capital,
            range: range,
            sessionCount: count,
            isEmpty: false,
            heroPrimaryText: profitText,
            hasAuthoritativeHero: false,
            totalProfitText: profitText,
            totalProfitSign: AnalyticsFormatting.profitSign(totalProfit),
            cumReturnRateText: AnalyticsFormatting.formatUnsignedPercent(cumRate),
            cumReturnSign: cumSign,
            baselineNormalizedY: baselineY,
            winRateText: AnalyticsFormatting.formatUnsignedPercent(winRate),
            winRateIsPositive: winRate >= 0.5,
            profitFactorText: profitFactorText,
            expectancyText: AnalyticsFormatting.formatUnsignedRoundedCurrency(expectancy),
            expectancySign: AnalyticsFormatting.profitSign(expectancy),
            hasResetGapInCurve: hasAnyGap
        )
        return (summary, points)
    }

    private static func resolveCapitalBaseline(
        sliced: [AnalyticsIndexedRecord],
        range: AnalyticsRange,
        options: AnalyticsBuildOptions
    ) -> Double {
        if range == .all, let initial = options.epochInitialCapital, initial.isFinite, initial > 0 {
            return initial
        }
        return max(0, sliced[0].record.totalCapital)
    }

    private static func resolveCapitalTotals(
        sliced: [AnalyticsIndexedRecord],
        range: AnalyticsRange,
        startCapital: Double,
        options: AnalyticsBuildOptions,
        discontinuitySequences: Set<Int>
    ) -> (totalProfit: Double, anchoredBalance: Double?) {
        if range == .all,
           let initial = options.epochInitialCapital, initial.isFinite, initial > 0,
           let auth = options.authoritativeBalance, auth.isFinite, auth >= 0 {
            let delta = auth - initial
            if delta.isFinite {
                return (delta, auth)
            }
        }
        let ordered = sliced.sorted { $0.id < $1.id }
        let netProfit = foldSegmentedNetProfit(
            records: ordered.map(\.record),
            initialCapital: startCapital,
            explicitBreaks: Set(ordered.enumerated().compactMap { idx, item in
                (idx > 0 && discontinuitySequences.contains(item.seq)) ? idx : nil
            })
        )
        return (netProfit, nil)
    }

    static func foldSegmentedNetProfit(
        records: [TrainingRecord],
        initialCapital: Double,
        explicitBreaks: Set<Int>? = nil
    ) -> Double {
        guard !records.isEmpty else { return 0 }
        var segments: [(opening: Double, items: [TrainingRecord])] = []
        var canonical = (initialCapital.isFinite && initialCapital > 0) ? initialCapital : records[0].totalCapital
        var currentOpening = (initialCapital.isFinite && initialCapital > 0) ? initialCapital : records[0].totalCapital
        var currentItems: [TrainingRecord] = []

        for (idx, record) in records.enumerated() {
            let isV1 = record.writerVersion == LedgerWriterVersion.v1ExactCash
            let broken: Bool
            if let explicitBreaks {
                broken = explicitBreaks.contains(idx)
            } else if idx == 0 {
                broken = false
            } else {
                broken = !(isV1
                    ? LedgerNumericBounds.exactOpeningCapitalMatches(record.totalCapital, expected: canonical)
                    : LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonical))
            }
            if broken && !currentItems.isEmpty {
                segments.append((opening: currentOpening, items: currentItems))
                currentOpening = record.totalCapital
                currentItems = [record]
            } else {
                currentItems.append(record)
            }
            if isV1, let resolved = try? record.resolvedClosingCash() {
                canonical = resolved
            } else if broken {
                canonical = (try? record.resolvedClosingCash())
                    ?? max(0, record.totalCapital + record.profit)
            } else {
                canonical = max(0, canonical + record.profit)
            }
        }
        if !currentItems.isEmpty {
            segments.append((opening: currentOpening, items: currentItems))
        }

        var totalProfit = 0.0
        for segment in segments {
            let containsV1 = segment.items.contains { $0.writerVersion == LedgerWriterVersion.v1ExactCash }
            let segProfit: Double
            if containsV1, let last = segment.items.last {
                let closing = (try? last.resolvedClosingCash())
                    ?? max(0, last.totalCapital + last.profit)
                segProfit = closing - segment.opening
            } else {
                segProfit = segment.items.reduce(0.0) { $0 + ($1.profit.isFinite ? $1.profit : 0) }
            }
            guard segProfit.isFinite else { return .nan }
            totalProfit += segProfit
        }
        return totalProfit.isFinite ? totalProfit : .nan
    }

    private static func computeCapitalKPIs(
        sliced: [AnalyticsIndexedRecord],
        totalProfit: Double
    ) -> (winRate: Double, profitFactorText: String, expectancy: Double) {
        let count = sliced.count
        let wins = sliced.filter { $0.record.profit > 0 }
        let losses = sliced.filter { $0.record.profit < 0 }
        let winRate = Double(wins.count) / Double(count)
        let avgWin = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.record.profit } / Double(wins.count)
        let avgLoss = losses.isEmpty ? 0 : abs(losses.reduce(0.0) { $0 + $1.record.profit } / Double(losses.count))
        let pf = (avgWin > 0 && avgLoss > 0) ? String(format: "%.2f", avgWin / avgLoss) : "—"
        return (winRate, pf, totalProfit.isFinite ? (totalProfit / Double(count)) : .nan)
    }

    private static func buildCapitalCurve(
        sliced: [AnalyticsIndexedRecord],
        startCapital: Double,
        anchoredEndBalance: Double?,
        discontinuitySequences: Set<Int>
    ) -> (baselineY: Double, points: [AnalyticsEquityPoint], hasAnyGap: Bool) {
        let ordered = sliced.sorted { $0.id < $1.id }
        let count = ordered.count
        var settledValues = ordered.map { item -> Double in
            let r = item.record
            if let closing = try? r.resolvedClosingCash() {
                return closing
            }
            return max(0, r.totalCapital + r.profit)
        }
        if let anchoredEndBalance, anchoredEndBalance.isFinite, anchoredEndBalance >= 0, !settledValues.isEmpty {
            settledValues[settledValues.count - 1] = anchoredEndBalance
        }
        let allValues = [startCapital] + settledValues
        guard allValues.allSatisfy(\.isFinite),
              let minV = allValues.min(),
              let maxV = allValues.max(),
              (maxV - minV).isFinite else {
            return (0.5, [], false)
        }
        let span = maxV - minV
        let isFlat = span <= 1e-9
        let baselineY = isFlat ? 0.5 : (startCapital - minV) / span

        var hasAnyGap = false
        let points = ordered.enumerated().map { idx, item in
            let settled = settledValues[idx]
            let x = count == 1 ? 0.5 : Double(idx) / Double(count - 1)
            let y = isFlat ? 0.5 : (settled - minV) / span
            let r = item.record
            let hasGap = idx > 0 && discontinuitySequences.contains(item.seq)
            if hasGap { hasAnyGap = true }
            return AnalyticsEquityPoint(
                id: item.id,
                index: idx,
                sequenceNumber: item.seq,
                x: x,
                y: y,
                stockLabel: "第 \(item.seq) 局 · \(r.stockName)（\(r.startYear)/\(String(format: "%02d", r.startMonth))）",
                settledCapitalText: AnalyticsFormatting.formatUnsignedRoundedCurrency(settled),
                sessionProfitText: r.profit == 0 ? "持平" : AnalyticsFormatting.formatUnsignedRoundedCurrency(r.profit),
                profitSign: AnalyticsFormatting.profitSign(r.profit),
                hasDiscontinuityBefore: hasGap
            )
        }
        return (baselineY, points, hasAnyGap)
    }

    // MARK: - Career Mode (.normalizedNAV)

    static func buildCareerOverviewAndEquity(
        sliced: [AnalyticsIndexedRecord],
        range: AnalyticsRange
    ) -> (AnalyticsOverviewSummary, [AnalyticsEquityPoint]) {
        let count = sliced.count
        let navValues = computeCompoundedNAVSeries(sliced: sliced)
        let finalNav = navValues.last ?? 1.0
        let cumRate = finalNav - 1.0
        let cumSign = AnalyticsFormatting.profitSign(cumRate)
        let heroText = String(format: "%.2f", finalNav)

        let wins = sliced.filter { $0.record.profit > 0 }
        let losses = sliced.filter { $0.record.profit < 0 }
        let winRate = Double(wins.count) / Double(count)
        let avgWinRate = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.record.returnRate } / Double(wins.count)
        let avgLossRate = losses.isEmpty ? 0 : abs(losses.reduce(0.0) { $0 + $1.record.returnRate } / Double(losses.count))
        let pf = (!wins.isEmpty && !losses.isEmpty && avgLossRate > 0)
            ? String(format: "%.2f", avgWinRate / avgLossRate)
            : "—"
        let avgReturn = sliced.reduce(0.0) { $0 + $1.record.returnRate } / Double(count)

        let (baselineY, points) = buildCareerCurve(sliced: sliced, navValues: navValues)
        let summary = AnalyticsOverviewSummary(
            equityMode: .normalizedNAV,
            range: range,
            sessionCount: count,
            isEmpty: false,
            heroPrimaryText: heroText,
            hasAuthoritativeHero: false,
            totalProfitText: heroText,
            totalProfitSign: cumSign,
            cumReturnRateText: AnalyticsFormatting.formatUnsignedPercent(cumRate),
            cumReturnSign: cumSign,
            baselineNormalizedY: baselineY,
            winRateText: AnalyticsFormatting.formatUnsignedPercent(winRate),
            winRateIsPositive: winRate >= 0.5,
            profitFactorText: pf,
            expectancyText: AnalyticsFormatting.formatUnsignedPercent(avgReturn),
            expectancySign: AnalyticsFormatting.profitSign(avgReturn),
            hasResetGapInCurve: false
        )
        return (summary, points)
    }

    private static func computeCompoundedNAVSeries(sliced: [AnalyticsIndexedRecord]) -> [Double] {
        var nav = 1.0
        return sliced.map { item in
            let factor = item.record.returnRate.isFinite ? max(0.0, 1.0 + item.record.returnRate) : 1.0
            let rawNext = nav * factor
            nav = rawNext.isFinite ? min(rawNext, maxCompoundedNAV) : maxCompoundedNAV
            return nav
        }
    }

    private static func buildCareerCurve(
        sliced: [AnalyticsIndexedRecord],
        navValues: [Double]
    ) -> (baselineY: Double, points: [AnalyticsEquityPoint]) {
        let count = sliced.count
        let allValues = [1.0] + navValues
        guard allValues.allSatisfy(\.isFinite),
              let minV = allValues.min(),
              let maxV = allValues.max(),
              (maxV - minV).isFinite else {
            return (0.5, [])
        }
        let span = maxV - minV
        let isFlat = span <= 1e-9
        let baselineY = isFlat ? 0.5 : (1.0 - minV) / span

        let points = sliced.enumerated().map { idx, item in
            let nav = navValues[idx]
            let x = count == 1 ? 0.5 : Double(idx) / Double(count - 1)
            let y = isFlat ? 0.5 : (nav - minV) / span
            let r = item.record
            let rateText = r.returnRate == 0
                ? "持平"
                : AnalyticsFormatting.formatUnsignedPercent(r.returnRate)
            return AnalyticsEquityPoint(
                id: item.id,
                index: idx,
                sequenceNumber: item.seq,
                x: x,
                y: y,
                stockLabel: "第 \(item.seq) 局 · \(r.stockName)（\(r.startYear)/\(String(format: "%02d", r.startMonth))）",
                settledCapitalText: String(format: "净值 %.2f", nav),
                sessionProfitText: rateText,
                profitSign: AnalyticsFormatting.profitSign(r.returnRate),
                hasDiscontinuityBefore: false
            )
        }
        return (baselineY, points)
    }

    static func buildCareerDistribution(
        sliced: [AnalyticsIndexedRecord],
        buckets: [AnalyticsDistributionBucket]
    ) -> AnalyticsDistributionSummary {
        let wins = sliced.filter { $0.record.profit > 0 }
        let losses = sliced.filter { $0.record.profit < 0 }
        let avgWinRate = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.record.returnRate } / Double(wins.count)
        let avgLossRate = losses.isEmpty ? 0 : abs(losses.reduce(0.0) { $0 + $1.record.returnRate } / Double(losses.count))
        return AnalyticsDistributionSummary(
            buckets: buckets,
            avgWinText: wins.isEmpty ? "—" : AnalyticsFormatting.formatUnsignedPercent(avgWinRate),
            avgLossText: losses.isEmpty ? "—" : AnalyticsFormatting.formatUnsignedPercent(avgLossRate)
        )
    }
}
