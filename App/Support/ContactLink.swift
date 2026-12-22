import BeamCore
import Observation
import SwiftUI

/// 待确认的好友通用链接（用独立 `id`，连扫同一个人的二维码也能重新弹出）。
struct ContactLinkTarget: Identifiable, Equatable, Sendable {
    let id = UUID()
    let user: MatrixUserID
}

/// 接住系统相机扫到的好友通用链接（`https://beam.awe0.com/u/<用户名>`，docs/APPLE_SERVICES.md 第 8 项）。
///
/// 锁屏、未登录时先暂存，解锁并进入主界面后再弹“添加好友”确认页；不自动建房间，防止网页里的恶意链接静默发邀请。
/// 超过 10 分钟或退出登录就清掉，不会隔了很久突然弹出。
@MainActor
@Observable
final class IncomingContactLinks {
    static let shared = IncomingContactLinks()

    /// 正在主界面弹出的加好友确认页。
    var asking: ContactLinkTarget?
    /// 每收到一条有效通用链接加一，通知主界面检查是否能弹出来。
    private(set) var token = 0

    private let expiry: Duration
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var pending: (user: MatrixUserID, at: ContinuousClock.Instant)?

    init(expiry: Duration = .seconds(600), now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.expiry = expiry
        self.now = now
    }

    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let user = MatrixUserID.fromUniversalLink(url) else { return false }
        pending = (user, now())
        token += 1
        return true
    }

    func consumeIfReady() {
        guard let pending else { return }
        self.pending = nil
        guard now() - pending.at < expiry else { return }
        asking = ContactLinkTarget(user: pending.user)
    }

    /// 退出登录、令牌失效、注销：清掉待处理的链接，不留给下一个账号。
    func clear() {
        pending = nil
        asking = nil
    }
}

/// 主界面上：前台、未上锁、没在输密码且没盖着分享面板时，把扫到的好友链接弹出来确认。
struct ContactLinkPrompt: ViewModifier {
    let open: (ChatRoute) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var links = IncomingContactLinks.shared
    @State private var lock = AppLock.shared
    #if os(iOS)
    @State private var sharedItems = SharedItems.shared
    #endif

    private struct ReadyKey: Equatable {
        let ready: Bool
        let token: Int
    }

    private var isReady: Bool {
        let base = scenePhase == .active && !lock.isLocked && !app.needsPassword
            && !app.presentsRecoverySetup && !app.asksIfRecoverySaved
        #if os(iOS)
        return base && sharedItems.asking == nil
        #else
        return base
        #endif
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: ReadyKey(ready: isReady, token: links.token), initial: true) { _, key in
                if key.ready { links.consumeIfReady() }
            }
            .sheet(item: $links.asking) { target in
                ContactLinkSheet(user: target.user, open: open)
                    .id(target.id)
            }
    }
}

/// 系统相机扫好友二维码后的确认页：先看清对方的姓名和用户名，点了“开始聊天”才建立或打开私聊。
private struct ContactLinkSheet: View {
    let user: MatrixUserID
    let open: (ChatRoute) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var fetchedName: String?
    @State private var isChecking = false
    @State private var isWorking = false
    @State private var notFound = false
    @State private var error: String?

    private struct LookupKey: Equatable {
        let user: MatrixUserID
        let hasChat: Bool
    }

    private var isSelf: Bool { user == app.session?.userID }

    private var existingRoom: RoomSummary? {
        app.rooms.first {
            $0.isDirect && $0.membership == .joined && !$0.isServerConsole && $0.directUserID == user.description
        }
    }

    private var displayName: String {
        if isSelf {
            return app.pendingName ?? app.profile.displayName ?? user.localpart
        }
        return existingRoom?.name ?? fetchedName ?? user.localpart
    }

    private var isCrossServer: Bool {
        guard let server = app.session?.userID.server else { return false }
        return server.lowercased() != user.server.lowercased()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        if isSelf {
                            Avatar(name: displayName, image: app.profile.avatar, size: 72, colorSeed: user.description)
                        } else if let room = existingRoom {
                            RoomAvatar(name: room.name, url: room.avatarURL, size: 72, colorSeed: room.id)
                        } else {
                            Avatar(name: displayName, image: nil, size: 72, colorSeed: user.description)
                        }
                        HStack(spacing: 6) {
                            Text(displayName)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                            if isChecking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        Text(app.handle(user.description))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .background(Color.beamSurface, in: .beamCard)

                    if isSelf {
                        Text("这是你自己的二维码。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    } else if let error {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.beamDanger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    } else if isCrossServer {
                        Text("对方在 \(user.server) 上，两边服务器都开了互通才能聊天。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle("添加好友")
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
                if !isSelf {
                    Button(action: start) {
                        OnboardingButtonLabel(
                            title: existingRoom == nil ? String(localized: "开始聊天") : String(localized: "打开聊天"),
                            isWorking: isWorking
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(isWorking || isChecking || notFound || (existingRoom == nil && app.chat == nil))
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("contact-link-start")
                }
            }
        }
        .task(id: LookupKey(user: user, hasChat: app.chat != nil)) {
            await lookup()
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private func lookup() async {
        guard !isSelf, existingRoom == nil, let chat = app.chat else { return }
        isChecking = true
        error = nil
        notFound = false
        defer { isChecking = false }
        do {
            let name = try await chat.displayName(of: user)
            guard !Task.isCancelled else { return }
            fetchedName = name
        } catch {
            guard !Task.isCancelled else { return }
            if case ChatServiceError.userNotFound = error { notFound = true }
            self.error = error.userMessage
        }
    }

    private func start() {
        if let room = existingRoom {
            dismiss()
            open(.room(id: room.id, name: room.name, isDirect: true))
            return
        }
        guard let chat = app.chat, !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let roomID = try await chat.directChat(with: user)
                dismiss()
                open(.room(id: roomID, name: fetchedName ?? user.localpart, isDirect: true))
            } catch {
                if case ChatServiceError.userNotFound = error { notFound = true }
                self.error = error.userMessage
            }
        }
    }
}
