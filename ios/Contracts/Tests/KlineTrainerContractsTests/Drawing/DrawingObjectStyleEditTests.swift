// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift
// Spec: 2026-07-23-drawing-tools-P1b-1b-i-select-edit-delete-design.md D59（四条语义单点）+ D58 引擎支。
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("D59 withStyle：四条语义的唯一出处")
struct DrawingObjectStyleEditTests {

    private func style(_ sub: LineSubType = .straight, _ ls: LineStyle = .solid, _ th: Int = 1,
                       _ c: DrawingColorToken = .orange, _ lm: LabelMode = .hidden) -> DrawingDefaultStyle {
        var s = DrawingDefaultStyle()
        s.lineSubType = sub; s.lineStyle = ls; s.thickness = th; s.colorToken = c; s.labelMode = lm
        return s
    }

    @Test("派生①：isExtended 恒 ==(lineSubType == .ray)")
    func derivesIsExtendedFromSubType() throws {
        let base = makeStyledHLine(id: "a", lineSubType: .straight)
        let ray = try #require(base.withStyle(style(.ray)))
        #expect(ray.isExtended == true)
        let back = try #require(ray.withStyle(style(.straight)))
        #expect(back.isExtended == false)
    }

    @Test("派生②条件派生：字色本来跟线色相同 → 跟随；已是独立字色 → 保留")
    func textColorTokenConditionalDerivation() throws {
        // 跟随：old.textColorToken == old.colorToken
        let follow = makeStyledHLine(id: "a", colorToken: .orange, textColorToken: .orange)
        let f = try #require(follow.withStyle(style(.straight, .solid, 1, .green)))
        #expect(f.textColorToken == .green)
        // 保留：old.textColorToken(.blue) != old.colorToken(.orange)（known 独立字色）
        let independent = makeStyledHLine(id: "b", colorToken: .orange, textColorToken: .blue)
        let g = try #require(independent.withStyle(style(.straight, .solid, 1, .green)))
        #expect(g.textColorToken == .blue)
        #expect(g.colorToken == .green)
    }

    @Test("归一化：(ray, .left) 不可表达 → labelMode 落 .hidden；(ray, .right) 原样")
    func normalizesLabelMode() throws {
        let base = makeStyledHLine(id: "a")
        let r = try #require(base.withStyle(style(.ray, .solid, 1, .orange, .left)))
        #expect(r.labelMode == .hidden)
        let r2 = try #require(base.withStyle(style(.ray, .solid, 1, .orange, .right)))
        #expect(r2.labelMode == .right)
    }

    @Test("可用性：水平线 .segment 恒不可渲染 → nil（合法子类型放行做反向对照）")
    func rejectsUnrenderableSubTypeForHorizontal() throws {
        let h = makeStyledHLine(id: "a")
        #expect(h.withStyle(style(.segment)) == nil)
        #expect(h.withStyle(style(.straight)) != nil)
        #expect(h.withStyle(style(.ray)) != nil)
    }

