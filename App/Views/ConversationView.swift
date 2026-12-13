import BeamCore
import Observation
import SwiftUI

/// 一个会话：消息从旧到新，往上滑到顶加载更早的；底部悬浮的玻璃输入栏。
struct ConversationView: View {
    let route: ChatRoute

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ConversationModel()
    @FocusState private var inputFocused: Bool

    private var title: String {
        switch route {
        case .myDevices: "我的设备"
        case .room(_, let name, _): name
        }
    }

    /// 群聊里别人的消息上面写名字；私聊和“我的设备”不写。
    private var showsSenderNames: Bool {
        if case .room(_, _, let isDirect) = route { return !isDirect }
        return false
    }

    var body: some View {
        content
            .background(Color.beamBackground)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            // 二级页面隐藏底栏，底栏跟着推入、返回的进度淡出淡入（硬规则 8）。
            .hidesTabBarWithTransition()
            // 离开页面（切到别的栏）时 task 取消、停止接收，回来再接上；会话本身在 model 释放时关掉。
            .task { await model.run(route, chat: app.chat) }
            .alert("没成功", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("好") {}
            } message: {
                Text(model.error ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyState(title: "打不开这个聊天", systemImage: "exclamationmark.bubble", message: message)
        case .ready:
            messages
                .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        }
    }

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !model.reachedStart {
                    ProgressView()
                        .padding(.vertical, 12)
                        .onAppear { model.loadOlder() }
                }
                if model.messages.isEmpty, model.reachedStart {
                    emptyHint
                }
                ForEach(MessageRow.rows(for: model.messages, showsSenderNames: showsSenderNames)) { row in
                    MessageRowView(row: row)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .animation(Motion.snappy(reduceMotion), value: model.messages)
    }

    @ViewBuilder private var emptyHint: some View {
        if case .myDevices = route {
            ContentUnavailableView(
                "还没有互传过",
                systemImage: "arrow.left.arrow.right",
                description: Text("发到这里的消息，自己的每台设备都能收到。发照片和文件下个版本开放。")
            )
            .padding(.top, 40)
        } else {
            ContentUnavailableView(
                "还没有消息",
                systemImage: "lock.fill",
                description: Text("消息端到端加密，只有你们能看到。")
            )
            .padding(.top, 40)
        }
    }

    /// 悬浮的玻璃输入栏：输入框和发送按钮在同一个 GlassEffectContainer 里。
    private var inputBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("消息", text: $model.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .accessibilityIdentifier("conversation-input")
                Button(action: model.send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(model.canSend ? .white : .secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(model.canSend ? .regular.tint(.accentColor).interactive() : .regular, in: Circle())
                .disabled(!model.canSend)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("conversation-send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

// MARK: - 状态

@MainActor
@Observable
final class ConversationModel {
    enum Phase: Equatable {
        case loading, ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var messages: [ChatMessage] = []
    private(set) var reachedStart = false
    var draft = ""
    var error: String?

    @ObservationIgnored private var room: (any ChatRoom)?
    @ObservationIgnored private var isLoadingOlder = false
    @ObservationIgnored private var lastReadID: String?

    var canSend: Bool {
        room != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 第一次先打开会话，之后一直接收消息，直到页面离开（task 取消）。
    func run(_ route: ChatRoute, chat: (any ChatService)?) async {
        if room == nil {
            guard let chat else {
                phase = .failed("还在连接服务器，请稍后再试")
                return
            }
            do {
                let roomID: String = switch route {
                case .myDevices: try await chat.myDevicesRoom()
                case .room(let id, _, _): id
                }
                room = try await chat.open(roomID: roomID)
                phase = .ready
            } catch {
                phase = .failed(error.localizedDescription)
                return
            }
        }
        guard let room else { return }
        for await messages in room.messages() {
            self.messages = messages
            await markReadIfNeeded(room)
        }
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room, !text.isEmpty else { return }
        draft = ""
        Task {
            do {
                try await room.send(text: text)
            } catch {
                if draft.isEmpty { draft = text }
                self.error = error.localizedDescription
            }
        }
    }

    func loadOlder() {
        guard let room, !isLoadingOlder, !reachedStart else { return }
        isLoadingOlder = true
        Task {
            defer { isLoadingOlder = false }
            do {
                reachedStart = try await room.loadOlder()
            } catch {
                // 加载不了更早的就先停在这里，不反复转圈。
                reachedStart = true
            }
        }
    }

    /// 最后一条换了才发已读回执。
    private func markReadIfNeeded(_ room: any ChatRoom) async {
        guard let last = messages.last, last.id != lastReadID else { return }
        lastReadID = last.id
        await room.markAsRead()
    }
}

// MARK: - 消息行

/// 会话里的一行：日期分隔或一条消息（带“要不要写发送人”“和上一条是不是同一人”）。
struct MessageRow: Identifiable {
    enum Content {
        case day(String)
        case message(ChatMessage, senderName: String?, joinsPrevious: Bool)
    }

    let id: String
    let content: Content

    static func rows(for messages: [ChatMessage], showsSenderNames: Bool, calendar: Calendar = .current) -> [MessageRow] {
        var rows: [MessageRow] = []
        var previous: ChatMessage?
        for message in messages {
            let newDay = previous.map { !calendar.isDate($0.date, inSameDayAs: message.date) } ?? true
            if newDay {
                rows.append(MessageRow(id: "day-\(message.id)", content: .day(RelativeDay.title(for: message.date, calendar: calendar))))
            }
            let sameSender = !newDay && previous?.senderID == message.senderID
                && message.date.timeIntervalSince(previous?.date ?? .distantPast) < 300
            let name = showsSenderNames && !message.isOwn && !sameSender ? message.senderName : nil
            rows.append(MessageRow(id: message.id, content: .message(message, senderName: name, joinsPrevious: sameSender)))
            previous = message
        }
        return rows
    }
}

private struct MessageRowView: View {
    let row: MessageRow

    var body: some View {
        switch row.content {
        case .day(let title):
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
                .padding(.bottom, 8)
        case .message(let message, let senderName, let joinsPrevious):
            MessageBubble(message: message, senderName: senderName)
                .padding(.top, joinsPrevious ? 2 : 8)
        }
    }
}

/// 气泡：自己的靠右、强调色底白字；别人的靠左、纯色表面。发送中半透明，失败旁边一个红色感叹号。
private struct MessageBubble: View {
    let message: ChatMessage
    let senderName: String?

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOwn { Spacer(minLength: 56) }
            if message.isOwn, message.sendState == .failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .accessibilityLabel("发送失败")
            }
            VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 3) {
                if let senderName {
                    Text(senderName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                }
                bubble
                    .opacity(message.sendState == .sending ? 0.6 : 1)
            }
            if !message.isOwn { Spacer(minLength: 56) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var bubble: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Group {
            switch message.kind {
            case .text(let body):
                Text(body)
                    .textSelection(.enabled)
            case .attachment(let kind, let filename):
                Label(filename, systemImage: kind.systemImage)
            case .undecryptable:
                Label("无法解密这条消息", systemImage: "lock.trianglebadge.exclamationmark")
                    .italic()
            }
        }
        .font(.body)
        .foregroundStyle(message.isOwn ? Color.white : Color.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(message.isOwn ? Color.accentColor : Color.beamSurface, in: shape)
    }
}

private extension ChatMessage.AttachmentKind {
    var systemImage: String {
        switch self {
        case .image: "photo"
        case .video: "video"
        case .audio: "waveform"
        case .file: "doc"
        }
    }
}
