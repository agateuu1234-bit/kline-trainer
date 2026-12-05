// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift
// Spec: 2026-08-30-drawing-tools-P1c-1A-tool-matrix-design.md §5-T1
// 本套件是「四处判据改成查表」这次重构的**安全网**：重构前后逐格结果必须一字不变。
// ⚠️ 不写成「泛化前后结果相同」（同一个构建里跑不出「前」）——逐格断言**具体期望值**。
import Testing
@testable import KlineTrainerContracts

@Suite("T1 / D148 / Q14 / P3 样式矩阵真值表（11 已实现工具 + 2 legacy 表外工具）")
struct DrawingToolStyleMatrixTests {
    typealias A = DrawingStyleAvailability

    private static let registeredTools: Set<DrawingToolType> = [
        .horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler, .text,
    ]

    /// 除已登记矩阵的 11 个已实现工具外的 2 个表外 legacy 工具（.ray / .time）。⚠️ 遍历源**必须**是生产枚举（D118）。
    private var unimplementedTools: [DrawingToolType] {
        DrawingToolType.allCases.filter { !Self.registeredTools.contains($0) }
    }

    // MARK: - 防空转三条（spec §5-T1「防空转」，缺一不可）

    @Test("防空转①：遍历源是生产枚举，且规模正确（13 / 表外 2）")
    func enumerationIsNotVacuous() {
        #expect(DrawingToolType.allCases.count == 13)
        #expect(unimplementedTools.count == 2)
        #expect(LineSubType.allCases.count == 3)
        #expect(LabelMode.allCases.count == 4)
    }

    @Test("防空转②：表的键恰好是 11 个已实现工具")
    func tableHasExpectedRows() {
        #expect(A.toolsWithStyleMatrix == Self.registeredTools)
    }

    // MARK: - T1a/T1b/Q14-1 有效性列与 UI 灰态分叉

    @Test("T1a 有效性 & UI 灰态 · 水平线：直线✅ 射线✅ 线段❌")
    func t1a_renderableHorizontal() {
        #expect(A.isRenderableSubType(.straight, toolType: .horizontal))
        #expect(A.isRenderableSubType(.ray, toolType: .horizontal))
        #expect(!A.isRenderableSubType(.segment, toolType: .horizontal))
        #expect(A.uiLineSubTypeEnabled(.straight, toolType: .horizontal))
        #expect(A.uiLineSubTypeEnabled(.ray, toolType: .horizontal))
        #expect(!A.uiLineSubTypeEnabled(.segment, toolType: .horizontal))
        #expect(A.hasAnyEnabledLabelMode(for: .horizontal) == true)
    }

    @Test("Q14-1 · 趋势线与通道线：线型三档有效性全 true、UI 全 true、标注 12 格全 false 且归 .hidden")
    func q14_trendAndChannelMatrixAndUiRules() {
        for tool in [DrawingToolType.trend, .channel] {
            var checked = 0
            for sub in LineSubType.allCases {
                #expect(A.isRenderableSubType(sub, toolType: tool))
                #expect(A.uiLineSubTypeEnabled(sub, toolType: tool))
                for mode in LabelMode.allCases {
                    #expect(!A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: tool))
                    #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: tool) == .hidden)
                    checked += 1
                }
            }
            #expect(checked == 12)
            #expect(A.hasAnyEnabledLabelMode(for: tool) == false)
        }
    }

    @Test("Q14-2 / P1c-5-N9 / P1c-6 / P3 · 箱体、折线与文字标注两维正交：线型三档有效性全 true、UI 线型全 false、标注 12 格全 false")
    func q14_rectAndPolylineMatrixAndUiRules() {
        for tool in [DrawingToolType.rect, .polyline, .text] {
            var checked = 0
            for sub in LineSubType.allCases {
                #expect(A.isRenderableSubType(sub, toolType: tool))
                #expect(!A.uiLineSubTypeEnabled(sub, toolType: tool))
                for mode in LabelMode.allCases {
                    #expect(!A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: tool))
                    #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: tool) == .hidden)
                    checked += 1
                }
            }
            #expect(checked == 12)
            #expect(A.hasAnyEnabledLabelMode(for: tool) == false)
        }
    }

