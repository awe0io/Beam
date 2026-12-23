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

    /// 登录 / 注册：分步切换、标志从开屏滑入首屏与顶栏收拢。
    static func brand(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.52, bounce: 0.1)
    }

    /// 开屏退场与登录成功进主界面：有确定终点的缓出，不拖长尾（`LaunchSplash`、`RootView`）。
    static func launch(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.32)
    }
}

extension Color {
    /// 浅色、深色各一个 sRGB 值的动态颜色（Mac 上同样跟着系统外观走）。
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        let (lr, lg, lb) = components(light)
        let (dr, dg, db) = components(dark)
        #if os(iOS)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: dr, green: dg, blue: db, alpha: 1)
                : UIColor(red: lr, green: lg, blue: lb, alpha: 1)
        })
        #else
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: dr, green: dg, blue: db, alpha: 1)
                : NSColor(srgbRed: lr, green: lg, blue: lb, alpha: 1)
        })
        #endif
    }

    /// 详情、设置这类页面的底色：很浅的灰 #F6F7F8 / 纯黑，上面放白卡片（照 Luma，用户 2026-12-18 定）。
    static var beamBackground: Color {
        #if os(iOS)
        dynamic(light: 0xF6F7F8, dark: 0x000000)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// 列表类页面（聊天列表、会话、文件）的底色：纯白 / 纯黑（照 Luma）。
    static var beamChatBackground: Color {
        #if os(iOS)
        dynamic(light: 0xFFFFFF, dark: 0x000000)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// 自己发的消息气泡底色 #0956ED（照 Luma，白字对比度 5.9:1）。
    static let ownBubble = Color("OwnBubble")

    /// 对方消息气泡、会话里文件卡片与占位的底色：白底会话上用浅灰 #F0F0F2 / 深 #262629。
    static var incomingBubble: Color {
        #if os(iOS)
        dynamic(light: 0xF0F0F2, dark: 0x262629)
        #else
        Color.beamSurface
        #endif
    }

    /// 列表行按下时的底色（同系统列表的按下高亮）。
    static var beamPressed: Color {
        #if os(iOS)
        Color(uiColor: .systemGray5)
        #else
        Color(nsColor: .quaternaryLabelColor)
        #endif
    }

    /// 卡片、分组的纯色表面：浅灰底上的白（浅 #FFFFFF / 深 #1C1C1E）。
    static var beamSurface: Color {
        #if os(iOS)
        dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// 浮在内容上面的提示条（`noticeCard()`）：白 / 比卡片亮一档的 #2C2C2E，和底下的气泡分得开。
    static var beamNotice: Color {
        #if os(iOS)
        dynamic(light: 0xFFFFFF, dark: 0x2C2C2E)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// 分隔线：很淡的 #EFEFF0 / #2C2C2E（照 Luma）。
    static var beamSeparator: Color {
        #if os(iOS)
        dynamic(light: 0xEFEFF0, dark: 0x2C2C2E)
        #else
        Color(nsColor: .separatorColor)
        #endif
    }

    /// 危险、出错的红：偏暗一点的 #D7332A（照 Luma），深色 #FF453A。
    static var beamDanger: Color { dynamic(light: 0xD7332A, dark: 0xFF453A) }
}

/// 圆角只用这几档（DESIGN.md「间距、布局、圆角」），一律连续曲率；按钮、标签、状态用胶囊。
enum Radius {
    /// 小控件
    static let small: CGFloat = 10
    /// 中等：聊天气泡、气泡里的图片、二维码底
    static let medium: CGFloat = 16
    /// 文字气泡：单行 36 高时正好是胶囊
    static let bubble: CGFloat = 18
    /// 会话、登录页的输入框
    static let input: CGFloat = 22
    /// 数据块
    static let block: CGFloat = 24
    /// 卡片、扫码框
    static let card: CGFloat = 26
}

extension Shape where Self == RoundedRectangle {
    static var beamCard: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }
    static var beamBubble: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous) }
    static var beamInput: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.input, style: .continuous) }
    static var beamMedium: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.medium, style: .continuous) }
}

/// 状态色只用红、蓝、绿，未知用中性色（硬规则 21）。
enum StatusTone {
    case success, progress, danger, neutral

    var color: Color {
        switch self {
        case .success: .green
        case .progress: .accentColor
        case .danger: .beamDanger
        case .neutral: .secondary
        }
    }
}

extension View {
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
