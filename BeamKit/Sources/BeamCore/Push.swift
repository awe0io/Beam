import Foundation

/// 推送（docs/M4.md 三）：主程序注册 pusher、通知扩展解密显示都用这里的约定。
public enum Push {
    /// 推送网关。不管用户用哪台 homeserver，网关都是 Beam 的（APNs 钥匙只在这里）。
    public static let gateway = "https://beam.awe0.com/_matrix/push/v1/notify" // l10n: 不翻
    /// Sygnal 里两个 app：签名的 `aps-environment` 是 production 用前一个，development 用后一个。
    public static let productionAppID = "io.awe0.beam.ios" // l10n: 不翻
    public static let developmentAppID = "io.awe0.beam.ios.dev" // l10n: 不翻
    /// 推送到了、通知扩展还没改（或者改不了）时系统显示的字：查主程序的翻译表，中文原句当 key。
    public static let fallbackKey = "新消息" // l10n: 不翻（是 key，翻译在 App 的表里）

    /// 通知扩展认不出、解不开时显示的字。
    public static var fallbackBody: String { localized("新消息") }

    /// pusher 的 `default_payload`：tuwunel 原样交给 Sygnal，Sygnal 再补上 room_id、event_id、unread_count。
    /// `mutable-content` 让通知扩展先改再显示；`beam.session` 是这次登录的记号（见 `PushSession`）。
    public static func defaultPayload(session: String) -> String {
        let payload: [String: Any] = [
            "aps": [
                "mutable-content": 1,
                "alert": ["loc-key": fallbackKey],
                "sound": "default",
            ],
            "beam": ["session": session],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// APNs 的设备 token 换成 pushkey：Sygnal 默认把 pushkey 当 Base64 解开再转十六进制交给 APNs。
    public static func pushkey(token: Data) -> String {
        token.base64EncodedString()
    }
}

/// 一条推送注册（Matrix pusher）。
public struct PushRegistration: Sendable, Equatable, Codable {
    public var pushkey: String
    public var appID: String
    /// 这次登录的记号（`PushSession`），写进 `default_payload`。
    public var session: String
    /// “已登录的设备”之外，服务器上 pusher 列表里显示的设备名。
    public var deviceName: String
    public var language: String

    public init(pushkey: String, appID: String, session: String, deviceName: String, language: String) {
        self.pushkey = pushkey
        self.appID = appID
        self.session = session
        self.deviceName = deviceName
        self.language = language
    }

    /// 上次注册成功的是哪一条（pushkey + appID），token 换了或换了推送环境时删旧的。
    static let lastKey = "push.registered"
    /// 换 token / 换环境后删旧 pusher 失败的待删清单，下次回前台或重连时补删（Codex 审查）。
    static let pendingDeletionsKey = "push.pendingDeletions"

    public struct Target: Sendable, Equatable, Hashable, Codable {
        public var pushkey: String
        public var appID: String

        public init(pushkey: String, appID: String) {
            self.pushkey = pushkey
            self.appID = appID
        }
    }

    public static func last(_ defaults: UserDefaults = SharedContainer.defaults) -> (pushkey: String, appID: String)? {
        guard let pair = defaults.stringArray(forKey: lastKey), pair.count == 2 else { return nil }
        return (pair[0], pair[1])
    }

    public func remember(_ defaults: UserDefaults = SharedContainer.defaults) {
        defaults.set([pushkey, appID], forKey: Self.lastKey)
    }

    public static func forget(_ defaults: UserDefaults = SharedContainer.defaults) {
        defaults.removeObject(forKey: lastKey)
    }

    public static func pendingDeletions(_ defaults: UserDefaults = SharedContainer.defaults) -> [Target] {
        guard let data = defaults.data(forKey: pendingDeletionsKey),
              let targets = try? JSONDecoder().decode([Target].self, from: data) else { return [] }
        return targets
    }

    public static func queueDeletion(pushkey: String, appID: String, _ defaults: UserDefaults = SharedContainer.defaults) {
        let target = Target(pushkey: pushkey, appID: appID)
        var list = pendingDeletions(defaults)
        guard !list.contains(target) else { return }
        list.append(target)
        savePendingDeletions(list, defaults)
    }

    public static func removePendingDeletion(pushkey: String, appID: String, _ defaults: UserDefaults = SharedContainer.defaults) {
        let target = Target(pushkey: pushkey, appID: appID)
        var list = pendingDeletions(defaults)
        let before = list.count
        list.removeAll { $0 == target }
        if list.count != before { savePendingDeletions(list, defaults) }
    }

    public static func clearPendingDeletions(_ defaults: UserDefaults = SharedContainer.defaults) {
        defaults.removeObject(forKey: pendingDeletionsKey)
    }

    private static func savePendingDeletions(_ list: [Target], _ defaults: UserDefaults) {
        if list.isEmpty {
            defaults.removeObject(forKey: pendingDeletionsKey)
        } else if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: pendingDeletionsKey)
        }
    }
}

