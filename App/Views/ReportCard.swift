import BeamCore
import SwiftUI

/// 服务器管理房间里，机器人发来的一条举报画成卡片，下面是“删掉这条”“锁定账号”按钮
/// （用户 2026-12-16 要的“像 tg bot 那样的选项”）。设计经 Codex 严审、Gemini 补充：
/// - 账号的状态、被举报那条消息的类型和发送者都问服务器的管理接口，不信举报里的文字；
/// - 锁定可以恢复，是默认的处理；停用不能恢复，藏在“更多”里、说清后果再确认；
/// - 对自己、服务器机器人、别的管理员、别的服务器的账号不给账号按钮；
/// - 举报人填的原因（含 App 附上的消息内容）标明“服务器核实不了”，和服务器写的字段分开。
struct ReportCard: View {
    let report: AdminReport
    let model: ConversationModel

    @Environment(AppModel.self) private var app

    private enum Load<Value: Equatable>: Equatable {
        case loading, loaded(Value), failed
    }

    private enum Action: Equatable {
        case redact, lock, unlock, deactivate
    }

    @State private var target: Load<AdminUserStatus?> = .loading
    @State private var event: Load<ReportedEvent?> = .loading
    @State private var busy: Action?
    @State private var confirming: Action?
    @State private var error: String?

