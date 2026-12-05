// Sources/KlineTrainerContracts/UI/DrawingTextInputBar.swift
#if canImport(UIKit)
import SwiftUI
import UIKit

/// 上报文字输入条卡片在 `.named("chart")` 坐标系中的可见矩形（不含底部防键盘推起边距），供点击盾屏蔽穿透。
struct DrawingTextInputShieldFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let v = nextValue() { value = v }
    }
}

/// 文字标注防遮挡输入条（§8 + Q2）：
/// - 键盘弹出时紧贴键盘顶部，收起后紧贴 `DrawingBottomBar` 顶边上方；
/// - 测量卡片自身几何并吞掉点击，避免误触穿透到底层 K 线；
/// - 回车/「完成」仅收起键盘并保留输入框供再点编辑；点击图表任意处才会提交定稿。
struct DrawingTextInputBar: View {
    @Binding var text: String
    @Binding var isKeyboardFocused: Bool
    var bottomBarHeight: CGFloat = BottomBarMetrics.height
    let onSubmitText: () -> Void
    let onDismissTap: () -> Void

    @FocusState private var fieldFocused: Bool
    @State private var keyboardOverlapHeight: CGFloat = 0

    private var bottomLift: CGFloat {
        max(8, keyboardOverlapHeight - bottomBarHeight + 8)
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("输入标注...", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($fieldFocused)
                .submitLabel(.done)
                .onSubmit {
                    isKeyboardFocused = false
                    fieldFocused = false
                    onSubmitText()
                }
                .accessibilityIdentifier("drawingTextInputField")

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空文字")
            }

            Button {
                onDismissTap()
            } label: {
                Text("完成")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityLabel("完成输入")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 42)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.28), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture {
            isKeyboardFocused = true
            fieldFocused = true
        }
        .background(GeometryReader { g in
            Color.clear.preference(key: DrawingTextInputShieldFrameKey.self, value: g.frame(in: .named("chart")))
        })
        .padding(.horizontal, 10)
        .padding(.bottom, bottomLift)
        .accessibilityIdentifier("drawingTextInputBar")
        .onAppear {
            fieldFocused = isKeyboardFocused
        }
        .onChange(of: isKeyboardFocused) { _, newValue in
            if fieldFocused != newValue {
                fieldFocused = newValue
            }
        }
        .onChange(of: fieldFocused) { _, newValue in
            if isKeyboardFocused != newValue {
                isKeyboardFocused = newValue
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            updateKeyboardOverlap(from: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardOverlapHeight = 0
        }
    }

    private func updateKeyboardOverlap(from notification: Notification) {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return
        }
        let screenHeight: CGFloat = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .screen.bounds.height
            ?? UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }
                .first
            ?? endFrame.maxY
        let overlap = max(0, screenHeight - endFrame.minY)
        keyboardOverlapHeight = overlap
    }
}
#endif
