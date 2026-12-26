import BeamCore
import SwiftUI

/// 一个人的主页：头像、姓名、账户 ID（点了拷贝）。账户 ID 只在这里看得到，列表里只写姓名（用户 2026-12-23 定）。
/// 群成员、邀请你的人点进来是它；系统相机扫好友二维码后的确认页也是它：点了“开始聊天”才建立或打开私聊。
struct PersonSheet: View {
    let address: ContactAddress
    var title = String(localized: "主页")
    /// 已经知道的姓名（群成员列表里的）。
    var knownName: String?
    /// 还没答应邀请的人只看看，不从这里另开一个聊天。
    var canChat = true
    /// 有就多一个“拉黑”：先收起这一页，再由打开它的页面确认。
    var onBlock: (() -> Void)?
    let open: (ChatRoute) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// 问到是谁了；直接给的 Matrix ID 不用问。
    @State private var found: MatrixUserID?
    @State private var fetchedName: String?
    @State private var copied = 0
    @State private var isChecking = false
    @State private var isWorking = false
    @State private var notFound = false
    /// 没问成是谁（断网）：能再问一遍，不用关掉重扫。
    @State private var canRetry = false
    @State private var retries = 0
    @State private var error: String?

    private struct LookupKey: Equatable {
        let address: ContactAddress
        let hasChat: Bool
        let retries: Int
    }

    private var user: MatrixUserID? {
        if case .account(let user) = address { return user }
        return found
    }

    private var isSelf: Bool { user != nil && user == app.session?.userID }
    private var handle: String { user.map { app.handle($0.description) } ?? address.text }

    private var existingRoom: RoomSummary? {
        guard let id = user?.description else { return nil }
        return app.rooms.first {
            $0.isDirect && $0.membership == .joined && !$0.isServerConsole && $0.directUserID == id
        }
    }

    private var displayName: String {
        if isSelf {
            return app.pendingName ?? app.profile.displayName ?? handle
        }
        return existingRoom?.name ?? fetchedName ?? knownName ?? handle
    }

    private var isCrossServer: Bool {
        guard let server = app.session?.userID.server else { return false }
        return server.lowercased() != address.server.lowercased()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        if isSelf {
                            Avatar(name: displayName, image: app.profile.avatar, size: 72, colorSeed: user?.description ?? address.text)
                        } else if let room = existingRoom {
                            RoomAvatar(name: room.name, url: room.avatarURL, size: 72, colorSeed: room.id)
                        } else {
                            Avatar(name: displayName, image: nil, size: 72, colorSeed: user?.description ?? address.text)
                        }
                        HStack(spacing: 6) {
                            Text(displayName)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                            if isChecking {
                                WaitingDots()
                                    .foregroundStyle(.beamSecondary)
                            }
                        }
                        Button {
                            Clipboard.copy(user.map { app.accountIDs.address($0.description) } ?? handle)
                            copied += 1
                        } label: {
                            Text(copied > 0 ? String(localized: "已拷贝") : handle)
                                .font(.subheadline)
                                .foregroundStyle(copied > 0 ? StatusTone.success.color : .beamSecondary)
                                .verticalHitPadding(12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "账户 ID \(handle)"))
                        .accessibilityHint(String(localized: "拷贝账户 ID"))
                        .copiedFeedback($copied)
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .background(Color.beamSurface, in: .beamCard)

                    if isSelf {
                        Text("这是你自己。")
                            .font(.footnote)
                            .foregroundStyle(.beamSecondary)
                            .multilineTextAlignment(.center)
                    } else if let error {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.beamDanger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    } else if isCrossServer {
                        Text("对方在 \(address.server) 上，两边服务器都开了互通才能聊天。")
                            .font(.footnote)
                            .foregroundStyle(.beamSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                    }

                    if let onBlock, !isSelf {
                        Button("拉黑", role: .destructive) {
                            dismiss()
                            onBlock()
                        }
                        .secondaryCapsule(tint: .beamDanger)
                        .controlSize(.small)
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            #endif
            .safeAreaInset(edge: .bottom) {
                if canChat, !isSelf {
                    Button { if canRetry { retries += 1 } else { start() } } label: {
                        OnboardingButtonLabel(
                            title: canRetry ? String(localized: "重试")
                                : existingRoom == nil ? String(localized: "开始聊天") : String(localized: "打开聊天"),
                            isWorking: isWorking
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(isWorking || isChecking || app.chat == nil || !canRetry && (notFound || user == nil))
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("contact-link-start")
                }
            }
        }
        .task(id: LookupKey(address: address, hasChat: app.chat != nil, retries: retries)) {
            await lookup()
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private func lookup() async {
        guard let chat = app.chat else { return }
        isChecking = true
        error = nil
        notFound = false
        canRetry = false
        defer { isChecking = false }
        do {
            let user = try await app.accountIDs.find(address)
            guard !Task.isCancelled else { return }
            found = user
            guard user != app.session?.userID else { return }
            await app.accountIDs.load([user.description])
            guard knownName == nil, !Task.isCancelled else { return }
            let name = try await chat.displayName(of: user)
            guard !Task.isCancelled else { return }
            fetchedName = name
        } catch {
            guard !Task.isCancelled else { return }
            if case ChatServiceError.userNotFound = error { notFound = true }
            if error as? MatrixAccountError == .userNotFound { notFound = true }
            canRetry = user == nil && !notFound && error as? MatrixAccountError != .userOnBeamServer
            self.error = error.userMessage
        }
    }

    private func start() {
        // 已有私聊也统一走 directChat(with:)：由它确认房间已加密且只有两人，避免直接打开别的客户端建的明文私聊（Codex 审查）。
        guard let user, let chat = app.chat, !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let roomID = try await chat.directChat(with: user)
                dismiss()
                open(.room(id: roomID, name: displayName, isDirect: true))
            } catch {
                if case ChatServiceError.userNotFound = error { notFound = true }
                self.error = error.userMessage
            }
        }
    }
}
