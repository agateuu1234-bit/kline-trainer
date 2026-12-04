// 画线样式/身份的值类型词汇表（画线工具扩充 P1a）。全部平台无关、host 可测。
import Foundation

public typealias DrawingID = String

public enum LineSubType: String, Codable, Equatable, Sendable, CaseIterable {
    case straight, ray, segment
}

public enum LineStyle: String, Codable, Equatable, Sendable, CaseIterable {
    case solid, dash1, dash2, dash3, dash4
}

public enum DrawingColorToken: String, Codable, Equatable, Sendable, CaseIterable {
    case red, orange, yellow, green, cyan, blue, purple, black, white
}

public enum LabelMode: String, Codable, Equatable, Sendable, CaseIterable {
    case hidden, show, left, right
}

public enum TextForm: String, Codable, Equatable, Sendable, CaseIterable {
    case borderTransparent, borderFilled, plain
}

/// 「下一条要画的线」的默认样式（1a-iii）。
/// 是 DrawingSession 上的单一真相，提交路径 commitPending 原子消费它构造完整 DrawingObject。
/// ⚠️ **本局默认现在会随存档落盘**（D90 起，本类型因此是持久化契约的一部分）：
///    经 `drawing_default_style` 列写进 `pending_training` / `pending_replay`，
///    断点续训 / 续 replay 时读回并种子（`TrainingSessionCoordinator:331,943`）。
///    ⇒ **增删改字段必须走 m01 的 bump 流程**，并顾及 `DrawingDefaultStyleColumn`
///    的逐字段容错解码与 `sanitized(for:)`。
///    （**跨局**的全局默认仍属 P6、尚未实现 —— 与本条是两件事，别混。）
public struct DrawingDefaultStyle: Codable, Equatable, Sendable {
    public var lineSubType: LineSubType = .straight
    public var lineStyle: LineStyle = .solid
    public var thickness: Int = 1                 // 1…5
    public var colorToken: DrawingColorToken = .orange
    public var labelMode: LabelMode = .hidden
    public init() {}
}

public extension DrawingDefaultStyle {
    /// 粗细值域的**唯一**字面量来源。面板与持久化解码器都必须引用它。
    /// ⚠️ 禁止任何地方再写 `1...5`（源码守卫 G5 钉死）。
    static let thicknessRange: ClosedRange<Int> = 1...5

    /// 工具中立解码清洗（D149）：仅把 `thickness` clamp 到 `Self.thicknessRange`，
    /// 原样保留 `lineSubType` 与 `labelMode` 规范值（供持久化解码端跨工具无损往返）。
    func sanitized() -> DrawingDefaultStyle {
        var out = self
        out.thickness = min(max(out.thickness, Self.thicknessRange.lowerBound),
                            Self.thicknessRange.upperBound)
        return out
    }

    /// 仅按 `toolType` 投影跨工具字段（`lineSubType` 与 `labelMode`），**不夹取 `thickness`**。
    /// 专供 `DrawingSession.commitPending` 在进 `base.withStyle(s)` 之前使用：
    /// 既兑现 D149/Q18 跨工具 `.segment → .straight` 投影，又完整保留 `withStyle` 对越域 `thickness` 的 D59 值域闸（codex plan-R4-F1）。
    func projected(for toolType: DrawingToolType) -> DrawingDefaultStyle {
        var out = self
        if !DrawingStyleAvailability.isRenderableSubType(out.lineSubType, toolType: toolType) {
            out.lineSubType = DrawingStyleAvailability.defaultRenderableSubType(for: toolType)
        }
        out.labelMode = DrawingStyleAvailability.normalizedLabelMode(
            current: out.labelMode, lineSubType: out.lineSubType, toolType: toolType)
        return out
    }

    /// 把默认样式按具体 `toolType` 投影成该工具下一定合法的值：
    ///   - `thickness`   → 复用 `sanitized()`（`thicknessRange` 唯一字面源）
    ///   - `lineSubType` 与 `labelMode` → 复用 `projected(for:)`
    func sanitized(for toolType: DrawingToolType) -> DrawingDefaultStyle {
        sanitized().projected(for: toolType)
    }
}

/// P3（Q3 / Q5）：文字标注的会话内记忆样式。独立于持久化的 `DrawingDefaultStyle`，仅存内存不落盘。
public struct DrawingTextDefaultStyle: Equatable, Sendable {
    public static let uiFontSizeRange: ClosedRange<Int> = 10...28

    public var fontSize: Int
    public var textColorToken: DrawingColorToken
    public var textForm: TextForm

    public init(
        fontSize: Int = 14,
        textColorToken: DrawingColorToken = .orange,
        textForm: TextForm = .borderTransparent
    ) {
        self.fontSize = fontSize
        self.textColorToken = textColorToken
        self.textForm = textForm
    }
}

/// 文字默认样式变更增量，随 `DrawingUndoEntry` 成对撤销/重做（D187）。
public struct DrawingTextDefaultStyleDelta: Equatable, Sendable {
    public let before: DrawingTextDefaultStyle
    public let after: DrawingTextDefaultStyle

    public init(before: DrawingTextDefaultStyle, after: DrawingTextDefaultStyle) {
        self.before = before
        self.after = after
    }
}
