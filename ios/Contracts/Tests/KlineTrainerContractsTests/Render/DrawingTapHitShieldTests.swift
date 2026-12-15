// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift
// Spec: docs/superpowers/specs/2026-07-17-drawing-tools-P1b-1a-iii-shell-interaction.md（切片1 Task2）
//     + docs/superpowers/specs/2026-07-18-drawing-tools-P1b-1a-iii-panel-redesign-design.md（切片2 Task2）
// 类型行改 overlay（不占 VStack 高度）+ 命中屏蔽：DrawingSession.shield（PanelShield 三态，面板局部坐标） +
// ChartContainerView.handleDrawingTap 拒收盾内点/pending 窗口 + TrainingView 三 PreferenceKey 上报/求交/清盾。
// 切片2 Task2：屏蔽泛化到**两个面板**（overlay ∩ 每个面板 frame），并把切片1 的 shieldRect/setShieldRect
// 整体替换为 PanelShield 三态 API（.unshielded/.pending/.rect）——「面板可见却没有屏蔽」这一危险状态
// 从类型上不可表达，取代切片1 靠 nil-preference 侥幸清盾的设计。
//
// 平台门：deactivateClearsShields / typeRowIsShieldedOverlayNotVStackMember / splitBarsCarryD19D24 /
// clearAllShieldsClearsBothPanels / shieldWindowIsFailClosed / partialGeometryNeverSettles /
// shieldInstallIsGeometricNotPositionHardcoded 是 host-pure（直构 DrawingSession、无 UIKit 类型 /
// 纯源码字符串守卫）→ host `swift test` 覆盖。其余触 ChartContainerView.Coordinator / ImageRenderer 的
// 测试 `#if canImport(UIKit)` 门仅 Catalyst/iOS 跑（codex 计划-R6-medium：host swift test 不编译这些）。
import Foundation
import CoreGraphics
import Testing
@testable import KlineTrainerContracts

// .serialized（同既有 TrainingEngineBounceWiringTests/DecelerationAnimatorBounceTests 等先例）：
// 本 suite 多个测试并发驱动 SwiftUI 渲染（ImageRenderer/曾试过的 UIHostingController），排查早期
// UIHostingController 方案抖动时怀疑过并发跨测试共享渲染上下文，改用 ImageRenderer 后未再复现，
// 但仍保留 .serialized 作为安全网（同既有先例，不给并发渲染管线留隐患）。
@MainActor
@Suite("类型行 overlay 命中屏蔽（1a-iii 切片1/2 Task2）", .serialized)
struct DrawingTapHitShieldTests {

    @Test("模型不变量（codex 计划-R3）：DrawingSession.deactivate() 清空所有面板屏蔽（退画线无残留盾）")
    func deactivateClearsShields() throws {
        let session = DrawingSession()
        session.setShield(.rect(CGRect(x: 0, y: 40, width: 390, height: 120)), panel: .lower)
        session.deactivate()
        #expect(session.shield.isEmpty)
    }

    @Test("模型不变量：clearAllShields() 清空所有面板的盾（防显式清盾时漏清某个面板留下死区）")
    func clearAllShieldsClearsBothPanels() throws {
        let session = DrawingSession()
        session.setShield(.rect(CGRect(x: 0, y: 0, width: 390, height: 80)), panel: .upper)
        session.setShield(.rect(CGRect(x: 0, y: 0, width: 390, height: 80)), panel: .lower)
        session.clearAllShields()
        #expect(session.shield.isEmpty)
    }

    @Test("盾未就位窗口 fail-closed（codex 计划-R14-F1）：面板可见但盾没算过 → 状态可表达且默认拒收")
    func shieldWindowIsFailClosed() throws {
        let s = DrawingSession()
        #expect(s.shield.isEmpty, "初始无任何面板屏蔽")
        s.setStylePanelVisible(true)
        #expect(s.shield[0] == .pending && s.shield[1] == .pending,
                "面板挂载即应把**两个**面板置 .pending（拒收窗口的唯一表达）")
        s.setShield(.unshielded, panel: .upper)
        s.setShield(.rect(CGRect(x: 0, y: 0, width: 10, height: 10)), panel: .lower)
        #expect(s.shield[0] == .unshielded)
        s.setStylePanelVisible(false)
        #expect(s.shield.isEmpty, "面板卸载即全清")
        s.setStylePanelVisible(true)
        s.clearAllShields()
        #expect(s.shield.isEmpty, "clearAllShields 全清；后续由 setStylePanelVisible/refreshShields 重新置位")
    }

    @Test("模型不变量（whole-branch fix，item4）：生命周期 onChange 现在调 setStylePanelVisible(true) 而非 clearAllShields()——即便两面板已收敛出真实值，再次调用也能把它们拉回 .pending（fail-closed 方向）")
    func setStylePanelVisibleRestoresPendingAfterSettledShields() throws {
        let s = DrawingSession()
        s.setStylePanelVisible(true)
        #expect(s.shield[0] == .pending && s.shield[1] == .pending, "面板挂载即两面板 .pending")

        // 模拟一次成功收敛的 refreshShields()：两面板都写入真实值（非 .pending）。
        s.setShield(.rect(CGRect(x: 0, y: 0, width: 10, height: 10)), panel: .upper)
        s.setShield(.unshielded, panel: .lower)
        #expect(s.shield[0] != .pending && s.shield[1] != .pending, "前置条件：确已收敛出真实值，而非仍是 .pending")

        // 生命周期事件（如 drawingModeActive/typeRowExpanded/stylePanelPosition 的 onChange）再次触发
        // setStylePanelVisible(true)——必须把两面板拉回 .pending，不是保留旧真实值，更不是变成 absent。
        s.setStylePanelVisible(true)
        #expect(s.shield[0] == .pending && s.shield[1] == .pending,
                "whole-branch fix：生命周期事件必须能把已收敛的盾拉回 .pending（fail-closed），不能是 no-op")
    }

    // ── 源码守卫（host-pure，纯字符串读取，无 UIKit 依赖）──

    private var srcDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func readSource(_ rel: String) throws -> String {
        let text = try String(contentsOf: srcDir.appendingPathComponent("Sources/KlineTrainerContracts/\(rel)"), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            guard let r = s.range(of: "//") else { return s }
            return String(s[s.startIndex..<r.lowerBound])
        }.joined(separator: "\n")
    }

    // review finding（Important，覆盖缺口）：`.overlay(alignment: .bottom)` 在 TrainingView.swift 里出现两次
    // （chartPanels 的类型行 overlay + panel(_:) 的 tradeStrip overlay），单靠 `tv.contains(...)` 认不出接错
    // 容器。用起止标记切出指定计算属性的正文，把断言锁死在正确的代码块内。
    private func extractBody(_ text: String, from startMarker: String, to endMarker: String) throws -> String {
        let start = try #require(text.range(of: startMarker)?.upperBound)
        let end = try #require(text.range(of: endMarker, range: start..<text.endIndex)?.lowerBound)
        return String(text[start..<end])
    }

    @Test("类型行改 overlay 挂载、命中屏蔽、且 overlay 带 showsTradeButtons 门（排除复盘）")
    func typeRowIsShieldedOverlayNotVStackMember() throws {
        let tv = try readSource("UI/TrainingView.swift")
        #expect(tv.contains("var chartPanels"))   // chartPanels 计算属性确实定义（未被改名/内联/删除）

        // trainingContent 主体须真引用 chartPanels——防止未来把上下面板内联回 trainingContent 或整段
        // 删掉 chartPanels 时，「.overlay 挂在正确容器」的断言仍对着一个已不被渲染的容器空转。
        let trainingContentBody = try extractBody(tv, from: "private var trainingContent: some View {", to: "private var topBar: some View {")
        #expect(trainingContentBody.contains("chartPanels"))

        // 1a-iii 切片1 Task3：chartPanels 正文抽成共享 ChartPanelsContainer（供
        // hosted 布局不变量测试复用，抽共享、不复制）——chartPanels 自身现在只是薄委托，真断言挪到
        // ChartPanelsContainer 的正文上；先确认薄委托真调用了共享容器（未被内联/复制回来）。
        let chartPanelsBody = try extractBody(tv, from: "private var chartPanels: some View {", to: "private func panel(_ id: PanelId)")
        #expect(chartPanelsBody.contains("ChartPanelsContainer("))

        // ChartPanelsContainer 正文内，唯一锚定类型行 overlay 接线：DrawingStylePanel( + 两个
        // PreferenceKey 上报/转换必须同挂在同一个 .overlay(alignment:) 块里，而不是随便一处
        // 泛 `.overlay(alignment: .bottom)`（panel(_:) 里同名但不带这些）。
        let containerBody = try extractBody(tv, from: "struct ChartPanelsContainer<Upper: View, Lower: View>: View {", to: "#if DEBUG")
        // 切片2 Task2：DrawingPanelFrameKey 改名 DrawingLowerPanelFrameKey + 新增 DrawingUpperPanelFrameKey
        // （两个面板都上报 frame，求交装两个面板的盾）。
        // 切片2 Task3：挂载点内容从 DrawingTypeOverlay( 换成 DrawingStylePanel(（常驻面板替代类型行 overlay）。
        // 切片2 Task4：alignment 随 stylePanelPosition 切（.top/.bottom），旧的固定 ".bottom" 字面量已消失。
        // D1：几何交集与偏移已下沉到 DrawingShieldGeometry，ChartPanelsContainer 委派给它。
        let shieldGeo = try readSource("Drawing/DrawingShieldGeometry.swift")
        for marker in [".overlay(alignment: stylePanelOverlayAlignment)", "stylePanelPosition == .top ? .top : .bottom", "DrawingStylePanel(", "DrawingShieldFrameKey",
                       "DrawingUpperPanelFrameKey", "DrawingLowerPanelFrameKey", "DrawingShieldGeometry.resolveStyleShields("] {
            #expect(containerBody.contains(marker))
        }
        #expect(shieldGeo.contains("offsetBy"))

        let coordIdx = try #require(containerBody.range(of: ".coordinateSpace(name: \"chart\")")?.lowerBound)
        let styleOverlayIdx = try #require(containerBody.range(of: ".overlay(alignment: stylePanelOverlayAlignment)")?.lowerBound)
        let bottomOverlayIdx = try #require(containerBody.range(of: ".overlay(alignment: .bottom)")?.lowerBound)
        let textInputIdx = try #require(containerBody.range(of: "DrawingTextInputBar(")?.lowerBound)
        #expect(coordIdx > styleOverlayIdx, ".coordinateSpace(name: \"chart\") must wrap stylePanel overlay")
        #expect(coordIdx > bottomOverlayIdx, ".coordinateSpace(name: \"chart\") must wrap bottom DrawingTextInputBar overlay")
        #expect(coordIdx > textInputIdx, ".coordinateSpace(name: \"chart\") must sit outside DrawingTextInputBar")

        // 切片2 Task2：setShieldRect 已被 PanelShield 三态 API 取代，接线断言改锚 refreshShields。
        #expect(tv.contains("refreshShields"))
        // P1b-1a-iii → P5 演进：旧 showsTradeButtons 门放开为统一画线外壳 showsDrawingShell（覆盖活跃与复盘态），
        // 且选中只读原训练线时屏蔽样式面板（!DrawingEditRouter.isReadOnlySelection(engine: engine)）。
        #expect(tv.contains("stylePanelWillBeVisible: Bool { showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine) }"))
        // 切片2 Task3：第一道盾上移到 DrawingStylePanel 根（DrawingTypeOverlay 不再自带 contentShape）。
        let dsp = try readSource("UI/DrawingStylePanel.swift")
        #expect(dsp.contains(".contentShape(Rectangle())"))
        let cc = try readSource("Render/ChartContainerView.swift")
        let ds = try readSource("Drawing/DrawingSession.swift")
        #expect(cc.contains("session.isPointShielded("))
        #expect(ds.contains("switch shield[key]") && ds.contains("switch textInputShieldStates[key]") && ds.contains("rect.contains(point)"))
    }

    @Test("到达顺序置换（codex 计划-R15-F1）：任何『几何未到齐』的中间态都不得标记收敛（fail-closed）")
    func partialGeometryNeverSettles() throws {
        // 纯状态推演：模拟 refreshShields 的开闸判据，穷举三个 frame 的到达顺序。
        func settles(overlay: Bool, upper: Bool, lower: Bool) -> Bool { overlay && upper && lower }
        let flags = [false, true]
        for o in flags { for u in flags { for l in flags {
            let complete = o && u && l
            #expect(settles(overlay: o, upper: u, lower: l) == complete,
                    "几何(overlay:\(o) upper:\(u) lower:\(l)) 的开闸判据错误 —— 部分几何开闸=裸奔窗口")
        } } }
        // 并断言判据真的写在生产代码里（D1 下沉至 DrawingShieldGeometry，双/单屏分别判齐）。
        let tv = try readSource("UI/TrainingView.swift")
        let shieldGeo = try readSource("Drawing/DrawingShieldGeometry.swift")
        #expect(tv.contains("DrawingShieldGeometry.resolveStyleShields("))
        #expect(shieldGeo.contains("guard let overlayFrame else { return .pendingAll }"))
        #expect(shieldGeo.contains("guard let upperFrame, let lowerFrame else { return .pendingAll }"),
                "refreshShields/DrawingShieldGeometry 未按『几何到齐』开闸 —— 部分几何会打开 fail-closed 窗口")
    }

    @Test("源码快检：盾用『overlay ∩ 每个面板 frame』求交装盾，且显式清盾走 clearAllShields（非逐面板漏清）")
    func shieldInstallIsGeometricNotPositionHardcoded() throws {
        let tv = try readSource("UI/TrainingView.swift")
        let shieldGeo = try readSource("Drawing/DrawingShieldGeometry.swift")
        #expect(tv.contains("refreshShields"))
        #expect(shieldGeo.contains(".intersection("))                 // 求交，而非按位置选面板
        #expect(tv.contains("DrawingUpperPanelFrameKey"))            // 上面板也上报 frame
        #expect(tv.contains("clearAllShields"))                      // 显式清盾一次清两面板
        #expect(!tv.contains("setShieldRect"))       // 切片1 的旧 API 必须整体绝迹（已被 PanelShield 三态取代）
        let cc = try readSource("Render/ChartContainerView.swift")
        let ds = try readSource("Drawing/DrawingSession.swift")
        #expect(cc.contains("session.isPointShielded("))
        #expect(ds.contains("switch shield[key]") && ds.contains("switch textInputShieldStates[key]") && ds.contains("rect.contains(point)"))
        #expect(!cc.contains("shieldRect"))                          // 旧 API 在输入层也整体绝迹
    }

    @Test("D19/D24：拆分后控件齐、无未接线键（迁自 DrawingModeBarSourceGuardTests；切片2 去长按钩子）")
    func splitBarsCarryD19D24() throws {
        let overlay = try readSource("UI/DrawingTypeOverlay.swift")
        let bottom  = try readSource("UI/DrawingModeBar.swift")   // DrawingBottomBar 与 DrawingModeBar 同文件
        #expect(overlay.contains("\"水平线\""))
        #expect(overlay.contains("\"趋势线\""))
        #expect(overlay.contains("\"通道线\""))
        #expect(overlay.contains("\"箱体\""))
        #expect(overlay.contains("\"折线\""))
        #expect(overlay.contains("\"黄金率\""))
        #expect(overlay.contains("\"波浪尺\""))
        #expect(overlay.contains("\"标注\""))
        #expect(overlay.contains("accessibilityLabel("))
        #expect(overlay.contains("accessibilityValue("))
        for stateLabel in ["\"画线态（当前工具）\"", "\"画线态（未激活）\"", "\"选择态\""] {
            #expect(overlay.contains(stateLabel), "类型行缺少三态 accessibilityValue：\(stateLabel)")
        }
        // ⭐切片2：长按卡片已被常驻面板取代 → 钩子必须消失（与 DrawingStylePanelSourceGuardTests
        //   .longPressCardRetired 同向，不再自相矛盾）。
        #expect(!overlay.contains("onLongPressType"))
        #expect(!overlay.contains("LongPressGesture"))
        // ⭐切片2 新增接线：⇅ 切上下半区（Task4 接真行为，Task3 已把按钮与回调放上）。
        #expect(overlay.contains("onTogglePosition"))
        #expect(bottom.contains("accessibilityLabel(\"类型\")"))       // ①类型键（不变）
        #expect(bottom.contains("accessibilityLabel(\"删除\")"))       // ③🗑 删除键（1b-i PR-4 接入）
        // ⚠️「删除」只准出现在**底栏**：PR-4 把它从黑名单移进正向断言时，overlay 那半边的守卫
        //    连带失效了（整支 Opus 终审 Minor-2）——类型行再冒出一个 🗑 将无人拦。单独补回。
        #expect(!overlay.contains("accessibilityLabel(\"删除\")"))
        // 类型行永远不该有 ②🔒 / ④↩ / ⑤↪ —— **这一半继续有效**，与撤销功能是否 ship 无关。
        // ⚠️ 与上面「删除」那条同一个教训：把某个键从黑名单移进正向断言时，**overlay 那半边的
        //    守卫会连带失效**（整支 Opus 终审 Minor-2 就是这么来的），所以只解禁 bottom 那一半。
        // ⚠️ 禁的是**裸字面量**而不是 `accessibilityLabel("…")` 这种带包装的串：底栏 🔒 用的是三元
        //    `accessibilityLabel(lockIsOn ? "解锁" : "锁定")`，包装串拼不出来 ⇒ 原写法对三元形态
        //    **恒真**（「锁定」那一项从来没生效过，已实测）。裸字面量连三元写法一起拦得住。
        for banned in ["锁定", "解锁", "撤销", "前进"] {
            #expect(!overlay.contains(banned), "类型行不得出现「\(banned)」键")
        }
        // 底栏那一半已随 1b-ii 全部 ship（②🔒 锁定 PR、④↩⑤↪ 本 PR），
        // 正向覆盖见 DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys。
    }
}

