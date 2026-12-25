import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 拷贝到剪贴板（iOS、Mac 通用）。
enum Clipboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    /// 拷密码、恢复密码、邀请码这类：只在本机（不经通用剪贴板同步到别的设备），到时间自动清掉。
    /// Mac 的剪贴板没有过期时间：到时间、或者在那之前退出 App 时，还是这一次拷的就清掉（用户又拷了别的就不动）。
    @MainActor
    static func copySecret(_ text: String, lifetime: Duration) {
        #if os(iOS)
        let seconds = Double(lifetime.components.seconds)
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(seconds)]
        )
        #else
        let pasteboard = NSPasteboard.general
        // 清空旧的，并且标明只留在这台 Mac 上。
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        let change = pasteboard.changeCount
        SecretClipboard.remember(change)
        Task { @MainActor in
            try? await Task.sleep(for: lifetime)
            // 只清自己这次拷的：期间又拷了一次，由那次的定时去清，不提前清掉。
            SecretClipboard.clearIfUnchanged(expected: change)
        }
        #endif
    }
}

#if os(macOS)
/// 拷到剪贴板的密钥、密码：到时间或者退出 App 时清掉，期间用户又拷了别的就不动。
@MainActor
enum SecretClipboard {
    private static var change: Int?
    private static var observer: NSObjectProtocol?

    static func remember(_ change: Int) {
        self.change = change
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { clearIfUnchanged() }
        }
    }

    /// - Parameter expected: 定时清理传自己那次拷贝的编号；退出时不传，清最近那次。
    static func clearIfUnchanged(expected: Int? = nil) {
        guard let change, expected == nil || expected == change, NSPasteboard.general.changeCount == change else { return }
        NSPasteboard.general.clearContents()
        self.change = nil
    }
}
#endif

/// 举报的理由（选一个，比自己写省事；服务器管理员看）。原始值写进举报，固定中文；界面上用 `title`。
enum ReportReason: String, CaseIterable, Identifiable {
    // l10n: 不翻 开始
    case spam = "垃圾信息或诈骗"
    case harassment = "骚扰或威胁"
    case illegal = "违法或色情内容"
    case other = "其他"
    // l10n: 不翻 结束

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam: String(localized: "垃圾信息或诈骗")
        case .harassment: String(localized: "骚扰或威胁")
        case .illegal: String(localized: "违法或色情内容")
        case .other: String(localized: "其他")
        }
    }
}
