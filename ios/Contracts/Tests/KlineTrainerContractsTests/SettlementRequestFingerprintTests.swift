import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("SettlementRequestFingerprint 规范请求摘要")
struct SettlementRequestFingerprintTests {

    private static func makeRecord(
        filename: String = "999003.SZ_1774972800.sqlite",
        schemaVersion: Int = 3,
        createdAt: Int64 = 1_700_000_000,
        stockCode: String = "999003",
        stockName: String = "测试股",
        totalCapital: Double = 100_000.0,
        profit: Double = 0.0,
        returnRate: Double = 0.0,
        maxDrawdown: Double = 0.0,
        closingCash: Double? = 100_000.0,
        writerVersion: Int? = 1,
        buyCount: Int = 1,
        sellCount: Int = 1,
        finalTick: Int = 40,
        commissionRate: Double = 0.0001,
        minCommissionEnabled: Bool = true,
        epochId: Int64? = 1,
        epochRevision: Int64? = 2
    ) -> TrainingRecord {
        TrainingRecord(
            id: nil,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2026,
            startMonth: 1,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: commissionRate, minCommissionEnabled: minCommissionEnabled),
            finalTick: finalTick,
            closingCash: closingCash,
            writerVersion: writerVersion
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeOp(
        tick: Int = 5,
        direction: TradeDirection = .buy,
        price: Double = 10.0,
        commission: Double = 5.0,
        stampDuty: Double = 0.0,
        totalCost: Double = 1005.0
    ) -> TradeOperation {
        TradeOperation(
            globalTick: tick,
            period: .m1,
            direction: direction,
            price: price,
            shares: 100,
            positionTier: .tier1,
            commission: commission,
            stampDuty: stampDuty,
            totalCost: totalCost,
            createdAt: 1_700_000_010
        )
    }

    private static func makeDrawing(
        id: String = "draw-1",
        toolType: DrawingToolType = .trend,
        anchors: [DrawingAnchor] = [
            DrawingAnchor(period: .m1, candleIndex: 1, price: 10.0),
            DrawingAnchor(period: .m1, candleIndex: 5, price: 12.0),
        ],
        tailAnchor: DrawingAnchor? = nil,
        text: String = "note"
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: toolType,
            anchors: anchors,
            isExtended: false,
            panelPosition: 0,
            revealTick: 5,
            period: .m1,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 2,
            colorToken: .orange,
            labelMode: .show,
            locked: false,
            text: text,
            fontSize: 14,
            textColorToken: .blue,
            textForm: .plain,
            tailAnchor: tailAnchor
        )
    }