// ── Catalyst-gated：触 ChartContainerView.Coordinator / UIHostingController 的真路径测试 ──
// host `swift test` 不编译本段（无 UIKit）；只在 Catalyst/iOS 跑（codex 计划-R6-medium）。
#if canImport(UIKit)
import SwiftUI
import UIKit

/// 一个真 Coordinator + 真 KLineView 的最小手柄：暴露 `renderState`（供取 mainChartFrame）与
/// `handleDrawingTapForTesting`（同 ChartContainerViewDrawingSessionTests.makeRig 的模式，但只单面板）。
@MainActor
private struct DrawingChartHandle {
    let coordinator: ChartContainerView.Coordinator
    let kLineView: KLineView
    var renderState: KLineRenderState { kLineView.renderState }
    func handleDrawingTapForTesting(at point: CGPoint) { coordinator.handleDrawingTapForTesting(at: point) }
}

/// 下面板测试尺寸——与 renderAndConverge(TrainingShellLayout(...)) 的下面板 placeholder 显式同宽高，
/// 使这里独立造的 rig 与 TrainingShellLayout 里真渲染出的下面板**几何一致**（同 engine + 同 bounds
/// → RenderStateBuilder 是纯函数，两边算出同一个 viewport/mainChartFrame，无需共享同一个 Coordinator 实例）。
private let shieldTestPanelWidth: CGFloat = 390
private let shieldTestUpperPanelHeight: CGFloat = 60     // 非零：证明 chart-space 转换真减掉了上面板偏移
private let shieldTestLowerPanelHeight: CGFloat = 40     // 刻意矮：type row overlay(~44pt) 才会探进 mainChart(60%) 区
private let shieldTestLowerPanelBounds = CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestLowerPanelHeight)

/// 双高面板 fixture：上下面板都足够高，使展开的样式面板**整块**落在其中一个面板内
/// （下半区 ⇒ 只碰下面板；上半区 ⇒ 只碰上面板）。与既有 60/40 矮 fixture 分工：
///   - 矮 fixture（shieldTestUpperPanelHeight/LowerPanelHeight）：测「面板跨越两面板 ⇒ 两个盾都装」。
///   - 本 fixture：测「面板只碰一个面板 ⇒ 另一个面板必须无盾」+「切位置后旧盾必须清空（== nil，非『矮一点』）」。
/// 400 是起始值——若实测样式面板高于它，测试里的 #require 会明确报错要求调大。
private let shieldTestTallPanelHeight: CGFloat = 400

/// codex 计划-R5-F1 / R6-F1：让 Task2 阶段那个 ~44pt 的**贴底**类型行 overlay 能真正盖到
/// **上面板的可落线区**（mainChart = 面板顶部 60%）。关键几何：overlay 贴的是**整个容器**底部，所以
/// 往上探进上面板的量 = overlay高 − 下面板高——杠杆是下面板高度，不是上面板高度。
/// 正确判据：两个面板高度之和 < overlay 高度，贴底 overlay 就把上下面板整个盖满（实测校准，见 Task2 report）。
private let shieldTestShortUpperPanelHeight: CGFloat = 24
private let shieldTestShortLowerPanelHeight: CGFloat = 8

/// 一个真 Coordinator + 真 KLineView 的最小手柄，挂在**已存在的** engine 上（codex 计划-R11-F1，防跨 engine 假绿）。
/// 凡是「一个测试里同时驱动上下两个面板」的场景**必须**用它——`makeDrawingActiveChart` 每次新建 engine，
/// 二次调用会让两个 handle 绑到不同 engine。
@MainActor
private func makeChartHandle(engine: TrainingEngine, panel: PanelId, bounds: CGRect) -> DrawingChartHandle {
    let coordinator = ChartContainerView(panel: panel, engine: engine).makeCoordinator()
    let view = KLineView(frame: bounds)
    coordinator.attach(to: view)
    coordinator.rebuildRenderState(bounds: bounds)
    return DrawingChartHandle(coordinator: coordinator, kLineView: view)
}

/// 造一个「已开全局画线会话」的面板 rig（宽 reveal 窗口：count=200/tick=150/.m3 周期，
/// 避免 TrainingEngine.preview() 默认小 fixture 的 reveal 窄切片把 mid-panel 的 x 坐标判成越界，codex 计划-R6 附带教训）。
/// 切片2 Task2：加 `panel:` 参数（默认 `.lower`，保既有调用点源兼容），各 rig 工厂共用同一份接线（不复制）。
@MainActor
private func makeDrawingActiveChart(panel: PanelId = .lower, bounds: CGRect = shieldTestLowerPanelBounds) -> (DrawingChartHandle, TrainingEngine) {
    let (engine, _) = TrainingEngineBounceWiringTests.makeEngine(count: 200, tick: 150)
    engine.toggleDrawingMode()   // D42 全局会话：两面板一起武装 .horizontal（画图钮/浮动钮同一入口）
    return (makeChartHandle(engine: engine, panel: panel, bounds: bounds), engine)
}

/// 取某面板当前的**屏蔽矩形**；`.unshielded` / `.pending` 都返回 nil。
/// ⚠️断言「该面板不被屏蔽」时**不要**用 `shieldRectOf(...) == nil`——那把 `.pending`（正在 fail-closed
/// 拒收）也算成「不屏蔽」，会放过「几何未收敛却以为没事」的假绿。要证明真的开放，断言 `session.shield[k] == .unshielded`。
@MainActor
private func shieldRectOf(_ engine: TrainingEngine, _ key: Int) -> CGRect? {
    if case .rect(let r) = engine.drawingSession.shield[key] { return r }
    return nil
}

/// 差分测试第二阶段用：清掉所有盾，**并**显式标记两个面板为「几何已收敛、且确实不被覆盖」。
/// 不能用 `clearAllShields()` 代替——那会回到「无 key」，而面板此刻仍 `stylePanelVisible`，
/// 下一次 `setStylePanelVisible(true)` 或残留 `.pending` 会让 `handleDrawingTap` 继续拒收，
/// **正确实现反而让测试红**，进而诱导实施者去削弱 fail-closed。
@MainActor
private func settleWithNoShields(_ session: DrawingSession) {
    session.setShield(.unshielded, panel: .upper)
    session.setShield(.unshielded, panel: .lower)
}

