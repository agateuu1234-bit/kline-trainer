import Foundation
import KlineTrainerContracts

extension DefaultFileSystemCacheManager {

    private struct ScannedLegacyEntry {
        let trainingSetId: Int
        let logicalFilename: String
        let schemaVersion: Int
        let relPath: String
        let fileURL: URL
        let sha256: String
        let byteSize: Int64
        let fileMeta: TrainingSetMeta
        let allCandles: [Period: [KLineCandle]]
        let lastAccessedAtNs: Int64
        let createdAt: Int64

        var target: CacheProtectedTarget {
            CacheProtectedTarget(filename: logicalFilename, schemaVersion: schemaVersion)
        }

        func gcCandidate(allowProtectedObjectShare: Bool) -> (CacheGCUnlinkCandidate, URL) {
            (
                CacheGCUnlinkCandidate(
                    relPath: relPath,
                    logicalFilename: logicalFilename,
                    schemaVersion: schemaVersion,
                    expectedSha256: sha256,
                    allowProtectedObjectShare: allowProtectedObjectShare
                ),
                fileURL
            )
        }
    }

    private struct PendingAdoptionPlan {
        let scanned: ScannedLegacyEntry
        let isInstalled: Bool
        let hasLocalOwner: Bool
        let journalBackfills: [CacheAdoptionJournalBackfill]
    }

    private struct AdoptionPlanAccumulator {
        var conflictedTargets: [(logicalFilename: String, schemaVersion: Int, trainingSetId: Int?)] = []
        var pendingPlans: [PendingAdoptionPlan] = []
        var legacyUnboundKeep: [ScannedLegacyEntry] = []
        var journalBackfills: [CacheAdoptionJournalBackfill] = []
        var gcCandidates: [(candidate: CacheGCUnlinkCandidate, fileURL: URL)] = []
    }

    public func adoptLegacyCachesAndRunGC() throws {
        try queue.sync {
            try adoptLegacyCachesAndRunGCLocked()
        }
    }

    func adoptLegacyCachesAndRunGCLocked() throws {
        cleanStaleStagingLocked()

        let unrefFromDB = try manifestStore.runStartupGC(
            activeReaderSha256s: activeReaderShaSetLocked()
        )
        for relPath in unrefFromDB {
            if let url = try? CacheSHA256.resolveSafeCacheChild(cacheRoot: cacheRoot, relPath: relPath) {
                _ = try? CacheSHA256.unlinkIfExists(at: url)
            }
        }

        if let adoptionStore = manifestStore as? any CacheManifestAdoptionStore {
            try reconcileLegacyEntriesLocked(adoptionStore: adoptionStore)
        }

        try cleanupUnreferencedObjectsDirectoryLocked()
    }

    private func reconcileLegacyEntriesLocked(adoptionStore: any CacheManifestAdoptionStore) throws {
        let scannedEntries = scanValidLegacyEntriesLocked()
        let snapshot = try adoptionStore.fetchAdoptionSnapshot()
        let groupedByTarget = Dictionary(grouping: scannedEntries, by: \.target)

        var acc = AdoptionPlanAccumulator()
        for (target, entries) in groupedByTarget {
            if let existing = snapshot.bindingsByKey[target] {
                switch existing.bindingState {
                case .conflicted:
                    continue
                case .bound:
                    reconcileBoundTargetEntries(
                        existing: existing,
                        entries: entries,
                        snapshot: snapshot,
                        acc: &acc
                    )
                    continue
                case .legacyUnbound:
                    break
                }
            }

            if Set(entries.map(\.sha256)).count > 1 || Set(entries.map(\.trainingSetId)).count > 1 {
                acc.conflictedTargets.append((target.filename, target.schemaVersion, nil))
                continue
            }
            guard let entry = entries.first else { continue }
            try classifyUnboundLegacyEntry(entry: entry, snapshot: snapshot, acc: &acc)
        }

        try commitAdoptionAndExecuteGCLocked(adoptionStore: adoptionStore, snapshot: snapshot, acc: acc)
    }

