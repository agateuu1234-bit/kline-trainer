import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct IndicatorLegendFusedTopBarTests {

    @Test("Legacy topBarStyle preserves zero fused rects and unchanged behavior")
    func legacyTopBarUnchanged() {
        let items = [
            IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0)),
            IndicatorLegendItem(text: "MA10:10.50", colorRole: .slot(1))
        ]
        let frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            expanded: false,
            hasPeriodLabel: true
        )
        #expect(band.topBarRect == .zero)
        #expect(band.toggleIconRect == .zero)
        #expect(band.overflowBadgeRect == nil)
    }

    @Test("Fused top bar allocates row 0 between leading 54pt reserve and trailing 32pt toggle, and computes overflow badge")
    func fusedTopBarLayoutAndOverflow() throws {
        let items = (1...12).map { IndicatorLegendItem(text: "MA\($0):123.45", colorRole: .slot(0)) }
        let frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            expanded: false,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(band.safeBandHeight == 40)
        #expect(band.topBarRect == CGRect(x: 0, y: 0, width: 390, height: 40))
        #expect(band.toggleIconRect == CGRect(x: 358, y: 0, width: 32, height: 24))
        #expect(band.hasOverflow == true)
        let badgeRect = try #require(band.overflowBadgeRect)
        #expect(band.topBarRect.contains(badgeRect))

        // Row 0 respects leading 54 and trailing 32; Row 1 uses wider [6, 390-8]
        #expect(band.rows.count == 2)
        #expect(band.rows[0].frame.minX == 54)
        #expect(band.rows[0].frame.maxX == 358)
        #expect(band.rows[1].frame.minX == 6)
        #expect(band.rows[1].frame.maxX == 382)
    }

    @Test("Empty items in fused style still reserve header topBarRect and toggleIconRect")
    func emptyItemsReserveHeader() {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 200)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: [],
            mainFrame: frame,
            expanded: false,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(band.safeBandHeight == 24)
        #expect(band.topBarRect == CGRect(x: 0, y: 0, width: 390, height: 24))
        #expect(band.toggleIconRect == CGRect(x: 358, y: 0, width: 32, height: 24))
        #expect(band.rows.isEmpty)
        #expect(band.overflowBadgeRect == nil)
    }

    @Test("Ultra-compact heights (40..92pt) degrade gracefully without collapsing to zero")
    func ultraCompactDegradation() {
        let item = [IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0))]
        for h in [40.0, 60.0, 80.0, 92.0] {
            let band = IndicatorLegendLayout.resolveMainBand(
                items: item,
                mainFrame: CGRect(x: 0, y: 0, width: 390, height: h),
                expanded: false,
                hasPeriodLabel: true,
                topBarStyle: .fusedLeadingPeriodTrailingToggle
            )
            #expect(band.safeBandHeight >= 18)
            #expect(h - band.safeBandHeight >= 20)
            #expect(band.toggleIconRect.height > 0)
        }

        // Below 40 fails closed cleanly
        let tiny = IndicatorLegendLayout.resolveMainBand(
            items: item,
            mainFrame: CGRect(x: 0, y: 0, width: 390, height: 39),
            expanded: false,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(tiny.safeBandHeight == 0)
        #expect(tiny.topBarRect == .zero)
    }

    @Test("Legend-only topBarStyle uses full row width, zeros topBar/toggle rects, and returns 0 when items empty")
    func legendOnlyTopBarStyle() {
        let items = [
            IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0)),
            IndicatorLegendItem(text: "MA10:10.50", colorRole: .slot(1))
        ]
        let frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            expanded: false,
            hasPeriodLabel: true,
            topBarStyle: .legendOnly
        )
        #expect(band.topBarRect == .zero)
        #expect(band.toggleIconRect == .zero)
        #expect(band.overflowBadgeRect == nil)
        #expect(band.rows.count == 1)
        #expect(band.rows[0].frame.minX == 6)
        #expect(band.rows[0].frame.maxX == 382)

        let emptyBand = IndicatorLegendLayout.resolveMainBand(
            items: [],
            mainFrame: frame,
            expanded: false,
            hasPeriodLabel: true,
            topBarStyle: .legendOnly
        )
        #expect(emptyBand.safeBandHeight == 0)
        #expect(emptyBand.topBarRect == .zero)
        #expect(emptyBand.toggleIconRect == .zero)
    }
}
