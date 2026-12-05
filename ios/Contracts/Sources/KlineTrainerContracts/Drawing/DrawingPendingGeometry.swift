// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingPendingGeometry.swift
// Spec: docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md (D147 / D106)
// 画制中间态纯几何投影：产出已落锚点的真/代理节点（与 DrawingNodeGeometry 同款溢出/边界规则）
// 及相邻已落锚点间恒按 `.segment` 裁剪的线段（1 锚恒产 0 线段，严守 D106 零橡皮筋预览）。
// 跨平台：仅 CoreGraphics，无 UIKit。

import CoreGraphics

@MainActor
public enum DrawingPendingGeometry {

    public struct Segment: Equatable {
        public let start: CGPoint
        public let end: CGPoint

        public init(start: CGPoint, end: CGPoint) {
            self.start = start
            self.end = end
        }
    }

    public struct Elements: Equatable {
        public let marks: [DrawingNodeGeometry.NodeMark]
        public let segments: [Segment]

        public init(marks: [DrawingNodeGeometry.NodeMark], segments: [Segment]) {
            self.marks = marks
            self.segments = segments
        }
    }

    public static func elements(anchors: [DrawingAnchor], mapper: CoordinateMapper) -> Elements {
        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else {
            return Elements(marks: [], segments: [])
        }
        let startIndex = mapper.viewport.startIndex
        var marks: [DrawingNodeGeometry.NodeMark] = []
        var points: [CGPoint?] = []
        marks.reserveCapacity(anchors.count)
        points.reserveCapacity(anchors.count)

        for (i, anchor) in anchors.enumerated() {
            let y = mapper.priceToY(anchor.price)
            let (_, overflowed) = anchor.candleIndex.subtractingReportingOverflow(startIndex)
            guard y.isFinite else {
                points.append(nil)
                continue
            }
            let yInFrame = y >= frame.minY && y <= frame.maxY
            if overflowed {
                if yInFrame {
                    let left = anchor.candleIndex < 0
                    marks.append(.proxy(index: i,
                                        at: CGPoint(x: left ? frame.minX : frame.maxX, y: y),
                                        pointingLeft: left))
                }
                points.append(nil)
                continue
            }
            let x = mapper.indexToX(anchor.candleIndex)
            guard x.isFinite else {
                points.append(nil)
                continue
            }
            if yInFrame {
                if x < frame.minX {
                    marks.append(.proxy(index: i, at: CGPoint(x: frame.minX, y: y), pointingLeft: true))
                } else if x > frame.maxX {
                    marks.append(.proxy(index: i, at: CGPoint(x: frame.maxX, y: y), pointingLeft: false))
                } else {
                    marks.append(.real(index: i, at: CGPoint(x: x, y: y)))
                }
            }
            points.append(CGPoint(x: x, y: y))
        }

        var segments: [Segment] = []
        if points.count >= 2 {
            for i in 0..<(points.count - 1) {
                guard let p1 = points[i], let p2 = points[i + 1],
                      let clipped = TrendLineTool.clipSegmentPoints(
                          p1: p1, p2: p2, subType: .segment, frame: frame
                      )
                else { continue }
                segments.append(Segment(start: clipped.start, end: clipped.end))
            }
        }
        return Elements(marks: marks, segments: segments)
    }

    /// D131/D137 单一真源命中测试：复用 `elements(anchors:mapper:).marks`，过滤 `.proxy`，仅命中视口内 `.real` 节点。
    static func hitTestNode(
        anchors: [DrawingAnchor],
        point: CGPoint,
        mapper: CoordinateMapper,
        hitRadius: CGFloat = DrawingNodeGeometry.hitRadius
    ) -> Int? {
        let visible: [(index: Int, at: CGPoint)] = elements(anchors: anchors, mapper: mapper).marks
            .compactMap { mark -> (index: Int, at: CGPoint)? in
                guard case let .real(i, p) = mark else { return nil }
                return (index: i, at: p)
            }
        return DrawingNodeGeometry.nearestNode(to: point, among: visible, radius: hitRadius)
    }
}
