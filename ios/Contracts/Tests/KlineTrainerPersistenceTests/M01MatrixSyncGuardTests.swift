import XCTest

/// G8：m01 矩阵三行必须与本 PR 同步。
/// 为什么需要它：本片 spec 自己点名的「矩阵停在 0003、代码已到 0009」正是「要求同步但无人强制」的产物。
///
/// ⚠️ 判据必须**按行首标签取整格比对**，不能对整节做 `contains`（codex P-R7 medium）：
/// 矩阵章节里紧跟着一串「bump 记录」引用块，而 Step 5 会往那里**新加一条写着 `"1.13"`、
/// `0010_v1.13_drawing_default_style`、`1.4` 的记录**。整节 `contains` 会被这条新记录喂饱，
/// 于是「顶层行忘了改」照样绿 —— 那正是本守卫要防的那个失败。
final class M01MatrixSyncGuardTests: XCTestCase {

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func matrixSection() throws -> String {
        let doc = try String(contentsOf: repoRoot()
            .appendingPathComponent("docs/governance/m01-schema-versioning-contract.md"), encoding: .utf8)
        guard let start = doc.range(of: "## CONTRACT_VERSION 矩阵"),
              let end = doc.range(of: "**存储表位 速查**", range: start.upperBound..<doc.endIndex)
        else { XCTFail("m01 矩阵锚点失效，无法定位章节"); return "" }   // 锚点失效必须报错，不得静默返回空
        return String(doc[start.upperBound..<end.lowerBound])
    }

    private func modulesMatrixSection() throws -> String {
        let doc = try String(contentsOf: repoRoot()
            .appendingPathComponent("kline_trainer_modules_v1.4.md"), encoding: .utf8)
        guard let start = doc.range(of: "v1.4 矩阵如下："),
              let end = doc.range(of: "#### Migration Rollback 规则", range: start.upperBound..<doc.endIndex)
        else { XCTFail("modules 矩阵锚点失效，无法定位章节"); return "" }
        return String(doc[start.upperBound..<end.lowerBound])
    }

    private static func normalizedMatrixRows(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            let normalizedKey = key.replacingOccurrences(of: "（v1.4 改版本）", with: "")
            out[normalizedKey] = value
        }
        return out
    }

    /// 解析 markdown 表 → [首列标签: 第二列值]。**只收 `|---|` 分隔行之后的数据行**
    ///（bump 记录是 `>` 引用块，天然被排除）。
    ///
    /// ⚠️ **必须显式跳过表头行**（Task 4 实施者实测暴露、控制者复现确认）：
    ///    只靠「第二列全是 `-`/`:` 就跳过」**只能跳掉分隔行本身**，表头那行
    ///    （`| 维度 | 当前版本 | … |`）会被当成一条数据 ⇒ 解析出 6 行而不是 5 行，
    ///    自检里的防空转计数恒不成立。markdown 的语义就是「分隔行之前是表头」，
    ///    所以判据取「见到分隔行之后才开始收」——而不是把期望计数从 5 改成 6
    ///    （那是把错误固化，且 `rows()` 会继续返回一条根本不是数据的行）。
    static func rows(_ section: String) -> [String: String] {
        var out: [String: String] = [:]
        var seenDivider = false
        for raw in section.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("|"), line.hasSuffix("|") else { continue }
            let cells = line.dropFirst().dropLast()
                .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2, !cells[1].isEmpty else { continue }
            if cells[1].allSatisfy({ $0 == "-" || $0 == ":" }) { seenDivider = true; continue }
            guard seenDivider else { continue }        // 分隔行之前 = 表头，不是数据
            out[cells[0]] = cells[1]
        }
        return out
    }

    func test_m01_matrix_three_rows_are_in_sync() throws {
        let m01Rows = Self.normalizedMatrixRows(Self.rows(try matrixSection()))
        let modulesRows = Self.normalizedMatrixRows(Self.rows(try modulesMatrixSection()))
        let expected: [String: String] = [
            "`CONTRACT_VERSION`（顶层标识）": "`\"1.19\"`",
            "PostgreSQL schema（`schema.sql` migration id）": "`0006_training_sets_relative_file_path`",
            "训练组 SQLite `PRAGMA user_version`": "`3`",
            "app.sqlite GRDB migration": "`0012_v1.19_trainingset_clock`",
            "Swift 模型版本（`M0.3`）": "`1.6`",
            "`P2 journal states` enum": "`v2`",
        ]
        XCTAssertEqual(m01Rows.count, expected.count, "m01 矩阵行数不符，解析可能异常")
        XCTAssertEqual(modulesRows.count, expected.count, "modules 矩阵行数不符，解析可能异常")
        XCTAssertEqual(m01Rows, modulesRows, "m01 与 kline_trainer_modules_v1.4.md 版本矩阵逐行不一致")
        for (dim, val) in expected {
            XCTAssertEqual(m01Rows[dim], val, "m01 维度 \(dim) 未同步")
            XCTAssertEqual(modulesRows[dim], val, "modules 维度 \(dim) 未同步")
        }
    }

    /// 双向自检：**用同一个解析器**跑一份「三行都还是旧值、但 bump 记录里三个新值全都出现过」的样本。
    /// 旧稿的自检只对局部字符串调 `String.contains`，测的是标准库不是判据 —— 恒绿。
    ///
    /// ⚠️ 本样本是**人造**的：顶层那行用本次 bump（`1.13` → `1.14`）作素材，
    ///    而 app.sqlite / Swift 模型版本两行仍沿用上一次 bump 的素材 —— 本次 bump 并未改动它们。
    ///    样本只需满足「数据行是旧值、引用块里出现新值」，不必对应一次真实发生过的 bump。
    func test_parser_is_immune_to_values_that_only_appear_in_bump_notes() {
        let sample = """
        | 维度 | 当前版本 | 变更触发 bump 的条件 |
        |---|---|---|
        | `CONTRACT_VERSION`（顶层标识） | `"1.13"` | … |
        | PostgreSQL schema（`schema.sql` migration id） | `0004_qmt_price_double_and_coverage` | … |
        | 训练组 SQLite `PRAGMA user_version` | `1` | … |
        | app.sqlite GRDB migration | `0003_v1.4_purge_leased` | … |
        | Swift 模型版本（`M0.3`） | `1.3` | … |

        > **bump 记录**：顶层 `CONTRACT_VERSION` `"1.13"` → `"1.14"`；app.sqlite 同步至
        > `0010_v1.13_drawing_default_style`；Swift 模型版本 `1.3` → `1.4`。
        """
        let r = Self.rows(sample)
        XCTAssertEqual(r.count, 5, "样本应解析出 5 行（防空转）")
        XCTAssertNotEqual(r["`CONTRACT_VERSION`（顶层标识）"], "`\"1.14\"`")
        XCTAssertNotEqual(r["app.sqlite GRDB migration"], "`0010_v1.13_drawing_default_style`")
        XCTAssertNotEqual(r["Swift 模型版本（`M0.3`）"], "`1.4`")
    }
}
