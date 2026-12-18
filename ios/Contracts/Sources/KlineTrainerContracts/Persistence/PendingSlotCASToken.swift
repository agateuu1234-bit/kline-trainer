import CryptoKit
import Foundation

public enum PendingSlotKind: String, Equatable, Sendable {
    case normal
    case replay
}

public struct PendingSlotCASToken: Equatable, Hashable, Sendable {
    public let kind: PendingSlotKind
    public let sha256: String

    public init(kind: PendingSlotKind, sha256: String) {
        self.kind = kind
        self.sha256 = sha256
    }
}

public struct PendingTrainingDiagnostic: Equatable, Sendable {
    public let trainingSetFilename: String?
    public let trainingSetSchemaVersion: Int?
    public let globalTickIndex: Int?
    public let startedAt: Int64?
    public let accumulatedCapital: Double?
    public let cashBalance: Double?
    public let sessionKey: String?
    public let epochId: Int64?
    public let epochRevision: Int64?
    public let writerVersion: Int?
    public let casToken: PendingSlotCASToken
    public let decodedPending: PendingTraining?
    public let rawFeeSnapshot: FeeSnapshot?
    public let rawCheckpoint: RawLegacyPendingCheckpoint?

    public init(
        trainingSetFilename: String?,
        trainingSetSchemaVersion: Int?,
        globalTickIndex: Int?,
        startedAt: Int64?,
        accumulatedCapital: Double?,
        cashBalance: Double?,
        sessionKey: String?,
        epochId: Int64?,
        epochRevision: Int64?,
        writerVersion: Int?,
        casToken: PendingSlotCASToken,
        decodedPending: PendingTraining? = nil,
        rawFeeSnapshot: FeeSnapshot? = nil,
        rawCheckpoint: RawLegacyPendingCheckpoint? = nil
    ) {
        self.trainingSetFilename = trainingSetFilename
        self.trainingSetSchemaVersion = trainingSetSchemaVersion
        self.globalTickIndex = globalTickIndex
        self.startedAt = startedAt
        self.accumulatedCapital = accumulatedCapital
        self.cashBalance = cashBalance
        self.sessionKey = sessionKey
        self.epochId = epochId
        self.epochRevision = epochRevision
        self.writerVersion = writerVersion
        self.casToken = casToken
        self.decodedPending = decodedPending
        self.rawFeeSnapshot = rawFeeSnapshot
        self.rawCheckpoint = rawCheckpoint
    }
}

public struct PendingReplayDiagnostic: Equatable, Sendable {
    public let recordId: Int64?
    public let startedAt: Int64?
    public let replaySessionKey: String?
    public let writerVersion: Int?
    public let trainingSetFilename: String?
    public let trainingSetSchemaVersion: Int?
    public let casToken: PendingSlotCASToken
    public let decodedReplay: PendingReplay?
    public let rawFeeSnapshot: FeeSnapshot?

    public init(
        recordId: Int64?,
        startedAt: Int64?,
        replaySessionKey: String?,
        writerVersion: Int?,
        trainingSetFilename: String?,
        trainingSetSchemaVersion: Int?,
        casToken: PendingSlotCASToken,
        decodedReplay: PendingReplay? = nil,
        rawFeeSnapshot: FeeSnapshot? = nil
    ) {
        self.recordId = recordId
        self.startedAt = startedAt
        self.replaySessionKey = replaySessionKey
        self.writerVersion = writerVersion
        self.trainingSetFilename = trainingSetFilename
        self.trainingSetSchemaVersion = trainingSetSchemaVersion
        self.casToken = casToken
        self.decodedReplay = decodedReplay
        self.rawFeeSnapshot = rawFeeSnapshot
    }
}

public protocol PendingSlotDiagnosticsPort: Sendable {
    func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic?
    func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic?
    func upgradePre0014V3PendingAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining
    func upgradePre0014V3ReplayAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay
}

public struct PendingCASFrameEncoder {
    public private(set) var data = Data()

    public init() {}

    public mutating func appendByte(_ byte: UInt8) {
        data.append(byte)
    }

    public mutating func appendUInt32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func appendUInt64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func appendLengthPrefixedBytes(_ bytes: Data) throws {
        guard let count = UInt32(exactly: bytes.count) else {
            throw AppError.persistence(.dbCorrupted)
        }
        appendUInt32(count)
        data.append(bytes)
    }

    public mutating func appendLengthPrefixedUTF8(_ string: String) throws {
        try appendLengthPrefixedBytes(Data(string.utf8))
    }

    public mutating func appendSQLiteNull() {
        appendByte(0x00)
    }

    public mutating func appendSQLiteInteger(_ value: Int64) {
        appendByte(0x01)
        appendUInt64(UInt64(bitPattern: value))
    }

    public mutating func appendSQLiteReal(_ value: Double) {
        appendByte(0x02)
        appendUInt64(value.bitPattern)
    }

    public mutating func appendSQLiteTextBytes(_ bytes: Data) throws {
        appendByte(0x03)
        try appendLengthPrefixedBytes(bytes)
    }

    public mutating func appendSQLiteBlobBytes(_ bytes: Data) throws {
        appendByte(0x04)
        try appendLengthPrefixedBytes(bytes)
    }

    public func finalizedSHA256Hex() -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
