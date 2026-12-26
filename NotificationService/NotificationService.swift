import BeamCore
import BeamMatrix
import Synchronization
import UserNotifications

/// 通知服务扩展（docs/M4.md“通知扩展”）。
///
/// 服务器只推房间 ID、事件 ID 和未读数（pusher 用 `event_id_only`），推送网关看不到内容。
/// 这里用 SDK 在本机开聊天库把消息解出来，换上发送者、聊天名和正文。
/// 推送里的文字一律不用（网关谁都能调，载荷不可信）：认不出、解不开、开了应用锁、超时，都只显示“新消息”。
final class NotificationService: UNNotificationServiceExtension {
    private let delivery = Mutex<Delivery?>(nil)
    private var work: Task<Void, Never>?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let payload = PushPayload(userInfo: request.content.userInfo)
        // 一进来就备好兜底：正常、出错、超时三条路只交付一次。
        let delivery = Delivery(original: request.content, payload: payload, handler: contentHandler)
        self.delivery.withLock { $0 = delivery }

        // 只认这次登录注册的推送；开了应用锁不显示发送者和内容，连库都不开。
        guard payload.isCurrent(), !AppLockSetting.isEnabled(),
              let roomID = payload.roomID, let eventID = payload.eventID
        else {
            delivery.deliver(.fallback)
            return
        }
        work = Task {
            let notification = await NotificationDecryptor.shared.notification(roomID: roomID, eventID: eventID)
            // 解的时候用户可能退出登录、打开了应用锁：再核一次。
            guard let notification, payload.isCurrent(), !AppLockSetting.isEnabled() else {
                delivery.deliver(.fallback)
                return
            }
            if notification.call == .over, let roomID = payload.roomID { await Self.removeRinging(roomID: roomID) }
            delivery.deliver(
                notification.text, sender: notification.sender, isQuiet: notification.isQuiet,
                isRinging: notification.call == .ringing)
        }
    }

    /// 通话已经打完、没接到：把还挂着的来电通知收掉，换成这条。
    private static func removeRinging(roomID: String) async {
        let center = UNUserNotificationCenter.current()
        let ringing = await center.deliveredNotifications()
            .map(\.request)
            .filter { $0.content.categoryIdentifier == CallAlert.category && $0.content.threadIdentifier == roomID }
            .map(\.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ringing)
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        delivery.withLock { $0 }?.deliver(.fallback)
    }
}

/// 系统给的 contentHandler 不是 @Sendable，但苹果允许在任意线程调一次；放进 Mutex 保证最多调一次。
private struct ContentHandler: @unchecked Sendable {
    let call: (UNNotificationContent) -> Void
}

/// 交给系统的那一下：只能一次（正常、出错、超时谁先到用谁）。
private final class Delivery: @unchecked Sendable {
    private let original: UNNotificationContent
    private let payload: PushPayload
    private let handler: Mutex<ContentHandler?>

    init(original: UNNotificationContent, payload: PushPayload, handler: @escaping (UNNotificationContent) -> Void) {
        self.original = original
        self.payload = payload
        self.handler = Mutex(ContentHandler(call: handler))
    }

    func deliver(_ text: NotificationText, sender: NotificationSender? = nil, isQuiet: Bool = false, isRinging: Bool = false) {
        let handler = handler.withLock { handler in
            defer { handler = nil }
            return handler
        }
        handler?.call(content(text, sender: sender, isQuiet: isQuiet, isRinging: isRinging))
    }

    /// 有发信人就按通信通知显示（头像、姓名）。每次都从系统给的原始内容重新拼：
    /// 拼头像时退出登录、开了应用锁，就丢掉带身份的那份，只剩“新消息”。
    private func content(
        _ text: NotificationText, sender: NotificationSender?, isQuiet: Bool, isRinging: Bool
    ) -> UNNotificationContent {
        let plain = content(text, isQuiet: isQuiet, isRinging: isRinging)
        guard let sender, let roomID = payload.roomID, payload.displayable(text) == text else { return plain }
        let updated = Communication.content(plain, sender: sender, roomID: roomID)
        return payload.displayable(text) == text ? updated : content(text, isQuiet: isQuiet, isRinging: isRinging)
    }

    /// 从系统给的内容改：保留声音、userInfo（点通知时主程序要房间 ID），字全部换成自己的。
    private func content(_ text: NotificationText, isQuiet: Bool, isRinging: Bool) -> UNNotificationContent {
        let content = (original.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        // 交给系统前最后核一次：这一刻已经退出登录、开了应用锁，就不写解出来的内容（#188）。
        let isCurrent = payload.isCurrent()
        let text = payload.displayable(text)
        content.title = text.title
        content.subtitle = text.subtitle
        content.body = text.body
        if isCurrent {
            if isQuiet {
                // 不是新消息：服务器把它也算进了未读总数，不照着改角标。
                content.badge = nil
                content.sound = nil
                content.interruptionLevel = .passive
            } else if isRinging {
                // 不是消息，不动角标。
                content.badge = nil
                content.sound = UNNotificationSound(named: UNNotificationSoundName(CallAlert.sound))
                content.categoryIdentifier = CallAlert.category
            } else if let unread = payload.unreadCount {
                content.badge = NSNumber(value: unread)
            }
            // 同一个聊天的通知叠在一起；主程序读了这个聊天时按它清掉。
            if let roomID = payload.roomID {
                content.threadIdentifier = roomID
            }
        } else {
            // 退出登录或换号后晚到的旧推送：不动当前角标（连载荷里自带的也清掉），也不归进当前账号的分组（Codex 审查）。
            content.badge = nil
            content.threadIdentifier = ""
        }
        return content
    }
}
