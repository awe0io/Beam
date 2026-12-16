import Foundation

/// 服务器管理员发的注册邀请码（tuwunel 的管理接口 `/_synapse/admin/v1/registration_tokens`，格式同 Synapse）。
///
/// 不在管理员房间里发 `!admin token ...`：那个房间不加密、历史一直留着，`token list` 的回复会把
/// 配置文件里的固定码和所有邀请码明文留在里面（Codex 审查实测）。接口的结果只回到发请求的这台设备。
public struct RegistrationToken: Sendable, Equatable, Identifiable {
    public var token: String
    /// 最多能用几次；nil 是不限。
    public var usesAllowed: Int?
    /// 正在注册、还没完成的次数（也占名额）。
    public var pending: Int
    /// 已经用掉的次数。
    public var completed: Int
    /// 到什么时候失效；nil 是不过期。
    public var expiry: Date?

    public var id: String { token }

    public init(token: String, usesAllowed: Int?, pending: Int = 0, completed: Int = 0, expiry: Date?) {
        self.token = token
        self.usesAllowed = usesAllowed
        self.pending = pending
        self.completed = completed
        self.expiry = expiry
    }

    public enum Status: Sendable, Equatable {
        case active, usedUp, expired
    }

    public func status(now: Date = .now) -> Status {
        if let expiry, expiry <= now { return .expired }
        if let usesAllowed, completed + pending >= usesAllowed { return .usedUp }
        return .active
    }

    /// 不限次数也不过期。配置文件里的固定码在接口里就是这个样子，和这种动态码分不出来（Codex 实测），
    /// 所以界面上不列出来，只说“另有几个”；Beam 自己发的码都带次数和期限。
    public var isUnlimited: Bool { usesAllowed == nil && expiry == nil }
}

extension RegistrationToken: Decodable {
    enum CodingKeys: String, CodingKey {
        case token, pending, completed
        case usesAllowed = "uses_allowed"
        case expiry = "expiry_time"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decode(String.self, forKey: .token)
        usesAllowed = try container.decodeIfPresent(Int.self, forKey: .usesAllowed)
        pending = try container.decodeIfPresent(Int.self, forKey: .pending) ?? 0
        completed = try container.decodeIfPresent(Int.self, forKey: .completed) ?? 0
        // 毫秒时间戳。
        expiry = try container.decodeIfPresent(Int64.self, forKey: .expiry).map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }
}

/// 管理面板里“发邀请码”的两种。
public enum InviteKind: String, Sendable, CaseIterable, Identifiable {
    /// 给一个人：只能用一次，7 天内有效。
    case single
    /// 给一群人（比如 TestFlight 测试的朋友）：最多 5 个人，30 天内有效。
    case group

    public var id: String { rawValue }

    public var usesAllowed: Int {
        switch self {
        case .single: 1
        case .group: 5
        }
    }

    public var validDays: Int {
        switch self {
        case .single: 7
        case .group: 30
        }
    }
}

/// 发给朋友的那段话：邀请码单独占一行，方便对方长按拷贝。
public enum InviteShareText {
    /// `server`：不是 App 默认的服务器时传进来（比如 `matrix.example.com`），写明注册时先换服务器，
    /// 不然对方照着默认服务器注册，邀请码对不上（Codex 审查）。
    public static func text(for token: RegistrationToken, server: String? = nil, calendar: Calendar = .current, now: Date = .now) -> String {
        var lines = ["来 Beam 和我聊天吧。下载 Beam，注册时填这个邀请码：", "", token.token, ""]
        if let server { lines.append("注册时先把服务器改成 \(server)。") }
        var limits: [String] = []
        if let expiry = token.expiry { limits.append("\(deadline(expiry, calendar: calendar, now: now))前有效") }
        if let uses = token.usesAllowed { limits.append(uses == 1 ? "只能用一次" : "最多 \(uses) 个人用") }
        if !limits.isEmpty { lines.append(limits.joined(separator: "，") + "。") }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// 从别人转来的那段邀请文字里取出的东西。
    public struct Parsed: Equatable, Sendable {
        public let token: String
        /// 邀请文字里写了要先换的服务器（`text(for:server:)` 的那一句）；没写是 App 默认的服务器。
        public let server: String?

        public init(token: String, server: String?) {
            self.token = token
            self.server = server
        }
    }

    /// 注册填邀请码时整段粘贴了邀请文字：取出邀请码（“…邀请码：”下面那一行，或者“邀请码：xxx”同一行），
    /// 还有要换的服务器。只填了码本身（没有“邀请码”几个字）返回 nil，照原样用。
    public static func parse(_ text: String) -> Parsed? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var token: String?
        if let header = lines.firstIndex(where: { $0.contains("邀请码") && ($0.hasSuffix("：") || $0.hasSuffix(":")) }) {
            token = lines[(header + 1)...].first { !$0.isEmpty }
        } else if let line = lines.first(where: { $0.contains("邀请码") }),
                  let colon = line.range(of: "邀请码[：:]", options: .regularExpression) {
            token = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0.isWhitespace || $0 == "。" || $0 == "，" }).first.map(String.init)
        }
        guard let token, token.range(of: #"^[A-Za-z0-9._~+/=-]{1,128}$"#, options: .regularExpression) != nil else {
            return nil
        }
        let server = lines.lazy.compactMap { line -> String? in
            guard let range = line.range(of: "注册时先把服务器改成") else { return nil }
            let rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            let value = rest.hasSuffix("。") ? String(rest.dropLast()) : rest
            return value.isEmpty ? nil : value
        }.first
        return Parsed(token: token, server: server)
    }

    /// “12月23日 21:30”；今年以外的带上年份。
    public static func deadline(_ date: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let sameYear = calendar.component(.year, from: now) == parts.year
        let day = "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return (sameYear ? "" : "\(parts.year ?? 0)年") + day + " " + time
    }
}

/// 管理员帮人重置密码时生成的临时密码：16 个字符分四组（`k7mq-x3fp-9rtw-h2nc`），
/// 去掉容易看错的 0 o 1 l i，口头念、手抄都不容易错；约 79 位随机性。
public enum TemporaryPassword {
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")

    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return make(using: &generator)
    }

    static func make(using generator: inout some RandomNumberGenerator) -> String {
        (0..<4).map { _ in String((0..<4).map { _ in alphabet.randomElement(using: &generator)! }) }
            .joined(separator: "-")
    }

    /// 转交给对方的那段话：密码单独占一行。
    public static func shareText(_ password: String) -> String {
        "你的 Beam 密码重置好了，新密码：\n\n\(password)\n\n登录后在“我 → 修改密码”换一个自己的。"
    }
}
