import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@Suite("SubChartBarStyle 7种副图形态、边界与联动验证")
struct SubChartBarStyleTests {

    private static let plotFrame = CGRect(x: 8, y: 20, width: 300, height: 80)

    private static func makeVolBars(count: Int = 10, narrowSlot: Bool = false) -> [SubChartBarItem] {
        let step: CGFloat = narrowSlot ? 1.5 : 16.0
        let barW: CGFloat = narrowSlot ? 1.0 : 10.0
        return (0..<count).map { idx in
            let slotMin = plotFrame.minX + CGFloat(idx) * step
            let slotMax = slotMin + step
            let val = Double((idx % 4 + 1) * 1_000)
            let ratio = CGFloat(val / 4_000.0)
            let h = plotFrame.height * 0.85 * ratio
            let y = plotFrame.maxY - h
            return SubChartBarItem(
                rect: CGRect(x: slotMin + (step - barW) * 0.5, y: y, width: barW, height: h),
                colorRole: idx % 2 == 0 ? .candleUp : .candleDown,
                slotMinX: slotMin,
                slotMaxX: slotMax,
                numericValue: val,
                barIndex: idx
            )
        }
    }

    private static func makeMacdBars(count: Int = 10, zeroY: CGFloat = 60) -> [SubChartBarItem] {
        let step: CGFloat = 16.0
        return (0..<count).map { idx in
            let slotMin = plotFrame.minX + CGFloat(idx) * step
            let slotMax = slotMin + step
            let signedVal = (idx % 3 == 0 ? -1.0 : 1.0) * Double(idx + 1) * 0.12
            let h = CGFloat(abs(signedVal)) * 22.0
            let y = signedVal >= 0 ? zeroY - h : zeroY
            return SubChartBarItem(
                rect: CGRect(x: slotMin + 3, y: y, width: 10, height: max(1, h)),
                colorRole: signedVal >= 0 ? .macdBarPositive : .macdBarNegative,
                slotMinX: slotMin,
                slotMaxX: slotMax,
                numericValue: signedVal,
                barIndex: idx
            )
        }
    }

    @Test("SubChartBarStyle 7 种枚举元数据、容错解码与文案中性")
    func metadataAndTolerantDecoding() throws {
        #expect(SubChartBarStyle.allCases.count == 7)
        #expect(SubChartBarStyle.default == .classicBars)

        let forbidden = ["摸鱼", "防偷窥", "老板键", "stealth", "boss"]
        for style in SubChartBarStyle.allCases {
            let data = try JSONEncoder().encode(style)
            let decoded = try JSONDecoder().decode(SubChartBarStyle.self, from: data)
            #expect(decoded == style)
            let text = "\(style.displayName) \(style.shortDescription)".lowercased()
            for word in forbidden {
                #expect(!text.contains(word))
            }
        }
        let fallback = SubChartBarStyle.decodeTolerant(from: "\"unknown_future_style\"")
        #expect(fallback == .classicBars)
    }