/// 这次登录的推送记号：每次登录随机生成，写进 pusher 的 `default_payload`，存在共享 UserDefaults。
///
/// 通知扩展只认记号对得上的推送：退出登录先清掉它，之后到的旧推送、别的 homeserver 伪造的推送
/// （网关谁都能调）一律只显示“新消息”。
public enum PushSession {
    static let key = "push.session"

    public static func current(_ defaults: UserDefaults = SharedContainer.defaults) -> String? {
        defaults.string(forKey: key)
    }

    /// 没有就新建一个。
    public static func ensure(_ defaults: UserDefaults = SharedContainer.defaults) -> String {
        if let session = current(defaults) { return session }
        let session = UUID().uuidString
        defaults.set(session, forKey: key)
        return session
    }

    public static func clear(_ defaults: UserDefaults = SharedContainer.defaults) {
        defaults.removeObject(forKey: key)
    }
}

/// 推送里能用的几项（APNs 的 userInfo）。都来自网关，不可信：只拿来找事件，不拿来显示。
public struct PushPayload: Sendable, Equatable {
    public var roomID: String?
    public var eventID: String?
    public var unreadCount: Int?
    public var session: String?

    public init(roomID: String? = nil, eventID: String? = nil, unreadCount: Int? = nil, session: String? = nil) {
        self.roomID = roomID
        self.eventID = eventID
        self.unreadCount = unreadCount
        self.session = session
    }

