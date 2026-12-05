// Sources/KlineTrainerContracts/UI/DrawingModeBar.swift
#if canImport(UIKit)
import SwiftUI

/// 画线底栏（单行）：①「类型」键 + ②🔒 锁定 + ③🗑 删除 + **④↩ 撤销 + ⑤↪ 前进（1b-ii 撤销 PR）**。
/// 至此为母 spec §2 的 5 键终局形态。
/// 与 TradeActionBar/ReviewControlBar 共享同一个 `BottomBarMetrics.height` 固定高度 → 三者切换零跳动。
struct DrawingBottomBar: View {
    @Binding var typeRowExpanded: Bool
    /// D71「锁定可用」谓词的结果。**本视图自己不判任何东西**——判据全在 `DrawingEditRouter`。
    let lockEnabled: Bool
    /// 选中线当前是否锁定 —— 只决定图标形态（闭锁 / 开锁），不参与可用性。
    let lockIsOn: Bool
    let onToggleLock: () -> Void
    /// D65「删除可用」谓词的结果。**本视图自己不判任何东西**——几何/locked/唯一性/复盘四个分量
    /// 都在 `DrawingEditRouter.canDelete` 里，视图只负责显示。
    let deleteEnabled: Bool
    /// 只负责**弹确认框**，绝不直接删（D65 R13-F1：弹框期间线可能滑出屏，几何必须在确认那一刻重算）。
    let onDelete: () -> Void
    /// D78「撤销可用」谓词的结果。**本视图自己不判任何东西**——判据全在 `DrawingEditRouter`。
    /// ⚠️ 这个谓词**刻意不含**几何与选中分量（与 🔒/🗑 不同）：撤销是会话级操作。
    ///    形状不一致是**有意的**，不要"顺手统一"（D78）。
    let undoEnabled: Bool
    let onUndo: () -> Void
    /// D78「前进可用」谓词的结果。理由同上。
    let redoEnabled: Bool
    let onRedo: () -> Void
    /// P4：长按 🔒 调整局内吸附的可用谓词（来自 `DrawingEditRouter.snapToggleEnabled`）。
    var snapToggleEnabled: Bool = false
    var onLongPressLock: () -> Void = {}
    @State private var suppressNextLockTap = false

    var body: some View {
        HStack(spacing: 8) {
            Button { typeRowExpanded.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "minus")   // 与类型行水平线图标一致（DrawingTypeOverlay）
                    Text("类型")
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(typeRowExpanded ? 0 : 180))   // 收起态朝上，展开态朝下
                }
            }
            .accessibilityLabel("类型")
            Button {
                if suppressNextLockTap {
                    suppressNextLockTap = false
                    return
                }
                guard lockEnabled else { return }
                onToggleLock()
            } label: {
                Image(systemName: lockIsOn ? "lock" : "lock.open")
                    .opacity(lockEnabled ? 1.0 : 0.38)
            }
                .accessibilityLabel(lockIsOn ? "解锁" : "锁定")
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.4)
                        .onEnded { _ in
                            guard snapToggleEnabled else { return }
                            suppressNextLockTap = true
                            onLongPressLock()
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { _ in
                            if suppressNextLockTap {
                                Task { @MainActor in
                                    suppressNextLockTap = false
                                }
                            }
                        }
                )
                .disabled(!lockEnabled && !snapToggleEnabled)
            Button(action: onDelete) { Image(systemName: "trash") }
                .accessibilityLabel("删除")
                .disabled(!deleteEnabled)
            Button(action: onUndo) { Image(systemName: "arrow.uturn.backward") }
                .accessibilityLabel("撤销")
                .disabled(!undoEnabled)
            Button(action: onRedo) { Image(systemName: "arrow.uturn.forward") }
                .accessibilityLabel("前进")
                .disabled(!redoEnabled)
            Spacer()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14).weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        // 与 TradeActionBar/ReviewControlBar 共享同一固定高度（1a-iii 切片1 Task1 fix）→ 三者切换零跳动。
        .frame(height: BottomBarMetrics.height)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }
}

/// P1c-6（Q4/Q5/D159）：折线画制期间临时 4 键底栏（等宽：`[取消划线] [完成划线] [回退] [前进]`）。
/// 高度与 `DrawingBottomBar` / `TradeActionBar` / `ReviewControlBar` 共享 `BottomBarMetrics.height`。
struct PolylineDraftBottomBar: View {
    let cancelEnabled: Bool
    let finishEnabled: Bool
    let undoEnabled: Bool
    let redoEnabled: Bool
    let onCancel: () -> Void
    let onFinish: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                Text("取消划线")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!cancelEnabled)

            Button(action: onFinish) {
                Text("完成划线")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!finishEnabled)

            Button(action: onUndo) {
                Text("回退")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!undoEnabled)

            Button(action: onRedo) {
                Text("前进")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!redoEnabled)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14).weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .frame(height: BottomBarMetrics.height)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }
}
#endif
