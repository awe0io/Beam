import UserNotifications

/// 通知服务扩展（docs/M4.md）。
///
/// 服务器只推房间 ID、事件 ID 和未读数（pusher 用 `event_id_only`），推送网关看不到内容。
/// 系统先按推送里的兜底文案（“新消息”）准备好通知，再交给这里改。
/// 现在只设角标、按聊天分组；用 SDK 在本机解密出发送者和内容在后面的 PR 里接上。
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        let info = request.content.userInfo
        // Sygnal 把全账号未读数放在顶层 unread_count，不写 aps.badge（只有纯计数的推送才写）。
        if let unread = (info["unread_count"] as? NSNumber)?.intValue {
            content.badge = NSNumber(value: unread)
        }
        // 同一个聊天的通知叠在一起。
        if let roomID = info["room_id"] as? String {
            content.threadIdentifier = roomID
        }
        contentHandler(content)
    }
}
