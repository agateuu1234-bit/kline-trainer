// 复盘存档列的 canonical 磁盘形状（画线工具扩充 P1a，§11.2/D14）。
// working_drawings/saved_drawings 列存 {"drawings":[…],"hiddenIds":[…]}；解码容错裸 [DrawingObject] 数组。
import Foundation

/// Single-pass byte-range scanner for top-level JSON objects preserving exact raw value bytes.
private struct JSONByteCursor {
    private let bytes: [UInt8]
    private var index = 0

    private var isAtEnd: Bool { index >= bytes.count }

    init(_ data: Data) {
        self.bytes = [UInt8](data)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func isOpenComposite(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[")
    }

    private static func isCloseComposite(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")
    }

    mutating func skipWhitespace() {
        while !isAtEnd, Self.isWhitespace(bytes[index]) {
            index += 1
        }
    }

    mutating func enterObject() -> Bool {
        skipWhitespace()
        guard !isAtEnd, bytes[index] == UInt8(ascii: "{") else { return false }
        index += 1
        return true
    }

    mutating func readNextKeyRange() -> Range<Int>? {
        skipWhitespace()
        guard !isAtEnd, bytes[index] != UInt8(ascii: "}") else { return nil }
        guard bytes[index] == UInt8(ascii: "\"") else { return nil }
        return skipStringContent()
    }

    mutating func consumeColon() -> Bool {
        skipWhitespace()
        guard !isAtEnd, bytes[index] == UInt8(ascii: ":") else { return false }
        index += 1
        return true
    }

    mutating func readColonAndValueRange() -> Range<Int>? {
        guard consumeColon() else { return nil }
        skipWhitespace()
        return trimmedRange(skipValueRange())
    }

    mutating func consumeComma() -> Bool {
        skipWhitespace()
        guard !isAtEnd, bytes[index] == UInt8(ascii: ",") else { return false }
        index += 1
        return true
    }

    func decodeUTF8(_ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self)
    }

    private func trimmedRange(_ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, Self.isWhitespace(bytes[lower]) {
            lower += 1
        }
        while upper > lower, Self.isWhitespace(bytes[upper - 1]) {
            upper -= 1
        }
        return lower..<upper
    }

    private mutating func skipValueRange() -> Range<Int> {
        guard !isAtEnd else { return index..<index }
        let start = index
        switch bytes[index] {
        case UInt8(ascii: "\""):
            _ = skipStringContent()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            skipComposite()
        default:
            skipPrimitive()
        }
        return start..<index
    }

    private mutating func skipStringContent() -> Range<Int> {
        index += 1
        let contentStart = index
        var escaped = false
        while !isAtEnd {
            let byte = bytes[index]
            index += 1
            if escaped {
                escaped = false
                continue
            }
            if byte == UInt8(ascii: "\\") {
                escaped = true
            } else if byte == UInt8(ascii: "\"") {
                return contentStart..<(index - 1)
            }
        }
        return contentStart..<index
    }

    private mutating func skipComposite() {
        var depth = 0
        while !isAtEnd {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                _ = skipStringContent()
                continue
            }
            index += 1
            if Self.isOpenComposite(byte) {
                depth += 1
            } else if Self.isCloseComposite(byte) {
                depth -= 1
            }
            if depth == 0 {
                return
            }
        }
    }

    private mutating func skipPrimitive() {
        while !isAtEnd {
            let byte = bytes[index]
            let isStop = Self.isWhitespace(byte)
                || byte == UInt8(ascii: ",")
                || Self.isCloseComposite(byte)
            if isStop {
                return
            }
            index += 1
        }
    }

    /// Dedicated delimiter walk for duplicate-key detection so malformed primitive tokens before a comma still advance.
    mutating func skipToTopLevelValueEnd() {
        skipWhitespace()
        var depth = 0
        while !isAtEnd {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                _ = skipStringContent()
                continue
            }
            if depth == 0 && (Self.isCloseComposite(byte) || byte == UInt8(ascii: ",")) {
                return
            }
            index += 1
            if Self.isOpenComposite(byte) {
                depth += 1
            } else if Self.isCloseComposite(byte) {
                depth -= 1
            }
        }
    }
}

