// ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift
// RFC-A A2：买卖框（方案 D）。数量框 + −/＋(±100) + 比例快捷填入 + 可买可卖 + 预估 + 右上✕ + 全宽确认。
// 弹出位置/红框由 caller(TrainingView) 的 active-panel overlay 决定（沿用 RFC-B 机制）。

import SwiftUI

public struct TradeBoxView: View {
    private let content: TradeBoxContent
    private let isCompactLandscape: Bool
    private let chartSkin: AppChartSkin
    private let copySanitizationMode: CopySanitizationMode
    private let positionPresets: TradePositionPresetsConfig
    @State private var qty: Int
    @State private var zeroFillHint: String?
    @FocusState private var qtyFocused: Bool   // R-plan-23-1：失焦规范化数量
    @Environment(\.colorScheme) private var colorScheme
    private let onConfirm: (Int) -> Void
    private let onCancel: () -> Void
    private let onQtyFocusChanged: ((Bool) -> Void)?

    public init(action: TradeAction, price: Double, cash: Double, holding: Int,
                fees: FeeSnapshot, initialQty: Int, isCompactLandscape: Bool = false,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default,
                positionPresets: TradePositionPresetsConfig = .default,
                onConfirm: @escaping (Int) -> Void, onCancel: @escaping () -> Void,
                onQtyFocusChanged: ((Bool) -> Void)? = nil) {
        let normalizedPresets = positionPresets.normalized()
        self._qty = State(initialValue: initialQty)
        self.isCompactLandscape = isCompactLandscape
        self.chartSkin = chartSkin
        self.copySanitizationMode = copySanitizationMode
        self.positionPresets = normalizedPresets
        self.content = TradeBoxContent(action: action, price: price, cash: cash,
                                       holding: holding, fees: fees, qty: initialQty,
                                       chartSkin: chartSkin,
                                       copySanitizationMode: copySanitizationMode,
                                       positionPresets: normalizedPresets)
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onQtyFocusChanged = onQtyFocusChanged
    }

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

    // 用当前 qty 重算的瞬时 content（步进/填入后刷新标签）
    private var live: TradeBoxContent {
        TradeBoxContent(action: content.action, price: content.price, cash: content.cash,
                        holding: content.holding, fees: content.fees, qty: qty,
                        chartSkin: chartSkin, copySanitizationMode: copySanitizationMode,
                        positionPresets: positionPresets)
    }
    private var tint: Color {
        guard chartSkin != .normal else {
            return content.action == .buy ? .red : .green
        }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        let palette = AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
        let rgba = content.action == .buy
            ? palette.skinTokens.chrome.buyButtonTint
            : palette.skinTokens.chrome.sellButtonTint
        return rgba.swiftUIColor
    }

    @ViewBuilder
    public var body: some View {
        if isCompactLandscape {
            compactLandscapeBody
        } else {
            portraitBody
        }
    }

