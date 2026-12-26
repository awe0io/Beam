import BeamCore
import SwiftUI

/// “文字格式”：一页大的输入框，下面一排粗体、斜体、下划线、删除线、等宽。选中一段点了就变，没选中管后面打的字。
/// 单独一页，不挤进聊天的输入栏：平时打字不受影响，也看得到整段的样子。
struct FormattedComposer: View {
    let isEditing: Bool
    /// 返回 nil 是交出去了，否则是一句给人看的原因。
    let onSend: @MainActor (FormattedText) async -> String?
    /// 没发就离开了：把写了一半的交回去。
    let onLeave: (FormattedText) -> Void
    let onDone: () -> Void

    @Environment(\.fontResolutionContext) private var fontContext
    @State private var text: AttributedString
    @State private var selection = AttributedTextSelection()
    @State private var isSending = false
    @State private var isDone = false
    @State private var error: String?
    @FocusState private var isFocused: Bool

    init(initial: FormattedText, isEditing: Bool = false, onSend: @escaping @MainActor (FormattedText) async -> String?,
         onLeave: @escaping (FormattedText) -> Void, onDone: @escaping () -> Void) {
        _text = State(initialValue: RichText.editable(initial))
        self.isEditing = isEditing
        self.onSend = onSend
        self.onLeave = onLeave
        self.onDone = onDone
    }

    private struct Tool: Identifiable {
        let style: FormattedText.Style
        let icon: String
        let title: String
        var id: Int { style.rawValue }
    }

    private static var tools: [Tool] {
        [
            Tool(style: .bold, icon: "bold", title: String(localized: "粗体")),
            Tool(style: .italic, icon: "italic", title: String(localized: "斜体")),
            Tool(style: .underline, icon: "underline", title: String(localized: "下划线")),
            Tool(style: .strikethrough, icon: "strikethrough", title: String(localized: "删除线")),
            Tool(style: .code, icon: "chevron.left.forwardslash.chevron.right", title: String(localized: "等宽")),
        ]
    }

    private var isEmpty: Bool { text.characters.allSatisfy(\.isWhitespace) }

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .font(.body)
            .focused($isFocused)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 15)
            .padding(.top, 8)
            .overlay(alignment: .topLeading) {
                if text.characters.isEmpty {
                    Text("写点什么…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("format-input")
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            .navigationTitle(isEditing ? String(localized: "编辑消息") : String(localized: "文字格式"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .topNotice(String(localized: "没成功"), message: $error)
            .interactiveDismissDisabled(isEditing && !isEmpty)
            .onAppear { isFocused = true }
            .onDisappear {
                if !isDone { onLeave(RichText.formatted(text, in: fontContext)) }
            }
    }

    private var bar: some View {
        let current = RichText.style(of: selection.typingAttributes(in: text), in: fontContext)
        return HStack(spacing: 4) {
            ForEach(Self.tools) { tool in
                let isOn = current.contains(tool.style)
                Button { toggle(tool.style, on: !isOn) } label: {
                    Image(systemName: tool.icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                        .frame(maxWidth: 52, minHeight: 44)
                        .background(isOn ? Color.accentColor.opacity(0.14) : .clear, in: .beamMedium)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            Spacer(minLength: 8)
            Button(action: send) {
                Image(systemName: isEditing ? "checkmark" : "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(isEmpty || isSending ? Color.secondary.opacity(0.25) : Color.ownBubble, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isEmpty || isSending)
            .accessibilityLabel(isEditing ? String(localized: "保存修改") : String(localized: "发送"))
            .accessibilityIdentifier("format-send")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.beamSurface)
        .overlay(alignment: .top) { HairlineDivider(leading: 0) }
    }

    private func toggle(_ style: FormattedText.Style, on: Bool) {
        let context = fontContext
        text.transformAttributes(in: &selection) { attributes in
            var current = RichText.style(of: attributes, in: context)
            if on { current.insert(style) } else { current.remove(style) }
            RichText.apply(current, to: &attributes)
        }
    }

    private func send() {
        let formatted = RichText.formatted(text, in: fontContext).trimmed()
        guard !formatted.runs.isEmpty, !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            if let message = await onSend(formatted) {
                error = message
            } else {
                isDone = true
                onDone()
            }
        }
    }
}
