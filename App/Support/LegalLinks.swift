import SwiftUI

/// 隐私政策和用户协议（仓库 docs/ 里的文档，GitHub 上公开可读；App Store 审核要能点开）。
enum LegalLinks {
    static let privacy = URL(string: "https://github.com/awe0io/Beam/blob/main/docs/PRIVACY.md")!
    static let terms = URL(string: "https://github.com/awe0io/Beam/blob/main/docs/TERMS.md")!
}

/// 一行小字的“隐私政策 · 用户协议”，欢迎页底部和注册最后一步用。
struct LegalLinksText: View {
    /// 放在链接前面的一句话，比如“注册即表示同意”。
    var prefix: String? = nil
    var alignment: TextAlignment = .center

    var body: some View {
        let links = "[隐私政策](\(LegalLinks.privacy.absoluteString)) · [用户协议](\(LegalLinks.terms.absoluteString))"
        // LocalizedStringKey 才会把 Markdown 链接变成可点的链接。
        Text(LocalizedStringKey(prefix.map { "\($0) \(links)" } ?? links))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .tint(Color.accentColor)
            .multilineTextAlignment(alignment)
    }
}
