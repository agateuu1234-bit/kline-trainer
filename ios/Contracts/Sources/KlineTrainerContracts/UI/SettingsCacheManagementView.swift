// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.5

import SwiftUI

public struct SettingsCacheManagementView: View {
    private static let presetCounts = [3, 5, 10, 20]

    private let api: any APIClient
    private let cache: any CacheManager
    private let acceptance: DownloadAcceptanceRunner
    private let cacheService: (any CacheManagementService)?
    private let onClose: (() -> Void)?
    private let onDataChanged: (() -> Void)?

    @State private var items: [CachedSetDisplayItem] = []
    @State private var protectionState: CacheProtectionState = .unknown
    @State private var isLoadingInventory = false
    @State private var downloadCountInput = "5"
    @State private var downloadState = CacheDownloadProgressState()
    @State private var downloadTask: Task<Void, Never>?
    @State private var isMutating = false
    @State private var showClearConfirm = false
    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        api: any APIClient,
        cache: any CacheManager,
        acceptance: DownloadAcceptanceRunner,
        cacheService: (any CacheManagementService)? = nil,
        onClose: (() -> Void)? = nil,
        onDataChanged: (() -> Void)? = nil
    ) {
        self.api = api
        self.cache = cache
        self.acceptance = acceptance
        self.cacheService = cacheService
        self.onClose = onClose
        self.onDataChanged = onDataChanged
    }

    private var summary: CacheStorageSummary {
        CacheManagementContent.makeSummary(items: items, protection: protectionState)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                inventoryCard
                batchDownloadCard
                cachedItemsCard
            }
            .padding(16)
            .frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("离线缓存管理")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    if let onClose { onClose() } else { dismiss() }
                }
            }
        }
        .toastOverlay(toast.message)
        .alert("清空本地缓存？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { Task { await clearAllDeletable() } }
        } message: {
            Text(CacheManagementContent.clearConfirmMessage(summary: summary, protection: protectionState))
        }
        .task { await loadInventory() }
        .onDisappear { downloadTask?.cancel() }
    }
}
private extension SettingsCacheManagementView {
    var inventoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本地训练组库存")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text("上限 20 组")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(summary.totalCount)")
                        .font(.system(size: 26, weight: .heavy))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("组可用")
                        .font(.system(size: 13))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer()
                Text(summary.capacityText)
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            ProgressView(value: summary.capacityRatio)
                .tint(HomeSurfaceTheme.accentColor(for: colorScheme))
        }
        .cacheCardStyle(colorScheme: colorScheme)
    }
    // MARK: - 卡片 2：批量下载
    var batchDownloadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("批量下载离线训练组")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text("范围 1~20 组")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            presetCountButtons

            HStack(spacing: 8) {
                TextField("输入 1~20 的整数", text: $downloadCountInput)
                    .textFieldStyle(.roundedBorder)
                    #if canImport(UIKit)
                    .keyboardType(.numberPad)
                    #endif
                    .disabled(downloadState.isRunning)
                Text("组")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            downloadActionArea
        }
        .cacheCardStyle(colorScheme: colorScheme)
    }

    var presetCountButtons: some View {
        HStack(spacing: 8) {
            ForEach(Self.presetCounts, id: \.self) { count in
                let isSelected = downloadCountInput.trimmingCharacters(in: .whitespaces) == "\(count)"
                Button {
                    downloadCountInput = "\(count)"
                } label: {
                    Text("\(count) 组")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(
                            isSelected ? .white : HomeSurfaceTheme.primaryText(for: colorScheme)
                        )
                        .background(
                            isSelected
                                ? HomeSurfaceTheme.accentColor(for: colorScheme)
                                : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(downloadState.isRunning)
            }
        }
    }

    @ViewBuilder
    var downloadActionArea: some View {
        if downloadState.isRunning {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(
                        "正在下载 \(downloadState.completedCount)/\(downloadState.totalCount) · "
                            + "\(downloadState.currentItemLabel)"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    .lineLimit(1)
                    Spacer()
                    Text(downloadState.percentText)
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                ProgressView(value: downloadState.progressFraction)
                    .tint(HomeSurfaceTheme.accentColor(for: colorScheme))

                Button(role: .destructive) {
                    downloadState.markCancelling()
                    downloadTask?.cancel()
                } label: {
                    Text(downloadState.isCancelling ? "正在取消…" : "取消下载")
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(downloadState.isCancelling)
            }
        } else {
            VStack(spacing: 8) {
                Button {
                    startBatchDownload()
                } label: {
                    Text("开始下载")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            HomeSurfaceTheme.accentGradient(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isMutating)

                if let summaryText = downloadState.summaryText {
                    Text(summaryText)
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    // MARK: - 卡片 3：已缓存明细列表

    var cachedItemsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已缓存明细（\(summary.totalCount) 组）")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text(CacheManagementContent.inventorySchemaLabel(for: items))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            if cacheService == nil {
                Text("未接入对局占用保护服务，暂禁清理")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        HomeSurfaceTheme.warningSoftBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }

            if isLoadingInventory && items.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if items.isEmpty {
                Text("暂无缓存文件，请在上方点击批量下载")
                    .font(.system(size: 12.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        cachedItemRow(item)
                        if item.id != items.last?.id { Divider() }
                    }
                }
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Text("清空全部本地缓存")
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(
                    cacheService == nil || protectionState == .unknown
                        || summary.deletableCount == 0 || downloadState.isRunning || isMutating
                )
                .padding(.top, 4)
            }
        }
        .cacheCardStyle(colorScheme: colorScheme)
    }

    func cachedItemRow(_ item: CachedSetDisplayItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.stockName)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                    if !item.stockCode.isEmpty {
                        Text(item.stockCode)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    }
                    if item.isProtectedByPending {
                        Text("对局占用")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(HomeSurfaceTheme.warningSoftBackground(for: colorScheme), in: Capsule())
                    }
                }
                Text("\(item.dateRangeText) · \(item.sizeText)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }

            Spacer(minLength: 8)

            Button(role: .destructive) {
                Task { await deleteItem(item) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(
                        (cacheService == nil || item.isProtectedByPending)
                            ? HomeSurfaceTheme.tertiaryText(for: colorScheme)
                            : HomeSurfaceTheme.profitColor(for: colorScheme)
                    )
                    .padding(8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(cacheService == nil || item.isProtectedByPending || downloadState.isRunning || isMutating)
            .accessibilityLabel("删除 \(item.stockName)")
        }
        .padding(.vertical, 2)
    }

    func loadInventory() async {
        if let service = cacheService {
            isLoadingInventory = true
            let result = await service.loadCacheInventory()
            items = result.items
            protectionState = result.protection
            isLoadingInventory = false
            return
        }
        let cacheManager = cache
        let fallbackItems = await Task.detached(priority: .userInitiated) { [cacheManager] in
            cacheManager.listAvailable().map { file in
                CachedSetDisplayItem(
                    file: file,
                    metadata: CachedSetDisplayMetadata(
                        stockName: file.filename,
                        stockCode: "",
                        dateRangeText: "需保护服务校验",
                        isReadable: false
                    ),
                    sizeBytes: CacheFileSizeReader.byteSize(at: file.localURL),
                    isProtectedByPending: true
                )
            }
        }.value
        items = fallbackItems
        protectionState = .unknown
    }

    func startBatchDownload() {
        guard case .valid(let count) = SettingsPanelContent.validateDownloadCount(downloadCountInput) else {
            let msg = "请输入 1~20 的整数"
            downloadState.setValidationError(msg)
            presentToast(msg)
            return
        }
        downloadTask?.cancel()
        downloadState.begin(totalCount: count, firstLabel: "准备下载…")
        downloadTask = Task {
            await runDownloadBatch(count: count)
        }
    }

    func runDownloadBatch(count: Int) async {
        defer { downloadTask = nil }
        do {
            let lease = try await api.reserveTrainingSets(count: count)
            if Task.isCancelled {
                downloadState.finish(outcomes: [], wasCancelled: true)
                presentToast("已取消剩余下载任务")
                return
            }
            let (stream, continuation) = AsyncStream.makeStream(of: DownloadBatchProgressUpdate.self)
            let progressTask = Task { @MainActor in
                for await update in stream {
                    downloadState.applyProgress(update)
                }
            }
            let outcomes = await acceptance.runBatchDetailed(lease: lease) { update in
                continuation.yield(update)
            }
            continuation.finish()
            await progressTask.value

            let wasCancelled = Task.isCancelled || outcomes.contains(.cancelled)
            downloadState.finish(outcomes: outcomes, wasCancelled: wasCancelled)
            if let message = downloadState.toastMessage {
                presentToast(message)
            }
            await loadInventory()
            onDataChanged?()
        } catch {
            if error is CancellationError || Task.isCancelled {
                downloadState.finish(outcomes: [], wasCancelled: true)
                presentToast("已取消剩余下载任务")
            } else {
                let message = (error as? AppError)?.userMessage ?? "网络请求失败"
                downloadState.setRequestError(message)
                presentToast(message)
            }
        }
    }

    func deleteItem(_ item: CachedSetDisplayItem) async {
        guard let service = cacheService else {
            presentToast("未接入对局占用保护服务，暂禁清理")
            return
        }
        isMutating = true
        defer { isMutating = false }
        let outcome = await service.deleteCachedSet(item.file)
        presentToast(outcome.toastMessage)
        await loadInventory()
        if case .deleted = outcome {
            onDataChanged?()
        }
    }

    func clearAllDeletable() async {
        guard let service = cacheService else {
            presentToast("未接入对局占用保护服务，暂禁清理")
            return
        }
        isMutating = true
        defer { isMutating = false }
        let outcome = await service.clearDeletableCachedSets()
        presentToast(outcome.toastMessage)
        await loadInventory()
        if outcome.deletedCount > 0 {
            onDataChanged?()
        }
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}

private extension View {
    func cacheCardStyle(colorScheme: ColorScheme) -> some View {
        self
            .padding(16)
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
