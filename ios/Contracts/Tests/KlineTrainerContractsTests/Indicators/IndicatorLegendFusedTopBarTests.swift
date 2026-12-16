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
            hasPeriodLabel: true
        )
        #expect(band.topBarRect == .zero)
        #expect(band.toggleIconRect == .zero)
        #expect(band.rows.count == 1)
        #expect(band.mainScrollRect == CGRect(x: 6, y: 0, width: 390 - 6 - 52, height: 21))
    }

    @Test("Fused top bar stays constant single-row and computes horizontal scroll metrics")
    func fusedTopBarSingleRowHorizontalScroll() {
        let items = (1...12).map { IndicatorLegendItem(text: "MA\($0):123.45", colorRole: .slot(0)) }
        let frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(band.safeBandHeight == 24)
        #expect(band.topBarRect == CGRect(x: 0, y: 0, width: 390, height: 24))
        #expect(band.toggleIconRect == CGRect(x: 358, y: 0, width: 32, height: 24))
        #expect(band.mainScrollRect == CGRect(x: 54, y: 0, width: 390 - 54 - 32, height: 24))
        #expect(band.hasOverflow == true)
        #expect(band.maxHorizontalScrollOffset > 0)
        #expect(abs(band.maxHorizontalScrollOffset - (band.mainContentWidth - band.mainScrollRect.width)) < 1e-6)

        // Single row always holds all items without wrapping
        #expect(band.rows.count == 1)
        #expect(band.rows[0].items == items)
        #expect(band.rows[0].frame.minX == 54)
        #expect(band.rows[0].frame.maxX == 358)
    }

    @Test("Empty items in fused style still reserve header topBarRect and toggleIconRect")
    func emptyItemsReserveHeader() {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 200)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: [],
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(band.safeBandHeight == 24)
        #expect(band.topBarRect == CGRect(x: 0, y: 0, width: 390, height: 24))
        #expect(band.toggleIconRect == CGRect(x: 358, y: 0, width: 32, height: 24))
        #expect(band.rows.isEmpty)
        #expect(band.maxHorizontalScrollOffset == 0)
    }

    @Test("Ultra-compact heights (40..92pt) degrade gracefully without collapsing to zero")
    func ultraCompactDegradation() {
        let item = [IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0))]
        for h in [40.0, 60.0, 80.0, 92.0] {
            let band = IndicatorLegendLayout.resolveMainBand(
                items: item,
                mainFrame: CGRect(x: 0, y: 0, width: 390, height: h),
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
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(tiny.safeBandHeight == 0)
        #expect(tiny.topBarRect == .zero)
    }

    @Test("Legend-only topBarStyle uses full row width, exposes hitRect as topBarRect when non-empty, and returns 0 when items empty")
    func legendOnlyTopBarStyle() {
        let items = [
            IndicatorLegendItem(text: "MA5:10.00", colorRole: .slot(0)),
            IndicatorLegendItem(text: "MA10:10.50", colorRole: .slot(1))
        ]
        let frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .legendOnly
        )
        #expect(band.topBarRect == band.hitRect)
        #expect(band.topBarRect == CGRect(x: 0, y: 0, width: 390, height: 21))
        #expect(band.toggleIconRect == .zero)
        #expect(band.rows.count == 1)
        #expect(band.rows[0].frame.minX == 6)
        #expect(band.rows[0].frame.maxX == 382)
        #expect(band.mainScrollRect == CGRect(x: 6, y: 0, width: 390 - 6 - 8, height: 21))

        let emptyBand = IndicatorLegendLayout.resolveMainBand(
            items: [],
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .legendOnly
        )
        #expect(emptyBand.safeBandHeight == 0)
        #expect(emptyBand.topBarRect == .zero)
        #expect(emptyBand.toggleIconRect == .zero)
    }

    @Test("Compact multi-grid fused top bar uses tighter reserves and narrower content width")
    func compactMultiGridFusedTopBarReservesAndWidth() {
        let items = [
            IndicatorLegendItem(text: "BOLL(20,2)", colorRole: .slot(0)),
            IndicatorLegendItem(text: "UPPER:10.50", colorRole: .slot(1)),
            IndicatorLegendItem(text: "MID:10.00", colorRole: .slot(2)),
            IndicatorLegendItem(text: "LOWER:9.50", colorRole: .slot(3))
        ]
        let frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        let standard = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle,
            compactMainLegend: false
        )
        let compact = IndicatorLegendLayout.resolveMainBand(
            items: items,
            mainFrame: frame,
            hasPeriodLabel: true,
            topBarStyle: .fusedLeadingPeriodTrailingToggle,
            compactMainLegend: true
        )
        #expect(compact.topBarRect == CGRect(x: 0, y: 0, width: 320, height: 24))
        #expect(compact.mainScrollRect == CGRect(x: 42, y: 0, width: 240, height: 24))
        #expect(compact.toggleIconRect == CGRect(x: 320 - 38, y: 0, width: 38, height: 24))
        #expect(compact.mainContentWidth < standard.mainContentWidth)
    }
}
