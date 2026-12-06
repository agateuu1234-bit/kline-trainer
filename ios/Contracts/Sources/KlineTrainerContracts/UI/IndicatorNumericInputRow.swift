import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 统一整数 / 浮点参数直输与 `+/-` 步进微调行。
struct IndicatorNumericInputRow: View {
    private enum ValueMode {
        case integer(value: Int, range: ClosedRange<Int>, step: Int, onChange: (Int) -> Void)
        case decimal(value: Double, range: ClosedRange<Double>, step: Double, places: Int, onChange: (Double) -> Void)
    }

    private let title: String
    private let mode: ValueMode
    private let enabled: Bool

    @State private var text: String
    @State private var clampFlash = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    init(
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int = 1,
        enabled: Bool,
        onChange: @escaping (Int) -> Void
    ) {
        self.title = title
        self.mode = .integer(value: value, range: range, step: max(1, step), onChange: onChange)
        self.enabled = enabled
        _text = State(initialValue: "\(value)")
    }

    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 0.1,
        enabled: Bool,
        onChange: @escaping (Double) -> Void
    ) {
        let places = Self.decimalPlaces(forStep: step)
        self.title = title
        self.mode = .decimal(value: value, range: range, step: max(0.001, step), places: places, onChange: onChange)
        self.enabled = enabled
        _text = State(initialValue: Self.formatDouble(value, decimalPlaces: places))
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(
                    enabled
                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme)
                )
                .lineLimit(1)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                stepButton(systemName: "minus", disabled: !enabled || isAtMinimum) {
                    applyStep(deltaSign: -1)
                }

                numericPillField

                stepButton(systemName: "plus", disabled: !enabled || isAtMaximum) {
                    applyStep(deltaSign: 1)
                }
            }
        }
        .onAppear {
            if !isFocused {
                text = formattedCurrentValue
            }
        }
        .onChange(of: syncSignature) { _, _ in
            if !isFocused {
                text = formattedCurrentValue
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                text = formattedCurrentValue
                selectAllIfPossible()
            } else {
                commitEditedText()
            }
        }
    }

    // MARK: - Pure Parsing & Clamping Helpers

    nonisolated static func parseAndClampInt(_ rawText: String, fallback: Int, range: ClosedRange<Int>) -> Int {
        let clampedFallback = min(max(fallback, range.lowerBound), range.upperBound)
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int(trimmed) else {
            return clampedFallback
        }
        return min(max(parsed, range.lowerBound), range.upperBound)
    }

    nonisolated static func parseLocalizedDouble(_ rawText: String, locale: Locale = .current) -> Double? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        if let number = formatter.number(from: trimmed) {
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        guard !trimmed.contains("x"), !trimmed.contains("X"),
              let ascii = Double(trimmed), ascii.isFinite else {
            return nil
        }
        return ascii
    }

    nonisolated static func parseAndClampDouble(
        _ rawText: String,
        fallback: Double,
        range: ClosedRange<Double>,
        decimalPlaces: Int = 2,
        locale: Locale = .current
    ) -> Double {
        let safeFallback = roundToPlaces(
            min(max(fallback.isFinite ? fallback : range.lowerBound, range.lowerBound), range.upperBound),
            places: decimalPlaces
        )
        guard let parsed = parseLocalizedDouble(rawText, locale: locale), parsed.isFinite else {
            return safeFallback
        }
        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
        let rounded = roundToPlaces(clamped, places: decimalPlaces)
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    nonisolated static func formatDouble(_ value: Double, decimalPlaces: Int, locale: Locale = .current) -> String {
        let safe = (value.isFinite && value != 0) ? value : 0.0
        let places = max(1, decimalPlaces)
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = places
        if let formatted = formatter.string(from: NSNumber(value: safe)) {
            return formatted
        }
        var formatted = String(format: "%.\(places)f", locale: locale, safe)
        let sep = locale.decimalSeparator ?? "."
        while formatted.contains(sep), formatted.hasSuffix("0") {
            let candidate = String(formatted.dropLast())
            if candidate.hasSuffix(sep) { break }
            formatted = candidate
        }
        return formatted
    }

    nonisolated private static func decimalPlaces(forStep step: Double) -> Int {
        if step < 0.01 { return 3 }
        if step < 0.1 { return 2 }
        return 2
    }

    nonisolated private static func roundToPlaces(_ value: Double, places: Int) -> Double {
        let scale = pow(10.0, Double(max(0, places)))
        return (value * scale).rounded() / scale
    }
}

private extension IndicatorNumericInputRow {
    var isIntegerMode: Bool {
        if case .integer = mode { return true }
        return false
    }

    var formattedCurrentValue: String {
        switch mode {
        case .integer(let value, _, _, _):
            return "\(value)"
        case .decimal(let value, _, _, let places, _):
            return Self.formatDouble(value, decimalPlaces: places, locale: locale)
        }
    }

