import Foundation

/// 消息文字里的网址：只在本机认出 http / https 链接，做成可点的 AttributedString。
/// 不去请求网页预览（会把对方发的链接泄露给第三方网站，也违背端到端加密的初衷）。
/// 还有一条消息装得下多少字。
public enum MessageText {
    /// 一条消息的字最多多少字节（按写进 JSON 以后算）。Matrix 一个事件最大 65,536 字节，加密后的字要长出三分之一；
    /// 实测两个人的聊天里最多 48,368 字节，人多、消息来得密的群里别的字段还要多占一点，所以留了余地。
    static let maxBytes = 45_000

    /// 这段字一条消息装不装得下。改已经发出去的消息时，新的字在里面要带两份（一份给不认“修改”的客户端看），只能装一半。
    public static func fits(_ text: String, editing: Bool = false) -> Bool {
        jsonBytes(of: text) * (editing ? 2 : 1) <= maxBytes
    }

    /// 带格式的字：纯文字和 HTML 各写一份。
    public static func fits(_ text: FormattedText, editing: Bool = false) -> Bool {
        let bytes = jsonBytes(of: text.plain) + (text.isPlain ? 0 : jsonBytes(of: text.html))
        return bytes * (editing ? 2 : 1) <= maxBytes
    }

    /// 写进 JSON 占多少字节：引号、反斜杠、换行、制表符这些前面要加一个反斜杠，别的控制字符写成 `\u001b` 这样的 6 个字节。
    static func jsonBytes(of text: String) -> Int {
        text.utf8.reduce(0) { total, byte in
            switch byte {
            case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: total + 2
            case 0..<0x20: total + 6
            default: total + 1
            }
        }
    }

    // NSDataDetector 建一次很贵，建好以后只读、可以跨线程用（NSRegularExpression 的文档这么说）。
    nonisolated(unsafe) private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// 认出来的网址和它在原文里的位置，按出现顺序。邮箱（mailto）、电话之类不算。
    public static func links(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        // 没有点号就不可能有网址，省掉一次检测（大多数聊天消息走这里）。
        guard text.contains("."), let detector else { return [] }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let range = Range(match.range, in: text) else { return nil }
            return (range, url)
        }
    }

    /// 原文不变，认出来的网址那一段带上 `.link`；没有网址就是普通文字。
    public static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        // AttributedString(text) 的字符和原文一一对应：按字符偏移量换算位置。
        for link in links(in: text) {
            let start = text.distance(from: text.startIndex, to: link.range.lowerBound)
            let length = text.distance(from: link.range.lowerBound, to: link.range.upperBound)
            let lower = result.characters.index(result.startIndex, offsetBy: start)
            let upper = result.characters.index(lower, offsetBy: length)
            result[lower..<upper].link = link.url
        }
        return result
    }
}
