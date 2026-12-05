// DrawingDefaultStyleSanitizeTests.swift
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("DrawingDefaultStyle.sanitized")
struct DrawingDefaultStyleSanitizeTests {

    /// T6：磁盘上躺着 .segment → 必须回落，否则 commitPending 的 withStyle 恒返回 nil、用户一条线都画不出来
    @Test func horizontal_segment_falls_back_to_straight() {
        var s = DrawingDefaultStyle(); s.lineSubType = .segment
        #expect(s.sanitized(for: .horizontal).lineSubType == .straight)
    }

    /// T7：越域粗细夹回值域两端
    @Test func thickness_is_clamped_to_range() {
        var hi = DrawingDefaultStyle(); hi.thickness = 99
        var lo = DrawingDefaultStyle(); lo.thickness = 0
        #expect(hi.sanitized(for: .horizontal).thickness == DrawingDefaultStyle.thicknessRange.upperBound)
        #expect(lo.sanitized(for: .horizontal).thickness == DrawingDefaultStyle.thicknessRange.lowerBound)
    }

    /// T7b：(ray, .left) 是水平线下的非法组合 → 归一化到 .hidden
    @Test func horizontal_ray_with_left_label_is_normalized() {
        var s = DrawingDefaultStyle(); s.lineSubType = .ray; s.labelMode = .left
        #expect(s.sanitized(for: .horizontal).labelMode == .hidden)
    }

    /// T15b（不变量锁）：非水平工具**不得**被套上水平线规则。
    /// 本片调用点恒 .horizontal，故只能单元级构造 —— 但 P1c 一旦加工具，这条就是生产路径。
    ///
    /// ⚠️ **必须拆成两档，不能只取一组值**（修复轮1，根因=计划前几轮评审改出的缺陷）：
    ///    `horizontalLabelModeEnabled(.left, lineSubType:)` 的判据是 `lineSubType != .ray`，
    ///    `horizontalLineSubTypeEnabled` 里**只有 `.segment → false`**（`DrawingStyleAvailability.swift`）。
    ///    这条不变量有两种正交的绕过，单一取值只抓得住一种：
    ///      · `.ray` + `.left` 的 **labelMode**：2 参重载给 `.hidden`、3 参 tool-aware 给 `.left` —— 只有它抓得住 M15b；
    ///      · `.segment` + `.left` 的 **lineSubType**：2 参重载给 `.straight`、3 参 tool-aware 给 `.segment` —— 只有它抓得住 M15d；
    ///      · 反过来（`.segment` 的 labelMode / `.ray` 的 lineSubType）两种实现**返回同一个值**，零判别力
    ///        （这正是原来单一测试 `non_horizontal_tool_keeps_its_label_and_subtype` 用 `.segment` 时，
    ///        M15b 变异全程零判别力的根因，已实测确认）。
    @Test func non_horizontal_tool_keeps_its_label() {
        var s = DrawingDefaultStyle(); s.lineSubType = .ray; s.labelMode = .left
        let out = s.sanitized(for: .ray)
        #expect(out.labelMode == .left)          // 未注册工具：横规则不得外溢
        #expect(out.lineSubType == .ray)
    }

    /// T15b 的第二档：未注册工具 `.ray` 保留 `.segment` 与 `.left`；`.trend`/`.channel`/`.rect`/`.polyline`/`.timeRuler`/`.text` 归一到 `.hidden`；`.cycle`/`.fib` 保留 `.show` 并将 `.left`/`.right` 归一为 `.hidden`。
    @Test func non_horizontal_tool_keeps_its_subtype() {
        var s = DrawingDefaultStyle(); s.lineSubType = .segment; s.labelMode = .left
        let outUnregistered = s.sanitized(for: .ray)
        #expect(outUnregistered.lineSubType == .segment)
        #expect(outUnregistered.labelMode == .left)

        for tool in [DrawingToolType.trend, .channel, .rect, .polyline, .timeRuler, .cycle, .fib, .text] {
            let out = s.sanitized(for: tool)
            #expect(out.lineSubType == .segment)
            #expect(out.labelMode == .hidden)
        }
        var showStyle = DrawingDefaultStyle(); showStyle.lineSubType = .segment; showStyle.labelMode = .show
        for tool in [DrawingToolType.cycle, .fib] {
            let out = showStyle.sanitized(for: tool)
            #expect(out.lineSubType == .segment)
            #expect(out.labelMode == .show)
        }
    }

    /// D149：无参工具中立 sanitized() 只夹紧 thickness，原样保留 .segment 与 .right/.left
    @Test func neutral_sanitized_preserves_subtype_and_label() {
        var s = DrawingDefaultStyle()
        s.lineSubType = .segment; s.lineStyle = .dash1; s.thickness = 99
        s.colorToken = .cyan; s.labelMode = .right
        let out = s.sanitized()
        #expect(out.lineSubType == .segment)
        #expect(out.labelMode == .right)
        #expect(out.thickness == DrawingDefaultStyle.thicknessRange.upperBound)
        #expect(out.lineStyle == .dash1)
        #expect(out.colorToken == .cyan)
    }

    /// 正向档：健康值原样穿过（防「全是拒了的套件」掩盖恒回落的实现）
    @Test func healthy_style_passes_through_unchanged() {
        var s = DrawingDefaultStyle()
        s.lineSubType = .ray; s.lineStyle = .dash2; s.thickness = 3
        s.colorToken = .purple; s.labelMode = .right
        #expect(s.sanitized(for: .horizontal) == s)
    }

    /// D167 / Q18 双半测试：
    /// Half 1: 不支持 `.straight` 的工具（`.golden`/`.wave`）从规范默认态或 `.straight` 投影时回落 `.segment`，并归一化 `.show` -> `.hidden`、保留 `.left`/`.right`；
    /// Half 2: 跨工具 `defaultStyle` 规范值保留无损（`.straight` / `.show` 不被污染，JSON 往返及其他工具 `.horizontal`/`.trend` 各自按规则投影）。
    @Test func projected_goldenAndWaveFallbackAndLosslessRoundtrip() throws {
        var canonical = DrawingDefaultStyle()
        canonical.lineSubType = .straight
        canonical.labelMode = .show

        for tool in [DrawingToolType.golden, .wave] {
            let p1 = canonical.projected(for: tool)
            #expect(p1.lineSubType == .segment)
            #expect(p1.labelMode == .hidden)

            var withRight = DrawingDefaultStyle()
            withRight.lineSubType = .straight
            withRight.labelMode = .right
            let p2 = withRight.projected(for: tool)
            #expect(p2.lineSubType == .segment)
            #expect(p2.labelMode == .right)
        }

        // Half 2: canonical 本体零污染，经 JSONEncoder/JSONDecoder 往返后 .straight/.show 原样保留，切回 .horizontal/.trend 无损
        #expect(canonical.lineSubType == .straight)
        #expect(canonical.labelMode == .show)
        let data = try JSONEncoder().encode(canonical)
        let decoded = try JSONDecoder().decode(DrawingDefaultStyle.self, from: data)
        #expect(decoded.lineSubType == .straight)
        #expect(decoded.labelMode == .show)
        #expect(decoded.projected(for: .horizontal).lineSubType == .straight)
        #expect(decoded.projected(for: .horizontal).labelMode == .hidden)
        #expect(decoded.projected(for: .trend).lineSubType == .straight)
    }
}
