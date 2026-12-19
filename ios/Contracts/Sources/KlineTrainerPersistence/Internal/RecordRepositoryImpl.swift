import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// RecordRepository 静态方法实现。所有方法在 DefaultAppDB.dbQueue.read/write 闭包内调用。
/// 调用方负责 dbQueue.write 包事务 + GRDB 错误翻译。
enum RecordRepositoryImpl {

    static func insertRecord(_ db: Database, record: TrainingRecord,
                             ops: [TradeOperation],
                             drawings: [DrawingObject],
                             sessionKey: String? = nil,
                             settlementRequestDigest: String? = nil) throws -> Int64 {
        if sessionKey == nil, record.writerVersion != nil || record.closingCash != nil {
            throw AppError.internalError(
                module: "P4-Record",
                detail: "ordinary insertRecord cannot set v1 writerVersion or closingCash"
            )
        }
        // §4.7c 幂等锚：同 key 已入库（前次事务已 commit）→ no-op 返已存 id，不重插 ops/drawings。
        // 单写者 DatabaseQueue + 事务内查询无 race；UNIQUE index 兜底逻辑漏洞（漏判 → SQLITE_CONSTRAINT）。
        if let key = sessionKey,
           let existing = try Int64.fetchOne(db, sql:
               "SELECT id FROM training_records WHERE session_key = ?", arguments: [key]) {
            return existing
        }
        let isV1 = record.writerVersion == LedgerWriterVersion.v1ExactCash
        let hasV14Columns = try db.columns(in: "training_records").contains { $0.name == "writer_version" }
        if isV1 {
            guard hasV14Columns,
                  sessionKey != nil,
                  isValidDigestHex(settlementRequestDigest),
                  record.closingCash != nil,
                  record.epochRevision != nil else {
                throw AppError.internalError(module: "P4-Record", detail: "incomplete v1 record payload")
            }
        }
        let epochId: Int64
        if let requested = record.epochId {
            try EpochRepositoryImpl.assertActiveEpoch(db, id: requested)
            epochId = requested
        } else {
            epochId = try EpochRepositoryImpl.activeEpoch(db).id
        }
        try insertRecordRow(
            db,
            record: record,
            epochId: epochId,
            sessionKey: sessionKey,
            settlementRequestDigest: settlementRequestDigest,
            hasV14Columns: hasV14Columns
        )
        let recordId = db.lastInsertedRowID

        for op in ops {
            try db.execute(sql: """
                INSERT INTO trade_operations
                  (record_id, global_tick, period, direction, price, shares,
                   position_tier, commission, stamp_duty, total_cost, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    recordId, op.globalTick, op.period.rawValue, op.direction.rawValue,
                    op.price, op.shares, op.positionTier.rawValue,
                    op.commission, op.stampDuty, op.totalCost, op.createdAt
                ])
        }

        // codex whole-branch Finding 2：drawings 在到达这里前只经过结构性解码（LossyDrawingArray.decode），
        // 未必经过 reconciled()（唯一校验 id 的地方）——坏 pending/replay blob 可携带重复非空 id 直接 resume 进
        // engine.drawings。draw_uuid 是迁移 0009 的 NOT NULL/CHECK/UNIQUE 列，原样直插会 SQLITE_CONSTRAINT，
        // finalize 永久失败、用户卡死。此处（所有 finalize 唯一插入口）去重：空 id 或已见过的 id → 换新 UUID，
        // 首次出现的 id 保留；内容一条不丢。
        // codex whole-branch R7（medium）：上面这份去重此前只查【本批】的 `seenDrawUuids`——但 draw_uuid
        // 是**全库**唯一（迁移 0009 UNIQUE，非仅本批）。一个 resumed/legacy/损坏的 pending blob 可携带一个
        // 本批内不重复、但恰好与【之前某条已 finalize 记录】的 draw_uuid 相同的 id，仍会原样插入撞 UNIQUE、
        // 回滚、用户卡死。故在换新 UUID 前，除了本批 Set，额外查一次 `drawings` 表（同一 db/事务句柄，见下方
        // `dbCollision`）——碰撞（空/本批重复/库中已存在）→ 换新 UUID；否则保留原 id。
        var seenDrawUuids = Set<String>()
        for dr in drawings {
            let anchorsJSON = try jsonEncode(dr.anchors)
            let styleJSON = try jsonEncode(DrawingStyle(from: dr))
            // draw_uuid：迁移 0009 加的 NOT NULL/CHECK/UNIQUE 列（跨层身份，D16/D20）；dr.id 通常已是稳定 UUID
            // （Models.swift DrawingObject.id 默认值，或 lossy 层 legacy-idx-N 回填），但不能假设上游已去重
            // （见上方注释）——为空、本批已出现过、或已存在于 `drawings` 表（全局唯一约束）→ 换新 UUID，
            // 保证本次插入满足 NOT NULL/CHECK/UNIQUE。
            let drawUuid: String
            let batchCollision = dr.id.isEmpty || !seenDrawUuids.insert(dr.id).inserted
            // 本批未撞才需查库（省一次查询）；同一 db 句柄 = 同一写事务，能看见此前已 commit 的记录。
            let dbCollision: Bool
            if batchCollision {
                dbCollision = false
            } else {
                dbCollision = try Bool.fetchOne(db, sql:
                    "SELECT 1 FROM drawings WHERE draw_uuid = ? LIMIT 1", arguments: [dr.id]) ?? false
            }
            if batchCollision || dbCollision {
                drawUuid = UUID().uuidString
                seenDrawUuids.insert(drawUuid)
            } else {
                drawUuid = dr.id
            }
            // style_json：除 id/toolType/anchors/isExtended/panelPosition/reveal_tick 外的样式/文本字段束。
            try db.execute(sql: """
                INSERT INTO drawings
                  (record_id, tool_type, panel_position, is_extended, anchors, reveal_tick, draw_uuid, style_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    recordId, dr.toolType.rawValue, dr.panelPosition,
                    dr.isExtended ? 1 : 0, anchorsJSON, dr.revealTick, drawUuid, styleJSON
                ])
        }

        return recordId
    }

