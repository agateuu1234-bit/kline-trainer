import XCTest
import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class RecordRepositoryBatchOpsTests: XCTestCase {

    private var dbURL: URL?
    private var db: DefaultAppDB?

    override func setUp() async throws {
        let url = try AppDBFixture.makeFreshDB()
        dbURL = url
        db = try DefaultAppDB(dbPath: url)
    }

    override func tearDown() async throws {
        db = nil
        if let url = dbURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        dbURL = nil
    }

    func test_loadTradeOperations_emptyIds_returnsEmptyDictionary() throws {
        let database = try XCTUnwrap(db)
        let result = try database.loadTradeOperations(recordIds: [])
        XCTAssertTrue(result.isEmpty)
    }

    func test_loadTradeOperations_deduplicatesIdsAndOrdersByRecordAndInsertId() throws {
        let database = try XCTUnwrap(db)
        let id1 = try database.insertRecord(
            makeRecord(createdAt: 1_000),
            ops: [
                makeOp(globalTick: 10, direction: .buy, price: 10.0),
                makeOp(globalTick: 50, direction: .sell, price: 11.0),
            ],
            drawings: []
        )
        let id2 = try database.insertRecord(
            makeRecord(createdAt: 2_000),
            ops: [makeOp(globalTick: 20, direction: .buy, price: 12.5)],
            drawings: []
        )
        let idEmpty = try database.insertRecord(makeRecord(createdAt: 3_000), ops: [], drawings: [])

        let result = try database.loadTradeOperations(recordIds: [id2, id1, id2, idEmpty, 999_999])
        XCTAssertEqual(Set(result.keys), [id1, id2])
        XCTAssertEqual(result[id1]?.map(\.globalTick), [10, 50])
        XCTAssertEqual(result[id1]?.map(\.direction), [.buy, .sell])
        XCTAssertEqual(result[id2]?.map(\.globalTick), [20])
        XCTAssertNil(result[idEmpty])
    }

    func test_loadTradeOperations_ignoresCorruptDrawingsJsonForTargetedRecords() throws {
        let database = try XCTUnwrap(db)
        let url = try XCTUnwrap(dbURL)
        let recordId = try database.insertRecord(
            makeRecord(createdAt: 1_500),
            ops: [makeOp(globalTick: 30, direction: .buy, price: 9.8)],
            drawings: []
        )
        let raw = try AppDBFixture.openRaw(at: url)
        try raw.write { txDb in
            try txDb.execute(
                sql: """
                INSERT INTO drawings
                  (record_id, tool_type, panel_position, is_extended, anchors, reveal_tick, draw_uuid, style_json)
                VALUES (?, 'ray', 0, 0, 'NOT-VALID-JSON', 0, 'corrupt-drawing-uuid', NULL)
                """,
                arguments: [recordId]
            )
        }

        let opsById = try database.loadTradeOperations(recordIds: [recordId])
        XCTAssertEqual(opsById[recordId]?.count, 1)
        XCTAssertEqual(opsById[recordId]?.first?.globalTick, 30)
    }

    func test_loadTradeOperations_chunksOver500RecordIds() throws {
        let database = try XCTUnwrap(db)
        var insertedIds: [Int64] = []
        for idx in 0..<520 {
            let id = try database.insertRecord(
                makeRecord(createdAt: Int64(10_000 + idx)),
                ops: [makeOp(globalTick: idx, direction: .buy, price: 10.0)],
                drawings: []
            )
            insertedIds.append(id)
        }

        let opsById = try database.loadTradeOperations(recordIds: insertedIds)
        XCTAssertEqual(opsById.count, 520)
        XCTAssertEqual(opsById[insertedIds[0]]?.first?.globalTick, 0)
        XCTAssertEqual(opsById[insertedIds[519]]?.first?.globalTick, 519)
    }

    func test_loadTradeOperations_corruptEnumThrowsDbCorrupted() throws {
        let database = try XCTUnwrap(db)
        let url = try XCTUnwrap(dbURL)
        let recordId = try database.insertRecord(makeRecord(createdAt: 1_000), ops: [], drawings: [])
        let raw = try AppDBFixture.openRaw(at: url)
        try raw.write { txDb in
            try txDb.execute(
                sql: """
                INSERT INTO trade_operations
                  (record_id, global_tick, period, direction, price, shares,
                   position_tier, commission, stamp_duty, total_cost, created_at)
                VALUES (?, 10, 'daily', 'UNKNOWN_DIR', 10.0, 100, 'tier1', 5.0, 0.0, 1005.0, 1000)
                """,
                arguments: [recordId]
            )
        }

        XCTAssertThrowsError(try database.loadTradeOperations(recordIds: [recordId])) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted)，实际 \(err)")
            }
        }
    }

    private func makeRecord(createdAt: Int64) -> TrainingRecord {
        TrainingRecord(
            id: nil,
            trainingSetFilename: "batch-test.sqlite",
            createdAt: createdAt,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2023,
            startMonth: 4,
            totalCapital: 100_000,
            profit: 1_000,
            returnRate: 0.01,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        )
    }

    private func makeOp(globalTick: Int, direction: TradeDirection, price: Double) -> TradeOperation {
        TradeOperation(
            globalTick: globalTick,
            period: .m3,
            direction: direction,
            price: price,
            shares: 100,
            positionTier: .tier1,
            commission: 5.0,
            stampDuty: direction == .sell ? 1.1 : 0.0,
            totalCost: 1_005.0,
            createdAt: 1_700_000_000_000
        )
    }
}