    public init(userInfo: [AnyHashable: Any]) {
        roomID = (userInfo["room_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        eventID = (userInfo["event_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // Sygnal 把全账号未读数放在顶层 unread_count，不写 aps.badge（只有纯计数的推送才写）。
        if let number = userInfo["unread_count"] as? NSNumber {
            unreadCount = max(0, number.intValue)
        } else {
            unreadCount = nil
        }
        session = (userInfo["beam"] as? [String: Any])?["session"] as? String
    }

    /// 是这次登录注册的 pusher 推来的。
    public func isCurrent(_ defaults: UserDefaults = SharedContainer.defaults) -> Bool {
        guard let session, let current = PushSession.current(defaults) else { return false }
        return session == current
    }

    /// 解好的字现在还能不能显示：这一刻已经退出登录、换了号或开了应用锁，就只剩“新消息”（#188）。
    public func displayable(_ text: NotificationText, _ defaults: UserDefaults = SharedContainer.defaults) -> NotificationText {
        isCurrent(defaults) && !AppLockSetting.isEnabled(defaults) ? text : .fallback
    }
}

/// 通知上显示的字。
public struct NotificationText: Sendable, Equatable {
    public var title: String
    public var subtitle: String
    public var body: String

    public init(title: String = "", subtitle: String = "", body: String) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    /// 解不开、认不出、开了应用锁：只说有新消息，不露发送者和聊天名。
    public static var fallback: NotificationText { NotificationText(body: Push.fallbackBody) }

    /// 只写了“新消息”、不露任何内容（锁上应用时这种通知留着，别的收掉）。
    public var isFallback: Bool { self == .fallback }

    /// 一条消息的通知：私聊标题是对方名字；群聊标题是群名、副标题是发送者。
    /// `kind` 是 nil 表示有这条消息但内容解不开（比如密钥还没到），正文写“新消息”。
    public static func message(
        sender: String, room: String, isDirect: Bool, kind: ChatMessage.Kind?
    ) -> NotificationText {
        message(sender: sender, room: room, isDirect: isDirect, preview: kind.map { ChatMessage.preview(of: $0) })
    }

    /// 已有预览文字（聊天列表摘要里的 `preview`）时的消息通知，Mac 本地通知用。
    public static func message(
        sender: String, room: String, isDirect: Bool, preview: String?
    ) -> NotificationText {
        let trimmed = preview?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (trimmed?.isEmpty == false ? trimmed : nil) ?? Push.fallbackBody
        if isDirect || room.isEmpty {
            let title = sender.isEmpty ? room : sender
            return NotificationText(title: title, body: body)
        }
        return NotificationText(title: room, subtitle: sender, body: body)
    }

    /// 别人邀请你进一个聊天。
    public static func invite(sender: String, room: String, isDirect: Bool) -> NotificationText {
        if isDirect || room.isEmpty {
            return NotificationText(title: sender.isEmpty ? room : sender, body: localized("邀请你开始聊天"))
        }
        if sender.isEmpty {
            return NotificationText(title: room, body: localized("邀请你加入群聊"))
        }
        return NotificationText(title: room, body: localized("\(sender) 邀请你加入群聊"))
    }

    /// 发送者的名字：没设姓名用完整 ID；和别人重名时后面带上 ID。
    public static func senderName(displayName: String?, userID: String, isAmbiguous: Bool) -> String {
        guard let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return userID
        }
        return isAmbiguous ? "\(name) (\(userID))" : name
    }
}

/// 通知扩展解出来的一条通知：显示的字，和发信人是谁（通信通知用，docs/APPLE_SERVICES.md）。
public struct DecryptedNotification: Sendable, Equatable {
    public var text: NotificationText
    /// nil：不按通信通知显示（邀请：陌生人能随便设名字和头像，不借系统样式显得可信）。
    public var sender: NotificationSender?
    /// 不是新消息（表情回应、改字、撤回）：安静地放进通知中心，不响、不亮屏、不动角标。
    public var isQuiet: Bool
    /// 和通话有关的（docs/CALLS.md）。
    public var call: CallAlert?

    public init(text: NotificationText, sender: NotificationSender? = nil, isQuiet: Bool = false, call: CallAlert? = nil) {
        self.text = text
        self.sender = sender
        self.isQuiet = isQuiet
        self.call = call
    }
}

/// 通知是来电，还是通话的记录。
public enum CallAlert: Sendable, Equatable {
    /// 正在响：用长铃声。
    case ringing
    /// 打完了、没接到：把那条来电通知收掉。
    case over

    /// 来电通知的分类，收掉它、主程序认它都靠这个。
    public static let category = "call.ring"
    /// 长铃声，放在主程序包里。
    public static let sound = "ring.caf"

    /// 这条来电还在响吗：手机离线很久才收到的不再响。
    public static func isRinging(sentAt date: Date, now: Date = Date()) -> Bool {
        abs(now.timeIntervalSince(date)) < CallMachine.ringTime
    }
}

/// 通信通知上的发信人。只交给系统显示这一条通知，不捐赠给 Siri 和系统建议。
public struct NotificationSender: Sendable, Equatable {
    public var userID: String
    public var name: String
    /// 群聊才有；私聊是 nil。
    public var groupName: String?
    /// 通知上显示的头像：私聊是对方的，群聊是群的。没有、本机没存过是 nil，画首字圆。
    public var avatar: Data?

    public init(userID: String, name: String, groupName: String? = nil, avatar: Data? = nil) {
        self.userID = userID
        self.name = name
        self.groupName = groupName
        self.avatar = avatar
    }
}

/// 应用锁开关（存在共享 UserDefaults，通知扩展也读：开着时通知不显示内容）。
public enum AppLockSetting {
    public static let key = "appLockEnabled"

    public static func isEnabled(_ defaults: UserDefaults = SharedContainer.defaults) -> Bool {
        defaults.bool(forKey: key)
    }
}
