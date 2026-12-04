// ios/Contracts/Tests/KlineTrainerContractsTests/Render/TextToolRenderTests.swift
#if canImport(UIKit)
import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("P3 文字工具 UIKit 渲染与点击闭环（Catalyst）", .serialized)
@MainActor
struct TextToolRenderTests {

    private func makeTextMapper() -> CoordinateMapper {
        let viewport = ChartViewport(
            startIndex: 0,
            visibleCount: 60,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 6, candleWidth: 4, gap: 2),
            priceRange: PriceRange(min: 10, max: 30),
            mainChartFrame: CGRect(x: 0, y: 0, width: 320, height: 220)
        )
        return CoordinateMapper(viewport: viewport, displayScale: 1)
    }

    private func renderPixels(
        drawings: [DrawingObject],
        scheme: AppColorScheme = .light,
        selectedID: DrawingID? = nil,
        editingTextID: DrawingID? = nil
    ) -> [UInt8] {
        let w = 320
        let h = 220
        let view = KLineView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        let cs = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            // UIGraphicsPushContext 让 NSAttributedString.draw 在纯 CGContext 中可用并翻转到 top-down 逻辑坐标系
            UIGraphicsPushContext(ctx)
            defer { UIGraphicsPopContext() }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            view.drawDrawings(
                ctx: ctx,
                mapper: makeTextMapper(),
                drawings: drawings,
                period: .m60,
                scheme: scheme,
                selectedDrawingID: selectedID,
                editingTextDrawingID: editingTextID,
                tools: DrawingToolRegistry.tools
            )
        }
        return bytes
    }

    private func nonZeroAlphaCount(_ bytes: [UInt8]) -> Int {
        stride(from: 3, to: bytes.count, by: 4).reduce(0) { count, idx in
            count + (bytes[idx] > 10 ? 1 : 0)
        }
    }

    private func makeTextDrawing(
        id: DrawingID = "t1",
        text: String = "突破前高",
        form: TextForm,
        token: DrawingColorToken = .orange
    ) -> DrawingObject {
        let mapper = makeTextMapper()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 24, price: 20)
        let tail: DrawingAnchor? = (form == .plain) ? nil : TextTool.defaultTailAnchor(from: anchor, mapper: mapper)
        return DrawingObject(
            id: id,
            toolType: .text,
            anchors: [anchor],
            isExtended: false,
            panelPosition: 0,
            revealTick: 50,
            period: .m60,
            colorToken: token,
            text: text,
            fontSize: 14,
            textColorToken: token,
            textForm: form,
            tailAnchor: tail
        )
    }

    @Test("P3 文字工具：三种形式（borderTransparent / borderFilled / plain）真 KLineView 绘制非空且像素彼此可区分")
    func threeFormsRenderDistinctNonEmptyPixels() {
        let bTransparent = renderPixels(drawings: [makeTextDrawing(form: .borderTransparent)])
        let bFilled = renderPixels(drawings: [makeTextDrawing(form: .borderFilled)])
        let bPlain = renderPixels(drawings: [makeTextDrawing(form: .plain)])

        #expect(nonZeroAlphaCount(bTransparent) > 40)
        #expect(nonZeroAlphaCount(bFilled) > 40)
        #expect(nonZeroAlphaCount(bPlain) > 30)
        #expect(bTransparent != bFilled)
        #expect(bFilled != bPlain)
        #expect(bTransparent != bPlain)

        let lightAdaptive = renderPixels(
            drawings: [makeTextDrawing(form: .borderFilled, token: .black)],
            scheme: .light
        )
        let darkAdaptive = renderPixels(
            drawings: [makeTextDrawing(form: .borderFilled, token: .black)],
            scheme: .dark
        )
        #expect(nonZeroAlphaCount(lightAdaptive) > 40)
        #expect(nonZeroAlphaCount(darkAdaptive) > 40)
        #expect(lightAdaptive != darkAdaptive)
    }

    @Test("P3 文字工具：活跃 .creating 与 .editing 空草稿预览绘制占位轮廓")
    func emptyPlaceholderRendersOnlyForActiveDraftOrEditingID() {
        let creatingPreview = makeTextDrawing(
            id: DrawingSession.textDraftPreviewID,
            text: "",
            form: .borderTransparent
        )
        let editingDraft = makeTextDrawing(id: "edit-1", text: "", form: .borderTransparent)
        let normalEmpty = makeTextDrawing(id: "other-1", text: "", form: .borderTransparent)

        let pxCreating = renderPixels(drawings: [creatingPreview], editingTextID: nil)
        let pxEditing = renderPixels(drawings: [editingDraft], editingTextID: "edit-1")
        let pxIgnored = renderPixels(drawings: [normalEmpty], editingTextID: "edit-1")

        #expect(nonZeroAlphaCount(pxCreating) > 30)
        #expect(nonZeroAlphaCount(pxEditing) > 30)
        #expect(nonZeroAlphaCount(pxIgnored) == 0)
    }

    @Test("P3 文字工具：ChartContainerView.handleDrawingTap 落 .text 进创建态，再点图区一次定稿不落第二个气泡")
    func coordinatorTapCreatesTextThenDismissesAndCommitsOnSecondTap() {
        let (engine, _) = TrainingEngineBounceWiringTests.makeEngine(count: 200, tick: 150)
        engine.beginDrawingSession(tool: .text)
        engine.drawingSession.setShield(.unshielded, panel: .upper)
        engine.drawingSession.setShield(.unshielded, panel: .lower)

        let bounds = CGRect(x: 0, y: 0, width: 390, height: 240)
        let coordinator = ChartContainerView(panel: .lower, engine: engine).makeCoordinator()
        let view = KLineView(frame: bounds)
        coordinator.attach(to: view)
        coordinator.rebuildRenderState(bounds: bounds)

        let vp = view.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: 1)
        let p1 = CGPoint(x: mapper.indexToX(vp.startIndex + 8), y: vp.mainChartFrame.midY)
        let p2 = CGPoint(x: mapper.indexToX(vp.startIndex + 16), y: vp.mainChartFrame.midY)

        coordinator.handleDrawingTapForTesting(at: p1)
        #expect(engine.drawingSession.isTextEditingActive == true)
        #expect(engine.drawings.isEmpty)

        engine.drawingSession.updateTextDraft("支撑位")
        coordinator.handleDrawingTapForTesting(at: p2)

        #expect(engine.drawingSession.isTextEditingActive == false)
        #expect(engine.drawings.count == 1)
        #expect(engine.drawings.first?.toolType == .text)
        #expect(engine.drawings.first?.text == "支撑位")
    }

    @Test("P3 文字 UI：DrawingTextStyleParams、DrawingTextInputBar 与 DrawingStylePanel(toolType: .text) 在 ImageRenderer 下正常渲染")
    func textStylePanelAndInputBarRenderViaImageRenderer() throws {
        let session = DrawingSession()
        session.activate(tool: .text)

        for scheme in [AppColorScheme.light, .dark] {
            let panelRenderer = ImageRenderer(
                content: DrawingStylePanel(
                    session: session,
                    scheme: scheme,
                    position: .bottom,
                    style: DrawingDefaultStyle(),
                    styleEnabled: true,
                    toolType: .text,
                    textStyle: DrawingTextDefaultStyle(),
                    onStyleChange: { _ in },
                    onTextStyleChange: { _ in },
                    onSelectTool: { _ in },
                    onTogglePosition: {}
                ).frame(width: 374)
            )
            panelRenderer.scale = 1
            let panelImg = try #require(panelRenderer.uiImage)
            #expect(panelImg.size.width > 100)
            #expect(panelImg.size.height > 40)
        }

        let inputRenderer = ImageRenderer(
            content: DrawingTextInputBar(
                text: .constant("右侧突破"),
                isKeyboardFocused: .constant(false),
                onSubmitText: {},
                onDismissTap: {}
            ).frame(width: 374)
        )
        inputRenderer.scale = 1
        let inputImg = try #require(inputRenderer.uiImage)
        #expect(inputImg.size.width > 100)
        #expect(inputImg.size.height > 30)
    }
}
#endif
