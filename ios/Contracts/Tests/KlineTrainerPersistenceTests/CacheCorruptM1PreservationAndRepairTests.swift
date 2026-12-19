#if DEBUG
import CryptoKit
import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("CacheCorruptM1PreservationAndRepairTests")
struct CacheCorruptM1PreservationAndRepairTests {

    private static let baseTimestamp: Int64 = 1_700_000_000
    private static let paneA = SessionPeriodPaneState(
        periodOrder: [.m1, .m15, .daily],
        paneMode: .dual,
        activePanel: .upper,
        singlePaneReturnSide: .upper
    )
    private static let paneB = SessionPeriodPaneState(
        periodOrder: [.m5, .m60, .daily],
        paneMode: .single(.lower),
        activePanel: .lower,
        singlePaneReturnSide: .lower
    )

    private struct Env {
        let dir: URL
        let appDB: DefaultAppDB
        let cacheRoot: URL
        let cache: DefaultFileSystemCacheManager
        let dbFactory = DefaultTrainingSetDBFactory()

        func cleanup() {
            try? FileManager.default.removeItem(at: dir)
        }

        @MainActor
        func makeCoordinator() -> TrainingSessionCoordinator {
            TrainingSessionCoordinator(
                dbFactory: dbFactory,
                recordRepo: appDB,
                pendingRepo: appDB,
                pendingReplayRepo: appDB,
                reviewArchiveRepo: appDB,
                finalization: appDB,
                settingsDAO: appDB,
                cache: cache,
                settings: SettingsStore(settingsDAO: appDB)
            )
        }
    }