    private func reconcileBoundTargetEntries(
        existing: CacheBindingRecord,
        entries: [ScannedLegacyEntry],
        snapshot: CacheAdoptionDBSnapshot,
        acc: inout AdoptionPlanAccumulator
    ) {
        guard let boundSha = existing.boundSha256 else { return }
        let distinctTids = Set(entries.map(\.trainingSetId))
        for entry in entries {
            // 已知绑定 SHA 严禁因外部不同 digest/ID 的遗留文件而 unpin 或删除外来原始文件。
            guard entry.sha256 == boundSha else { continue }
            if let boundTid = existing.trainingSetId {
                guard entry.trainingSetId == boundTid else { continue }
            } else if distinctTids.count > 1 {
                continue
            }

            if !existing.isInstalled {
                acc.gcCandidates.append(entry.gcCandidate(allowProtectedObjectShare: false))
                continue
            }
            let matchingLive = matchingJournalRows(for: entry, in: snapshot.journalRows)
                .filter { $0.trainingSetId == entry.trainingSetId }
            for row in matchingLive where row.contentSha256 == nil || row.logicalFilename == nil || row.schemaVersion == nil {
                acc.journalBackfills.append(makeBackfill(row: row, entry: entry))
            }
            if let existingObj = snapshot.objectsBySha[entry.sha256], existingObj.storageRelPath != entry.relPath {
                acc.gcCandidates.append(entry.gcCandidate(allowProtectedObjectShare: true))
            }
        }
    }

    private func classifyUnboundLegacyEntry(
        entry: ScannedLegacyEntry,
        snapshot: CacheAdoptionDBSnapshot,
        acc: inout AdoptionPlanAccumulator
    ) throws {
        let pathMatches = matchingJournalRows(for: entry, in: snapshot.journalRows)
        if pathMatches.contains(where: { $0.trainingSetId != entry.trainingSetId }) {
            return
        }

        let refs = try manifestStore.fetchBindingReferences(
            logicalFilename: entry.logicalFilename,
            schemaVersion: entry.schemaVersion
        )

        if !pathMatches.isEmpty {
            classifyPathMatchedLegacyEntry(entry: entry, pathMatches: pathMatches, refs: refs, snapshot: snapshot, acc: &acc)
            return
        }

        let tidRows = snapshot.journalRows.filter { $0.trainingSetId == entry.trainingSetId }
        let hasLiveSameTid = tidRows.contains { $0.state == .stored || $0.state == .confirmPending || $0.state == .confirmed }
        if tidRows.contains(where: {
            ($0.state == .stored || $0.state == .confirmPending || $0.state == .confirmed) && ($0.sqliteLocalPath?.isEmpty ?? true)
        }) {
            return
        }

        let hasPreStoredOrUnpathedRejected = !hasLiveSameTid && tidRows.contains { row in
            switch row.state {
            case .downloaded, .crcOK, .unzipped, .dbVerified: return true
            case .rejected: return row.sqliteLocalPath?.isEmpty ?? true
            case .stored, .confirmPending, .confirmed: return false
            }
        }
        if hasPreStoredOrUnpathedRejected {
            if refs.records.isEmpty && refs.pendingTraining == nil && refs.pendingReplay == nil {
                acc.gcCandidates.append(entry.gcCandidate(allowProtectedObjectShare: false))
            } else {
                acc.legacyUnboundKeep.append(entry)
            }
            return
        }

        let outcome = validateCompatibility(entry: entry, references: refs)
        if outcome == .promoteBound {
            acc.pendingPlans.append(PendingAdoptionPlan(scanned: entry, isInstalled: true, hasLocalOwner: true, journalBackfills: []))
        } else {
            acc.legacyUnboundKeep.append(entry)
        }
    }

