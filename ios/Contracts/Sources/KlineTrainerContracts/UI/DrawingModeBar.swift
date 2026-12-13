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
    /// P5 / P5.1：复盘第 6 键（「隐藏 / 显示」+ 长按「隐藏全部原线 / 恢复全部原线 / 显示已隐藏虚影」菜单）。
    var showsHideKey: Bool = false
    var hideKeyShowsUnhide: Bool = false
    var hideTapEnabled: Bool = false
    var bulkHideMenuEnabled: Bool = false
    var hideAllOriginalsEnabled: Bool = false
    var restoreAllOriginalsEnabled: Bool = false
    var revealHiddenOriginalsEnabled: Bool = false
    var revealingHiddenOriginals: Bool = false
    var onToggleHide: () -> Void = {}
    var onHideAllOriginals: () -> Void = {}
    var onRestoreAllOriginals: () -> Void = {}
    var onSetRevealingHiddenOriginals: (Bool) -> Void = { _ in }
    /// P4.1：右侧 `⚙` 画线设置键的可用谓词（来自 `DrawingEditRouter.drawingSettingsEnabled`）。
    var settingsEnabled: Bool = true
    var onToggleSettings: () -> Void = {}
    var horizontalSafeLeading: CGFloat = 0
    var horizontalSafeTrailing: CGFloat = 0
    var isCompactLandscape: Bool = false
    var isSpaciousWidth: Bool = false
    var bottomSafeInset: CGFloat = 0
    var landscapeHandedness: LandscapeHandedness = .rightHanded
    var onToggleLandscapeHandedness: (() -> Void)?

    private var usesHandednessCluster: Bool {
        isCompactLandscape || isSpaciousWidth
    }

    @ViewBuilder
    private var coreActions: some View {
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
            reviewHideKey
        }
    }

    @ViewBuilder
    private var reviewHideKey: some View {
        Menu {
            Button("隐藏全部原线") {
                guard hideAllOriginalsEnabled else { return }
                onHideAllOriginals()
            }
            .disabled(!hideAllOriginalsEnabled)
            Button("恢复全部原线") {
                guard restoreAllOriginalsEnabled else { return }
                onRestoreAllOriginals()
            }
            .disabled(!restoreAllOriginalsEnabled)
            Divider()
            Toggle("显示已隐藏虚影", isOn: Binding(
                get: { revealingHiddenOriginals },
                set: { newValue in
                    guard revealHiddenOriginalsEnabled else { return }
                    onSetRevealingHiddenOriginals(newValue)
                }
            ))
            .disabled(!revealHiddenOriginalsEnabled)
        } label: {
            Image(systemName: hideKeyShowsUnhide ? "eye" : "eye.slash")
                .opacity(hideTapEnabled ? 1.0 : 0.45)
        } primaryAction: {
            guard hideTapEnabled else { return }
            onToggleHide()
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .accessibilityLabel(hideKeyShowsUnhide ? "显示" : "隐藏")
        .disabled(!hideTapEnabled && !bulkHideMenuEnabled)
    }

    @ViewBuilder
    private var settingsKey: some View {
        Button(action: onToggleSettings) { Image(systemName: "gearshape") }
            .accessibilityLabel("画线设置")
            .disabled(!settingsEnabled)
    }

    @ViewBuilder
    private var compactCluster: some View {
        HStack(spacing: showsHideKey ? 4 : 6) {
            coreActions
            settingsKey
        }
    }

    @ViewBuilder
    private var handednessToggleView: some View {
        if let onToggleLandscapeHandedness {
            LandscapeHandednessToggleButton(
                handedness: landscapeHandedness,
                onToggle: onToggleLandscapeHandedness
            )
        }
    }

    var body: some View {
        Group {
            if usesHandednessCluster {
                HStack(spacing: 8) {
                    if landscapeHandedness == .leftHanded {
                        compactCluster
                        Spacer(minLength: 12)
                        handednessToggleView
                    } else {
                        handednessToggleView
                        Spacer(minLength: 12)
                        compactCluster
                    }
                }
            } else {
                HStack(spacing: showsHideKey ? 4 : 6) {
                    coreActions
                    Spacer(minLength: showsHideKey ? 0 : 4)
                    settingsKey
                }
            }
        }
        // 与 TradeActionBar/ReviewControlBar 共享同一固定高度（1a-iii 切片1 Task1 fix）→ 切换零跳动。
        .modifier(DrawingBottomBarInnerChromeModifier(
            fontSize: 14,
            horizontalPadding: showsHideKey ? 8 : 12,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            isCompactLandscape: isCompactLandscape
        ))
        .frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))
        .modifier(DrawingBottomBarOuterChromeModifier(
            isCompactLandscape: isCompactLandscape,
            bottomSafeInset: bottomSafeInset
        ))
    }
}

