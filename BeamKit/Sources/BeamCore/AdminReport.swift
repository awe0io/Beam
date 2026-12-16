import Foundation

/// 管理房间里服务器机器人（tuwunel 的 `@conduit:服务器`）发来的一条举报，解析成结构化的样子，
/// 会话页把它画成卡片、给“删掉这条”“锁定账号”按钮。
///
/// 举报里的原因、附上的内容是别人写的，可能故意写成像字段的样子来骗按钮（Codex / Gemini 审查），所以：
/// - 只解析机器人发的；格式不完全对就返回 nil，照原文显示、不给按钮。
/// - 消息举报：tuwunel 把原因和原文里的换行都压成空格（`single_line`，v2.1.0 源码和本机实测），
///   所以整条正好 11 行、位置固定；事件 ID 第 4 行和最后一行的删除命令里要一致。
/// - 用户举报、聊天举报：原因里的换行**不**压，原因能伪造出新行，所以对象只取最后一行。
/// - ID 按格式校验；要发进管理房间的命令只用校验过的事件 ID 拼（见 `AdminCommand`）。
public enum AdminReport: Sendable, Equatable {
    case message(MessageReport)
    case user(reporter: String, target: String, reason: String)
    case room(reporter: String, roomID: String, reason: String)

    public struct MessageReport: Sendable, Equatable {
        public var reporter: String
        public var eventID: String
        public var roomID: String
        /// 被举报的消息是谁发的（服务器写的，可信）。
        public var sender: String
        /// 原因。Beam 举报时把解密后的消息内容也写在这里（服务器看不到加密消息），这部分是举报人提供的，核实不了。
        public var reason: String
        /// 服务器自己看到的原文：只有不加密的消息才有，加密的是 nil（tuwunel 写 `unavailable`）。
        public var serverText: String?
    }

    public var reporter: String {
        switch self {
        case .message(let report): report.reporter
        case .user(let reporter, _, _), .room(let reporter, _, _): reporter
        }
    }

    /// 被举报的人（聊天举报没有）。
    public var targetUser: String? {
        switch self {
        case .message(let report): report.sender
        case .user(_, let target, _): target
        case .room: nil
        }
    }

    /// 服务器机器人的 ID。tuwunel 的 `server_user_localpart` 默认 conduit，已有的库改不了，Beam 只认默认的。
    public static func botID(server: String) -> String { "@conduit:\(server)" }

    /// `sender` 不是 `botID` 的一律不认。
    public static func parse(body: String, sender: String, server: String) -> AdminReport? {
        guard sender == botID(server: server) else { return nil }
        let lines = body.components(separatedBy: "\n")
        guard let first = lines.first else { return nil }
        if let reporter = first.dropPrefix("@room Event report received from ") {
            return parseMessage(lines, reporter: reporter)
        }
        if let reporter = first.dropPrefix("@room User report received from ") {
            guard lines.count >= 4, let target = lines[lines.count - 1].dropPrefix("Reported User ID: "),
                  lines[lines.count - 2].isEmpty, MatrixIDs.isUser(reporter), MatrixIDs.isUser(target),
                  let reason = reason(lines[1..<(lines.count - 2)])
            else { return nil }
            return .user(reporter: reporter, target: target, reason: reason)
        }
        if let reporter = first.dropPrefix("@room Room report received from ") {
            guard lines.count >= 4, let roomID = lines[lines.count - 1].dropPrefix("Room ID: "),
                  lines[lines.count - 2].isEmpty, MatrixIDs.isUser(reporter), MatrixIDs.isRoom(roomID),
                  let reason = reason(lines[1..<(lines.count - 2)])
            else { return nil }
            return .room(reporter: reporter, roomID: roomID, reason: reason)
        }
        return nil
    }

