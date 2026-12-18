import CryptoKit
import Foundation
import KlineTrainerContracts

/// P5 不可变缓存文件校验与原子路径辅助。
enum CacheSHA256 {
    private static let chunkSize = 64 * 1024

    static func sha256AndSize(of fileURL: URL) throws -> (sha256: String, byteSize: Int64) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw CacheErrorMapping.translate(error)
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        var totalBytes: Int64 = 0
        do {
            while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: chunkSize) }),
                  !chunk.isEmpty {
                hasher.update(data: chunk)
                totalBytes += Int64(chunk.count)
            }
        } catch {
            throw CacheErrorMapping.translate(error)
        }
        guard totalBytes > 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, totalBytes)
    }

    static func isValidSha256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
    }

    static func validateFilenameSafety(_ filename: String) throws {
        if filename.isEmpty
            || filename.contains("/")
            || filename.contains("\\")
            || filename.contains("..")
            || filename.contains("\0")
            || filename.hasPrefix(".staging-") {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "invalid filename rejected by cache boundary"
            )
        }
    }

    static func normalizedCacheFilename(_ metaFilename: String) throws -> String {
        try validateFilenameSafety(metaFilename)
        let lower = metaFilename.lowercased()
        if lower.hasSuffix(".sqlite") {
            return metaFilename
        }
        if lower.hasSuffix(".zip") {
            return String(metaFilename.dropLast(4)) + ".sqlite"
        }
        throw AppError.internalError(
            module: "P5-cache",
            detail: "filename must end in .sqlite or .zip (case-insensitive)"
        )
    }

    static func resolveSafeCacheChild(cacheRoot: URL, relPath: String) throws -> URL {
        guard !relPath.isEmpty,
              !relPath.hasPrefix("/"),
              !relPath.contains("\\"),
              !relPath.contains(".."),
              !relPath.contains("\0") else {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "invalid relative cache path"
            )
        }
        let candidate = cacheRoot.appendingPathComponent(relPath)
        let stdRoot = cacheRoot.standardizedFileURL.path
        let stdCand = candidate.standardizedFileURL.path
        let resolvedRoot = cacheRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedCand = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        guard stdCand.hasPrefix(stdRoot + "/"),
              resolvedCand.hasPrefix(resolvedRoot + "/") else {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "derived cache URL escaped cacheRoot"
            )
        }
        return candidate
    }

    @discardableResult
    static func unlinkIfExists(at url: URL) throws -> Bool {
        if Darwin.unlink(url.path) == 0 {
            return true
        }
        let err = errno
        if err == ENOENT {
            return false
        }
        throw AppError.persistence(.ioError("unlink_errno_\(err)"))
    }
}
