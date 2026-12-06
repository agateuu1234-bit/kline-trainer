import Testing
import Foundation
import ZIPFoundation
import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("DefaultZipExtractor")
struct DefaultZipExtractorTests {

    @Test func extract_validZip_returnsSqliteURL() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (zipURL, _) = try ZipFixture.makeMinimalSqliteZip(in: dir)
        let extractor = DefaultZipExtractor()
        let resultURL = try extractor.extract(zipURL: zipURL)

        #expect(resultURL.lastPathComponent.hasSuffix(".sqlite"))
        #expect(FileManager.default.fileExists(atPath: resultURL.path))
    }

    @Test func extract_corruptedZip_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let badZipURL = dir.appendingPathComponent("bad.zip")
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: badZipURL)
        let extractor = DefaultZipExtractor()

        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: badZipURL)
        }
    }

    @Test func extract_zipWithoutSqlite_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("nodb.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let payload = Data("hello".utf8)
        try archive.addEntry(
            with: "readme.txt",
            type: .file,
            uncompressedSize: Int64(payload.count),
            provider: { _, _ in payload }
        )
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_missingZip_throwsFileNotFound() throws {
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try extractor.extract(
                zipURL: URL(fileURLWithPath: "/tmp/__not_exist__/missing.zip")
            )
        }
    }

    // R1 修订：strict shape — 多 sqlite / 嵌套 sqlite / dir-named-.sqlite 全拒
    // （per codex round 1 finding 2 + plan §4 修订）

    @Test func extract_multipleTopLevelSqlite_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("multi.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let payload = ZipFixture.sqliteHeaderBytes()
        for name in ["aaa.sqlite", "bbb.sqlite"] {
            try archive.addEntry(
                with: name, type: .file,
                uncompressedSize: Int64(payload.count),
                provider: { _, _ in payload }
            )
        }
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_topLevelSqlitePlusNestedSqlite_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("nested.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let payload = ZipFixture.sqliteHeaderBytes()
        // top-level
        try archive.addEntry(
            with: "training.sqlite", type: .file,
            uncompressedSize: Int64(payload.count),
            provider: { _, _ in payload }
        )
        // nested in subdir
        try archive.addEntry(
            with: "evil/secret.sqlite", type: .file,
            uncompressedSize: Int64(payload.count),
            provider: { _, _ in payload }
        )
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_dirNamedSqliteOnly_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("dirname.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let payload = Data("readme".utf8)
        // dir-typed entry 命名 .sqlite — 不应被识别为 sqlite
        try archive.addEntry(
            with: "fake.sqlite/", type: .directory,
            uncompressedSize: 0,
            provider: { (_: Int64, _: Int) in Data() }
        )
        try archive.addEntry(
            with: "readme.txt", type: .file,
            uncompressedSize: Int64(payload.count),
            provider: { _, _ in payload }
        )
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    // R2 codex finding 2：1 sqlite + 1 junk file 必须 pre-extraction reject
    @Test func extract_sqlitePlusJunkSidecar_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("withjunk.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let sqlitePayload = ZipFixture.sqliteHeaderBytes()
        try archive.addEntry(
            with: "training.sqlite", type: .file,
            uncompressedSize: Int64(sqlitePayload.count),
            provider: { _, _ in sqlitePayload }
        )
        let junkPayload = Data([UInt8](repeating: 0xFF, count: 1024))
        try archive.addEntry(
            with: "junk.bin", type: .file,
            uncompressedSize: Int64(junkPayload.count),
            provider: { _, _ in junkPayload }
        )
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_validDbZip_andUppercaseDbSqlite_succeed() throws {
        let extractor = DefaultZipExtractor()
        for entryName in ["sample.db", "SAMPLE.DB", "UPPER.SQLITE"] {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let zipURL = dir.appendingPathComponent("valid-\(entryName).zip")
            guard let archive = Archive(url: zipURL, accessMode: .create) else {
                throw NSError(domain: "test", code: 1)
            }
            let payload = ZipFixture.sqliteHeaderBytes()
            try archive.addEntry(
                with: entryName, type: .file,
                uncompressedSize: Int64(payload.count),
                provider: { _, _ in payload }
            )
            let resultURL = try extractor.extract(zipURL: zipURL)
            #expect(resultURL.lastPathComponent == entryName)
            #expect(FileManager.default.fileExists(atPath: resultURL.path))
        }
    }

    @Test func extract_dbPlusSqlite_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("dbplussqlite.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let payload = ZipFixture.sqliteHeaderBytes()
        for name in ["a.db", "b.sqlite"] {
            try archive.addEntry(
                with: name, type: .file,
                uncompressedSize: Int64(payload.count),
                provider: { _, _ in payload }
            )
        }
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_dbPlusJunkSidecar_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("dbwithjunk.zip")
        guard let archive = Archive(url: zipURL, accessMode: .create) else {
            throw NSError(domain: "test", code: 1)
        }
        let dbPayload = ZipFixture.sqliteHeaderBytes()
        try archive.addEntry(
            with: "999002.SZ_1774972800.db", type: .file,
            uncompressedSize: Int64(dbPayload.count),
            provider: { _, _ in dbPayload }
        )
        let junkPayload = Data([UInt8](repeating: 0xFF, count: 512))
        try archive.addEntry(
            with: "sidecar.txt", type: .file,
            uncompressedSize: Int64(junkPayload.count),
            provider: { _, _ in junkPayload }
        )
        let extractor = DefaultZipExtractor()
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    // MARK: - Slice 2 RED: Full ZIP Structure, Limits & CRC32 Hardening

    @Test func extract_exceedsMaxUncompressedBytes_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data(repeating: 0x41, count: 256)
        let (zipURL, _) = try ZipFixture.makeMinimalSqliteZip(
            in: dir, zipFileName: "toobig.zip", sqliteFileName: "big.sqlite", sqlitePayload: payload
        )
        let extractor = DefaultZipExtractor(maxUncompressedBytes: 128)
        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try extractor.extract(zipURL: zipURL)
        }
    }

    @Test func extract_trailingBytesAfterEOCD_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var raw = makeRawStoredZip(filename: "training.sqlite", payload: ZipFixture.sqliteHeaderBytes())
        raw.append(contentsOf: [0xDE, 0xAD])
        let zipURL = dir.appendingPathComponent("trailing.zip")
        try raw.write(to: zipURL)

        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try DefaultZipExtractor().extract(zipURL: zipURL)
        }
    }

    @Test func extract_corruptCRC32WithMatchingHeaders_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = ZipFixture.sqliteHeaderBytes()
        let crc = payload.crc32(checksum: 0) ^ 0xFFFF_FFFF
        let raw = makeRawStoredZip(
            filename: "training.sqlite",
            payload: payload,
            lfhCRC: crc,
            cdCRC: crc
        )
        let zipURL = dir.appendingPathComponent("badcrc.zip")
        try raw.write(to: zipURL)

        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try DefaultZipExtractor().extract(zipURL: zipURL)
        }
    }

    @Test func extract_bit3DataDescriptorWithConflictingNonZeroLFH_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = ZipFixture.sqliteHeaderBytes()
        let realCRC = payload.crc32(checksum: 0)
        // flags bit 3 set (0x0008), LFH has non-zero size different from CD size -> must reject
        let raw = makeRawStoredZip(
            filename: "training.sqlite",
            payload: payload,
            flags: 0x0008,
            lfhCRC: realCRC,
            lfhCompressedSize: 999,
            lfhUncompressedSize: 999,
            cdCRC: realCRC,
            cdCompressedSize: UInt32(payload.count),
            cdUncompressedSize: UInt32(payload.count)
        )
        let zipURL = dir.appendingPathComponent("bit3conflict.zip")
        try raw.write(to: zipURL)

        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try DefaultZipExtractor().extract(zipURL: zipURL)
        }
    }

    @Test func extract_cdSizeMismatchHeaderLengths_throwsUnzipFailed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = ZipFixture.sqliteHeaderBytes()
        let raw = makeRawStoredZip(
            filename: "training.sqlite",
            payload: payload,
            cdCommentLenOverride: 4 // extra comment len claimed without extending CD/EOCD
        )
        let zipURL = dir.appendingPathComponent("cdlenmismatch.zip")
        try raw.write(to: zipURL)

        #expect(throws: AppError.trainingSet(.unzipFailed)) {
            _ = try DefaultZipExtractor().extract(zipURL: zipURL)
        }
    }

    private func makeRawStoredZip(
        filename: String,
        payload: Data,
        flags: UInt16 = 0,
        lfhCRC: UInt32? = nil,
        lfhCompressedSize: UInt32? = nil,
        lfhUncompressedSize: UInt32? = nil,
        cdCRC: UInt32? = nil,
        cdCompressedSize: UInt32? = nil,
        cdUncompressedSize: UInt32? = nil,
        cdCommentLenOverride: UInt16 = 0
    ) -> Data {
        func appendLE16(_ d: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 2))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 4))
        }
        let nameData = Data(filename.utf8)
        let crc = payload.crc32(checksum: 0)
        let sz = UInt32(payload.count)

        var out = Data()
        // LFH
        appendLE32(&out, 0x04034B50)
        appendLE16(&out, 20)
        appendLE16(&out, flags)
        appendLE16(&out, 0) // store
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE32(&out, lfhCRC ?? crc)
        appendLE32(&out, lfhCompressedSize ?? sz)
        appendLE32(&out, lfhUncompressedSize ?? sz)
        appendLE16(&out, UInt16(nameData.count))
        appendLE16(&out, 0)
        out.append(nameData)
        out.append(payload)

        let cdOffset = UInt32(out.count)
        appendLE32(&out, 0x02014B50)
        appendLE16(&out, 20)
        appendLE16(&out, 20)
        appendLE16(&out, flags)
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE32(&out, cdCRC ?? crc)
        appendLE32(&out, cdCompressedSize ?? sz)
        appendLE32(&out, cdUncompressedSize ?? sz)
        appendLE16(&out, UInt16(nameData.count))
        appendLE16(&out, 0)
        appendLE16(&out, cdCommentLenOverride)
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE32(&out, 0)
        appendLE32(&out, 0) // LFH offset 0
        out.append(nameData)

        let cdSize = UInt32(out.count) - cdOffset
        appendLE32(&out, 0x06054B50)
        appendLE16(&out, 0)
        appendLE16(&out, 0)
        appendLE16(&out, 1)
        appendLE16(&out, 1)
        appendLE32(&out, cdSize)
        appendLE32(&out, cdOffset)
        appendLE16(&out, 0)
        return out
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DefaultZipExtractorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
