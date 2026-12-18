import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("CacheManagementContent & SettingsRoute")
struct CacheManagementContentTests {

    private func sampleFile(id: Int, filename: String = "set.sqlite", schemaVersion: Int = 2) -> TrainingSetFile {
        TrainingSetFile(
            id: id,
            filename: filename,
            localURL: URL(fileURLWithPath: "/tmp/\(filename)"),
            schemaVersion: schemaVersion,
            lastAccessedAt: 1_700_000_000,
            downloadedAt: 1_700_000_000
        )
    }

    @Test("SettingsRoute：四个路由可 Hashable 比较")
    func settingsRouteHashable() {
        let routes: Set<SettingsRoute> = [.root, .cache, .capital, .commission]
        #expect(routes.count == 4)
        #expect(routes.contains(.cache))
    }

    @Test("formatByteSize：B / KB / MB 确定性格式")
    func formatByteSizeCases() {
        #expect(CacheManagementContent.formatByteSize(-5) == "0 B")
        #expect(CacheManagementContent.formatByteSize(0) == "0 B")
        #expect(CacheManagementContent.formatByteSize(512) == "512 B")
        #expect(CacheManagementContent.formatByteSize(1536) == "1 KB")
        #expect(CacheManagementContent.formatByteSize(4_300_000) == "4.1 MB")
    }

    @Test("formatDateRange：固定时区区间与非法兜底")
    func formatDateRangeCases() {
        guard let shanghai = TimeZone(secondsFromGMT: 8 * 3600) else {
            Issue.record("TimeZone initialization failed")
            return
        }
        // 2024-01-02 00:00:00 +0800 -> 1704124800, 2024-03-15 00:00:00 +0800 -> 1710432000
        let normal = CacheManagementContent.formatDateRange(
            startEpoch: 1_704_124_800,
            endEpoch: 1_710_432_000,
            timeZone: shanghai
        )
        #expect(normal == "2024-01-02 → 2024-03-15")
        #expect(CacheManagementContent.formatDateRange(startEpoch: 1_710_432_000, endEpoch: 1_704_124_800, timeZone: shanghai) == "时间范围未知")
        #expect(CacheManagementContent.formatDateRange(startEpoch: 0, endEpoch: 1_710_432_000, timeZone: shanghai) == "时间范围未知")
        #expect(CacheManagementContent.formatDateRange(startEpoch: -1, endEpoch: 1_710_432_000, timeZone: shanghai) == "时间范围未知")
    }

    @Test("CacheStorageSummary：容量文案与 ratio clamp [0, 1]")
    func storageSummaryFormattingAndClamping() {
        let bytes19_5MB: Int64 = 20_447_232
        let summary = CacheStorageSummary(totalCount: 5, maxCount: 20, totalBytes: bytes19_5MB, protectedCount: 1)
        #expect(summary.totalSizeText == "19.5 MB")
        #expect(summary.capacityText == "已占 19.5 MB · 5 / 20 组")
        #expect(abs(summary.capacityRatio - 0.25) < 1e-9)
        #expect(summary.protectedCount == 1)
        #expect(summary.deletableCount == 4)

        let overLimit = CacheStorageSummary(totalCount: 25, maxCount: 20, totalBytes: 0, protectedCount: 0)
        #expect(overLimit.capacityRatio == 1.0)

        let negativeCount = CacheStorageSummary(totalCount: -2, maxCount: 20, totalBytes: 0, protectedCount: 0)
        #expect(negativeCount.capacityRatio == 0.0)
        #expect(negativeCount.capacityText == "已占 0 B · 0 / 20 组")
    }

