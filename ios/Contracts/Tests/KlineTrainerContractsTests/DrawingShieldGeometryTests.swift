import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct DrawingShieldGeometryTests {

    private let upper = CGRect(x: 0, y: 0, width: 390, height: 300)
    private let lower = CGRect(x: 0, y: 301, width: 390, height: 300)
    private let full = CGRect(x: 0, y: 0, width: 390, height: 600)

    @Test("Style shields handle clearAll, pendingAll in dual, and unmounted hidden panel in single without deadlock")
    func styleShieldsSingleAndDual() {
        #expect(DrawingShieldGeometry.resolveStyleShields(
            paneMode: .dual,
            stylePanelVisible: false,
            overlayFrame: CGRect(x: 8, y: 8, width: 374, height: 100),
            upperFrame: upper,
            lowerFrame: lower
        ) == .clearAll)

        // Dual missing lowerFrame waits (.pendingAll)
        #expect(DrawingShieldGeometry.resolveStyleShields(
            paneMode: .dual,
            stylePanelVisible: true,
            overlayFrame: CGRect(x: 8, y: 8, width: 374, height: 100),
            upperFrame: upper,
            lowerFrame: nil
        ) == .pendingAll)

        // Single(.upper) with nil lowerFrame resolves cleanly (lower == .unshielded)
        let singleUpperOverlay = CGRect(x: 8, y: 400, width: 374, height: 120)
        let resUpper = DrawingShieldGeometry.resolveStyleShields(
            paneMode: .single(.upper),
            stylePanelVisible: true,
            overlayFrame: singleUpperOverlay,
            upperFrame: full,
            lowerFrame: nil
        )
        #expect(resUpper == .resolved(upper: .rect(singleUpperOverlay), lower: .unshielded))

        // Single(.lower) with nil upperFrame resolves panel-local intersection cleanly
        let lowerFull = CGRect(x: 0, y: 100, width: 390, height: 500)
        let overlayInLower = CGRect(x: 8, y: 110, width: 374, height: 90)
        let resLower = DrawingShieldGeometry.resolveStyleShields(
            paneMode: .single(.lower),
            stylePanelVisible: true,
            overlayFrame: overlayInLower,
            upperFrame: nil,
            lowerFrame: lowerFull
        )
        #expect(resLower == .resolved(
            upper: .unshielded,
            lower: .rect(CGRect(x: 8, y: 10, width: 374, height: 90))
        ))
    }

    @Test("Text-input shields resolve single-pane without stalling on hidden panel frame")
    func textInputShieldsSingleAndDual() {
        let bar = CGRect(x: 0, y: 540, width: 390, height: 48)
        #expect(DrawingShieldGeometry.resolveTextInputShields(
            paneMode: .dual,
            showsTextInputBar: false,
            overlayFrame: bar,
            upperFrame: upper,
            lowerFrame: lower
        ) == .clearAll)

        #expect(DrawingShieldGeometry.resolveTextInputShields(
            paneMode: .dual,
            showsTextInputBar: true,
            overlayFrame: bar,
            upperFrame: upper,
            lowerFrame: nil
        ) == .hold)

        let resSingleLower = DrawingShieldGeometry.resolveTextInputShields(
            paneMode: .single(.lower),
            showsTextInputBar: true,
            overlayFrame: bar,
            upperFrame: nil,
            lowerFrame: lower
        )
        #expect(resSingleLower == .resolved(
            upper: nil,
            lower: CGRect(x: 0, y: 239, width: 390, height: 48)
        ))
    }
}