/// 顶层 JSON 对象按 key 取【原始值字节文本】（去两侧空白、内部字节原样）；非对象/找不到 → nil。
/// 让 wrapper 把 drawings 数组值的原始字节喂给 LossyDrawingArray（保真），不经 JSONSerialization 重序列化（codex plan-R2-high）。
enum JSONObjectScan {
    /// JSON 字符串【内容】（不含首尾引号）语义反转义（codex WB R14 finding 1）——JSON object key 是【语义】
    /// 字符串：`"drawings"` 与转义写法 `"drawings"` 语义相同但原始字节不同，若比对时不反转义，转义过的
    /// canonical key（如损坏恢复/未来客户端重写）会被误判成「找不到」→ 误报 .dbCorrupted / 误判成未来字段。
    /// 仅供【KEY 的语义比较】使用；VALUE 恒保持原始字节不反转义（不影响 encodedColumn 的逐字节保真）。
    /// 借道 Foundation `JSONDecoder` 正确处理 `\uXXXX`（含代理对）/`\n`/`\t`/`\"`/`\\`/`\/`/`\b`/`\f`/`\r`；
    /// 反转义失败（非法转义）→ 回退用原始文本（调用方均在整体 JSONSerialization 校验通过后才会走到这里，
    /// 正常路径不会触发回退，此处仅作防御、不新增 fail-closed 面）。
    static func unescapeKey(_ raw: String) -> String {
        let data = Data("\"\(raw)\"".utf8)
        guard let decoded = try? JSONDecoder().decode(String.self, from: data) else {
            return raw
        }
        return decoded
    }

    static func rawValueBytes(_ data: Data, key: String) -> String? {
        var cursor = JSONByteCursor(data)
        guard cursor.enterObject() else { return nil }
        while let keyRange = cursor.readNextKeyRange() {
            let candidateKey = cursor.decodeUTF8(keyRange)
            guard let valueRange = cursor.readColonAndValueRange() else { return nil }
            if unescapeKey(candidateKey) == key {
                return cursor.decodeUTF8(valueRange)
            }
            guard cursor.consumeComma() else { break }
        }
        return nil
    }

    /// 顶层 JSON 对象【全部 key→原始值字节文本】，按【原出现顺序】返回（codex WB R7 finding 1：wrapper
    /// 保留未知顶层 key）。key/value 均为原始（未反转义）字节文本——与 `rawValueBytes` 的值语义一致，
    /// 保证 `encodedColumn` 拼回时逐字节还原。非对象/找不到 → `[]`（重复 key 的 fail-closed 校验由
    /// `requireNoDuplicateTopLevelKeys` 单独把关，此函数只负责枚举、不做校验）。
    static func allTopLevelPairs(_ data: Data) -> [(key: String, rawValue: String)] {
        var cursor = JSONByteCursor(data)
        guard cursor.enterObject() else { return [] }
        var out: [(key: String, rawValue: String)] = []
        while let keyRange = cursor.readNextKeyRange() {
            let key = cursor.decodeUTF8(keyRange)
            guard let valueRange = cursor.readColonAndValueRange() else { return out }
            out.append((key, cursor.decodeUTF8(valueRange)))
            guard cursor.consumeComma() else { break }
        }
        return out
    }

    /// 顶层对象 key 去重校验（codex R15-medium）：重复的 `drawings`/`hiddenIds` 等顶层 key → `.dbCorrupted`。
    /// （`JSONSerialization` 会静默取最后一个重复 key、而 `rawValueBytes` 取第一个，二者对损坏 blob 会分歧 → fail-closed。）
    static func requireNoDuplicateTopLevelKeys(_ data: Data) throws {
        var cursor = JSONByteCursor(data)
        guard cursor.enterObject() else { return }   // 非对象由 caller 的整体校验拦
        var seen = Set<String>()
        while let keyRange = cursor.readNextKeyRange() {
            // codex WB R14 finding 1：语义反转义后再判重——转义写法与非转义写法语义同名也算重复。
            let key = unescapeKey(cursor.decodeUTF8(keyRange))
            guard seen.insert(key).inserted else { throw AppError.persistence(.dbCorrupted) }
            guard cursor.consumeColon() else { return }
            cursor.skipToTopLevelValueEnd()
            _ = cursor.consumeComma()
        }
    }
}

public struct ReviewArchiveWrapper: Equatable, Sendable {
    /// codex WB R7 finding 1：wrapper 对象顶层【本版本不认识】的 key（未来客户端加的顶层 review-metadata）
    /// →键→原始值字节文本，按【原出现顺序】保留（tuple 数组非 Dictionary，保证序确定——见字段注释）。
    /// `decodeColumn` 捕获、`encodedColumn` 原样拼回；不 fail-closed 拒绝（那会触发 coordinator 的破坏性
    /// 损坏恢复 clearSaved/clearWorking，反而删掉这份要保留的未来数据）。
    public struct UnknownTopLevelEntry: Equatable, Sendable {
        public let key: String
        public let rawValue: String
        public init(key: String, rawValue: String) {
            self.key = key
            self.rawValue = rawValue
        }
    }

    public let lossy: LossyDrawingArray      // 有序 known/unknownRaw（保序 + 保真）
    public let hiddenIds: [DrawingID]
    public let unknownTopLevel: [UnknownTopLevelEntry]   // 未知顶层 key（codex WB R7 finding 1），按序、默认 []

    public var drawings: [DrawingObject] { lossy.drawings }

