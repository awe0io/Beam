import Foundation

/// 登录页“服务器”一步的输入校验。
public enum HomeserverAddress {
    /// 把用户填的地址整理成服务器的根地址：没写协议补 `https://`，主机名转小写，
    /// 去掉末尾的 `/`。只接受 http / https、没有路径和查询的地址；
    /// 主机名要带一个点（`matrix.example.com`），或者是 `localhost`。
    /// 明文 `http://` 只给本机和局域网（和系统 ATS 放行的范围一样），公网一律 https。
    ///
    ///     normalize("Matrix.Example.com")        // https://matrix.example.com
    ///     normalize("http://127.0.0.1:18990/")   // http://127.0.0.1:18990
    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text) else { return nil }

        guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        guard let host = components.host?.lowercased(), isValidHost(host) else { return nil }
        if scheme == "http", !isLocal(host: host) { return nil }
        guard components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        if let port = components.port, !(1...65535).contains(port) { return nil }

        components.scheme = scheme
        components.host = host
        components.path = ""
        return components.url
    }

    /// 本机和局域网的主机：`localhost`、`*.local`、127/8、10/8、172.16/12、192.168/16、169.254/16。
    /// 只有这些可以用明文 http（自建在家里的服务器、开发用的本机服务器）。
    public static func isLocal(host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), let value = Int(part), value <= 255 else { return nil }
            return value
        }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    private static func isValidHost(_ host: String) -> Bool {
        if host == "localhost" { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.utf8.count <= 253 else { return false }
        return labels.allSatisfy { label in
            guard !label.isEmpty, label.utf8.count <= 63,
                  label.first != "-", label.last != "-"
            else { return false }
            return label.unicodeScalars.allSatisfy { scalar in
                switch scalar {
                case "a"..."z", "0"..."9", "-": true
                default: false
                }
            }
        }
    }
}
