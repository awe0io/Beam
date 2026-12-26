import Foundation

/// Matrix 用户 ID：`@localpart:server`。
public struct MatrixUserID: Hashable, Sendable, CustomStringConvertible {
    public var localpart: String
    public var server: String

    public init(localpart: String, server: String) {
        self.localpart = localpart
        self.server = server
    }

    /// 解析完整的 `@alice:example.com`；格式不对返回 nil。
    public init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("@"), let colon = text.firstIndex(of: ":") else { return nil }
        let localpart = String(text[text.index(after: text.startIndex)..<colon])
        let server = String(text[text.index(after: colon)...])
        guard Self.isValidLocalpart(localpart), !server.isEmpty, !server.contains(where: \.isWhitespace) else {
            return nil
        }
        self.init(localpart: localpart, server: server)
    }

    public var description: String { "@\(localpart):\(server)" }

    /// 规范里新账号允许的字符：小写字母、数字和 `. _ = - / +`，最长 255。
    public static func isValidLocalpart(_ localpart: String) -> Bool {
        guard !localpart.isEmpty, localpart.utf8.count <= 255 else { return false }
        return localpart.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "0"..."9", ".", "_", "=", "-", "/", "+": true
            default: false
            }
        }
    }

    /// Beam 官方服务器域名：这个服务器上的账号用 `https://beam.awe0.com/u/<账户 ID>` 当二维码和个人链接。
    public static let beamServer = "beam.awe0.com" // l10n: 不翻

    public var isBeamServer: Bool { server.lowercased() == Self.beamServer }

    /// 分享和“我的二维码”用的链接：beam.awe0.com 账号用通用链接（iPhone 系统相机一扫直接进 Beam），里面是现在的账户 ID，
    /// 不是 Matrix ID；自托管账号（或没有账户 ID、含 `/`）用 `matrix.to`。
    public func contactLink(username: String?) -> URL {
        if isBeamServer, let username, !username.contains("/"), username != ".", username != "..",
           var components = URLComponents(string: "https://\(Self.beamServer)") { // l10n: 不翻
            components.path = "/u/\(username)"
            if let url = components.url { return url }
        }
        var components = URLComponents(string: "https://matrix.to/")! // l10n: 不翻
        components.fragment = "/\(description)"
        return components.url!
    }

    /// 系统相机扫到的 Beam 通用链接：`https://beam.awe0.com/u/<账户 ID>`（容错去掉开头的 `@` 和末尾的 `/`）。
    /// 只认 https、默认端口、beam.awe0.com 和单段合法账户 ID。
    public static func fromUniversalLink(_ url: URL) -> ContactAddress? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == beamServer,
              url.port == nil,
              url.user == nil,
              url.password == nil
        else { return nil }
        var path = url.path
        if path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/u/") else { return nil }
        let rest = String(path.dropFirst("/u/".count))
        guard !rest.contains("/") else { return nil }
        let raw = rest.hasPrefix("@") ? String(rest.dropFirst()) : rest
        let localpart = raw.lowercased()
        guard localpart != ".", localpart != "..", isValidLocalpart(localpart) else { return nil }
        return .username(localpart, server: beamServer)
    }

    /// “扫一扫”扫到的好友二维码：`https://beam.awe0.com/u/<账户 ID>`、`https://matrix.to/#/@amy:example.com`
    /// （别的 Matrix 客户端也用）、`matrix:u/amy:example.com` 和直接写的 `@amy:example.com`。后面带的 `?via=` 之类不管。不是用户的返回 nil。
    public static func fromQRCode(_ text: String) -> ContactAddress? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let user = fromUniversalLink(url) {
            return user
        }
        var candidate: String?
        if let url = URL(string: trimmed), url.host?.lowercased() == "matrix.to", let fragment = url.fragment {
            var path = fragment.removingPercentEncoding ?? fragment
            if path.hasPrefix("/") { path.removeFirst() }
            candidate = path.split(separator: "?", maxSplits: 1).first.map(String.init)
        } else if trimmed.lowercased().hasPrefix("matrix:u/") {
            let rest = trimmed.dropFirst("matrix:u/".count)
            candidate = rest.split(separator: "?", maxSplits: 1).first.map { "@" + ($0.removingPercentEncoding ?? String($0)) }
        } else if trimmed.hasPrefix("@") {
            candidate = trimmed
        }
        return candidate.flatMap { MatrixUserID($0.lowercased()) }.map(ContactAddress.account)
    }

    /// “添加好友”里填的人：只填账户 ID 就是和自己同一台服务器的，
    /// 填完整 ID（`@lin:example.com`，`@` 可省）就照填的；粘贴的是好友链接（“我的二维码”分享出来的那种）就认链接。
    /// 去掉空白、转小写；不合规返回 nil。
    public static func contact(fromInput input: String, defaultServer: String) -> ContactAddress? {
        var link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // 链接没带 https://（浏览器地址栏里抄来的）。
        if link.lowercased().hasPrefix("\(beamServer)/u/") { link = "https://" + link } // l10n: 不翻
        if link.contains("://") || link.lowercased().hasPrefix("matrix:u/") {
            return fromQRCode(link) ?? linkInside(link).flatMap(fromQRCode)
        }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("@") { text.removeFirst() }
        if text.contains(":") { return MatrixUserID("@" + text).map(ContactAddress.account) }
        guard isValidLocalpart(text), !defaultServer.isEmpty else { return nil }
        return .username(text, server: defaultServer)
    }

    /// 整段消息粘贴进来的（“加我 https://…/u/amy，等你”）：挑出里面的链接，句末的标点不算。
    private static func linkInside(_ text: String) -> String? {
        guard let match = text.firstMatch(of: /https:\/\/[!-~]+/.ignoresCase()) else { return nil }
        var link = String(match.output)
        while let last = link.last, ".,;:!?)]}>\"'".contains(last) { link.removeLast() }
        return link
    }

    /// 该填用户名的地方填了邮箱（`lin@example.com`）：用户名里没有 `@`，开头那个除外。
    public static func looksLikeEmail(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.dropFirst().contains("@") && !text.contains(":")
    }

    /// 登录页“用户名”一步的输入：用户名，和填了完整 ID 时的服务器部分（`@Alice:example.com` →
    /// `alice`、`example.com`）。服务器部分不能丢：原来只取用户名，密码就发给了当前选的服务器（#118）。
    /// 用户名或服务器不合规返回 nil。
    public static func signInName(fromInput input: String) -> (localpart: String, server: String?)? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("@") { text.removeFirst() }
        var server: String?
        if let colon = text.firstIndex(of: ":") {
            let part = String(text[text.index(after: colon)...])
            guard HomeserverAddress.normalize(part) != nil else { return nil }
            server = part
            text = String(text[..<colon])
        }
        guard isValidLocalpart(text) else { return nil }
        return (text, server)
    }

    /// 只要用户名部分：去掉空白、转小写；填了完整 ID（`@alice:example.com`）或带 `@` 的也认。
    /// 不合规返回 nil。登录页要连服务器部分一起看，用 `signInName(fromInput:)`。
    public static func localpart(fromInput input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("@") { text.removeFirst() }
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        return isValidLocalpart(text) ? text : nil
    }
}
