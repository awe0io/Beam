import SwiftUI
#if os(iOS)
import SafariServices
#endif

extension View {
    /// 这一页里点到的网页链接（http / https）在应用内浏览器里打开，看完点“完成”回到原处，不跳出 App。
    /// 用系统的 SFSafariViewController：和 Safari 一样的地址栏、阅读器、分享，Cookie 和 Safari 隔开。
    /// 别的链接（邮件、电话）照系统默认；Mac 上照常用默认浏览器打开。
    func opensWebLinksInApp() -> some View {
        modifier(InAppBrowserModifier())
    }
}

private struct BrowsedPage: Identifiable {
    let id = UUID()
    let url: URL
}

private struct InAppBrowserModifier: ViewModifier {
    @State private var page: BrowsedPage?

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                    return .systemAction
                }
                page = BrowsedPage(url: url)
                return .handled
            })
            .fullScreenCover(item: $page) { page in
                SafariView(url: page.url) { self.page = nil }
                    .ignoresSafeArea()
            }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// 包一层 SFSafariViewController。它自带“完成”按钮（硬规则 14：不再另放关闭按钮），
/// 点了通过代理告诉 SwiftUI 收起，不然 SwiftUI 那边以为还开着，下次点同一个链接打不开。
private struct SafariView: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @preconcurrency SFSafariViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onFinish()
        }
    }
}
#endif