    static func listRecords(_ db: Database, limit: Int?) throws -> [TrainingRecord] {
        // R1 修订（codex med-1）：加 id DESC tiebreak 防同毫秒并列时 SQLite 任选不定序
        // code-review I-1：LIMIT 用 ? 占位符，与文件其它 SQL 站点参数化方式统一
        let baseSQL = "SELECT * FROM training_records ORDER BY created_at DESC, id DESC"
        let sql = limit != nil ? baseSQL + " LIMIT ?" : baseSQL
        let args: StatementArguments = limit.map { [$0] } ?? []
        let rows = try Row.fetchAll(db, sql: sql, arguments: args)
        return try rows.map { try recordFromRow($0) }
    }

    static func loadRecordBundle(_ db: Database, id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try loadRecordBundle(db, id: id, sanitizeLegacyFees: true)
    }

    static func loadRecordBundleRawFees(_ db: Database, id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try loadRecordBundle(db, id: id, sanitizeLegacyFees: false)
    }

    static func loadRecordBundle(
        _ db: Database,
        id: Int64,
        sanitizeLegacyFees: Bool
    ) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        guard let recRow = try Row.fetchOne(db, sql:
            "SELECT * FROM training_records WHERE id = ?", arguments: [id])
        else {
            // record 不存在：caller 编程错误（id 应来自 insertRecord 返回 / listRecords）
            throw AppError.persistence(.dbCorrupted)
        }
        let record = try recordFromRow(recRow, sanitizeLegacyFees: sanitizeLegacyFees)

        let opRows = try Row.fetchAll(db, sql:
            "SELECT * FROM trade_operations WHERE record_id = ? ORDER BY id ASC", arguments: [id])
        let ops = try opRows.map { try opFromRow($0) }

        let drRows = try Row.fetchAll(db, sql:
            "SELECT * FROM drawings WHERE record_id = ? ORDER BY id ASC", arguments: [id])
        // 未知/未来 tool_type 的 finalized 行 → drawingFromRow 返回 nil，compactMap 跳过（不伪装成 .horizontal）。
        let drawings = try drRows.compactMap { try drawingFromRow($0) }

