// ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementContent.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.5.1
import Foundation

public enum CacheProtectionState: Equatable, Sendable {
    case known(Set<String>)
    case unknown

    public func isProtected(filename: String) -> Bool {
        switch self {
        case .known(let names): return names.contains(filename)
        case .unknown: return true
        }
    }
}

public struct CacheProtectedTarget: Hashable, Sendable {
    public let filename: String
    public let schemaVersion: Int

    public init(filename: String, schemaVersion: Int) {
        self.filename = filename
        self.schemaVersion = schemaVersion
    }
}

public enum CacheTargetProtectionState: Equatable, Sendable {
    case known(Set<CacheProtectedTarget>)
    case unknown

    public func isProtected(filename: String, schemaVersion: Int) -> Bool {
        switch self {
        case .known(let targets):
            return targets.contains(CacheProtectedTarget(filename: filename, schemaVersion: schemaVersion))
        case .unknown:
            return true
        }
    }

    public var filenameState: CacheProtectionState {
        switch self {
        case .known(let targets): return .known(Set(targets.map(\.filename)))
        case .unknown: return .unknown
        }
    }
}

public struct CachedSetDisplayMetadata: Equatable, Sendable {
    public let stockName: String
    public let stockCode: String
    public let dateRangeText: String
    public let isReadable: Bool

    public init(
        stockName: String,
        stockCode: String,
        dateRangeText: String,
        isReadable: Bool
    ) {
        self.stockName = stockName
        self.stockCode = stockCode
        self.dateRangeText = dateRangeText
        self.isReadable = isReadable
    }
}

public struct CachedSetDisplayItem: Identifiable, Equatable, Sendable {
    public let file: TrainingSetFile
    public let metadata: CachedSetDisplayMetadata
    public let sizeBytes: Int64
    public let sizeText: String
    public let isProtectedByPending: Bool

    public var id: String { "\(file.id):v\(file.schemaVersion):\(file.filename)" }
    public var stockName: String { metadata.stockName }
    public var stockCode: String { metadata.stockCode }
    public var dateRangeText: String { metadata.dateRangeText }
    public var isReadable: Bool { metadata.isReadable }

    public init(
        file: TrainingSetFile,
        metadata: CachedSetDisplayMetadata,
        sizeBytes: Int64,
        sizeText: String,
        isProtectedByPending: Bool
    ) {
        self.file = file
        self.metadata = metadata
        self.sizeBytes = sizeBytes
        self.sizeText = sizeText
        self.isProtectedByPending = isProtectedByPending
    }

    public init(
        file: TrainingSetFile,
        metadata: CachedSetDisplayMetadata,
        sizeBytes: Int64,
        isProtectedByPending: Bool
    ) {
        self.init(
            file: file,
            metadata: metadata,
            sizeBytes: sizeBytes,
            sizeText: CacheManagementContent.formatByteSize(sizeBytes),
            isProtectedByPending: isProtectedByPending
        )
    }
}

public struct CacheStorageSummary: Equatable, Sendable {
    public let totalCount: Int
    public let maxCount: Int
    public let totalBytes: Int64
    public let totalSizeText: String
    public let capacityText: String
    public let capacityRatio: Double
    public let protectedCount: Int
    public let deletableCount: Int

    public init(
        totalCount: Int,
        maxCount: Int = 20,
        totalBytes: Int64,
        protectedCount: Int = 0,
        deletableCount: Int? = nil
    ) {
        let clampedTotal = max(0, totalCount)
        let safeMax = max(1, maxCount)
        let clampedBytes = max(0, totalBytes)
        let clampedProtected = min(clampedTotal, max(0, protectedCount))
        let resolvedDeletable = deletableCount.map { max(0, $0) } ?? max(0, clampedTotal - clampedProtected)
        let sizeText = CacheManagementContent.formatByteSize(clampedBytes)
        self.totalCount = clampedTotal
        self.maxCount = maxCount
        self.totalBytes = clampedBytes
        self.totalSizeText = sizeText
        self.capacityText = "已占 \(sizeText) · \(clampedTotal) / \(maxCount) 组"
        self.capacityRatio = min(1.0, max(0.0, Double(clampedTotal) / Double(safeMax)))
        self.protectedCount = clampedProtected
        self.deletableCount = resolvedDeletable
    }
}

public enum CacheDeleteOutcome: Equatable, Sendable {
    case deleted(freedBytes: Int64)
    case blockedByPending
    case blockedByProtectionUnknown
    case blockedByActiveTraining
    case failed(AppError)

    public var toastMessage: String {
        switch self {
        case .deleted(let freedBytes):
            return "已删除缓存，释放 \(CacheManagementContent.formatByteSize(freedBytes))"
        case .blockedByPending:
            return "该训练组正被进行中对局占用，请先完成训练或重置资金后再删除"
        case .blockedByProtectionUnknown:
            return "无法确认进行中对局状态，已保护本地缓存不被删除"
        case .blockedByActiveTraining:
            return "当前有进行中训练页面，暂不可删除缓存"
        case .failed(let error):
            return error.userMessage
        }
    }
}