    @Test("makeSummary：unknown 状态 fail-closed 全数保护")
    func makeSummaryFailClosedOnUnknown() {
        let meta = CachedSetDisplayMetadata(
            stockName: "贵州茅台",
            stockCode: "600519",
            dateRangeText: "2024-01-01 → 2024-06-01",
            isReadable: true
        )
        let item1 = CachedSetDisplayItem(
            file: sampleFile(id: 1, filename: "a.sqlite"),
            metadata: meta,
            sizeBytes: 1_048_576,
            sizeText: "1.0 MB",
            isProtectedByPending: false
        )
        let item2 = CachedSetDisplayItem(
            file: sampleFile(id: 2, filename: "b.sqlite"),
            metadata: meta,
            sizeBytes: 1_048_576,
            sizeText: "1.0 MB",
            isProtectedByPending: true
        )

        #expect(item1.id == "1:v2:a.sqlite")
        #expect(item1.stockName == "贵州茅台")
        #expect(item1.stockCode == "600519")
        #expect(item1.isReadable == true)

        let knownSummary = CacheManagementContent.makeSummary(items: [item1, item2], protection: .known(["b.sqlite"]))
        #expect(knownSummary.protectedCount == 1)
        #expect(knownSummary.deletableCount == 1)

        let unknownSummary = CacheManagementContent.makeSummary(items: [item1, item2], protection: .unknown)
        #expect(unknownSummary.protectedCount == 2)
        #expect(unknownSummary.deletableCount == 0)
    }

    @Test("CacheDeleteOutcome.toastMessage：五种结局诚实文案")
    func deleteOutcomeToasts() {
        #expect(CacheDeleteOutcome.deleted(freedBytes: 4_300_000).toastMessage == "已删除缓存，释放 4.1 MB")
        #expect(CacheDeleteOutcome.blockedByPending.toastMessage == "该训练组正被进行中对局占用，请先完成训练或重置资金后再删除")
        #expect(CacheDeleteOutcome.blockedByProtectionUnknown.toastMessage == "无法确认进行中对局状态，已保护本地缓存不被删除")
        #expect(CacheDeleteOutcome.blockedByActiveTraining.toastMessage == "当前有进行中训练页面，暂不可删除缓存")
        let err = AppError.persistence(.ioError("detail"))
        #expect(CacheDeleteOutcome.failed(err).toastMessage == err.userMessage)
    }

    @Test("CacheClearOutcome.toastMessage 与 clearConfirmMessage：覆盖激活训练、部分跳过、全保护、全清空与 unknown")
    func clearOutcomeAndConfirmMessages() {
        let activeBlocked = CacheClearOutcome(
            deletedCount: 0,
            skippedProtectedCount: 0,
            failedCount: 0,
            freedBytes: 0,
            blockedByActiveTraining: true
        )
        #expect(activeBlocked.toastMessage == "当前有进行中训练页面，暂不可清空缓存")

        let allProtected = CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 3, failedCount: 0, freedBytes: 0)
        #expect(allProtected.toastMessage == "当前缓存均被进行中对局占用，未清理")

        let partial = CacheClearOutcome(deletedCount: 4, skippedProtectedCount: 2, failedCount: 0, freedBytes: 4_194_304)
        #expect(partial.toastMessage == "已清空 4 组，释放 4.0 MB（保留 2 组进行中对局占用）")

