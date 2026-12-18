// ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultFileSystemCacheManagerTests.swift
import Foundation
import Testing
@testable import KlineTrainerPersistence
import KlineTrainerContracts

@Suite("DefaultFileSystemCacheManager")
struct DefaultFileSystemCacheManagerTests {

    private func requireSingle<T>(
        _ items: [T],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> T {
        #expect(items.count == 1, sourceLocation: sourceLocation)
        return try #require(items.first, sourceLocation: sourceLocation)
    }

    private func makeTestCache() throws -> (cache: DefaultFileSystemCacheManager, db: DefaultAppDB, root: URL, cleanup: () -> Void) {
        let root = CacheFixture.makeTempCacheRoot()
        let (db, cleanupDB) = try CacheFixture.makeTempAppDB()
        let cache = try DefaultFileSystemCacheManager(cacheRoot: root, manifestStore: db)
        let cleanup: () -> Void = {
            CacheFixture.cleanup(root)
            cleanupDB()
        }
        return (cache, db, root, cleanup)
    }

    @Test("store: 把 src sqlite 写入 objects/<sha256>.sqlite，返回 TrainingSetFile 字段对齐")
    func store_happyPath_movesFileAndReturnsTrainingSetFile() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let src = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(src.deletingLastPathComponent()) }
        let meta = CacheFixture.meta(id: 42, filename: "stock_42.sqlite", schemaVersion: 2)

        let result = try cache.store(downloadedZip: src, meta: meta)

