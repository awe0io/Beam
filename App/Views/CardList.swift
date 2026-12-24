import SwiftUI

// 浅灰底上的白卡片列表（照 Luma）：“我”页、它的二级页面和聊天详情共用。
// 不用 Form：要自己定行高、缩进和卡片间距，一级和二级页面才是同一个样子（硬规则 28）。
// 弹出的面板（Sheet）还用 `BeamForm`，尺寸跟这里对齐。

/// “我”里点进去的二级页面：底色、左右边距、卡片间距和“我”首页一样。滚动、键盘避让照系统的。
struct MePage<Content: View>: View {
    let title: String
    /// 从弹出的面板里打开、或者外面已经藏了底栏时填 false：藏两次底部会多留一截。
    let hidesTabBar: Bool
    let content: Content

    init(_ title: String, hidesTabBar: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hidesTabBar = hidesTabBar
        self.content = content()
    }

    var body: some View {
        if hidesTabBar { page.hidesTabBarWithTransition() } else { page }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
                .readingWidth(ReadingWidth.page)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// 一张卡片，上面可以有小标题、下面可以有说明（13 号次要色，左边和卡片里的字对齐）。
struct MeSection<Content: View, Footer: View>: View {
    let header: String?
    let content: Content
    let footer: Footer

    init(_ header: String? = nil, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.header = header
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                Text(header)
                    .font(.footnote)
                    .foregroundStyle(.beamSecondary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 7)
                    .accessibilityAddTraits(.isHeader)
            }
            MeGroup { content }
            footer
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 8)
        }
    }
}

extension MeSection where Footer == EmptyView {
    init(_ header: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(header, content: content) { EmptyView() }
    }
}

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
        // 上下 5：平常的行还是 53，两行字、字号调大时不贴着分隔线。
        .padding(.horizontal, 20)
        .padding(.vertical, 5)
        .frame(minHeight: 53)
        .contentShape(.rect)
    }
}

/// 组里一行“名称　状态”：行尾状态文字用红、蓝、绿，平常的值用灰。
struct MeStatusRow: View {
    let title: String
    let value: String
    var tone: StatusTone = .neutral

    var body: some View {
        MeRow { Text(title) } trailing: {
            Text(value).foregroundStyle(tone.color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 组里一行单选：行尾灰字写现在选的、后面 ⌃⌄，点了弹系统菜单，改了就生效（硬规则 1、10）。
/// 不直接放 `.pickerStyle(.menu)` 的 Picker：它的值是蓝字，右边还自带一圈缩进，和别的行对不齐。
struct MeMenuRow<Value: Hashable, Options: View>: View {
    let title: String
    let systemImage: String
    /// 行尾写的字：现在选的那项。
    let value: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    var body: some View {
        MeRow { SettingsRowLabel(title, systemImage: systemImage) } trailing: {
            Menu {
                Picker(title, selection: $selection) { options }
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Text(value).foregroundStyle(.beamSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(value)
        }
    }
}

/// 组里点了就做一件事的一行（不进下一页）：蓝字，危险的用红字；做的时候行尾三个小点。
struct MeActionRow: View {
    let title: String
    var isDestructive = false
    var isWorking = false
    let action: () -> Void

    var body: some View {
        Button(role: isDestructive ? .destructive : nil, action: action) {
            MeRow {
                Text(title).foregroundStyle(isDestructive ? Color.beamDanger : Color.accentColor)
            } trailing: {
                if isWorking { WaitingDots().foregroundStyle(.beamSecondary) }
            }
        }
        .buttonStyle(MeRowButtonStyle())
    }
}

/// 卡片下面说明里的一句可点的话（“忘了密码，用邮箱重置”）。
struct MeFootnoteLink: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Color.accentColor)
                .multilineTextAlignment(.leading)
                // 一行小字只有十几点高：上下补到 44 好点，排版不变。
                .verticalHitPadding(14)
        }
        .buttonStyle(.borderless)
    }
}

/// 组里填东西的一行：整行点了都能开始输入。
struct MeFieldRow<Field: View>: View {
    let focus: () -> Void
    @ViewBuilder let field: Field

    var body: some View {
        field
            .textFieldStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
            .padding(.horizontal, 20)
            .contentShape(.rect)
            .onTapGesture(perform: focus)
    }
}

/// 页面唯一的提交按钮：不放进卡片，居中的玻璃胶囊（硬规则 17、19）。
struct MeSubmitButton: View {
    let title: String
    var isWorking = false
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            OnboardingButtonLabel(title: title, isWorking: isWorking)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .tint(tint)
        .frame(maxWidth: .infinity)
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
    /// 名字下面一行小字。
    let detail: String?
    let systemImage: String
    let color: Color?

    init(_ title: String, detail: String? = nil, systemImage: String, color: Color? = nil) {
        self.title = title
        self.detail = detail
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
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                        .monospacedDigit()
                }
            }
        }
    }
}
