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
        let share: ShareInbox.Share
        /// `ChatRoute.draftKey`.
        let target: String
        var id: String { share.id }
    }

    enum TakeResult {
        case claimed(files: [URL], text: String?, stillPhotos: Int)
        case failed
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

    /// 选好发给谁。此时不从收件箱挪走：会话页真正打开（`.ready`）时再挪，打不开或中途返回不会丢东西也不卡死下一份（Codex 审查）。
    func send(_ share: ShareInbox.Share, to target: String) {
        outgoing = Outgoing(share: share, target: target)
    }

    /// 会话页打开了，从收件箱取走给它的那份。
    func take(for target: String, by model: ConversationModel) -> TakeResult? {
        guard let outgoing, outgoing.target == target else { return nil }
        self.outgoing = nil
        // 放进临时目录的 `*-Inbox`：会话页把它当选择器给的副本，发的时候直接挪走，没发的启动、退出登录时清掉（`OutgoingFiles.sweep`）。
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Share-Inbox", directoryHint: .isDirectory)
            .appending(path: outgoing.share.id, directoryHint: .isDirectory)
        guard let files = try? ShareInbox.shared?.claim(outgoing.share, into: folder) else {
            postponed.insert(outgoing.share.id)
            askNext()
            return .failed
        }
        receiver = model
        return .claimed(files: files, text: outgoing.share.text, stillPhotos: outgoing.share.stillPhotos)
    }

    /// 会话打不开、或还没载入完就返回了：放弃这次交接，东西还稳稳留在收件箱里，下次回到 Beam 再问，也不拦着下一份。
    func abandon(for target: String) {
        guard let outgoing, outgoing.target == target else { return }
        self.outgoing = nil
        postponed.insert(outgoing.share.id)
        askNext()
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
        let phase: ConversationModel.Phase
        let id: String?
    }

    func body(content: Content) -> some View {
        content
        .onChange(of: Key(phase: model.phase, id: items.outgoing?.id), initial: true) { _, key in
            switch key.phase {
            case .loading:
                return
            case .failed:
                items.abandon(for: target)
                return
            case .ready:
                guard items.outgoing?.target == target else { return }
                // 会话已有成员警告（例如对方离开、被移出）时 send(files:) 会拒收：不要先从收件箱取走，把东西留在收件箱里并提示（Codex 审查）。
                if let warning = model.membershipWarning {
                    model.error = warning
                    items.abandon(for: target)
                    return
                }
                guard let result = items.take(for: target, by: model) else { return }
                switch result {
                case .failed:
                    model.notice = String(localized: "没取出来，可能是空间不够了。腾点空间后回到 Beam 再试。")
                case .claimed(let files, let text, let stillPhotos):
                    if let text {
                        // 正在编辑别的消息时先退出编辑，恢复普通草稿再拼上分享的字（Codex 审查）。
                        model.cancelEditing()
                        model.draft = model.draft.isEmpty ? text : model.draft + "\n" + text
                    }
                    if !files.isEmpty { model.send(files: files) }
                    if stillPhotos > 0 {
                        model.notice = String(localized: "分享菜单只给了实况照片里静态的那张。要连视频一起发，在聊天里点左边的相册按钮选。")
                    }
                    // 只有文字：当场就交接完了。
                    if files.isEmpty { items.askNext() }
                }
            }
        }
        .onDisappear {
            items.abandon(for: target)
        }
        .onChange(of: model.isHandlingFiles) { _, handling in
            if !handling { items.askNext() }
        }
    }
}
#endif