    @Test("SettlementRequestFingerprint：-0.0 == +0.0、1-ULP 差异敏感、画线/操作顺序敏感、编码确定性 64 位小写 hex")
    func fingerprint_determinismSignedZeroAndUlpSensitivity() throws {
        let opBuy = Self.makeOp(tick: 5, direction: .buy, price: 10.0, commission: 5.0, stampDuty: 0.0, totalCost: 1005.0)
        let opSell = Self.makeOp(tick: 10, direction: .sell, price: 11.0, commission: 5.0, stampDuty: 0.55, totalCost: 1094.45)
        let tail = DrawingAnchor(period: .m1, candleIndex: 3, price: 0.0)
        let dr1 = Self.makeDrawing(id: "d-1", tailAnchor: tail)
        let dr2 = Self.makeDrawing(id: "d-2", toolType: .horizontal, anchors: [DrawingAnchor(period: .m1, candleIndex: 2, price: 9.5)])

        let recPosZero = Self.makeRecord(profit: 0.0, returnRate: 0.0, maxDrawdown: 0.0, closingCash: 0.0, commissionRate: 0.0)
        let recNegZero = Self.makeRecord(profit: -0.0, returnRate: -0.0, maxDrawdown: -0.0, closingCash: -0.0, commissionRate: -0.0)
        let opNegZero = Self.makeOp(tick: 5, direction: .buy, price: 10.0, commission: -0.0, stampDuty: -0.0, totalCost: -0.0)
        let opPosZero = Self.makeOp(tick: 5, direction: .buy, price: 10.0, commission: 0.0, stampDuty: 0.0, totalCost: 0.0)
        let tailNegZero = DrawingAnchor(period: .m1, candleIndex: 3, price: -0.0)
        let dr1NegZero = Self.makeDrawing(id: "d-1", tailAnchor: tailNegZero)

        let digest1 = try SettlementRequestFingerprint.digest(
            record: recPosZero, ops: [opPosZero, opSell], drawings: [dr1, dr2], sessionKey: "sk-1"
        )
        let digest2 = try SettlementRequestFingerprint.digest(
            record: recNegZero, ops: [opNegZero, opSell], drawings: [dr1NegZero, dr2], sessionKey: "sk-1"
        )
        #expect(digest1.count == 64)
        #expect(digest1.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })
        #expect(digest1 == digest2)

        // 1-ULP sensitivity
        let baseDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(), ops: [opBuy, opSell], drawings: [dr1, dr2], sessionKey: "sk-1"
        )
        let ulpClosingDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(closingCash: (100_000.0).nextUp),
            ops: [opBuy, opSell], drawings: [dr1, dr2], sessionKey: "sk-1"
        )
        #expect(baseDigest != ulpClosingDigest)

        let ulpAnchorDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(),
            ops: [opBuy, opSell],
            drawings: [
                Self.makeDrawing(id: "d-1", anchors: [
                    DrawingAnchor(period: .m1, candleIndex: 1, price: (10.0).nextUp),
                    DrawingAnchor(period: .m1, candleIndex: 5, price: 12.0),
                ], tailAnchor: tail),
                dr2,
            ],
            sessionKey: "sk-1"
        )
        #expect(baseDigest != ulpAnchorDigest)

        // Order sensitivity (ops, drawings, anchors)
        let swappedOpsDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(), ops: [opSell, opBuy], drawings: [dr1, dr2], sessionKey: "sk-1"
        )
        #expect(baseDigest != swappedOpsDigest)

        let swappedDrawingsDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(), ops: [opBuy, opSell], drawings: [dr2, dr1], sessionKey: "sk-1"
        )
        #expect(baseDigest != swappedDrawingsDigest)

        let swappedAnchorsDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(),
            ops: [opBuy, opSell],
            drawings: [
                Self.makeDrawing(id: "d-1", anchors: [
                    DrawingAnchor(period: .m1, candleIndex: 5, price: 12.0),
                    DrawingAnchor(period: .m1, candleIndex: 1, price: 10.0),
                ], tailAnchor: tail),
                dr2,
            ],
            sessionKey: "sk-1"
        )
        #expect(baseDigest != swappedAnchorsDigest)

        // Pre-remint dr.id, style, fee, epochRevision, sessionKey sensitivity
        let remintedIdDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(),
            ops: [opBuy, opSell],
            drawings: [Self.makeDrawing(id: "d-1-reminted", tailAnchor: tail), dr2],
            sessionKey: "sk-1"
        )
        #expect(baseDigest != remintedIdDigest)

        let styleChangedDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(),
            ops: [opBuy, opSell],
            drawings: [Self.makeDrawing(id: "d-1", tailAnchor: tail, text: "edited"), dr2],
            sessionKey: "sk-1"
        )
        #expect(baseDigest != styleChangedDigest)

        let epochRevDigest = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(epochRevision: 3),
            ops: [opBuy, opSell], drawings: [dr1, dr2], sessionKey: "sk-1"
        )
        #expect(baseDigest != epochRevDigest)

        // Length-prefixed string & array boundary framing prevents concatenation collisions
        let splitA = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(filename: "ab", stockCode: "c"),
            ops: [], drawings: [], sessionKey: "x"
        )
        let splitB = try SettlementRequestFingerprint.digest(
            record: Self.makeRecord(filename: "a", stockCode: "bc"),
            ops: [], drawings: [], sessionKey: "x"
        )
        #expect(splitA != splitB)

        // Non-finite Double rejected
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try SettlementRequestFingerprint.digest(
                record: Self.makeRecord(closingCash: .infinity),
                ops: [], drawings: [], sessionKey: "sk-1"
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try SettlementRequestFingerprint.digest(
                record: Self.makeRecord(),
                ops: [],
                drawings: [Self.makeDrawing(anchors: [DrawingAnchor(period: .m1, candleIndex: 1, price: .nan)])],
                sessionKey: "sk-1"
            )
        }
    }
}
