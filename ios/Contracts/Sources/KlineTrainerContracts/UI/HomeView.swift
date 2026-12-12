// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift
// Spec: kline_trainer_plan_v1.5.md §6.1 + docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.2
//
// 薄 SwiftUI shell：消费 HomeContent + HomeViewActions，渲染资金驾驶舱、3 态主 CTA、筛选条与历史卡片列表。
// 严禁在「继续训练」主 CTA 暴露任何进行中对局的股票名称、代码、文件名或日期。
// 隐私眼睛状态 @State private var isPrivacyHidden = false 仅存内存会话态，不落盘。

import SwiftUI

public struct HomePrimaryActions {
    public let onStartTraining: () -> Void
    public let onContinueTraining: () -> Void
    public let onSelectRecord: (Int64) -> Void
    public let onOpenAnalytics: () -> Void
    public let onOpenArchiveHistory: () -> Void

    public init(
        onStartTraining: @escaping () -> Void,
        onContinueTraining: @escaping () -> Void,
        onSelectRecord: @escaping (Int64) -> Void,
        onOpenAnalytics: @escaping () -> Void = {},
        onOpenArchiveHistory: @escaping () -> Void = {}
    ) {
        self.onStartTraining = onStartTraining
        self.onContinueTraining = onContinueTraining
        self.onSelectRecord = onSelectRecord
        self.onOpenAnalytics = onOpenAnalytics
        self.onOpenArchiveHistory = onOpenArchiveHistory
    }
}

public struct HomeSettingsNavigationActions {
    public let onOpenSettings: () -> Void
    public let onOpenCacheManagement: () -> Void
    public let onOpenInitialCapital: () -> Void
    public let onRecoverSettings: () -> Void

    public init(
        onOpenSettings: @escaping () -> Void,
        onOpenCacheManagement: @escaping () -> Void,
        onOpenInitialCapital: @escaping () -> Void,
        onRecoverSettings: @escaping () -> Void
    ) {
        self.onOpenSettings = onOpenSettings
        self.onOpenCacheManagement = onOpenCacheManagement
        self.onOpenInitialCapital = onOpenInitialCapital
        self.onRecoverSettings = onRecoverSettings
    }
}

public struct HomeViewActions {
    public let primary: HomePrimaryActions
    public let settings: HomeSettingsNavigationActions

    public init(primary: HomePrimaryActions, settings: HomeSettingsNavigationActions) {
        self.primary = primary
        self.settings = settings
    }
}

public struct HomeView: View {
    private let content: HomeContent
    private let actions: HomeViewActions

    @State private var isPrivacyHidden = false
    @State private var selectedFilter: HomeHistoryFilter = .all
    @State private var availableWidth: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    public init(content: HomeContent, actions: HomeViewActions) {
        self.content = content
        self.actions = actions
    }

    public init(content: HomeContent,
                onStartTraining: @escaping () -> Void,
                onContinueTraining: @escaping () -> Void,
                onSelectRecord: @escaping (Int64) -> Void,
                onOpenSettings: @escaping () -> Void) {
        self.init(
            content: content,
            actions: HomeViewActions(
                primary: HomePrimaryActions(
                    onStartTraining: onStartTraining, onContinueTraining: onContinueTraining, onSelectRecord: onSelectRecord
                ),
                settings: HomeSettingsNavigationActions(
                    onOpenSettings: onOpenSettings, onOpenCacheManagement: onOpenSettings,
                    onOpenInitialCapital: onOpenSettings, onRecoverSettings: onOpenSettings
                )
            )
        )
    }

    public var body: some View {
        let layoutMode = HomeLayoutMetrics.mode(forWidth: availableWidth)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                homeHeader
                if content.hasConfigError {
                    configErrorBanner
                }
                adaptiveSections(layoutMode: layoutMode)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .frame(maxWidth: layoutMode.contentMaxWidth ?? .infinity)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            availableWidth = newWidth
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
    }

    var assetCardView: some View {
        HomeAssetCardView(
            content: content,
            isPrivacyHidden: $isPrivacyHidden,
            onOpenInitialCapital: actions.settings.onOpenInitialCapital,
            onOpenAnalytics: actions.primary.onOpenAnalytics
        )
    }

    var historySectionView: some View {
        HomeHistorySection(
            content: content,
            selectedFilter: $selectedFilter,
            isPrivacyHidden: isPrivacyHidden,
            onSelectRecord: actions.primary.onSelectRecord,
            onOpenArchiveHistory: actions.primary.onOpenArchiveHistory
        )
    }