    private static func parseMessage(_ lines: [String], reporter: String) -> AdminReport? {
        guard lines.count == 11, lines[2].isEmpty, lines[9].isEmpty,
              let reason = lines[1].dropPrefix("Report Reason: "),
              let eventID = lines[3].dropPrefix("Event ID: "),
              let roomID = lines[4].dropPrefix("Room ID: "),
              lines[5].hasPrefix("Room Type: "), lines[6].hasPrefix("Room Alias: "),
              let sender = lines[7].dropPrefix("Sent By: "),
              let message = lines[8].dropPrefix("Message: "),
              lines[10] == "To redact it: !admin users redact-event \(eventID)",
              MatrixIDs.isUser(reporter), MatrixIDs.isEvent(eventID), MatrixIDs.isRoom(roomID), MatrixIDs.isUser(sender)
        else { return nil }
        return .message(MessageReport(
            reporter: reporter, eventID: eventID, roomID: roomID, sender: sender, reason: reason,
            serverText: message == "unavailable" ? nil : message))
    }

    private static func reason(_ lines: ArraySlice<String>) -> String? {
        guard let first = lines.first, let head = first.dropPrefix("Report Reason: ") else { return nil }
        return ([head] + lines.dropFirst()).joined(separator: "\n")
    }
}

/// 发进管理房间的文字命令。只有删单条消息还得靠它（tuwunel 没有删单条的管理接口），别的都走接口。
public enum AdminCommand {
    /// 事件 ID 不合格返回 nil，不拼命令。
    public static func redactEvent(_ eventID: String) -> String? {
        MatrixIDs.isEvent(eventID) ? "!admin users redact-event \(eventID)" : nil
    }
}

/// Matrix ID 的格式校验（宽松到能认 tuwunel 发的，严到拼进命令、URL 不出事：不许空格和控制字符）。
enum MatrixIDs {
    static func isUser(_ id: String) -> Bool {
        matches(id, prefix: "@", body: "A-Za-z0-9._=/+\\-", needsServer: true)
    }

    static func isEvent(_ id: String) -> Bool {
        matches(id, prefix: "$", body: "A-Za-z0-9_+/=\\-.:", needsServer: false)
    }

    static func isRoom(_ id: String) -> Bool {
        matches(id, prefix: "!", body: "A-Za-z0-9_+/=\\-.:", needsServer: false)
    }

    private static func matches(_ id: String, prefix: String, body: String, needsServer: Bool) -> Bool {
        let server = needsServer ? ":[A-Za-z0-9.\\-]+(:[0-9]{1,5})?" : ""
        let pattern = "^\\" + prefix + "[" + body + "]{1,255}" + server + "$"
        return id.utf8.count <= 255 && id.range(of: pattern, options: .regularExpression) != nil
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

/// 管理员看到的一个账号的状态（`GET /_synapse/admin/v2/users/{userId}`）。
public struct AdminUserStatus: Sendable, Equatable, Decodable {
    public var admin: Bool
    public var deactivated: Bool
    public var locked: Bool
    public var displayName: String?

    public init(admin: Bool = false, deactivated: Bool = false, locked: Bool = false, displayName: String? = nil) {
        self.admin = admin
        self.deactivated = deactivated
        self.locked = locked
        self.displayName = displayName
    }

    enum CodingKeys: String, CodingKey {
        case admin, deactivated, locked
        case displayName = "displayname"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        admin = try container.decodeIfPresent(Bool.self, forKey: .admin) ?? false
        deactivated = try container.decodeIfPresent(Bool.self, forKey: .deactivated) ?? false
        locked = try container.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
    }
}

/// 被举报的那条事件（`GET /_synapse/admin/v1/rooms/{roomId}/context/{eventId}?limit=0`）：
/// 删之前核对是不是一条消息、是不是那个人发的；删了以后看 `redacted` 确认。
public struct ReportedEvent: Sendable, Equatable {
    public var type: String
    public var sender: String
    public var redacted: Bool

    public init(type: String, sender: String, redacted: Bool) {
        self.type = type
        self.sender = sender
        self.redacted = redacted
    }

    /// 能当“一条消息”删的：普通消息、加密消息、贴纸。成员变动、改名这类不给删（举报接口不限类型，Codex 实测）。
    public var isMessage: Bool {
        ["m.room.message", "m.room.encrypted", "m.sticker"].contains(type)
    }
}
