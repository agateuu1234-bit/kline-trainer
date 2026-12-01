// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift
// Spec: 2026-08-30-drawing-tools-P1c-1A-tool-matrix-design.md §5-T1
// 本套件是「四处判据改成查表」这次重构的**安全网**：重构前后逐格结果必须一字不变。
// ⚠️ 不写成「泛化前后结果相同」（同一个构建里跑不出「前」）——逐格断言**具体期望值**。
import Testing
@testable import KlineTrainerContracts

@Suite("T1 / D148 样式矩阵真值表（水平线 + 趋势线）")
struct DrawingToolStyleMatrixTests {
    typealias A = DrawingStyleAvailability

    /// 除已登记矩阵的 [.horizontal, .trend] 外的 11 个表外工具。⚠️ 遍历源**必须**是生产枚举（D118）。
    private var unimplementedTools: [DrawingToolType] {
        DrawingToolType.allCases.filter { $0 != .horizontal && $0 != .trend }
    }

    // MARK: - 防空转三条（spec §5-T1「防空转」，缺一不可）

    @Test("防空转①：遍历源是生产枚举，且规模正确（13 / 表外 11）")
    func enumerationIsNotVacuous() {
        #expect(DrawingToolType.allCases.count == 13)
        #expect(unimplementedTools.count == 11)
        #expect(LineSubType.allCases.count == 3)
        #expect(LabelMode.allCases.count == 4)
    }

    @Test("防空转②：表的键恰好是 {.horizontal, .trend}")
    func tableHasExpectedRows() {
        #expect(A.toolsWithStyleMatrix == [.horizontal, .trend])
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

    @Test("Q14-1 · 趋势线：线型三档有效性全 true、UI 全 true、标注 12 格全 false 且归 .hidden")
    func q14_trendMatrixAndUiRules() {
        var checked = 0
        for sub in LineSubType.allCases {
            #expect(A.isRenderableSubType(sub, toolType: .trend))
            #expect(A.uiLineSubTypeEnabled(sub, toolType: .trend))
            for mode in LabelMode.allCases {
                #expect(!A.uiLabelModeEnabled(mode, lineSubType: sub, toolType: .trend))
                #expect(A.normalizedLabelMode(current: mode, lineSubType: sub, toolType: .trend) == .hidden)
                checked += 1
            }
        }
        #expect(checked == 12)
        #expect(A.hasAnyEnabledLabelMode(for: .trend) == false)
    }

    @Test("T1b 有效性 · 其余 11 个表外工具 × 3 种线型 恒 true（33 格）")
    func t1b_renderableUnimplemented() {
        var checked = 0
        for t in unimplementedTools {
            for sub in LineSubType.allCases {
                #expect(A.isRenderableSubType(sub, toolType: t),
                        "\(t) + \(sub)：表里没有的工具不得据此拒收数据")
                checked += 1
            }
        }
        #expect(checked == 33)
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

    @Test("T1d 归一化 · 其余 11 个表外工具：恒原样返回 current（132 格），UI 判据全 false")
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
        #expect(checked == 132)
    }

    // MARK: - T1e 可编辑性

    @Test("T1e 可编辑：水平线 / 趋势线 ✅，其余 11 个 ❌（13 格）")
    func t1e_editable() {
        var checked = 0
        #expect(A.isEditableToolType(.horizontal)); checked += 1
        #expect(A.isEditableToolType(.trend)); checked += 1
        for t in unimplementedTools {
            #expect(!A.isEditableToolType(t), "\(t) 本构建没有样式矩阵，不得可编辑")
            checked += 1
        }
        #expect(checked == 13)
    }
}
