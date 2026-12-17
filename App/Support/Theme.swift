import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 应用外观：跟随系统、浅色、深色（持久化在 UserDefaults 的 `appearance`，改了立即生效）。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// 同步到原生窗口：单靠 `.preferredColorScheme(nil)` 从浅 / 深切回“跟随系统”时，
    /// UIKit 弹窗、Sheet 和 `IslandAvatarView` 的 `traitCollection` 可能还停在旧的外观。
    @MainActor static func apply(_ scheme: ColorScheme?) {
        #if os(iOS)
        let style: UIUserInterfaceStyle = switch scheme {
        case .light: .light
        case .dark: .dark
        case nil: .unspecified
        @unknown default: .unspecified
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
        #else
        NSApp?.appearance = switch scheme {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case nil: nil
        @unknown default: nil
        }
        #endif
    }
}

/// 动效参数集中在这里，按用途命名（docs/DESIGN.md“动效与触感”）。
/// 减弱动态效果时一律换成 150–200ms 的缓动，不回弹。
enum Motion {
    /// 轻反馈：按下、勾选。
    static func snappy(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.22, bounce: 0.15)
    }

    /// 标准过渡：换一步、展开收起（stiffness 210 / damping 28）。
    static func standard(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .interpolatingSpring(stiffness: 210, damping: 28)
    }

    /// 强调过渡：整页切换。
    static func gentle(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.36, bounce: 0.1)
    }

    /// 开屏退场：气泡放大一点、整层淡出（`LaunchSplash`）。
    static func launch(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.36)
    }
}

extension Color {
    /// 页面底色（浅 #F2F2F7 / 深 #000000），同 iOS 设置。
    static var beamBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// 聊天列表和会话页的底色：iOS 用纯白 / 纯黑（同系统“信息”和主流聊天 App），两端一致，推入返回无色差（硬规则 16）。
    static var beamChatBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// 自己发的消息气泡底色（浅 #0070E8 / 深 #0A6EE3）：比主题蓝深一点，白字对比度过 4.5:1（主题蓝只有 4.0 / 3.65，#67）。
    static let ownBubble = Color("OwnBubble")

    /// 对方消息气泡、会话里文件卡片与占位的底色：在纯白 / 纯黑会话底上清晰可辨（同系统“信息”浅 #E9E9EB / 深 #262629）。
    static var incomingBubble: Color {
        #if os(iOS)
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x26 / 255.0, green: 0x26 / 255.0, blue: 0x29 / 255.0, alpha: 1)
                : UIColor(red: 0xE9 / 255.0, green: 0xE9 / 255.0, blue: 0xEB / 255.0, alpha: 1)
        })
        #else
        Color.beamSurface
        #endif
    }

    /// 列表行按下时的底色（同系统列表的按下高亮）。
    static var beamPressed: Color {
        #if os(iOS)
        Color(uiColor: .systemGray4)
        #else
        Color(nsColor: .quaternaryLabelColor)
        #endif
    }

    /// 卡片、分组、输入框的纯色表面（浅 #FFFFFF / 深 #1C1C1E）。
    static var beamSurface: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
}

/// 圆角只用这几档（DESIGN.md「间距、布局、圆角」），一律连续曲率；按钮、标签、状态用胶囊。
enum Radius {
    /// 小控件
    static let small: CGFloat = 10
    /// 中等：聊天气泡、气泡里的图片、二维码底
    static let medium: CGFloat = 16
    /// 数据块
    static let block: CGFloat = 24
    /// 卡片、输入框、扫码框
    static let card: CGFloat = 26
}

extension Shape where Self == RoundedRectangle {
    static var beamCard: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }
    static var beamMedium: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.medium, style: .continuous) }
}

/// 状态色只用红、蓝、绿，未知用中性色（硬规则 21）。
enum StatusTone {
    case success, progress, danger, neutral

    var color: Color {
        switch self {
        case .success: .green
        case .progress: .accentColor
        case .danger: .red
        case .neutral: .secondary
        }
    }
}

extension View {
    /// 平台各自的列表样式：iOS 用分组卡片，macOS 用系统默认。
    @ViewBuilder func beamGroupedList() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        self
        #endif
    }

    /// 聊天列表样式：iOS 用通栏平铺列表并隐藏行尾箭头（同系统“信息”），macOS 保持系统默认。
    @ViewBuilder func beamChatList() -> some View {
        #if os(iOS)
        listStyle(.plain)
            .navigationLinkIndicatorVisibility(.hidden)
            .scrollContentBackground(.hidden)
            .background(Color.beamChatBackground)
        #else
        self
        #endif
    }

    /// iOS 上的大标题；macOS 没有这回事。
    @ViewBuilder func beamLargeTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.large)
        #else
        self
        #endif
    }
}
