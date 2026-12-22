import SwiftUI

// 浅灰底上的白卡片列表（照 Luma）：“我”页和聊天详情共用。
// 不用 Form：要自己定行高、缩进和卡片间距；页面里没有输入框（改名走系统弹窗），不碰键盘避让。

/// 列表里的一组：和系统分组列表一样的圆角卡片。
struct MeGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.beamSurface, in: .beamCard)
            // 首尾两行按下的底色跟着卡片圆角裁掉。
            .clipShape(.beamCard)
    }
}

/// 组里的一行：左边内容，右边附件，整行可点。
struct MeRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading
            Spacer(minLength: 8)
            trailing
        }
        // 照搬 iOS 设置：内容缩进 20、行高 53（docs/DESIGN.md“间距、布局、圆角”，#39）。
        .padding(.horizontal, 20)
        .frame(minHeight: 53)
        .contentShape(.rect)
    }
}

/// 分隔线：带图标块的行从 60 开始（20 缩进 + 28 图标块 + 12 间距），纯文字的行从 20。
struct MeDivider: View {
    var inset: CGFloat = 60

    var body: some View {
        HairlineDivider(leading: inset)
    }
}

/// 列表行按下时整行变灰（和系统列表一样），不可点时变淡。`.plain` 按下没有任何反馈（#39）。
struct MeRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    struct Row: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : 0.45)
                .background(configuration.isPressed ? Color.beamPressed : .clear)
        }
    }
}

struct MeChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }
}

/// 设置列表的一行：单色线稿图标 + 名字（照 Luma，用户 2026-12-18 定，不再用系统设置那样的彩色小方块）。
/// `color` 只留给要提醒的行（比如红色的退出登录），平常的行图标和文字同色。
struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    let color: Color?

    init(_ title: String, systemImage: String, color: Color? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        // 不用 Label：它的图标和文字间距由系统定，分隔线对不齐；这里固定 12，图标占 28 宽（分隔线从 60 开始）。
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18))
                .foregroundStyle(color ?? Color.primary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text(title)
        }
    }
}

/// 隐私和安全页的行标签：28pt 圆角 7pt 系统色图标块 + 白色图标 + 标题（参考 Telegram 隐私和安全页与 docs/DESIGN.md 视觉基础）。
struct ColoredIconRowLabel: View {
    let title: String
    let systemImage: String
    let background: Color

    init(_ title: String, systemImage: String, background: Color) {
        self.title = title
        self.systemImage = systemImage
        self.background = background
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.primary)
        }
    }
}