/// P1c-6（Q4/Q5/D159）：折线画制期间临时 4 键底栏（等宽：`[取消划线] [完成划线] [回退] [前进]`）。
/// 高度与 `DrawingBottomBar` / `TradeActionBar` / `ReviewControlBar` 共享 `BottomBarMetrics.height(isCompactLandscape:)`。
struct PolylineDraftBottomBar: View {
    let cancelEnabled: Bool
    let finishEnabled: Bool
    let undoEnabled: Bool
    let redoEnabled: Bool
    let onCancel: () -> Void
    let onFinish: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    var landscapeHandedness: LandscapeHandedness = .rightHanded
    var onToggleLandscapeHandedness: (() -> Void)?
    var horizontalSafeLeading: CGFloat = 0
    var horizontalSafeTrailing: CGFloat = 0
    var isCompactLandscape: Bool = false
    var isSpaciousWidth: Bool = false
    var bottomSafeInset: CGFloat = 0

    private var usesHandednessCluster: Bool {
        isCompactLandscape || isSpaciousWidth
    }

    var body: some View {
        Group {
            if usesHandednessCluster {
                handednessAlignedContent
            } else {
                compactEqualWidthContent
            }
        }
        .modifier(DrawingBottomBarInnerChromeModifier(
            fontSize: isSpaciousWidth ? 14.5 : 14,
            horizontalPadding: 16,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            isCompactLandscape: isCompactLandscape
        ))
        .frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))
        .modifier(DrawingBottomBarOuterChromeModifier(
            isCompactLandscape: isCompactLandscape,
            bottomSafeInset: bottomSafeInset
        ))
    }

    private var compactEqualWidthContent: some View {
        HStack(spacing: 8) {
            draftActionButtons(equalWidth: true)
        }
    }

    private var handednessAlignedContent: some View {
        HStack(spacing: 8) {
            if landscapeHandedness == .rightHanded {
                handednessToggleView
                Spacer(minLength: 12)
                HStack(spacing: isCompactLandscape ? 6 : 8) {
                    draftActionButtons(equalWidth: false)
                }
            } else {
                HStack(spacing: isCompactLandscape ? 6 : 8) {
                    draftActionButtons(equalWidth: false)
                }
                Spacer(minLength: 12)
                handednessToggleView
            }
        }
    }

    @ViewBuilder
    private var handednessToggleView: some View {
        if let onToggleLandscapeHandedness {
            LandscapeHandednessToggleButton(
                handedness: landscapeHandedness,
                onToggle: onToggleLandscapeHandedness
            )
        }
    }

    @ViewBuilder
    private func draftActionButtons(equalWidth: Bool) -> some View {
        let minButtonWidth: CGFloat? = equalWidth ? nil : (isCompactLandscape ? 54 : 74)
        let minUndoRedoWidth: CGFloat? = equalWidth ? nil : (isCompactLandscape ? 46 : 64)
        draftActionButton(enabled: cancelEnabled, minWidth: minButtonWidth, equalWidth: equalWidth, action: onCancel) {
            Text("取消划线")
        }
        draftActionButton(enabled: finishEnabled, minWidth: minButtonWidth, equalWidth: equalWidth, action: onFinish) {
            Text("完成划线")
        }
        draftActionButton(enabled: undoEnabled, minWidth: minUndoRedoWidth, equalWidth: equalWidth, action: onUndo) {
            Text("回退")
        }
        draftActionButton(enabled: redoEnabled, minWidth: minUndoRedoWidth, equalWidth: equalWidth, action: onRedo) {
            Text("前进")
        }
    }

    @ViewBuilder
    private func draftActionButton(
        enabled: Bool,
        minWidth: CGFloat?,
        equalWidth: Bool,
        action: @escaping () -> Void,
        label: () -> Text
    ) -> some View {
        Button(action: action) {
            label()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(minWidth: minWidth, maxWidth: equalWidth ? .infinity : nil)
        }
        .fixedSize(horizontal: !equalWidth, vertical: false)
        .disabled(!enabled)
    }
}

private struct DrawingBottomBarInnerChromeModifier: ViewModifier {
    let fontSize: CGFloat
    let horizontalPadding: CGFloat
    let horizontalSafeLeading: CGFloat
    let horizontalSafeTrailing: CGFloat
    let isCompactLandscape: Bool

    func body(content: Content) -> some View {
        content
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .font(.system(size: fontSize).weight(.semibold))
            .padding(.leading, max(horizontalPadding, horizontalSafeLeading))
            .padding(.trailing, max(horizontalPadding, horizontalSafeTrailing))
            .padding(.vertical, isCompactLandscape ? 2 : 6)
            .frame(maxWidth: .infinity)
    }
}

private struct DrawingBottomBarOuterChromeModifier: ViewModifier {
    let isCompactLandscape: Bool
    let bottomSafeInset: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.bottom, isCompactLandscape ? max(0, bottomSafeInset) : 0)
            .background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])
    }
}
#endif
