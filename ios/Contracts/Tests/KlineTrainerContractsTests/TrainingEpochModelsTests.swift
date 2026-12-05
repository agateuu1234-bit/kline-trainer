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

    @Test func trainingEpochTypes_codableRoundTrip() throws {
        let statusData = try JSONEncoder().encode(TrainingEpochStatus.archived)
        let decodedStatus = try JSONDecoder().decode(TrainingEpochStatus.self, from: statusData)
        #expect(decodedStatus == .archived)

        let details = TrainingEpochDetails(customName: "二阶段", note: "控制仓位", endedAt: 1_700_001_000, revision: 3)
        let detailsData = try JSONEncoder().encode(details)
        let decodedDetails = try JSONDecoder().decode(TrainingEpochDetails.self, from: detailsData)
        #expect(decodedDetails == details)

        let epoch = TrainingEpoch(
            id: 2,
            epochNumber: 2,
            initialCapital: 250_000,
            startedAt: 1_700_000_000,
            status: .archived,
            details: details
        )
        let epochData = try JSONEncoder().encode(epoch)
        let decodedEpoch = try JSONDecoder().decode(TrainingEpoch.self, from: epochData)
        #expect(decodedEpoch == epoch)
    }

    @Test func trainingRecordAndPendingTraining_codableBackwardCompatAndStampedRoundTrip() throws {
        let fee = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false)
        let rec = TrainingRecord(
            id: 11,
            trainingSetFilename: "set.sqlite",
            createdAt: 1_700_000_100,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2022,
            startMonth: 6,
            totalCapital: 100_000,
            profit: 5_000,
            returnRate: 0.05,
            maxDrawdown: 0.02,
            buyCount: 2,
            sellCount: 2,
            feeSnapshot: fee,
            finalTick: 25
        )
        #expect(rec.epochId == nil)
        #expect(rec.epochRevision == nil)
        let stampedRec = rec.withEpoch(id: 2, revision: 3)
        #expect(rec.epochId == nil)
        #expect(stampedRec.epochId == 2)
        #expect(stampedRec.epochRevision == 3)

        let stampedRecData = try JSONEncoder().encode(stampedRec)
        let decodedRec = try JSONDecoder().decode(TrainingRecord.self, from: stampedRecData)
        #expect(decodedRec.epochId == 2)
        #expect(decodedRec.epochRevision == 3)

        var legacyRecObj = try #require(try JSONSerialization.jsonObject(with: stampedRecData) as? [String: Any])
        legacyRecObj.removeValue(forKey: "epochId")
        legacyRecObj.removeValue(forKey: "epochRevision")
        let legacyRecData = try JSONSerialization.data(withJSONObject: legacyRecObj)
        let legacyDecodedRec = try JSONDecoder().decode(TrainingRecord.self, from: legacyRecData)
        #expect(legacyDecodedRec.epochId == nil)
        #expect(legacyDecodedRec.epochRevision == nil)

        let pending = try PendingTraining(
            trainingSetFilename: "set.sqlite",
            globalTickIndex: 8,
            upperPeriod: .m60,
            lowerPeriod: .m3,
            positionData: Data([0x01]),
            cashBalance: 100_000,
            feeSnapshot: fee,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial,
            sessionKey: "sk-codable"
        )
        #expect(pending.epochId == nil)
        #expect(pending.epochRevision == nil)
        let stampedPending = pending.withEpoch(id: 2, revision: 3)
        #expect(pending.epochId == nil)
        #expect(stampedPending.epochId == 2)
        #expect(stampedPending.epochRevision == 3)

        let stampedPendingData = try JSONEncoder().encode(stampedPending)
        let decodedPending = try JSONDecoder().decode(PendingTraining.self, from: stampedPendingData)
        #expect(decodedPending.epochId == 2)
        #expect(decodedPending.epochRevision == 3)

        var legacyPendingObj = try #require(try JSONSerialization.jsonObject(with: stampedPendingData) as? [String: Any])
        legacyPendingObj.removeValue(forKey: "epochId")
        legacyPendingObj.removeValue(forKey: "epochRevision")
        let legacyPendingData = try JSONSerialization.data(withJSONObject: legacyPendingObj)
        let legacyDecodedPending = try JSONDecoder().decode(PendingTraining.self, from: legacyPendingData)
        #expect(legacyDecodedPending.epochId == nil)
        #expect(legacyDecodedPending.epochRevision == nil)
    }
}
