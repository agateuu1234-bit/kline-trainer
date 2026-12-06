// Sources/KlineTrainerContracts/UI/DrawingModeBar.swift
#if canImport(UIKit)
import SwiftUI

/// 画线底栏（单行）：①「类型」键 + ②🔒 锁定 + ③🗑 删除 + ④↩ 撤销 + ⑤↪ 前进 + 右侧 ⑥⚙ 画线设置。
/// 与 TradeActionBar/ReviewControlBar 共享同一个 `BottomBarMetrics.height` 固定高度 → 三者切换零跳动。
struct DrawingBottomBar: View {
    @Binding var typeRowExpanded: Bool
    var typeEnabled: Bool = true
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
    /// P5：复盘第 6 键（「隐藏 / 显示」+ 长按「全部显示 / 全部隐藏」浮层菜单）。
    var showsHideKey: Bool = false
    var hideKeyShowsUnhide: Bool = false
    var hideTapEnabled: Bool = false
    var bulkHideMenuEnabled: Bool = false
    var onToggleHide: () -> Void = {}
    var onRevealAllOriginals: () -> Void = {}
    var onHideAllOriginals: () -> Void = {}
    /// P4.1：右侧 `⚙` 画线设置键的可用谓词（来自 `DrawingEditRouter.drawingSettingsEnabled`）。
    var settingsEnabled: Bool = true
    var onToggleSettings: () -> Void = {}

    @State private var showingBulkHideMenu = false
    @State private var suppressNextHideTap = false

    var body: some View {
        HStack(spacing: 6) {
            Button { typeRowExpanded.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "minus")   // 与类型行水平线图标一致（DrawingTypeOverlay）
                    Text("类型")
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(typeRowExpanded ? 0 : 180))   // 收起态朝上，展开态朝下
                }
            }
            .accessibilityLabel("类型")
            .disabled(!typeEnabled)
            Button(action: onToggleLock) {
                Image(systemName: lockIsOn ? "lock" : "lock.open")
            }
            .accessibilityLabel(lockIsOn ? "解锁" : "锁定")
            .disabled(!lockEnabled)
            Button(action: onDelete) { Image(systemName: "trash") }
                .accessibilityLabel("删除")
                .disabled(!deleteEnabled)
            Button(action: onUndo) { Image(systemName: "arrow.uturn.backward") }
                .accessibilityLabel("撤销")
                .disabled(!undoEnabled)
            Button(action: onRedo) { Image(systemName: "arrow.uturn.forward") }
                .accessibilityLabel("前进")
                .disabled(!redoEnabled)
            if showsHideKey {
                Button {
                    if suppressNextHideTap {
                        suppressNextHideTap = false
                        return
                    }
                    guard hideTapEnabled else { return }
                    onToggleHide()
                } label: {
                    Image(systemName: hideKeyShowsUnhide ? "eye" : "eye.slash")
                        .opacity(hideTapEnabled ? 1.0 : 0.45)
                }
                .accessibilityLabel(hideKeyShowsUnhide ? "显示" : "隐藏")
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                        guard bulkHideMenuEnabled else { return }
                        suppressNextHideTap = true
                        showingBulkHideMenu = true
                    }
                )
                .popover(isPresented: $showingBulkHideMenu, arrowEdge: .bottom) {
                    ReviewBulkHideMenu(
                        onRevealAll: {
                            showingBulkHideMenu = false
                            onRevealAllOriginals()
                        },
                        onHideAll: {
                            showingBulkHideMenu = false
                            onHideAllOriginals()
                        }
                    )
                }
                .onChange(of: showingBulkHideMenu) { _, isPresented in
                    if !isPresented {
                        suppressNextHideTap = false
                    }
                }
            }
            Spacer(minLength: 4)
            Button(action: onToggleSettings) { Image(systemName: "gearshape") }
                .accessibilityLabel("画线设置")
                .disabled(!settingsEnabled)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14).weight(.semibold))
        .padding(.horizontal, 12)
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

/// P5（D17）：长按复盘底栏第 6 键弹出的轻量批量覆盖菜单（仅控制 UI 临时视图覆盖，不脏化存档）。
struct ReviewBulkHideMenu: View {
    let onRevealAll: () -> Void
    let onHideAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { onRevealAll() } label: {
                Text("全部显示")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
            }
            .buttonStyle(.plain)

            Divider()

            Button { onHideAll() } label: {
                Text("全部隐藏")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 14, weight: .medium))
        .padding(6)
        .frame(minWidth: 120)
        .presentationCompactAdaptation(.popover)
    }
}
#endif
