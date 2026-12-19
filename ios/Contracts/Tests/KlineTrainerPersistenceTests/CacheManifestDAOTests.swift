import XCTest
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

final class CacheManifestDAOTests: XCTestCase {

    private var tmpDir: URL!
    private var dbURL: URL!
    private var db: DefaultAppDB!

    override func setUp() async throws {
        tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cache-manifest-dao-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        dbURL = tmpDir.appendingPathComponent("app.sqlite")
        db = try DefaultAppDB(dbPath: dbURL)
    }

    override func tearDown() async throws {
        db = nil
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    private func makeSha(_ seed: Int) -> String {
        let hex = String(format: "%04x", seed & 0xFFFF)
        return String(repeating: hex, count: 16)
    }

    private func makeCandidate(
        filename: String,
        schemaVersion: Int = 3,
        sha: String,
        storageRelPath: String? = nil,
        byteSize: Int64 = 4096,
        lastAccessedAtNs: Int64,
        createdAt: Int64 = 1_700_000_000,
        source: CacheInstallSource
    ) -> CachePublishCandidate {
        CachePublishCandidate(
            logicalFilename: filename,
            schemaVersion: schemaVersion,
            contentSha256: sha,
            storageRelPath: storageRelPath ?? "objects/\(sha).sqlite",
            byteSize: byteSize,
            stockCode: "600519",
            stockName: "贵州茅台",
            startDatetime: 1_700_000_000,
            endDatetime: 1_700_086_400,
            source: source,
            maxCachedSets: 20,
            nowNs: lastAccessedAtNs,
            nowSec: createdAt
        )
    }

    private func advanceJournalToDbVerified(
        trainingSetId: Int,
        leaseId: String,
        sqliteLocalPath: String,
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

    private func insertPendingTraining(filename: String, schemaVersion: Int, sessionKey: String) throws {
        let pending = try PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x07]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_100,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0),
            sessionKey: sessionKey
        )
        try db.savePending(pending)
    }

    private func insertPendingReplay(recordId: Int64, filename: String, schemaVersion: Int, startedAt: Int64) throws {
        let replay = try PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 8,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x07]),
            cashBalance: 95_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: startedAt,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0)
        )
        try db.saveReplay(replay)
    }

    private func insertRecord(filename: String, schemaVersion: Int) throws -> Int64 {
        let rec = TrainingRecord(
            id: nil,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            createdAt: 1_700_000_200,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2023,
            startMonth: 11,
            totalCapital: AppSettings.defaultTotalCapital,
            profit: 100,
            returnRate: 0.001,
            maxDrawdown: 0,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 20
        )
        return try db.insertRecord(rec, ops: [], drawings: [])
    }

    // MARK: - 公开契约签名与 DTO

    func test_publicContractsAndSignatureSurface() throws {
        XCTAssertEqual(CONTRACT_VERSION, "1.26")
        let dao: any CacheManifestDAO = db
        XCTAssertTrue(try dao.listInstalledBindings().isEmpty)

        let target = CacheProtectedTarget(filename: "a.sqlite", schemaVersion: 3)
        XCTAssertEqual(target.filename, "a.sqlite")
        XCTAssertEqual(target.schemaVersion, 3)

        let protection = CacheTargetProtectionState.known([target])
        XCTAssertTrue(protection.isProtected(filename: "a.sqlite", schemaVersion: 3))
        XCTAssertFalse(protection.isProtected(filename: "a.sqlite", schemaVersion: 2))
        XCTAssertTrue(protection.filenameState.isProtected(filename: "a.sqlite"))

        let file = TrainingSetFile(
            id: 1, filename: "a.sqlite", localURL: URL(fileURLWithPath: "/tmp/a.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1,
            contentSha256: makeSha(1)
        )
        XCTAssertEqual(file.contentSha256, makeSha(1))

        let row = AcceptanceJournalRow(
            id: 1, trainingSetId: 1, leaseId: "l", state: .stored,
            stateEnteredAt: 10, lastError: nil, sqliteLocalPath: "/tmp/a.sqlite",
            contentHash: "deadbeef", contentSha256: makeSha(1),
            logicalFilename: "a.sqlite", schemaVersion: 3
        )
        XCTAssertEqual(row.contentSha256, makeSha(1))
        XCTAssertEqual(row.logicalFilename, "a.sqlite")
        XCTAssertEqual(row.schemaVersion, 3)

        // Ensure CachePublicationPort, CacheLeaseProviding, CacheDeletionPort, CachePendingSlotOwnerVerifying exist
        let _: (any CachePublicationPort)? = nil
        let _: (any CacheLeaseProviding)? = nil
        let _: (any CacheDeletionPort)? = nil
        let _: (any CachePendingSlotOwnerVerifying)? = nil
        let _: CacheReadPurpose = .pendingResume(.normal(sessionKey: "sk"))
        let _: CacheReadPurpose = .checkpointValidation(sessionKey: "sk")
        let _: CacheReadPurpose = .metadataInspection
    }

    // MARK: - 原子发布 + .stored journal + 20 组容量驱逐

    func test_commitPublication_atomicBindingAndStoredJournal_and_20CapEvictsOldestUnprotected() throws {
        let sha1 = makeSha(1)
        let rel1 = "objects/\(sha1).sqlite"
        try advanceJournalToDbVerified(trainingSetId: 101, leaseId: "lease-101", sqliteLocalPath: rel1, contentHash: "cafe0101")

        let res1 = try db.commitPublication(
            makeCandidate(
                filename: "set_1.sqlite",
                sha: sha1,
                storageRelPath: rel1,
                lastAccessedAtNs: 1_000,
                source: .download(trainingSetId: 101, leaseId: "lease-101", contentHash: "cafe0101", sqliteLocalPath: rel1)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        XCTAssertEqual(res1.object.contentSha256, sha1)
        XCTAssertEqual(res1.object.storageRelPath, rel1)
        XCTAssertEqual(res1.binding.bindingState, .bound)
        XCTAssertTrue(res1.binding.isInstalled)
        XCTAssertFalse(res1.binding.hasLocalOwner)
        XCTAssertTrue(res1.evictedBindings.isEmpty)

        let storedRows = try db.listByState(.stored)
        XCTAssertEqual(storedRows.count, 1)
        XCTAssertEqual(storedRows.first?.contentSha256, sha1)
        XCTAssertEqual(storedRows.first?.logicalFilename, "set_1.sqlite")
        XCTAssertEqual(storedRows.first?.schemaVersion, 3)

        // 填入第 2..20 组（set_2..set_20），其中 set_1 最旧但设成受 pending_training 保护，
        // 故第 21 组入库时应驱逐未受保护的最旧项 set_2 (lastAccessedAtNs = 2_000)。
        try insertPendingTraining(filename: "set_1.sqlite", schemaVersion: 3, sessionKey: "sk-pin-1")

        for i in 2...20 {
            let sha = makeSha(i)
            _ = try db.commitPublication(
                makeCandidate(
                    filename: "set_\(i).sqlite",
                    sha: sha,
                    lastAccessedAtNs: Int64(i * 1_000),
                    source: .localDirect(trainingSetId: 100 + i)
                ),
                allowLegacyPromotion: false,
                activeReaderSha256s: []
            )
        }
        XCTAssertEqual(try db.listInstalledBindings().count, 20)

        let sha21 = makeSha(21)
        let res21 = try db.commitPublication(
            makeCandidate(
                filename: "set_21.sqlite",
                sha: sha21,
                lastAccessedAtNs: 21_000,
                source: .localDirect(trainingSetId: 121)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )

        XCTAssertEqual(try db.listInstalledBindings().count, 20)
        XCTAssertEqual(res21.evictedBindings.map(\.logicalFilename), ["set_2.sqlite"])
        XCTAssertEqual(res21.unreferencedRelPaths, ["objects/\(makeSha(2)).sqlite"])

        let evictedBinding = try XCTUnwrap(try db.fetchBinding(logicalFilename: "set_2.sqlite", schemaVersion: 3))
        XCTAssertFalse(evictedBinding.isInstalled)
        XCTAssertFalse(evictedBinding.hasLocalOwner)
        XCTAssertEqual(evictedBinding.boundSha256, makeSha(2))
        XCTAssertNil(try db.fetchObject(sha256: makeSha(2)))
        XCTAssertNotNil(try db.fetchBinding(logicalFilename: "set_1.sqlite", schemaVersion: 3))
        XCTAssertTrue(try db.fetchBinding(logicalFilename: "set_1.sqlite", schemaVersion: 3)?.isInstalled == true)
    }

    // MARK: - 20 组全受保护拒写

    func test_commitPublication_rejectsWhenAll20BindingsProtected() throws {
        // 1: pending_training; 2: pending_replay; 3..10: live .stored journals; 11..20: activeReaderSha256s
        let recId = try insertRecord(filename: "set_2.sqlite", schemaVersion: 3)
        try insertPendingTraining(filename: "set_1.sqlite", schemaVersion: 3, sessionKey: "sk-1")
        try insertPendingReplay(recordId: recId, filename: "set_2.sqlite", schemaVersion: 3, startedAt: 500)

        var activeReaders: Set<String> = []
        for i in 1...20 {
            let sha = makeSha(100 + i)
            let fname = "set_\(i).sqlite"
            if (3...10).contains(i) {
                let rel = "objects/\(sha).sqlite"
                try advanceJournalToDbVerified(trainingSetId: 200 + i, leaseId: "l-\(i)", sqliteLocalPath: rel)
                _ = try db.commitPublication(
                    makeCandidate(
                        filename: fname, sha: sha, storageRelPath: rel,
                        lastAccessedAtNs: Int64(i * 100),
                        source: .download(trainingSetId: 200 + i, leaseId: "l-\(i)", contentHash: "deadbeef", sqliteLocalPath: rel)
                    ),
                    allowLegacyPromotion: false,
                    activeReaderSha256s: []
                )
            } else {
                if i >= 11 { activeReaders.insert(sha) }
                _ = try db.commitPublication(
                    makeCandidate(
                        filename: fname, sha: sha,
                        lastAccessedAtNs: Int64(i * 100),
                        source: .localDirect(trainingSetId: 200 + i)
                    ),
                    allowLegacyPromotion: false,
                    activeReaderSha256s: []
                )
            }
        }
        XCTAssertEqual(try db.listInstalledBindings().count, 20)

        let sha21 = makeSha(999)
        XCTAssertThrowsError(try db.commitPublication(
            makeCandidate(
                filename: "overflow.sqlite", sha: sha21, lastAccessedAtNs: 99_999,
                source: .localDirect(trainingSetId: 999)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: activeReaders
        ))
        XCTAssertNil(try db.fetchObject(sha256: sha21))
        XCTAssertNil(try db.fetchBinding(logicalFilename: "overflow.sqlite", schemaVersion: 3))
        XCTAssertEqual(try db.listInstalledBindings().count, 20)
    }

    // MARK: - 同 SHA 复用原路径 + 不可变绑定拒改 + legacy_unbound 晋升门禁

    func test_commitPublication_reusedExistingObjectPath_neverCreatesSecondObject() throws {
        let sha1 = makeSha(501)
        let legacyRelPath = "501__shared_a.sqlite"
        _ = try db.commitPublication(
            makeCandidate(
                filename: "shared_a.sqlite",
                sha: sha1,
                storageRelPath: legacyRelPath,
                lastAccessedAtNs: 1_000,
                source: .localDirect(trainingSetId: 501)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )

        // 另一逻辑文件名以同一 SHA 发布：必须复用已有 storage_rel_path，绝不建第二份 object
        let res2 = try db.commitPublication(
            makeCandidate(
                filename: "shared_b.sqlite",
                sha: sha1,
                storageRelPath: "objects/\(sha1).sqlite",
                lastAccessedAtNs: 2_000,
                source: .localDirect(trainingSetId: 502)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        XCTAssertEqual(res2.object.storageRelPath, legacyRelPath)
        let objCount = try AppDBFixture.openRaw(at: dbURL).read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cache_objects")
        }
        XCTAssertEqual(objCount, 1)

        // 已 bound 的 logical_filename 不得改绑为另一 SHA
        let shaOther = makeSha(502)
        XCTAssertThrowsError(try db.commitPublication(
            makeCandidate(
                filename: "shared_a.sqlite",
                sha: shaOther,
                lastAccessedAtNs: 3_000,
                source: .localDirect(trainingSetId: 503)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        ))
        XCTAssertEqual(try db.fetchBinding(logicalFilename: "shared_a.sqlite", schemaVersion: 3)?.boundSha256, sha1)
        XCTAssertNil(try db.fetchObject(sha256: shaOther))

        // legacy_unbound 未放行时拒晋升，放行后晋升为 bound
        try AppDBFixture.openRaw(at: dbURL).write { rawDb in
            try rawDb.execute(sql: """
                INSERT INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES ('legacy.sqlite', 2, NULL, NULL, 'legacy_unbound', 0, 0)
                """)
        }
        XCTAssertThrowsError(try db.commitPublication(
            makeCandidate(
                filename: "legacy.sqlite", schemaVersion: 2, sha: shaOther,
                lastAccessedAtNs: 4_000, source: .localDirect(trainingSetId: 504)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        ))
        let promoted = try db.commitPublication(
            makeCandidate(
                filename: "legacy.sqlite", schemaVersion: 2, sha: shaOther,
                lastAccessedAtNs: 4_000, source: .localDirect(trainingSetId: 504)
            ),
            allowLegacyPromotion: true,
            activeReaderSha256s: []
        )
        XCTAssertEqual(promoted.binding.bindingState, .bound)
        XCTAssertEqual(promoted.binding.boundSha256, shaOther)
    }

    // MARK: - 409/404 retractRejectedLease

    func test_retractRejectedLease_withOtherOwnerKeepsObject_unownedDeletesObjectAndReturnsRelPath() throws {
        // Case A: B1 (.download) 与 B2 (.localDirect) 共享 shaShared
        let shaShared = makeSha(601)
        let relShared = "objects/\(shaShared).sqlite"
        try advanceJournalToDbVerified(trainingSetId: 601, leaseId: "lease-shared", sqliteLocalPath: relShared)
        _ = try db.commitPublication(
            makeCandidate(
                filename: "b1.sqlite", sha: shaShared, storageRelPath: relShared,
                lastAccessedAtNs: 1_000,
                source: .download(trainingSetId: 601, leaseId: "lease-shared", contentHash: "deadbeef", sqliteLocalPath: relShared)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try db.commitPublication(
            makeCandidate(
                filename: "b2.sqlite", sha: shaShared, storageRelPath: relShared,
                lastAccessedAtNs: 1_100,
                source: .localDirect(trainingSetId: 602)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )

        let unrefA = try db.retractRejectedLease(
            trainingSetId: 601, leaseId: "lease-shared",
            logicalFilename: "b1.sqlite", schemaVersion: 3,
            expectedSha256: shaShared, lastError: "409 lease expired",
            activeReaderSha256s: []
        )
        XCTAssertTrue(unrefA.isEmpty)
        XCTAssertNotNil(try db.fetchObject(sha256: shaShared))
        XCTAssertEqual(try db.listFreshEligibleBindings().map(\.binding.logicalFilename), ["b2.sqlite"])
        XCTAssertEqual(try db.listByState(.rejected).count, 1)

        // Case B: 无其他归属者且无保护 -> 撤回并删除 object 与返回 relPath
        let shaSolo = makeSha(603)
        let relSolo = "objects/\(shaSolo).sqlite"
        try advanceJournalToDbVerified(trainingSetId: 603, leaseId: "lease-solo", sqliteLocalPath: relSolo)
        _ = try db.commitPublication(
            makeCandidate(
                filename: "solo.sqlite", sha: shaSolo, storageRelPath: relSolo,
                lastAccessedAtNs: 2_000,
                source: .download(trainingSetId: 603, leaseId: "lease-solo", contentHash: "deadbeef", sqliteLocalPath: relSolo)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )

        let unrefB = try db.retractRejectedLease(
            trainingSetId: 603, leaseId: "lease-solo",
            logicalFilename: "solo.sqlite", schemaVersion: 3,
            expectedSha256: shaSolo, lastError: "404 lease not found",
            activeReaderSha256s: []
        )
        XCTAssertEqual(unrefB, [relSolo])
        XCTAssertNil(try db.fetchObject(sha256: shaSolo))

        // Case C: rejected-only 受 pending_training 保护 -> 留 object 供续局，但禁 fresh
        let shaPend = makeSha(604)
        let relPend = "objects/\(shaPend).sqlite"
        try advanceJournalToDbVerified(trainingSetId: 604, leaseId: "lease-pend", sqliteLocalPath: relPend)
        _ = try db.commitPublication(
            makeCandidate(
                filename: "pend.sqlite", sha: shaPend, storageRelPath: relPend,
                lastAccessedAtNs: 3_000,
                source: .download(trainingSetId: 604, leaseId: "lease-pend", contentHash: "deadbeef", sqliteLocalPath: relPend)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        try insertPendingTraining(filename: "pend.sqlite", schemaVersion: 3, sessionKey: "sk-pend")

        let unrefC = try db.retractRejectedLease(
            trainingSetId: 604, leaseId: "lease-pend",
            logicalFilename: "pend.sqlite", schemaVersion: 3,
            expectedSha256: shaPend, lastError: "409 lease expired",
            activeReaderSha256s: []
        )
        XCTAssertTrue(unrefC.isEmpty)
        XCTAssertNotNil(try db.fetchObject(sha256: shaPend))
        XCTAssertFalse(try db.listFreshEligibleBindings().contains { $0.binding.logicalFilename == "pend.sqlite" })
    }

    // MARK: - 删除 tombstone、共享别名、activeReader/pending 拦截与损坏清槽

    func test_deleteAndCorruptEvict_clearOnlyUnreferencedObjectsAndPreserveBoundSha256() throws {
        let sha = makeSha(701)
        let rel = "objects/\(sha).sqlite"
        _ = try db.commitPublication(
            makeCandidate(
                filename: "alias1.sqlite", sha: sha, storageRelPath: rel,
                byteSize: 8192, lastAccessedAtNs: 1_000,
                source: .localDirect(trainingSetId: 701)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try db.commitPublication(
            makeCandidate(
                filename: "alias2.sqlite", sha: sha, storageRelPath: rel,
                byteSize: 8192, lastAccessedAtNs: 2_000,
                source: .localDirect(trainingSetId: 702)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )

        // 删 alias1：生成 tombstone (bound + boundSha256 != nil + !isInstalled + !hasLocalOwner)，保留 object
        let del1 = try db.deleteBinding(
            logicalFilename: "alias1.sqlite", schemaVersion: 3,
            expectedSha256: sha, activeReaderSha256s: [], protectionFallback: .known([])
        )
        XCTAssertEqual(del1.status, .deleted)
        XCTAssertNil(del1.unreferencedRelPath)
        let b1After = try XCTUnwrap(try db.fetchBinding(logicalFilename: "alias1.sqlite", schemaVersion: 3))
        XCTAssertEqual(b1After.bindingState, .bound)
        XCTAssertEqual(b1After.boundSha256, sha)
        XCTAssertFalse(b1After.isInstalled)
        XCTAssertFalse(b1After.hasLocalOwner)
        XCTAssertTrue(b1After.isDeletionTombstone)
        XCTAssertNotNil(try db.fetchObject(sha256: sha))

        // activeReader 阻断删除 alias2
        let del2Active = try db.deleteBinding(
            logicalFilename: "alias2.sqlite", schemaVersion: 3,
            expectedSha256: sha, activeReaderSha256s: [sha], protectionFallback: .known([])
        )
        XCTAssertEqual(del2Active.status, .blockedByPending)

        // pending_training 阻断删除 alias2
        try insertPendingTraining(filename: "alias2.sqlite", schemaVersion: 3, sessionKey: "sk-alias2")
        let del2Pending = try db.deleteBinding(
            logicalFilename: "alias2.sqlite", schemaVersion: 3,
            expectedSha256: sha, activeReaderSha256s: [], protectionFallback: .known([])
        )
        XCTAssertEqual(del2Pending.status, .blockedByPending)

        // 错误 expectedSha256 拒绝删除
        try db.clearPending()
        let del2WrongSha = try db.deleteBinding(
            logicalFilename: "alias2.sqlite", schemaVersion: 3,
            expectedSha256: makeSha(999), activeReaderSha256s: [], protectionFallback: .known([])
        )
        XCTAssertEqual(del2WrongSha.status, .shaMismatch)

        // 最终删除 alias2：释放 object 并返回精确路径
        let del2 = try db.deleteBinding(
            logicalFilename: "alias2.sqlite", schemaVersion: 3,
            expectedSha256: sha, activeReaderSha256s: [], protectionFallback: .known([])
        )
        XCTAssertEqual(del2.status, .deleted)
        XCTAssertEqual(del2.unreferencedRelPath, rel)
        XCTAssertEqual(del2.objectByteSize, 8192)
        XCTAssertNil(try db.fetchObject(sha256: sha))
        let b2After = try XCTUnwrap(try db.fetchBinding(logicalFilename: "alias2.sqlite", schemaVersion: 3))
        XCTAssertTrue(b2After.isDeletionTombstone)

        // #303 v2 (.m3) 损坏清槽测试：evictCorruptBoundSlot 清 pending 并释放未引用 object，但保留 bound_sha256
        let shaCorrupt = makeSha(703)
        let relCorrupt = "objects/\(shaCorrupt).sqlite"
        _ = try db.commitPublication(
            makeCandidate(
                filename: "corrupt.sqlite", schemaVersion: 2, sha: shaCorrupt, storageRelPath: relCorrupt,
                lastAccessedAtNs: 3_000, source: .localDirect(trainingSetId: 703)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        try insertPendingTraining(filename: "corrupt.sqlite", schemaVersion: 2, sessionKey: "sk-corrupt")
        let evictPaths = try db.evictCorruptBoundSlot(
            logicalFilename: "corrupt.sqlite", schemaVersion: 2,
            expectedSha256: shaCorrupt, activeReaderSha256s: []
        )
        XCTAssertEqual(evictPaths, [relCorrupt])
        XCTAssertNil(try db.loadPending())
        XCTAssertNil(try db.fetchObject(sha256: shaCorrupt))
        XCTAssertEqual(try db.fetchBinding(logicalFilename: "corrupt.sqlite", schemaVersion: 2)?.boundSha256, shaCorrupt)
    }

    // MARK: - 精确 Pending Slot Owner 校验

    func test_verifyPendingSlotOwner_exactMatchForNormalAndReplay() throws {
        try insertPendingTraining(filename: "norm.sqlite", schemaVersion: 3, sessionKey: "sk-norm-1")
        let recId = try insertRecord(filename: "rep.sqlite", schemaVersion: 2)
        try insertPendingReplay(recordId: recId, filename: "rep.sqlite", schemaVersion: 2, startedAt: 888)

        XCTAssertTrue(try db.verifyPendingSlotOwner(.normal(sessionKey: "sk-norm-1"), logicalFilename: "norm.sqlite", schemaVersion: 3))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.normal(sessionKey: "wrong"), logicalFilename: "norm.sqlite", schemaVersion: 3))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.normal(sessionKey: "sk-norm-1"), logicalFilename: "norm.sqlite", schemaVersion: 2))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.normal(sessionKey: "sk-norm-1"), logicalFilename: "other.sqlite", schemaVersion: 3))

        XCTAssertTrue(try db.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: 888), logicalFilename: "rep.sqlite", schemaVersion: 2))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: 999), logicalFilename: "rep.sqlite", schemaVersion: 2))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.replay(recordId: recId + 1, startedAt: 888), logicalFilename: "rep.sqlite", schemaVersion: 2))
        XCTAssertFalse(try db.verifyPendingSlotOwner(.replay(recordId: recId, startedAt: 888), logicalFilename: "rep.sqlite", schemaVersion: 3))
    }

    // MARK: - 单事务失败回滚原子性

    func test_rollbackOnFailure_leavesManifestAndJournalAtomic() throws {
        let sha = makeSha(801)
        let rel = "objects/\(sha).sqlite"
        // 未经过 .downloaded -> ... -> .dbVerified 直接尝试 commitPublication(.download) 必须整事务回滚
        XCTAssertThrowsError(try db.commitPublication(
            makeCandidate(
                filename: "atomic.sqlite", sha: sha, storageRelPath: rel,
                lastAccessedAtNs: 1_000,
                source: .download(trainingSetId: 801, leaseId: "lease-missing", contentHash: "deadbeef", sqliteLocalPath: rel)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        ))
        XCTAssertNil(try db.fetchObject(sha256: sha))
        XCTAssertNil(try db.fetchBinding(logicalFilename: "atomic.sqlite", schemaVersion: 3))
        XCTAssertTrue(try db.listByState(.stored).isEmpty)
    }

    // MARK: - Defense-in-depth: Adoption conflict & Corrupt slot eviction guards

    func test_applyAdoptionWriteBatch_defenseInDepth_neverOverwritesBoundWithConflictedOrOtherSha() throws {
        let shaInstalled = makeSha(901)
        let shaTombstone = makeSha(902)
        let shaForeign = makeSha(903)

        _ = try db.commitPublication(
            makeCandidate(
                filename: "pinned_installed.sqlite", schemaVersion: 2, sha: shaInstalled,
                lastAccessedAtNs: 1_000, source: .localDirect(trainingSetId: 901)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try db.commitPublication(
            makeCandidate(
                filename: "pinned_tombstone.sqlite", schemaVersion: 2, sha: shaTombstone,
                lastAccessedAtNs: 2_000, source: .localDirect(trainingSetId: 902)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try db.deleteBinding(
            logicalFilename: "pinned_tombstone.sqlite", schemaVersion: 2,
            expectedSha256: shaTombstone, activeReaderSha256s: [], protectionFallback: .known([])
        )

        // 预先插入一条 legacy_unbound 确认其仍允许转 .conflicted
        try AppDBFixture.openRaw(at: dbURL).write { rawDb in
            try rawDb.execute(sql: """
                INSERT INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES ('unbound_row.sqlite', 2, NULL, NULL, 'legacy_unbound', 0, 0)
                """)
        }

        // 模拟陈旧/错误 caller 试图通过 adoption batch 把已 bound 行置为 conflicted 或改绑为另一 SHA
        let batch = CacheAdoptionWriteBatch(
            conflictedTargets: [
                ("pinned_installed.sqlite", 2, 999),
                ("pinned_tombstone.sqlite", 2, 999),
                ("unbound_row.sqlite", 2, nil),
            ],
            objectsToEnsure: [],
            bindingsToUpsert: [
                CacheAdoptionBindingUpsert(
                    logicalFilename: "pinned_installed.sqlite", schemaVersion: 2,
                    boundSha256: shaForeign, trainingSetId: 999,
                    bindingState: .bound, isInstalled: true, hasLocalOwner: true
                ),
                CacheAdoptionBindingUpsert(
                    logicalFilename: "pinned_tombstone.sqlite", schemaVersion: 2,
                    boundSha256: nil, trainingSetId: 999,
                    bindingState: .conflicted, isInstalled: false, hasLocalOwner: false
                ),
            ],
            journalBackfills: []
        )
        try db.applyAdoptionWriteBatch(batch)

        let installedAfter = try XCTUnwrap(try db.fetchBinding(logicalFilename: "pinned_installed.sqlite", schemaVersion: 2))
        XCTAssertEqual(installedAfter.bindingState, .bound)
        XCTAssertEqual(installedAfter.boundSha256, shaInstalled)
        XCTAssertTrue(installedAfter.isInstalled)
        XCTAssertTrue(installedAfter.hasLocalOwner)
        XCTAssertEqual(installedAfter.trainingSetId, 901)

        let tombstoneAfter = try XCTUnwrap(try db.fetchBinding(logicalFilename: "pinned_tombstone.sqlite", schemaVersion: 2))
        XCTAssertEqual(tombstoneAfter.bindingState, .bound)
        XCTAssertEqual(tombstoneAfter.boundSha256, shaTombstone)
        XCTAssertTrue(tombstoneAfter.isDeletionTombstone)
        XCTAssertEqual(tombstoneAfter.trainingSetId, 902)

        let unboundAfter = try XCTUnwrap(try db.fetchBinding(logicalFilename: "unbound_row.sqlite", schemaVersion: 2))
        XCTAssertEqual(unboundAfter.bindingState, .conflicted)
        XCTAssertNil(unboundAfter.boundSha256)
    }

    func test_evictCorruptBoundSlot_staleExpectedShaAndActiveReader_preservePendingAndSidecars() throws {
        let shaBound = makeSha(911)
        let shaStale = makeSha(912)
        let relPath = "objects/\(shaBound).sqlite"
        _ = try db.commitPublication(
            makeCandidate(
                filename: "guarded_slot.sqlite", schemaVersion: 3, sha: shaBound,
                storageRelPath: relPath, lastAccessedAtNs: 1_000,
                source: .localDirect(trainingSetId: 911)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )

        let paneState = SessionPeriodPaneState(
            periodOrder: [.daily, .m60],
            paneMode: .single(.upper),
            activePanel: .upper,
            singlePaneReturnSide: .lower
        )
        let pending = try PendingTraining(
            trainingSetFilename: "guarded_slot.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 5,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x07]),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_100,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0),
            sessionKey: "sk-guard-slot",
            periodPaneState: paneState
        )
        try db.savePending(pending)

        let recId = try insertRecord(filename: "guarded_slot.sqlite", schemaVersion: 3)
        let replay = try PendingReplay(
            recordId: recId,
            trainingSetFilename: "guarded_slot.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 8,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data([0x07]),
            cashBalance: 95_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_200,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0),
            periodPaneState: paneState
        )
        try db.saveReplay(replay)

        // 1. 陈旧/不匹配 expectedSha256 绝不得提前删除 pending_training / pending_replay 或 sidecar
        let staleUnref = try db.evictCorruptBoundSlot(
            logicalFilename: "guarded_slot.sqlite",
            schemaVersion: 3,
            expectedSha256: shaStale,
            activeReaderSha256s: []
        )
        XCTAssertTrue(staleUnref.isEmpty)
        XCTAssertEqual(try db.loadPending()?.sessionKey, "sk-guard-slot")
        XCTAssertEqual(try db.loadPending()?.periodPaneState, paneState)
        XCTAssertEqual(try db.loadReplay()?.recordId, recId)
        XCTAssertEqual(try db.loadReplay()?.periodPaneState, paneState)
        XCTAssertTrue(try XCTUnwrap(try db.fetchBinding(logicalFilename: "guarded_slot.sqlite", schemaVersion: 3)).isInstalled)
        XCTAssertNotNil(try db.fetchObject(sha256: shaBound))

        // 2. activeReader 持有租约时同样不得清槽或删除 pending/sidecar
        let activeUnref = try db.evictCorruptBoundSlot(
            logicalFilename: "guarded_slot.sqlite",
            schemaVersion: 3,
            expectedSha256: shaBound,
            activeReaderSha256s: [shaBound]
        )
        XCTAssertTrue(activeUnref.isEmpty)
        XCTAssertEqual(try db.loadPending()?.sessionKey, "sk-guard-slot")
        XCTAssertEqual(try db.loadPending()?.periodPaneState, paneState)
        XCTAssertEqual(try db.loadReplay()?.recordId, recId)
        XCTAssertEqual(try db.loadReplay()?.periodPaneState, paneState)
        XCTAssertTrue(try XCTUnwrap(try db.fetchBinding(logicalFilename: "guarded_slot.sqlite", schemaVersion: 3)).isInstalled)
        XCTAssertNotNil(try db.fetchObject(sha256: shaBound))

        // 3. legacy_unbound 绑定（非 bound）传具体 expectedSha256 时也不得清槽
        try AppDBFixture.openRaw(at: dbURL).write { rawDb in
            try rawDb.execute(sql: """
                INSERT INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES ('unbound_pending.sqlite', 3, NULL, NULL, 'legacy_unbound', 0, 0)
                """)
        }
        try insertPendingTraining(filename: "unbound_pending.sqlite", schemaVersion: 3, sessionKey: "sk-unbound")
        let unboundUnref = try db.evictCorruptBoundSlot(
            logicalFilename: "unbound_pending.sqlite",
            schemaVersion: 3,
            expectedSha256: shaBound,
            activeReaderSha256s: []
        )
        XCTAssertTrue(unboundUnref.isEmpty)
        XCTAssertEqual(try db.loadPending()?.sessionKey, "sk-unbound")
    }
}
