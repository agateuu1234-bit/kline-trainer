// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+LedgerOverlays.swift
// Task 5b: Read-only blocked reconciliation & unable-to-force-close overlays for TrainingView.

#if canImport(UIKit)
import SwiftUI

extension TrainingView {
    var blockedReconciliationOverlay: some View {
        let isMismatch = lifecycle.finalizeReconciliationOutcome == .mismatched
        let title = isMismatch ? "结算回执校验不匹配" : "结算回执状态待确认"
        let message = isMismatch
            ? "结算回执与当前周期状态不匹配，已锁定交易、画线、推进与自动保存。可只读重新核对或显式放弃本局（不动用周期余额）。"
            : "当前无法确认该笔结算是否已入账，已只读锁定所有交易、画线、推进与自动保存，请先进行只读回执核对或显式放弃本局。"

        return ZStack {
            HomeSurfaceTheme.overlayBackdrop(for: colorScheme).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                VStack(spacing: 8) {
                    Button {
                        performRecheckPendingFinalizeReceipt()
                    } label: {
                        Text(finalizing ? "核对中…" : "只读核对回执")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(HomeSurfaceTheme.accentColor(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(finalizing || exitInFlight)

                    Button(role: .destructive) {
                        performDiscardSession(onFailureOrigin: .settlementFailure)
                    } label: {
                        Text("显式放弃本局（不动用周期余额）")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .disabled(finalizing || exitInFlight)
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    var unableToForceCloseOverlay: some View {
        let sharesCount = engine.position.shares
        let cashText = String(format: "%.2f", engine.cashBalance)
        let detailMessage = "当前持仓 \(sharesCount) 股，可用资金 ¥\(cashText)。已保留实时持仓与资金，不会生成虚假结算记录或推进周期账本。"
        return ZStack {
            HomeSurfaceTheme.overlayBackdrop(for: colorScheme).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text("无法完成强平结算（卖出费用超过当前可用资金）")
                    .font(.headline)
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(detailMessage)
                    .font(.subheadline)
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                VStack(spacing: 8) {
                    Button {
                        unableToForceClosePresented = false
                        lifecycle.enterReadOnlyUnableToForceCloseView()
                    } label: {
                        Text("打开复盘查看")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(HomeSurfaceTheme.accentColor(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        unableToForceClosePresented = false
                        performDiscardSession()
                    } label: {
                        Text("显式放弃本局（不动用周期余额）")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    }

                    Button("取消并保留当前局", role: .cancel) {
                        unableToForceClosePresented = false
                    }
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
            .frame(maxWidth: 348)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    var readOnlyUnableToForceCloseBar: some View {
        ReadOnlyUnableToForceCloseBarView(
            sharesCount: engine.position.shares,
            cashBalance: engine.cashBalance,
            onBackPreserve: { performBackExit { cannotPreserveOnExit = true } },
            onDiscard: { performDiscardSession() }
        )
    }
}

struct ReadOnlyUnableToForceCloseBarView: View {
    let sharesCount: Int
    let cashBalance: Double
    let onBackPreserve: () -> Void
    let onDiscard: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    static var backPreserveButtonTitle: String { "返回并保留本局" }

    var body: some View {
        let cashText = String(format: "%.2f", cashBalance)
        let bannerText = "只读查看 · 无法强平（持仓 \(sharesCount) 股 / 现金 ¥\(cashText)）"
        return HStack(spacing: 8) {
            Text(bannerText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button(Self.backPreserveButtonTitle, action: onBackPreserve)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(.bordered)
            Button("放弃本局", role: .destructive, action: onDiscard)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }
}
#endif
