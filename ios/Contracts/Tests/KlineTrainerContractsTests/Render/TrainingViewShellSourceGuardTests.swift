// Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift
// Spec: split-addendum §4.1.1/§4.1.3 + §4.3-1,2,2b（D26/R22-high 交易安全谓词拆分 + 交易边界 R3-high）。
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("TrainingView 外壳结构守卫：谓词拆分 / 浮动钮 review-only / 交易边界")
struct TrainingViewShellSourceGuardTests {
    private var srcDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func source(_ rel: String) throws -> String {
        let text = try String(contentsOf: srcDir.appendingPathComponent(rel), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line); guard let r = s.range(of: "//") else { return s }
            return String(s[s.startIndex..<r.lowerBound])
        }.joined(separator: "\n")
    }
    private let tv = "Sources/KlineTrainerContracts/UI/TrainingView.swift"

    @Test("P5 统一外壳：移除浮动铅笔钮，showsDrawingShell 统一门控画线外壳与 activePanel 高亮")
    func predicateSplit() throws {
        let code = try source(tv)
        #expect(code.contains("showsDrawingShell: Bool { showsTradeButtons || engine.flow.mode == .review }"))
        #expect(!code.contains("showsFloatingDrawingTool"))
        #expect(!code.contains("DrawingToolFloatingView"))
        // activePanel 高亮谓词保留 showsTradeButtons || review（否则训练下丢下单目标高亮）
        #expect(code.contains("showsActivePanelHighlight: Bool { showsTradeButtons || engine.flow.mode == .review }"))
    }

    @Test("P5 底栏共享：DrawingBottomBar 与 PolylineDraftBottomBar 统一挂载在 showsDrawingShell && isDrawingActive 下")
    func floatingRetiredBarWired() throws {
        let code = try source(tv)
        #expect(code.contains("画图"))                            // 入口钮 label
        #expect(code.contains("退出"))                            // 退出画线 label
        let shellBranch = try slice(code, from: "if showsDrawingShell && isDrawingActive {", to: "TradeActionBar(")
        #expect(shellBranch.contains("DrawingBottomBar("))
        #expect(shellBranch.contains("PolylineDraftBottomBar("))
        #expect(code.contains("} else if showsTradeButtons {"))
        #expect(code.contains("} else if showsReviewControls {"))
    }

    @Test("画线底栏改用单行 DrawingBottomBar，不再在 VStack 直接塞两行 DrawingModeBar")
    func drawingBottomBarWiredSingleRow() throws {
        let code = try source(tv)
        // 底栏 swap 分支用 DrawingBottomBar（单行）
        #expect(code.contains("DrawingBottomBar("))
        // 不再把两行 DrawingModeBar 作为 VStack 成员塞进 trainingContent（改 overlay，见 Task 2）
        #expect(!code.contains("DrawingModeBar(typeRowExpanded"))
    }

    @Test("四个互斥 swap 底栏（TradeActionBar/DrawingBottomBar/PolylineDraftBottomBar/ReviewControlBar）在竖屏与横屏分别共享同一个 BottomBarMetrics 高度（D1.6.1）")
    func threeBottomBarsShareFixedHeightConstant() throws {
        // 曾经指望「三者共享同一套 intrinsic 配方（buttonStyle/controlSize/padding 逐项照抄）天然等高」，
        // 但 Catalyst 真机测量证伪：内容量不同（图标 vs 图标+多文案按钮），配方相同不保证测出来的高度相同。
        // 现改为四者都显式钉同一个 BottomBarMetrics.height(isCompactLandscape:) 常量；任一侧以后被改动/漏钉，本测试即失败。
        let trade = try source("Sources/KlineTrainerContracts/UI/TradeActionBar.swift")
        let drawing = try source("Sources/KlineTrainerContracts/UI/DrawingModeBar.swift")
        let review = try source("Sources/KlineTrainerContracts/UI/ReviewControlBar.swift")
        #expect(trade.contains(".frame(height: BottomBarMetrics.height(isCompactLandscape: false))"), "TradeActionBar 竖屏未钉 BottomBarMetrics.height(isCompactLandscape: false)")
        #expect(trade.contains(".frame(height: BottomBarMetrics.height(isCompactLandscape: true))"), "LandscapeSymmetricBottomBar 未钉 BottomBarMetrics.height(isCompactLandscape: true)")
        #expect(drawing.contains(".frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))"), "DrawingBottomBar/PolylineDraftBottomBar 未钉 BottomBarMetrics.height(isCompactLandscape:)")
        #expect(review.contains(".frame(height: BottomBarMetrics.height(isCompactLandscape: false))"), "ReviewControlBar 竖屏未钉 BottomBarMetrics.height(isCompactLandscape: false)")
    }

    @Test("D1.6.1: TrainingView 横屏隐藏 NavBar/StatusBar 并接管底部安全区")
    func compactLandscapeHidesNavBarAndManagesBottomSafeArea() throws {
        let code = try source(tv)
        #expect(code.contains(".toolbar(layoutConfig.isCompactLandscape ? .hidden : .automatic, for: .navigationBar)"))
        #expect(code.contains(".statusBarHidden(layoutConfig.isCompactLandscape)"))
        #expect(code.contains(".ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])"))
        #expect(code.contains("bottomSafeInset: landscapeBottomSafeInset"))
    }

    @Test("交易边界：清 tradeStrip + overlay 门控 + onConfirm 经 TradeConfirmGuard.apply（窄锚定）")
    func tradeBoundary() throws {
        let code = try source(tv)
        #expect(code.contains("onChange(of: engine.drawingSession.drawingModeActive)"))
        // onChange 必须**无条件清 tradeStrip**（codex plan-R6/R9-high）——两个方向都清，不能只 `if active`，
        // 否则陈旧 tradeStrip 跨 round-trip 幸存 → 退出后 remount，同 tick/period 下放行旧请求成交。
        // 要求**精确无条件签名** `{ _, _ in`（codex plan-R11-high）：既拒 `_, active in`，也拒
        // `{ _, _ in if engine.drawingSession.drawingModeActive { … } }` 这种换条件的「只进画线清」——
        // 提取闭包体到首个 `}`，断言**根本没有 `if`**（任一 `if` 都意味着条件清，即漏了退出方向）。
        let ocStart = try #require(code.range(of: "onChange(of: engine.drawingSession.drawingModeActive) { _, _ in"),
                                   "onChange 必须是无条件闭包 { _, _ in }（进/出画线都清 tradeStrip）")
        let ocTail = String(code[ocStart.upperBound...])
        let ocEnd = try #require(ocTail.range(of: "}"), "找不到 onChange 闭包结尾")
        let ocBody = String(ocTail[..<ocEnd.lowerBound])
        #expect(ocBody.contains("tradeStrip = nil"))
        #expect(!ocBody.contains("if "))                 // 闭包体无任何条件 → 两个方向都清（不止某个 if 分支）
        // 同步纵深（codex rebased-R1-high）：唯一 UI 开/关入口 toggleDrawing() 必须**同步**清 tradeStrip，
        // 不能只靠会被 SwiftUI coalesce 的 onChange（drawingModeActive 一次 update 内 false→true→false 时 onChange 不触发）。
        let tdStart = try #require(code.range(of: "func toggleDrawing() {"), "找不到 toggleDrawing()")
        let tdTail = String(code[tdStart.upperBound...])
        let tdEnd = try #require(tdTail.range(of: "engine.toggleDrawingMode()"), "toggleDrawing 应调 toggleDrawingMode")
        let tdBody = String(tdTail[..<tdEnd.lowerBound])
        #expect(tdBody.contains("tradeStrip = nil"))     // 在调 engine.toggleDrawingMode() **之前**同步清
        // TradeBox overlay 挂载条件带 !drawingModeActive 纵深门控——**锚定到真实挂载条件**
        // （紧跟 showsTradeButtons，即 TradeBoxView 分支），不是文件里某处出现（codex plan-R5-high）。
        #expect(code.contains("showsTradeButtons, !engine.drawingSession.drawingModeActive,"))
        // 窄锚定（codex plan-R3-high）：performTrade 必须包在 apply 的 onProceed 闭包里，
        // 不是「文件里某处出现 apply」——取 onConfirm 起到 performTrade 的片段，断言 apply 在其中且
        // performTrade 出现在 onProceed: 之后（真挂在转换的成交分支上，unused helper 满足不了）。
        // 取 onConfirm 闭包整体（onConfirm: 到它的闭合 `},`），在这个片段里做强断言。
        let confirmStart = try #require(code.range(of: "onConfirm: { shares in"), "找不到 onConfirm 闭包（结构漂移）")
        let after = String(code[confirmStart.upperBound...])
        let confirmEnd = try #require(after.range(of: "},"), "找不到 onConfirm 闭包结尾")
        let body = String(after[..<confirmEnd.lowerBound])
        #expect(body.contains("TradeConfirmGuard.apply("))
        // apply 必须收**真实**的 drawingModeActive（codex plan-R5-high）——防 `drawingModeActive: false`
        // 硬编码/陈旧值绕过：pure 测试与「恰一次」都拦不住这种，唯有断言实参本身。
        #expect(body.contains("drawingModeActive: engine.drawingSession.drawingModeActive"))
        // periodTickStillValid 必须来自**真实** tradeStripStillValid(...)（codex plan-R11-high）——
        // 防硬编码 `periodTickStillValid: true` 复活过期 tick/period 的确认。
        #expect(body.contains("periodTickStillValid: tradeStripStillValid(capturedPeriod: strip.period"))
        // 唯一性 + 位置（codex plan-R4-high）：performTrade 在 onConfirm 里**恰出现一次**，且**就在 onProceed 闭包内**——
        // 杜绝「apply(onProceed:{}) 空转后又无条件 performTrade」的绕过。
        #expect(body.components(separatedBy: "performTrade(").count - 1 == 1)   // 恰一次
        #expect(body.contains("onProceed: { performTrade(strip.action"))       // 那一次就在 onProceed 内
    }

    /// 起止标记切出指定片段的正文（同 DrawingTapHitShieldTests.extractBody 的窄锚定手法，
    /// 1a-iii 切片2 Task2 Step5b 新增，与 tradeBoundary 守卫同一片段口径）。
    private func slice(_ text: String, from startMarker: String, to endMarker: String) throws -> String {
        let start = try #require(text.range(of: startMarker)?.upperBound)
        let end = try #require(text.range(of: endMarker, range: start..<text.endIndex)?.lowerBound)
        return String(text[start..<end])
    }

    @Test("进画线默认展开（codex 计划-R9-F3 / R10-F1）：重置放在 toggleDrawing 的『即将进入』分支")
    func drawingEntryResetsExpandedInToggle() throws {
        let tv = try source(tv)
        // 只取 toggleDrawing 到 engine.toggleDrawingMode() 之间——与既有 tradeBoundary 守卫同一片段口径。
        let body = try slice(tv, from: "private func toggleDrawing() {", to: "engine.toggleDrawingMode()")
        #expect(body.contains("tradeStrip = nil"), "既有交易安全：同步清 tradeStrip 不得丢")
        #expect(body.contains("if !engine.drawingSession.drawingModeActive { typeRowExpanded = true }"),
                "进画线未重置展开态 —— 收起后退出再进会停在收起态（spec §2.1 / §4.4 违规）")
    }

    @Test("交易安全不回退（codex 计划-R10-F1）：drawingModeActive 的 onChange 仍是无条件 { _, _ in }、体内无 if")
    func drawingModeOnChangeStaysUnconditional() throws {
        let code = try source(tv)
        // 与既有 TrainingViewShellSourceGuardTests.tradeBoundary 同向的**冗余**断言：本切片新增 UI 状态时
        // 极易顺手把这个闭包改成 `{ _, isActive in ... if isActive ... }`，那会让陈旧 tradeStrip 只在单方向被清。
        #expect(code.contains("onChange(of: engine.drawingSession.drawingModeActive) { _, _ in"),
                "闭包签名被改动 —— tradeBoundary 守卫会红，且交易边界被削弱")
        let chain = try slice(code, from: "onChange(of: engine.drawingSession.drawingModeActive) { _, _ in",
                              to: ".onChange(of: typeRowExpanded)")
        #expect(chain.contains("tradeStrip = nil"))
        // P1b-1a-iii 回归修复：闭包体不再直接调 setStylePanelVisible(true)（那正是 6a84fa5 引入的 HIGH
        // 回归——复盘态样式面板从不挂载，无条件置 .pending 会永久堵死复盘画线）。改调 syncPanelShields()
        // ——唯一权威实现按 stylePanelWillBeVisible 分流 setStylePanelVisible(true)/clearAllShields()
        // （见 DrawingStylePanelSourceGuardTests.lifecycleOnChangeHandlersUseFailClosedPendingNotClear）。
        #expect(chain.contains("syncPanelShields()"))
        #expect(!chain.contains("if "), "闭包体出现 if —— tradeStrip 清理变成条件性，退出方向可能漏清")
    }

    @Test("autosave 触发器盯 drawingsRevision（与复盘 reviewDrawingsRevision），不再盯 .count（D56/D12）")
    func autosaveTriggerUsesRevision() throws {
        let code = try source(tv)
        #expect(code.contains(".onChange(of: engine.drawingsRevision)"))
        #expect(!code.contains(".onChange(of: engine.drawings.count)"))            // 旧触发器必须消失（防两个并存）
        #expect(code.contains(".onChange(of: engine.reviewDrawingsRevision)"))
        #expect(!code.contains(".onChange(of: engine.reviewDrawings.count)"))
    }

    @Test("D1.5: Red border disabled in unified single-pane views; topBarDrawingEdgeOverlay & single bar guarded cleanly")
    func singlePaneNoRedBorderAndObserverPlacement() throws {
        let code = try source(tv)
        let barCode = try source("Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift")
        let containerCode = try source("Sources/KlineTrainerContracts/Render/ChartContainerView.swift")
        #expect(code.contains("TrainingPanelHighlight.shouldShowRedBorder"))
        #expect(!TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true, paneMode: .single(.upper), panel: .upper, activePanel: .upper))
        #expect(!TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true, paneMode: .single(.lower), panel: .lower, activePanel: .lower))
        #expect(TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true, paneMode: .dual, panel: .lower, activePanel: .lower))
        #expect(!TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true, paneMode: .dual, panel: .upper, activePanel: .lower))

        let topEdge = try slice(code, from: "private var topBarDrawingEdgeOverlay: some View {", to: "private static let metricRowH")
        #expect(topEdge.contains("engine.paneMode == .dual"))
        #expect(!code.contains("sessionLayoutMode"))
        #expect(barCode.contains("arrow.down.right.and.arrow.up.left"))
        #expect(!barCode.contains("showsReturnToDual"))
        #expect(!containerCode.contains("allowsVerticalPeriodSwipe"))
    }

    @Test("D1.6.1: SinglePanePeriodBar empty areas return to dual while period chips absorb seam taps")
    func singlePanePeriodBarEmptyTapSymmetrySourceGuard() throws {
        let barCode = try source("Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift")
        let barBody = try slice(barCode, from: "var body: some View {", to: "private func periodButton(")
        #expect(barBody.contains("Color.clear"))
        #expect(barBody.contains(".contentShape(Rectangle())"))
        #expect(barBody.contains(".onTapGesture(perform: onReturnToDual)"))
        #expect(barBody.contains(".onTapGesture {}"))
        let scrollIndex = try #require(barBody.range(of: "ScrollView(.horizontal, showsIndicators: false)")?.lowerBound)
        let afterScroll = String(barBody[scrollIndex...])
        #expect(afterScroll.contains(".onTapGesture(perform: onReturnToDual)"))
    }

    @Test("D1.6.1: LandscapeSymmetricBottomBar places priceView adjacent to actionButtons without ZStack center overlay")
    func landscapeSymmetricBottomBarPriceAdjacentSourceGuard() throws {
        let tradeBarCode = try source("Sources/KlineTrainerContracts/UI/TradeActionBar.swift")
        let symmetricBody = try slice(tradeBarCode, from: "struct LandscapeSymmetricBottomBar", to: "struct LandscapeHandednessToggleButton")
        #expect(!symmetricBody.contains("ZStack"))
        #expect(symmetricBody.contains("HStack(spacing: 8) {\n                    priceView\n                    actionButtons()\n                }"))
        #expect(symmetricBody.contains("HStack(spacing: 8) {\n                    actionButtons()\n                    priceView\n                }"))
        #expect(symmetricBody.contains(".fixedSize(horizontal: true, vertical: false)"))
    }
}
