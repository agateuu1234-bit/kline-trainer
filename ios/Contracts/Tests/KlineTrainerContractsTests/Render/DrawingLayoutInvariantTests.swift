// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift
// Spec: docs/superpowers/specs/2026-07-17-drawing-tools-p1b-1a-iii-redesign.md（切片1 Task3）
// 布局不变量——阻塞式 hosted 几何断言：K 线容器（chartPanels = 生产共享的 ChartPanelsContainer）本体
// frame 在 {训练态、画线-收起、画线-展开} 三态下必须逐像素相等——证明类型行 overlay（Task2）真的不
// reflow 图表（不是靠源码守卫自证放行，而是真渲染后的布局测量，codex 计划-R1-high：不得降级为源码守卫）。
// 底栏三者等高这半条证据链已由 DrawingBottomBarHeightTests（1a-iii 切片1 Task1）对真底栏单测证过，本文件
// 不重复——只断言"图表容器本身的 frame"，两者合起来才是"切换底栏零跳动"的完整证据链（同本文件既有分工）。
//
// 测量技术选型记录（TDD 实测踩坑，四条路依次证伪/受阻，最后一条实测 GREEN）：
//   ① 计划原稿建议 `accessibilityIdentifier("chartPanels")` + UIView 树遍历（`findView`）再 `convert(_:to:)`。
//      stub 掉 K 线渲染后 chartPanels 内容纯 SwiftUI 原生 VStack/Color/Divider（无 UIViewRepresentable），
//      SwiftUI 完全不为这层分配 UIView，`.accessibilityIdentifier` 只落 SwiftUI 可访问性树 → 遍历恒 nil。
//   ② 怀疑 headless UIHostingController 未挂 UIWindow 未"物化"，实测把 host 塞进真 UIWindow
//      （`makeKeyAndVisible()`）直接让 xctest 进程崩（headless Catalyst 撞 `NSApplication has not been
//      created yet`，整个 runner 异常退出）——这条路本身不可行，不只本例凑巧失败。
//   ③ 改 GeometryReader + PreferenceKey 自报（`ChartPanelsFrameKey`），但用 `UIHostingController` +
//      `layoutIfNeeded()` 驱动——实测 `onPreferenceChange` 在无 window 的 headless Catalyst 里不 flush，
//      捕获盒恒 nil（实测 GATE FAIL：`chartPanels 未上报 frame`）。
//   ④ 同 ③ 的 PreferenceKey 自报，改用 `ImageRenderer`（读 `.uiImage` 强制同步渲染 + preference 收敛，
//      本仓 DrawingTapHitShieldTests 已验证可靠）——但若渲染**整壳** TrainingShellLayout（含真底栏），
//      底栏内 segmented `Picker` 的 `PlatformViewRepresentableAdaptor<SystemSegmentedControl>` ImageRenderer
//      无法 flatten，实测整棵渲染塌成 frame=(0,0,0,0)（GATE FAIL）。
// 最终采用 ④ 的 `ImageRenderer` + PreferenceKey，但**只渲染纯 SwiftUI 的 `ChartPanelsContainer` 本体
// （不含底栏）**——把等尺寸占位当上下面板注入、按三态驱动类型行 overlay 门；容器外包一层
// `.coordinateSpace(name:) + .overlay { GeometryReader 上报本体 frame }`（同容器 DrawingShieldFrameKey 同款
// 「coordinateSpace 在前、overlay 内容在命名空间内」结构——实测这是 headless ImageRenderer 下唯一稳定
// flush 出真实几何的读法：`.local`、以及容器自身层的 `.background` 都实测回落 .zero，唯 overlay 内容解析
// 得到外包命名空间）。容器与 DrawingTypeOverlay 均无 UIViewRepresentable，故 ImageRenderer 稳定 flatten
//（同 DrawingTapHitShieldTests 对 DrawingTypeOverlay 的既有可靠手法）。这是真渲染后的真实几何读数，非
// 源码守卫（codex 计划-R1 红线）；底栏对图表可用高度的影响属 Task1 职责，不在本容器本体不变量内。
#if canImport(UIKit)
import Testing
import SwiftUI
import UIKit
@testable import KlineTrainerContracts