    private func makeEnv() throws -> Env {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheM1Repair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        let appDB = try DefaultAppDB(dbPath: dbURL)
        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        return Env(dir: dir, appDB: appDB, cacheRoot: cacheRoot, cache: cache)
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func makeHealthySqlite(
        stockCode: String = "600001",
        schemaVersion: Int = 3,
        startOffset: Int64 = 0,
        emptyKlines: Bool = false
    ) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        let start = Self.baseTimestamp + startOffset
        if schemaVersion == 3 {
            opts.meta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: "测试\(stockCode)",
                startDatetime: start,
                endDatetime: start + 7 * 60
            )
            if emptyKlines {
                opts.candles = []
            } else {
                let m1 = (0..<8).map { i in (start + Int64(i) * 60, Optional(i), i) }
                let tLast = start + 7 * 60
                opts.candles = [
                    (.m1, m1),
                    (.m3, [(start + 2 * 60, nil, 2), (tLast, nil, 7)]),
                    (.m5, [(start + 4 * 60, nil, 4), (tLast, nil, 7)]),
                    (.m15, [(tLast, nil, 7)]),
                    (.m30, [(tLast, nil, 7)]),
                    (.m60, [(tLast, nil, 7)]),
                    (.daily, [(1_699_977_600, nil, 7)]),
                    (.weekly, [(1_699_804_800, nil, 7)]),
                    (.monthly, [(1_698_768_000, nil, 7)])
                ]
            }
        } else {
            opts.meta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: "测试\(stockCode)v2",
                startDatetime: start,
                endDatetime: start + 7 * 180
            )
            if emptyKlines {
                opts.candles = []
            } else {
                let m3 = (0..<8).map { i in (start + Int64(i) * 180, Optional(i), i) }
                let tLast = start + 7 * 180
                opts.candles = [
                    (.m3, m3),
                    (.m15, [(tLast, nil, 7)]),
                    (.m60, [(start + 3 * 180, nil, 3), (tLast, nil, 7)]),
                    (.daily, [(1_699_977_600, nil, 7)]),
                    (.weekly, [(1_699_804_800, nil, 7)]),
                    (.monthly, [(1_698_768_000, nil, 7)])
                ]
            }
        }
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private func insertRecord(
        db: DefaultAppDB,
        filename: String,
        schemaVersion: Int,
        stockCode: String = "600001",
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash
    ) throws -> Int64 {
        let epoch = try db.activeEpoch()
        let rec = TrainingRecord(
            id: nil,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            createdAt: Self.baseTimestamp,
            stockCode: stockCode,
            stockName: "测试\(stockCode)",
            startYear: 2023,
            startMonth: 11,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            finalTick: 7,
            closingCash: writerVersion == LedgerWriterVersion.v1ExactCash ? 100_000 : nil,
            writerVersion: writerVersion
        ).withEpoch(id: epoch.id, revision: epoch.revision)
        if writerVersion == LedgerWriterVersion.v1ExactCash {
            return try db.finalizeSession(record: rec, ops: [], drawings: [], sessionKey: "sk-rec-\(UUID().uuidString)").id
        }
        return try db.insertRecord(rec, ops: [], drawings: [])
    }

    private func seedPendingTraining(
        db: DefaultAppDB,
        filename: String,
        schemaVersion: Int = 3,
        sessionKey: String = "sk-m1-norm",
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash,
        paneState: SessionPeriodPaneState? = paneA
    ) throws {
        let epoch = try db.activeEpoch()
        let pending = try PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: schemaVersion == 3 ? .m1 : .m3,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_111,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey,
            periodPaneState: paneState,
            writerVersion: writerVersion
        ).withEpoch(id: epoch.id, revision: epoch.revision)
        try db.savePending(pending)
    }

    private func seedPendingReplay(
        db: DefaultAppDB,
        recordId: Int64,
        filename: String,
        schemaVersion: Int = 3,
        startedAt: Int64 = 1_700_000_555,
        replaySessionKey: String? = "rk-m1-replay",
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash,
        paneState: SessionPeriodPaneState? = paneB
    ) throws {
        let replay = try PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 2,
            upperPeriod: .m15,
            lowerPeriod: schemaVersion == 3 ? .m1 : .m3,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: startedAt,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: paneState,
            writerVersion: writerVersion,
            replaySessionKey: replaySessionKey
        )
        try db.saveReplay(replay)
    }

    private func sidecarRawValue(db: DefaultAppDB, key: String) throws -> String? {
        try db.dbQueue.read { raw in
            try String.fetchOne(raw, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
        }
    }

    private func advanceJournalToDbVerified(
        db: DefaultAppDB,
        trainingSetId: Int,
        leaseId: String,
        sqliteLocalPath: String = "tmp/staged.sqlite",
        contentHash: String = "deadbeef"
    ) throws {
        try db.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .downloaded,
                      sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try db.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .crcOK,
                      sqliteLocalPath: nil, contentHash: contentHash, lastError: nil)
        try db.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .unzipped,
                      sqliteLocalPath: sqliteLocalPath, contentHash: nil, lastError: nil)
        try db.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .dbVerified,
                      sqliteLocalPath: sqliteLocalPath, contentHash: nil, lastError: nil)
    }

    @MainActor
    @Test("Task4: .m1 schema3 corrupt/0-byte/missing/empty-klines preserve dual slots + sidecars + writerVersion(nil/1) and demote only is_installed/has_local_owner")
    func dualSlotM1Preservation_corruptZeroByteMissingEmpty_demotesOnlyInstalledAndPreservesAllSlots() async throws {
        enum DiskFailureKind: CaseIterable { case corruptHeader, zeroByte, missingFile, emptyKlines }
        for (idx, failure) in DiskFailureKind.allCases.enumerated() {
            let env = try makeEnv()
            defer { env.cleanup() }
            let coord = env.makeCoordinator()

            let (srcM1, cleanM1) = try makeHealthySqlite(stockCode: "60010\(idx)", schemaVersion: 3, startOffset: Int64(idx * 10_000))
            defer { cleanM1() }
            let origSha = try sha256Hex(of: srcM1)
            let fileM1 = try env.cache.store(
                downloadedZip: srcM1,
                meta: TrainingSetMetaItem(
                    id: 900 + idx,
                    stockCode: "60010\(idx)",
                    stockName: "M1坏档\(idx)",
                    filename: "m1_case_\(idx).zip",
                    schemaVersion: 3,
                    contentHash: "deadbeef"
                )
            )
            let writerVer: Int? = (idx == 1) ? nil : LedgerWriterVersion.v1ExactCash
            let replayKey: String? = (idx == 1) ? nil : "rk-case-\(idx)"
            let recId = try insertRecord(
                db: env.appDB,
                filename: fileM1.filename,
                schemaVersion: 3,
                stockCode: "60010\(idx)",
                writerVersion: writerVer
            )
            try seedPendingTraining(
                db: env.appDB,
                filename: fileM1.filename,
                schemaVersion: 3,
                sessionKey: "sk-case-\(idx)",
                writerVersion: writerVer
            )
            try seedPendingReplay(
                db: env.appDB,
                recordId: recId,
                filename: fileM1.filename,
                schemaVersion: 3,
                startedAt: 1_700_000_555,
                replaySessionKey: replayKey,
                writerVersion: writerVer
            )

            let normDiagBefore = try #require(try env.appDB.inspectPendingTrainingDiagnostic())
            let repDiagBefore = try #require(try env.appDB.inspectPendingReplayDiagnostic())
            let sidecarNormBefore = try sidecarRawValue(db: env.appDB, key: "pending_training_period_state")
            let sidecarRepBefore = try sidecarRawValue(db: env.appDB, key: "pending_replay_period_state")

            switch failure {
            case .corruptHeader:
                try Data("NOT_SQLITE_CORRUPT".utf8).write(to: fileM1.localURL, options: .atomic)
            case .zeroByte:
                try Data().write(to: fileM1.localURL, options: .atomic)
            case .missingFile:
                try FileManager.default.removeItem(at: fileM1.localURL)
            case .emptyKlines:
                let (emptyURL, cleanEmpty) = try makeHealthySqlite(stockCode: "60010\(idx)", schemaVersion: 3, emptyKlines: true)
                defer { cleanEmpty() }
                try Data(contentsOf: emptyURL).write(to: fileM1.localURL, options: .atomic)
            }

            await #expect(throws: AppError.self) {
                _ = try await coord.resumePending()
            }
            await #expect(throws: AppError.self) {
                _ = try await coord.resumePendingReplay(recordId: recId)
            }

            let binding = try #require(try env.appDB.fetchBinding(logicalFilename: fileM1.filename, schemaVersion: 3))
            #expect(binding.bindingState == .bound)
            #expect(binding.boundSha256 == origSha)
            #expect(binding.trainingSetId == 900 + idx)
            #expect(binding.isInstalled == false)
            #expect(binding.hasLocalOwner == false)
            #expect(try env.appDB.listFreshEligibleBindings().isEmpty)
            #expect(env.cache.listAvailable().isEmpty)
            #expect(env.cache.pickRandom() == nil)
            #expect(try env.appDB.fetchObject(sha256: origSha) != nil)

            let normDiagAfter = try #require(try env.appDB.inspectPendingTrainingDiagnostic())
            let repDiagAfter = try #require(try env.appDB.inspectPendingReplayDiagnostic())
            #expect(normDiagAfter.casToken == normDiagBefore.casToken)
            #expect(normDiagAfter.writerVersion == writerVer)
            #expect(repDiagAfter.casToken == repDiagBefore.casToken)
            #expect(repDiagAfter.writerVersion == writerVer)
            #expect(try sidecarRawValue(db: env.appDB, key: "pending_training_period_state") == sidecarNormBefore)
            #expect(try sidecarRawValue(db: env.appDB, key: "pending_replay_period_state") == sidecarRepBefore)
            if failure != .missingFile {
                #expect(FileManager.default.fileExists(atPath: fileM1.localURL.path))
            }
        }
    }

    @MainActor
    @Test("Task4: healthyWrongDigest, unknown I/O, unknown DB protection, and legacy_unbound fail closed without demotion, unlink, overwrite, or repair")
    func failClosedGuards_healthyWrongDigestUnknownIOUnknownProtectionLegacyUnbound() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600201", schemaVersion: 3)
        let (srcOther, cleanOther) = try makeHealthySqlite(stockCode: "600202", schemaVersion: 3, startOffset: 20_000)
        defer { cleanA(); cleanOther() }
        let shaA = try sha256Hex(of: srcA)
        let shaOther = try sha256Hex(of: srcOther)

        let fileA = try env.cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(id: 201, stockCode: "600201", stockName: "M1A", filename: "m1_a.zip", schemaVersion: 3, contentHash: "aaa")
        )
        try seedPendingTraining(db: env.appDB, filename: fileA.filename, schemaVersion: 3, sessionKey: "sk-wrong-digest")

        // 1) .healthyWrongDigest: never demote, unlink, overwrite, rebind, or repair
        try Data(contentsOf: srcOther).write(to: fileA.localURL, options: .atomic)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(throws: AppError.self) {
            _ = try env.cache.publishDownload(
                sqliteURL: srcA,
                meta: TrainingSetMetaItem(id: 201, stockCode: "600201", stockName: "M1A", filename: fileA.filename, schemaVersion: 3, contentHash: shaA),
                leaseId: "lease-wrong-digest-reject",
                contentSha256: shaA
            )
        }
        let b1 = try #require(try env.appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 3))
        #expect(b1.isInstalled == true)
        #expect(b1.boundSha256 == shaA)
        #expect(try sha256Hex(of: fileA.localURL) == shaOther)
        #expect(try env.appDB.loadPending()?.sessionKey == "sk-wrong-digest")

        // 2) Unknown I/O error (chmod 0000): conservatively fail closed without demoting or unlinking
        try Data(contentsOf: srcA).write(to: fileA.localURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileA.localURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileA.localURL.path) }
        #expect(throws: (any Error).self) {
            _ = try env.cache.evictCorruptBoundSlot(filename: fileA.filename, schemaVersion: 3, expectedSha256: shaA, dbFactory: env.dbFactory)
        }
        #expect(throws: (any Error).self) {
            _ = try env.cache.publishDownload(
                sqliteURL: srcA,
                meta: TrainingSetMetaItem(id: 201, stockCode: "600201", stockName: "M1A", filename: fileA.filename, schemaVersion: 3, contentHash: shaA),
                leaseId: "lease-io-error-reject",
                contentSha256: shaA
            )
        }
        let b2 = try #require(try env.appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 3))
        #expect(b2.isInstalled == true)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))

        // 3) legacy_unbound fails closed on evictCorruptBoundSlot & resumePending
        try await env.appDB.dbQueue.write { raw in
            try raw.execute(
                sql: "INSERT INTO cache_bindings(logical_filename, schema_version, bound_sha256, binding_state, is_installed, has_local_owner) VALUES ('legacy_u.sqlite', 3, NULL, 'legacy_unbound', 0, 0)"
            )
        }
        #expect(throws: AppError.self) {
            _ = try env.cache.evictCorruptBoundSlot(filename: "legacy_u.sqlite", schemaVersion: 3, expectedSha256: nil, dbFactory: env.dbFactory)
        }

        // 4) Unknown DB protection fails closed cleanly on evict & same-SHA repair
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileA.localURL.path)
        try Data("CORRUPT_M1".utf8).write(to: fileA.localURL, options: .atomic)
        try await env.appDB.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET fee_snapshot = '{\"commissionRate\":-0.5}' WHERE id = 1")
        }
        #expect(try env.appDB.evictCorruptBoundSlot(logicalFilename: fileA.filename, schemaVersion: 3, expectedSha256: shaA, activeReaderSha256s: []).isEmpty)
        #expect(throws: (any Error).self) {
            _ = try env.cache.publishDownload(
                sqliteURL: srcA,
                meta: TrainingSetMetaItem(id: 201, stockCode: "600201", stockName: "M1A", filename: fileA.filename, schemaVersion: 3, contentHash: shaA),
                leaseId: "lease-unknown-protection",
                contentSha256: shaA
            )
        }
        #expect(try env.appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 3)?.isInstalled == true)
    }

    @MainActor
    @Test("Task4: activeReader > 0 refuses demotion and same-SHA repair until lease released, then demotes preserving slots and repairs cleanly")
    func activeReader_refusesDemotionAndRepairUntilReleased() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (src, cleanSrc) = try makeHealthySqlite(stockCode: "600301", schemaVersion: 3)
        defer { cleanSrc() }
        let sha = try sha256Hex(of: src)
        let crcHex = "00000301"
        try advanceJournalToDbVerified(db: env.appDB, trainingSetId: 301, leaseId: "lease-orig-301", contentHash: crcHex)
        let file = try env.cache.publishDownload(
            sqliteURL: src,
            meta: TrainingSetMetaItem(id: 301, stockCode: "600301", stockName: "ActiveM1", filename: "active_m1.zip", schemaVersion: 3, contentHash: crcHex),
            leaseId: "lease-orig-301",
            contentSha256: sha
        )
        try env.appDB.upsert(trainingSetId: 301, leaseId: "lease-orig-301", state: .confirmPending, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try env.appDB.upsert(trainingSetId: 301, leaseId: "lease-orig-301", state: .confirmed, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try seedPendingTraining(db: env.appDB, filename: file.filename, schemaVersion: 3, sessionKey: "sk-active-m1")

        let leased = try env.cache.acquirePublishedReader(
            filename: file.filename,
            expectedSchemaVersion: 3,
            purpose: .pendingResume(.normal(sessionKey: "sk-active-m1")),
            dbFactory: env.dbFactory
        )
        try Data("CORRUPT_WHILE_ACTIVE".utf8).write(to: file.localURL, options: .atomic)

        try advanceJournalToDbVerified(db: env.appDB, trainingSetId: 301, leaseId: "lease-repair-blocked", contentHash: crcHex)
        #expect(throws: AppError.self) {
            _ = try env.cache.evictCorruptBoundSlot(filename: file.filename, schemaVersion: 3, expectedSha256: sha, dbFactory: env.dbFactory)
        }
        #expect(throws: AppError.self) {
            _ = try env.cache.publishDownload(
                sqliteURL: src,
                meta: TrainingSetMetaItem(id: 301, stockCode: "600301", stockName: "ActiveM1", filename: file.filename, schemaVersion: 3, contentHash: crcHex),
                leaseId: "lease-repair-blocked",
                contentSha256: sha
            )
        }
        // Reject blocked repair lease so in-flight journal does not block future legitimate repair
        try env.appDB.upsert(trainingSetId: 301, leaseId: "lease-repair-blocked", state: .rejected, sqliteLocalPath: nil, contentHash: nil, lastError: "active_reader")
        let bActive = try #require(try env.appDB.fetchBinding(logicalFilename: file.filename, schemaVersion: 3))
        #expect(bActive.isInstalled == true)
        #expect(try env.appDB.loadPending()?.sessionKey == "sk-active-m1")

        leased.reader.close()
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        let bDemoted = try #require(try env.appDB.fetchBinding(logicalFilename: file.filename, schemaVersion: 3))
        #expect(bDemoted.isInstalled == false)
        #expect(bDemoted.hasLocalOwner == false)
        #expect(try env.appDB.loadPending()?.sessionKey == "sk-active-m1")

        // Remote origin same-SHA repair restores is_installed without forging has_local_owner = true
        try advanceJournalToDbVerified(db: env.appDB, trainingSetId: 301, leaseId: "lease-repair-301", contentHash: crcHex)
        let repaired = try env.cache.publishDownload(
            sqliteURL: src,
            meta: TrainingSetMetaItem(id: 301, stockCode: "600301", stockName: "ActiveM1", filename: file.filename, schemaVersion: 3, contentHash: crcHex),
            leaseId: "lease-repair-301",
            contentSha256: sha
        )
        #expect(repaired.contentSha256 == sha)
        let bRepaired = try #require(try env.appDB.fetchBinding(logicalFilename: file.filename, schemaVersion: 3))
        #expect(bRepaired.isInstalled == true)
        #expect(bRepaired.hasLocalOwner == false)
        #expect(env.cache.pickRandom()?.filename == file.filename)

        let resumed = try await coord.resumePending()
        #expect(resumed != nil)
        #expect(try env.appDB.loadPending()?.periodPaneState == Self.paneA)
        await coord.endSession()
    }

    @MainActor
    @Test("Task4: same-SHA repair validates staged sha/schema/candles, reuses healthy canonical file after crash, handles legacy path, and honors 20-cap rollback")
    func sameShaRepair_rejectsWrongInputs_reusesCanonicalAfterCrash_andHonorsCapacity() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (src, cleanSrc) = try makeHealthySqlite(stockCode: "600401", schemaVersion: 3)
        let (wrongSrc, cleanWrong) = try makeHealthySqlite(stockCode: "600402", schemaVersion: 3, startOffset: 30_000)
        let (emptySrc, cleanEmpty) = try makeHealthySqlite(stockCode: "600401", schemaVersion: 3, emptyKlines: true)
        defer { cleanSrc(); cleanWrong(); cleanEmpty() }
        let sha = try sha256Hex(of: src)
        let wrongSha = try sha256Hex(of: wrongSrc)
        let canonicalRel = "objects/\(sha).sqlite"
        let canonicalURL = env.cacheRoot.appendingPathComponent(canonicalRel)

        // Publish via legacy relative path & protect with pending_training + pending_replay
        try FileManager.default.createDirectory(at: env.cacheRoot, withIntermediateDirectories: true)
        let legacyRel = "401__legacy_m1.sqlite"
        let legacyURL = env.cacheRoot.appendingPathComponent(legacyRel)
        try FileManager.default.copyItem(at: src, to: legacyURL)
        _ = try env.appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "legacy_m1.sqlite",
                schemaVersion: 3,
                contentSha256: sha,
                storageRelPath: legacyRel,
                byteSize: Int64(Data(contentsOf: src).count),
                stockCode: "600401",
                stockName: "LegacyM1",
                startDatetime: Self.baseTimestamp,
                endDatetime: Self.baseTimestamp + 7 * 60,
                source: .localDirect(trainingSetId: 401)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        try seedPendingTraining(db: env.appDB, filename: "legacy_m1.sqlite", schemaVersion: 3, sessionKey: "sk-leg-m1")

        // Corrupt legacy file -> demoted via resumePending()
        try Data("CORRUPT_LEGACY".utf8).write(to: legacyURL, options: .atomic)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(try env.appDB.fetchBinding(logicalFilename: "legacy_m1.sqlite", schemaVersion: 3)?.isInstalled == false)

        // Reject wrong SHA & empty klines during repair
        #expect(throws: (any Error).self) {
            _ = try env.cache.publishDownload(
                sqliteURL: wrongSrc,
                meta: TrainingSetMetaItem(id: 401, stockCode: "600401", stockName: "LegacyM1", filename: "legacy_m1.sqlite", schemaVersion: 3, contentHash: wrongSha),
                leaseId: "lease-wrong-sha",
                contentSha256: wrongSha
            )
        }
        #expect(throws: (any Error).self) {
            _ = try env.cache.store(
                downloadedZip: emptySrc,
                meta: TrainingSetMetaItem(id: 401, stockCode: "600401", stockName: "LegacyM1", filename: "legacy_m1.sqlite", schemaVersion: 3, contentHash: "ignored")
            )
        }
        #expect(try env.appDB.fetchBinding(logicalFilename: "legacy_m1.sqlite", schemaVersion: 3)?.isInstalled == false)

        // Simulate crash at .afterObjectMoveBeforeCommit during repair -> canonical file staged, tx not committed
        struct CrashMarker: Error {}
        env.cache._setCrashHookForTesting { point in
            if point == .afterObjectMoveBeforeCommit { throw CrashMarker() }
        }
        #expect(throws: CrashMarker.self) {
            _ = try env.cache.store(
                downloadedZip: src,
                meta: TrainingSetMetaItem(id: 401, stockCode: "600401", stockName: "LegacyM1", filename: "legacy_m1.sqlite", schemaVersion: 3, contentHash: "ignored")
            )
        }
        env.cache._setCrashHookForTesting(nil)
        try env.cache.adoptLegacyCachesAndRunGC()
        #expect(FileManager.default.fileExists(atPath: canonicalURL.path))
        #expect(try env.appDB.fetchBinding(logicalFilename: "legacy_m1.sqlite", schemaVersion: 3)?.isInstalled == false)

        // Fill 20 protected sets -> repair rolls back DB tx cleanly without unlinking existing healthy canonicalURL!
        for i in 1...20 {
            let (filler, cleanFiller) = try makeHealthySqlite(stockCode: String(format: "601%03d", i), schemaVersion: 2, startOffset: Int64(i * 1000))
            defer { cleanFiller() }
            let stored = try env.cache.store(
                downloadedZip: filler,
                meta: TrainingSetMetaItem(id: 1000 + i, stockCode: String(format: "601%03d", i), stockName: "F\(i)", filename: "fill_\(i).sqlite", schemaVersion: 2, contentHash: "h")
            )
            env.cache._setActiveReaderCountForTesting(sha256: try #require(stored.contentSha256), count: 1)
        }
        #expect(throws: AppError.self) {
            _ = try env.cache.store(
                downloadedZip: src,
                meta: TrainingSetMetaItem(id: 401, stockCode: "600401", stockName: "LegacyM1", filename: "legacy_m1.sqlite", schemaVersion: 3, contentHash: "ignored")
            )
        }
        #expect(FileManager.default.fileExists(atPath: canonicalURL.path))
        #expect(try env.appDB.fetchBinding(logicalFilename: "legacy_m1.sqlite", schemaVersion: 3)?.isInstalled == false)

        // Release oldest filler -> repair succeeds, reuses healthy canonical file, evicts filler LRU, updates storage_rel_path & cleans corrupt legacy file!
        let oldestSha = try #require(try env.appDB.listInstalledBindings().first?.object.contentSha256)
        env.cache._setActiveReaderCountForTesting(sha256: oldestSha, count: 0)
        let repaired = try env.cache.store(
            downloadedZip: src,
            meta: TrainingSetMetaItem(id: 401, stockCode: "600401", stockName: "LegacyM1", filename: "legacy_m1.sqlite", schemaVersion: 3, contentHash: "ignored")
        )
        #expect(repaired.localURL.lastPathComponent == "\(sha).sqlite")
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
        let bRepaired = try #require(try env.appDB.fetchBinding(logicalFilename: "legacy_m1.sqlite", schemaVersion: 3))
        #expect(bRepaired.isInstalled == true)
        #expect(bRepaired.hasLocalOwner == true)
        #expect(try env.appDB.listInstalledBindings().count == 20)

        let resumed = try await coord.resumePending()
        #expect(resumed != nil)
        await coord.endSession()
    }

    @MainActor
    @Test("Task4: explicit Raw CAS discards one slot keeping peer untouched, GC reclaims once both discarded; #303 v2 auto-removal preserved")
    func rawCASDiscardSingleSlot_andV2AutoRemovalPreserved() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (srcM1, cleanM1) = try makeHealthySqlite(stockCode: "600501", schemaVersion: 3)
        let (srcV2, cleanV2) = try makeHealthySqlite(stockCode: "600502", schemaVersion: 2, startOffset: 40_000)
        defer { cleanM1(); cleanV2() }
        let shaM1 = try sha256Hex(of: srcM1)
        let fileM1 = try env.cache.store(
            downloadedZip: srcM1,
            meta: TrainingSetMetaItem(id: 501, stockCode: "600501", stockName: "CAS_M1", filename: "cas_m1.sqlite", schemaVersion: 3, contentHash: "c1")
        )
        let fileV2 = try env.cache.store(
            downloadedZip: srcV2,
            meta: TrainingSetMetaItem(id: 502, stockCode: "600502", stockName: "V2_AUTO", filename: "v2_auto.sqlite", schemaVersion: 2, contentHash: "c2")
        )

        let recId = try insertRecord(db: env.appDB, filename: fileM1.filename, schemaVersion: 3, stockCode: "600501")
        try seedPendingTraining(db: env.appDB, filename: fileM1.filename, schemaVersion: 3, sessionKey: "sk-cas-501")
        try seedPendingReplay(db: env.appDB, recordId: recId, filename: fileM1.filename, schemaVersion: 3, replaySessionKey: "rk-cas-501")

        // Corrupt M1 & trigger demotion
        try Data("CORRUPT_CAS".utf8).write(to: fileM1.localURL, options: .atomic)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }

        // Wrong CAS token fails closed
        let wrongTok = PendingSlotCASToken(kind: .normal, sha256: "wrong-fp")
        #expect(try env.appDB.clearPending(ifCASToken: wrongTok) == false)
        #expect(try env.appDB.loadPending() != nil)
        #expect(try env.appDB.loadReplay() != nil)

        // Exact CAS discard of pending_training leaves pending_replay & replay sidecar completely untouched
        let normTok = try #require(try env.appDB.inspectPendingTrainingDiagnostic()?.casToken)
        let repTokBefore = try #require(try env.appDB.inspectPendingReplayDiagnostic()?.casToken)
        #expect(try env.appDB.clearPending(ifCASToken: normTok) == true)
        #expect(try env.appDB.loadPending() == nil)
        #expect(try sidecarRawValue(db: env.appDB, key: "pending_training_period_state") == nil)
        #expect(try env.appDB.inspectPendingReplayDiagnostic()?.casToken == repTokBefore)
        #expect(try sidecarRawValue(db: env.appDB, key: "pending_replay_period_state") != nil)
        _ = try env.appDB.runStartupGC(activeReaderSha256s: [])
        #expect(try env.appDB.fetchObject(sha256: shaM1) != nil) // still protected by pending_replay

        // Exact CAS discard of pending_replay frees object for GC reclamation while keeping bound_sha256
        #expect(try env.appDB.clearReplay(ifCASToken: repTokBefore) == true)
        #expect(try env.appDB.loadReplay() == nil)
        #expect(try sidecarRawValue(db: env.appDB, key: "pending_replay_period_state") == nil)
        try env.cache.adoptLegacyCachesAndRunGC()
        #expect(try env.appDB.fetchObject(sha256: shaM1) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileM1.localURL.path))
        #expect(try env.appDB.fetchBinding(logicalFilename: fileM1.filename, schemaVersion: 3)?.boundSha256 == shaM1)

        // Preserve #303 v2 auto-removal when v2 is corrupt on disk
        try seedPendingTraining(db: env.appDB, filename: fileV2.filename, schemaVersion: 2, sessionKey: "sk-v2-502", writerVersion: nil)
        try Data("CORRUPT_V2".utf8).write(to: fileV2.localURL, options: .atomic)
        let resumedV2 = try await coord.resumePending()
        #expect(resumedV2 == nil)
        #expect(try env.appDB.loadPending() == nil)
        #expect(!FileManager.default.fileExists(atPath: fileV2.localURL.path))
    }

    @MainActor
    @Test("Task4: CachePendingSlotOwner.replay enforces replaySessionKey strict nil/nonempty equality across real DB and fake verifier, and Coordinator replay resume")
    func replaySlotOwnerKeyIsolation_realFakeAndCoordinator() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (src, cleanSrc) = try makeHealthySqlite(stockCode: "600601", schemaVersion: 3)
        defer { cleanSrc() }
        let file = try env.cache.store(
            downloadedZip: src,
            meta: TrainingSetMetaItem(id: 601, stockCode: "600601", stockName: "ReplayKey", filename: "rep_key.sqlite", schemaVersion: 3, contentHash: "r601")
        )
        let recId = try insertRecord(db: env.appDB, filename: file.filename, schemaVersion: 3, stockCode: "600601")
        let sameSecond: Int64 = 1_700_000_777

        let fakeTrain = InMemoryPendingTrainingRepository()
        let fakeReplay = InMemoryPendingReplayRepository()
        let fakeVerifier = RepositoryBackedPendingSlotVerifier(pendingTraining: fakeTrain, pendingReplay: fakeReplay)

        // 1) Legacy nil key matches ONLY nil (rejects non-empty / empty / whitespace)
        try seedPendingReplay(db: env.appDB, recordId: recId, filename: file.filename, schemaVersion: 3, startedAt: sameSecond, replaySessionKey: nil, writerVersion: nil)
        let nilRow = try #require(try env.appDB.loadReplay())
        try fakeReplay.saveReplay(nilRow)
        for verifier in [env.appDB as any CachePendingSlotOwnerVerifying, fakeVerifier] {
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: nil), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == true)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "rk-any"), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: ""), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "   "), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
        }

        // 2) Old key vs new key on exact same recordId + same second, plus filename/schema check
        try seedPendingReplay(db: env.appDB, recordId: recId, filename: file.filename, schemaVersion: 3, startedAt: sameSecond, replaySessionKey: "rk-old", writerVersion: LedgerWriterVersion.v1ExactCash)
        let keyedRow = try #require(try env.appDB.loadReplay())
        try fakeReplay.saveReplay(keyedRow)
        for verifier in [env.appDB as any CachePendingSlotOwnerVerifying, fakeVerifier] {
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "rk-old"), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == true)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "rk-new"), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: nil), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: ""), logicalFilename: file.filename, schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "rk-old"), logicalFilename: "other.sqlite", schemaVersion: 3, boundSha256: nil) == false)
            #expect(try verifier.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: sameSecond, replaySessionKey: "rk-old"), logicalFilename: file.filename, schemaVersion: 2, boundSha256: nil) == false)
        }

        // 3) Coordinator resumePendingReplay passes pending.replaySessionKey and succeeds cleanly
        let resumedEngine = try await coord.resumePendingReplay(recordId: recId)
        #expect(resumedEngine != nil)
        await coord.endSession()
    }

    @MainActor
    @Test("Task4: distinct M1 slots isolate damaged training from healthy replay, and in-flight confirmPending journal blocks same-SHA repair")
    func distinctSlotIsolation_andInFlightJournalBlocksRepair() async throws {
        let env = try makeEnv()
        defer { env.cleanup() }
        let coord = env.makeCoordinator()

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600701", schemaVersion: 3)
        let (srcB, cleanB) = try makeHealthySqlite(stockCode: "600702", schemaVersion: 3, startOffset: 50_000)
        defer { cleanA(); cleanB() }
        let shaA = try sha256Hex(of: srcA)
        let fileA = try env.cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(id: 701, stockCode: "600701", stockName: "IsoA", filename: "iso_a.sqlite", schemaVersion: 3, contentHash: "00000701")
        )
        let fileB = try env.cache.store(
            downloadedZip: srcB,
            meta: TrainingSetMetaItem(id: 702, stockCode: "600702", stockName: "IsoB", filename: "iso_b.sqlite", schemaVersion: 3, contentHash: "00000702")
        )
        let recB = try insertRecord(db: env.appDB, filename: fileB.filename, schemaVersion: 3, stockCode: "600702")
        try seedPendingTraining(db: env.appDB, filename: fileA.filename, schemaVersion: 3, sessionKey: "sk-iso-a")
        try seedPendingReplay(db: env.appDB, recordId: recB, filename: fileB.filename, schemaVersion: 3, replaySessionKey: "rk-iso-b")

        try FileManager.default.removeItem(at: fileA.localURL)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(try env.appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 3)?.isInstalled == false)
        #expect(try env.appDB.fetchBinding(logicalFilename: fileB.filename, schemaVersion: 3)?.isInstalled == true)
        #expect(try env.appDB.loadPending()?.sessionKey == "sk-iso-a")

        // Healthy sibling replay resumes cleanly
        let resumedB = try await coord.resumePendingReplay(recordId: recB)
        #expect(resumedB != nil)
        await coord.endSession()

        // In-flight confirmPending journal for A blocks same-SHA repair cleanly until resolved
        try advanceJournalToDbVerified(db: env.appDB, trainingSetId: 701, leaseId: "lease-inflight-701", contentHash: "00000701")
        try env.appDB.upsert(trainingSetId: 701, leaseId: "lease-inflight-701", state: .stored, sqliteLocalPath: "objects/\(shaA).sqlite", contentHash: "00000701", lastError: nil)
        try env.appDB.upsert(trainingSetId: 701, leaseId: "lease-inflight-701", state: .confirmPending, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try await env.appDB.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE download_acceptance_journal SET content_sha256 = ?, logical_filename = ?, schema_version = ? WHERE training_set_id = 701 AND lease_id = 'lease-inflight-701'",
                arguments: [shaA, fileA.filename, 3]
            )
        }
        #expect(throws: AppError.self) {
            _ = try env.cache.store(
                downloadedZip: srcA,
                meta: TrainingSetMetaItem(id: 701, stockCode: "600701", stockName: "IsoA", filename: fileA.filename, schemaVersion: 3, contentHash: "00000701")
            )
        }
        #expect(try env.appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 3)?.isInstalled == false)
    }

    @MainActor
    @Test("Task4: InMemoryCacheManager mirrors .m1 slot/missing preservation and same-SHA store recovery")
    func inMemoryCache_mirrorsM1PreservationAndRepair() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InMemM1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcTmp, cleanSrc) = try makeHealthySqlite(stockCode: "600801", schemaVersion: 3)
        defer { cleanSrc() }
        let localCopy = dir.appendingPathComponent("inmem_m1.sqlite")
        let healthyBytes = try Data(contentsOf: srcTmp)
        try healthyBytes.write(to: localCopy)

        let ledger = InMemoryAppLedger()
        let recordRepo = InMemoryRecordRepository(ledger: ledger)
        let epoch = try recordRepo.activeEpoch()
        let balance = try recordRepo.activeBalance()
        let pendingRepo = InMemoryPendingTrainingRepository()
        let replayRepo = InMemoryPendingReplayRepository()
        let reviewRepo = InMemoryReviewArchiveRepository()
        let finalization = InMemorySessionFinalizationPort(records: recordRepo, pending: pendingRepo)
        let settingsDAO = InMemorySettingsDAO()
        let verifier = RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo, pendingReplay: replayRepo)
        let cache = InMemoryCacheManager(pendingOwnerVerifier: verifier)

        let file = try cache.store(
            downloadedZip: localCopy,
            meta: TrainingSetMetaItem(id: 801, stockCode: "600801", stockName: "MemM1", filename: "mem_m1.sqlite", schemaVersion: 3, contentHash: "00000801")
        )
        let pending = try PendingTraining(
            trainingSetFilename: file.filename, trainingSetSchemaVersion: 3, globalTickIndex: 2,
            upperPeriod: .m60, lowerPeriod: .m1, positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: balance, feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [], drawings: [], startedAt: 1_700_000_333,
            accumulatedCapital: balance, drawdown: DrawdownAccumulator(peakCapital: balance, maxDrawdown: 0),
            sessionKey: "sk-inmem-m1", periodPaneState: Self.paneA, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epoch.id, revision: epoch.revision)
        try pendingRepo.savePending(pending)

        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(), recordRepo: recordRepo,
            pendingRepo: pendingRepo, pendingReplayRepo: replayRepo, reviewArchiveRepo: reviewRepo,
            finalization: finalization, settingsDAO: settingsDAO, cache: cache,
            settings: SettingsStore(settingsDAO: settingsDAO)
        )

        try Data("CORRUPT_MEM_M1".utf8).write(to: localCopy, options: .atomic)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(cache.listAvailable().isEmpty)
        #expect(try pendingRepo.loadPending()?.sessionKey == "sk-inmem-m1")

        try healthyBytes.write(to: localCopy, options: .atomic)
        _ = try cache.store(
            downloadedZip: localCopy,
            meta: TrainingSetMetaItem(id: 801, stockCode: "600801", stockName: "MemM1", filename: "mem_m1.sqlite", schemaVersion: 3, contentHash: "00000801")
        )
        let resumed = try await coord.resumePending()
        #expect(resumed != nil)
        await coord.endSession()
    }
}
#endif
