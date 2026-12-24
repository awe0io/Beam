import BeamCore
import Foundation

/// 打开会话时有几条没读：在消息里找到第一条没读的，上面画一道“以下是未读消息”。
/// 只认打开那一刻的未读，看的时候新来的不算（线不跟着往下跑）。
struct UnreadTracker {
    /// 第一条没读的消息的事件 ID；还没找到（没载入到那么早）、没有未读时是 nil。
    /// 用事件 ID 不用 `ChatMessage.id`：退到后台再回来会重建时间线，后者会变。
    private(set) var firstUnread: String?

    private let unread: Int
    /// 打开时列表上最后一条的时间：先出来的可能是本机存的旧消息，等到这一条也在了才数。
    private let latest: Date

    init?(unread: Int, latest: Date?) {
        guard unread > 0, let latest else { return nil }
        self.unread = unread
        self.latest = latest
    }

    mutating func update(_ messages: [ChatMessage]) {
        guard firstUnread == nil, messages.contains(where: { $0.date >= latest }) else { return }
        let candidates = messages.filter { !$0.isOwn && $0.eventID != nil && $0.date <= latest }.suffix(unread)
        guard candidates.count == unread else { return }
        firstUnread = candidates.first?.eventID
    }
}