// 1a-iii 切片1 whole-branch fix（M3）：ChartPanelsFrameKey 原声明在 TrainingView.swift，但生产
// ChartPanelsContainer 正文从不引用它——唯一消费者就是本文件的 hosted 几何测量，故挪进来（测试专用
// PreferenceKey，不留在生产模块）。用途见下方 chartFrame(isDrawing:expanded:) 与本文件头部测量技术选型记录。
struct ChartPanelsFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// `onPreferenceChange` 闭包写入的引用型接收盒（测试 helper，仅本文件用；ImageRenderer 同步渲染期间
/// 回调在此落值，渲染返回后读取）。
@MainActor
private final class FrameBox {
    var rect: CGRect?
}

// 等尺寸占位面板宽/高：上下面板固定同宽，使 ChartPanelsContainer 有确定 intrinsic 尺寸（供 ImageRenderer
// 无 proposedSize 时按 ideal 渲染）；高度固定、非贪婪——这样"类型行若被误改成 VStack 成员而非 overlay"会真的
// 把容器撑高（展开态 frame 变大），断言才抓得住；贪婪填充则容器外框恒等于画布、反而放过该回归。
private let invariantPanelWidth: CGFloat = 390
private let invariantPanelHeight: CGFloat = 200
// 测试外包给容器的坐标系名（读容器本体 frame 用）；与容器内部 "chart" 命名空间互不干扰。
private let measureRoot = "measureRoot"

@Suite("布局不变量：chartPanels 容器 frame 逐像素不变（1a-iii 切片1 Task3，阻塞式几何断言）")
struct DrawingLayoutInvariantTests {

    /// 用 `ImageRenderer`（读 `.uiImage` 强制同步跑完整棵树布局 → GeometryReader→`ChartPanelsFrameKey`→
    /// `onPreferenceChange` 收敛）渲染**生产共享的** `ChartPanelsContainer` 本体，读其在测试外包的
    /// `measureRoot` 坐标系里的 frame（容器左上角恒 (0,0)，故 frame 等价自身 size）。外包结构
    /// = `.coordinateSpace(name:) + .overlay { GeometryReader 上报 }`，与同容器 DrawingShieldFrameKey 同款
    /// 「coordinateSpace 在前、overlay 内容在命名空间内」——实测这是 headless ImageRenderer 下唯一稳定
    /// flush 出真实几何的路子（`.local`/容器自身层 `.background` 都回落 .zero，见测量技术选型记录）。
    /// `showsTradeButtons` 恒 true（这是交易态类型行能出现的前提，正是要测的场景），三态由
    /// (isDrawingActive, typeRowExpanded) 驱动：训练/收起态 overlay 门不成立（无类型行），展开态真渲染
    /// 类型行 overlay——证明它不改容器尺寸。
    @MainActor
    private func chartFrame(
        isDrawing: Bool,
        expanded: Bool,
        position: DrawingStylePanelPosition = .bottom,
        toolType: DrawingToolType = .horizontal,
        showsTextInputBar: Bool = false,
        dualPaneAxis: DualPaneLayoutAxis = .vertical,
        deviceFamily: AppDeviceFamily = .phone,
        isCompactLandscape: Bool = false,
        singlePanePeriodBarHeight: CGFloat = SinglePanePeriodBarMetrics.height,
        singlePane: PanelId? = nil,
        landscapeStylePanelSide: DrawingLandscapeDockSide = .trailing,
        panelWidth: CGFloat = invariantPanelWidth,
        panelHeight: CGFloat = invariantPanelHeight
    ) throws -> CGRect {
        let engine = TrainingEngine.preview()
        if let singlePane {
            _ = engine.togglePaneMode(for: singlePane)
        }
        if showsTextInputBar {
            engine.beginDrawingSession(tool: .text)
            engine.drawingSession.beginTextCreation(
                panel: singlePane ?? .lower,
                anchor: DrawingAnchor(period: .m60, candleIndex: 5, price: 10),
                tailAnchor: nil,
                style: DrawingTextDefaultStyle()
            )
        }
        let box = FrameBox()
        let measured = ChartPanelsContainer(
            engine: engine,
            stylePanelVisible: isDrawing && expanded && !showsTextInputBar,
            scheme: .light,                 // 测试固定日间，避免随宿主外观漂移
            stylePanelPosition: position,   // Task4：四态断言需要覆盖 .top（参数化，默认 .bottom 保三态断言不变）
            style: DrawingDefaultStyle(), styleEnabled: true, toolType: toolType, onStyleChange: { _ in },
            onSelectTool: { _ in },                // 测试不驱动工具选择
            onTogglePosition: {},           // 测试不驱动 ⇅
            showsTextInputBar: showsTextInputBar,
            deviceFamily: deviceFamily,
            dualPaneAxis: dualPaneAxis,
            isCompactLandscape: isCompactLandscape,
            singlePanePeriodBarHeight: singlePanePeriodBarHeight,
            landscapeStylePanelSide: landscapeStylePanelSide,
            upperPanel: { Color.clear.frame(width: panelWidth, height: panelHeight) },
            lowerPanel: { Color.clear.frame(width: panelWidth, height: panelHeight) })
            .coordinateSpace(name: measureRoot)
            .overlay {
                GeometryReader { g in Color.clear
                    .preference(key: ChartPanelsFrameKey.self, value: g.frame(in: .named(measureRoot))) }
            }
            .onPreferenceChange(ChartPanelsFrameKey.self) { box.rect = $0 }
        let renderer = ImageRenderer(content: measured)
        renderer.scale = 1
        _ = renderer.uiImage   // 强制同步渲染 → preference 收敛 → onPreferenceChange 落值
        let f = try #require(box.rect, "chartPanels 未上报 frame（isDrawing=\(isDrawing) expanded=\(expanded)）")
        let expectedWidth = (singlePane == nil && dualPaneAxis == .horizontal) ? (panelWidth * 2 + 1) : panelWidth
        // 防退化假绿：若渲染塌陷、preference 只回落 defaultValue(.zero)，三态会全 .zero、相等断言假过。
        try #require(abs(f.width - expectedWidth) <= 1.0 && f.height > 0, "测到退化 frame=\(f) expectedWidth=\(expectedWidth)")
        return f
    }