    private func classifyPathMatchedLegacyEntry(
        entry: ScannedLegacyEntry,
        pathMatches: [AcceptanceJournalRow],
        refs: CacheBindingReferences,
        snapshot: CacheAdoptionDBSnapshot,
        acc: inout AdoptionPlanAccumulator
    ) {
        let hasLiveMatch = pathMatches.contains { $0.state == .stored || $0.state == .confirmPending || $0.state == .confirmed }
        if hasLiveMatch {
            if validateCompatibility(entry: entry, references: refs) == .promoteBound {
                let backfills = pathMatches.map { makeBackfill(row: $0, entry: entry) }
                acc.pendingPlans.append(PendingAdoptionPlan(scanned: entry, isInstalled: true, hasLocalOwner: false, journalBackfills: backfills))
            } else {
                acc.legacyUnboundKeep.append(entry)
            }
            return
        }

        if pathMatches.allSatisfy({ $0.state == .rejected }) {
            acc.journalBackfills.append(contentsOf: pathMatches.map { makeBackfill(row: $0, entry: entry) })
            let isPendingProtected = snapshot.protection.pendingTargets.contains(entry.target)
                || activeReaderCounts[entry.sha256, default: 0] > 0
            if isPendingProtected {
                if validateCompatibility(entry: entry, references: refs) == .promoteBound {
                    acc.pendingPlans.append(PendingAdoptionPlan(scanned: entry, isInstalled: false, hasLocalOwner: false, journalBackfills: []))
                } else {
                    acc.legacyUnboundKeep.append(entry)
                }
            } else {
                acc.gcCandidates.append(entry.gcCandidate(allowProtectedObjectShare: false))
            }
            return
        }

        if refs.records.isEmpty && refs.pendingTraining == nil && refs.pendingReplay == nil {
            acc.gcCandidates.append(entry.gcCandidate(allowProtectedObjectShare: false))
        } else {
            acc.legacyUnboundKeep.append(entry)
        }
    }