public struct CacheClearOutcome: Equatable, Sendable {
    public let deletedCount: Int
    public let skippedProtectedCount: Int
    public let failedCount: Int
    public let freedBytes: Int64
    public let blockedByActiveTraining: Bool

    public init(
        deletedCount: Int,
        skippedProtectedCount: Int,
        failedCount: Int,
        freedBytes: Int64,
        blockedByActiveTraining: Bool = false
    ) {
        self.deletedCount = deletedCount
        self.skippedProtectedCount = skippedProtectedCount
        self.failedCount = failedCount
        self.freedBytes = freedBytes
        self.blockedByActiveTraining = blockedByActiveTraining
    }

    public var toastMessage: String {
        if blockedByActiveTraining {
            return "当前有进行中训练页面，暂不可清空缓存"
        }
        if deletedCount == 0 && failedCount == 0 {
            return skippedProtectedCount > 0
                ? "当前缓存均被进行中对局占用，未清理"
                : "当前没有可清理的本地缓存"
        }
        if deletedCount == 0 {
            return skippedProtectedCount > 0
                ? "清理失败 \(failedCount) 组，已保留 \(skippedProtectedCount) 组进行中对局占用"
                : "清理失败 \(failedCount) 组，请稍后重试"
        }
        return partialOrClearedToast
    }

    private var partialOrClearedToast: String {
        let freedText = CacheManagementContent.formatByteSize(freedBytes)
        switch (skippedProtectedCount > 0, failedCount > 0) {
        case (false, false):
            return "已清空 \(deletedCount) 组缓存，释放 \(freedText)"
        case (true, false):
            return "已清空 \(deletedCount) 组，释放 \(freedText)（保留 \(skippedProtectedCount) 组进行中对局占用）"
        case (false, true):
            return "已清理 \(deletedCount) 组，释放 \(freedText)，\(failedCount) 组清理失败"
        case (true, true):
            return "已清理 \(deletedCount) 组，释放 \(freedText)（保留 \(skippedProtectedCount) 组进行中对局占用，\(failedCount) 组失败）"
        }
    }
}

public enum CacheManagementContent {
    private static let kibibyte: Int64 = 1024
    private static let mebibyte: Int64 = 1_048_576
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func formatByteSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        if bytes < kibibyte { return "\(bytes) B" }
        if bytes < mebibyte { return "\(bytes / kibibyte) KB" }
        return String(format: "%.1f MB", locale: posixLocale, Double(bytes) / Double(mebibyte))
    }

    public static func formatDateRange(
        startEpoch: Int64,
        endEpoch: Int64,
        timeZone: TimeZone = .current
    ) -> String {
        guard startEpoch > 0, endEpoch > 0, endEpoch >= startEpoch else {
            return "时间范围未知"
        }
        let formatter = DateFormatter()
        formatter.locale = posixLocale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let start = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(startEpoch)))
        let end = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(endEpoch)))
        return "\(start) → \(end)"
    }

    public static func clearConfirmMessage(
        summary: CacheStorageSummary,
        protection: CacheProtectionState
    ) -> String {
        if protection == .unknown {
            return "无法确认进行中对局占用状态，为保护本地训练数据，清空操作已暂停。"
        }
        if summary.protectedCount > 0 {
            return "当前共有 \(summary.totalCount) 组缓存（\(summary.totalSizeText)），" +
                "本次将清理 \(summary.deletableCount) 组空闲缓存，" +
                "并自动保留 \(summary.protectedCount) 组进行中对局占用；历史训练记录保留。"
        }
        return "将删除全部 \(summary.totalCount) 组本地缓存（释放 \(summary.totalSizeText)）；历史训练记录保留，后续可随时重新下载。"
    }

    public static func makeSummary(
        items: [CachedSetDisplayItem],
        protection: CacheProtectionState,
        maxCount: Int = 20
    ) -> CacheStorageSummary {
        let totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let protectedCount = items.filter {
            $0.isProtectedByPending || protection.isProtected(filename: $0.file.filename)
        }.count
        return CacheStorageSummary(
            totalCount: items.count,
            maxCount: maxCount,
            totalBytes: totalBytes,
            protectedCount: protectedCount,
            deletableCount: max(0, items.count - protectedCount)
        )
    }

    public static func inventorySchemaLabel(for items: [CachedSetDisplayItem]) -> String {
        let versions = Array(Set(items.map(\.file.schemaVersion).filter { $0 > 0 })).sorted()
        guard !versions.isEmpty else {
            return ".sqlite"
        }
        let versionText = versions.map { "v\($0)" }.joined(separator: " / ")
        return "\(versionText) · .sqlite"
    }
}