/// 复盘版：ReviewFlow + 同一宽 reveal 窗口。复盘画线走浮动钮同一 toggleDrawingMode() 入口。
@MainActor
private func makeReviewDrawingActiveChart(bounds: CGRect = shieldTestLowerPanelBounds) -> (DrawingChartHandle, TrainingEngine) {
    let count = 200
    let maxTick = count - 1
    let record = TrainingEngineActionsTests.previewRecord(finalTick: maxTick)
    let engine = TrainingEngine(
        flow: ReviewFlow(record: record, startTick: 150),
        allCandles: TrainingEngineActionsTests.m3Candles(Array(repeating: 10, count: count)),
        maxTick: maxTick,
        initialTick: 150,
        initialCapital: 100_000, initialCashBalance: 100_000,
        initialUpperPeriod: .m3, initialLowerPeriod: .m3)
    engine.toggleDrawingMode()
    let coordinator = ChartContainerView(panel: .lower, engine: engine).makeCoordinator()
    let view = KLineView(frame: bounds)
    coordinator.attach(to: view)
    coordinator.rebuildRenderState(bounds: bounds)
    return (DrawingChartHandle(coordinator: coordinator, kLineView: view), engine)
}

/// 主图区内一个**真实可见 candle 上**的可落锚点（首根可见 candle 中心），同
/// ChartContainerViewDrawingSessionTests.mainChartPoint 的技巧：避免落在 overscroll 空白区被 R7 fail-closed 拒。
@MainActor
private func leftmostMainChartPoint(_ handle: DrawingChartHandle) -> CGPoint {
    let vp = handle.renderState.viewport
    let mapper = CoordinateMapper(viewport: vp, displayScale: handle.kLineView.traitCollection.displayScale)
    return CGPoint(x: mapper.indexToX(vp.startIndex), y: vp.mainChartFrame.midY)
}

/// 1a-iii 切片2 Task2：不再手抄一份 chartPanels 接线（切片1 遗留的镜像风险，reviewer 记为 Minor）。
/// 直接渲染**生产** `ChartPanelsContainer`，只把上下面板换成等尺寸占位——盾的整条链
/// （GeometryReader → PreferenceKey → refreshShields → setShield）测的就是生产那一份。
/// showsTradeButtons/isDrawingActive 直接读 engine（与生产 TrainingView 同源计算属性），不额外接参数，
/// 防「测试自己传的 mode 参数」与「engine 真实状态」两者漂移不一致的假象。
///
/// 切片2 Task3：`ChartPanelsContainer` 签名已改（去 `onLongPressType`，加 `scheme`/`stylePanelPosition`/
/// `onTogglePosition`）——本结构固定传 `stylePanelPosition: .bottom`（本 task 三个外壳都无自己的位置状态，
/// Task4 才让位置态可变）。
///
/// **真实踩坑实证（多轮排查）**：最初想用 `UIHostingController` + `layoutIfNeeded()`（同
/// DrawingBottomBarHeightTests.measuredHeight 的既有手法）驱动这棵树的 typeRowExpanded true→false 转场，
/// 依次试过：拆装两棵全新的树 / 同一 host 背后接 `@Observable` 外部开关直接改属性 / `host.rootView=`
/// 重新赋值 / 加 RunLoop spin / 加 `.serialized` 消并发——组合来回试了 8 轮 Catalyst 真机测，
/// 结果时而首次装盾断言过、collapse 断言不稳；时而两者都不稳——**没有任何一种能稳定收敛**。根因判定为：
/// 无 UIWindow 的 UIHostingController 上，SwiftUI 自身「body 重新求值→preference 收敛→onChange 触发」
/// 这条更新管线在 headless Catalyst xctest 进程里不保证同步/确定性完成，无论怎么摆 layoutIfNeeded/RunLoop
/// spin 都可能撞上竞态。改用 `ImageRenderer`（iOS 16+ 官方 headless 渲染 API，读取 `.uiImage` 即强制
/// 同步跑完整棵树的布局，明确为「离屏渲染」场景设计、不依赖 UIWindow/Scene）——每次转场都构造一个全新
/// 值 + 全新 `ImageRenderer` 强制同步渲染，不依赖任何「同一活体树背后再收敛一次」的隐含时序假设，实测稳定可重复。
/// **实测发现（Task2）**：这条「不依赖同一活体树」的性质意味着 `.onDisappear` **不会**跨两次独立渲染触发
/// （每次都是全新 view graph，从未见过上一次的树，无「消失」可言）——故差分测试的第二阶段一律用
/// `settleWithNoShields`（直接置位，不靠再渲一次 `typeRowExpanded:false` 来触发生产的 onDisappear 清盾）。
@MainActor
private struct TrainingShellLayout: View {
    let engine: TrainingEngine
    var typeRowExpanded: Bool = true

    private var showsTradeButtons: Bool { engine.flow.canBuySell() }
    private var isDrawingActive: Bool { engine.drawingSession.drawingModeActive }

    var body: some View {
        // P1b-1a-iii 回归修复：ChartPanelsContainer 现只收一个收敛后的 stylePanelVisible 参数——
        // 本壳在调用处自己算好三 bool 合取（与 TrainingView.stylePanelWillBeVisible 同一表达式）。
        ChartPanelsContainer(
            engine: engine,
            stylePanelVisible: showsTradeButtons && isDrawingActive && typeRowExpanded,
            scheme: .light,                 // 测试固定日间，避免随宿主外观漂移
            stylePanelPosition: .bottom,    // 本 task 三个外壳都不带自己的 stylePanelPosition 状态，固定传 .bottom
            style: DrawingDefaultStyle(), styleEnabled: true, toolType: .horizontal, onStyleChange: { _ in },  // 本测试不驱动样式，占位值
            onSelectTool: { _ in },                // 测试不驱动工具选择
            onTogglePosition: {},           // 测试不驱动 ⇅（Task4 的位置切换靠重新构造外壳值渲染，非回调）
            upperPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestUpperPanelHeight) },
            lowerPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestLowerPanelHeight) })
            .frame(width: shieldTestPanelWidth)
    }
}

/// 双高面板 fixture 外壳：上下面板都 `shieldTestTallPanelHeight` 高，供「面板整块落在单个面板内」的
/// 精确判据测试（不过度屏蔽 + 切位置后旧盾清空）用，见 fixture 常量注释。
@MainActor
private struct TallPanelsShellLayout: View {
    let engine: TrainingEngine
    var typeRowExpanded: Bool = true
    var stylePanelPosition: DrawingStylePanelPosition = .bottom   // Task4：位置切换靠重新构造外壳值渲染，非回调

    var body: some View {
        ChartPanelsContainer(
            engine: engine,
            stylePanelVisible: engine.flow.canBuySell() && engine.drawingSession.drawingModeActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive,
            scheme: .light,                 // 测试固定日间，避免随宿主外观漂移
            stylePanelPosition: stylePanelPosition,
            style: DrawingDefaultStyle(), styleEnabled: true, toolType: .horizontal, onStyleChange: { _ in },  // 本测试不驱动样式，占位值
            onSelectTool: { _ in },                // 测试不驱动工具选择
            onTogglePosition: {},           // 测试不驱动 ⇅（Task4 的位置切换靠重新构造外壳值渲染，非回调）
            upperPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestTallPanelHeight) },
            lowerPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestTallPanelHeight) })
            .frame(width: shieldTestPanelWidth)
    }
}

/// 矮上/极矮下面板外壳：让 Task2 阶段那个贴底类型行 overlay 把上下面板**整个盖满**（见
/// shieldTestShortUpperPanelHeight/shieldTestShortLowerPanelHeight 注释的几何推导）。
@MainActor
private struct ShortUpperShellLayout: View {
    let engine: TrainingEngine
    var typeRowExpanded: Bool = true
    var body: some View {
        ChartPanelsContainer(
            engine: engine,
            stylePanelVisible: engine.flow.canBuySell() && engine.drawingSession.drawingModeActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive,
            scheme: .light,                 // 测试固定日间，避免随宿主外观漂移
            stylePanelPosition: .bottom,    // 本 task 三个外壳都不带自己的 stylePanelPosition 状态，固定传 .bottom
            style: DrawingDefaultStyle(), styleEnabled: true, toolType: .horizontal, onStyleChange: { _ in },  // 本测试不驱动样式，占位值
            onSelectTool: { _ in },                // 测试不驱动工具选择
            onTogglePosition: {},           // 测试不驱动 ⇅（Task4 的位置切换靠重新构造外壳值渲染，非回调）
            upperPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestShortUpperPanelHeight) },
            lowerPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: shieldTestShortLowerPanelHeight) })
            .frame(width: shieldTestPanelWidth)
    }
}

/// codex R2-medium 回归复现专用外壳：上下面板高度**各自独立可配**（既有外壳都把两者锁死相等或共用同一
/// 常量），用于精确构造「样式面板高 + 16pt 竖直 padding == 容器总高」这一退化条件——此时 `.top`/`.bottom`
/// 两种 alignment 会把（未加 padding 的）样式面板 frame 摆到**同一个** CGRect（对齐边界退化成同一位置），
/// 三个 `DrawingUpperPanelFrameKey`/`DrawingLowerPanelFrameKey`/`DrawingShieldFrameKey` preference 值在
/// 切位置前后**恒不变**，三条 `onPreferenceChange` 一条都不会触发，`refreshShields()` 从此再也不会重跑（见
/// `toggleWithIdenticalGeometryEventuallySettles` 的详细复现/验证手法说明）。
@MainActor
private struct AsymmetricPanelsShellLayout: View {
    let engine: TrainingEngine
    var stylePanelPosition: DrawingStylePanelPosition = .bottom
    let upperHeight: CGFloat
    let lowerHeight: CGFloat

    var body: some View {
        ChartPanelsContainer(
            engine: engine,
            stylePanelVisible: engine.flow.canBuySell() && engine.drawingSession.drawingModeActive,
            scheme: .light,                 // 测试固定日间，避免随宿主外观漂移
            stylePanelPosition: stylePanelPosition,
            style: DrawingDefaultStyle(), styleEnabled: true, toolType: .horizontal, onStyleChange: { _ in },  // 本测试不驱动样式，占位值
            onSelectTool: { _ in },                // 测试不驱动工具选择
            onTogglePosition: {},           // 测试不驱动 ⇅（位置切换靠重新构造外壳值渲染，非回调）
            upperPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: upperHeight) },
            lowerPanel: { Color.clear.frame(width: shieldTestPanelWidth, height: lowerHeight) })
            .frame(width: shieldTestPanelWidth)
    }
}

/// `ImageRenderer`（iOS 16+/Catalyst）强制**同步**跑完整棵 SwiftUI 树的布局——官方 headless 渲染入口，
/// 明确为离屏导出（PDF/图片）场景设计，不依赖 UIWindow/Scene，读取 `.uiImage` 即触发同步渲染并等待完成。
/// 比 `UIHostingController` + `layoutIfNeeded()`/RunLoop spin 更可靠（后者在无窗口场景下多轮实测不稳，
/// 见 TrainingShellLayout 头部大注释）。每次调用都是一次独立、确定性的完整渲染——不依赖「同一活体树背后
/// 再收敛一次」的隐含时序假设。**Task2 实测澄清**：正因为每次都是全新 view graph，`.onAppear` 会按当次
/// 参数如实触发，但 `.onDisappear` **不会**跨两次独立渲染触发（没有「上一次」可供对比出「消失」）——
/// 故第二阶段若要模拟「面板已收起、盾已清」，用 `settleWithNoShields` 直接置位，不要指望再渲一次
/// `typeRowExpanded:false` 就能让生产 `.onDisappear` 帮忙清盾。
/// **不额外包一层 `.frame(height:)`**（真实踩坑：曾包了个 300pt 高的外框，SwiftUI 把只有 ~100pt 高的
/// 真实内容**垂直居中**塞进那个更高的画布，shield 的 y 坐标因此被系统性下移——`TrainingShellLayout`
/// 自己已经 `.frame(width:)` 钉了宽，高度交给 VStack 的固定高度子项自然撑出，不需要、也不能外部乱套尺寸。
@MainActor
private func renderAndConverge<V: View>(_ view: V) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    _ = renderer.uiImage
}

extension DrawingTapHitShieldTests {

