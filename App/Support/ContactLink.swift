import BeamCore
import Observation
import SwiftUI

/// 待确认的好友通用链接（用独立 `id`，连扫同一个人的二维码也能重新弹出）。
struct ContactLinkTarget: Identifiable, Equatable, Sendable {
    let id = UUID()
    let address: ContactAddress
}

/// 接住系统相机扫到的好友通用链接（`https://beam.awe0.com/u/<账户 ID>`，docs/APPLE_SERVICES.md 第 8 项）
/// 和聊天里点到的好友链接（`opensWebLinksInApp`）。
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
    @ObservationIgnored private var pending: (address: ContactAddress, at: ContinuousClock.Instant)?

    init(expiry: Duration = .seconds(600), now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.expiry = expiry
        self.now = now
    }

    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let address = MatrixUserID.fromUniversalLink(url) else { return false }
        handle(address)
        return true
    }

    /// 聊天里点到的好友链接。
    func handle(_ address: ContactAddress) {
        pending = (address, now())
        token += 1
    }

    func consumeIfReady() {
        guard let pending else { return }
        self.pending = nil
        guard now() - pending.at < expiry else { return }
        asking = ContactLinkTarget(address: pending.address)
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
            && !app.presentsRecoverySetup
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
                PersonSheet(address: target.address, title: String(localized: "添加好友"), open: open)
                    .id(target.id)
            }
    }
}