    private var homeHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                HomeBrandMark()
                VStack(alignment: .leading, spacing: 1) {
                    Text("K 线训练器")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("A 股多周期实战复盘训练")
                        .font(.system(size: 11))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                cachePillButton
                settingsButton
            }
        }
    }

    private var cachePillButton: some View {
        let hasCache = content.availableCacheCount > 0
        let dotColor = hasCache
            ? HomeSurfaceTheme.healthyGreen
            : HomeSurfaceTheme.warningColor(for: colorScheme)

        return Button(action: actions.settings.onOpenCacheManagement) {
            HStack(spacing: 6) {
                ZStack {
                    Circle().fill(dotColor.opacity(0.18)).frame(width: 13, height: 13)
                    Circle().fill(dotColor).frame(width: 7, height: 7)
                }
                Text(content.cachePillText)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: Capsule())
            .overlay(Capsule().stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var settingsButton: some View {
        Button(action: actions.settings.onOpenSettings) {
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                .frame(width: 34, height: 34)
                .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: Circle())
                .overlay(Circle().stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设置")
    }

    private var configErrorBanner: some View {
        HStack(spacing: 10) {
            Text("本地设置读取异常，当前使用安全默认值，历史对局未受影响")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: actions.settings.onRecoverSettings) {
                Text("前往恢复")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(HomeSurfaceTheme.profitColor(for: colorScheme), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.profitColor(for: colorScheme).opacity(0.24), lineWidth: 1)
        )
    }

    @ViewBuilder
    var primaryCTASection: some View {
        if content.shouldShowEmptyCacheGuide {
            emptyCacheGuideCard
        } else if content.isResuming {
            primaryActionButton(
                title: "继续训练",
                subtitle: content.primaryActionSubtitle,
                badge: "继续",
                showLivePulse: true,
                action: actions.primary.onContinueTraining
            )
        } else {
            primaryActionButton(
                title: "开始训练",
                subtitle: content.primaryActionSubtitle,
                badge: "开局",
                showLivePulse: false,
                action: actions.primary.onStartTraining
            )
        }
    }

    private func primaryActionButton(
        title: String,
        subtitle: String,
        badge: String,
        showLivePulse: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 34, height: 34)
                        .overlay(Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)))
                    if showLivePulse {
                        Circle()
                            .fill(HomeSurfaceTheme.livePulseGreen)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(HomeSurfaceTheme.accentColor(for: colorScheme), lineWidth: 2))
                            .offset(x: 2, y: -2)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .bold))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .opacity(0.86)
                }
                Spacer(minLength: 8)
                Text(badge)
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.18), in: Capsule())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(HomeSurfaceTheme.accentGradient(for: colorScheme))
                    .shadow(color: HomeSurfaceTheme.accentColor(for: colorScheme).opacity(0.28), radius: 10, x: 0, y: 4)
            }
        }
        .buttonStyle(.plain)
    }

    private var emptyCacheGuideCard: some View {
        let warn = HomeSurfaceTheme.warningColor(for: colorScheme)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(warn)
                VStack(alignment: .leading, spacing: 2) {
                    Text("暂无可用离线训练数据")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text(content.primaryActionSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            Button(action: actions.settings.onOpenCacheManagement) {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.down")
                    Text("前往下载离线缓存")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(warn, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            HomeSurfaceTheme.warningSoftBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(warn, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
    }
}

private struct HomeHistorySection: View {
    let content: HomeContent
    @Binding var selectedFilter: HomeHistoryFilter
    let isPrivacyHidden: Bool
    let onSelectRecord: (Int64) -> Void
    let onOpenArchiveHistory: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let filtered = content.filteredRows(for: selectedFilter)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("训练记录")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                if content.hasArchivedEpochs {
                    Button(action: onOpenArchiveHistory) {
                        HStack(spacing: 3) {
                            Text("历史存档 (\(content.archivedEpochCount))")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("显示 \(filtered.count) / \(content.rows.count) 条")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            .padding(.top, 2)

            filterStrip

            if content.isHistoryEmpty {
                emptyHistoryCard(message: "暂无训练记录")
            } else if filtered.isEmpty {
                emptyHistoryCard(message: "当前筛选下暂无训练记录")
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(filtered) { row in
                        Button {
                            onSelectRecord(row.id)
                        } label: {
                            HomeHistoryCardRow(
                                row: row,
                                isPrivacyHidden: isPrivacyHidden,
                                colorScheme: colorScheme
                            )
                            .equatable()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(HomeHistoryFilter.allCases, id: \.self) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        selectedFilter = filter
                    } label: {
                        Text(filter.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(
                                isSelected
                                    ? HomeSurfaceTheme.cardBackground(for: colorScheme)
                                    : HomeSurfaceTheme.secondaryText(for: colorScheme)
                            )
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(
                                isSelected
                                    ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                    : HomeSurfaceTheme.cardBackground(for: colorScheme),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    isSelected
                                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                        : HomeSurfaceTheme.hairline(for: colorScheme),
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func emptyHistoryCard(message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .padding(.horizontal, 16)
            .background(
                HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
            )
    }
}

#if DEBUG
fileprivate extension HomeContent {
    static func preview(hasPending: Bool = true, hasCachedSets: Bool = true,
                        records: [TrainingRecord]) -> HomeContent {
        HomeContent(
            statistics: (totalCount: records.count, winCount: 2, currentCapital: 108_900.00),
            configuredCapital: 100_000, records: records,
            hasPending: hasPending, hasCachedSets: hasCachedSets,
            replaySlotRecordId: nil, reviewMarkers: [:],
            timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)
    }
}

private func previewRecords() -> [TrainingRecord] {
    [
        TrainingRecord(id: 1, trainingSetFilename: "a.sqlite", createdAt: 1_710_532_800,
                       stockCode: "600519", stockName: "贵州茅台", startYear: 2021, startMonth: 8,
                       totalCapital: 102_345.67, profit: 2_345.67, returnRate: 0.0234, maxDrawdown: -0.0832,
                       buyCount: 4, sellCount: 3,
                       feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), finalTick: 1000),
        TrainingRecord(id: 2, trainingSetFilename: "b.sqlite", createdAt: 1_710_000_000,
                       stockCode: "000001", stockName: "平安银行", startYear: 2022, startMonth: 11,
                       totalCapital: 98_765.43, profit: -1_234.57, returnRate: -0.0123, maxDrawdown: -0.0501,
                       buyCount: 2, sellCount: 2,
                       feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), finalTick: 800)
    ]
}

#Preview("有历史 + 继续训练") {
    HomeView(content: .preview(records: previewRecords()),
             onStartTraining: {}, onContinueTraining: {}, onSelectRecord: { _ in }, onOpenSettings: {})
}

#Preview("空历史 + 空缓存") {
    HomeView(content: .preview(hasPending: false, hasCachedSets: false, records: []),
             onStartTraining: {}, onContinueTraining: {}, onSelectRecord: { _ in }, onOpenSettings: {})
}
#endif
