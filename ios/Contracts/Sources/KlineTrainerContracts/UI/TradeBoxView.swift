// ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift
// RFC-A A2：买卖框（方案 D）。数量框 + −/＋(±100) + 比例快捷填入 + 可买可卖 + 预估 + 右上✕ + 全宽确认。
// 弹出位置/红框由 caller(TrainingView) 的 active-panel overlay 决定（沿用 RFC-B 机制）。

import SwiftUI

public struct TradeBoxView: View {
    private let content: TradeBoxContent
    private let isCompactLandscape: Bool
    private let chartSkin: AppChartSkin
    private let copySanitizationMode: CopySanitizationMode
    @State private var qty: Int
    @FocusState private var qtyFocused: Bool   // R-plan-23-1：失焦规范化数量
    @Environment(\.colorScheme) private var colorScheme
    private let onConfirm: (Int) -> Void
    private let onCancel: () -> Void
    private let onQtyFocusChanged: ((Bool) -> Void)?

    public init(action: TradeAction, price: Double, cash: Double, holding: Int,
                fees: FeeSnapshot, initialQty: Int, isCompactLandscape: Bool = false,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default,
                onConfirm: @escaping (Int) -> Void, onCancel: @escaping () -> Void,
                onQtyFocusChanged: ((Bool) -> Void)? = nil) {
        self._qty = State(initialValue: initialQty)
        self.isCompactLandscape = isCompactLandscape
        self.chartSkin = chartSkin
        self.copySanitizationMode = copySanitizationMode
        self.content = TradeBoxContent(action: action, price: price, cash: cash,
                                       holding: holding, fees: fees, qty: initialQty,
                                       chartSkin: chartSkin,
                                       copySanitizationMode: copySanitizationMode)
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
                        chartSkin: chartSkin, copySanitizationMode: copySanitizationMode)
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
                Spacer()
                Text(live.limitLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                Button(action: onCancel) { Image(systemName: "xmark") }.buttonStyle(.bordered)
                    .accessibilityLabel("关闭")
            }
            HStack(spacing: 8) {
                Button("−100") { setQty(live.effectiveShares - TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).accessibilityLabel(sanitizer.stepMinus100AccessibilityLabel)
                TextField("数量", value: $qty, format: .number)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("数量")
                    .focused($qtyFocused)
                    .onSubmit { qty = normalize(qty) }
                    // R-plan-23-1：**失焦**时规范化（手动输入期间不抖；输入完移焦即 floor/clamp 进 state）。
                    .onChange(of: qtyFocused) { _, focused in
                        if !focused { qty = normalize(qty) }
                        onQtyFocusChanged?(focused)
                    }
                Button("+100") { setQty(live.effectiveShares + TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).accessibilityLabel(sanitizer.stepPlus100AccessibilityLabel)
            }
            Text(live.estimateLabel).font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(Array(zip(PositionTier.allCases, live.tierLabels)), id: \.0) { tier, label in
                    Button(label) { setQty(live.fillShares(tier)) }   // R-plan-23-1：填入即 clamp（高费率超买亦不超 limit）
                        .buttonStyle(.bordered).frame(maxWidth: .infinity)
                        .accessibilityLabel(label)
                }
            }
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
                TextField("数量", value: $qty, format: .number)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("数量")
                    .focused($qtyFocused)
                    .onSubmit { qty = normalize(qty) }
                    .onChange(of: qtyFocused) { _, focused in
                        if !focused { qty = normalize(qty) }
                        onQtyFocusChanged?(focused)
                    }
                Button("+100") { setQty(live.effectiveShares + TradeCalculator.shareLotSize) }
                    .buttonStyle(.bordered).controlSize(.small).accessibilityLabel(sanitizer.stepPlus100AccessibilityLabel)
                Button(action: { let s = live.effectiveShares; qty = s; onConfirm(s) }) {
                    Text(live.confirmLabel).lineLimit(1).minimumScaleFactor(0.75)
                }
                .buttonStyle(.borderedProminent).controlSize(.small).tint(tint).disabled(!live.confirmEnabled)
                .accessibilityLabel(live.confirmLabel)
            }
            HStack(spacing: 4) {
                ForEach(Array(zip(PositionTier.allCases, live.tierLabels)), id: \.0) { tier, label in
                    Button(label) { setQty(live.fillShares(tier)) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(label)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.thinMaterial)
        .onDisappear { onQtyFocusChanged?(false) }
    }

    // R-plan-23-1：把任意原始数量规范化为有效下单股数（lot-floor + clamp [0,limit]，含 D7 清仓例外），
    // 写回 qty @State → 字段显示**始终 == 将提交的 effectiveShares**（步进/填入/编辑/确认四处统一）。
    private func normalize(_ raw: Int) -> Int {
        TradeBoxContent(action: content.action, price: content.price, cash: content.cash,
                        holding: content.holding, fees: content.fees, qty: raw,
                        chartSkin: chartSkin, copySanitizationMode: copySanitizationMode).effectiveShares
    }
    private func setQty(_ raw: Int) { qty = normalize(raw) }
}