    @Test("紧贴柱、阶梯、山峰、对称波带、热力带与细针纯几何对齐校验")
    func subChartPureGeometryLayouts() {
        let volBars = Self.makeVolBars()
        let tight = SubChartBarLayout.tightGaplessRects(bars: volBars, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(tight.count == volBars.count)
        for idx in 1..<tight.count {
            #expect(abs(tight[idx].rect.minX - tight[idx - 1].rect.maxX) <= 0.51)
        }

        let stepRuns = SubChartBarLayout.gaplessStepRuns(bars: volBars, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(stepRuns.count == 1)
        #expect(stepRuns[0].segments.count == volBars.count)
        #expect(stepRuns[0].polygonPoints.count >= volBars.count * 2 + 2)

        let macdBars = Self.makeMacdBars()
        let zeroY: CGFloat = 60
        let mountain = SubChartBarLayout.continuousMountainRuns(bars: macdBars, plotFrame: Self.plotFrame, zeroLineY: zeroY)
        #expect(mountain.count == 1)
        #expect(!mountain[0].positivePolygonPoints.isEmpty)
        #expect(!mountain[0].negativePolygonPoints.isEmpty)

        let symWave = SubChartBarLayout.symmetricZeroWaveRuns(bars: macdBars, plotFrame: Self.plotFrame, zeroLineY: zeroY)
        #expect(symWave.count == 1)
        #expect(!symWave[0].bipolarContourSegments.isEmpty)

        let heatmap = SubChartBarLayout.heatmapCells(bars: volBars, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(heatmap.count == volBars.count)
        #expect(heatmap.allSatisfy { $0.alpha >= 0.10 && $0.alpha <= 1.0 })

        let pins = SubChartBarLayout.lollipopPins(bars: macdBars, plotFrame: Self.plotFrame, zeroLineY: zeroY)
        #expect(pins.count == macdBars.count)
        #expect(pins.allSatisfy { $0.stemStart.y == zeroY && $0.headRadius >= 1.5 })
    }

    @Test("极端边界：空数组、单根、全零量、极窄槽宽、非连续分段与 NaN 均安全")
    func extremeBoundaries() {
        #expect(SubChartBarLayout.normalizedSamples(bars: [], plotFrame: Self.plotFrame, zeroLineY: nil).isEmpty)

        let single = Self.makeVolBars(count: 1)
        #expect(SubChartBarLayout.lollipopPins(bars: single, plotFrame: Self.plotFrame, zeroLineY: nil).count == 1)
        #expect(SubChartBarLayout.continuousMountainRuns(bars: single, plotFrame: Self.plotFrame, zeroLineY: nil).count == 1)

        let narrow = Self.makeVolBars(count: 8, narrowSlot: true)
        let narrowTight = SubChartBarLayout.tightGaplessRects(bars: narrow, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(narrowTight.count == 8)
        #expect(narrowTight.allSatisfy { $0.rect.width >= 0.5 && $0.rect.height >= 1.0 })

        let zeroBars = [
            SubChartBarItem(
                rect: CGRect(x: 10, y: 99, width: 8, height: 1),
                colorRole: .candleUp, slotMinX: 8, slotMaxX: 20, numericValue: 0, barIndex: 0
            ),
            SubChartBarItem(
                rect: CGRect(x: 22, y: 99, width: 8, height: 1),
                colorRole: .candleDown, slotMinX: 20, slotMaxX: 32, numericValue: 0, barIndex: 2
            ),
            SubChartBarItem(
                rect: CGRect(x: CGFloat.nan, y: 80, width: 8, height: 10),
                colorRole: .candleUp, slotMinX: 32, slotMaxX: 44, numericValue: .nan, barIndex: 3
            )
        ]
        let zeroHeat = SubChartBarLayout.heatmapCells(bars: zeroBars, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(zeroHeat.count == 2)
        #expect(zeroHeat.allSatisfy { $0.alpha.isFinite })
        let splitSteps = SubChartBarLayout.gaplessStepRuns(bars: zeroBars, plotFrame: Self.plotFrame, zeroLineY: nil)
        #expect(splitSteps.count == 2)
    }

    @Test("IndicatorRenderDataBuilder 填充槽位元数据且 RenderStateBuilder 透传 subChartBarStyle")
    @MainActor
    func builderMetadataAndRenderStatePropagation() throws {
        let engine = TrainingEngine.preview()
        engine.subChartBarStyle = .continuousMountain
        let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: CGRect(x: 0, y: 0, width: 640, height: 420))
        #expect(state.subChartBarStyle == .continuousMountain)
        let firstSub = try #require(state.subCharts.first)
        if let firstBar = firstSub.bars.first {
            #expect(firstBar.slotMinX != nil)
            #expect(firstBar.slotMaxX != nil)
            #expect(firstBar.numericValue != nil)
            #expect(firstBar.barIndex != nil)
        }
    }

    @Test("设置页同轴联动预览生成主图 + VOL + 含 DIF/DEA 的 MACD")
    func linkedPreviewCoaxialData() {
        let preview = SettingsChartStyleContent.linkedPreviewData(
            candleStyle: .extremeEnvelope,
            size: CGSize(width: 340, height: 260)
        )
        #expect(!preview.candles.isEmpty)
        #expect(preview.volumeSlot.type == .vol)
        #expect(preview.macdSlot.type == .macd)
        #expect(preview.volumeSlot.bars.count == preview.candles.count)
        #expect(preview.macdSlot.bars.count == preview.candles.count)
        #expect(preview.macdSlot.polylines.count == 2)
        #expect(preview.macdSlot.zeroLineY != nil)
    }

    #if canImport(UIKit)
    @Test("UIKit 7 种副图形态在 VOL 与 MACD 上渲染各自可区分且不遮挡 DIF/DEA 折线")
    @MainActor
    func uiKitRenderAll7SubChartStylesAndPolylineVisibility() {
        let preview = SettingsChartStyleContent.linkedPreviewData(
            candleStyle: .allSolid,
            size: CGSize(width: 320, height: 220)
        )
        var volBitmaps: Set<[UInt8]> = []
        var macdBitmaps: Set<[UInt8]> = []
        let emptyMacdOnlyLines = Self.renderSubChartBitmap(
            slot: preview.macdSlot,
            style: .classicBars,
            palette: .dark,
            scheme: .dark,
            drawBars: false
        )

        for style in SubChartBarStyle.allCases {
            let volPixels = Self.renderSubChartBitmap(
                slot: preview.volumeSlot, style: style, palette: .dark, scheme: .dark, drawBars: true
            )
            let macdPixels = Self.renderSubChartBitmap(
                slot: preview.macdSlot, style: style, palette: .dark, scheme: .dark, drawBars: true
            )
            let macdLight = Self.renderSubChartBitmap(
                slot: preview.macdSlot, style: style, palette: .light, scheme: .light, drawBars: true
            )
            #expect(macdPixels != emptyMacdOnlyLines)
            #expect(macdPixels != macdLight)
            volBitmaps.insert(volPixels)
            macdBitmaps.insert(macdPixels)

            // 验证 DIF/DEA 折线在所有副图形态上未被填充完全覆盖：只画柱 vs 画柱+折线必须存在像素差
            let macdBarsOnly = Self.renderSubChartBitmap(
                slot: preview.macdSlot, style: style, palette: .dark, scheme: .dark, drawBars: true, drawLines: false
            )
            #expect(macdPixels != macdBarsOnly)
        }
        #expect(volBitmaps.count == SubChartBarStyle.allCases.count)
        #expect(macdBitmaps.count == SubChartBarStyle.allCases.count)
    }

    @MainActor
    private static func renderSubChartBitmap(
        slot: SubChartRenderData,
        style: SubChartBarStyle,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        drawBars: Bool,
        drawLines: Bool = true
    ) -> [UInt8] {
        let width = 320
        let height = 220
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return
            }
            ctx.setFillColor(palette.background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if drawBars {
                SubChartBarUIKitRenderer.draw(
                    ctx: ctx, slot: slot, style: style, palette: palette, scheme: scheme, displayScale: 2.0
                )
            }
            if drawLines {
                for line in slot.polylines {
                    let rgba = line.resolvedColor(for: scheme)
                    ctx.setStrokeColor(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha)
                    ctx.setLineWidth(line.lineWidth)
                    for segment in line.segments where segment.count >= 2 {
                        ctx.move(to: segment[0])
                        for pt in segment.dropFirst() {
                            ctx.addLine(to: pt)
                        }
                        ctx.strokePath()
                    }
                }
            }
        }
        return pixels
    }
    #endif
}
