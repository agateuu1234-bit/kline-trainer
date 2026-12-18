// ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.4.1 & §4.5.2
import Foundation

@MainActor
public protocol CacheManagementService: AnyObject {
    func loadCacheInventory() async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState)
    func deleteCachedSet(_ file: TrainingSetFile) async -> CacheDeleteOutcome
    func clearDeletableCachedSets() async -> CacheClearOutcome
}

enum CacheFileSizeReader {
    static func byteSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return max(0, (attrs?[.size] as? NSNumber)?.int64Value ?? 0)
    }
}

enum CacheSetMetadataReader {
    static func read(
        file: TrainingSetFile,
        dbFactory: any TrainingSetDBFactory,
        cache: (any CacheManager)? = nil,
        timeZone: TimeZone
    ) -> CachedSetDisplayMetadata {
        do {
            let reader: any TrainingSetReader
            if let leaseCache = cache as? any CacheLeaseProviding {
                reader = try leaseCache.acquireMetadataReader(for: file, dbFactory: dbFactory).reader
            } else {
                reader = try dbFactory.openAndVerify(
                    file: file.localURL,
                    supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
                )
            }
            defer { reader.close() }
            let meta = try reader.loadMeta()
            let dateRange = CacheManagementContent.formatDateRange(
                startEpoch: meta.startDatetime,
                endEpoch: meta.endDatetime,
                timeZone: timeZone
            )
            return CachedSetDisplayMetadata(
                stockName: meta.stockName,
                stockCode: meta.stockCode,
                dateRangeText: dateRange,
                isReadable: true
            )
        } catch {
            return CachedSetDisplayMetadata(
                stockName: file.filename,
                stockCode: "",
                dateRangeText: "文件待校验",
                isReadable: false
            )
        }
    }
}
