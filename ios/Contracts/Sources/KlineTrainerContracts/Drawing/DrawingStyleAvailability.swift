// Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift
// 设置面板灰态判据与写入语义矩阵（host 可测，非 View）。已实现工具：水平线 + 趋势线 + 通道线 + 箱体 + 折线（母 spec §3.1）；
// 其余未实现工具的矩阵待对应 P1c/P2 切片接入——表外工具在持久化侧宽松、在 UI/编辑侧 fail-closed。
public enum DrawingStyleAvailability {
    /// 线型子类：水平线 直线✅/射线✅/线段灰。
    public static func horizontalLineSubTypeEnabled(_ sub: LineSubType) -> Bool {
        switch sub {
        case .straight, .ray: return true
        case .segment:        return false
        }
    }

    /// 本构建懂某个工具的哪些**样式语义**。一行 = 一个工具；P1c 后续切片加工具 = **加一行**。
    ///
    /// ⛔⛔ **第一列是「有效性」，不是 UI 灰态判据**（D120 / D148）：它回答的是
    ///    「这个值会不会让线画不出来 ⇒ 该不该**拒收**这条数据」。样式面板的灰态由独立的
    ///    `uiLineSubTypeEnabled` 列回答（箱体/折线将来需「有效性全 ✅ + UI 全灰」）。
    struct ToolStyleRules: Sendable {
        /// 【有效性】该 `lineSubType` 会不会让这条线画不出来 ⇒ 该不该拒收。⛔ 不得接到 UI 灰态（D120）。
        let renderableLineSubType: @Sendable (LineSubType) -> Bool
        /// 【UI 灰态】样式面板上该 `lineSubType` 按钮是否可点（Q14 / D148）。
        let uiLineSubTypeEnabled: @Sendable (LineSubType) -> Bool
        /// 【UI + 归一化】该 `labelMode` 在此 `lineSubType` 下可不可用；不可用由 `normalizedLabelMode` 回落 `.hidden`。
        let labelModeEnabled: @Sendable (LabelMode, LineSubType) -> Bool
        /// 【D167 默认投影线型】全局默认样式在该工具下不可渲染时的安全回落线型（`.golden`/`.wave` -> `.segment`）。
        let defaultLineSubType: LineSubType
    }

