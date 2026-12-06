import Foundation
import ZIPFoundation
import KlineTrainerContracts

public struct DefaultZipExtractor: ZipExtracting {
    public static let defaultMaxUncompressedBytes: Int = 64 * 1024 * 1024
    public let maxUncompressedBytes: Int

    public init(maxUncompressedBytes: Int = defaultMaxUncompressedBytes) {
        self.maxUncompressedBytes = max(1, maxUncompressedBytes)
    }

    public func extract(zipURL: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: zipURL.path) else {
            throw AppError.trainingSet(.fileNotFound)
        }

        let validated = try validateSingleSqliteZipLayout(at: zipURL)

        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw AppError.trainingSet(.unzipFailed)
        }

        var regularEntries: [Entry] = []
        for entry in archive {
            if entry.type == .file {
                regularEntries.append(entry)
            } else if entry.type == .symlink {
                throw AppError.trainingSet(.unzipFailed)
            }
        }
        guard regularEntries.count == 1 else {
            throw AppError.trainingSet(.unzipFailed)
        }
        let sqliteEntry = regularEntries[0]
        guard sqliteEntry.path == validated.filename else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZipExtract-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: outputDir, withIntermediateDirectories: true
            )
            let lastName = (validated.filename as NSString).lastPathComponent
            let outputURL = outputDir.appendingPathComponent(lastName)
            guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
                throw AppError.persistence(.ioError("create_extract_file"))
            }
            let outHandle = try FileHandle(forWritingTo: outputURL)
            var totalBytes = 0
            let limit = maxUncompressedBytes
            let expectedUncompressed = Int(validated.cdUncompressedSize)
            let computedCRC: CRC32
            do {
                computedCRC = try archive.extract(sqliteEntry, skipCRC32: false) { chunk in
                    totalBytes += chunk.count
                    if totalBytes > limit || totalBytes > expectedUncompressed {
                        throw AppError.trainingSet(.unzipFailed)
                    }
                    try outHandle.write(contentsOf: chunk)
                }
                try outHandle.close()
            } catch {
                try? outHandle.close()
                throw error
            }
            guard totalBytes == expectedUncompressed, computedCRC == validated.cdCRC else {
                throw AppError.trainingSet(.unzipFailed)
            }
            return outputURL
        } catch let appErr as AppError {
            try? FileManager.default.removeItem(at: outputDir)
            throw appErr
        } catch {
            try? FileManager.default.removeItem(at: outputDir)
            throw ZipErrorMapping.translate(error, fileURL: zipURL)
        }
    }

    private struct ValidatedZipLayout {
        let filename: String
        let cdCRC: UInt32
        let cdUncompressedSize: UInt32
    }

    private func validateSingleSqliteZipLayout(at zipURL: URL) throws -> ValidatedZipLayout {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: zipURL.path)
        } catch {
            throw ZipErrorMapping.translate(error, fileURL: zipURL)
        }
        guard let fileSizeNum = attrs[.size] as? NSNumber else {
            throw AppError.trainingSet(.unzipFailed)
        }
        let fileSize = fileSizeNum.int64Value
        guard fileSize > 22, fileSize <= Int64(Self.defaultMaxUncompressedBytes) else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: zipURL)
        } catch {
            throw ZipErrorMapping.translate(error, fileURL: zipURL)
        }
        defer { try? handle.close() }

        let totalSize = Int(fileSize)
        let tailLen = min(totalSize, 65_557)
        let tailOffset = totalSize - tailLen
        let tailData: Data
        do {
            try handle.seek(toOffset: UInt64(tailOffset))
            tailData = try handle.read(upToCount: tailLen) ?? Data()
        } catch {
            throw ZipErrorMapping.translate(error, fileURL: zipURL)
        }
        guard tailData.count == tailLen else {
            throw AppError.trainingSet(.unzipFailed)
        }

        // EOCD 扫描（从尾向头精确匹配 EOCD + trailing==0）
        var matchedEOCD: Int?
        if tailLen >= 22 {
            for pos in stride(from: tailLen - 22, through: 0, by: -1) {
                if Self.readUInt32(tailData, at: pos) == 0x06054B50 {
                    let commentLen = Int(Self.readUInt16(tailData, at: pos + 20))
                    if tailOffset + pos + 22 + commentLen == totalSize {
                        matchedEOCD = pos
                        break
                    }
                }
            }
        }
        guard let eocdLocalOffset = matchedEOCD else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let diskNumber = Self.readUInt16(tailData, at: eocdLocalOffset + 4)
        let cdStartDisk = Self.readUInt16(tailData, at: eocdLocalOffset + 6)
        let diskEntries = Self.readUInt16(tailData, at: eocdLocalOffset + 8)
        let totalEntries = Self.readUInt16(tailData, at: eocdLocalOffset + 10)
        let cdSize = Int(Self.readUInt32(tailData, at: eocdLocalOffset + 12))
        let cdOffset = Int(Self.readUInt32(tailData, at: eocdLocalOffset + 16))
        let eocdOffset = tailOffset + eocdLocalOffset

        guard diskNumber == 0, cdStartDisk == 0, diskEntries == 1, totalEntries == 1,
              cdSize >= 46, cdOffset >= 30, cdOffset + cdSize == eocdOffset else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let cdData = try Self.readExact(from: handle, offset: cdOffset, count: cdSize, zipURL: zipURL)
        guard Self.readUInt32(cdData, at: 0) == 0x02014B50 else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let cdFlags = Self.readUInt16(cdData, at: 8)
        let cdMethod = Self.readUInt16(cdData, at: 10)
        let cdCRC = Self.readUInt32(cdData, at: 16)
        let cdCSize = Self.readUInt32(cdData, at: 20)
        let cdUSize = Self.readUInt32(cdData, at: 24)
        let cdNameLen = Int(Self.readUInt16(cdData, at: 28))
        let cdExtraLen = Int(Self.readUInt16(cdData, at: 30))
        let cdCommentLen = Int(Self.readUInt16(cdData, at: 32))
        let cdDiskStart = Self.readUInt16(cdData, at: 34)
        let cdExternalAttrs = Self.readUInt32(cdData, at: 38)
        let cdLocalOffset = Int(Self.readUInt32(cdData, at: 42))

        guard cdDiskStart == 0,
              46 + cdNameLen + cdExtraLen + cdCommentLen == cdSize,
              (cdFlags & 0x0001) == 0,
              cdMethod == 0 || cdMethod == 8,
              Int(cdUSize) <= maxUncompressedBytes,
              Int(cdCSize) <= Self.defaultMaxUncompressedBytes,
              (cdExternalAttrs & 0x10) == 0 else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let unixMode = (cdExternalAttrs >> 16) & 0xF000
        if unixMode != 0 && unixMode != 0x8000 {
            throw AppError.trainingSet(.unzipFailed)
        }

        let cdNameBytes = cdData.subdata(in: 46..<(46 + cdNameLen))
        guard !cdNameBytes.isEmpty,
              !cdNameBytes.contains(0),
              let filename = String(data: cdNameBytes, encoding: .utf8),
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("..") else {
            throw AppError.trainingSet(.unzipFailed)
        }
        let lower = filename.lowercased()
        guard lower.hasSuffix(".sqlite") || lower.hasSuffix(".db") else {
            throw AppError.trainingSet(.unzipFailed)
        }

        guard cdLocalOffset >= 0, cdLocalOffset + 30 <= cdOffset else {
            throw AppError.trainingSet(.unzipFailed)
        }
        let lfhHeader = try Self.readExact(from: handle, offset: cdLocalOffset, count: 30, zipURL: zipURL)
        guard Self.readUInt32(lfhHeader, at: 0) == 0x04034B50 else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let lfhFlags = Self.readUInt16(lfhHeader, at: 6)
        let lfhMethod = Self.readUInt16(lfhHeader, at: 8)
        let lfhCRC = Self.readUInt32(lfhHeader, at: 14)
        let lfhCSize = Self.readUInt32(lfhHeader, at: 18)
        let lfhUSize = Self.readUInt32(lfhHeader, at: 22)
        let lfhNameLen = Int(Self.readUInt16(lfhHeader, at: 26))
        let lfhExtraLen = Int(Self.readUInt16(lfhHeader, at: 28))

        let hdrEnd = cdLocalOffset + 30
        let dataStart = hdrEnd + lfhNameLen + lfhExtraLen
        guard dataStart <= cdOffset,
              dataStart + Int(cdCSize) <= cdOffset,
              lfhFlags == cdFlags,
              lfhMethod == cdMethod,
              lfhNameLen == cdNameLen else {
            throw AppError.trainingSet(.unzipFailed)
        }

        let lfhNameBytes = try Self.readExact(from: handle, offset: hdrEnd, count: lfhNameLen, zipURL: zipURL)
        guard lfhNameBytes == cdNameBytes else {
            throw AppError.trainingSet(.unzipFailed)
        }

        if (lfhFlags & 0x0008) == 0 {
            guard lfhCRC == cdCRC, lfhCSize == cdCSize, lfhUSize == cdUSize else {
                throw AppError.trainingSet(.unzipFailed)
            }
        } else {
            guard (lfhCRC == 0 || lfhCRC == cdCRC),
                  (lfhCSize == 0 || lfhCSize == cdCSize),
                  (lfhUSize == 0 || lfhUSize == cdUSize) else {
                throw AppError.trainingSet(.unzipFailed)
            }
        }

        return ValidatedZipLayout(
            filename: filename,
            cdCRC: cdCRC,
            cdUncompressedSize: cdUSize
        )
    }

    private static func readExact(from handle: FileHandle, offset: Int, count: Int, zipURL: URL) throws -> Data {
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else {
                throw AppError.trainingSet(.unzipFailed)
            }
            return data
        } catch let appErr as AppError {
            throw appErr
        } catch {
            throw ZipErrorMapping.translate(error, fileURL: zipURL)
        }
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
