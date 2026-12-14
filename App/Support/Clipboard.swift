import SwiftUI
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
}

/// 举报的理由（选一个，比自己写省事；服务器管理员看）。
enum ReportReason: String, CaseIterable, Identifiable {
    case spam = "垃圾信息或诈骗"
    case harassment = "骚扰或威胁"
    case illegal = "违法或色情内容"
    case other = "其他"

    var id: String { rawValue }
}