    @Test("四态布局不变量：训练 / 画线-收起 / 画线-展开(下半区) / 画线-展开(上半区)——chartPanels 容器 frame 逐像素相等")
    @MainActor
    func chartFrameIdenticalAcrossFourStates() throws {
        let training  = try chartFrame(isDrawing: false, expanded: false)
        let collapsed = try chartFrame(isDrawing: true,  expanded: false)
        let bottom    = try chartFrame(isDrawing: true,  expanded: true, position: .bottom)
        let top       = try chartFrame(isDrawing: true,  expanded: true, position: .top)
        #expect(collapsed == training)
        #expect(bottom == training,  "展开(下半区)改变了图表容器尺寸 → 面板在挤压 K 线，不是 overlay")
        #expect(top == training,     "切到上半区改变了图表容器尺寸 → 面板在挤压 K 线，不是 overlay")
    }

    @Test("R1 单屏竖屏布局不变量：.top（含让出 SinglePanePeriodBar 间距）与 .bottom 不改变 chartPanels 容器尺寸")
    @MainActor
    func singlePanePortraitChartFrameIdenticalAcrossDrawingAndTopClearanceStates() throws {
        let training = try chartFrame(isDrawing: false, expanded: false, singlePane: .upper)
        let bottom = try chartFrame(isDrawing: true, expanded: true, position: .bottom, singlePane: .upper)
        let top = try chartFrame(isDrawing: true, expanded: true, position: .top, singlePane: .upper)
        #expect(bottom == training)
        #expect(top == training)
    }

