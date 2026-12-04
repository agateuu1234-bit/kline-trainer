// Tests/KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift
// Spec: 2026-07-18-...-panel-redesign-design.md §2/§3 + 母 spec §3/§3.1。
// 迁自 DrawingStyleCardSourceGuardTests（长按卡片 → 常驻面板，1a-iii 切片2 Task3）——
// 灰态矩阵与「无解释文案」这两条母 spec 逐字要求全程有守卫覆盖，不留空窗。
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("常驻样式面板结构守卫：5 组控件 / 灰态判据 / 图标化 / 无解释文案（1a-iii 切片2）")
struct DrawingStylePanelSourceGuardTests {
    private var srcDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func source(_ rel: String) throws -> String {
        let text = try String(contentsOf: srcDir.appendingPathComponent(rel), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            guard let r = s.range(of: "//") else { return s }
            return String(s[s.startIndex..<r.lowerBound])
        }.joined(separator: "\n")
    }
    private let params = "Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift"
    private let textParams = "Sources/KlineTrainerContracts/UI/DrawingTextStyleParams.swift"
    private let panel  = "Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift"

    @Test("五组控件标签齐 + 消费灰态判据 + 写入经 onChange 路由（1b-i PR-4）")
    func hasGroupsAndWiring() throws {
        // ⚠️ 那 5 个组名（"线型"/"线样式"/"粗细"/"颜色"/"标注"）是**用户可见文案**，
        //    仍留在既有的原始文本 `code` 上判（squeezedSource 会丢弃字符串字面量内容 → 在它上面恒假）。
        let code = try source(params)
        for label in ["线型", "线样式", "粗细", "颜色", "标注"] { #expect(code.contains(label)) }
        #expect(code.contains("DrawingStyleAvailability"))         // 灰态真被消费
        #expect(code.contains("normalizedLabelMode"))              // 切线型真规整 labelMode
        // 写入从 session 改成 onChange（结构断言 → 剥注释）
        let codeStripped = try squeezedSource(contractsDirForGuards.appendingPathComponent(params).path)
        #expect(codeStripped.contains("onChange("))     // 选择真经调用方路由（D49，1b-i PR-4）
        // （删掉 `#expect(code.contains("session.setDefaultStyle"))`——那一处已上移到 TrainingView）
    }

    @Test("面板文案洁净：无「不适用」类解释字（母 spec §3 逐字，迁自卡片守卫）")
    func noNotApplicableCopy() throws {
        for file in [params, textParams, panel] {
            let code = try source(file)
            for banned in ["不适用", "不可用", "N/A", "暂不支持"] { #expect(!code.contains(banned)) }
        }
    }

    @Test("图标化（spec §3）：线型/线样式/粗细三组**可见处**无文字（但 accessibilityLabel 必须有语义）")
    func lineGroupsAreIconsNotText() throws {
        let code = try source(params)
        #expect(code.contains("LineSubTypeIcon(") && code.contains("LineStyleIcon(") && code.contains("ThicknessIcon("))
        // ⭐codex 计划-R14-F2：守卫的**意图**是「界面上不显示文字」，原稿却实现成「这些字串整个文件都不许有」，
        //   于是逼出 `线型一` / `线样式solid` 这种无意义 accessibilityLabel —— 图标-only 控件配无语义标签，
        //   VoiceOver 用户**无法分辨直线/射线、实线/虚线**，是真可访问性缺陷（本 App 可能公开上架）。
        //   正确判据：只禁**可见 `Text(...)`** 里出现这些词；`.accessibilityLabel(...)` 里**必须**出现。
        for banned in ["Text(\"直线\")", "Text(\"射线\")", "Text(\"线段\")",
                       "Text(\"实线\")", "Text(\"虚线1\")", "Text(\"虚线2\")",
                       "Text(\"虚线3\")", "Text(\"虚线4\")"] {
            #expect(!code.contains(banned), "线型/线样式在界面上写了文字：\(banned)")
        }
        // 旧卡片的文字标签函数仍须绝迹（它们是「把枚举渲染成可见文字」的实现手段）。
        for banned in ["func subLabel(", "func styleLabel("] {
            #expect(!code.contains(banned), "仍留着渲染可见文字的标签函数：\(banned)")
        }
        // 粗细不得再用数字文案渲染档位。
        #expect(!code.contains("Text(\"\\($0)\")") && !code.contains("title: { \"\\($0)\" }"))
    }

    @Test("可访问性（codex 计划-R14-F2）：图标-only 控件必须带**语义** accessibilityLabel，VoiceOver 可分辨")
    func iconOnlyControlsCarrySemanticAccessibilityLabels() throws {
        let code = try source(params)
        // 线型三档 + 线样式五档 + 粗细五档，每一档都要有人话标签（图标看不见时的唯一依据）。
        for label in ["\"直线\"", "\"射线\"", "\"线段\"",
                      "\"实线\"", "\"虚线1\"", "\"虚线2\"", "\"虚线3\"", "\"虚线4\""] {
            #expect(code.contains(label), "缺语义可访问性标签 \(label) —— VoiceOver 用户分辨不出这一档")
        }
        #expect(code.contains("accessibilityLabel"), "图标控件未挂 accessibilityLabel")
        // 粗细用「粗细N」（1…5），见实现里的 label 闭包。
        #expect(code.contains("粗细"), "粗细档位缺语义标签")
    }

    @Test("标注组维持文字 + 灰态（spec §3 表格：唯一保留文字的组），且工具样式判定统一经 tool-aware Availability")
    func labelGroupStaysTextual() throws {
        let code = try source(params)
        for word in ["隐藏", "显示", "左", "右"] { #expect(code.contains(word)) }
        #expect(code.contains("uiLabelModeEnabled("))
        #expect(code.contains("uiLineSubTypeEnabled("))
        #expect(code.contains("hasAnyEnabledLabelMode("))
        let sq = try squeezedSource(contractsDirForGuards.appendingPathComponent(params).path)
        for legacy in ["horizontalLineSubTypeEnabled(", "horizontalLabelModeEnabled(", "isRenderableSubType("] {
            #expect(!sq.contains(squeeze(legacy)), "G2：DrawingStyleParams 不得残留旧 helper \(legacy)")
        }
        // G2：不得调用 2 参 normalizedLabelMode(current:lineSubType:)，只许走含 toolType 的 3 参版本
        #expect(sq.components(separatedBy: squeeze("normalizedLabelMode(")).count ==
                sq.components(separatedBy: squeeze("normalizedLabelMode(current:$0.labelMode,lineSubType:picked,toolType:toolType)")).count)
    }

    @Test("常驻面板读**调用方算好的派生样式**单一真相（不留本地 @State 镜像，防常驻期漂移）")
    func readsDerivedStyleWithoutLocalMirror() throws {
        // 全是否定/结构断言 → 剥注释（本视图注释里正当地写着「绝不拷成 @State」「不再直读 session」）
        let code = try squeezedSource(contractsDirForGuards.appendingPathComponent(params).path)
        #expect(!code.contains(squeeze("private var style: DrawingDefaultStyle")))   // 不许再自己算
        #expect(code.contains(squeeze("let style: DrawingDefaultStyle")))
        #expect(!code.contains(squeeze("@State private var style")))
    }

    // codex 整支 R3（本 PR 引入的回归修复）：`commit` 曾从 `style`（视图渲染那一刻捕获的快照）出发
    // 拼下一个值——两个控件在 SwiftUI 完成重渲染之前先后触发时，第二次会拿旧快照把第一次的改动
    // revert 掉。现在 `commit` 只把变更意图（mutation 闭包）转发给 `onChange`，「现取当前真值 + 合并」
    // 挪到了 `DrawingEditRouter`（见 `applyPanelStyleMutation` 及其 host 回归测试）。
    // 本条钉住这个不变量：`commit` 函数体内**不得**出现 `style` —— 一旦出现就是退回了那个快照读法。
    @Test("commit 只转发变更意图、不读 `style`（codex 整支 R3 回归修复）：commit 函数体内不得出现 style")
    func commitNeverReadsRenderedSnapshot() throws {
        let squeezed = try squeezedSource(contractsDirForGuards.appendingPathComponent(params).path)
        let startMarker = squeeze(
            "private func commit(_ mutate: @escaping (inout DrawingDefaultStyle) -> Void) {")
        #expect(squeezed.components(separatedBy: startMarker).count == 2,
                "commit 签名非唯一出现或已改变——切片锚点失效，判据不可信")
        let start = try #require(squeezed.range(of: startMarker), "commit 签名未找到").upperBound
        let end = try #require(squeezed.range(of: "}", range: start..<squeezed.endIndex),
                                "commit 函数体未闭合").lowerBound
        let body = String(squeezed[start..<end])
        #expect(!body.isEmpty, "commit 函数体切片为空——锚点可能切错了地方")
        #expect(!body.contains("style"),
                "commit 体内出现 style —— 又从视图渲染时捕获的快照拼值，会把并发的第一枪 revert 掉")
        #expect(body.contains("onChange(mutate)"), "commit 必须纯转发 mutate 给 onChange")
    }

    @Test("颜色行收成 7 彩 + 1 线色（切片3，codex 计划-R2-F3 精确判据）：无 allCases/colorEnabled、恰好 1 个 .black、0 个 .white")
    func colorRowIsSevenChromaticPlusLineColor() throws {
        let code = try source(params)
        // ① 不再全量渲染 9 色、不再消费禁色判据
        #expect(!code.contains("DrawingColorToken.allCases"), "颜色行仍在全量渲染 9 色")
        #expect(!code.contains("colorEnabled"), "颜色行仍在消费已删的 colorEnabled")
        // ② 七彩清单逐字（顺序与 chromaticColors 定义一致，防漏色/加色）
        #expect(code.contains("[.red, .orange, .yellow, .green, .cyan, .blue, .purple]"),
                "chromaticColors 不是精确的 7 彩清单")
        // ③ 切出 colorRow 片段，在片段内计数 swatch（防把整文件其它地方的 .black/.white 算进来）
        let row = try slice(code, from: "private var colorRow: some View {", to: "private func colorSwatch")
        // 线色格恰好一个 .black；片段内不得出现任何独立 .white swatch/token
        #expect(row.components(separatedBy: "colorSwatch(.black").count == 2, "colorRow 里 .black 线色格不是恰好 1 个")
        #expect(!row.contains(".white"), "colorRow 仍出现 .white —— 独立白格未删除（正是本切片要消灭的回归）")
        #expect(row.contains("colorSwatch(.black, label: \"线色\")"), "缺「线色」格或 label 不对")
    }

    @Test("颜色行 swatch 计数（codex 计划-R3-F2 真判据）：colorRow 恰好 8 个 swatch = 七彩各1 + 线色1，无白格")
    func colorRowHasExactlyEightSwatches() throws {
        let code = try source(params)
        let row = try slice(code, from: "private var colorRow: some View {", to: "private func colorSwatch")
        // 七彩各恰好出现一次（在 ForEach(Self.chromaticColors) 里，故 colorRow 片段内不逐色写——
        // 改为断言 chromaticColors 定义 + 计 colorSwatch( 调用点）：ForEach 1 处 + 线色 1 处 = 2 个 colorSwatch(
        #expect(row.components(separatedBy: "colorSwatch(").count - 1 == 2,
                "colorRow 的 colorSwatch( 调用点不是 2（ForEach 七彩 + 线色各一）")
        // 七彩清单逐字 7 个、无 black/white 混入
        #expect(code.contains("[.red, .orange, .yellow, .green, .cyan, .blue, .purple]"))
        #expect(!code.contains("[.red, .orange, .yellow, .green, .cyan, .blue, .purple, .black")
                && !code.contains(".white]"), "chromaticColors 混入了 black/white")
        // 线色格恰好 .black、零 .white
        #expect(row.components(separatedBy: "colorSwatch(.black").count == 2, "线色 .black 格不是恰好 1")
        #expect(!row.contains(".white"), "colorRow 出现 .white —— 独立白格未删（本切片要消灭的回归）")
    }

    // ⭐codex 计划-R3-F1：R2 里我声称「第一道盾由源码守卫覆盖」，却**没真去加这条断言**——
    //   等于拿一个不存在的守卫去 justify「不跑真 SwiftUI 命中测试」这个残留风险。现补齐。
    //   这是第一道盾**唯一**的自动化覆盖（第二道盾走 handleDrawingTap 输入层测试），必须精确到修饰符顺序。
    // 从 text 中切出 [startMarker, endMarker) 之间的片段；两个 marker 都必须**恰好出现一次**
    // （出现 0 次 = 接线没了；出现多次 = 切片有歧义、顺序判据不可信）→ 都 fail-closed。
    // codex 计划-R4-F1：不这么切就只能拿「全文首次匹配」比先后，而 TrainingView.swift 有几十处
    // `.padding(`，全文首个 padding 与全文首个 GeometryReader 根本不在同一条修饰符链上，比出来无意义。
    private func slice(_ text: String, from startMarker: String, to endMarker: String) throws -> String {
        #expect(text.components(separatedBy: startMarker).count == 2, "起始锚 \(startMarker) 非唯一出现，切片有歧义")
        #expect(text.components(separatedBy: endMarker).count == 2, "结束锚 \(endMarker) 非唯一出现，切片有歧义")
        let start = try #require(text.range(of: startMarker)).lowerBound
        let end = try #require(text.range(of: endMarker, range: start..<text.endIndex)).lowerBound
        return String(text[start..<end])
    }

    @Test("第一道盾（codex 计划-R3-F1 / R4-F1）：面板根修饰符链上有 contentShape+吞点手势，且面板本体**零 padding**")
    func firstShieldPresentAndPrecedesPadding() throws {
        let code = try source(panel)
        // ⭐R4-F1：不再全文搜。切出 body 的根修饰符链（从可见材质到 body 结束）再判顺序。
        // ⭐codex 计划-R5-F2：切到文件级 `#endif` **不是根链边界**——中间可以夹任意 helper / extension，
        //   一个「根链上没有 contentShape、但后面某个 helper 里有一处」的文件照样能过唯一性检查。
        //   改用**根链专属终止锚**：生产代码必须在根 `.onTapGesture {}` 之后紧跟
        //   `.accessibilityIdentifier("drawingStylePanel")`，切片切到它为止 → 切出来的必是根链本身。
        let rootChain = try slice(code, from: ".background(.regularMaterial",
                                  to: ".accessibilityIdentifier(\"drawingStylePanel\")")
        // 根链内不得出现任何声明边界——出现即说明锚之间夹了别的 helper/extension，切片不可信。
        for boundary in ["func ", "struct ", "extension ", "var body"] {
            #expect(!rootChain.contains(boundary),
                    "根链切片内出现声明边界 `\(boundary)` —— 切到的不是单一根修饰符链，顺序判据不可信")
        }
        let shapeIdx = try #require(rootChain.range(of: ".contentShape(Rectangle())"),
                                    "面板**根链**上缺第一道盾 contentShape —— 点面板会穿透到下层图表").lowerBound
        let tapIdx = try #require(rootChain.range(of: ".onTapGesture {}"),
                                  "根链缺吞点手势，contentShape 单独不吞 tap").lowerBound
        #expect(shapeIdx < tapIdx, "contentShape 必须在吞点手势之前（否则命中形状不作用于该手势）")
        // ⭐R4-F1：禁**任何写法**的 padding，不只 8pt 那两种拼法（`.padding(8)`/`.padding(.all, 8)` 同样致命）。
        // 面板本体一旦自带 padding，call-site 的 GeometryReader 量到的就是含透明边距的框 → 死条（R1-F2 回归）。
        #expect(!code.contains(".padding("),
                "DrawingStylePanel.swift 出现 .padding( —— 面板本体不得自带任何边距，离屏边距只能加在 call site 测量之后")
        // contentShape 必须唯一：文件里另有一个嵌套/闲置的 contentShape 会让上面的断言假绿。
        #expect(code.components(separatedBy: ".contentShape(Rectangle())").count == 2,
                "contentShape(Rectangle()) 非唯一出现 —— 无法确定护住的是面板根")
    }

    @Test("call-site 顺序（codex 计划-R3-F1 / R4-F1）：**同一条链上** GeometryReader 先量、两个方向的 8pt padding 后加")
    func callSiteMeasuresBeforePadding() throws {
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        // ⭐R4-F1：切出 overlay 里挂 DrawingStylePanel 的**那一条链**，只在链内比顺序。
        let chain = try slice(tv, from: "DrawingStylePanel(session:", to: ".accessibilityIdentifier(\"chartPanels\")")
        let geoIdx = try #require(chain.range(of: "DrawingShieldFrameKey.self"),
                                  "链上缺 shield frame 上报").lowerBound
        let hIdx = try #require(chain.range(of: ".padding(.horizontal, 8)"),
                                "链上缺水平 8pt 离屏边距").lowerBound
        let vIdx = try #require(chain.range(of: ".padding(.vertical, 8)"),
                                "链上缺垂直 8pt 离屏边距（上半区 minY==8 断言依赖它）").lowerBound
        // 两个方向都必须在测量**之后**——只查「存在」不够，垂直 padding 排在测量前同样会把边距量进盾。
        #expect(geoIdx < hIdx, "水平 padding 在测量之前 → 透明边距进盾，图表出现看不见的死条（R1-F2 回归）")
        #expect(geoIdx < vIdx, "垂直 padding 在测量之前 → 同上")
        // 链内不得有**任何**排在测量之前的 padding（含 `.padding(8)` 等其它拼法）。
        let beforeMeasure = String(chain[chain.startIndex..<geoIdx])
        #expect(!beforeMeasure.contains(".padding("),
                "测量之前就有 padding —— 量到的不是可见面板本体（R1-F2 回归）")
    }

    // ⚠️**与 task-3-brief 派发时的字面稿刻意分歧（上游派发前已明确指出、非实施者自决）**：
    //   brief/计划原稿这里写的是 `panelCarriesVisibilityHooks`，断言面板根挂
    //   `.onAppear { session.setStylePanelVisible(true) }` / `.onDisappear { session.setStylePanelVisible(false) }`。
    //   但 Task 2（commit a1e420c）已用 hosted 测试证实：`ImageRenderer` 离屏渲染拆除时会**多触发一次
    //   `.onDisappear`**（即便面板逻辑上从未消失），若面板自己用 onAppear/onDisappear 置位可见性信号，
    //   刚算好的盾会被这次假消失清空——四个屏蔽差分测试当场假红（见 TrainingView.swift:641-652 大注释）。
    //   Task 2 因此把 `stylePanelVisible` 改成**纯计算属性**（`showsTradeButtons && isDrawingActive &&
    //   typeRowExpanded`，与挂载条件同一表达式），交给 `ChartPanelsContainer.refreshShields()`
    //   （经三个 PreferenceKey 收敛）统一维护 fail-closed 窗口，不再依赖任何一次性生命周期事件。
    //   若本 task 给 `DrawingStylePanel` 加回这两个钩子，就是重新引入已被证伪的设计，且与 Task 2
    //   建立的单一真相冲突（两处都能写 shield，谁后写谁赢）。故本条守卫改为**锁定 Task 2 修正后的
    //   不变量**——面板自身不得再持有可见性钩子；可见性判据的唯一权威仍是
    //   `ChartPanelsContainer.stylePanelVisible`。
    @Test("fail-closed 接线（Task2 a1e420c 修正 + P1b-1a-iii 回归修复）：面板自身不持有可见性钩子——可见性由 TrainingView 唯一计算属性 stylePanelWillBeVisible 统一维护，不靠 onAppear/onDisappear")
    func panelDoesNotOwnVisibilityHooks() throws {
        let code = try source(panel)
        #expect(!code.contains(".onAppear { session.setStylePanelVisible(true) }"),
                "面板根不得自带 onAppear 置位 —— ImageRenderer 离屏拆除的假 onDisappear 会清空刚算好的盾（Task2 实证）")
        #expect(!code.contains(".onDisappear { session.setStylePanelVisible(false) }"),
                "面板根不得自带 onDisappear 清位 —— 同上，可见性单一真相已挪到 TrainingView.stylePanelWillBeVisible")
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        // P1b-1a-iii 回归修复：唯一权威可见性判据从 ChartPanelsContainer 自己的计算属性挪到
        // TrainingView.stylePanelWillBeVisible——ChartPanelsContainer 改收调用方算好的 `stylePanelVisible`
        // 参数（见 shieldInstallIsGeometricNotPositionHardcoded 等其它源码守卫锁定的容器接线）。
        #expect(tv.contains("private var stylePanelWillBeVisible: Bool"),
                "TrainingView 必须持有 stylePanelWillBeVisible 计算属性（唯一权威可见性判据）")
    }

    @Test("单一真相（codex 计划-R10-F3）：DrawingStylePanel 无 expanded 参数/存储属性（展开态只由挂载条件决定）")
    func panelHasNoExpandedParameter() throws {
        let code = try source(panel)
        #expect(!code.contains("expanded"),
                "DrawingStylePanel 出现 expanded —— 与 ChartPanelsContainer 的挂载条件构成第二份真相")
        let overlay = try source("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(!overlay.contains("let expanded"), "DrawingTypeOverlay 的 expanded 参数应随 Step 5 删除")
    }

    @Test("镜像只翻两大块、参数内部 5 组顺序两态相同（user 确认）+ ⇅ 在类型行右端")
    func mirrorFlipsOnlyTwoBlocks() throws {
        let panel = try source(self.panel)
        #expect(panel.contains("position == .top"))                 // 两态分支存在
        // 参数区在两个分支里都是**同一个** DrawingStyleParams 调用 → 组内顺序结构上不可能被翻（结构断言 → 剥注释 + squeeze needle）。
        let panelCode = try squeezedSource(contractsDirForGuards.appendingPathComponent(self.panel).path)
        #expect(panelCode.contains(squeeze("DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,")))
        let overlay = try source("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(overlay.contains("onTogglePosition"))
        #expect(overlay.contains("Spacer()"))                       // ⇅ 被 Spacer 推到右端
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains("stylePanelPosition == .top ? .top : .bottom"))   // alignment 随位置切
        #expect(tv.contains("onChange(of: stylePanelPosition)"))             // 位置变化清盾
    }

    // codex 计划-R16-F1：`settleWithNoShields(_:)` 是测试专用逃生舱，生产代码一律不得引用——切位置
    // 正是几何尚未重新收敛的时刻，若生产在此标记「已收敛」会在最需要保护的瞬间关掉 fail-closed。
    // ⚠️与 brief 字面稿的刻意分歧：brief 里 `slice(tv, from: ".onChange(of: stylePanelPosition)", to: "}")`
    //   的结束锚 `"}"` 在 700+ 行的 TrainingView.swift 里绝非唯一出现，会让 `slice()` 内部「结束锚必须
    //   唯一」的自检恒假、测试恒败。改用下一条 `.onChange` 的字面量（`.onChange(of: engine.tick.globalTickIndex)`，
    //   本 task 实现里把 stylePanelPosition 那条紧接着插在它前面）作结束锚——两个锚都唯一，且切出来的
    //   恰好就是 `.onChange(of: stylePanelPosition)` 那条闭包的完整正文。
    @Test("生产不得使用测试逃生舱（codex 计划-R16-F1）：TrainingView 不引用 settleWithNoShields")
    func productionNeverUsesTestOnlySettleHelper() throws {
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(!tv.contains("settleWithNoShields"),
                "生产代码引用了测试逃生舱 —— 会在几何未收敛时开闸，重开幽灵线窗口")
    }

    // P1b-1a-iii 回归修复（HIGH，codex adversarial review，6a84fa5 引入）：本守卫曾要求三个生命周期
    // onChange 一律**无条件**调 `setStylePanelVisible(true)`、绝不出现 `clearAllShields()`——那正是
    // HIGH 回归本身：复盘态（showsTradeButtons==false）样式面板从不挂载，overlay 从不出现，三个 onChange
    // 却仍把两面板摁进 `.pending`，此后没有任何 `onPreferenceChange` 会再触发 `refreshShields()` 来解开
    // 它——`ChartContainerView.handleDrawingTap` 读到 `.pending` 恒拒收，复盘画线永久失效（reviewDrawings
    // 永不增长，见 DrawingTapHitShieldTests.reviewModePendingShieldsBlockTapUntilCleared 的模型级复现）。
    // 修复：三处一律改调 `syncPanelShields()`——按 `stylePanelWillBeVisible` 分流：面板确实会出现才
    // `setStylePanelVisible(true)`（fail-closed，交 refreshShields() 收敛）；面板根本不会出现（如复盘）
    // 就 `clearAllShields()`（absent 等价放行才是正确语义，没有面板可能挡住 tap）。真正的卸载语义
    // （`.onDisappear`）不经 syncPanelShields，仍无条件调 `clearAllShields()`——本守卫不覆盖 .onDisappear。
    @Test("fail-closed 生命周期清盾（P1b-1a-iii 回归修复）：三个仍面板可见期间可能触发的 onChange 一律调 syncPanelShields()，其唯一实现按 stylePanelWillBeVisible 在 setStylePanelVisible(true)/clearAllShields() 间分流")
    func lifecycleOnChangeHandlersUseFailClosedPendingNotClear() throws {
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let drawingModeChain = try slice(tv, from: ".onChange(of: engine.drawingSession.drawingModeActive) { _, _ in",
                                         to: ".onChange(of: typeRowExpanded)")
        let typeRowChain = try slice(tv, from: ".onChange(of: typeRowExpanded) { _, _ in",
                                     to: ".onChange(of: stylePanelPosition)")
        let positionChain = try slice(tv, from: ".onChange(of: stylePanelPosition)",
                                      to: ".onChange(of: engine.drawingSession.isPolylineDraftActive)")
        let polylineDraftChain = try slice(tv, from: ".onChange(of: engine.drawingSession.isPolylineDraftActive)",
                                           to: ".onChange(of: engine.drawingSession.isTextEditingActive)")
        let textEditingChain = try slice(tv, from: ".onChange(of: engine.drawingSession.isTextEditingActive)",
                                         to: ".onChange(of: engine.tick.globalTickIndex)")
        for (name, chain) in [("drawingModeActive", drawingModeChain),
                               ("typeRowExpanded", typeRowChain),
                               ("stylePanelPosition", positionChain),
                               ("isPolylineDraftActive", polylineDraftChain),
                               ("isTextEditingActive", textEditingChain)] {
            #expect(chain.contains("syncPanelShields()"),
                    "\(name) 的 onChange 未调 syncPanelShields() —— 样式面板不会出现时（如复盘）仍可能被强行置 .pending，堵死后续 tap")
            #expect(!chain.contains("engine.drawingSession.setStylePanelVisible(true)"),
                    "\(name) 的 onChange 直接硬编码调用 setStylePanelVisible(true) —— 绕开了 syncPanelShields() 的分流判据，复盘态会重蹈 6a84fa5 回归")
        }
        // syncPanelShields() 是三处共用的**唯一**实现——按 stylePanelWillBeVisible 分流，两个分支缺一不可，
        // 否则回归会以「某一处漏改」的方式局部复活。
        let syncBody = try slice(tv, from: "private func syncPanelShields() {", to: "public var body: some View {")
        #expect(syncBody.contains("stylePanelWillBeVisible"))
        #expect(syncBody.contains("setStylePanelVisible(true)"))
        #expect(syncBody.contains("clearAllShields()"))
        // .onDisappear 仍是真正卸载语义的唯一无条件 clearAllShields() 调用点，不受本次收敛影响
        // （不经 syncPanelShields，不受 stylePanelWillBeVisible 分流）。
        let disappearChain = try slice(tv, from: ".onDisappear {", to: "private var topBar: some View {")
        #expect(disappearChain.contains("engine.drawingSession.clearAllShields()"))
    }

    // ⭐补（本 task 自查发现的判别力缺口）：brief 给的 4 条守卫只查 DrawingTypeOverlay.swift 内是否
    //   **含** `isDrawMode` 标识符、绝不含 `activeDrawingTool`——都不检查 DrawingStylePanel.swift 两处
    //   call site 实际**传的是什么**。若这里被硬编码成 `isDrawMode: true`（回到改造前恒亮），brief 那 4 条
    //   一条都不会红（DrawingStylePanel.swift 又是 UIKit-gated，host 上没有运行时测试能兜底）——本 Task
    //   的核心交付（toggle 真接线）就会失去测试保护。补一条精确锚定两处 call site 字面文本的守卫。
    @Test("P1c-4 / G4：类型行图标亮灭恰好 2 处（.top/.bottom 两分支）都绑 activeTool + session.mode == .draw，不许硬编码常量")
    func typeOverlayIsDrawModeBoundToSessionMode() throws {
        let squeezed = squeeze(try source(panel))
        #expect(squeezed.components(
            separatedBy: squeeze("DrawingTypeOverlay(activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,")).count == 3, """
            两处 DrawingTypeOverlay( 调用都必须原样传 activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw —— 硬编码成 \
            true/false 会让图标恒亮/恒灭，且 DrawingStylePanel.swift 是 UIKit-gated、host 上没有别的测试能抓到
            """)
    }

    /// G5：粗细值域**单一真相**。
    /// ⚠️ **不能只数 `1...5` 字面量**（codex plan-P-R3 high② + 我的连带自查）：同一个值域在本仓有
    ///    **三种书写形态**，换个写法就绕过纯字面量计数 ——
    ///      · `DrawingStyleParams.swift:58`        `Array(1...5)`            （面板档位）
    ///      · `DrawingObjectStyleEdit.swift:27`    `(1...5).contains(...)`   （**写入边界受理闸**）
    ///      · `HorizontalLineTool.swift:33`        `min(max(t, 1), 5)`       （渲染 clamp，**正则看不见**）
    ///    故 G5 = 「字面量恰好 1 处」**加上**「三个消费者都**引用常量**」两条断言。
    @Test func thickness_domain_has_exactly_one_literal_source() throws {
        var hits = 0
        for path in try allSwiftFilesUnderSources() {
            hits += try squeezedSource(path).components(separatedBy: squeeze("1...5")).count - 1
        }
        #expect(hits == 1, "`1...5` 字面量应只在 DrawingDefaultStyle.thicknessRange 的定义处出现，实测 \(hits) 处")
    }

    /// G5 的**双向自检**：把 G5 赖以成立的那条隐含性质钉住 ——
    /// 仓里有 3 处 `///` 注释提到 `1...5`，`hits == 1` 能成立**全靠注释被剥掉**。
    /// 正向：真代码里的字面量必须数得到；反向：注释里的同一串必须数不到。
    @Test func g5_scanner_counts_code_literals_but_not_comments() {
        let code = squeezedText("let r = 1...5")
        #expect(code.components(separatedBy: squeeze("1...5")).count - 1 == 1,
                "真代码里的 1...5 必须被数到 —— 数不到说明剥离逻辑吃掉了真代码")
        let comment = squeezedText("/// thickness (1...5, clamped)")
        #expect(comment.components(separatedBy: squeeze("1...5")).count - 1 == 0,
                "注释里的 1...5 不得被数到 —— G5 的 hits==1 正是靠这条性质")
    }

    /// G5b：三个消费者必须**引用常量**，而不是各写各的数字。
    /// 这条比数字面量结实 —— 它挡得住「换成 min/max 写法」这种绕过。
    ///
    /// ⚠️ 判据是**整段表达式精确比对**，不是「文件里出现过 thicknessRange 这个词」
    ///（codex plan-P-R10 medium 顺出来的加固）：只查词，一个
    /// `options(Array(1...4), …)` 配上文件别处任意一处装饰性的 `thicknessRange` 引用就能过。
    /// 精确比对同时**顶掉了 spec 原来的 T16** —— 见 task-1-brief Step 6 说明。
    @Test func thickness_domain_consumers_reference_the_constant() throws {
        let expected: [(file: String, expr: String)] = [
            ("Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift",
             "options(Array(DrawingDefaultStyle.thicknessRange),"),
            ("Sources/KlineTrainerContracts/Drawing/DrawingObjectStyleEdit.swift",
             "DrawingDefaultStyle.thicknessRange.contains(s.thickness)"),
            ("Sources/KlineTrainerContracts/Drawing/HorizontalLineTool.swift",
             "min(max(t, DrawingDefaultStyle.thicknessRange.lowerBound), DrawingDefaultStyle.thicknessRange.upperBound)"),
        ]
        for (file, expr) in expected {
            let path = contractsDirForGuards.appendingPathComponent(file).path
            #expect(try squeezedContains(path, expr),
                    "\(file) 不是从 DrawingDefaultStyle.thicknessRange 派生的（期望整段：\(expr)）")
        }
    }

    /// G5b 的**双向自检**：不含常量引用的样本必须被判不合格，
    /// 且「文件里另有一处 thicknessRange、但档位仍是硬编码」也必须被判不合格
    ///（证明判据是整段表达式、不是词频）。
    @Test func g5b_rejects_hardcoded_bounds() {
        let fake = "let clamped = min(max(t, 1), 5)"
        #expect(!fake.contains(squeeze("options(Array(DrawingDefaultStyle.thicknessRange),")))
        let sneaky = squeeze("""
        // 别处提过一次常量
        let hint = DrawingDefaultStyle.thicknessRange.count
        options(Array(1...4), current: style.thickness,
        """)
        #expect(!sneaky.contains(squeeze("options(Array(DrawingDefaultStyle.thicknessRange),")),
                "词频式判据会放过这个样本 —— 判据必须是整段表达式")
    }

    @Test("旧长按卡片已删除、长按钩子已摘除（不留两套设置入口）")
    func longPressCardRetired() throws {
        let cardPath = srcDir.appendingPathComponent("Sources/KlineTrainerContracts/UI/DrawingStyleCard.swift")
        #expect(!FileManager.default.fileExists(atPath: cardPath.path))
        let tv = try source("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(!tv.contains("DrawingStyleCard("))
        #expect(!tv.contains("showingStyleCard"))
        let overlay = try source("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(!overlay.contains("onLongPressType"))
        #expect(!overlay.contains("LongPressGesture"))
    }
}
