// Kline Trainer Swift Contracts — TrainingEpoch & LedgerNumericBounds (M0.3 / P4)

import Foundation

public enum TrainingEpochStatus: String, Codable, Equatable, Sendable {
    case active
    case archived
}

public enum TrainingEpochMetadataLimits {
    public static let maxCustomNameLength = 30
    public static let maxNoteLength = 120

    public static func normalizeName(_ raw: String?) throws -> String? {
        try normalize(raw, maxLength: maxCustomNameLength, fieldName: "customName")
    }

    public static func normalizeNote(_ raw: String?) throws -> String? {
        try normalize(raw, maxLength: maxNoteLength, fieldName: "note")
    }

    private static func normalize(_ raw: String?, maxLength: Int, fieldName: String) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= maxLength else {
            throw AppError.internalError(
                module: "P4-Epoch",
                detail: "\(fieldName) exceeds max length \(maxLength)"
            )
        }
        return trimmed
    }
}

public struct TrainingEpochDetails: Codable, Equatable, Sendable {
    public let customName: String?
    public let note: String?
    public let endedAt: Int64?
    public let revision: Int64

    public init(
        customName: String? = nil,
        note: String? = nil,
        endedAt: Int64? = nil,
        revision: Int64 = 1
    ) {
        self.customName = customName
        self.note = note
        self.endedAt = endedAt
        self.revision = revision
    }
}

public struct TrainingEpoch: Codable, Equatable, Identifiable, Sendable {
    public let id: Int64
    public let epochNumber: Int
    public let customName: String?
    public let note: String?
    public let initialCapital: Double
    public let startedAt: Int64
    public let endedAt: Int64?
    public let status: TrainingEpochStatus
    public let revision: Int64

    /// Cross-module designated initializer (<= 6 params to stay within SwiftLint/Lizard thresholds).
    public init(
        id: Int64,
        epochNumber: Int,
        initialCapital: Double,
        startedAt: Int64,
        status: TrainingEpochStatus,
        details: TrainingEpochDetails = .init()
    ) {
        self.id = id
        self.epochNumber = epochNumber
        self.customName = details.customName
        self.note = details.note
        self.initialCapital = initialCapital
        self.startedAt = startedAt
        self.endedAt = details.endedAt
        self.status = status
        self.revision = details.revision
    }

    public var isActive: Bool { status == .active }
    public var defaultTitle: String { "第 \(epochNumber) 期" }
    public var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        return defaultTitle
    }
}

public enum LedgerNumericBounds {
    public static let openingCapitalTolerance = 1e-6

    public static func normalizedZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }

    public static func openingCapitalMatches(_ candidate: Double, expected: Double) -> Bool {
        candidate.isFinite && candidate > 0
            && expected.isFinite && expected > 0
            && abs(candidate - expected) <= openingCapitalTolerance
    }

    public static func exactOpeningCapitalMatches(_ candidate: Double, expected: Double) -> Bool {
        candidate.isFinite && candidate > 0
            && expected.isFinite && expected > 0
            && normalizedZero(candidate) == normalizedZero(expected)
    }
}