    private var server: String? { app.session?.userID.server }
    private var myID: String? { app.session?.userID.description }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: "exclamationmark.bubble")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                if let badge {
                    Text(badge.text)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(badge.tone.color)
                }
            }
            if let targetID = report.targetUser {
                field(report.isMessageReport ? String(localized: "发消息的人") : String(localized: "被举报的人"), value: name(of: targetID))
                // 改过账户 ID 的：完整 ID 里看不出来，另写一行。
                if let user = MatrixUserID(targetID), user.server == server, app.handle(targetID) != "@\(user.localpart)" {
                    field(String(localized: "账户 ID"), value: app.handle(targetID))
                }
            }
            if case .room(_, let roomID, _) = report {
                field(String(localized: "聊天"), value: roomID)
            }
            field(String(localized: "举报人"), value: report.reporter)
            VStack(alignment: .leading, spacing: 2) {
                field(String(localized: "原因"), value: reason)
                Text(reasonNote)
                    .font(.caption)
                    .foregroundStyle(.beamSecondary)
            }
            if case .message(let message) = report, let text = message.serverText {
                field(String(localized: "服务器看到的原文"), value: text)
            }
            buttons
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.beamDanger)
            }
        }
        .padding(14)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Color.incomingBubble, in: .beamMedium)
        .task(id: report) { await refresh() }
        .confirmationDialog(confirmTitle, isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { action in
            Button(confirmButton(action), role: action == .lock ? nil : .destructive) { perform(action) }
        } message: { action in
            Text(confirmMessage(action))
        }
    }

    // MARK: 内容

    private var title: String {
        switch report {
        case .message: String(localized: "举报了一条消息")
        case .user: String(localized: "举报了一个人")
        case .room: String(localized: "举报了一个聊天")
        }
    }

    private var reason: String {
        switch report {
        case .message(let message): message.reason
        case .user(_, _, let reason), .room(_, _, let reason): reason
        }
    }

    private var reasonNote: String {
        report.isMessageReport
            ? String(localized: "原因和附上的消息内容是举报人填的，服务器核实不了（加密消息服务器看不到）。")
            : String(localized: "原因是举报人填的。")
    }

    private func field(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.beamSecondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    /// “bob（@bob:beam.awe0.com）”：姓名是对方自己起的，完整 ID 一定写上，免得封错人。
    private func name(of userID: String) -> String {
        if case .loaded(let status?) = target, let display = status.displayName, !display.isEmpty {
            return String(localized: "\(display)（\(userID)）")
        }
        return userID
    }

    /// 右上角的处理状态：删掉了、锁了、停用了（绿色是已处理）。
    private var badge: (text: String, tone: StatusTone)? {
        if case .loaded(let status?) = target {
            if status.deactivated { return (String(localized: "账号已停用"), .neutral) }
            if status.locked { return (String(localized: "已锁定"), .success) }
        }
        if case .loaded(let found?) = event, found.redacted { return (String(localized: "消息已删掉"), .success) }
        if case .loaded(nil) = event, report.isMessageReport { return (String(localized: "消息不在了"), .neutral) }
        return nil
    }

    // MARK: 按钮

    /// 账号按钮只给本服务器的普通账号：不是自己、不是机器人、不是管理员、没停用。
    private var targetActionable: AdminUserStatus? {
        guard let targetID = report.targetUser, let server, targetID != myID,
              targetID != AdminReport.botID(server: server),
              MatrixUserID(targetID)?.server == server,
              case .loaded(let status?) = target, !status.admin, !status.deactivated
        else { return nil }
        return status
    }

    /// “删掉这条”：服务器说这是一条消息、确实是举报里的那个人发的、还没删。
    private var canRedact: Bool {
        guard case .message(let message) = report, case .loaded(let found?) = event else { return false }
        return found.isMessage && found.sender == message.sender && !found.redacted
    }

    @ViewBuilder private var buttons: some View {
        let status = targetActionable
        if canRedact || status != nil || isLoading || loadFailed {
            HStack(spacing: 8) {
                if isLoading {
                    WaitingDots().foregroundStyle(.beamSecondary)
                } else if loadFailed {
                    // 断网等临时问题：按钮全靠问服务器的结果，问不到就给个重试，不然这张卡片没法处理（Codex 审查）。
                    Text("没问到服务器")
                        .font(.footnote)
                        .foregroundStyle(StatusTone.danger.color)
                    Button("重试") { Task { await refresh() } }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
                if canRedact {
                    actionButton(String(localized: "删掉这条"), action: .redact, role: .destructive)
                }
                if let status {
                    if status.locked {
                        actionButton(String(localized: "解锁"), action: .unlock)
                    } else {
                        actionButton(String(localized: "锁定账号"), action: .lock)
                    }
                    Menu {
                        Button("停用账号…", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
                            confirming = .deactivate
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 28, height: 20)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(busy != nil)
                    .accessibilityLabel("更多处理")
                }
            }
        }
    }

    /// 只看这张卡片真要问的：举报聊天的没有被举报的人，不问账号（Codex 审查：不然一直停在等待）。
    private var isLoading: Bool {
        (report.targetUser != nil && target == .loading) || (report.isMessageReport && event == .loading)
    }

    private var loadFailed: Bool {
        (report.targetUser != nil && target == .failed) || (report.isMessageReport && event == .failed)
    }

    private func actionButton(_ title: String, action: Action, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            // 解锁是撤销锁定，直接做；别的先确认。
            if action == .unlock { perform(action) } else { confirming = action }
        } label: {
            if busy == action {
                WaitingDots(size: 4.5)
            } else {
                Text(title)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .disabled(busy != nil)
    }

    // MARK: 确认

    private var targetName: String {
        guard let targetID = report.targetUser else { return "" }
        if case .loaded(let status?) = target, let display = status.displayName, !display.isEmpty { return display }
        return app.handle(targetID)
    }

    private var confirmTitle: String {
        switch confirming {
        case .redact: String(localized: "删掉这条消息？")
        case .lock: String(localized: "锁定 \(targetName)？")
        case .deactivate: String(localized: "停用 \(targetName) 的账号？")
        case .unlock, nil: ""
        }
    }

    private func confirmButton(_ action: Action) -> String {
        switch action {
        case .redact: String(localized: "删掉")
        case .lock: String(localized: "锁定")
        case .deactivate: String(localized: "停用账号")
        case .unlock: String(localized: "解锁")
        }
    }

    private func confirmMessage(_ action: Action) -> String {
        let id = report.targetUser ?? ""
        return switch action {
        case .redact: String(localized: "\(id) 发的这条会从聊天里删掉，所有人都看不到，不能恢复。")
        case .lock: String(localized: "\(id) 马上被登出、登不进来。账号和聊天记录都留着，随时可以解锁。")
        case .deactivate: String(localized: "不能恢复：\(id) 的密码和登录的设备都清掉，退出所有聊天，资料清空。只想先让他登不进来，用“锁定账号”。")
        case .unlock: ""
        }
    }

    // MARK: 问服务器、动手

    private func refresh() async {
        if let targetID = report.targetUser {
            await app.accountIDs.load([targetID])
            if target == .failed { target = .loading }
            do {
                target = .loaded(try await app.adminUserStatus(targetID))
            } catch {
                target = .failed
            }
        }
        if case .message(let message) = report {
            if event == .failed { event = .loading }
            do {
                event = .loaded(try await app.reportedEvent(roomID: message.roomID, eventID: message.eventID))
            } catch {
                event = .failed
            }
        }
    }

    private func perform(_ action: Action) {
        guard busy == nil else { return }
        busy = action
        error = nil
        Task {
            defer { busy = nil }
            do {
                switch action {
                case .redact:
                    if try await redact(), case .message(let message) = report {
                        model.record(.redacted(sender: message.sender, reporter: message.reporter))
                    }
                case .lock, .unlock:
                    guard let targetID = report.targetUser else { return }
                    try await app.setUserLocked(targetID, locked: action == .lock)
                    model.record(action == .lock ? .locked(targetID) : .unlocked(targetID))
                case .deactivate:
                    guard let targetID = report.targetUser else { return }
                    try await app.deactivateUser(targetID)
                    model.record(.deactivated(targetID))
                }
                await refresh()
            } catch {
                self.error = error.userMessage
            }
        }
    }

    /// 删单条消息 tuwunel 没有管理接口，只能在管理房间发 `!admin users redact-event`。
    /// 发之前再问一次服务器核对，发完等服务器那边真删了（最多十来秒）。这回真删了返回 true（早就删了的是 false）。
    private func redact() async throws -> Bool {
        guard case .message(let message) = report, let command = AdminCommand.redactEvent(message.eventID) else { return false }
        guard let found = try await app.reportedEvent(roomID: message.roomID, eventID: message.eventID),
              found.isMessage, found.sender == message.sender
        else {
            throw ReportActionError(String(localized: "服务器上这条不是举报里说的那条消息，没有删"))
        }
        if found.redacted { return false }
        try await model.sendAdminCommand(command)
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(1500))
            if let now = try? await app.reportedEvent(roomID: message.roomID, eventID: message.eventID), now.redacted { return true }
        }
        throw ReportActionError(String(localized: "删除命令发出去了，服务器还没确认，过一会儿再看"))
    }
}

private struct ReportActionError: UserFacingError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension AdminReport {
    var isMessageReport: Bool {
        if case .message = self { return true }
        return false
    }
}
