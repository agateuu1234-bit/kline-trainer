import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("TrainingEpoch core models & bounds")
struct TrainingEpochModelsTests {

    @Test func normalizeName_trimsValidatesLengthAndReturnsNilForBlank() throws {
        #expect(try TrainingEpochMetadataLimits.normalizeName("  第1阶段  ") == "第1阶段")
        #expect(try TrainingEpochMetadataLimits.normalizeName("   \n\t ") == nil)
        #expect(try TrainingEpochMetadataLimits.normalizeName(nil) == nil)

        let maxAllowed = String(repeating: "测", count: TrainingEpochMetadataLimits.maxCustomNameLength)
        #expect(try TrainingEpochMetadataLimits.normalizeName(maxAllowed) == maxAllowed)

        let tooLong = String(repeating: "测", count: TrainingEpochMetadataLimits.maxCustomNameLength + 1)
        #expect {
            try TrainingEpochMetadataLimits.normalizeName(tooLong)
        } throws: { error in
            guard case AppError.internalError = error else { return false }
            return true
        }
    }

    @Test func normalizeNote_trimsValidatesLengthAndReturnsNilForBlank() throws {
        #expect(try TrainingEpochMetadataLimits.normalizeNote("  严格止损  ") == "严格止损")
        #expect(try TrainingEpochMetadataLimits.normalizeNote("   \n ") == nil)
        #expect(try TrainingEpochMetadataLimits.normalizeNote(nil) == nil)

        let maxAllowed = String(repeating: "记", count: TrainingEpochMetadataLimits.maxNoteLength)
        #expect(try TrainingEpochMetadataLimits.normalizeNote(maxAllowed) == maxAllowed)

        let tooLong = String(repeating: "记", count: TrainingEpochMetadataLimits.maxNoteLength + 1)
        #expect {
            try TrainingEpochMetadataLimits.normalizeNote(tooLong)
        } throws: { error in
            guard case AppError.internalError = error else { return false }
            return true
        }
    }

    @Test func trainingEpoch_displayNameAndActiveFlags() {
        let fallbackEpoch = TrainingEpoch(
            id: 1,
            epochNumber: 3,
            initialCapital: 100_000,
            startedAt: 1_700_000_000,
            status: .active
        )
        #expect(fallbackEpoch.defaultTitle == "第 3 期")
        #expect(fallbackEpoch.displayName == "第 3 期")
        #expect(fallbackEpoch.isActive == true)
        #expect(fallbackEpoch.revision == 1)

        let customEpoch = TrainingEpoch(
            id: 2,
            epochNumber: 1,
            initialCapital: 500_000,
            startedAt: 1_690_000_000,
            status: .archived,
            details: TrainingEpochDetails(
                customName: "早盘磨合",
                note: "只做趋势突破",
                endedAt: 1_695_000_000,
                revision: 4
            )
        )
        #expect(customEpoch.displayName == "早盘磨合")
        #expect(customEpoch.defaultTitle == "第 1 期")
        #expect(customEpoch.isActive == false)
        #expect(customEpoch.endedAt == 1_695_000_000)
        #expect(customEpoch.revision == 4)
    }

    @Test func openingCapitalMatches_enforcesToleranceAndPositiveFiniteness() {
        #expect(LedgerNumericBounds.openingCapitalMatches(100_000.0 + 5e-7, expected: 100_000.0) == true)
        #expect(LedgerNumericBounds.openingCapitalMatches(100_000.009, expected: 100_000.0) == false)
        #expect(LedgerNumericBounds.openingCapitalMatches(0, expected: 0) == false)
        #expect(LedgerNumericBounds.openingCapitalMatches(-100, expected: -100) == false)
        #expect(LedgerNumericBounds.openingCapitalMatches(.nan, expected: 100_000) == false)
        #expect(LedgerNumericBounds.openingCapitalMatches(.infinity, expected: .infinity) == false)
    }

    @Test func epochRepositorySnapshotTypes_constructCleanly() {
        let epoch = TrainingEpoch(
            id: 1,
            epochNumber: 1,
            initialCapital: 1_000_000,
            startedAt: 1_700_000_000,
            status: .active
        )
        let stats = EpochStatistics(totalCount: 2, winCount: 1, currentCapital: 1_010_000)
        let aux = EpochAuxiliaryContext(hasPending: true, reviewMarkers: [7: .saved], replaySlotRecordId: 7)
        let snapshot = EpochLedgerSnapshot(
            epochs: [epoch],
            activeEpoch: epoch,
            activeRecords: [],
            activeStatistics: stats,
            allRecords: [],
            auxiliary: aux
        )
        #expect(snapshot.activeEpoch == epoch)
        #expect(snapshot.activeStatistics.currentCapital == 1_010_000)
        #expect(snapshot.auxiliary.hasPending == true)
        #expect(snapshot.auxiliary.replaySlotRecordId == 7)
        #expect(snapshot.auxiliary.reviewMarkers[7] == .saved)
    }
}