        return (record, ops, drawings)
    }

    static func loadTradeOperations(_ db: Database, recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
        let uniqueIds = Array(Set(recordIds)).sorted()
        guard !uniqueIds.isEmpty else { return [:] }

        var result: [Int64: [TradeOperation]] = [:]
        let chunkSize = 500
        for start in stride(from: 0, to: uniqueIds.count, by: chunkSize) {
            let chunk = Array(uniqueIds[start..<min(start + chunkSize, uniqueIds.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = """
                SELECT record_id, global_tick, period, direction, price, shares,
                       position_tier, commission, stamp_duty, total_cost, created_at
                FROM trade_operations
                WHERE record_id IN (\(placeholders))
                ORDER BY record_id ASC, id ASC
                """
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
            for row in rows {
                let recordId: Int64 = row["record_id"]
                let op = try opFromRow(row)
                result[recordId, default: []].append(op)
            }
        }
        return result
    }

    static func statistics(_ db: Database) throws
        -> (totalCount: Int, winCount: Int, currentCapital: Double)
    {
        let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_records") ?? 0
        let wins = try Int.fetchOne(db, sql:
            "SELECT COUNT(*) FROM training_records WHERE profit > 0") ?? 0
        // 因果提交序（id DESC）取最后提交记录，经 resolvedClosingCash() 解析精确余额
        let lastRow = try Row.fetchOne(db, sql: "SELECT * FROM training_records ORDER BY id DESC LIMIT 1")
        let cap: Double
        if let lastRow {
            let record = try recordFromRow(lastRow)
            cap = try record.resolvedClosingCash()
        } else {
            cap = 0
        }
        return (total, wins, cap)
    }

    /// 删除全部训练记录及其 FK 子行（drawings / trade_operations）。
    /// schema 无 ON DELETE CASCADE，故子表先删；调用方负责 dbQueue.write 事务包裹。
    static func deleteAll(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM drawings")
        try db.execute(sql: "DELETE FROM trade_operations")
        try db.execute(sql: "DELETE FROM training_records")
    }

    // MARK: - Row → Model

    static func recordFromRow(_ row: Row, sanitizeLegacyFees: Bool = true) throws -> TrainingRecord {
        let feeJSON: String = row["fee_snapshot"]
        let decodedFee: FeeSnapshot = try jsonDecode(feeJSON, as: FeeSnapshot.self)
        let epochId: Int64? = row.hasColumn("epoch_id") ? row["epoch_id"] : nil
        let schemaVersion: Int = row.hasColumn("training_set_schema_version")
            ? (row["training_set_schema_version"] ?? 2) : 2
        let writerVersion = row.hasColumn("writer_version") ? try optionalTypedInt(row["writer_version"]) : nil
        let closingCash = row.hasColumn("closing_cash") ? try optionalTypedDouble(row["closing_cash"]) : nil
        let epochRevision = row.hasColumn("epoch_revision") ? try optionalTypedInt64(row["epoch_revision"]) : nil
        let digest = row.hasColumn("settlement_request_digest")
            ? try optionalTypedString(row["settlement_request_digest"]) : nil
        let totalCapital: Double = row["total_capital"]
        let profit: Double = row["profit"]
        let returnRate: Double = row["return_rate"]
        let maxDrawdown: Double = row["max_drawdown"]

        switch writerVersion {
        case LedgerWriterVersion.v1ExactCash:
            guard closingCash != nil,
                  epochRevision != nil,
                  isValidDigestHex(digest),
                  decodedFee.commissionRate.isFinite,
                  decodedFee.commissionRate >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            let record = TrainingRecord(
                id: row["id"], trainingSetFilename: row["training_set_filename"],
                trainingSetSchemaVersion: schemaVersion, createdAt: row["created_at"],
                stockCode: row["stock_code"], stockName: row["stock_name"],
                startYear: row["start_year"], startMonth: row["start_month"],
                totalCapital: totalCapital, profit: profit, returnRate: returnRate,
                maxDrawdown: maxDrawdown, buyCount: row["buy_count"], sellCount: row["sell_count"],
                feeSnapshot: decodedFee, finalTick: row["final_tick"],
                closingCash: closingCash, writerVersion: writerVersion
            ).withEpoch(id: epochId, revision: epochRevision)
            _ = try record.resolvedClosingCash()
            return record
        case nil:
            guard closingCash == nil, epochRevision == nil, digest == nil,
                  totalCapital.isFinite, profit.isFinite, returnRate.isFinite, maxDrawdown.isFinite else {
                throw AppError.persistence(.dbCorrupted)
            }
            let fee = sanitizeLegacyFees ? decodedFee.sanitizedForLegacyCorruption() : decodedFee
            return TrainingRecord(
                id: row["id"], trainingSetFilename: row["training_set_filename"],
                trainingSetSchemaVersion: schemaVersion, createdAt: row["created_at"],
                stockCode: row["stock_code"], stockName: row["stock_name"],
                startYear: row["start_year"], startMonth: row["start_month"],
                totalCapital: totalCapital, profit: profit, returnRate: returnRate,
                maxDrawdown: maxDrawdown, buyCount: row["buy_count"], sellCount: row["sell_count"],
                feeSnapshot: fee, finalTick: row["final_tick"],
                closingCash: nil, writerVersion: nil
            ).withEpoch(id: epochId, revision: nil)
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    static func isValidDigestHex(_ value: String?) -> Bool {
        guard let value, value.count == 64 else { return false }
        return value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    private static func insertRecordRow(
        _ db: Database,
        record: TrainingRecord,
        epochId: Int64,
        sessionKey: String?,
        settlementRequestDigest: String?,
        hasV14Columns: Bool
    ) throws {
        let feeJSON = try jsonEncode(record.feeSnapshot)
        if hasV14Columns {
            let isV1 = record.writerVersion == LedgerWriterVersion.v1ExactCash
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick, session_key,
                   epoch_id, closing_cash, writer_version, epoch_revision, settlement_request_digest)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    record.trainingSetFilename, record.trainingSetSchemaVersion, record.createdAt,
                    record.stockCode, record.stockName, record.startYear, record.startMonth,
                    record.totalCapital, record.profit, record.returnRate, record.maxDrawdown,
                    record.buyCount, record.sellCount, feeJSON, record.finalTick, sessionKey, epochId,
                    isV1 ? record.closingCash : nil,
                    isV1 ? LedgerWriterVersion.v1ExactCash : nil,
                    isV1 ? record.epochRevision : nil,
                    isV1 ? settlementRequestDigest : nil
                ])
        } else {
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick, session_key,
                   epoch_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    record.trainingSetFilename, record.trainingSetSchemaVersion, record.createdAt,
                    record.stockCode, record.stockName, record.startYear, record.startMonth,
                    record.totalCapital, record.profit, record.returnRate, record.maxDrawdown,
                    record.buyCount, record.sellCount, feeJSON, record.finalTick, sessionKey, epochId
                ])
        }
    }

    static func optionalTypedInt(_ dbValue: DatabaseValue) throws -> Int? {
        guard !dbValue.isNull else { return nil }
        guard let parsed = Int.fromDatabaseValue(dbValue) else { throw AppError.persistence(.dbCorrupted) }
        return parsed
    }

    static func optionalTypedInt64(_ dbValue: DatabaseValue) throws -> Int64? {
        guard !dbValue.isNull else { return nil }
        guard let parsed = Int64.fromDatabaseValue(dbValue) else { throw AppError.persistence(.dbCorrupted) }
        return parsed
    }

    static func optionalTypedDouble(_ dbValue: DatabaseValue) throws -> Double? {
        guard !dbValue.isNull else { return nil }
        guard let parsed = Double.fromDatabaseValue(dbValue) else { throw AppError.persistence(.dbCorrupted) }
        return parsed
    }

    static func optionalTypedString(_ dbValue: DatabaseValue) throws -> String? {
        guard !dbValue.isNull else { return nil }
        guard let parsed = String.fromDatabaseValue(dbValue) else { throw AppError.persistence(.dbCorrupted) }
        return parsed
    }

    private static func opFromRow(_ row: Row) throws -> TradeOperation {
        let periodRaw: String = row["period"]
        guard let period = Period(rawValue: periodRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let dirRaw: String = row["direction"]
        guard let direction = TradeDirection(rawValue: dirRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let tierRaw: String = row["position_tier"]
        guard let tier = PositionTier(rawValue: tierRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return TradeOperation(
            globalTick: row["global_tick"], period: period, direction: direction,
            price: row["price"], shares: row["shares"], positionTier: tier,
            commission: row["commission"], stampDuty: row["stamp_duty"],
            totalCost: row["total_cost"], createdAt: row["created_at"]
        )
    }

    /// 返回 nil = 未知/未来 `tool_type` 的 finalized 行 → **lossy 跳过**（不静默伪装成 `.horizontal`，codex R3-medium）。
    /// finalized 行只读、加载不重写，跳过非破坏性（DB 行保留、仅本次不呈现）。caller 用 compactMap 过滤 nil。
    private static func drawingFromRow(_ row: Row) throws -> DrawingObject? {
        let toolRaw: String = row["tool_type"]
        guard let tool = DrawingToolType(rawValue: toolRaw) else { return nil }   // 未知→跳过，不 coerce .horizontal
        let anchorsJSON: String = row["anchors"]
        // codex whole-branch R15（high）：版本容错解码 —— 未知 future Period raw value（如更新版本
        // app 写入的新周期）用 LossyAnchor 兜底回退 .daily，不 throw（同下方 DrawingStyle 同一原则）。
        let anchors: [DrawingAnchor] = try jsonDecode(anchorsJSON, as: [LossyAnchor].self)
            .map { $0.toDrawingAnchor() }
        let drawUuid: String = row["draw_uuid"]
        let isExt = (row["is_extended"] as Int) != 0
        // NULL style_json（旧行）→ **行感知兜底**：lineSubType 由 is_extended 派生（true→.ray/false→.straight）、
        // period 由锚点派生——不能用扁平 defaults（会把 is_extended=1 的旧线错读成 .straight，codex R3-high）。
        let style: DrawingStyle = try (row["style_json"] as String?)
            .map { try jsonDecode($0, as: DrawingStyle.self) }
            ?? DrawingStyle.legacyFallback(isExtended: isExt, period: anchors.first?.period ?? .m3)
        return DrawingObject(
            id: drawUuid, toolType: tool, anchors: anchors,
            isExtended: isExt, panelPosition: row["panel_position"],
            revealTick: row["reveal_tick"], period: style.period, lineSubType: style.lineSubType,
            lineStyle: style.lineStyle, thickness: style.thickness, colorToken: style.colorToken,
            labelMode: style.labelMode, locked: style.locked, text: style.text, fontSize: style.fontSize,
            textColorToken: style.textColorToken, textForm: style.textForm, tailAnchor: style.tailAnchor)
    }

    /// anchors 列（及 DrawingStyle.tailAnchor）的版本容错解码载体：Period 先解出原始 rawValue 再映射，
    /// 未知 future 值（如更新版本 app 写入的新周期）→ 回退 `.daily`，不 throw（codex whole-branch R15-high）。
    private struct LossyAnchor: Decodable {
        let period: String
        let candleIndex: Int
        let price: Double
        func toDrawingAnchor() -> DrawingAnchor {
            DrawingAnchor(period: Period(rawValue: period) ?? .daily, candleIndex: candleIndex, price: price)
        }
    }

    /// style_json 列的 payload 结构 = 除 id/toolType/anchors/isExtended/panelPosition/reveal_tick 外的
    /// 样式/文本字段束（这些已是独立列，不重复存）。
    ///
    /// codex whole-branch R15（high）：自定义 `init(from:)` 替换合成 Decodable —— finalized 行
    /// 结构化列无法字节级保真未来值（不同于 pending blob 的 lossy 层），故版本容错的正确姿势是
    /// **未知 raw-value 枚举字段回退默认值，绝不 throw**：否则单个未来颜色/线型/label/文本形态值
    /// 会让 `loadRecordBundle` 整条记录 `.dbCorrupted`（连同其它本可正常显示的画线一起读不出来）。
    /// 写路径（`encode(to:)`，仍合成）不变——只加宽读容忍度。
    private struct DrawingStyle: Codable {
        var period: Period; var lineSubType: LineSubType; var lineStyle: LineStyle
        var thickness: Int; var colorToken: DrawingColorToken; var labelMode: LabelMode
        var locked: Bool; var text: String; var fontSize: Int
        var textColorToken: DrawingColorToken; var textForm: TextForm; var tailAnchor: DrawingAnchor?
        init(from d: DrawingObject) {
            period = d.period; lineSubType = d.lineSubType; lineStyle = d.lineStyle
            thickness = d.thickness; colorToken = d.colorToken; labelMode = d.labelMode
            locked = d.locked; text = d.text; fontSize = d.fontSize
            textColorToken = d.textColorToken; textForm = d.textForm; tailAnchor = d.tailAnchor
        }
        static var defaults: DrawingStyle {
            DrawingStyle(from: DrawingObject(toolType: .horizontal, anchors: [], isExtended: false, panelPosition: 0))
        }
        /// 旧行（NULL style_json）行感知兜底：lineSubType 由 is_extended 派生、period 由锚点派生（codex R3-high）。
        static func legacyFallback(isExtended: Bool, period: Period) -> DrawingStyle {
            var s = DrawingStyle.defaults
            s.period = period
            s.lineSubType = isExtended ? .ray : .straight   // spec §11.1/§4.2：旧 isExtended→lineSubType
            return s
        }

        private enum CodingKeys: String, CodingKey {
            case period, lineSubType, lineStyle, thickness, colorToken, labelMode
            case locked, text, fontSize, textColorToken, textForm, tailAnchor
        }

        private static func decodeStyleContainer(_ decoder: Decoder) throws -> KeyedDecodingContainer<CodingKeys> {
            do { return try decoder.container(keyedBy: CodingKeys.self) }
            catch { throw PersistenceErrorMapping.translate(error) }
        }

        init(from decoder: Decoder) throws {
            let c = try Self.decodeStyleContainer(decoder)
            let d = DrawingStyle.defaults
            period = try c.decodeIfPresent(String.self, forKey: .period)
                .flatMap(Period.init(rawValue:)) ?? d.period
            lineSubType = try c.decodeIfPresent(String.self, forKey: .lineSubType)
                .flatMap(LineSubType.init(rawValue:)) ?? d.lineSubType
            lineStyle = try c.decodeIfPresent(String.self, forKey: .lineStyle)
                .flatMap(LineStyle.init(rawValue:)) ?? d.lineStyle
            thickness = try c.decodeIfPresent(Int.self, forKey: .thickness) ?? d.thickness
            colorToken = try c.decodeIfPresent(String.self, forKey: .colorToken)
                .flatMap(DrawingColorToken.init(rawValue:)) ?? d.colorToken
            labelMode = try c.decodeIfPresent(String.self, forKey: .labelMode)
                .flatMap(LabelMode.init(rawValue:)) ?? d.labelMode
            locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? d.locked
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? d.text
            fontSize = try c.decodeIfPresent(Int.self, forKey: .fontSize) ?? d.fontSize
            textColorToken = try c.decodeIfPresent(String.self, forKey: .textColorToken)
                .flatMap(DrawingColorToken.init(rawValue:)) ?? d.textColorToken
            textForm = try c.decodeIfPresent(String.self, forKey: .textForm)
                .flatMap(TextForm.init(rawValue:)) ?? d.textForm
            tailAnchor = try c.decodeIfPresent(LossyAnchor.self, forKey: .tailAnchor)?.toDrawingAnchor()
        }
    }

    // MARK: - JSON helpers（共享给其它 *Impl.swift）

    static func jsonEncode<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let s = String(data: data, encoding: .utf8) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return s
    }

    static func jsonDecode<T: Decodable>(_ string: String, as: T.Type) throws -> T {
        guard let data = string.data(using: .utf8) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
