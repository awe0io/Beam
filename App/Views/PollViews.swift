import BeamCore
import SwiftUI

/// 新建投票：问题、选项（写到最后一格自动多一格）、能不能选多个。
struct PollComposer: View {
    let onSend: @MainActor (PollDraft) async -> String?
    let onDone: () -> Void

    private enum Field: Hashable { case question, option(Int) }

    @State private var draft = PollDraft()
    @State private var isSending = false
    @State private var error: String?
    @FocusState private var focus: Field?

    var body: some View {
        BeamForm {
            Section("问题") {
                TextField("想问大家什么", text: $draft.question, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focus, equals: .question)
                    .accessibilityIdentifier("poll-question")
            }
            Section {
                ForEach(draft.options.indices, id: \.self) { index in
                    TextField("选项 \(index + 1)", text: option(index))
                        .focused($focus, equals: .option(index))
                        .submitLabel(index + 1 < PollDraft.maxOptions ? .next : .done)
                        .onSubmit { focus = draft.options.indices.contains(index + 1) ? .option(index + 1) : nil }
                }
            } header: {
                Text("选项")
            } footer: {
                if draft.hasDuplicates {
                    Text("有两个选项一样").foregroundStyle(Color.beamDanger)
                } else if !draft.fits {
                    Text("字太多了，一条消息放不下").foregroundStyle(Color.beamDanger)
                } else {
                    Text("最多 \(PollDraft.maxOptions) 个，空着的不算")
                }
            }
            Section {
                Toggle("可以选多个", isOn: $draft.allowsMultiple)
            }
        }
        .navigationTitle("新建投票")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            Button(action: send) {
                OnboardingButtonLabel(title: String(localized: "发送"), isWorking: isSending)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(!draft.canSend || !draft.fits || isSending)
            .padding(.bottom, 12)
            .accessibilityIdentifier("poll-send")
        }
        .topNotice(String(localized: "没成功"), message: $error)
        // 写了一半的投票，往下一拉就没了：有字的时候不让拉掉，用返回键退出。
        .interactiveDismissDisabled(!draft.isEmpty)
        .onAppear { focus = .question }
    }

    private func option(_ index: Int) -> Binding<String> {
        Binding {
            draft.options.indices.contains(index) ? draft.options[index] : ""
        } set: { text in
            guard draft.options.indices.contains(index) else { return }
            draft.options[index] = text
            if index == draft.options.count - 1, !text.isEmpty, draft.options.count < PollDraft.maxOptions {
                draft.options.append("")
            }
        }
    }

    private func send() {
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            if let message = await onSend(draft) { error = message } else { onDone() }
        }
    }
}

/// 聊天里的一个投票：点选项就投，再点一下撤掉；票数、比例条、一共几人投了。
struct PollBubble: View {
    let poll: Poll
    let isOwn: Bool
    /// 现在能不能投（还没发到服务器、聊天里人不对时不能）。
    let isEnabled: Bool
    let onVote: ([String]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var secondary: Color { isOwn ? Color.white.opacity(0.88) : .beamSecondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(poll.question)
                    .font(.body.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(secondary)
            }
            .accessibilityElement(children: .combine)
            VStack(spacing: 6) {
                ForEach(poll.options) { option in row(option) }
            }
            Text(footer)
                .font(.caption)
                .foregroundStyle(secondary)
                .monospacedDigit()
        }
        .foregroundStyle(isOwn ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(width: 270, alignment: .leading)
        .background(isOwn ? Color.ownBubble : Color.incomingBubble, in: .beamMedium)
        .animation(Motion.standard(reduceMotion), value: poll)
    }

    private var subtitle: String {
        if poll.isEnded { return String(localized: "投票已结束") }
        return poll.allowsMultiple ? String(localized: "投票 · 可以选多个") : String(localized: "投票 · 选一个")
    }

    private var footer: String {
        guard poll.showsResults else { return String(localized: "结束后才显示结果") }
        return poll.voters == 0 ? String(localized: "还没有人投") : String(localized: "\(poll.voters) 人投了")
    }

    private func row(_ option: Poll.Option) -> some View {
        let isWinner = poll.winners.contains(option.id)
        let selection = poll.selection(tapping: option.id)
        return Button {
            if let selection { onVote(selection) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: option.isMine ? "checkmark.circle.fill" : (poll.isEnded ? "circle.dotted" : "circle"))
                    .font(.body)
                    .foregroundStyle(option.isMine ? (isOwn ? Color.white : Color.accentColor) : secondary)
                    .contentTransition(.symbolEffect(.replace))
                Text(option.text)
                    .font(.subheadline.weight(isWinner ? .semibold : .regular))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if poll.showsResults {
                    Text(option.votes, format: .number)
                        .font(.subheadline.weight(isWinner ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isWinner ? (isOwn ? Color.white : Color.primary) : secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .background(alignment: .leading) {
                // 比例条就是这一行的底，投的人越多铺得越满。
                GeometryReader { proxy in
                    Rectangle()
                        .fill(isOwn ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.18))
                        .frame(width: poll.showsResults ? proxy.size.width * poll.share(of: option) : 0)
                }
            }
            .background(isOwn ? Color.white.opacity(0.12) : Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || selection == nil)
        .accessibilityLabel(option.text)
        .accessibilityValue(value(option))
        .accessibilityAddTraits(option.isMine ? .isSelected : [])
    }

    private func value(_ option: Poll.Option) -> String {
        poll.showsResults ? String(localized: "\(option.votes) 票") : ""
    }
}