    private func commitAdoptionAndExecuteGCLocked(
        adoptionStore: any CacheManifestAdoptionStore,
        snapshot: CacheAdoptionDBSnapshot,
        acc: AdoptionPlanAccumulator
    ) throws {
        var objectsToEnsure: [CacheAdoptionObjectInsert] = []
        var bindingsToUpsert: [CacheAdoptionBindingUpsert] = []
        var journalBackfills = acc.journalBackfills
        var gcCandidates = acc.gcCandidates

        let plansBySha = Dictionary(grouping: acc.pendingPlans, by: \.scanned.sha256)
        for sha in plansBySha.keys.sorted() {
            guard let plans = plansBySha[sha], !plans.isEmpty else { continue }
            let sortedPlans = plans.sorted { $0.scanned.relPath < $1.scanned.relPath }
            let canonicalRelPath = snapshot.objectsBySha[sha]?.storageRelPath ?? sortedPlans[0].scanned.relPath
            if snapshot.objectsBySha[sha] == nil {
                let first = sortedPlans[0].scanned
                objectsToEnsure.append(CacheAdoptionObjectInsert(
                    contentSha256: sha,
                    storageRelPath: canonicalRelPath,
                    schemaVersion: first.schemaVersion,
                    byteSize: first.byteSize,
                    stockCode: first.fileMeta.stockCode,
                    stockName: first.fileMeta.stockName,
                    startDatetime: first.fileMeta.startDatetime,
                    endDatetime: first.fileMeta.endDatetime,
                    lastAccessedAtNs: first.lastAccessedAtNs,
                    createdAt: first.createdAt
                ))
            }
            for plan in sortedPlans {
                bindingsToUpsert.append(CacheAdoptionBindingUpsert(
                    logicalFilename: plan.scanned.logicalFilename,
                    schemaVersion: plan.scanned.schemaVersion,
                    boundSha256: sha,
                    trainingSetId: plan.scanned.trainingSetId,
                    bindingState: .bound,
                    isInstalled: plan.isInstalled,
                    hasLocalOwner: plan.hasLocalOwner
                ))
                journalBackfills.append(contentsOf: plan.journalBackfills)
                if plan.scanned.relPath != canonicalRelPath {
                    gcCandidates.append(plan.scanned.gcCandidate(allowProtectedObjectShare: true))
                }
            }
        }

        for entry in acc.legacyUnboundKeep {
            bindingsToUpsert.append(CacheAdoptionBindingUpsert(
                logicalFilename: entry.logicalFilename,
                schemaVersion: entry.schemaVersion,
                boundSha256: nil,
                trainingSetId: entry.trainingSetId,
                bindingState: .legacyUnbound,
                isInstalled: false,
                hasLocalOwner: false
            ))
        }

        let batch = CacheAdoptionWriteBatch(
            conflictedTargets: acc.conflictedTargets,
            objectsToEnsure: objectsToEnsure,
            bindingsToUpsert: bindingsToUpsert,
            journalBackfills: journalBackfills
        )
        try adoptionStore.applyAdoptionWriteBatch(batch)

        guard !gcCandidates.isEmpty else { return }
        let safeRelPaths = Set(try adoptionStore.filterSafeUnlinkPaths(
            candidates: gcCandidates.map(\.candidate),
            activeReaderSha256s: activeReaderShaSetLocked()
        ))
        for item in gcCandidates where safeRelPaths.contains(item.candidate.relPath) {
            if let expectedSha = item.candidate.expectedSha256 {
                guard let (actualSha, _) = try? CacheSHA256.sha256AndSize(of: item.fileURL),
                      actualSha == expectedSha else {
                    continue
                }
            }
            do {
                _ = try CacheSHA256.unlinkIfExists(at: item.fileURL)
            } catch {
                log.error("adoption unlink failed for \(item.candidate.relPath, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func validateCompatibility(entry: ScannedLegacyEntry, references: CacheBindingReferences) -> CompatibilityOutcome {
        CacheCompatibilityValidator.validate(
            fileMeta: entry.fileMeta,
            allCandles: entry.allCandles,
            logicalFilename: entry.logicalFilename,
            schemaVersion: entry.schemaVersion,
            trustedLeaseMeta: nil,
            references: references
        )
    }

    private func makeBackfill(row: AcceptanceJournalRow, entry: ScannedLegacyEntry) -> CacheAdoptionJournalBackfill {
        CacheAdoptionJournalBackfill(
            rowId: row.id,
            contentSha256: entry.sha256,
            logicalFilename: entry.logicalFilename,
            schemaVersion: entry.schemaVersion
        )
    }

    private func scanValidLegacyEntriesLocked() -> [ScannedLegacyEntry] {
        var results: [ScannedLegacyEntry] = []
        if let rootEntries = try? FileManager.default.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            results.append(contentsOf: rootEntries.compactMap { inspectLegacyFileLocked($0, expectedGeneration: nil) })
        }

        let generationsRoot = cacheRoot.appendingPathComponent("generations", isDirectory: true)
        if let genDirs = try? FileManager.default.contentsOfDirectory(
            at: generationsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for genDir in genDirs {
                let dirName = genDir.lastPathComponent
                guard dirName.hasPrefix("v"),
                      let dirGen = Int(dirName.dropFirst()),
                      dirGen >= 3,
                      SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(dirGen),
                      dirName == "v\(dirGen)",
                      let genEntries = try? FileManager.default.contentsOfDirectory(
                          at: genDir,
                          includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                          options: [.skipsHiddenFiles]
                      ) else {
                    continue
                }
                results.append(contentsOf: genEntries.compactMap { inspectLegacyFileLocked($0, expectedGeneration: dirGen) })
            }
        }
        return results.sorted { $0.relPath < $1.relPath }
    }

    private func inspectLegacyFileLocked(_ entry: URL, expectedGeneration: Int?) -> ScannedLegacyEntry? {
        let ext = entry.pathExtension
        guard ext.lowercased() == "sqlite", !entry.lastPathComponent.hasPrefix(".staging-") else { return nil }
        let parts = entry.deletingPathExtension().lastPathComponent.components(separatedBy: "__")
        guard parts.count >= 2, let tid = Int(parts[0]) else { return nil }

        let filename: String
        let relPath: String
        let allowedVersions: Set<Int>
        if let dirGen = expectedGeneration {
            guard parts.count >= 3, parts[1] == "v\(dirGen)" else { return nil }
            filename = parts.dropFirst(2).joined(separator: "__") + ".\(ext)"
            relPath = "generations/v\(dirGen)/\(entry.lastPathComponent)"
            allowedVersions = [dirGen]
        } else {
            filename = parts.dropFirst().joined(separator: "__") + ".\(ext)"
            relPath = entry.lastPathComponent
            allowedVersions = [2]
        }
        guard (try? CacheSHA256.validateFilenameSafety(filename)) != nil,
              let reader = try? dbFactory.openAndVerify(file: entry, supportedSchemaVersions: allowedVersions) else {
            return nil
        }
        let actualVersion = reader.schemaVersion
        let fileMeta: TrainingSetMeta
        let allCandles: [Period: [KLineCandle]]
        do {
            fileMeta = try reader.loadMeta()
            allCandles = try reader.loadAllCandles()
            reader.close()
        } catch {
            reader.close()
            return nil
        }
        guard let (sha256, byteSize) = try? CacheSHA256.sha256AndSize(of: entry) else { return nil }
        let rawAttrs = (try? FileManager.default.attributesOfItem(atPath: entry.path)) ?? [:]
        let mtime = (rawAttrs[.modificationDate] as? Date) ?? Date()
        let ctime = (rawAttrs[.creationDate] as? Date) ?? mtime
        return ScannedLegacyEntry(
            trainingSetId: tid,
            logicalFilename: filename,
            schemaVersion: actualVersion,
            relPath: relPath,
            fileURL: entry,
            sha256: sha256,
            byteSize: byteSize,
            fileMeta: fileMeta,
            allCandles: allCandles,
            lastAccessedAtNs: Int64(mtime.timeIntervalSince1970 * 1_000_000_000),
            createdAt: Int64(ctime.timeIntervalSince1970)
        )
    }

    private func matchingJournalRows(for entry: ScannedLegacyEntry, in journalRows: [AcceptanceJournalRow]) -> [AcceptanceJournalRow] {
        let canonicalEntryPath = entry.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        return journalRows.filter { row in
            if let lp = row.sqliteLocalPath, !lp.isEmpty {
                if lp.hasPrefix("/") {
                    if URL(fileURLWithPath: lp).standardizedFileURL.resolvingSymlinksInPath().path == canonicalEntryPath {
                        return true
                    }
                } else if lp == entry.relPath {
                    return true
                }
            }
            return row.logicalFilename == entry.logicalFilename
                && row.schemaVersion == entry.schemaVersion
                && row.contentSha256 == entry.sha256
        }
    }

    private func cleanupUnreferencedObjectsDirectoryLocked() throws {
        let objectsDir = objectsDirectoryURL()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: objectsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var protectedPendingShas: Set<String> = []
        var inFlightPaths: Set<String> = []
        var inFlightShas: Set<String> = []
        if let adoptionStore = manifestStore as? any CacheManifestAdoptionStore {
            let snapshot = try adoptionStore.fetchAdoptionSnapshot()
            if snapshot.protection.isUnknown { return }
            inFlightPaths.formUnion(snapshot.protection.inFlightJournalPaths)
            inFlightShas.formUnion(snapshot.protection.inFlightJournalShas)
            for (target, binding) in snapshot.bindingsByKey where snapshot.protection.pendingTargets.contains(target) {
                if let sha = binding.boundSha256 {
                    protectedPendingShas.insert(sha)
                }
            }
        }
        if let journalDAO = manifestStore as? any AcceptanceJournalDAO {
            let rows = ((try? journalDAO.listByState(.stored)) ?? []) + ((try? journalDAO.listByState(.confirmPending)) ?? [])
            for row in rows {
                if let p = row.sqliteLocalPath, !p.isEmpty { inFlightPaths.insert(p) }
                if let sha = row.contentSha256, !sha.isEmpty { inFlightShas.insert(sha) }
            }
        }
        let activeShas = activeReaderShaSetLocked()
        for entry in entries {
            let filename = entry.lastPathComponent
            if filename.hasPrefix(".staging-") || entry.pathExtension.lowercased() != "sqlite" { continue }
            let stem = entry.deletingPathExtension().lastPathComponent
            let relPath = "objects/\(filename)"
            if inFlightPaths.contains(relPath) { continue }
            if CacheSHA256.isValidSha256Hex(stem) {
                if activeShas.contains(stem) || inFlightShas.contains(stem) || protectedPendingShas.contains(stem) {
                    continue
                }
                if (try? manifestStore.fetchObject(sha256: stem)) != nil { continue }
            } else if let (sha, _) = try? CacheSHA256.sha256AndSize(of: entry),
                      let obj = try? manifestStore.fetchObject(sha256: sha),
                      obj.storageRelPath == relPath {
                continue
            }
            _ = try? CacheSHA256.unlinkIfExists(at: entry)
        }
    }
}
