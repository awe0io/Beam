import Foundation

/// 登录页“服务器”一步的输入校验。
public enum HomeserverAddress {
    /// 把用户填的地址整理成服务器的根地址：没写协议补 `https://`，主机名转小写，
    /// 去掉末尾的 `/`。只接受 http / https、没有路径和查询的地址；
    /// 主机名要带一个点（`matrix.example.com`），或者是 `localhost`。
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
