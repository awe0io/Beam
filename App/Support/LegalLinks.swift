import SwiftUI

/// 隐私政策和用户协议的公开网页地址（App Store 审核元数据用；App 内一律用原生 `LegalDocumentView` 打开）。
enum LegalLinks {
    static let privacy = URL(string: "https://github.com/awe0io/Beam/blob/main/docs/PRIVACY.md")!
    static let terms = URL(string: "https://github.com/awe0io/Beam/blob/main/docs/TERMS.md")!
}

/// 一行小字的“隐私政策 · 用户协议”，欢迎页底部和注册最后一步用。点开走原生阅读页，不跳外部浏览器。
struct LegalLinksText: View {
    /// 放在链接前面的一句话，比如“注册即表示同意”。
    var prefix: String? = nil
    var alignment: TextAlignment = .center

    @State private var presenting: LegalDocument?

    var body: some View {
        let links = String(localized: "[隐私政策](\(LegalDocument.privacy.internalURL.absoluteString)) · [用户协议](\(LegalDocument.terms.internalURL.absoluteString))")
        // LocalizedStringKey 把 Markdown 链接变成可点文本，再用 OpenURLAction 截获打开原生页面。
        Text(LocalizedStringKey(prefix.map { "\($0) \(links)" } ?? links))
            .font(.footnote)
            .foregroundStyle(.beamSecondary)
            .tint(Color.accentColor)
            .multilineTextAlignment(alignment)
            .environment(\.openURL, OpenURLAction { url in
                if let document = LegalDocument.from(internalURL: url) {
                    presenting = document
                    return .handled
                }
                return .systemAction
            })
            .sheet(item: $presenting) { document in
                LegalDocumentSheet(document: document)
            }
    }
}