    /// 本构建**写得出样式矩阵**的工具表 —— 这些语义的**唯一登记处**。
    static let styleRules: [DrawingToolType: ToolStyleRules] = [
        .horizontal: ToolStyleRules(
            renderableLineSubType: horizontalLineSubTypeEnabled,
            uiLineSubTypeEnabled: horizontalLineSubTypeEnabled,
            labelModeEnabled: horizontalLabelModeEnabled,
            defaultLineSubType: .straight
        ),
        .trend: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in true },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
        .channel: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in true },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
        .rect: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
        .polyline: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
        .golden: ToolStyleRules(
            renderableLineSubType: ratioLineSubTypeEnabled,
            uiLineSubTypeEnabled: ratioLineSubTypeEnabled,
            labelModeEnabled: ratioLabelModeEnabled,
            defaultLineSubType: .segment
        ),
        .wave: ToolStyleRules(
            renderableLineSubType: ratioLineSubTypeEnabled,
            uiLineSubTypeEnabled: ratioLineSubTypeEnabled,
            labelModeEnabled: ratioLabelModeEnabled,
            defaultLineSubType: .segment
        ),
        .cycle: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: verticalTimeLabelModeEnabled,
            defaultLineSubType: .straight
        ),
        .fib: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: verticalTimeLabelModeEnabled,
            defaultLineSubType: .straight
        ),
        .timeRuler: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
        .text: ToolStyleRules(
            renderableLineSubType: { _ in true },
            uiLineSubTypeEnabled: { _ in false },
            labelModeEnabled: { _, _ in false },
            defaultLineSubType: .straight
        ),
    ]

    /// 按工具查当前全局默认 `.lineSubType` 不可渲染时的安全回落目标（D167）。
    /// 未登记工具保持 `.straight` 不变。
    public static func defaultRenderableSubType(for toolType: DrawingToolType) -> LineSubType {
        styleRules[toolType]?.defaultLineSubType ?? .straight
    }

    nonisolated private static let ratioLineSubTypeEnabled: @Sendable (LineSubType) -> Bool = { subType in
        subType == .ray || subType == .segment
    }

    nonisolated private static let ratioLabelModeEnabled: @Sendable (LabelMode, LineSubType) -> Bool = { mode, subType in
        guard ratioLineSubTypeEnabled(subType) else { return false }
        return mode == .hidden || mode == .left || mode == .right
    }

    nonisolated private static let verticalTimeLabelModeEnabled: @Sendable (LabelMode, LineSubType) -> Bool = { mode, _ in
        mode == .hidden || mode == .show
    }

    /// D59/D67 共享单点：该 `toolType` 下 `lineSubType` 是否**恒可渲染**（与 viewport 无关）。
    /// append 家族的引擎门、`DrawingObject.withStyle` 的可用性闸与 `sanitized(for:)` 共用它（UI 灰态禁止调用，D120）。
    /// ⚠️ 横规则**只对水平工具成立**：对非水平工具（如 `.trend` / `.channel` / `.rect` / `.polyline`）无条件套它，
    /// 会把合法的 `.segment` 在共享写入边界静默拒掉。
    public static func isRenderableSubType(_ sub: LineSubType, toolType: DrawingToolType) -> Bool {
        guard let rules = styleRules[toolType] else { return true }   // 表里没有 → 放行
        return rules.renderableLineSubType(sub)
    }

    /// D148 / Q14：样式面板「线型」组是否可点（表外未实现工具 fail-closed 为 `false`）。
    public static func uiLineSubTypeEnabled(_ sub: LineSubType, toolType: DrawingToolType) -> Bool {
        guard let rules = styleRules[toolType] else { return false }
        return rules.uiLineSubTypeEnabled(sub)
    }

    /// D148 / Q14：样式面板「标注」组选项是否可点（表外工具 fail-closed 为 `false`；`.trend` 全灰）。
    public static func uiLabelModeEnabled(_ mode: LabelMode, lineSubType: LineSubType,
                                          toolType: DrawingToolType) -> Bool {
        guard let rules = styleRules[toolType] else { return false }
        return rules.labelModeEnabled(mode, lineSubType)
    }

    /// D148 / Q18：该工具是否至少支持一个线型下的任意非 `.hidden` 标注。
    /// 当为 `false`（如 `.trend`）时，样式面板切线型不得篡改 `defaultStyle.labelMode` 规范值。
    public static func hasAnyEnabledLabelMode(for toolType: DrawingToolType) -> Bool {
        guard let rules = styleRules[toolType] else { return false }
        return LineSubType.allCases.contains { sub in
            LabelMode.allCases.contains { mode in
                mode != .hidden && rules.labelModeEnabled(mode, sub)
            }
        }
    }

    /// 本构建**写得出样式矩阵**的工具集（与 `DrawingToolType.implemented` 一致，当前为 `[.horizontal, .trend, .channel, .rect, .polyline]`）。
    static var toolsWithStyleMatrix: Set<DrawingToolType> { Set(styleRules.keys) }

    /// 该工具的样式语义是否被本构建理解 → **能否编辑**（codex plan-R11-F1）。
    public static func isEditableToolType(_ t: DrawingToolType) -> Bool {
        DrawingToolType.implemented.contains(t) && toolsWithStyleMatrix.contains(t)
    }

    /// D59 共享单点（tool-aware 版）：写入边界用的 `labelMode` 归一化。
    /// 未在 `styleRules` 登记的未来/表外工具（如 `.golden`）原样返回；已登记工具按各自矩阵归一化
    /// （`.trend`/`.channel`/`.rect`/`.polyline` 无标注 → 归 `.hidden`，`.horizontal` 依 `horizontalLabelModeEnabled` 归一化）。
    public static func normalizedLabelMode(current: LabelMode, lineSubType: LineSubType,
                                           toolType: DrawingToolType) -> LabelMode {
        guard let rules = styleRules[toolType] else { return current }
        return rules.labelModeEnabled(current, lineSubType) ? current : .hidden
    }

    /// 标注：水平线 隐藏/左/右可选、显示恒灰；选射线时『左』再灰（母 spec §3.1）。
    public static func horizontalLabelModeEnabled(_ mode: LabelMode, lineSubType: LineSubType) -> Bool {
        switch mode {
        case .show:   return false
        case .hidden, .right: return true
        case .left:   return lineSubType != .ray
        }
    }

    /// 依赖字段规整：切线型子类后，若旧 labelMode 在新子类下不可用（如直线选『左』后切射线），
    /// 回落 .hidden；否则原样。**复用 horizontalLabelModeEnabled，规则单一真相不重复。**
    /// 设置卡片切线型时调它 → 矛盾组合（灰项却被当默认提交）从结构上进不来（codex plan-R1-medium）。
    public static func normalizedLabelMode(current: LabelMode, lineSubType: LineSubType) -> LabelMode {
        horizontalLabelModeEnabled(current, lineSubType: lineSubType) ? current : .hidden
    }
}