    private var portraitBody: some View {
        VStack(spacing: 10) {
            HStack {
                Text(sanitizer.tradeSheetTitle(isBuy: content.action == .buy)).foregroundStyle(tint).bold()
                Text(sanitizer.portraitCurrentPrice(String(format: "%.2f", content.price)))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(live.limitLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onCancel) { Image(systemName: "xmark") }.buttonStyle(.bordered)
                    .accessibilityLabel("关闭")
            }
            HStack(spacing: 8) {
                Button("−100") { setQty(live.effectiveShares - TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).accessibilityLabel(sanitizer.stepMinus100AccessibilityLabel)
                qtyTextField
                Button("+100") { setQty(live.effectiveShares + TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).accessibilityLabel(sanitizer.stepPlus100AccessibilityLabel)
            }
            Text(live.estimateLabel).font(.system(size: 11)).foregroundStyle(.secondary)
            presetRow(items: live.presetItems, compact: false)
            zeroFillHintRow(compact: false)
            Button(action: { let s = live.effectiveShares; qty = s; onConfirm(s) }) {  // R-plan-23-1：提交前把字段=提交值
                Text(live.confirmLabel).frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).tint(tint).disabled(!live.confirmEnabled)
            .accessibilityLabel(live.confirmLabel)
        }
        .padding(12)
        .frame(maxWidth: 440)
        .background(.thinMaterial)
        .onDisappear { onQtyFocusChanged?(false) }
    }

    private var compactLandscapeBody: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(sanitizer.tradeSheetTitle(isBuy: content.action == .buy))
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(tint)
                Text(sanitizer.compactCurrentPrice(String(format: "%.2f", content.price)))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Text("·").foregroundStyle(.secondary)
                Text(live.limitLabel).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text(live.estimateLabel).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Button(action: onCancel) { Image(systemName: "xmark") }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityLabel("关闭")
            }
            HStack(spacing: 6) {
                Button("−100") { setQty(live.effectiveShares - TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).controlSize(.small).accessibilityLabel(sanitizer.stepMinus100AccessibilityLabel)
                qtyTextField
                Button("+100") { setQty(live.effectiveShares + TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).controlSize(.small).accessibilityLabel(sanitizer.stepPlus100AccessibilityLabel)
                Button(action: { let s = live.effectiveShares; qty = s; onConfirm(s) }) {
                    Text(live.confirmLabel).lineLimit(1).minimumScaleFactor(0.75)
                }
                .buttonStyle(.borderedProminent).controlSize(.small).tint(tint).disabled(!live.confirmEnabled)
                .accessibilityLabel(live.confirmLabel)
            }
            presetRow(items: live.presetItems, compact: true)
            zeroFillHintRow(compact: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.thinMaterial)
        .onDisappear { onQtyFocusChanged?(false) }
    }

    private var qtyTextField: some View {
        TextField("数量", value: $qty, format: .number)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .textFieldStyle(.roundedBorder).accessibilityLabel("数量")
            .focused($qtyFocused)
            .onSubmit {
                qty = normalize(qty)
                zeroFillHint = nil
            }
            // R-plan-23-1：**失焦**时规范化（手动输入期间不抖；输入完移焦即 floor/clamp 进 state）。
            .onChange(of: qtyFocused) { _, focused in
                if focused {
                    zeroFillHint = nil
                } else {
                    qty = normalize(qty)
                }
                onQtyFocusChanged?(focused)
            }
            .onChange(of: qty) { _, newQty in
                if newQty > 0 {
                    zeroFillHint = nil
                }
            }
    }

    @ViewBuilder
    private func presetRow(items: [TradeBoxContent.PresetFillItem], compact: Bool) -> some View {
        let spacing: CGFloat = compact ? 4 : 6
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                ForEach(items) { item in
                    presetButton(item, compact: compact, fillWidth: true)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: spacing) {
                    ForEach(items) { item in
                        presetButton(item, compact: compact, fillWidth: false)
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }

    @ViewBuilder
    private func presetButton(_ item: TradeBoxContent.PresetFillItem, compact: Bool, fillWidth: Bool) -> some View {
        Button(action: { selectPreset(item) }) {
            Text(item.label)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(compact ? .mini : .regular)
        .fixedSize(horizontal: !fillWidth, vertical: false)
        .accessibilityLabel(item.label)
    }

    @ViewBuilder
    private func zeroFillHintRow(compact: Bool) -> some View {
        if let zeroFillHint {
            Text(zeroFillHint)
                .font(.system(size: compact ? 10.5 : 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // R-plan-23-1：把任意原始数量规范化为有效下单股数（lot-floor + clamp [0,limit]，含 D7 清仓例外），
    // 写回 qty @State → 字段显示**始终 == 将提交的 effectiveShares**（步进/填入/编辑/确认四处统一）。
    private func normalize(_ raw: Int) -> Int {
        TradeBoxContent(action: content.action, price: content.price, cash: content.cash,
                        holding: content.holding, fees: content.fees, qty: raw,
                        chartSkin: chartSkin, copySanitizationMode: copySanitizationMode,
                        positionPresets: positionPresets).effectiveShares
    }
    private func setQty(_ raw: Int) {
        qty = normalize(raw)
        zeroFillHint = nil
    }
    private func selectPreset(_ item: TradeBoxContent.PresetFillItem) {
        qty = normalize(item.shares)
        zeroFillHint = live.zeroFillHint(for: item)
    }
}
