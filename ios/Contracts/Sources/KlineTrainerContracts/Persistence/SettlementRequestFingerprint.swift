import CryptoKit
import Foundation

/// 规范结算请求指纹（Spec §4.1(2)）：在 `draw_uuid` 碰撞重铸前对不可变请求帧做确定性 SHA-256 摘要。
public enum SettlementRequestFingerprint {
    private static let protocolTag = "v1"

    public static func digest(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String?
    ) throws -> String {
        var encoder = FrameEncoder()
        try encoder.appendString(protocolTag)

        // (a) sessionKey, epochId, epochRevision
        try encoder.appendOptional(sessionKey) { try $0.appendString($1) }
        try encoder.appendOptional(record.epochId) { $0.appendInt64($1) }
        try encoder.appendOptional(record.epochRevision) { $0.appendInt64($1) }

        // (b) TrainingRecord 不可变标量字段与冻结费率
        try encoder.appendString(record.trainingSetFilename)
        encoder.appendInt(record.trainingSetSchemaVersion)
        encoder.appendInt64(record.createdAt)
        try encoder.appendString(record.stockCode)
        try encoder.appendString(record.stockName)
        encoder.appendInt(record.startYear)
        encoder.appendInt(record.startMonth)
        try encoder.appendDouble(record.totalCapital)
        try encoder.appendDouble(record.profit)
        try encoder.appendDouble(record.returnRate)
        try encoder.appendDouble(record.maxDrawdown)
        try encoder.appendOptional(record.closingCash) { try $0.appendDouble($1) }
        try encoder.appendOptional(record.writerVersion) { $0.appendInt($1) }
        encoder.appendInt(record.buyCount)
        encoder.appendInt(record.sellCount)
        encoder.appendInt(record.finalTick)
        try encoder.appendDouble(record.feeSnapshot.commissionRate)
        encoder.appendBool(record.feeSnapshot.minCommissionEnabled)

        // (c) 按输入数组顺序编码交易操作
        try encoder.appendArray(ops) { enc, op in
            enc.appendInt(op.globalTick)
            try enc.appendString(op.period.rawValue)
            try enc.appendString(op.direction.rawValue)
            try enc.appendDouble(op.price)
            enc.appendInt(op.shares)
            try enc.appendString(op.positionTier.rawValue)
            try enc.appendDouble(op.commission)
            try enc.appendDouble(op.stampDuty)
            try enc.appendDouble(op.totalCost)
            enc.appendInt64(op.createdAt)
        }

        // (d) 按输入数组顺序编码重铸前原始画线与规范化样式全属性
        try encoder.appendArray(drawings) { enc, dr in
            try enc.appendString(dr.id)
            try enc.appendString(dr.toolType.rawValue)
            enc.appendInt(dr.panelPosition)
            enc.appendBool(dr.isExtended)
            try enc.appendArray(dr.anchors) { anchorEnc, anchor in
                try anchorEnc.appendAnchor(anchor)
            }
            enc.appendInt(dr.revealTick)
            try enc.appendString(dr.period.rawValue)
            try enc.appendString(dr.lineSubType.rawValue)
            try enc.appendString(dr.lineStyle.rawValue)
            enc.appendInt(dr.thickness)
            try enc.appendString(dr.colorToken.rawValue)
            try enc.appendString(dr.labelMode.rawValue)
            enc.appendBool(dr.locked)
            try enc.appendString(dr.text)
            enc.appendInt(dr.fontSize)
            try enc.appendString(dr.textColorToken.rawValue)
            try enc.appendString(dr.textForm.rawValue)
            try enc.appendOptional(dr.tailAnchor) { anchorEnc, anchor in
                try anchorEnc.appendAnchor(anchor)
            }
        }

        let digest = SHA256.hash(data: encoder.data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private struct FrameEncoder {
    var data = Data()

    mutating func appendBool(_ value: Bool) {
        data.append(value ? 0x01 : 0x00)
    }

    mutating func appendUInt32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func appendUInt64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func appendInt64(_ value: Int64) {
        appendUInt64(UInt64(bitPattern: value))
    }

    mutating func appendInt(_ value: Int) {
        appendInt64(Int64(value))
    }

    mutating func appendDouble(_ value: Double) throws {
        guard value.isFinite else {
            throw AppError.persistence(.dbCorrupted)
        }
        appendUInt64(LedgerNumericBounds.normalizedZero(value).bitPattern)
    }

    mutating func appendString(_ value: String) throws {
        let utf8 = value.utf8
        guard let byteCount = UInt32(exactly: utf8.count) else {
            throw AppError.persistence(.dbCorrupted)
        }
        appendUInt32(byteCount)
        data.append(contentsOf: utf8)
    }

    mutating func appendOptional<T>(_ value: T?, _ encode: (inout FrameEncoder, T) throws -> Void) throws {
        if let value {
            data.append(0x01)
            try encode(&self, value)
        } else {
            data.append(0x00)
        }
    }

    mutating func appendArray<T>(_ items: [T], _ encode: (inout FrameEncoder, T) throws -> Void) throws {
        guard let count = UInt32(exactly: items.count) else {
            throw AppError.persistence(.dbCorrupted)
        }
        appendUInt32(count)
        for item in items {
            try encode(&self, item)
        }
    }

    mutating func appendAnchor(_ anchor: DrawingAnchor) throws {
        try appendString(anchor.period.rawValue)
        appendInt(anchor.candleIndex)
        try appendDouble(anchor.price)
    }
}