    @Test("工具门（codex plan-R11-F1）：本构建未实现的**已知**工具 → 整条不可编辑（改写保守）")
    func rejectsEditingUnimplementedKnownToolTypes() throws {
        // `.ray` 是**已知**未实现 legacy 枚举 case → 高版本或历史数据解码后 D61 的 raw-aware 门看不见它；
        // 不设工具门的话，本构建会不可逆地改写它。
        let unimplemented = DrawingObject(id: "r", toolType: .ray,
                                          anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                          isExtended: false, panelPosition: 0, period: .daily)
        #expect(unimplemented.withStyle(style(.straight)) != nil)
        #expect(unimplemented.withStyle(style(.segment)) != nil)
        typealias A = DrawingStyleAvailability
        #expect(A.isEditableToolType(.ray) == false)
        for tool: DrawingToolType in [.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler, .text] {
            #expect(A.isEditableToolType(tool) == true)
        }
        for t: DrawingToolType in [.ray, .time] {
            #expect(A.isEditableToolType(t) == false, "\(t) 本构建没有样式矩阵，不得可编辑")
        }
        #expect(DrawingToolType.implemented == A.toolsWithStyleMatrix,
                "有工具能画却没有样式矩阵（或反之）：implemented=\(DrawingToolType.implemented) matrix=\(A.toolsWithStyleMatrix)")
    }

    @Test("值域闸（codex plan-R4-F1）：越域 thickness 写不进来，但对象已有的越域值可原样带回")
    func thicknessDomainGateIsConditional() throws {
        let d = makeStyledHLine(id: "a", thickness: 2)
        // 合法域内：放行
        #expect(d.withStyle(style(.straight, .solid, 5))?.thickness == 5)
        #expect(d.withStyle(style(.straight, .solid, 1))?.thickness == 1)
        // 越域**新值**：拒（0 / 负 / 极大）——直接调用者塞不进坏数据
        #expect(d.withStyle(style(.straight, .solid, 0)) == nil)
        #expect(d.withStyle(style(.straight, .solid, -3)) == nil)
        #expect(d.withStyle(style(.straight, .solid, 999_999)) == nil)
        // 反向对照（防过度拒绝）：一条**已经**带越域值的线（模拟高版本 thickness=8 解码进来），
        // 只改颜色、thickness 原样带回 → **必须放行**，且 thickness 逐字保留
        let future = makeStyledHLine(id: "f", thickness: 8)
        let edited = try #require(future.withStyle(style(.straight, .solid, 8, .green)))
        #expect(edited.thickness == 8)
        #expect(edited.colorToken == .green)
        // 但对同一条线写入**另一个**越域值 → 仍拒（不是"这条线从此免检"）
        #expect(future.withStyle(style(.straight, .solid, 9)) == nil)
    }

    @Test("归一化 tool-aware 的**行为**（Opus-F1）：未注册工具经 withStyle 后 labelMode 不被横线规则改写；.trend/.channel/.rect/.polyline/.text 按自身矩阵归 .hidden")
    func withStylePreservesNonHorizontalLabelMode() throws {
        // 未注册工具（.ray）：不适用已注册规则，原样保留 .left/.show
        let unimplemented = DrawingObject(id: "r", toolType: .ray,
                                          anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                          isExtended: false, panelPosition: 0, period: .daily)
        #expect(unimplemented.withStyle(style(.ray, .solid, 1, .orange, .left))?.labelMode == .left)
        #expect(unimplemented.withStyle(style(.straight, .solid, 1, .orange, .show))?.labelMode == .show)
        // `.trend` / `.channel` / `.rect` / `.polyline` / `.text`（无行内价格标注工具）：经 withStyle 按矩阵归一到 `.hidden`，同时 `.segment` 保留
        for tool in [DrawingToolType.trend, .channel, .rect, .polyline, .text] {
            let obj = DrawingObject(id: tool.rawValue, toolType: tool,
                                    anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                    isExtended: false, panelPosition: 0, period: .daily)
            #expect(obj.withStyle(style(.segment, .solid, 1, .orange, .left))?.labelMode == .hidden)
            #expect(obj.withStyle(style(.segment, .solid, 1, .orange, .left))?.lineSubType == .segment)
        }
        let h = makeStyledHLine(id: "h")
        #expect(h.withStyle(style(.ray, .solid, 1, .orange, .left))?.labelMode == .hidden)   // 对照：横线仍归一
    }

    @Test("归一化 tool-aware（codex plan-R2-F2）：按各自工具矩阵查表")
    func labelModeNormalizationIsToolAware() throws {
        typealias A = DrawingStyleAvailability
        #expect(A.normalizedLabelMode(current: .left, lineSubType: .ray, toolType: .horizontal) == .hidden)
        #expect(A.normalizedLabelMode(current: .right, lineSubType: .ray, toolType: .horizontal) == .right)
        #expect(A.normalizedLabelMode(current: .show, lineSubType: .straight, toolType: .horizontal) == .hidden)
        for tool in [DrawingToolType.trend, .channel, .rect, .polyline, .text] {
            #expect(A.normalizedLabelMode(current: .left, lineSubType: .ray, toolType: tool) == .hidden)
            #expect(A.normalizedLabelMode(current: .right, lineSubType: .segment, toolType: tool) == .hidden)
        }
        #expect(A.normalizedLabelMode(current: .left, lineSubType: .ray, toolType: .ray) == .left)
        #expect(A.normalizedLabelMode(current: .show, lineSubType: .straight, toolType: .ray) == .show)
        for tool in [DrawingToolType.cycle, .fib] {
            #expect(A.normalizedLabelMode(current: .show, lineSubType: .straight, toolType: tool) == .show)
            #expect(A.normalizedLabelMode(current: .left, lineSubType: .straight, toolType: tool) == .hidden)
            #expect(A.normalizedLabelMode(current: .right, lineSubType: .straight, toolType: tool) == .hidden)
        }
        #expect(A.normalizedLabelMode(current: .show, lineSubType: .straight, toolType: .timeRuler) == .hidden)
        let h = makeStyledHLine(id: "h")
        #expect(h.withStyle(style(.ray, .solid, 1, .orange, .left))?.labelMode == .hidden)
        #expect(h.withStyle(style(.straight, .solid, 1, .orange, .show))?.labelMode == .hidden)
    }

    @Test("只动 5 样式字段 + 两个派生：其余字段逐字段原样拷贝")
    func copiesEveryOtherFieldVerbatim() throws {
        // fix round 1（Important 1+2 / Minor 3）：lineSubType 与 old 不同 + panelPosition/period/textForm/
        // tailAnchor 全传非默认值，否则这几处「原样拷贝」断言对任何实现（包括丢字段的坏实现）都恒真。
        let old = makeStyledHLine(id: "a", lineSubType: .straight, thickness: 2, locked: true,
                                  text: "hello", fontSize: 21,
                                  textForm: .borderFilled,
                                  tailAnchor: DrawingAnchor(period: .weekly, candleIndex: 9, price: 42),
                                  panelPosition: 2, period: .weekly)
        let new = try #require(old.withStyle(style(.ray, .dash1, 4, .green, .right)))
        #expect(new.id == old.id)
        #expect(new.toolType == old.toolType)
        #expect(new.anchors == old.anchors)
        #expect(new.period == old.period)
        #expect(new.panelPosition == old.panelPosition)
        #expect(new.revealTick == old.revealTick)
        #expect(new.locked == old.locked)                    // withStyle 不碰 locked（改不改得动由引擎门决定）
        #expect(new.text == old.text)
        #expect(new.fontSize == old.fontSize)
        #expect(new.textForm == old.textForm)
        #expect(new.tailAnchor == old.tailAnchor)
        // 5 样式字段确实换了
        #expect(new.lineSubType == .ray)
        #expect(new.lineStyle == .dash1)
        #expect(new.thickness == 4)
        #expect(new.colorToken == .green)
        #expect(new.labelMode == .right)
    }

    // ⚠️ N5 源码守卫（四条语义单点）**不在本 Task**，在 Task 2（codex plan-R1-F2）：
    //    本 Task 结束时 `DrawingSession.commitPending` 里那份 `isExtended: s.lineSubType == .ray` 还在
    //    （它到 Task 2 才被 withStyle 取代）→ 守卫此刻必红，破坏「每 task 各自绿再 commit」的节奏。
    //    守卫必须跟着「最后一份重复语义被消灭」的那个 Task 落地。
    //    （已于 Task 2 落地，即下方这条守卫。）

    @Test("N5 源码守卫：D59 四条语义单点 + 写入边界不得直接套横规则")
    func fourSemanticsSingleSource() throws {
        let contracts = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()   // ios/Contracts
        // 扫**全部 target**（codex plan-R8-F1）：本包有 KlineTrainerContracts / KlineTrainerPersistence 两个，
        // 只扫前者会漏掉跨 target 的第二份语义。实测后者不含这四条语义的任何表达式，故计数不变。
        let root = contracts.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)                                  // 先证明真的扫到文件（防路径写错→恒过）
        /// **复用 Task 2 建的共享扫描器**（codex plan-R13-F3）：逐行 substring 会漏掉
        /// `lineSubType ==\n.ray` / `textColorToken ==\n colorToken` 这种普通换行写法 →
        /// 第二份实现可以静默存在而守卫仍绿。squeeze 后匹配与排版无关，且注释/字符串已被剥掉。
        /// 返回 `[(文件名, 出现次数)]`，只列出现过的文件。
        func hits(_ needle: String, excluding excluded: Set<String> = []) throws -> [(file: String, count: Int)] {
            try files.filter { !excluded.contains($0.lastPathComponent) }.compactMap { f in
                let s = try squeezedText(String(contentsOf: f, encoding: .utf8))
                let n = s.components(separatedBy: squeeze(needle)).count - 1
                return n > 0 ? (f.lastPathComponent, n) : nil
            }
        }
        func total(_ needle: String, excluding excluded: Set<String> = []) throws -> Int {
            try hits(needle, excluding: excluded).map(\.count).reduce(0, +)
        }
        // ⚠️ `DrawingToolManager.swift` 是 1a-iv 交接①记录在案的**死代码**（spec §1.2 明令本期不动、
        //    §8 #5 列为已知限制），它里面那份 `isExtended: lineSubType == .ray` 不参与任何活路径 →
        //    从计数中排除，并在此写明理由（不排除的话本守卫会因「不许改的代码」永远红）。
        let dead: Set<String> = ["DrawingToolManager.swift"]
        // 派生①②：活代码里各恰好一处，且都在 withStyle 所在文件
        let ray = try hits("lineSubType == .ray", excluding: dead)
        #expect(try total("lineSubType == .ray", excluding: dead) == 1, "派生① 不止一处：\(ray)")
        #expect(ray.allSatisfy { $0.file == "DrawingObjectStyleEdit.swift" })
        let txt = try hits("textColorToken == colorToken", excluding: dead)
        #expect(try total("textColorToken == colorToken", excluding: dead) == 1, "派生② 不止一处：\(txt)")
        #expect(txt.allSatisfy { $0.file == "DrawingObjectStyleEdit.swift" })
        // 归一化 / 可用性：**规则实现**单点（横线规则体只有一份，且都在 DrawingStyleAvailability.swift），
        // 调用点允许多处（面板灰态/即时规整是同一份规则的消费者，非第二份规则——SD-2b）。
        #expect(try total("func horizontalLabelModeEnabled(") == 1)          // 横线 labelMode 规则体
        #expect(try hits("func horizontalLabelModeEnabled(").allSatisfy { $0.file == "DrawingStyleAvailability.swift" })
        #expect(try total("func horizontalLineSubTypeEnabled(") == 1)        // 横线 subType 规则体
        #expect(try hits("func horizontalLineSubTypeEnabled(").allSatisfy { $0.file == "DrawingStyleAvailability.swift" })
        // 归一化的两个重载（横线版 + tool-aware 版）都只许住在 DrawingStyleAvailability.swift
        #expect(try total("func normalizedLabelMode(") == 2)
        #expect(try hits("func normalizedLabelMode(").allSatisfy { $0.file == "DrawingStyleAvailability.swift" })
        // 写入边界确实归一化了，且**走 tool-aware 那个重载**（codex plan-R2-F2：无条件套横规则会改写 .trend 的 labelMode）
        #expect(try hits("normalizedLabelMode(current:").contains { $0.file == "DrawingObjectStyleEdit.swift" })
        // ⚠️ 锚点必须取**整段调用形状**（Opus-F1）：只锚 `toolType: toolType` 是**恒真**的——
        //    `withStyle` 里 `DrawingObject(id: id, toolType: toolType, anchors: anchors, …)` 这行构造器
        //    自己就满足它，与调哪个重载无关 → 换回两参横线版也不会红。
        #expect(try hits("lineSubType: s.lineSubType, toolType: toolType")
                    .contains { $0.file == "DrawingObjectStyleEdit.swift" },
                "withStyle 必须调 tool-aware 的三参重载（两参横线版会把 .trend 的 labelMode 按横线规则改写）")
        // **核心**（PR-1 over-reject 真 bug 的根因形状）：两个写入边界**不得直接套横规则**，
        // 必须经共享单点 `isRenderableSubType(_:toolType:)`——横规则只对水平工具成立，直接套会对
        // 非水平工具（P1c 的 .trend 线段）静默拒掉合法数据。
        let rawHorizontalRule = try hits("horizontalLineSubTypeEnabled(")
        #expect(!rawHorizontalRule.contains { $0.file == "TrainingEngine.swift" },
                "append 家族必须走 isRenderableSubType 共享单点：\(rawHorizontalRule)")
        #expect(!rawHorizontalRule.contains { $0.file == "DrawingObjectStyleEdit.swift" },
                "withStyle 必须走 isRenderableSubType 共享单点：\(rawHorizontalRule)")
        // labelMode 侧同理（codex plan-R2-F2）：写入边界不得直接套横线 labelMode 规则
        let rawLabelRule = try hits("horizontalLabelModeEnabled(")
        #expect(!rawLabelRule.contains { $0.file == "DrawingObjectStyleEdit.swift" },
                "withStyle 必须走 tool-aware 归一化，不得直接套横线 labelMode 规则：\(rawLabelRule)")
        let shared = try hits("isRenderableSubType(")
        #expect(shared.contains { $0.file == "TrainingEngine.swift" })
        #expect(shared.contains { $0.file == "DrawingObjectStyleEdit.swift" })
    }
}