    var syncSignature: String {
        switch mode {
        case .integer(let value, let range, _, _):
            return "i:\(value):\(range.lowerBound):\(range.upperBound)"
        case .decimal(let value, let range, _, let places, _):
            return "d:\(locale.identifier):\(Self.formatDouble(value, decimalPlaces: places, locale: locale)):\(range.lowerBound):\(range.upperBound)"
        }
    }

    var isAtMinimum: Bool {
        switch mode {
        case .integer(let value, let range, _, _):
            return value <= range.lowerBound
        case .decimal(let value, let range, _, _, _):
            return value <= range.lowerBound + 1e-9
        }
    }

    var isAtMaximum: Bool {
        switch mode {
        case .integer(let value, let range, _, _):
            return value >= range.upperBound
        case .decimal(let value, let range, _, _, _):
            return value >= range.upperBound - 1e-9
        }
    }

    var pillBackgroundColor: Color {
        if clampFlash {
            return HomeSurfaceTheme.warningSoftBackground(for: colorScheme)
        }
        if isFocused {
            return HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
        }
        return HomeSurfaceTheme.mutedBackground(for: colorScheme)
    }

    var pillBorderColor: Color {
        if clampFlash {
            return HomeSurfaceTheme.warningColor(for: colorScheme)
        }
        if isFocused {
            return HomeSurfaceTheme.accentColor(for: colorScheme)
        }
        return HomeSurfaceTheme.hairlineStrong(for: colorScheme)
    }

    var numericPillField: some View {
        applyKeyboardModifiers(
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .foregroundStyle(
                    enabled
                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme)
                )
                .focused($isFocused)
                .disabled(!enabled)
                .onSubmit {
                    commitEditedText()
                    isFocused = false
                }
        )
        .padding(.horizontal, 8)
        .frame(minWidth: 56, maxWidth: 72, minHeight: 28)
        .background(pillBackgroundColor, in: Capsule())
        .overlay(Capsule().stroke(pillBorderColor, lineWidth: isFocused ? 1.5 : 1))
        .contentShape(Capsule())
        .onTapGesture {
            if enabled { isFocused = true }
        }
    }

    @ViewBuilder
    func applyKeyboardModifiers<V: View>(_ content: V) -> some View {
        #if canImport(UIKit)
        content
            .keyboardType(isIntegerMode ? .numberPad : .decimalPad)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if isFocused {
                        Spacer()
                        Button("完成") {
                            commitEditedText()
                            isFocused = false
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        #else
        content
        #endif
    }

    func stepButton(systemName: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(
                    disabled
                        ? HomeSurfaceTheme.tertiaryText(for: colorScheme)
                        : HomeSurfaceTheme.primaryText(for: colorScheme)
                )
                .frame(width: 28, height: 28)
                .background(HomeSurfaceTheme.mutedBackground(for: colorScheme), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    func applyStep(deltaSign: Int) {
        guard enabled else { return }
        switch mode {
        case .integer(let value, let range, let step, let onChange):
            let next = min(max(value + deltaSign * step, range.lowerBound), range.upperBound)
            text = "\(next)"
            if next != value { onChange(next) }
        case .decimal(let value, let range, let step, let places, let onChange):
            let rawNext = value + Double(deltaSign) * step
            let clamped = min(max(rawNext, range.lowerBound), range.upperBound)
            let rounded = min(max(Self.roundToPlaces(clamped, places: places), range.lowerBound), range.upperBound)
            text = Self.formatDouble(rounded, decimalPlaces: places, locale: locale)
            if abs(rounded - value) > 1e-9 { onChange(rounded) }
        }
    }

    func commitEditedText() {
        switch mode {
        case .integer(let value, let range, _, let onChange):
            let committed = Self.parseAndClampInt(text, fallback: value, range: range)
            let rawParsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            let wasClamped = rawParsed.map { $0 != committed } ?? false
            text = "\(committed)"
            if committed != value { onChange(committed) }
            if wasClamped { triggerClampFlash() }
        case .decimal(let value, let range, _, let places, let onChange):
            let committed = Self.parseAndClampDouble(text, fallback: value, range: range, decimalPlaces: places, locale: locale)
            let rawParsed = Self.parseLocalizedDouble(text, locale: locale)
            let wasClamped = rawParsed.map { abs($0 - committed) > 1e-6 } ?? false
            text = Self.formatDouble(committed, decimalPlaces: places, locale: locale)
            if abs(committed - value) > 1e-9 { onChange(committed) }
            if wasClamped { triggerClampFlash() }
        }
    }

    func triggerClampFlash() {
        clampFlash = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            clampFlash = false
        }
    }

    func selectAllIfPossible() {
        #if canImport(UIKit)
        Task { @MainActor in
            await Task.yield()
            guard isFocused else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
        #endif
    }
}