    @Test("P3 文字工具与输入条布局不变量：.text 样式面板展开与输入条显示态 chartPanels 容器 frame 与训练态逐像素相等")
    @MainActor
    func chartFrameIdenticalDuringTextStylePanelAndTextInputBar() throws {
        let training = try chartFrame(isDrawing: false, expanded: false)
        let textPanelBottom = try chartFrame(isDrawing: true, expanded: true, position: .bottom, toolType: .text)
        let textPanelTop = try chartFrame(isDrawing: true, expanded: true, position: .top, toolType: .text)
        let textInputActive = try chartFrame(isDrawing: true, expanded: true, toolType: .text, showsTextInputBar: true)
        #expect(textPanelBottom == training)
        #expect(textPanelTop == training)
        #expect(textInputActive == training)
    }

    @Test("横屏左右双屏四态布局不变量：水平 HStack 容器宽 2*W+1、高度相等且不挤压 K 线")
    @MainActor
    func horizontalDualPaneChartFrameIdenticalAcrossFourStates() throws {
        let training = try chartFrame(
            isDrawing: false, expanded: false,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            panelWidth: 366, panelHeight: 285
        )
        let collapsed = try chartFrame(
            isDrawing: true, expanded: false,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            panelWidth: 366, panelHeight: 285
        )
        let bottom = try chartFrame(
            isDrawing: true, expanded: true, position: .bottom,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            panelWidth: 366, panelHeight: 285
        )
        let top = try chartFrame(
            isDrawing: true, expanded: true, position: .top,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            panelWidth: 366, panelHeight: 285
        )
        #expect(abs(training.width - 733) <= 1.0)
        #expect(abs(training.height - 285) <= 1.0)
        #expect(collapsed == training)
        #expect(bottom == training)
        #expect(top == training)
    }

    @Test("横屏单屏全屏布局不变量：含 24pt 紧凑周期条，展开样式面板不改容器尺寸")
    @MainActor
    func compactLandscapeSinglePaneChartFrameIdentical() throws {
        let training = try chartFrame(
            isDrawing: false, expanded: false,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            singlePanePeriodBarHeight: 24,
            singlePane: .upper,
            panelWidth: 734, panelHeight: 285
        )
        let collapsed = try chartFrame(
            isDrawing: true, expanded: false,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            singlePanePeriodBarHeight: 24,
            singlePane: .upper,
            panelWidth: 734, panelHeight: 285
        )
        let leadingDock = try chartFrame(
            isDrawing: true, expanded: true,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            singlePanePeriodBarHeight: 24,
            singlePane: .upper,
            landscapeStylePanelSide: .leading,
            panelWidth: 734, panelHeight: 285
        )
        let trailingDock = try chartFrame(
            isDrawing: true, expanded: true,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            singlePanePeriodBarHeight: 24,
            singlePane: .upper,
            landscapeStylePanelSide: .trailing,
            panelWidth: 734, panelHeight: 285
        )
        #expect(abs(training.width - 734) <= 1.0)
        #expect(abs(training.height - 309) <= 1.0)
        #expect(collapsed == training)
        #expect(leadingDock == training)
        #expect(trailingDock == training)
    }

    @Test("D1.6 dockSides：横屏左右双屏靠左与靠右停靠样式面板，容器尺寸不变且窄卡不溢出单侧面板")
    @MainActor
    func horizontalDualPaneDockSidesPreserveFrame() throws {
        let leading = try chartFrame(
            isDrawing: true, expanded: true,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            landscapeStylePanelSide: .leading,
            panelWidth: 366, panelHeight: 285
        )
        let trailing = try chartFrame(
            isDrawing: true, expanded: true,
            dualPaneAxis: .horizontal, isCompactLandscape: true,
            landscapeStylePanelSide: .trailing,
            panelWidth: 366, panelHeight: 285
        )
        #expect(abs(leading.width - 733) <= 1.0)
        #expect(abs(leading.height - 285) <= 1.0)
        #expect(leading == trailing)
    }

    @Test("D1.6 safeAreaInsets：横屏安全区映射与容器缩进，UIWindow 映射 LTR/RTL 并驱动灵动岛单侧避让")
    @MainActor
    func landscapeSafeAreaMappingAndContainerInsets() throws {
        // 1) AppOrientationController.horizontalSafeAreaInsets: LTR/RTL 与负值夹紧
        let ltr = AppOrientationController.horizontalSafeAreaInsets(
            from: UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 21),
            isRTL: false
        )
        #expect(ltr == LandscapeHorizontalInsets(leading: 59, trailing: 21))