    @Test("T1b 有效性 · 其余 2 个表外工具 × 3 种线型 恒 true（6 格）")
    func t1b_renderableUnimplemented() {
        var checked = 0
        for t in unimplementedTools {
            for sub in LineSubType.allCases {
                #expect(A.isRenderableSubType(sub, toolType: t),
                        "\(t) + \(sub)：表里没有的工具不得据此拒收数据")
                checked += 1
            }
        }
        #expect(checked == 6)
    }

    // MARK: - T1c/T1d 标注归一化列

    @Test("T1c 归一化 · 水平线：LabelMode × LineSubType 全笛卡尔积 12 格逐格期望值")
    func t1c_normalizedHorizontal() {
        var checked = 0
        for sub in LineSubType.allCases {
            for mode in LabelMode.allCases {
                let expected: LabelMode
                switch mode {
                case .show:           expected = .hidden
                case .left:           expected = (sub == .ray) ? .hidden : .left
                case .hidden, .right: expected = mode
                }
                #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: .horizontal) == expected,
                        "水平线 \(sub) + \(mode) 应归一到 \(expected)")
                #expect(A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: .horizontal) == (expected != .hidden || mode == .hidden))
                checked += 1
            }
        }
        #expect(checked == 12)
    }

    @Test("T1d 归一化 · 其余 2 个表外工具：恒原样返回 current（24 格），UI 判据全 false")
    func t1d_normalizedUnimplemented() {
        var checked = 0
        for t in unimplementedTools {
            #expect(A.hasAnyEnabledLabelMode(for: t) == false)
            for sub in LineSubType.allCases {
                #expect(!A.uiLineSubTypeEnabled(sub, toolType: t))
                for mode in LabelMode.allCases {
                    #expect(!A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: t))
                    #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: t) == mode,
                            "\(t) 的 labelMode 不得被已注册规则改写")
                    checked += 1
                }
            }
        }
        #expect(checked == 24)
    }

    // MARK: - T1e 可编辑性

    @Test("T1e 可编辑：11 个已实现工具 ✅，其余 2 个 ❌（13 格）")
    func t1e_editable() {
        var checked = 0
        for tool in Self.registeredTools {
            #expect(A.isEditableToolType(tool))
            checked += 1
        }
        for t in unimplementedTools {
            #expect(!A.isEditableToolType(t), "\(t) 本构建没有样式矩阵，不得可编辑")
            checked += 1
        }
        #expect(checked == 13)
    }

    @Test("D168 / P2a · 黄金率与波浪尺两维正交：线型 .ray/.segment 可用、.straight 禁用；标注 .hidden/.left/.right 可用、.show 灰")
    func p2a_goldenAndWaveMatrixAndUiRules() {
        for tool in [DrawingToolType.golden, .wave] {
            #expect(A.defaultRenderableSubType(for: tool) == .segment)
            for sub in LineSubType.allCases {
                let expectedSub = (sub == .ray || sub == .segment)
                #expect(A.isRenderableSubType(sub, toolType: tool) == expectedSub)
                #expect(A.uiLineSubTypeEnabled(sub, toolType: tool) == expectedSub)
                for mode in LabelMode.allCases {
                    let expectedLabel = expectedSub && (mode == .hidden || mode == .left || mode == .right)
                    #expect(A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: tool) == expectedLabel)
                }
            }
            #expect(A.hasAnyEnabledLabelMode(for: tool))
            #expect(A.normalizedLabelMode(current: .show, lineSubType: .ray, toolType: tool) == .hidden)
            #expect(A.normalizedLabelMode(current: .show, lineSubType: .segment, toolType: tool) == .hidden)
            #expect(A.normalizedLabelMode(current: .left, lineSubType: .ray, toolType: tool) == .left)
            #expect(A.normalizedLabelMode(current: .right, lineSubType: .segment, toolType: tool) == .right)
        }
    }

    @Test("P2b · 周期线 / 斐波那契 / 时间尺 3×12 全矩阵（线型 UI 全灰，.cycle/.fib 标注隐藏/显示，.timeRuler 无标注）")
    func p2b_cycleFibAndTimeRulerMatrixAndUiRules() {
        var checked = 0
        for tool in [DrawingToolType.cycle, .fib] {
            #expect(A.defaultRenderableSubType(for: tool) == .straight)
            #expect(A.hasAnyEnabledLabelMode(for: tool))
            for sub in LineSubType.allCases {
                #expect(A.isRenderableSubType(sub, toolType: tool))
                #expect(!A.uiLineSubTypeEnabled(sub, toolType: tool))
                for mode in LabelMode.allCases {
                    let expectedEnabled = (mode == .hidden || mode == .show)
                    #expect(A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: tool) == expectedEnabled)
                    #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: tool) == (expectedEnabled ? mode : .hidden))
                    checked += 1
                }
            }
        }
        #expect(A.defaultRenderableSubType(for: .timeRuler) == .straight)
        #expect(!A.hasAnyEnabledLabelMode(for: .timeRuler))
        for sub in LineSubType.allCases {
            #expect(A.isRenderableSubType(sub, toolType: .timeRuler))
            #expect(!A.uiLineSubTypeEnabled(sub, toolType: .timeRuler))
            for mode in LabelMode.allCases {
                #expect(!A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: .timeRuler))
                #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: .timeRuler) == .hidden)
                checked += 1
            }
        }
        #expect(checked == 36)
    }
}
