#if os(iOS)
import BeamCore
import Observation
import SwiftUI
import UserNotifications

/// 从系统分享菜单存进来的东西（`ShareInbox`）：回到前台、解锁以后问发给谁，选好了交给那个会话照常发
/// （大小上限、位置提示、失败提示都是会话页原来那一套）。
@MainActor
@Observable
final class SharedItems {
    static let shared = SharedItems()

    /// 正在问发给谁的那份（`MainView` 弹 `ShareTargetSheet`）。
    var asking: ShareInbox.Share?
    /// 选好了、等会话页打开来取的。
    private(set) var outgoing: Outgoing?

    struct Outgoing: Equatable {
        let id: String
        /// `ChatRoute.draftKey`。
        let target: String
        let files: [URL]
        let text: String?
        let stillPhotos: Int
    }

    /// 这次回到前台已经往下拉、先放着的：不接着弹，下次回来再问。
    @ObservationIgnored private var postponed: Set<String> = []
    /// 取走上一份的会话页：文件还没全交出去时不问下一份，不然一换会话那份就没了（Codex 审查）。
    @ObservationIgnored private weak var receiver: ConversationModel?

    private var isHandingOff: Bool {
        outgoing != nil || receiver?.isHandlingFiles == true
    }

    /// 回到前台、解锁时：清掉过期的，有等着发的就问。
    func refresh() {
        guard let inbox = ShareInbox.shared else { return }
        inbox.clean()
        postponed = []
        askNext()
    }

    /// 有下一份就问；上一份还没交接完先不问，交接完会话页再来叫（`SharedItemsReceiver`）。
    func askNext() {
        guard asking == nil, !isHandingOff else { return }
        asking = ShareInbox.shared?.pending().first { !postponed.contains($0.id) }
        if asking != nil {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [ShareText.notificationID])
        }
    }

    /// 选好发给谁。挪不出来（空间不够）返回 false，收件箱里的还在。
    func send(_ share: ShareInbox.Share, to target: String) -> Bool {
        // 放进临时目录的 `*-Inbox`：会话页把它当选择器给的副本，发的时候直接挪走，没发的启动、退出登录时清掉（`OutgoingFiles.sweep`）。
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Share-Inbox", directoryHint: .isDirectory)
            .appending(path: share.id, directoryHint: .isDirectory)
        guard let files = try? ShareInbox.shared?.claim(share, into: folder) else { return false }
        outgoing = Outgoing(id: share.id, target: target, files: files, text: share.text, stillPhotos: share.stillPhotos)
        return true
    }

    /// 会话页打开了，来取给它的那份。
    func take(for target: String, by model: ConversationModel) -> Outgoing? {
        guard let outgoing, outgoing.target == target else { return nil }
        self.outgoing = nil
        receiver = model
        return outgoing
    }

    func discard(_ share: ShareInbox.Share) {
        ShareInbox.shared?.remove(share)
    }

    func postpone(_ share: ShareInbox.Share) {
        postponed.insert(share.id)
    }

    /// 退出登录：都不要了。先清记号，扩展正在存的那份发布时会发现对不上、自己删掉。
    func signOut() {
        ShareSession.clear()
        ShareInbox.shared?.clear()
        asking = nil
        outgoing = nil
        postponed = []
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [ShareText.notificationID])
    }
}

/// 主界面上：回到前台、解锁了就看收件箱，有就弹出来问发给谁。
struct SharedItemsPrompt: ViewModifier {
    /// 选好了：进这个会话。
    let open: (ChatRoute) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var items = SharedItems.shared
    @State private var lock = AppLock.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase == .active && !lock.isLocked, initial: true) { _, ready in
                if ready { items.refresh() }
            }
            .sheet(item: $items.asking, onDismiss: { items.askNext() }) { share in
                ShareTargetSheet(share: share, open: open)
            }
    }
}

/// 会话页打开以后取走给它的那份：文件照“文件”里选的那样发，文字放进输入框，由用户自己点发送。
struct SharedItemsReceiver: ViewModifier {
    let model: ConversationModel
    let target: String

    @State private var items = SharedItems.shared

    private struct Key: Equatable {
        let ready: Bool
        let id: String?
    }

    func body(content: Content) -> some View {
        content
        .onChange(of: Key(ready: model.phase == .ready, id: items.outgoing?.id), initial: true) { _, key in
            guard key.ready, let share = items.take(for: target, by: model) else { return }
            if let text = share.text {
                model.draft = model.draft.isEmpty ? text : model.draft + "\n" + text
            }
            if !share.files.isEmpty { model.send(files: share.files) }
            if share.stillPhotos > 0 {
                model.notice = String(localized: "分享菜单只给了实况照片里静态的那张。要连视频一起发，在聊天里点左边的相册按钮选。")
            }
            // 只有文字：当场就交接完了。
            if share.files.isEmpty { items.askNext() }
        }
        .onChange(of: model.isHandlingFiles) { _, handling in
            if !handling { items.askNext() }
        }
    }
}
#endif