        let partialV3Bytes = CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 36_864)
        #expect(partialV3Bytes.toastMessage == "已清空 1 组，释放 36 KB（保留 1 组进行中对局占用）")

        let partialZeroBytesShared = CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 0)
        #expect(partialZeroBytesShared.toastMessage == "已清空 1 组，释放 0 B（保留 1 组进行中对局占用）")

        let partialWithFailures = CacheClearOutcome(deletedCount: 2, skippedProtectedCount: 0, failedCount: 1, freedBytes: 2_048)
        #expect(partialWithFailures.toastMessage == "已清理 2 组，释放 2 KB，1 组清理失败")

        let mixedZeroBytes = CacheClearOutcome(deletedCount: 2, skippedProtectedCount: 1, failedCount: 1, freedBytes: 0)
        #expect(mixedZeroBytes.toastMessage == "已清理 2 组，释放 0 B（保留 1 组进行中对局占用，1 组失败）")

        let failedOnlyWithProtected = CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 1, failedCount: 2, freedBytes: 0)
        #expect(failedOnlyWithProtected.toastMessage == "清理失败 2 组，已保留 1 组进行中对局占用")

        let allCleared = CacheClearOutcome(deletedCount: 3, skippedProtectedCount: 0, failedCount: 0, freedBytes: 3_145_728)
        #expect(allCleared.toastMessage == "已清空 3 组缓存，释放 3.0 MB")

        let empty = CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 0, failedCount: 0, freedBytes: 0)
        #expect(empty.toastMessage == "当前没有可清理的本地缓存")

        let unknownSummary = CacheStorageSummary(totalCount: 2, maxCount: 20, totalBytes: 2_097_152, protectedCount: 2)
        let unknownMsg = CacheManagementContent.clearConfirmMessage(summary: unknownSummary, protection: .unknown)
        #expect(unknownMsg.contains("无法确认"))
        #expect(unknownMsg.contains("暂停"))

        let mixedSummary = CacheStorageSummary(totalCount: 5, maxCount: 20, totalBytes: 5_242_880, protectedCount: 2)
        let mixedMsg = CacheManagementContent.clearConfirmMessage(summary: mixedSummary, protection: .known(["a", "b"]))
        #expect(mixedMsg.contains("5 组"))
        #expect(mixedMsg.contains("3 组"))
        #expect(mixedMsg.contains("保留 2 组"))
        #expect(mixedMsg.contains("历史训练记录保留"))

        let cleanSummary = CacheStorageSummary(totalCount: 3, maxCount: 20, totalBytes: 3_145_728, protectedCount: 0)
        let cleanMsg = CacheManagementContent.clearConfirmMessage(summary: cleanSummary, protection: .known([]))
        #expect(cleanMsg.contains("3 组"))
        #expect(cleanMsg.contains("3.0 MB"))
        #expect(cleanMsg.contains("重新下载"))
    }

    @Test("CachedSetDisplayItem.id：同 file.id 不同代次（v2 vs v3）保持互异 SwiftUI 身份")
    func cachedSetDisplayItemDistinctIdentityAcrossGenerations() {
        let meta = CachedSetDisplayMetadata(
            stockName: "同id测试",
            stockCode: "000001",
            dateRangeText: "2024-01-01 → 2024-06-01",
            isReadable: true
        )
        let fV2 = TrainingSetFile(
            id: 42,
            filename: "dup.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/42__dup.sqlite"),
            schemaVersion: 2,
            lastAccessedAt: 1_700_000_000,
            downloadedAt: 1_700_000_000
        )
        let fV3 = TrainingSetFile(
            id: 42,
            filename: "dup.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/generations/v3/42__v3__dup.sqlite"),
            schemaVersion: 3,
            lastAccessedAt: 1_700_000_000,
            downloadedAt: 1_700_000_000
        )
        let itemV2 = CachedSetDisplayItem(
            file: fV2, metadata: meta, sizeBytes: 1024, sizeText: "1 KB", isProtectedByPending: false)
        let itemV3 = CachedSetDisplayItem(
            file: fV3, metadata: meta, sizeBytes: 2048, sizeText: "2 KB", isProtectedByPending: false)
        #expect(itemV2.id != itemV3.id)
        #expect(itemV2.id == "42:v2:dup.sqlite")
        #expect(itemV3.id == "42:v3:dup.sqlite")
    }

    @Test("inventorySchemaLabel：按实际展示库存代次呈现 v2 / v3 / 共存 / 空库存中性文案")
    func inventorySchemaLabelReflectsActualGenerations() {
        let meta = CachedSetDisplayMetadata(
            stockName: "示例训练股",
            stockCode: "600001",
            dateRangeText: "2023-07-31 → 2023-12-01",
            isReadable: true
        )
        let itemV2 = CachedSetDisplayItem(
            file: sampleFile(id: 1, filename: "a.sqlite", schemaVersion: 2),
            metadata: meta, sizeBytes: 1024, isProtectedByPending: false
        )
        let itemV3 = CachedSetDisplayItem(
            file: sampleFile(id: 2, filename: "b.sqlite", schemaVersion: 3),
            metadata: meta, sizeBytes: 2048, isProtectedByPending: false
        )

        #expect(CacheManagementContent.inventorySchemaLabel(for: []) == ".sqlite")
        #expect(CacheManagementContent.inventorySchemaLabel(for: [itemV2]) == "v2 · .sqlite")
        #expect(CacheManagementContent.inventorySchemaLabel(for: [itemV3]) == "v3 · .sqlite")
        #expect(CacheManagementContent.inventorySchemaLabel(for: [itemV3, itemV2, itemV3]) == "v2 / v3 · .sqlite")
    }
}
