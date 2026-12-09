import CoreGraphics
import Foundation

/// 副图纵轴刻度与虚线参考线坐标计算（覆盖全部 22 种副图参考线，如 KDJ 20/50/80、CCI -100/100 等）。
public enum SubChartAxisLayout {

    private static let referenceLevelsTable: [SubChartIndicatorType: [(Double, String)]] = [
        .kdj: [(20, "20"), (50, "50"), (80, "80")],
        .rsi: [(30, "30"), (70, "70")],
        .wr: [(20, "20"), (80, "80")],
        .stochRSI: [(20, "20"), (80, "80")],
        .mfi: [(20, "20"), (80, "80")],
        .psy: [(25, "25"), (75, "75")],
        .dmi: [(20, "20")],
        .cci: [(-100, "-100"), (100, "100")],
        .vr: [(100, "100")],
        .arbr: [(100, "100")],
        .cr: [(100, "100")],
        .macd: [(0, "0")],
        .bias: [(0, "0")],
        .dma: [(0, "0")],
        .trix: [(0, "0")],
        .mtm: [(0, "0")],
        .roc: [(0, "0")],
        .cmf: [(0, "0")],
        .emv: [(0, "0")]
    ]

    public static func referenceLines(
        for type: SubChartIndicatorType,
        frame: CGRect,
        range: NonDegenerateRange,
        displayScale: CGFloat
    ) -> [SubChartReferenceLine] {
        guard frame.height > 0, range.span > 0 else { return [] }
        let levels = referenceLevelsTable[type] ?? []
        let scale = max(1, displayScale)
        return levels.map { value, label in
            let ratio = (value - range.lower) / range.span
            let rawY = frame.maxY - CGFloat(ratio) * frame.height
            let snappedY = (rawY * scale).rounded(.toNearestOrAwayFromZero) / scale
            return SubChartReferenceLine(y: snappedY, label: label)
        }
    }

    public static func axisLabels(
        for type: SubChartIndicatorType,
        frame: CGRect,
        range: NonDegenerateRange,
        displayScale: CGFloat
    ) -> [SubChartAxisLabel] {
        guard frame.height > 16, frame.width > 20 else { return [] }
        let x = frame.minX + 4
        let labelHeight: CGFloat = 14
        let minY = frame.minY + 1
        let maxY = max(minY, frame.maxY - labelHeight - 1)
        let topY = min(frame.minY + 2, maxY)
        switch type {
        case .none:
            return []
        case .vol:
            let safeVol = Int64(min(max(range.upper.rounded(), 0), Double(Int64.max / 2)))
            return [SubChartAxisLabel(text: AxisGridLayout.formatVolume(safeVol), position: CGPoint(x: x, y: topY))]
        case .macd:
            let ratio = (0 - range.lower) / range.span
            let zeroY = frame.maxY - CGFloat(ratio) * frame.height
            let clampedY = max(minY, min(maxY, zeroY - labelHeight * 0.5))
            return [SubChartAxisLabel(text: "0", position: CGPoint(x: x, y: clampedY))]
        case .atr, .obv:
            return [SubChartAxisLabel(text: formatCompact(range.upper), position: CGPoint(x: x, y: topY))]
        default:
            let rawLabels = referenceLines(for: type, frame: frame, range: range, displayScale: displayScale).map { line in
                let clampedY = max(minY, min(maxY, line.y - labelHeight * 0.5))
                return SubChartAxisLabel(text: line.label, position: CGPoint(x: x, y: clampedY))
            }
            return filterOverlappingReferenceLabels(rawLabels, minSeparation: labelHeight)
        }
    }

    private static func filterOverlappingReferenceLabels(
        _ labels: [SubChartAxisLabel],
        minSeparation: CGFloat
    ) -> [SubChartAxisLabel] {
        guard labels.count > 1 else { return labels }
        // Prioritize outer boundary labels first so compact sub-charts keep high/low bounds readable.
        var prioritizedIndices: [Int] = []
        prioritizedIndices.append(0)
        if labels.count > 1 {
            prioritizedIndices.append(labels.count - 1)
        }
        if labels.count > 2 {
            prioritizedIndices.append(contentsOf: 1..<(labels.count - 1))
        }

        var acceptedIndices: [Int] = []
        for idx in prioritizedIndices {
            let candidateY = labels[idx].position.y
            let collides = acceptedIndices.contains { existingIdx in
                abs(labels[existingIdx].position.y - candidateY) < minSeparation
            }
            if !collides {
                acceptedIndices.append(idx)
            }
        }
        return acceptedIndices.sorted().map { labels[$0] }
    }

    static func formatCompact(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        let absVal = abs(value)
        if absVal >= 100_000_000 { return String(format: "%.2f亿", value / 100_000_000) }
        if absVal >= 10_000 { return String(format: "%.1f万", value / 10_000) }
        if absVal >= 100 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }
}
