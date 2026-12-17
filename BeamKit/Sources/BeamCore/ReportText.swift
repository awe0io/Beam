import Foundation

/// 举报理由的文字。消息是加密的，服务器看不到，App 把那条的内容写进理由里交给管理员。
///
/// 服务器（tuwunel）限理由 2000 字节（UTF-8，不是字数），超了整条举报被拒（`M_INVALID_PARAM`），
/// 一条长消息（中文 667 个字就超）就举报不了。所以太长就截断、末尾加“…”；按字截，不切坏汉字和表情。
public enum ReportText {
    public static let maxBytes = 2000

    /// 举报一条消息：原因 + 附上的内容。
    public static func message(reason: String, content: String) -> String {
        // 发给服务器的举报理由，格式固定，不随举报人的界面语言变。
        truncated("\(reason)（举报人附上的消息内容）：\(content)", maxBytes: maxBytes) // l10n: 不翻
    }

    static func truncated(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let ellipsis = "…" // l10n: 不翻
        let budget = maxBytes - ellipsis.utf8.count
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let size = text[index].utf8.count
            if used + size > budget { break }
            used += size
            end = text.index(after: index)
        }
        return String(text[..<end]) + ellipsis
    }
}
