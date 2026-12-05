// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochBarView.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.2.3 & §5.2.4

import SwiftUI

public struct AnalyticsEpochPresentation: Equatable, Sendable {
    public let epochs: [TrainingEpoch]
    public let allRecords: [TrainingRecord]
    public let selectedScope: AnalyticsScope
    public let reviewMarkers: [Int64: ReviewMarker]
    public let isMutating: Bool
    public let actionErrorMessage: String?

    public init(
        epochs: [TrainingEpoch] = [],
        allRecords: [TrainingRecord] = [],
        selectedScope: AnalyticsScope = .activeEpoch,
        reviewMarkers: [Int64: ReviewMarker] = [:],
        isMutating: Bool = false,
        actionErrorMessage: String? = nil
    ) {
        self.epochs = epochs
        self.allRecords = allRecords
        self.selectedScope = selectedScope
        self.reviewMarkers = reviewMarkers
        self.isMutating = isMutating
        self.actionErrorMessage = actionErrorMessage
    }

    public static let empty = AnalyticsEpochPresentation()
}

public struct AnalyticsEpochActions: Sendable {
    public let onSelectScope: @MainActor @Sendable (AnalyticsScope) async -> Void
    public let onUpdateMetadata: @MainActor @Sendable (Int64, String?, String?) async throws -> Void
    public let onDeleteArchivedEpoch: @MainActor @Sendable (Int64) async -> Void
    public let onClearEpochError: @MainActor @Sendable () -> Void

    public init(
        onSelectScope: @escaping @MainActor @Sendable (AnalyticsScope) async -> Void = { _ in },
        onUpdateMetadata: @escaping @MainActor @Sendable (Int64, String?, String?) async throws -> Void = { _, _, _ in },
        onDeleteArchivedEpoch: @escaping @MainActor @Sendable (Int64) async -> Void = { _ in },
        onClearEpochError: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.onSelectScope = onSelectScope
        self.onUpdateMetadata = onUpdateMetadata
        self.onDeleteArchivedEpoch = onDeleteArchivedEpoch
        self.onClearEpochError = onClearEpochError
    }

    public static let noop = AnalyticsEpochActions()
}

struct AnalyticsEpochBarView: View {
    let presentation: AnalyticsEpochPresentation
    let activeSummary: EpochSummaryRow?
    let selectedEpochSummary: EpochSummaryRow?
    let onOpenArchiveSheet: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var titleText: String {
        switch presentation.selectedScope {
        case .career:
            return "全生涯（复利净值）"
        case .activeEpoch:
            if let ep = activeSummary {
                return "\(ep.titleText)（当前）"
            }
            return "当前活跃期"
        case .epoch:
            if let ep = selectedEpochSummary {
                return ep.isActive ? "\(ep.titleText)（当前）" : "\(ep.titleText)（已存档）"
            }
            return "历史存档"
        }
    }

    private var subtitleText: String {
        switch presentation.selectedScope {
        case .career:
            let count = max(1, presentation.epochs.count)
            return "共 \(count) 个轮次 · 基准 1.00 复利归一化"
        case .activeEpoch:
            if let ep = activeSummary {
                return "\(ep.subtitleText) · 初始资金 \(ep.initialCapitalText)"
            }
            return "当前训练资金轮次"
        case .epoch:
            if let ep = selectedEpochSummary {
                return "\(ep.subtitleText) · 初始资金 \(ep.initialCapitalText)"
            }
            return "已封存只读战绩存档"
        }
    }

    private var activeNote: String? {
        switch presentation.selectedScope {
        case .career:
            return nil
        case .activeEpoch:
            return activeSummary?.note
        case .epoch:
            return selectedEpochSummary?.note
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button(action: onOpenArchiveSheet) {
                    HStack(spacing: 4) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("切换 / 存档")
                            .font(.system(size: 11.5, weight: .bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            if let note = activeNote, !note.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "note.text")
                        .font(.system(size: 10.5))
                    Text(note)
                        .lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .analyticsCardSurface(colorScheme: colorScheme)
    }
}
