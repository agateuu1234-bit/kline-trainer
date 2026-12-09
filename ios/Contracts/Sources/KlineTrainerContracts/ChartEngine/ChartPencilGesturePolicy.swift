// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartPencilGesturePolicy.swift

import CoreGraphics
import Foundation

/// 触控来源类型（平台无关抽离，供 host 单测与 UIKit 识别器映射共用）。
public enum ChartTouchKind: Equatable, Hashable, Sendable {
    case direct
    case pencil
    case indirect
}

/// D2a Apple Pencil 与触控手势配置策略（纯逻辑）。
public enum ChartPencilGesturePolicy {
    /// 单点交互（平移/切周期/点击/长按十字光标/画线落锚与节点拖拽）允许直接手指触摸与 Apple Pencil。
    public static let singleTouchAllowedKinds: [ChartTouchKind] = [.direct, .pencil]

    /// 双指交互（双指捏合缩放/双指平移）仅由手指直接触控触发。
    public static let multiTouchAllowedKinds: [ChartTouchKind] = [.direct]

    /// 长按唤出十字光标允许位移容差（pt）：适配 Apple Pencil 笔尖落屏微滑。
    public static let longPressAllowableMovement: CGFloat = 18

    /// 自定义 K 线画布禁用系统 Scribble（随手写）手势劫持，避免 Pencil 拖动画线时误触发手写框。
    public static let shouldBeginScribbleOnCanvas: Bool = false

    /// 过滤按下候选触摸类型（仅 `.direct` 与 `.pencil` 作为有效单指/单笔交互入口）。
    public static func acceptsSingleTouchCandidate(_ kind: ChartTouchKind) -> Bool {
        singleTouchAllowedKinds.contains(kind)
    }
}

#if canImport(UIKit)
import UIKit

extension ChartPencilGesturePolicy {
    public static func allowedUIKitTouchTypes(for kinds: [ChartTouchKind]) -> [NSNumber] {
        kinds.map { kind in
            switch kind {
            case .direct:
                return NSNumber(value: UITouch.TouchType.direct.rawValue)
            case .pencil:
                return NSNumber(value: UITouch.TouchType.pencil.rawValue)
            case .indirect:
                return NSNumber(value: UITouch.TouchType.indirect.rawValue)
            }
        }
    }
}
#endif