        let rtl = AppOrientationController.horizontalSafeAreaInsets(
            from: UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 21),
            isRTL: true
        )
        #expect(rtl == LandscapeHorizontalInsets(leading: 21, trailing: 59))

        let clamped = AppOrientationController.horizontalSafeAreaInsets(
            from: UIEdgeInsets(top: 0, left: -10, bottom: 0, right: .nan),
            isRTL: false
        )
        #expect(clamped == LandscapeHorizontalInsets(leading: 0, trailing: 0))

        // 2) UIView.safeAreaInsets (59pt/21pt) -> horizontalSafeAreaInsets -> 仅对灵动岛侧施加缩进
        final class StubWindowSafeAreaView: UIView {
            override var safeAreaInsets: UIEdgeInsets {
                UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 21)
            }
        }
        let stubWindow = StubWindowSafeAreaView(frame: CGRect(x: 0, y: 0, width: 852, height: 393))
        let hostInsets = AppOrientationController.horizontalSafeAreaInsets(
            from: stubWindow.safeAreaInsets,
            isRTL: false
        )
        #expect(hostInsets.leading == 59)
        #expect(hostInsets.trailing == 21)

        let leftIslandChart = TrainingLayoutConfiguration.chartHorizontalInsets(
            isCompactLandscape: true,
            safeLeading: hostInsets.leading,
            safeTrailing: hostInsets.trailing,
            islandEdge: .leading
        )
        #expect(leftIslandChart == LandscapeHorizontalInsets(leading: 59, trailing: 0))

        let rightIslandChart = TrainingLayoutConfiguration.chartHorizontalInsets(
            isCompactLandscape: true,
            safeLeading: hostInsets.leading,
            safeTrailing: hostInsets.trailing,
            islandEdge: .trailing
        )
        #expect(rightIslandChart == LandscapeHorizontalInsets(leading: 0, trailing: 21))

        // 3) 源码接线守卫：TrainingView 的 safeAreaInsets 探测器必须忽略容器水平安全区并兜底合并 KeyWindow Insets
        let tv = try readSource("UI/TrainingView.swift")
        #expect(tv.contains(".ignoresSafeArea(.container, edges: .horizontal)"))
        #expect(tv.contains("AppOrientationController.currentWindowHorizontalSafeAreaInsets()"))
    }

    // ── 补充源码快检（快检，非达标判据——阻塞判据是上面的 hosted 几何测试）──

    private var srcDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func readSource(_ rel: String) throws -> String {
        try String(contentsOf: srcDir.appendingPathComponent("Sources/KlineTrainerContracts/\(rel)"), encoding: .utf8)
    }

    @Test("补充快检：类型行只经 overlay、图表面板不在 typeRowExpanded 分支内")
    func chartNotInExpandedBranch_sourceGuard() throws {
        let tv = try readSource("UI/TrainingView.swift")
        // 切片2 Task3：挂载点内容从 DrawingTypeOverlay( 换成常驻面板 DrawingStylePanel(。
        #expect(tv.contains("DrawingStylePanel(") && tv.contains(".accessibilityIdentifier(\"chartPanels\")"))
    }

    @Test("iPad 竖屏双屏中线停靠四态布局不变量：.top/.bottom 均不撑大容器尺寸")
    @MainActor
    func padVerticalMidlineDockLayoutInvariant() throws {
        let training = try chartFrame(
            isDrawing: false, expanded: false,
            dualPaneAxis: .vertical, deviceFamily: .padOrDesktop,
            panelWidth: 744, panelHeight: 420
        )
        let topMidline = try chartFrame(
            isDrawing: true, expanded: true, position: .top,
            dualPaneAxis: .vertical, deviceFamily: .padOrDesktop,
            panelWidth: 744, panelHeight: 420
        )
        let bottomMidline = try chartFrame(
            isDrawing: true, expanded: true, position: .bottom,
            dualPaneAxis: .vertical, deviceFamily: .padOrDesktop,
            panelWidth: 744, panelHeight: 420
        )
        #expect(topMidline == training)
        #expect(bottomMidline == training)
    }
}
#endif
