import Foundation
import KlineTrainerContracts

enum CompatibilityOutcome: Equatable, Sendable {
    case promoteBound
    case keepLegacyUnbound
    case markConflicted
}

enum CacheCompatibilityValidator {

    static func validate(
        fileMeta: TrainingSetMeta,
        allCandles: [Period: [KLineCandle]],
        logicalFilename: String,
        schemaVersion: Int,
        trustedLeaseMeta: TrainingSetMetaItem?,
        references: CacheBindingReferences
    ) -> CompatibilityOutcome {
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              let lastCandle = atomic.last,
              lastCandle.endGlobalIndex >= 0 else {
            return .keepLegacyUnbound
        }
        let maxTick = lastCandle.endGlobalIndex

        // 1. 校验全部关联 TrainingRecord
        for record in references.records {
            guard fileMeta.stockCode == record.stockCode,
                  fileMeta.stockName == record.stockName else {
                return .keepLegacyUnbound
            }
            let (ymYear, ymMonth) = TrainingSetPeriodSemantics.startYearMonth(from: fileMeta.startDatetime)
            guard ymYear == record.startYear,
                  ymMonth == record.startMonth,
                  record.finalTick >= 0,
                  record.finalTick <= maxTick else {
                return .keepLegacyUnbound
            }
        }

        // 2. 校验关联 PendingTraining
        if let pending = references.pendingTraining {
            guard validatePendingTraining(pending, maxTick: maxTick) else {
                return .keepLegacyUnbound
            }
        }

        // 3. 校验关联 PendingReplay
        if let replay = references.pendingReplay {
            guard validatePendingReplay(replay, allCandles: allCandles, maxTick: maxTick) else {
                return .keepLegacyUnbound
            }
        }

        // 4. 无 TrainingRecord 兜底时的 PendingTraining-only 独立身份源校验
        if references.records.isEmpty, references.pendingTraining != nil {
            if let trusted = trustedLeaseMeta {
                guard let normalizedTrusted = try? CacheSHA256.normalizedCacheFilename(trusted.filename),
                      normalizedTrusted == logicalFilename,
                      trusted.schemaVersion == schemaVersion,
                      fileMeta.stockCode == trusted.stockCode else {
                    return .keepLegacyUnbound
                }
                if let parsed = DefaultFileSystemCacheManager.parseCanonicalBackendFilename(logicalFilename) {
                    guard fileMeta.stockCode == parsed.stockCode,
                          fileMeta.startDatetime == parsed.startDatetime else {
                        return .keepLegacyUnbound
                    }
                }
            } else {
                guard let parsed = DefaultFileSystemCacheManager.parseCanonicalBackendFilename(logicalFilename),
                      fileMeta.stockCode == parsed.stockCode,
                      fileMeta.startDatetime == parsed.startDatetime else {
                    return .keepLegacyUnbound
                }
            }
        } else if let trusted = trustedLeaseMeta {
            guard fileMeta.stockCode == trusted.stockCode else {
                return .keepLegacyUnbound
            }
        }

        return .promoteBound
    }

    private static func validatePendingTraining(_ pending: PendingTraining, maxTick: Int) -> Bool {
        guard pending.globalTickIndex >= 0,
              pending.globalTickIndex <= maxTick,
              pending.tradeOperations.allSatisfy({ $0.globalTick >= 0 && $0.globalTick <= maxTick }),
              (try? JSONDecoder().decode(PositionManager.self, from: pending.positionData)) != nil else {
            return false
        }
        return true
    }

    private static func validatePendingReplay(
        _ replay: PendingReplay,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int
    ) -> Bool {
        guard replay.globalTickIndex >= 0,
              replay.globalTickIndex <= maxTick,
              replay.tradeOperations.allSatisfy({ $0.globalTick >= 0 && $0.globalTick <= maxTick }),
              (try? JSONDecoder().decode(PositionManager.self, from: replay.positionData)) != nil,
              !(allCandles[replay.upperPeriod] ?? []).isEmpty,
              !(allCandles[replay.lowerPeriod] ?? []).isEmpty else {
            return false
        }
        return true
    }
}

extension DefaultFileSystemCacheManager {

    /// 解析后端生成契约 `"{stock_code}_{start_datetime}"`（去 `.sqlite`/`.zip` 后按最右 `_` 拆分，拒绝 `YYYYMM` 短日期）。
    static func parseCanonicalBackendFilename(
        _ filename: String
    ) -> (stockCode: String, startDatetime: Int64)? {
        let lower = filename.lowercased()
        let stem: String
        if lower.hasSuffix(".sqlite") {
            stem = String(filename.dropLast(7))
        } else if lower.hasSuffix(".zip") {
            stem = String(filename.dropLast(4))
        } else {
            return nil
        }
        guard let underscoreIdx = stem.lastIndex(of: "_") else {
            return nil
        }
        let stockCode = String(stem[..<underscoreIdx])
        let epochStr = String(stem[stem.index(after: underscoreIdx)...])
        guard !stockCode.isEmpty,
              !epochStr.isEmpty,
              epochStr.allSatisfy({ $0.isASCII && $0.isNumber }),
              let epoch = Int64(epochStr),
              epoch >= 1_000_000_000 else {
            return nil
        }
        return (stockCode, epoch)
    }
}