        #expect(result.id == 42)
        #expect(result.filename == "stock_42.sqlite")
        #expect(result.schemaVersion == 2)
        let sha = try #require(result.contentSha256)
        #expect(sha.count == 64)
        #expect(result.localURL.path.contains("/objects/"))
        #expect(result.localURL.lastPathComponent == "\(sha).sqlite")
        #expect(FileManager.default.fileExists(atPath: result.localURL.path))
        // R6 M-2: src 用 copy，不被 move 走；caller 自己负责清 src
        #expect(FileManager.default.fileExists(atPath: src.path), "src 应保留（caller retry-safe）")
        #expect(result.lastAccessedAt > 0)
        #expect(result.downloadedAt > 0)
    }

    // R6 M-2 regression: store fail 后 src 仍可用于 retry
    @Test("store: PRAGMA validation fail 后 src 仍存在，可 retry")
    func store_validationFail_srcRemainsForRetry() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        // src 不是合法 sqlite → openAndVerify 读 fail → store throws
        let bogus = FileManager.default.temporaryDirectory
            .appendingPathComponent("bogus-\(UUID()).sqlite")
        try Data("not sqlite".utf8).write(to: bogus)
        defer { try? FileManager.default.removeItem(at: bogus) }

        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try cache.store(downloadedZip: bogus, meta: CacheFixture.meta(id: 1, filename: "x.sqlite"))
        }
        // src 必须仍在（caller 可换 fixture 重试 or report）
        #expect(FileManager.default.fileExists(atPath: bogus.path),
                "src 不应因 store fail 被消耗")
    }

    // MARK: - Task 2: list / pickRandom / touch / delete

    @Test("listAvailable: 多次 store 后按 lastAccessedAt desc 列出")
    func listAvailable_returnsStoredFilesSortedByMtimeDesc() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let src1 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600001")
        defer { CacheFixture.cleanup(src1.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: src1, meta: CacheFixture.meta(id: 1, filename: "a.sqlite"))
        Thread.sleep(forTimeInterval: 0.05)
        let src2 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600002")
        defer { CacheFixture.cleanup(src2.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: src2, meta: CacheFixture.meta(id: 2, filename: "b.sqlite"))

        let all = cache.listAvailable()
        #expect(all.count == 2)
        #expect(all[0].id == 2, "newest first")
        #expect(all[1].id == 1)
    }

    @Test("pickRandom: 空 cache 返 nil；非空返其中一个")
    func pickRandom_returnsNilWhenEmpty_returnsAnyWhenNonEmpty() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        #expect(cache.pickRandom() == nil)

        let src = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(src.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: src, meta: CacheFixture.meta(id: 7, filename: "x.sqlite"))

        let picked = cache.pickRandom()
        #expect(picked?.id == 7)
    }

    @Test("touch: 更新 last_accessed_at_ns，listAvailable 排序受影响")
    func touch_updatesMtime_changesListSortOrder() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let s1 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600001")
        defer { CacheFixture.cleanup(s1.deletingLastPathComponent()) }
        let f1 = try cache.store(downloadedZip: s1, meta: CacheFixture.meta(id: 1, filename: "a.sqlite"))
        Thread.sleep(forTimeInterval: 0.05)
        let s2 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600002")
        defer { CacheFixture.cleanup(s2.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: s2, meta: CacheFixture.meta(id: 2, filename: "b.sqlite"))
        Thread.sleep(forTimeInterval: 0.05)
        cache.touch(f1)
        let after = cache.listAvailable()
        #expect(after[0].id == 1, "touch 后 1 应排到最前")
    }

    @Test("delete: 删除指定文件，listAvailable 不再包含")
    func delete_removesFile_listAvailableExcludesIt() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let s = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
        let f = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: 9, filename: "x.sqlite"))
        try cache.delete(f)
        #expect(cache.listAvailable().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.localURL.path))
    }

    @Test("delete: 不存在的文件抛 .trainingSet(.fileNotFound)")
    func delete_nonExistentThrowsFileNotFound() throws {
        let (cache, _, root, cleanup) = try makeTestCache()
        defer { cleanup() }

        let ghost = TrainingSetFile(
            id: 0, filename: "ghost.sqlite",
            localURL: root.appendingPathComponent("0__ghost.sqlite"),
            schemaVersion: 2, lastAccessedAt: 0, downloadedAt: 0)
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            try cache.delete(ghost)
        }
    }

    // MARK: - Task 3: LRU evict / same-id overwrite / concurrent store

    @Test("store: 超 maxCachedSets=20 时驱逐最老的")
    func store_evictsOldestWhenExceedsMaxCachedSets() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        var firstFile: TrainingSetFile?
        for i in 1...20 {
            let s = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: String(format: "600%03d", i))
            defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
            let f = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: i, filename: "f\(i).sqlite"))
            if i == 1 { firstFile = f }
        }
        #expect(cache.listAvailable().count == 20)

        let s21 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600021")
        defer { CacheFixture.cleanup(s21.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: s21, meta: CacheFixture.meta(id: 21, filename: "f21.sqlite"))

        let after = cache.listAvailable()
        #expect(after.count == 20)
        #expect(!after.contains { $0.id == 1 }, "id=1 应被驱逐")
        #expect(after.contains { $0.id == 21 }, "id=21 应在")
        if let f = firstFile {
            #expect(!FileManager.default.fileExists(atPath: f.localURL.path),
                    "id=1 物理文件应被删")
        }
    }

    @Test("store: 同 (filename, schemaVersion) 同字节幂等复用且 listAvailable 只 1 条，不同字节 fail-closed")
    func store_sameIdOverwritesOldFile() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let s1 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600001")
        defer { CacheFixture.cleanup(s1.deletingLastPathComponent()) }
        let r1 = try cache.store(downloadedZip: s1, meta: CacheFixture.meta(id: 5, filename: "x.sqlite"))
        let r2 = try cache.store(downloadedZip: s1, meta: CacheFixture.meta(id: 5, filename: "x.sqlite"))

        let all = cache.listAvailable()
        #expect(all.count == 1)
        #expect(all[0].id == 5)
        #expect(all[0].contentSha256 == r1.contentSha256)
        #expect(all[0].localURL.resolvingSymlinksInPath().path
                == r2.localURL.resolvingSymlinksInPath().path)

        let sOther = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600099")
        defer { CacheFixture.cleanup(sOther.deletingLastPathComponent()) }
        #expect(throws: (any Error).self) {
            _ = try cache.store(downloadedZip: sOther, meta: CacheFixture.meta(id: 5, filename: "x.sqlite"))
        }
        #expect(cache.listAvailable().first?.contentSha256 == r1.contentSha256)
    }

    @Test("store: 并发 10 次不同 id 全部成功 + listAvailable count=10")
    func store_concurrentDifferentIds_allSucceed() async throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...10 {
                group.addTask {
                    let s = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: String(format: "600%03d", i))
                    defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
                    _ = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: i, filename: "p\(i).sqlite"))
                }
            }
            try await group.waitForAll()
        }
        #expect(cache.listAvailable().count == 10)
    }

    // MARK: - Task 4: error paths + R1-R6 regressions

    @Test("store: src 文件不存在抛 .trainingSet(.fileNotFound)")
    func store_srcMissingThrowsFileNotFound() throws {
        let (cache, _, root, cleanup) = try makeTestCache()
        defer { cleanup() }

        let ghost = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID()).sqlite")
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            try cache.store(downloadedZip: ghost,
                            meta: CacheFixture.meta(id: 1, filename: "x.sqlite"))
        }
        let objectsEntries = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)) ?? []
        let stagingResidue = objectsEntries.filter { $0.hasPrefix(".staging-") }
        #expect(stagingResidue.isEmpty, "stageFile 失败后不应留 .staging-* orphan：\(stagingResidue)")
    }

    @Test("store: src 不是合法 sqlite 抛 .persistence(.dbCorrupted)")
    func store_invalidSqliteThrowsDbCorrupted() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let bogus = FileManager.default.temporaryDirectory
            .appendingPathComponent("bogus-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: bogus) }
        try Data("not a sqlite".utf8).write(to: bogus)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try cache.store(downloadedZip: bogus,
                            meta: CacheFixture.meta(id: 1, filename: "x.sqlite"))
        }
    }

    // R1 H-1 regression: 同 id 重新 store 的 src 损坏时，旧 cache 应保留
    @Test("store: 已存在 id 的 src 损坏时旧 cache 不丢（rollback safe）")
    func store_invalidNewSqlite_oldCachePreserved() throws {
        let (cache, _, root, cleanup) = try makeTestCache()
        defer { cleanup() }

        let valid1 = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(valid1.deletingLastPathComponent()) }
        let f1 = try cache.store(downloadedZip: valid1, meta: CacheFixture.meta(id: 5, filename: "stk.sqlite"))
        #expect(FileManager.default.fileExists(atPath: f1.localURL.path))

        let bogus = FileManager.default.temporaryDirectory
            .appendingPathComponent("bogus-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: bogus) }
        try Data("not a sqlite".utf8).write(to: bogus)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try cache.store(downloadedZip: bogus,
                            meta: CacheFixture.meta(id: 5, filename: "stk.sqlite"))
        }

        #expect(FileManager.default.fileExists(atPath: f1.localURL.path), "旧 cache 文件应保留")
        let listed = cache.listAvailable()
        #expect(listed.count == 1)
        #expect(listed[0].id == 5)
        #expect(listed[0].schemaVersion == 2)

        let objectsEntries = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)) ?? []
        let stagingResidue = objectsEntries.filter { $0.hasPrefix(".staging-") }
        #expect(stagingResidue.isEmpty, "staging 文件应被 defer 清理：\(stagingResidue)")
    }

    // R1 H-2 regression: src 文件 mtime 老不影响 evict
    @Test("store: src 文件 mtime 远古，store 后新 cache 不会被立刻 evict")
    func store_oldMtimeSrc_doesNotEvictNewCache() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        for i in 1...19 {
            let s = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: String(format: "600%03d", i))
            defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
            _ = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: i, filename: "f\(i).sqlite"))
        }

        let oldSrc = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600020")
        defer { CacheFixture.cleanup(oldSrc.deletingLastPathComponent()) }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 946_684_800)],
            ofItemAtPath: oldSrc.path)
        let f20 = try cache.store(downloadedZip: oldSrc, meta: CacheFixture.meta(id: 20, filename: "f20.sqlite"))

        let s21 = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600021")
        defer { CacheFixture.cleanup(s21.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: s21, meta: CacheFixture.meta(id: 21, filename: "f21.sqlite"))

        let after = cache.listAvailable()
        #expect(after.count == 20)
        #expect(after.contains { $0.id == 20 }, "id=20 不应因 src 老 mtime 被 evict")
        #expect(after.contains { $0.id == 21 })
        #expect(FileManager.default.fileExists(atPath: f20.localURL.path))
    }

    // R2 H-1 regression: 空 cache 首次 store 成功
    @Test("store: 空 cache 首次 store 成功")
    func store_emptyCacheFirstStore_succeeds() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }
        #expect(cache.listAvailable().isEmpty)

        let s = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
        let r = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: 99, filename: "first.sqlite"))
        #expect(r.id == 99)
        #expect(FileManager.default.fileExists(atPath: r.localURL.path))
        #expect(cache.listAvailable().count == 1)
    }

    // R2 H-2 regression: 21 rapid stores LRU 顺序稳定
    @Test("store: 21 个连续 store evict 应删 id=1（最早 store）")
    func store_21RapidStores_evictsOldestStored() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        for i in 1...21 {
            let s = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: String(format: "600%03d", i))
            defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
            _ = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: i, filename: "r\(i).sqlite"))
        }

        let after = cache.listAvailable()
        #expect(after.count == 20)
        #expect(after.contains { $0.id == 21 })
        #expect(!after.contains { $0.id == 1 }, "首次 store 的 id=1 应被 evict")
    }

    // R3 H-2 + R4 H-2 regression: caller 传带 path traversal 或非 .sqlite 扩展的 filename → 拒收
    @Test("store: filename 含 / .. \\ NULL / staging 前缀 / 非 .sqlite 扩展应拒")
    func store_filenameValidationRejectsBadInputs() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }
        let s = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }

        let bad: [String] = [
            "../escape.sqlite",
            "sub/dir.sqlite",
            "with\\back.sqlite",
            "..",
            "",
            ".staging-stealth.sqlite",
            "with\u{0000}null.sqlite",
            "foo.db",
            "noext",
            "trailingdot.sqlite.",
        ]
        for name in bad {
            #expect(throws: (any Error).self, "应拒 filename: \(name)") {
                try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: 1, filename: name))
            }
        }
    }

    // R3 H-2 regression: caller 给 file.localURL 指向 cache 外文件 → delete 不删该外部文件
    @Test("delete: 不信任 file.localURL，从 filename+schemaVersion 查 manifest；外部文件不被删")
    func delete_doesNotTrustLocalURL_externalFileSafe() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let victim = FileManager.default.temporaryDirectory
            .appendingPathComponent("victim-\(UUID()).sqlite")
        try Data("important".utf8).write(to: victim)
        defer { try? FileManager.default.removeItem(at: victim) }

        let evil = TrainingSetFile(
            id: 999, filename: "ghost.sqlite",
            localURL: victim,
            schemaVersion: 2, lastAccessedAt: 0, downloadedAt: 0)

        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            try cache.delete(evil)
        }
        #expect(FileManager.default.fileExists(atPath: victim.path), "外部文件不应被 cache 操作影响")
    }

    // R5 M-3 regression: pre-existing .staging-* 文件被清，不绕 LRU cap
    @Test("store: cache root 内残留 .staging-* 文件初始化时被清")
    func store_firstCallCleansStaleStagingFiles() throws {
        let root = CacheFixture.makeTempCacheRoot()
        let (db, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer {
            CacheFixture.cleanup(root)
            cleanupDB()
        }
        let stale1 = root.appendingPathComponent(".staging-OLD1__99__leftover.sqlite")
        let stale2 = root.appendingPathComponent(".staging-OLD2__88__leftover.sqlite")
        try Data("dummy".utf8).write(to: stale1)
        try Data("dummy".utf8).write(to: stale2)
        #expect(FileManager.default.fileExists(atPath: stale1.path))
        #expect(FileManager.default.fileExists(atPath: stale2.path))

        let cache = try DefaultFileSystemCacheManager(cacheRoot: root, manifestStore: db)
        let s = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: s, meta: CacheFixture.meta(id: 7, filename: "x.sqlite"))

        #expect(!FileManager.default.fileExists(atPath: stale1.path), "stale1 应被清")
        #expect(!FileManager.default.fileExists(atPath: stale2.path), "stale2 应被清")
        #expect(cache.listAvailable().count == 1)
    }

    // codex post-impl R7 regression: REST meta.filename 是 .zip，cache 应规范化为 .sqlite
    @Test("store: meta.filename=`<base>.zip` 时，cache 落盘 objects/<sha>.sqlite + 返回 .sqlite")
    func store_zipMetaFilename_normalizesToSqliteOnDisk() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let s = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(s.deletingLastPathComponent()) }
        let r = try cache.store(downloadedZip: s,
                                meta: CacheFixture.meta(id: 600519, filename: "600519_202001.zip"))

        #expect(r.filename == "600519_202001.sqlite")
        #expect(r.localURL.path.contains("/objects/"))
        #expect(FileManager.default.fileExists(atPath: r.localURL.path))
        let listed = cache.listAvailable()
        #expect(listed.count == 1)
        #expect(listed[0].id == 600519)
        #expect(listed[0].filename == "600519_202001.sqlite")
    }

    // R3 H-2 regression: touch 同样不信任 localURL
    @Test("touch: 不信任 file.localURL，外部文件 mtime 不变")
    func touch_doesNotTrustLocalURL_externalFileMtimeUnchanged() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let victim = FileManager.default.temporaryDirectory
            .appendingPathComponent("victim-\(UUID()).sqlite")
        try Data("important".utf8).write(to: victim)
        defer { try? FileManager.default.removeItem(at: victim) }
        let oldDate = Date(timeIntervalSince1970: 946_684_800)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: victim.path)

        let evil = TrainingSetFile(
            id: 1234, filename: "fake.sqlite", localURL: victim,
            schemaVersion: 2, lastAccessedAt: 0, downloadedAt: 0)
        cache.touch(evil)

        let attrs = try FileManager.default.attributesOfItem(atPath: victim.path)
        let actualMtime = (attrs[.modificationDate] as? Date) ?? Date()
        #expect(abs(actualMtime.timeIntervalSince1970 - oldDate.timeIntervalSince1970) < 1,
                "外部文件 mtime 不应被 cache.touch 影响")
    }

    @Test("v2 与 v3 同 id/filename 共存、同字节重存，touch/delete 只命中同代")
    func generationQualifiedPaths_coexistAndIsolateOperations() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let srcV2 = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(srcV2.deletingLastPathComponent()) }
        let fV2 = try cache.store(downloadedZip: srcV2, meta: CacheFixture.meta(id: 42, filename: "dup.zip", schemaVersion: 2))
        #expect(fV2.filename == "dup.sqlite")
        #expect(fV2.schemaVersion == 2)
        #expect(fV2.localURL.path.contains("/objects/"))

        let srcV3 = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(srcV3.deletingLastPathComponent()) }
        let fV3 = try cache.store(downloadedZip: srcV3, meta: CacheFixture.meta(id: 42, filename: "dup.zip", schemaVersion: 3))
        #expect(fV3.filename == "dup.sqlite")
        #expect(fV3.schemaVersion == 3)
        #expect(fV3.localURL.path.contains("/objects/"))

        let both = cache.listAvailable()
        #expect(both.count == 2)
        #expect(Set(both.map(\.schemaVersion)) == [2, 3])
        #expect(both.allSatisfy { $0.id == 42 && $0.filename == "dup.sqlite" })

        // Re-storing identical bytes updates v3 without touching v2
        _ = try cache.store(downloadedZip: srcV3, meta: CacheFixture.meta(id: 42, filename: "dup.sqlite", schemaVersion: 3))
        #expect(cache.listAvailable().count == 2)

        // Delete v2 keeps v3 intact; delete v3 clears all
        try cache.delete(fV2)
        let remaining = try requireSingle(cache.listAvailable())
        #expect(remaining.schemaVersion == 3)

        cache.touch(fV3)
        try cache.delete(fV3)
        #expect(cache.listAvailable().isEmpty)
    }

    @Test("disjoint namespace: v2 filename 'v3__dup.sqlite' 与 v3 filename 'dup.sqlite' 同 id 互不覆盖")
    func disjointNamespace_v2LiteralPrefixFilenameAndV3Coexist() throws {
        let (cache, _, _, cleanup) = try makeTestCache()
        defer { cleanup() }

        let srcV2 = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(srcV2.deletingLastPathComponent()) }
        let fV2 = try cache.store(downloadedZip: srcV2, meta: CacheFixture.meta(id: 42, filename: "v3__dup.zip", schemaVersion: 2))
        let srcV3 = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(srcV3.deletingLastPathComponent()) }
        let fV3 = try cache.store(downloadedZip: srcV3, meta: CacheFixture.meta(id: 42, filename: "dup.zip", schemaVersion: 3))

        #expect(fV2.localURL.standardizedFileURL.path != fV3.localURL.standardizedFileURL.path)
        #expect(fV3.localURL.path.contains("/objects/"))

        let items = cache.listAvailable()
        #expect(items.count == 2)
        #expect(items.contains(where: { $0.schemaVersion == 2 && $0.filename == "v3__dup.sqlite" }))
        #expect(items.contains(where: { $0.schemaVersion == 3 && $0.filename == "dup.sqlite" }))

        try cache.delete(fV2)
        let left = try requireSingle(cache.listAvailable())
        #expect(left.schemaVersion == 3 && left.filename == "dup.sqlite")
    }

    @Test("path-header 一致性: root 下 v3 或 generations/v3 下错代/无前缀文件均被 listAvailable 与 pickRandom 拒收且安全留盘")
    func mismatchedPathAndHeader_rejectedByListAvailable() throws {
        let root = CacheFixture.makeTempCacheRoot()
        let (db, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer {
            CacheFixture.cleanup(root)
            cleanupDB()
        }

        let v3A = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(v3A.deletingLastPathComponent()) }
        try FileManager.default.copyItem(at: v3A, to: root.appendingPathComponent("42__rogue.sqlite"))
        let v3B = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(v3B.deletingLastPathComponent()) }
        try FileManager.default.copyItem(at: v3B, to: root.appendingPathComponent("42__v3__rogue.sqlite"))

        let genV3Dir = root.appendingPathComponent("generations/v3", isDirectory: true)
        try FileManager.default.createDirectory(at: genV3Dir, withIntermediateDirectories: true)
        let v2InV3 = try CacheFixture.makeValidSqlite(schemaVersion: 2)
        defer { CacheFixture.cleanup(v2InV3.deletingLastPathComponent()) }
        let badInGenV3 = genV3Dir.appendingPathComponent("42__v3__bad.sqlite")
        try FileManager.default.copyItem(at: v2InV3, to: badInGenV3)
        let v3Unprefixed = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(v3Unprefixed.deletingLastPathComponent()) }
        try FileManager.default.copyItem(at: v3Unprefixed, to: genV3Dir.appendingPathComponent("42__bad.sqlite"))

        let cache = try DefaultFileSystemCacheManager(cacheRoot: root, manifestStore: db)
        #expect(cache.listAvailable().isEmpty)
        for _ in 0..<10 {
            #expect(cache.pickRandom() == nil)
        }
        #expect(FileManager.default.fileExists(atPath: badInGenV3.path), "错代文件应留盘不误删")
    }

    @Test("generations/v3 内的残留 .staging-* 文件在初始化/store 时被清理")
    func staleStagingInsideGenerationSubdir_cleanedOnFirstStore() throws {
        let root = CacheFixture.makeTempCacheRoot()
        let (db, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer {
            CacheFixture.cleanup(root)
            cleanupDB()
        }
        let genV3Dir = root.appendingPathComponent("generations/v3", isDirectory: true)
        try FileManager.default.createDirectory(at: genV3Dir, withIntermediateDirectories: true)
        let stale = genV3Dir.appendingPathComponent(".staging-orphan__99__old.sqlite")
        try Data("orphan".utf8).write(to: stale)
        #expect(FileManager.default.fileExists(atPath: stale.path))

        let cache = try DefaultFileSystemCacheManager(cacheRoot: root, manifestStore: db)
        let srcV3 = try CacheFixture.makeValidSqlite(schemaVersion: 3)
        defer { CacheFixture.cleanup(srcV3.deletingLastPathComponent()) }
        _ = try cache.store(downloadedZip: srcV3, meta: CacheFixture.meta(id: 99, filename: "fresh.zip", schemaVersion: 3))

        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test("大小写混合 .SQLITE 扩展名在 v2 与 v3 下均可收编/listAvailable 识别并完成 touch 与 delete")
    func caseInsensitiveSqliteExtension_v2AndV3RoundTripTouchAndDelete() throws {
        let root = CacheFixture.makeTempCacheRoot()
        let (db, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer {
            CacheFixture.cleanup(root)
            cleanupDB()
        }

        // 先放一个磁盘已存在的 v2 大写扩展名历史缓存文件（模拟升级前存量文件）
        let preV2Src = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600041")
        defer { CacheFixture.cleanup(preV2Src.deletingLastPathComponent()) }
        let preV2URL = root.appendingPathComponent("41__legacy.SQLITE")
        try FileManager.default.copyItem(at: preV2Src, to: preV2URL)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: root, manifestStore: db)
        let preListed = try requireSingle(cache.listAvailable())
        #expect(preListed.id == 41)
        #expect(preListed.schemaVersion == 2)
        #expect(preListed.filename == "legacy.SQLITE")
        cache.touch(preListed)
        let preSha = try #require(preListed.contentSha256)
        let preObj = try #require(try db.fetchObject(sha256: preSha))
        #expect(preObj.storageRelPath == "41__legacy.SQLITE")
        try cache.delete(preListed)
        #expect(cache.listAvailable().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: preV2URL.path))

        // 再通过 store 写入 v2 与 v3 混合大小写 .SQLITE 文件
        let v2Src = try CacheFixture.makeValidSqlite(schemaVersion: 2, stockCode: "600042")
        defer { CacheFixture.cleanup(v2Src.deletingLastPathComponent()) }
        let fV2 = try cache.store(
            downloadedZip: v2Src,
            meta: CacheFixture.meta(id: 42, filename: "stored_v2.SQLITE", schemaVersion: 2)
        )
        let v3Src = try CacheFixture.makeValidSqlite(schemaVersion: 3, stockCode: "600042")
        defer { CacheFixture.cleanup(v3Src.deletingLastPathComponent()) }
        let fV3 = try cache.store(
            downloadedZip: v3Src,
            meta: CacheFixture.meta(id: 42, filename: "sample.SQLITE", schemaVersion: 3)
        )

        let listed = cache.listAvailable()
        #expect(listed.count == 2)
        #expect(listed.contains { $0.id == 42 && $0.schemaVersion == 2 && $0.filename == "stored_v2.SQLITE" })
        #expect(listed.contains { $0.id == 42 && $0.schemaVersion == 3 && $0.filename == "sample.SQLITE" })

        cache.touch(fV2)
        cache.touch(fV3)
        try cache.delete(fV2)
        let afterDeleteV2 = try requireSingle(cache.listAvailable())
        #expect(afterDeleteV2.schemaVersion == 3)
        #expect(afterDeleteV2.filename == "sample.SQLITE")

        try cache.delete(fV3)
        #expect(cache.listAvailable().isEmpty)
    }
}
