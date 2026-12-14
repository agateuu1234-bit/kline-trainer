// Sources/KlineTrainerContracts/UI/DrawingTextStyleParams.swift
#if canImport(UIKit)
import SwiftUI

/// 文字标注专属样式参数控件：字号滑块（10...28pt）、7 彩 + 1 字色（昼夜反色）、三种形式卡片。
/// 遵守 D49/D65：零 `@State` 镜像，禁用态仅降饱和并置 `.disabled(!enabled)`，零解释文案。
struct DrawingTextStyleParams: View {
    let style: DrawingTextDefaultStyle
    let enabled: Bool
    let scheme: AppColorScheme
    var chartSkin: AppChartSkin = .default
    let onChange: (@escaping (inout DrawingTextDefaultStyle) -> Void) -> Void
    var isCompactLandscape: Bool = false

    private static let chromaticColors: [DrawingColorToken] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple]

    private func commit(_ mutate: @escaping (inout DrawingTextDefaultStyle) -> Void) {
        onChange(mutate)
    }

    private var clampedFontSize: Int {
        min(max(style.fontSize, DrawingTextDefaultStyle.uiFontSizeRange.lowerBound),
            DrawingTextDefaultStyle.uiFontSizeRange.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompactLandscape ? 3 : 6) {
            group("字号") { fontSizeRow }
            group("颜色") { colorRow }
            group("形式") { formRow }
        }
        .padding(.horizontal, isCompactLandscape ? 8 : 11)
        .padding(.vertical, isCompactLandscape ? 4 : 7)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .center, spacing: isCompactLandscape ? 6 : 9) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
                .frame(width: isCompactLandscape ? 30 : 34, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private var fontSizeRow: some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { Double(clampedFontSize) },
                    set: { newVal in
                        let clamped = min(max(Int(newVal.rounded()), DrawingTextDefaultStyle.uiFontSizeRange.lowerBound),
                                          DrawingTextDefaultStyle.uiFontSizeRange.upperBound)
                        commit { $0.fontSize = clamped }
                    }
                ),
                in: Double(DrawingTextDefaultStyle.uiFontSizeRange.lowerBound)...Double(DrawingTextDefaultStyle.uiFontSizeRange.upperBound),
                step: 1
            )
            .accessibilityLabel("字号")
            Text("\(clampedFontSize)pt")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    private var colorRow: some View {
        HStack(spacing: isCompactLandscape ? 5 : 6) {
            ForEach(Self.chromaticColors, id: \.self) { token in
                colorSwatch(token, label: colorAccessibilityLabel(token))
            }
            colorSwatch(.black, label: "字色")
        }
    }

    private func colorSwatch(_ token: DrawingColorToken, label: String) -> some View {
        let size: CGFloat = isCompactLandscape ? 20 : 22
        let isSelected = (token == .black)
            ? (style.textColorToken == .black || style.textColorToken == .white)
            : (style.textColorToken == token)
        return Button { commit { $0.textColorToken = token } } label: {
            Circle().fill(swatchColor(token))
                .frame(width: size, height: size)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: isSelected ? 2.5 : 0))
                .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var formRow: some View {
        HStack(spacing: isCompactLandscape ? 5 : 6) {
            ForEach(TextForm.allCases, id: \.self) { form in
                let isSelected = (form == style.textForm)
                Button { commit { $0.textForm = form } } label: {
                    HStack(spacing: 4) {
                        formBadge(form)
                        Text(formTitle(form))
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, isCompactLandscape ? 5 : 6)
                    .frame(height: isCompactLandscape ? 22 : 26)
                    .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.35),
                                lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .accessibilityLabel(formTitle(form))
            }
        }
    }

    private func formBadge(_ form: TextForm) -> some View {
        let accent = swatchColor(style.textColorToken)
        return Text("A")
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(form == .borderFilled ? filledBadgeTextColor() : accent)
            .background(form == .borderFilled ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 3))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(form == .plain ? Color.clear : accent, lineWidth: 1)
            )
    }

    private func filledBadgeTextColor() -> Color {
        let resolved = TextTool.filledForegroundRGBA(token: style.textColorToken, scheme: scheme, skin: chartSkin)
        return Color(red: resolved.red, green: resolved.green, blue: resolved.blue)
    }

    private func formTitle(_ form: TextForm) -> String {
        switch form {
        case .borderTransparent: return "边框透明字"
        case .borderFilled:      return "填充反色字"
        case .plain:             return "无框纯色字"
        }
    }

    private func swatchColor(_ token: DrawingColorToken) -> Color {
        let c = DrawingColorResolver.resolve(token, scheme: scheme, skin: chartSkin)
        return Color(red: c.red, green: c.green, blue: c.blue)
    }

    private func colorAccessibilityLabel(_ c: DrawingColorToken) -> String {
        ["red": "赤", "orange": "橙", "yellow": "黄", "green": "绿", "cyan": "青",
         "blue": "蓝", "purple": "紫", "black": "黑", "white": "白"][c.rawValue] ?? c.rawValue
    }
}
#endif
