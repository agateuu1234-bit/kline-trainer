// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEdgeTapPolicyTests.swift

import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("DrawingEdgeTapPolicy & ChartDrawingTapBridge")
@MainActor
struct DrawingEdgeTapPolicyTests {

    @Test("forwardedLowerPanelTopPoint：上图底部 12pt 容差带转发为下图 y=0，归一化 minX")
    func lowerPanelTopSlopAcceptsBottomBand() {
        let bounds = CGRect(x: 10, y: 0, width: 390, height: 280)
        let frames = ChartPanelFrames.split(in: bounds)

        let atBoundary = DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
            from: .upper,
            point: CGPoint(x: 120, y: bounds.maxY - DrawingEdgeTapPolicy.topEdgeSlop),
            bounds: bounds,
            mainChartFrame: frames.mainChart
        )
        #expect(atBoundary == CGPoint(x: 110, y: 0))

        let nearBottom = DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
            from: .upper,
            point: CGPoint(x: 200, y: bounds.maxY - 1),
            bounds: bounds,
            mainChartFrame: frames.mainChart
        )
        #expect(nearBottom == CGPoint(x: 190, y: 0))

        let atBottomEdge = DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
            from: .upper,
            point: CGPoint(x: bounds.minX, y: bounds.maxY),
            bounds: bounds,
            mainChartFrame: frames.mainChart
        )
        #expect(atBottomEdge == CGPoint(x: 0, y: 0))

        #expect(
            DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
                from: .upper,
                point: CGPoint(x: 200, y: bounds.maxY - 1),
                bounds: bounds,
                mainChartFrame: frames.mainChart,
                dualAxis: .horizontal
            ) == nil
        )
    }

    private struct InvalidLowerTapCase {
        let panel: PanelId
        let point: CGPoint
        let bounds: CGRect
        let mainFrame: CGRect
    }

    @Test("forwardedLowerPanelTopPoint：超出容差带、主图/成交量/MACD 上部、下图或无效几何均返回 nil")
    func lowerPanelTopSlopRejectsOutOfBandAndInvalidInputs() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 280)
        let frames = ChartPanelFrames.split(in: bounds)

        let invalidPoints: [InvalidLowerTapCase] = [
            .init(panel: .upper, point: CGPoint(x: 100, y: bounds.maxY - DrawingEdgeTapPolicy.topEdgeSlop - 0.1),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: frames.mainChart.midY),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: frames.volumeChart.midY),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: frames.macdChart.minY + 10),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .lower, point: CGPoint(x: 100, y: bounds.maxY - 4),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: -1, y: bounds.maxY - 4),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: bounds.maxX, y: bounds.maxY - 4),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: bounds.maxY + 0.1),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: CGFloat.nan, y: bounds.maxY - 4),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: CGFloat.infinity),
                  bounds: bounds, mainFrame: frames.mainChart),
            .init(panel: .upper, point: CGPoint(x: 100, y: 0), bounds: .zero, mainFrame: .zero),
            // 退化极矮面板：若该点本身落在 mainChartFrame 内则不应越级转发
            .init(panel: .upper, point: CGPoint(x: 50, y: 5),
                  bounds: CGRect(x: 0, y: 0, width: 100, height: 10),
                  mainFrame: CGRect(x: 0, y: 0, width: 100, height: 6))
        ]

        for item in invalidPoints {
            let result = DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint(
                from: item.panel,
                point: item.point,
                bounds: item.bounds,
                mainChartFrame: item.mainFrame
            )
            #expect(result == nil)
        }
    }

    @Test("forwardedTopBarTapTarget：竖屏转上图；横屏左右分流至对应面板并屏蔽分隔线与异常输入")
    func topBarTapTargetRouting() {
        let verticalTarget = DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
            fromTopBarLocation: CGPoint(x: 185.5, y: 11),
            barWidth: 390,
            dualAxis: .vertical,
            dividerThickness: 1
        )
        #expect(verticalTarget?.panel == .upper)
        #expect(verticalTarget?.point == CGPoint(x: 185.5, y: 0))

        let leftTarget = DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
            fromTopBarLocation: CGPoint(x: 120, y: 4),
            barWidth: 734,
            dualAxis: .horizontal,
            dividerThickness: 1
        )
        #expect(leftTarget?.panel == .upper)
        #expect(leftTarget?.point == CGPoint(x: 120, y: 0))

        let onDivider = DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
            fromTopBarLocation: CGPoint(x: 366.8, y: 4),
            barWidth: 734,
            dualAxis: .horizontal,
            dividerThickness: 1
        )
        #expect(onDivider == nil)

        let rightTarget = DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
            fromTopBarLocation: CGPoint(x: 420, y: 4),
            barWidth: 734,
            dualAxis: .horizontal,
            dividerThickness: 1
        )
        #expect(rightTarget?.panel == .lower)
        #expect(rightTarget?.point == CGPoint(x: 52.5, y: 0))

        let invalid: [(CGPoint, CGFloat, DualPaneLayoutAxis, CGFloat)] = [
            (CGPoint(x: -0.1, y: 5), 390, .vertical, 1),
            (CGPoint(x: 390, y: 5), 390, .vertical, 1),
            (CGPoint(x: 10, y: 5), 0, .horizontal, 1),
            (CGPoint(x: 10, y: 5), 1, .horizontal, 1),
            (CGPoint(x: CGFloat.nan, y: 5), 734, .horizontal, 1),
            (CGPoint(x: 10, y: CGFloat.infinity), 734, .horizontal, 1)
        ]
        for (loc, width, axis, divider) in invalid {
            #expect(DrawingEdgeTapPolicy.forwardedTopBarTapTarget(
                fromTopBarLocation: loc,
                barWidth: width,
                dualAxis: axis,
                dividerThickness: divider
            ) == nil)
        }
    }

    @Test("ChartDrawingTapBridge：注册、转发、覆盖注册与注销生命周期")
    func bridgeLifecycle() {
        let bridge = ChartDrawingTapBridge()
        var upperPoints: [CGPoint] = []
        var lowerPoints: [CGPoint] = []

        bridge.forwardTap(to: .upper, point: CGPoint(x: 10, y: 0))
        #expect(upperPoints.isEmpty)

        bridge.register(panel: .upper) { upperPoints.append($0) }
        bridge.register(panel: .lower) { lowerPoints.append($0) }

        bridge.forwardTap(to: .upper, point: CGPoint(x: 20, y: 0))
        bridge.forwardTap(to: .lower, point: CGPoint(x: 30, y: 0))
        #expect(upperPoints == [CGPoint(x: 20, y: 0)])
        #expect(lowerPoints == [CGPoint(x: 30, y: 0)])

        var replacedUpper: [CGPoint] = []
        bridge.register(panel: .upper) { replacedUpper.append($0) }
        bridge.forwardTap(to: .upper, point: CGPoint(x: 40, y: 0))
        #expect(upperPoints == [CGPoint(x: 20, y: 0)])
        #expect(replacedUpper == [CGPoint(x: 40, y: 0)])

        bridge.unregister(panel: .upper)
        bridge.forwardTap(to: .upper, point: CGPoint(x: 50, y: 0))
        #expect(replacedUpper == [CGPoint(x: 40, y: 0)])
        #expect(lowerPoints == [CGPoint(x: 30, y: 0)])
    }
}
