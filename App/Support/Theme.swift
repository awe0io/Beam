import SwiftUI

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

    /// 卡片、分组、输入框的纯色表面（浅 #FFFFFF / 深 #1C1C1E）。
    static var beamSurface: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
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

    /// iOS 上的大标题；macOS 没有这回事。
    @ViewBuilder func beamLargeTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.large)
        #else
        self
        #endif
    }
}