    public init(lossy: LossyDrawingArray, hiddenIds: [DrawingID], unknownTopLevel: [UnknownTopLevelEntry] = []) {
        self.lossy = lossy
        self.hiddenIds = hiddenIds
        self.unknownTopLevel = unknownTopLevel
    }

    /// 便捷：纯已知条（新写入）。throws（codex whole-branch High fix）：`LossyDrawingArray(drawings:)` 现在 throws。
    public init(
        drawings: [DrawingObject],
        hiddenIds: [DrawingID],
        unknownTopLevel: [UnknownTopLevelEntry] = []
    ) throws {
        self.init(
            lossy: try LossyDrawingArray(drawings: drawings),
            hiddenIds: hiddenIds,
            unknownTopLevel: unknownTopLevel
        )
    }

    public static func decodeColumn(_ json: String) throws -> ReviewArchiveWrapper {
        let data = Data(json.utf8)
        // 裸数组（旧形状）→ 整列就是 drawings；hiddenIds 空；无顶层对象可言，unknownTopLevel 空。
        if JSONTopLevelArray.rawElementStrings(data) != nil {
            return ReviewArchiveWrapper(lossy: try LossyDrawingArray.decode(data), hiddenIds: [])
        }
        // wrapper 对象：**先整体校验良构再切片**（codex R15-medium）——`rawValueBytes` 找到 key 即返、不验
        // 剩余字节，故 valid-prefix + 尾部垃圾/重复 key 会被误当合法后洗白。此处用 `JSONSerialization` 整体解析
        // 做 fail-closed 门（覆盖到 EOF、拒尾部垃圾）+ 顶层重复 key 检测；解析仅验证、**保真提取仍走 rawValueBytes**。
        guard let top = try? JSONSerialization.jsonObject(with: data, options: []),   // 整解成功=覆盖到 EOF、无尾部垃圾
              top is [String: Any] else {
            throw AppError.persistence(.dbCorrupted)
        }
        try JSONObjectScan.requireNoDuplicateTopLevelKeys(data)                        // 顶层 drawings/hiddenIds 重复 key → 损坏
        guard let drawingsRaw = JSONObjectScan.rawValueBytes(data, key: "drawings") else {
            throw AppError.persistence(.dbCorrupted)
        }
        let lossy = try LossyDrawingArray.decode(Data(drawingsRaw.utf8))
        // hiddenIds：缺失(旧 wrapper)→ []；**present 但 malformed（非 [String]）→ .dbCorrupted**（不静默当空，
        // 否则损坏/schema 漂移会覆盖唯一隐藏态副本使已隐藏原训练线重现，codex R10-medium）。
        var hidden: [DrawingID] = []
        if let hraw = JSONObjectScan.rawValueBytes(data, key: "hiddenIds") {   // 存在该键
            guard let decoded = try? JSONDecoder().decode([DrawingID].self, from: Data(hraw.utf8)) else {
                throw AppError.persistence(.dbCorrupted)                        // 存在但非 [String] → 损坏
            }
            hidden = decoded
        }
        // codex WB R7 finding 1：除 drawings/hiddenIds 外的顶层 key → PRESERVE（不解读，原样字节保留）。
        // codex WB R14 finding 1：判断「是不是 drawings/hiddenIds」须用语义反转义后的 key 比较（`$0.key`
        // 本身仍是原始未反转义字节，供下面 `UnknownTopLevelEntry` 逐字节保真回写用，不能改）。
        let unknownTopLevel = JSONObjectScan.allTopLevelPairs(data)
            .filter {
                let unescaped = JSONObjectScan.unescapeKey($0.key)
                return unescaped != "drawings" && unescaped != "hiddenIds"
            }
            .map { UnknownTopLevelEntry(key: $0.key, rawValue: $0.rawValue) }
        return ReviewArchiveWrapper(lossy: lossy, hiddenIds: hidden, unknownTopLevel: unknownTopLevel)
    }

    public func encodedColumn() throws -> String {
        // 直接拼接：drawings 用 lossy 保真字节、hiddenIds 正常编码、未知顶层 key 原样字节追加在后；
        // 不重序列化整体（codex WB R7 finding 1：未知顶层 key 必须逐字节存活，不得被「只认识
        // drawings/hiddenIds」的新对象覆盖抹掉）。
        let drawingsStr = String(decoding: try lossy.encoded(), as: UTF8.self)
        let hiddenStr = String(decoding: try JSONEncoder().encode(hiddenIds), as: UTF8.self)
        var parts = ["\"drawings\":\(drawingsStr)", "\"hiddenIds\":\(hiddenStr)"]
        for entry in unknownTopLevel {
            parts.append("\"\(entry.key)\":\(entry.rawValue)")
        }
        return "{" + parts.joined(separator: ",") + "}"
    }
}
