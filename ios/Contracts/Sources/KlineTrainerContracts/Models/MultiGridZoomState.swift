import Foundation

/// Transient session state captured when temporarily zooming a multi-grid cell to `1×1`.
/// Never persisted into pending training/replay archives; `SessionPeriodPaneState` serializes
/// the underlying multi-grid template and window start index instead.
public struct MultiGridZoomRestoreState: Equatable, Sendable {
    public let template: MultiGridTemplate
    public let windowStartIndex: Int
    public let zoomedPanel: PanelId
    public let originPeriod: Period

    public init(
        template: MultiGridTemplate,
        windowStartIndex: Int,
        zoomedPanel: PanelId,
        originPeriod: Period
    ) {
        self.template = template
        self.windowStartIndex = windowStartIndex
        self.zoomedPanel = zoomedPanel
        self.originPeriod = originPeriod
    }
}
