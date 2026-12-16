import Foundation

/// 消息文字里的网址：只在本机认出 http / https 链接，做成可点的 AttributedString。
/// 不去请求网页预览（会把对方发的链接泄露给第三方网站，也违背端到端加密的初衷）。
public enum MessageText {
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