    @Test("点落在样式面板 shield 内 → 不落锚、不 commit（drawings.count 不变）——面板吃触摸不穿透")
    func tapInsidePanelShieldDoesNotCommit() throws {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 480)
        let (handle, engine) = makeDrawingActiveChart(bounds: bounds)
        engine.drawingSession.setShield(.rect(CGRect(x: 0, y: 400, width: 390, height: 80)), panel: .lower)
        let before = engine.drawings.count
        handle.handleDrawingTapForTesting(at: CGPoint(x: 100, y: 440))   // 面板 shield 内一点
        #expect(engine.drawings.count == before)
    }

    @Test("点落在面板 shield 外的 K 线区 → 正常落线（屏蔽只挡面板内）")
    func tapOutsidePanelStillCommits() throws {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 480)
        let (handle, engine) = makeDrawingActiveChart(bounds: bounds)
        engine.drawingSession.setShield(.rect(CGRect(x: 0, y: 400, width: 390, height: 80)), panel: .lower)
        let before = engine.drawings.count
        handle.handleDrawingTapForTesting(at: leftmostMainChartPoint(handle))   // shield 外、可见几何内一点
        #expect(engine.drawings.count == before + 1)
    }

    @Test("真路径差分（codex 计划-R6-high）：面板 shield 覆盖的、**本可落线**的点——装盾时被拒、清盾时落线；count 与 pendingAnchors 都验")
    func shieldBlocksOtherwiseCommittingTap() throws {
        let (handle, engine) = makeDrawingActiveChart()
        // 展开真 overlay → 真 shield 装入（GeometryReader→onPreferenceChange→refreshShields→setShield 整链）。
        renderAndConverge(TrainingShellLayout(engine: engine, typeRowExpanded: true))
        let shield = try #require(shieldRectOf(engine, 1))
        let mainChart = handle.renderState.viewport.mainChartFrame   // 下面板**可落线**区（成交量/MACD 区已被既有守卫拒）
        let p = CGPoint(x: shield.midX, y: shield.midY)
        try #require(mainChart.contains(p))   // ⭐关键：采样点须落在「可落线区 ∩ shield」——否则 count 不变可能与 shield 无关（假绿）

        // ① 装盾 → 拒：count 与 pendingAnchors 均不变
        let c0 = engine.drawings.count, pend0 = engine.drawingSession.pendingAnchors.count
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0)
        #expect(engine.drawingSession.pendingAnchors.count == pend0)

        // ② 清盾 → 同一点落线：证明①的差别确由 shield 造成（非该点本就不可落 / 非死区）。
        // Task2 实测发现（migration-matrix 缺口）：原稿这里再渲一次 `typeRowExpanded:false` 期望
        // 生产 `.onDisappear` 帮忙清盾——但 `renderAndConverge` 每次都是全新 view graph，`.onDisappear`
        // 跨两次独立渲染不会触发（见 TrainingShellLayout / renderAndConverge 头部大注释），盾会停在
        // `.rect` 原值上，`#expect(... == nil)` 会假红。改用 `settleWithNoShields`（同新增
        // upperPanelShieldBlocksOtherwiseCommittingTap 的第二阶段手法）。
        settleWithNoShields(engine.drawingSession)
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0 + 1)
    }

    @Test("复盘负向（codex 计划-R4-medium）：复盘态（showsTradeButtons==false）即便 drawingModeActive，也**不装 overlay、不装盾**——复盘图表点不被吞")
    func reviewModeInstallsNoOverlayNoShield() throws {
        let (handle, engine) = makeReviewDrawingActiveChart()
        renderAndConverge(TrainingShellLayout(engine: engine, typeRowExpanded: true))
        #expect(engine.drawingSession.shield.isEmpty)                // 复盘不装盾
        let before = engine.reviewDrawings.count                     // 复盘提交路径 = reviewDrawings（routeDrawingCommit）
        handle.handleDrawingTapForTesting(at: leftmostMainChartPoint(handle))   // 复盘图表点正常（不被吞）
        #expect(engine.reviewDrawings.count == before + 1)
    }

    // P1b-1a-iii 回归修复（HIGH，codex adversarial review，6a84fa5 引入）：TrainingView 不可渲染
    // （无 renderable 宿主），故本测试不驱动真实 TrainingView 生命周期 onChange，而是直接模拟旧 bug
    // 制造出的模型态——三个生命周期 onChange 曾无条件调用 `setStylePanelVisible(true)`，即便样式面板
    // 在复盘态根本不会挂载（showsTradeButtons==false，overlay 从不出现）。一旦两面板卡在 `.pending`，
    // 复盘态没有任何 onPreferenceChange 会再触发 `ChartPanelsContainer.refreshShields()` 来解开它
    // （面板从未挂载，没有 GeometryReader 上报新 frame）——`ChartContainerView.handleDrawingTap` 读到
    // `.pending` 恒拒收，reviewDrawings 永久停止增长。本测试证明：①危害是真实的（两面板 `.pending` 时
    // 复盘 tap 被拒收，与 reviewModeInstallsNoOverlayNoShield 的「无 key 时正常放行」形成对照）；
    // ②`clearAllShields()`（即 TrainingView.syncPanelShields() 在 `stylePanelWillBeVisible == false`
    // 分支所做的事）确实是解除死锁的闸门——同一点在清盾后能落线。
    @Test("回归复现（P1b-1a-iii HIGH，6a84fa5）：复盘态两面板若卡在 .pending，tap 被永久拒收；clearAllShields() 后同点能落线")
    func reviewModePendingShieldsBlockTapUntilCleared() throws {
        let (handle, engine) = makeReviewDrawingActiveChart()
        let p = leftmostMainChartPoint(handle)
        // 复现旧 bug：模拟三个生命周期 onChange 曾经无条件调用的 setStylePanelVisible(true)——复盘态
        // 样式面板从不挂载，没有任何后续 onPreferenceChange 能重新触发 refreshShields() 来解开它。
        engine.drawingSession.setStylePanelVisible(true)
        #expect(engine.drawingSession.shield[0] == .pending && engine.drawingSession.shield[1] == .pending)
        let before = engine.reviewDrawings.count
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.reviewDrawings.count == before, ".pending 窗口内竟落了线 —— 未复现出回归本应有的拒收")
        // 修复后 syncPanelShields() 在 stylePanelWillBeVisible == false 时改调 clearAllShields()——
        // 同一点应恢复可落线，证明危害确由残留 .pending 造成、且清盾正是解除它的闸门。
        engine.drawingSession.clearAllShields()
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.reviewDrawings.count == before + 1, "clearAllShields() 后同一点仍落不了线 —— 拒收未被正确解除")
    }

    @Test("盾泛化真路径（trade-safety）：overlay 高到跨越上下两面板 → **两个**面板各自装盾，上面板不再裸奔")
    func tallOverlayShieldsBothPanels() throws {
        let (_, engine) = makeDrawingActiveChart()
        // 下面板仅 40pt 高、上面板 60pt；样式面板（类型行 + 5 组参数）必然高于 40pt → 必跨进上面板。
        renderAndConverge(TrainingShellLayout(engine: engine, typeRowExpanded: true))
        let lower = try #require(shieldRectOf(engine, 1), "下面板盾缺失")
        let upper = try #require(shieldRectOf(engine, 0),
                                 "上面板盾缺失 —— overlay 已探进上面板却无盾 = 点面板会在上半 K 线误落线")
        #expect(!lower.isEmpty && !upper.isEmpty)
        // 盾是**该面板局部**坐标：上面板盾必须贴着上面板底边（overlay 从下往上探进来的那一截），
        // 而不是原封不动的 chart 空间坐标（后者会把偏移一起带进来、挡错地方）。
        #expect(upper.maxY <= shieldTestUpperPanelHeight + 0.5)
    }

    @Test("收起态：无 overlay → 两面板都无盾（基础清盾，**不算**不过度屏蔽的证据）")
    func collapsedOverlayInstallsNoShield() throws {
        let (_, engine) = makeDrawingActiveChart()
        renderAndConverge(TrainingShellLayout(engine: engine, typeRowExpanded: false))
        // whole-branch fix（item9）：不用 shieldRectOf(...) == nil —— 那正是本文件 :237-238 自己禁止的
        // 反模式，`.pending`（正在 fail-closed 拒收）也会让 shieldRectOf 返回 nil，与「真的没有屏蔽」混为一谈。
        // 断言 shield.isEmpty 才证明真的没有任何 key（同 reviewModeInstallsNoOverlayNoShield 的做法）。
        #expect(engine.drawingSession.shield.isEmpty)
    }

    @Test("不过度屏蔽（codex 计划-R1-F1）：面板**可见且完全落在下面板内**时，上面板必须无盾、且上半 K 线照常落线")
    func visibleLowerOnlyOverlayLeavesUpperUnshielded() throws {
        // ⭐codex 计划-R1-F1：原稿这条用 typeRowExpanded:false（根本没 overlay）→ **空测试**：
        //   一个「只要有可见 overlay 就连上面板一起装盾」的错误实现照样能过，上半 K 线死区测不出来。
        //   必须让 overlay **真的可见**、且**整块落在下面板内**，才能证明「交到谁才挡谁」。
        // 故用双高面板 fixture（上下都 tallPanelHeight），下半区面板整块装得下。
        let (upperHandle, engine) = makeDrawingActiveChart(
            panel: .upper, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true))

        let lower = try #require(shieldRectOf(engine, 1), "下半区时下面板必须有盾")
        // 前提自检：面板必须**真的装得下**在下面板内——否则本测试退化成「跨面板」场景、又变空测。
        try #require(lower.height < shieldTestTallPanelHeight,
                     "样式面板高于 fixture 面板高度 → 请调大 shieldTestTallPanelHeight（先打印实测高度，别猜）")
        #expect(engine.drawingSession.shield[0] == .unshielded,
                "上面板未处于 .unshielded（可能是 .pending 或被装了盾） —— overlay 明明没碰到上面板，属过度屏蔽（上半 K 线会出现死区）")
        // 差分正向：上半 K 线真能落线（光断言 shield==nil 不够，要证明「点得下去」）。
        let c0 = engine.drawings.count
        upperHandle.handleDrawingTapForTesting(at: leftmostMainChartPoint(upperHandle))
        #expect(engine.drawings.count == c0 + 1, "上半 K 线落不了线 —— 存在看不见的屏蔽")
    }

    @Test("上面板差分（trade-safety）：上面板被盾覆盖的、**本可落线**的点——装盾时被拒、清盾时落线")
    func upperPanelShieldBlocksOtherwiseCommittingTap() throws {
        // ⭐codex 计划-R5-F1/R6-F1（whole-branch fix：几何说明改述现状）：overlay 现在是常驻样式面板
        //   DrawingStylePanel（类型行 + 5 组参数整体），远高于早期仅类型行的 ~44pt，且贴底对齐。
        //   往上探进上面板的量 = overlay高 − 下面板高——用极矮的上/下面板 fixture，使两者高度之和
        //   < overlay 高度，贴底 overlay 就把上下面板整个盖满。fixture 数值（24/8）仍成立，几何原理不变。
        let (handle, engine) = makeDrawingActiveChart(panel: .upper,
                                                      bounds: CGRect(x: 0, y: 0,
                                                                     width: shieldTestPanelWidth,
                                                                     height: shieldTestShortUpperPanelHeight))
        renderAndConverge(ShortUpperShellLayout(engine: engine, typeRowExpanded: true))
        let shield = try #require(shieldRectOf(engine, 0), "上面板必须有盾")
        // 采样点取「盾 ∩ 可落线区」的真实交集中点——不盲取 shield.midY。
        let hit = shield.intersection(handle.renderState.viewport.mainChartFrame)
        try #require(!hit.isNull && !hit.isEmpty,
                     """
                     盾与上面板可落线区无交集 → fixture 几何不成立（非产品缺陷，别去改产品或放松断言）。
                     几何：贴底 overlay 往上探进上面板的量 = overlay高 − 下面板高；上面板可落线区是其顶部 60%。
                     修法：继续调小 shieldTestShortLowerPanelHeight（首选）与 shieldTestShortUpperPanelHeight，
                     直到两者之和 < 实测 overlay 高度。绝不是调大。
                     排查先打印：shield=\(shield) mainChart=\(handle.renderState.viewport.mainChartFrame)
                     """)
        let p = CGPoint(x: hit.midX, y: hit.midY)
        let c0 = engine.drawings.count
        let pend0 = engine.drawingSession.pendingAnchors.count
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0)
        #expect(engine.drawingSession.pendingAnchors.count == pend0)
        // 清盾 → **同一点**落线：证明上面那次被拒确由盾造成（非该点本就不可落）。
        settleWithNoShields(engine.drawingSession)
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0 + 1)
    }

    @Test("窗口期差分（codex 计划-R14-F1）：stylePanelVisible 且盾未收敛 → 本可落线的点被拒；收敛后同点落线")
    func tapRefusedWhileShieldsUnsettled() throws {
        let (handle, engine) = makeDrawingActiveChart()
        let p = leftmostMainChartPoint(handle)
        engine.drawingSession.setStylePanelVisible(true)      // 面板刚挂载 → 两面板 .pending
        let c0 = engine.drawings.count
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0, ".pending 窗口内竟落了线 —— fail-closed 未生效")
        settleWithNoShields(engine.drawingSession)            // 几何收敛且该面板不被覆盖
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0 + 1, "收敛后同点仍落不了线 → 拒收范围过大（面板外也被吞）")
    }

    // ⚠️命名与范围（codex 计划-R2-F2）：本测试验的是**第二道盾（输入层）**的边界——
    //   `handleDrawingTapForTesting` 绕过 SwiftUI 命中测试，**证明不了** contentShape 那道盾。
    //   故函数名带 `InputLayer`，别让后来人把它读成「第一道盾已覆盖」。
    @Test("透明外边距不进**输入层**盾（codex 计划-R1-F2）：面板可见外接矩形**之外**的 8pt 空隙里点一下 → 正常落线，不是死条")
    func transparentGutterOutsideVisiblePanelStillCommits_inputLayer() throws {
        let (handle, engine) = makeDrawingActiveChart()
        renderAndConverge(TrainingShellLayout(engine: engine, typeRowExpanded: true))
        let shield = try #require(shieldRectOf(engine, 1))
        // 盾左缘之外 4pt（落在左侧 8pt 透明边距带内，且位于左零槽基线的最左可见 K 线区内）——用户看到的是「图表」，就该能画线。
        let p = CGPoint(x: shield.minX - 4, y: shield.midY)
        try #require(handle.renderState.viewport.mainChartFrame.contains(p),
                     "采样点必须落在可落线区，否则本测试无意义（假绿）")
        let c0 = engine.drawings.count
        handle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c0 + 1,
                "面板可见边缘外的透明边距被算进了盾 → 图表上有看不见的死条")
    }

    @Test("上半区（镜像）盾（精确判据）：面板整块落在上面板内 → 上面板有盾贴顶边、下面板盾 == nil")
    func topPositionShieldsUpperPanelOnly() throws {
        let (lowerHandle, engine) = makeDrawingActiveChart(
            panel: .lower, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .top))

        let upper = try #require(shieldRectOf(engine, 0), "上半区时上面板必须有盾")
        // 前提自检：面板必须真的装得下在上面板内，否则退化成跨面板场景、本测试失去意义。
        try #require(upper.height < shieldTestTallPanelHeight,
                     "样式面板高于 fixture 面板高度 → 调大 shieldTestTallPanelHeight（先打印实测，别猜）")
        // 顶边对齐：盾顶边 == 上面板顶边 + 8pt 离屏边距（spec §2.3「类型行顶边贴上半 K 线顶边」）。
        #expect(abs(upper.minY - 8) <= 0.5, "盾未贴上面板顶边（期望 8pt 边距，实测 \(upper.minY)）")
        // ⭐精确判据：下面板完全没有盾（不是「矮一点」）。
        #expect(engine.drawingSession.shield[1] == .unshielded, "下面板未处于 .unshielded = 过度屏蔽或未收敛")
        let c0 = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: leftmostMainChartPoint(lowerHandle))
        #expect(engine.drawings.count == c0 + 1, "下半 K 线落不了线 —— 面板在上半区却挡住了下面板")

        // ⭐codex 计划-R10-F2：光断言「上面板有盾 + minY≈8」证明不了 §4.4 的「点面板空隙不落线」——
        //   一个尺寸过小/错位的上面板盾照样满足这两条，而可见面板下方大片区域仍会穿透并 autosave 幽灵线。
        //   必须补上面板的真差分：盾内可落线点 → 装盾时被拒、清盾后落线。
        // ⭐codex 计划-R11-F1：必须挂在同一个 engine 上，用 makeChartHandle 复用已渲染、已被断言的那个 engine。
        let upperHandle = makeChartHandle(
            engine: engine, panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        let upperHit = upper.intersection(upperHandle.renderState.viewport.mainChartFrame)
        try #require(!upperHit.isNull && !upperHit.isEmpty,
                     "上面板盾与其可落线区无交集 → 盾尺寸/位置不对，点面板会在上半 K 线误落线")
        let p = CGPoint(x: upperHit.midX, y: upperHit.midY)
        let c1 = engine.drawings.count
        let pend1 = engine.drawingSession.pendingAnchors.count
        upperHandle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c1, "上半区面板内的点竟落了线 = 幽灵线（§4.4「点面板空隙不落线」违规）")
        #expect(engine.drawingSession.pendingAnchors.count == pend1)
        settleWithNoShields(engine.drawingSession)   // 清盾并回到已收敛态
        upperHandle.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == c1 + 1, "清盾后同一点仍落不了线 → 上面那次被拒与盾无关（假绿）")
    }

    @Test("⇅ 切位置后旧盾精确清零：下半区 → 上半区，下面板盾必须 == nil，且旧盾位置能重新落线")
    func togglingPositionClearsStaleShieldExactly() throws {
        let (lowerHandle, engine) = makeDrawingActiveChart(
            panel: .lower, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        // ① 复用同一 live ImageRenderer 实例（保留 ChartPanelsContainer @State stylePanelChartFrame），
        //    先渲染下半区：下面板有盾、上面板无盾。记下旧盾中点，稍后拿它做差分。
        let renderer = ImageRenderer(content: TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .bottom))
        renderer.scale = 1
        _ = renderer.uiImage
        let oldShield = try #require(shieldRectOf(engine, 1), "下半区时下面板必须有盾")
        // 实测发现（同 upperPanelShieldBlocksOtherwiseCommittingTap 的既有教训）：本 fixture 下盾是
        // 贴底 400pt 面板的下半段，raw shield.mid 落在 mainChart(60%) 之外——采样点须取「盾 ∩ 可落线区」
        // 的真实交集中点，不盲取 shield.midY，否则前置 #require 天然假红/假绿。
        let oldHit = oldShield.intersection(lowerHandle.renderState.viewport.mainChartFrame)
        try #require(!oldHit.isNull && !oldHit.isEmpty,
                     "下面板盾与其可落线区无交集 → fixture 几何不成立，本测试证明不了任何事（假绿）")
        let pInOldShield = CGPoint(x: oldHit.midX, y: oldHit.midY)
        let c0 = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: pInOldShield)
        #expect(engine.drawings.count == c0, "装盾时该点竟然落了线 —— 盾没生效，后续差分无意义")

        // ② 模拟 TrainingView.onChange(of: stylePanelPosition) 先置两面板 .pending，
        //    再在同一 live 容器切到上半区：下面板盾必须精确清零，且同一个点首击立刻落线。
        engine.drawingSession.setStylePanelVisible(true)
        renderer.content = TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .top)
        _ = renderer.uiImage
        #expect(engine.drawingSession.shield[1] == .unshielded, "切到上半区后下面板未回到 .unshielded = stale shield 死区")
        #expect(shieldRectOf(engine, 0) != nil, "切到上半区后上面板必须装盾")
        lowerHandle.handleDrawingTapForTesting(at: pInOldShield)
        #expect(engine.drawings.count == c0 + 1, "旧盾位置首击仍落不了线 —— 残留屏蔽（下半 K 线死区）")

        // ③ 切换波浪尺在下面板连续点 3 下（首击就点在原底栏盾中点），均须零吞点直接落锚并提交波浪尺。
        DrawingEditRouter.selectOrToggleTool(.wave, engine: engine)
        let vp = lowerHandle.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: lowerHandle.kLineView.traitCollection.displayScale)
        let waveY2 = abs(pInOldShield.y - (vp.mainChartFrame.minY + 24)) > 15
            ? (vp.mainChartFrame.minY + 24) : (vp.mainChartFrame.maxY - 24)
        let waveP2 = CGPoint(x: mapper.indexToX(vp.startIndex + min(4, max(0, vp.visibleCount - 1))), y: waveY2)
        let waveP3 = CGPoint(x: mapper.indexToX(vp.startIndex + min(8, max(0, vp.visibleCount - 1))), y: vp.mainChartFrame.midY)
        let countBeforeWave = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: pInOldShield)
        #expect(engine.drawingSession.pendingAnchors.count == 1, "⇅ 切到上方后，下面板波浪尺首击被吞")
        lowerHandle.handleDrawingTapForTesting(at: waveP2)
        #expect(engine.drawingSession.pendingAnchors.count == 2, "波浪尺第 2 击被吞")
        lowerHandle.handleDrawingTapForTesting(at: waveP3)
        #expect(engine.drawings.count == countBeforeWave + 1 && engine.drawings.last?.toolType == .wave,
                "波浪尺第 3 击后应提交波浪尺，无吞点死区")
    }

    /// codex R2-medium：`.pending` 唯一的解锁路径是三条 `onPreferenceChange`，而 SwiftUI 只在**新值≠旧值**
    /// 时才回调它们。切 `stylePanelPosition`（.top⇄.bottom）在「样式面板高 + 16pt 竖直 padding == 容器总高」
    /// 时（大字号 / iPad / 横屏可达）——未加 padding 的样式面板 frame 在两种 alignment 下算出**同一个**
    /// CGRect（贴顶 8pt 与贴底 8pt 的对齐边界退化成同一位置），而 `upperPanelChartFrame`/`lowerPanelChartFrame`
    /// 本就与 `stylePanelPosition` 无关、恒不变——三个 preference 值切位置前后**全都不变**，三条
    /// `onPreferenceChange` 一条都不会触发，`refreshShields()` 从此再也不会重跑；`TrainingView.syncPanelShields()`
    /// 在切位置的同一次状态转换里已把两面板摁进 `.pending`，于是永久卡住（`ChartContainerView.handleDrawingTap`
    /// 对 `.pending` 恒拒收，画线永久失效，直到某个无关的布局事件恰好再触发一次收敛）。
    ///
    /// **复现/验证手法**（与本文件其余测试的关键差异）：既有 `renderAndConverge` 每次都构造全新
    /// `ImageRenderer`（全新 view graph），`ChartPanelsContainer` 的 `@State`
    /// （`upperPanelChartFrame`/`lowerPanelChartFrame`/`stylePanelChartFrame`）**不会**跨调用存活——每次都是
    /// 「从 nil 变成非 nil」，onPreferenceChange 必然触发，天然测不出这条 bug（`.pending` 的死锁恰恰依赖同一个
    /// 容器实例的旧值与新值数值相同）。改用**同一个** `ImageRenderer` 实例、只重新赋值 `.content`——独立实测
    /// 验证过三件事（细节见 task report「codex R2 fix」小节）：①`.content` 重新赋值确实保留 view 身份/`@State`
    /// （`onAppear` 不会重复触发，与 `renderAndConverge` 每次触发一次形成对照）；②`onPreferenceChange` 确实只在
    /// 数值真变化时才回调（数值相同则不回调，与生产行为一致，这才是本 bug 能被复现的前提）；③`.task(id:)`
    /// **在本地 Xcode 26.6 上**单次 `.uiImage()` 调用内就能同步跑完，可在同一个 hosted 测试方法里直接
    /// 断言其效果。⚠️CI 修复（跨 Xcode 版本收敛护栏）：CI 的 macos-15 老 Xcode 上这条「单次渲染=task(id:)
    /// 已跑完」的假设不成立（真实 CI 报错：切 `.top` 后三个断言全灭，shield 仍 `.pending`）——`.task(id:)`
    /// 挂在 MainActor 协作式调度器上，一次 `.uiImage` 是否连带把已入队但尚未执行的 Task 一并跑完，取决于
    /// SwiftUI/Swift-Concurrency 运行时版本，不是 API 契约保证的一部分。步骤③改成有界循环反复读
    /// `.uiImage` 直至收敛（每次访问都是 `ImageRenderer` 官方保证的一次全新同步渲染，给调度器再一次机会），
    /// 不改用 RunLoop 硬 spin（本文件头大注释已实测证伪：无 UIWindow 场景下对这类收敛不可靠）。见步骤③内联注释。
    ///
    /// fixture 高度（**实测打印，非猜测**）：`DrawingStylePanel` 在 `shieldTestPanelWidth=390` 下的未加 padding
    /// 内容高度实测 = 209pt（与既有 `togglingPositionClearsStaleShieldExactly` 等测试独立测得的同一份几何一致）；
    /// 容器 divider 实测高度 = 1pt。退化条件要求容器总高 == 209+16(2×8pt 竖直 padding) == 225pt——本测试选
    /// `upperHeight=30 / lowerHeight=194`（30+1(divider)+194=225），使样式面板整块横跨两面板（上面板只留顶部
    /// 8pt 未被盖到、下面板只留底部 8pt 未被盖到），上面板那 8pt 缝隙落在其 mainChart（顶部60%）区内、可用来做
    /// 「面板外仍能落线」的真差分。
    @Test("codex R2-medium 回归：⇅ 切位置若测出**相同**样式面板几何，两面板必须仍能从 .pending 收敛，面板外的点仍可落线")
    func toggleWithIdenticalGeometryEventuallySettles() throws {
        let upperHeight: CGFloat = 30
        let lowerHeight: CGFloat = 194   // 30 + 1(divider) + 194 = 225 = 209(面板内容实测高) + 16(2×8pt padding)
        let (engine, _) = TrainingEngineBounceWiringTests.makeEngine(count: 200, tick: 150)
        engine.toggleDrawingMode()

        // ① 首次渲染（.bottom）：正常收敛，样式面板整块横跨两面板 → 两面板均非 .pending。
        let renderer = ImageRenderer(content: AsymmetricPanelsShellLayout(
            engine: engine, stylePanelPosition: .bottom, upperHeight: upperHeight, lowerHeight: lowerHeight))
        renderer.scale = 1
        _ = renderer.uiImage
        try #require(shieldRectOf(engine, 0) != nil, "上面板必须有盾 —— fixture 未达到跨面板退化条件，需重新实测 DrawingStylePanel 内容高度")
        try #require(shieldRectOf(engine, 1) != nil, "下面板必须有盾 —— 同上")

        // 上面板未被盖到的顶部 8pt 缝隙（局部坐标，见 shieldRectOf(engine,0) 的 minY≈8）落在其 mainChart 内——
        // 用它证明「样式面板外的点仍可落线」（不是死区、也不是穿透幽灵线）。
        let upperHandle = makeChartHandle(
            engine: engine, panel: .upper, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: upperHeight))
        let vp = upperHandle.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: upperHandle.kLineView.traitCollection.displayScale)
        let gapPoint = CGPoint(x: mapper.indexToX(vp.startIndex), y: 2)
        try #require(vp.mainChartFrame.contains(gapPoint), "采样点须落在可落线区，否则本测试证明不了任何事（假绿）")

        let c0 = engine.drawings.count
        upperHandle.handleDrawingTapForTesting(at: gapPoint)
        #expect(engine.drawings.count == c0 + 1, "首次渲染后、面板缝隙的点竟落不了线 —— fixture 未达预期，后续差分无意义")

        // 存下①收敛态的真实盾几何（供③a 复现「收敛器重算后的结果」）——**必须在②置 .pending 之前存**，
        // 否则 setStylePanelVisible(true) 后 shieldRectOf 返回 nil（.pending 无 rect）。
        let settledUpperRect = shieldRectOf(engine, 0)!
        let settledLowerRect = shieldRectOf(engine, 1)!
        try #require(!settledUpperRect.contains(gapPoint), "gapPoint 应在①的上面板盾外（否则①就落不了线，前提矛盾）")

        // ② 模拟 TrainingView.syncPanelShields() 在「切 stylePanelPosition」这同一次状态转换里已做的事——
        // 把两面板摁进 .pending（这正是生产代码在 .onChange(of: stylePanelPosition) 里无条件触发的效果）。
        engine.drawingSession.setStylePanelVisible(true)
        #expect(engine.drawingSession.shield[0] == .pending && engine.drawingSession.shield[1] == .pending)
        let c1 = engine.drawings.count
        upperHandle.handleDrawingTapForTesting(at: gapPoint)
        #expect(engine.drawings.count == c1, ".pending 窗口内竟落了线 —— fail-closed 前提都不成立，后续差分无意义")

        // ③ 收敛验证——**不依赖 SwiftUI 渲染时序**（CI 修复 R2，见下）。
        //    ⚠️为什么不再「渲染 .top 后断言 shield 已自动收敛」：那条路唯一的执行者是 ChartPanelsContainer
        //    的 `.task(id:)`，而 `.task(id:)` 是 MainActor 协作式调度器上的异步 continuation——headless
        //    `ImageRenderer` 的一次 `.uiImage()` 是否连带把它跑完，**不是 API 契约保证的**，实测跨 Xcode
        //    版本不同：本地 26.6 单次渲染即收敛，CI macos-15 老 Xcode 上单次、甚至 20 次反复渲染都不收敛
        //    （shield 恒 `.pending`，3 断言全灭）。这不是产品 bug（`.task(id:)` 机制真机验过、生产正常），
        //    是「测试赌了未文档化的渲染→异步任务同步 flush」。故把③拆成两条**都不碰渲染时序**的证据：
        //
        //    ③a 行为契约（host 纯逻辑）：`.pending` 是**可被替换的过渡态、不是死状态**——一旦收敛器（生产里
        //       的 `.task(id:)`→`refreshShields()`）跑起来，用缓存几何写 `.rect`/`.unshielded`，`.pending`
        //       即被换掉、面板外的点恢复可落线。这里直接调 `setShield`（refreshShields 的下游写入，同一批
        //       internal API）复现「收敛器执行后」的效果，证明状态机本身能走出 `.pending`。
        //    ③b 接线守卫（源码静态）：证 ChartPanelsContainer 上**两条 `.task(id:)` 真实存在**——即「几何不变
        //       转场也有独立收敛触发器」这条生产接线在（见下方 taskIdConvergenceTriggersAreWired 守卫）。
        //    ③a 证收敛逻辑正确、③b 证触发器已接线，合起来 == 原「渲染后自动收敛」的意图，且在任何 Xcode 上稳。
        //    ①② 保留（「渲染后立即读盾」不依赖异步 task，旧 Xcode 亦稳）。

        // ③a：模拟收敛器（生产 `.task(id:)`→`refreshShields()`）执行——把上面板恢复成①测得的**同一个**
        //     真实交集盾 `.rect`（`gapPoint` 在①时即落在该 rect 外、可落线，故恢复同值后仍在盾外）。
        //     这证明 `.pending` 是**可被替换的过渡态**：收敛器一跑，面板即从 `.pending` 回到真实盾几何，
        //     面板外的点恢复可落线——不是永久卡死的死状态。
        engine.drawingSession.setShield(.rect(settledUpperRect), panel: .upper)   // ②之前存下的①收敛态盾
        engine.drawingSession.setShield(.rect(settledLowerRect), panel: .lower)
        #expect(engine.drawingSession.shield[0] != .pending, "收敛器执行后上面板仍 .pending —— 状态机走不出 .pending")
        #expect(engine.drawingSession.shield[1] != .pending, "收敛器执行后下面板仍 .pending —— 同上")
        let c2 = engine.drawings.count
        upperHandle.handleDrawingTapForTesting(at: gapPoint)
        #expect(engine.drawings.count == c2 + 1, "收敛后面板缝隙的点仍落不了线 —— 画线在这一退化几何下永久失效")
    }

    /// ③b（CI 修复 R2）：几何不变的 ⇅ 转场，`.pending` 的**唯一**独立收敛触发器是 ChartPanelsContainer 上
    /// 挂在 `stylePanelPosition` / `stylePanelVisible` 上的两条 `.task(id:)`（onPreferenceChange 在几何不变时
    /// 一条都不触发，见生产大注释）。这条守卫钉死两条 `.task(id:)` 接线存在——删任一条，几何不变转场就会
    /// 永久卡 `.pending`（画线死区）。源码静态断言，不依赖任何运行时/Xcode 版本。
    @Test("codex R2-medium 接线守卫：ChartPanelsContainer 挂了 .task(id: stylePanelPosition) 与 .task(id: stylePanelVisible) 双收敛触发器")
    func taskIdConvergenceTriggersAreWired() throws {
        let tv = try readSource("UI/TrainingView.swift")
        #expect(tv.contains(".task(id: stylePanelPosition) { refreshShields() }"),
                "缺 .task(id: stylePanelPosition) —— 几何不变时切上/下半区会永久卡 .pending")
        #expect(tv.contains(".task(id: landscapeStylePanelSide) { refreshShields() }"),
                "缺 .task(id: landscapeStylePanelSide) —— 几何不变时切横屏左右半区会永久卡 .pending")
        #expect(tv.contains(".task(id: stylePanelVisible) { refreshShields() }"),
                "缺 .task(id: stylePanelVisible) —— 几何不变时切面板可见性会永久卡 .pending")
        #expect(tv.contains(".id(stylePanelShieldIdentity)")
                && tv.contains("usesHorizontalSideDock ? AnyHashable(landscapeStylePanelSide) : AnyHashable(stylePanelPosition)"),
                "缺 .id(stylePanelShieldIdentity) —— GeometryReader 仅原点改变时可能不重测导致旧半区残留盾")
        #expect(tv.contains(".onGeometryChange(for: CGRect.self)"),
                "缺 .onGeometryChange(for: CGRect.self) —— 样式面板在 chart 坐标系内平移未触发盾重算")
    }

    @Test("P1c-6 5A：折线落第 1 锚进入草稿隐藏浮动面板并释放盾（原盾区可自由落第 2 锚），退出草稿后恢复面板与盾")
    func polylineDraftHidesStylePanelAndClearsShieldsThenRestoresOnExit() throws {
        let (lowerHandle, engine) = makeDrawingActiveChart(
            panel: .lower, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        engine.beginDrawingSession(tool: .polyline)
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .bottom))

        let initialShield = try #require(shieldRectOf(engine, 1), "进入草稿前（选中 .polyline 但未落锚）下面板应有盾")
        let inShield = initialShield.intersection(lowerHandle.renderState.viewport.mainChartFrame)
        try #require(!inShield.isNull && !inShield.isEmpty)
        let shieldedPoint = CGPoint(x: inShield.midX, y: inShield.midY)

        // 1) 草稿态落第 1 锚（在盾外区）→ isPolylineDraftActive == true → 面板隐藏、两面板清盾
        lowerHandle.handleDrawingTapForTesting(at: CGPoint(x: 30, y: 30))
        #expect(engine.drawingSession.isPolylineDraftActive == true)
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .bottom))
        #expect(engine.drawingSession.shield.isEmpty, "5A：折线画制期间必须隐藏面板并清盾")

        // 原来被面板遮挡的点此刻可自由落第 2 锚
        lowerHandle.handleDrawingTapForTesting(at: shieldedPoint)
        #expect(engine.drawingSession.pendingAnchors.count == 2)

        // 2) 取消草稿退出 4 键态 → 面板与盾立即恢复
        DrawingEditRouter.cancelPolylineDraft(engine: engine)
        #expect(engine.drawingSession.isPolylineDraftActive == false)
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .bottom))
        #expect(shieldRectOf(engine, 1) != nil, "退出折线草稿后应按 typeRowExpanded 恢复面板与盾")
    }

    @Test("P3 11 工具类型行 6+5 两行紧凑布局与屏蔽罩：390pt/430pt 不溢出（高 <= 86pt），展开态下屏蔽罩完整覆盖，且文字参数与输入条可用")
    func elevenToolOverlayTwoRowsFit390And430AndKeepShields() throws {
        // 1) Intrinsic 宽度不超出 390pt 窄屏可用容器宽 374pt，且 6+5 两行紧凑高 <= 86pt
        let intrinsicRenderer = ImageRenderer(
            content: DrawingTypeOverlay(
                activeTool: .text,
                isDrawMode: true,
                onSelectTool: { _ in },
                onTogglePosition: {}
            ).fixedSize()
        )
        intrinsicRenderer.scale = 1
        let intrinsicImage = try #require(intrinsicRenderer.uiImage)
        #expect(intrinsicImage.size.width <= 374, "11 工具 6+5 类型行 intrinsic 宽超出 390pt 容器可用宽 374pt: \(intrinsicImage.size.width)")
        #expect(intrinsicImage.size.height <= 86, "11 工具 6+5 类型行应为紧凑两行（高 <= 86pt），实测 \(intrinsicImage.size.height)")

        // 2) 在 390pt (374pt 容器) 与 430pt (414pt 容器) 宽度下均保持高度 <= 86pt
        for (containerWidth, tool) in [(CGFloat(374), DrawingToolType.text), (CGFloat(414), DrawingToolType.timeRuler)] {
            let r = ImageRenderer(
                content: DrawingTypeOverlay(
                    activeTool: tool,
                    isDrawMode: true,
                    onSelectTool: { _ in },
                    onTogglePosition: {}
                ).frame(width: containerWidth)
            )
            r.scale = 1
            let img = try #require(r.uiImage)
            #expect(img.size.height <= 86, "宽 \(containerWidth) 下高度应 <= 86pt，实测 \(img.size.height)")
        }

        // 3) 11 工具面板展开态（选 .text 时切入 DrawingTextStyleParams）下对下面板屏蔽罩完整覆盖且不穿透
        let (lowerHandle, engine) = makeDrawingActiveChart(
            panel: .lower, bounds: CGRect(x: 0, y: 0, width: shieldTestPanelWidth, height: shieldTestTallPanelHeight))
        engine.beginDrawingSession(tool: .text)
        renderAndConverge(TallPanelsShellLayout(engine: engine, typeRowExpanded: true, stylePanelPosition: .bottom))
        let lowerShield = try #require(shieldRectOf(engine, 1), "11 工具展开态下面板应产生屏蔽罩")
        #expect(lowerShield.height >= 80, "屏蔽罩高度异常偏小：\(lowerShield)")
        let tapInside = CGPoint(x: lowerShield.midX, y: lowerShield.midY)
        let beforeCount = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: tapInside)
        #expect(engine.drawings.count == beforeCount)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)

        // 4) 新工具在 DrawingStyleParams 中可正常渲染，且字号可见性与 Matrix 一致
        for newTool in [DrawingToolType.cycle, .fib, .timeRuler] {
            let paramsRenderer = ImageRenderer(
                content: DrawingStyleParams(
                    style: DrawingDefaultStyle(),
                    enabled: true,
                    toolType: newTool,
                    scheme: .light,
                    onChange: { _ in }
                ).frame(width: 374)
            )
            paramsRenderer.scale = 1
            let paramsImg = try #require(paramsRenderer.uiImage)
            #expect(paramsImg.size.height > 20, "\(newTool) 参数面板应正常渲染")
        }
        for (scheme, enabled) in [(AppColorScheme.light, true), (.dark, false)] {
            let textParamsRenderer = ImageRenderer(
                content: DrawingTextStyleParams(
                    style: DrawingTextDefaultStyle(),
                    enabled: enabled,
                    scheme: scheme,
                    onChange: { _ in }
                ).frame(width: 374)
            )
            textParamsRenderer.scale = 1
            let img = try #require(textParamsRenderer.uiImage)
            #expect(img.size.height > 40, "DrawingTextStyleParams 应正常渲染 (\(scheme), enabled=\(enabled))")
        }
        let inputBarRenderer = ImageRenderer(
            content: DrawingTextInputBar(
                text: .constant("示例标注"),
                isKeyboardFocused: .constant(false),
                onSubmitText: {},
                onDismissTap: {}
            ).frame(width: 374)
        )
        inputBarRenderer.scale = 1
        let inputImg = try #require(inputBarRenderer.uiImage)
        #expect(inputImg.size.height > 20, "DrawingTextInputBar 应正常渲染")
        #expect(DrawingStyleAvailability.uiLineSubTypeEnabled(.straight, toolType: .cycle) == false)
        #expect(DrawingStyleAvailability.uiLineSubTypeEnabled(.straight, toolType: .fib) == false)
        #expect(DrawingStyleAvailability.uiLineSubTypeEnabled(.straight, toolType: .timeRuler) == false)
        #expect(DrawingStyleAvailability.uiLabelModeEnabled(.show, lineSubType: .straight, toolType: .cycle) == true)
        #expect(DrawingStyleAvailability.uiLabelModeEnabled(.show, lineSubType: .straight, toolType: .fib) == true)
        #expect(DrawingStyleAvailability.uiLabelModeEnabled(.show, lineSubType: .straight, toolType: .timeRuler) == false)
        #expect(DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .cycle) == true)
        #expect(DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .fib) == true)
        #expect(DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .timeRuler) == false)
    }

    @Test("D1.6 loupeShield：放大镜活跃态隐藏样式面板时释放屏蔽盾，结束放大镜后恢复屏蔽盾")
    @MainActor
    func loupeSuppressionClearsAndRestoresShield() throws {
        let (_, engine) = makeDrawingActiveChart(
            panel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 734, height: 280)
        )
        _ = engine.togglePaneMode(for: .lower)

        func makeContainer(suppressed: Bool) -> some View {
            ChartPanelsContainer(
                engine: engine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: .bottom,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .trend,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                dualPaneAxis: .horizontal,
                isCompactLandscape: true,
                landscapeStylePanelSide: .trailing,
                suppressStylePanelForLoupe: suppressed,
                upperPanel: { Color.clear.frame(width: 734, height: 280) },
                lowerPanel: { Color.clear.frame(width: 734, height: 280) }
            )
            .frame(width: 734)
        }

        // 未被放大镜抑制时：下面板存在 .rect 屏蔽盾
        renderAndConverge(makeContainer(suppressed: false))
        #expect(shieldRectOf(engine, 1) != nil)

        // 放大镜活跃抑制面板期间：清空屏蔽盾，无隐形拦截区
        renderAndConverge(makeContainer(suppressed: true))
        #expect(engine.drawingSession.shield.isEmpty)

        // 退出放大镜后：重新恢复 .rect 屏蔽盾
        renderAndConverge(makeContainer(suppressed: false))
        #expect(shieldRectOf(engine, 1) != nil)
    }

    @Test("D1.6.2 landscape dual-pane auto-dodge dock switching and loupe suppression converge both shields fail-closed")
    @MainActor
    func d162LandscapeDualPaneAutoDodgeAndLoupeShieldConvergence() throws {
        let (_, engine) = makeDrawingActiveChart(
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 360, height: 280)
        )

        func makeDualContainer(side: DrawingLandscapeDockSide, suppressed: Bool) -> some View {
            ChartPanelsContainer(
                engine: engine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: .bottom,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .trend,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                dualPaneAxis: .horizontal,
                isCompactLandscape: true,
                landscapeStylePanelSide: side,
                suppressStylePanelForLoupe: suppressed,
                upperPanel: { Color.clear.frame(width: 360, height: 280) },
                lowerPanel: { Color.clear.frame(width: 360, height: 280) }
            )
            .frame(width: 721, height: 280)
        }

        // Docked .trailing (after left-pane touch): right pane (.lower, key 1) shielded, left pane (.upper, key 0) unshielded.
        renderAndConverge(makeDualContainer(side: .trailing, suppressed: false))
        #expect(engine.drawingSession.shield[0] == .unshielded)
        #expect(shieldRectOf(engine, 1) != nil)

        // Switch to .leading (after right-pane touch): old half clears to .unshielded, left pane gets .rect shield.
        renderAndConverge(makeDualContainer(side: .leading, suppressed: false))
        #expect(shieldRectOf(engine, 0) != nil)
        #expect(engine.drawingSession.shield[1] == .unshielded)

        // Loupe active on horizontal dual pane suppresses style panel and clears shields across both panes.
        let shouldSuppress = DrawingStylePanelLayout.shouldSuppressForLoupe(
            isCompactLandscape: true,
            drawingModeActive: engine.drawingSession.drawingModeActive,
            isLoupeActive: true,
            paneMode: engine.paneMode,
            dualPaneAxis: .horizontal
        )
        #expect(shouldSuppress)
        renderAndConverge(makeDualContainer(side: .leading, suppressed: shouldSuppress))
        #expect(engine.drawingSession.shield.isEmpty)

        // Release loupe restores .leading shield cleanly without stale opposite shield.
        renderAndConverge(makeDualContainer(side: .leading, suppressed: false))
        #expect(shieldRectOf(engine, 0) != nil)
        #expect(engine.drawingSession.shield[1] == .unshielded)
    }

    @Test("D2a iPad 竖屏双屏中线停靠切换（.bottom ⇄ .top）：切走后旧半区完全解禁，下面板顶部 1/5 不留隐形死区")
    @MainActor
    func padVerticalMidlineDockPositionSwitchLeavesNoLowerTopDeadZone() throws {
        let (_, engine) = makeDrawingActiveChart(
            panel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 768, height: 420)
        )

        func makePadContainer(position: DrawingStylePanelPosition) -> some View {
            ChartPanelsContainer(
                engine: engine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .padOrDesktop,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                upperPanel: { Color.clear.frame(width: 768, height: 420) },
                lowerPanel: { Color.clear.frame(width: 768, height: 420) }
            )
            .frame(width: 768, height: 841)
        }

        // 1. Docked in lower panel (.bottom -> top edge of lower panel midline).
        renderAndConverge(makePadContainer(position: .bottom))
        #expect(engine.drawingSession.shield[0] == .unshielded)
        let lowerShield = try #require(shieldRectOf(engine, 1))
        #expect(lowerShield.minY <= 20, "When docked on lower midline, shield protects lower panel's top band")

        // 2. Flip to upper panel (.top -> bottom edge of upper panel midline): lower panel MUST have zero shield.
        renderAndConverge(makePadContainer(position: .top))
        #expect(engine.drawingSession.shield[1] == .unshielded, "Lower panel top 1/5 must be completely unshielded after flip")
        let upperShield = try #require(shieldRectOf(engine, 0))
        #expect(upperShield.maxY >= 380, "Upper panel midline shield sits near upper panel bottom")
    }

    @Test("D2a iPad 竖屏双屏折线草稿隐藏(.bottom)->完成显出(.top) 与 横竖旋转切换：无下面板顶部 1/8 残盾死区")
    @MainActor
    func padPolylineHideToShowAndAxisSwitchClearsStaleLowerTopShield() throws {
        let (_, engine) = makeDrawingActiveChart(
            panel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 744, height: 420)
        )

        func makePadContainer(
            visible: Bool,
            position: DrawingStylePanelPosition,
            axis: DualPaneLayoutAxis,
            width: CGFloat,
            height: CGFloat
        ) -> some View {
            ChartPanelsContainer(
                engine: engine,
                stylePanelVisible: visible,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .polyline,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .padOrDesktop,
                dualPaneAxis: axis,
                isCompactLandscape: false,
                upperPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) },
                lowerPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            )
            .frame(width: width, height: height)
        }

        // 1. Visible at .bottom (protects top edge of lower panel).
        renderAndConverge(makePadContainer(visible: true, position: .bottom, axis: .vertical, width: 744, height: 841))
        #expect(shieldRectOf(engine, 1) != nil)
        #expect(engine.drawingSession.shield[0] == .unshielded)

        // 2. Enter polyline draft (overlay hidden, position already flipped to .top) -> shields cleared completely.
        renderAndConverge(makePadContainer(visible: false, position: .top, axis: .vertical, width: 744, height: 841))
        #expect(engine.drawingSession.shield.isEmpty)

        // 3. Finish polyline (overlay re-mounts at .top) -> upper panel has shield, lower panel MUST remain .unshielded (zero top 1/8 dead zone).
        renderAndConverge(makePadContainer(visible: true, position: .top, axis: .vertical, width: 744, height: 841))
        #expect(engine.drawingSession.shield[1] == .unshielded, "Stale .bottom stylePanelChartFrame must never shield lower panel after polyline finish")
        #expect(shieldRectOf(engine, 0) != nil)

        // 4. Switch axis landscape (.horizontal) -> portrait (.vertical) with AnyLayout -> vertical shields settle cleanly without cross-axis corruption.
        renderAndConverge(makePadContainer(visible: true, position: .top, axis: .horizontal, width: 1133, height: 600))
        renderAndConverge(makePadContainer(visible: true, position: .top, axis: .vertical, width: 744, height: 841))
        #expect(engine.drawingSession.shield[1] == .unshielded)
        let settledUpperShield = try #require(shieldRectOf(engine, 0))
        #expect(settledUpperShield.maxY <= 421)
    }

    @Test("D2a 非零顶部顶栏偏移下，iPad 竖屏中线停靠与 iPhone 贴顶屏蔽盾必须对齐 chart 坐标空间")
    @MainActor
    func padVerticalMidlineDockShieldAlignsUnderNonZeroTopHeader() throws {
        let lowerBounds = CGRect(x: 0, y: 0, width: 744, height: 500)
        let (lowerHandle, engine) = makeDrawingActiveChart(panel: .lower, bounds: lowerBounds)

        func makeHostedContainer(
            targetEngine: TrainingEngine,
            deviceFamily: AppDeviceFamily,
            position: DrawingStylePanelPosition,
            width: CGFloat,
            panelHeight: CGFloat,
            headerHeight: CGFloat
        ) -> some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: headerHeight)
                ChartPanelsContainer(
                    engine: targetEngine,
                    stylePanelVisible: true,
                    scheme: .light,
                    stylePanelPosition: position,
                    style: DrawingDefaultStyle(),
                    styleEnabled: true,
                    toolType: .horizontal,
                    onStyleChange: { _ in },
                    onSelectTool: { _ in },
                    onTogglePosition: {},
                    deviceFamily: deviceFamily,
                    dualPaneAxis: .vertical,
                    isCompactLandscape: false,
                    upperPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) },
                    lowerPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                )
                .frame(width: width, height: panelHeight * 2 + 1)
            }
            .frame(width: width, height: headerHeight + panelHeight * 2 + 1)
        }

        // 1. iPad .bottom under a 110pt non-zero top header: shield sits cleanly at lower panel top edge.
        renderAndConverge(makeHostedContainer(
            targetEngine: engine,
            deviceFamily: .padOrDesktop,
            position: .bottom,
            width: 744,
            panelHeight: 500,
            headerHeight: 110
        ))
        #expect(engine.drawingSession.shield[0] == .unshielded)
        let lowerShield = try #require(shieldRectOf(engine, 1))
        #expect(lowerShield.minY <= 12)
        #expect(lowerShield.maxY < 290)

        let vp = lowerHandle.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: lowerHandle.kLineView.traitCollection.displayScale)
        let tapX = mapper.indexToX(vp.startIndex)
        let pointBelowToolbar = CGPoint(x: tapX, y: lowerShield.maxY + 14)
        try #require(vp.mainChartFrame.contains(pointBelowToolbar))
        let count0 = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: pointBelowToolbar)
        #expect(engine.drawings.count == count0 + 1, "点在 .bottom 工具栏紧下方不应存在向下偏移的隐形屏蔽死区")

        // 2. iPad .top under the same 110pt top header: upper shield stays inside upper panel, lower top 1/8 is open.
        renderAndConverge(makeHostedContainer(
            targetEngine: engine,
            deviceFamily: .padOrDesktop,
            position: .top,
            width: 744,
            panelHeight: 500,
            headerHeight: 110
        ))
        #expect(engine.drawingSession.shield[1] == .unshielded)
        let upperShield = try #require(shieldRectOf(engine, 0))
        #expect(upperShield.maxY <= 500.5)
        #expect(upperShield.minY >= 200)

        let pointInLowerTopBand = CGPoint(x: tapX, y: max(vp.mainChartFrame.minY + 10, 40))
        try #require(vp.mainChartFrame.contains(pointInLowerTopBand))
        let count1 = engine.drawings.count
        lowerHandle.handleDrawingTapForTesting(at: pointInLowerTopBand)
        #expect(engine.drawings.count == count1 + 1, "工具栏切到 .top 后下面板顶部 1/8 必须可落线")

        // 3. iPhone .top under a 100pt top header: upper shield hugs top edge (minY <= 12).
        let (_, phoneEngine) = makeDrawingActiveChart(
            panel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 390, height: 340)
        )
        renderAndConverge(makeHostedContainer(
            targetEngine: phoneEngine,
            deviceFamily: .phone,
            position: .top,
            width: 390,
            panelHeight: 340,
            headerHeight: 100
        ))
        let phoneUpperShield = try #require(shieldRectOf(phoneEngine, 0))
        #expect(phoneUpperShield.minY <= 12)
    }

    @Test("D2a 非零顶部顶栏偏移下，DrawingTextInputBar 屏蔽盾对齐 chart 坐标空间")
    @MainActor
    func textInputBarShieldAlignsUnderNonZeroTopHeader() throws {
        let (_, engine) = makeDrawingActiveChart(
            panel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 744, height: 420)
        )

        let view = VStack(spacing: 0) {
            Color.clear.frame(height: 110)
            ChartPanelsContainer(
                engine: engine,
                stylePanelVisible: false,
                scheme: .light,
                stylePanelPosition: .bottom,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .text,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                showsTextInputBar: true,
                deviceFamily: .padOrDesktop,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                bottomBarHeight: 43,
                upperPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) },
                lowerPanel: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            )
            .frame(width: 744, height: 841)
        }
        .frame(width: 744, height: 951)

        renderAndConverge(view)
        let textShield = try #require(engine.drawingSession.textInputShields[1])
        #expect(textShield.maxY <= 420.5)
        #expect(textShield.height >= 35)
    }

    @Test("R1 单屏竖屏自动避让 .bottom ⇄ .top 清除对侧残盾且顶部停靠让出 SinglePanePeriodBar 高度")
    @MainActor
    func singlePanePortraitAutoDodgeAndTopClearanceShieldMatchesVisibleCard() throws {
        // 1. Single-pane .upper (.bottom <-> .top) with self-consistent test fixture bar height = 36
        //    (production uses SinglePanePeriodBarMetrics.height: 30 portrait / 24 compactLandscape).
        let (handle, singleEngine) = makeDrawingActiveChart(
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 390, height: 560)
        )
        _ = singleEngine.togglePaneMode(for: .upper)
        let fixtureBarHeight: CGFloat = 36

        func makeSingleContainer(position: DrawingStylePanelPosition) -> some View {
            ChartPanelsContainer(
                engine: singleEngine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .phone,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                singlePanePeriodBarHeight: fixtureBarHeight,
                upperPanel: { Color.clear.frame(width: 390, height: 524) },
                lowerPanel: { Color.clear.frame(width: 390, height: 524) }
            )
            .frame(width: 390, height: 560)
        }

        renderAndConverge(makeSingleContainer(position: .bottom))
        let bottomShield = try #require(shieldRectOf(singleEngine, 0))
        #expect(bottomShield.maxY >= 500 && bottomShield.minY > 240)

        var lastPanelSize: CGSize?
        handle.coordinator.onDrawingTouchPoint = { _, _, size in
            lastPanelSize = size
        }
        handle.handleDrawingTapForTesting(at: leftmostMainChartPoint(handle))
        #expect(lastPanelSize == CGSize(width: 390, height: 560))

        renderAndConverge(makeSingleContainer(position: .top))
        let topShield = try #require(shieldRectOf(singleEngine, 0))
        // `upperPanel` starts at y = fixtureBarHeight (36) in `"chart"` coords, so clearing `SinglePanePeriodBar`
        // + 8pt vertical margin places the card at y = 44 in `"chart"` => `minY == 8` inside `upperPanel` with zero clipping.
        #expect(abs(topShield.minY - 8.0) <= 1.0,
                "Top-docked single-pane shield must sit 8pt below upperPanel top (clearing 36pt bar), got \(topShield.minY)")
        #expect(abs(topShield.height - bottomShield.height) <= 1.0,
                "Cleared top card must not overlap/clip behind SinglePanePeriodBar (top=\(topShield.height) vs bottom=\(bottomShield.height))")
        // Previous bottom area must no longer be shielded when panel flipped to .top.
        #expect(!topShield.contains(CGPoint(x: 195, y: 500)))

        // 2. iPhone portrait dual-pane (.vertical) flip .bottom <-> .top clears opposite pane to .unshielded.
        let (_, phoneDualEngine) = makeDrawingActiveChart(
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 390, height: 280)
        )
        func makePhoneDualContainer(position: DrawingStylePanelPosition) -> some View {
            ChartPanelsContainer(
                engine: phoneDualEngine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .phone,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                upperPanel: { Color.clear.frame(width: 390, height: 280) },
                lowerPanel: { Color.clear.frame(width: 390, height: 280) }
            )
            .frame(width: 390, height: 561)
        }

        renderAndConverge(makePhoneDualContainer(position: .bottom))
        #expect(phoneDualEngine.drawingSession.shield[0] == .unshielded)
        #expect(shieldRectOf(phoneDualEngine, 1) != nil)

        renderAndConverge(makePhoneDualContainer(position: .top))
        #expect(phoneDualEngine.drawingSession.shield[1] == .unshielded)
        #expect(shieldRectOf(phoneDualEngine, 0) != nil)
    }

    @Test("iPad 竖屏（双屏/全屏单屏）样式面板保持紧凑宽度且支持左右贴边切换不留旧侧残盾")
    @MainActor
    func padPortraitCompactWidthAndHorizontalSideToggleClearsOldShield() throws {
        // 1. iPad portrait dual-pane (.vertical, 744x841)
        let (_, dualEngine) = makeDrawingActiveChart(
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 744, height: 420)
        )
        func makePadDualContainer(
            position: DrawingStylePanelPosition,
            side: DrawingLandscapeDockSide
        ) -> some View {
            ChartPanelsContainer(
                engine: dualEngine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .padOrDesktop,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                padPortraitStylePanelSide: side,
                onTogglePadPortraitHorizontalSide: {},
                upperPanel: { Color.clear.frame(width: 744, height: 420) },
                lowerPanel: { Color.clear.frame(width: 744, height: 420) }
            )
            .frame(width: 744, height: 841)
        }

        renderAndConverge(makePadDualContainer(position: .bottom, side: .leading))
        #expect(dualEngine.drawingSession.shield[0] == .unshielded)
        let dualLeadingShield = try #require(shieldRectOf(dualEngine, 1))
        #expect(dualLeadingShield.width <= 364, "iPad portrait dual card must stay compact, got \(dualLeadingShield.width)")
        #expect(dualLeadingShield.minX <= 20, "Leading side lock must hug left edge, got minX=\(dualLeadingShield.minX)")
        #expect(!dualLeadingShield.contains(CGPoint(x: 700, y: dualLeadingShield.midY)))

        renderAndConverge(makePadDualContainer(position: .bottom, side: .trailing))
        let dualTrailingShield = try #require(shieldRectOf(dualEngine, 1))
        #expect(dualTrailingShield.width <= 364)
        #expect(dualTrailingShield.maxX >= 724, "Trailing side lock must hug right edge, got maxX=\(dualTrailingShield.maxX)")
        #expect(!dualTrailingShield.contains(CGPoint(x: 40, y: dualTrailingShield.midY)))

        // 2. iPad portrait single-pane full-screen (744x841, SinglePanePeriodBar = 36)
        let (_, singleEngine) = makeDrawingActiveChart(
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 744, height: 841)
        )
        _ = singleEngine.togglePaneMode(for: .upper)
        func makePadSingleContainer(
            position: DrawingStylePanelPosition,
            side: DrawingLandscapeDockSide
        ) -> some View {
            ChartPanelsContainer(
                engine: singleEngine,
                stylePanelVisible: true,
                scheme: .light,
                stylePanelPosition: position,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                deviceFamily: .padOrDesktop,
                dualPaneAxis: .vertical,
                isCompactLandscape: false,
                singlePanePeriodBarHeight: 36,
                padPortraitStylePanelSide: side,
                onTogglePadPortraitHorizontalSide: {},
                upperPanel: { Color.clear.frame(width: 744, height: 805) },
                lowerPanel: { Color.clear.frame(width: 744, height: 805) }
            )
            .frame(width: 744, height: 841)
        }

        renderAndConverge(makePadSingleContainer(position: .top, side: .leading))
        let singleTopLeading = try #require(shieldRectOf(singleEngine, 0))
        #expect(singleTopLeading.width <= 364, "iPad portrait single card must stay compact, got \(singleTopLeading.width)")
        #expect(singleTopLeading.minX <= 20)
        #expect(abs(singleTopLeading.minY - 8.0) <= 1.0, "Top-docked card must clear SinglePanePeriodBar, got minY=\(singleTopLeading.minY)")
        #expect(!singleTopLeading.contains(CGPoint(x: 700, y: singleTopLeading.midY)))

        renderAndConverge(makePadSingleContainer(position: .top, side: .trailing))
        let singleTopTrailing = try #require(shieldRectOf(singleEngine, 0))
        #expect(singleTopTrailing.width <= 364)
        #expect(singleTopTrailing.maxX >= 724)
        #expect(!singleTopTrailing.contains(CGPoint(x: 40, y: singleTopTrailing.midY)))
    }
}
#endif
