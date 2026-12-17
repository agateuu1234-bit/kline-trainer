import CoreGraphics
import Foundation

/// Single revealed intraday data point mapped into plot coordinates (`WP-A7`).
public struct IntradayPoint: Equatable, Sendable {
    public let slotIndex: Int
    public let dayIndex: Int
    public let x: CGFloat
    public let priceY: CGFloat
    public let vwapY: CGFloat
    public let close: Double
    public let vwap: Double
    public let volume: Int64
    public let amount: Double?
    public let datetime: Int64
    public let globalTick: Int
    /// `+1` up, `-1` down, `0` flat relative to prior price (`previousClose` for first point).
    public let volumeDirection: Int

    public init(
        slotIndex: Int,
        dayIndex: Int,
        x: CGFloat,
        priceY: CGFloat,
        vwapY: CGFloat,
        close: Double,
        vwap: Double,
        volume: Int64,
        amount: Double?,
        datetime: Int64,
        globalTick: Int,
        volumeDirection: Int
    ) {
        self.slotIndex = slotIndex
        self.dayIndex = dayIndex
        self.x = x
        self.priceY = priceY
        self.vwapY = vwapY
        self.close = close
        self.vwap = vwap
        self.volume = volume
        self.amount = amount
        self.datetime = datetime
        self.globalTick = globalTick
        self.volumeDirection = volumeDirection
    }
}

public struct IntradayDaySlice: Equatable, Sendable {
    public let dayIndex: Int
    public let dateLabel: String
    public let startSlot: Int
    public let slotCount: Int
    public let dividerX: CGFloat?
    public let centerX: CGFloat

    public init(
        dayIndex: Int,
        dateLabel: String,
        startSlot: Int,
        slotCount: Int,
        dividerX: CGFloat?,
        centerX: CGFloat
    ) {
        self.dayIndex = dayIndex
        self.dateLabel = dateLabel
        self.startSlot = startSlot
        self.slotCount = slotCount
        self.dividerX = dividerX
        self.centerX = centerX
    }
}

public struct IntradayPriceAxisTick: Equatable, Sendable {
    public let y: CGFloat
    public let priceText: String
    public let percentText: String
    /// `+1` above baseline, `-1` below baseline, `0` at 0.00% baseline.
    public let direction: Int

    public init(y: CGFloat, priceText: String, percentText: String, direction: Int) {
        self.y = y
        self.priceText = priceText
        self.percentText = percentText
        self.direction = direction
    }
}

public struct IntradayTimeAxisTick: Equatable, Sendable {
    public let x: CGFloat
    public let text: String
    /// `-1` left-aligned, `0` centered, `+1` right-aligned.
    public let alignment: Int

    public init(x: CGFloat, text: String, alignment: Int) {
        self.x = x
        self.text = text
        self.alignment = alignment
    }
}

public struct IntradayVolumeBar: Equatable, Sendable {
    public let x: CGFloat
    public let width: CGFloat
    public let topY: CGFloat
    public let bottomY: CGFloat
    public let direction: Int

    public init(x: CGFloat, width: CGFloat, topY: CGFloat, bottomY: CGFloat, direction: Int) {
        self.x = x
        self.width = width
        self.topY = topY
        self.bottomY = bottomY
        self.direction = direction
    }
}

public struct IntradayMarkerPoint: Equatable, Sendable {
    public let x: CGFloat
    public let y: CGFloat
    public let direction: TradeDirection
    public let globalTick: Int

    public init(x: CGFloat, y: CGFloat, direction: TradeDirection, globalTick: Int) {
        self.x = x
        self.y = y
        self.direction = direction
        self.globalTick = globalTick
    }
}

public struct IntradayCrosshairResolved: Equatable, Sendable {
    public let snappedPointIndex: Int
    public let point: IntradayPoint
    public let horizontalY: CGFloat
    public let verticalX: CGFloat
    public let priceLabelText: String
    public let percentLabelText: String
    public let timeLabelText: String

    public init(
        snappedPointIndex: Int,
        point: IntradayPoint,
        horizontalY: CGFloat,
        verticalX: CGFloat,
        priceLabelText: String,
        percentLabelText: String,
        timeLabelText: String
    ) {
        self.snappedPointIndex = snappedPointIndex
        self.point = point
        self.horizontalY = horizontalY
        self.verticalX = verticalX
        self.priceLabelText = priceLabelText
        self.percentLabelText = percentLabelText
        self.timeLabelText = timeLabelText
    }
}

public struct IntradayRenderState: Equatable, Sendable {
    public let mode: IntradayChartMode
    public let atomicPeriod: Period
    public let previousClose: Double
    public let priceRange: PriceRange
    public let maxVolume: Int64
    public let totalSlots: Int
    public let slotsPerDay: Int
    public let topBarRect: CGRect
    public let toggleIconRect: CGRect
    public let readoutRect: CGRect
    public let mainPlotFrame: CGRect
    public let volumePlotFrame: CGRect
    public let timeAxisRect: CGRect
    public let baselineY: CGFloat
    public let points: [IntradayPoint]
    public let days: [IntradayDaySlice]
    public let priceAxisTicks: [IntradayPriceAxisTick]
    public let timeAxisTicks: [IntradayTimeAxisTick]
    public let volumeBars: [IntradayVolumeBar]
    public let markers: [IntradayMarkerPoint]
    public let crosshair: IntradayCrosshairResolved?
    public let syncedCrosshairX: CGFloat?
    public let syncedTimeLabel: String?
    public let syncedPointIndex: Int?
    public let syncedHighlightBandRect: CGRect?

    public init(
        mode: IntradayChartMode,
        atomicPeriod: Period,
        previousClose: Double,
        priceRange: PriceRange,
        maxVolume: Int64,
        totalSlots: Int,
        slotsPerDay: Int,
        topBarRect: CGRect,
        toggleIconRect: CGRect,
        readoutRect: CGRect,
        mainPlotFrame: CGRect,
        volumePlotFrame: CGRect,
        timeAxisRect: CGRect,
        baselineY: CGFloat,
        points: [IntradayPoint],
        days: [IntradayDaySlice],
        priceAxisTicks: [IntradayPriceAxisTick],
        timeAxisTicks: [IntradayTimeAxisTick],
        volumeBars: [IntradayVolumeBar],
        markers: [IntradayMarkerPoint],
        crosshair: IntradayCrosshairResolved?,
        syncedCrosshairX: CGFloat?,
        syncedTimeLabel: String?,
        syncedPointIndex: Int?,
        syncedHighlightBandRect: CGRect?
    ) {
        self.mode = mode
        self.atomicPeriod = atomicPeriod
        self.previousClose = previousClose
        self.priceRange = priceRange
        self.maxVolume = maxVolume
        self.totalSlots = totalSlots
        self.slotsPerDay = slotsPerDay
        self.topBarRect = topBarRect
        self.toggleIconRect = toggleIconRect
        self.readoutRect = readoutRect
        self.mainPlotFrame = mainPlotFrame
        self.volumePlotFrame = volumePlotFrame
        self.timeAxisRect = timeAxisRect
        self.baselineY = baselineY
        self.points = points
        self.days = days
        self.priceAxisTicks = priceAxisTicks
        self.timeAxisTicks = timeAxisTicks
        self.volumeBars = volumeBars
        self.markers = markers
        self.crosshair = crosshair
        self.syncedCrosshairX = syncedCrosshairX
        self.syncedTimeLabel = syncedTimeLabel
        self.syncedPointIndex = syncedPointIndex
        self.syncedHighlightBandRect = syncedHighlightBandRect
    }
}
