import BeamCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 空白页：自己画的线稿（出现时动一次）、一句标题、一句说明。有明确的下一步就直接放一颗按钮，
/// 不写“点右上角的＋”让人去找（硬规则 11）；下一步就在眼前（输入栏）或没什么可做的不放。整页用时加 `.upperThird()`。
struct EmptyState: View {
    let title: String
    let message: String
    let art: LineArtView.Art
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 20) {
            words
            if let actionTitle, let action {
                Button(action: action) { ButtonLabel(title: actionTitle) }
                    .buttonStyle(.beamPrimary)
                    .accessibilityIdentifier("empty-action")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }

    private var words: some View {
        VStack(spacing: 0) {
            LineArtView(art: art)
                .padding(.bottom, 14)
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        // 说明窄一点，两行差不多长，不拖满整屏。
        .frame(maxWidth: 280)
        .accessibilityElement(children: .combine)
    }
}

/// 没打开、出错了：系统的 ContentUnavailableView 加“重试”。不是空白页，不给重试就没有出路，所以留按钮。
struct FailedState: View {
    let title: String
    let systemImage: String
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.beamSoft)
        }
        .fixedSize(horizontal: false, vertical: true)
        .upperThird()
    }
}

/// 列表里没加载出来的一段：灰字说清楚，后面一颗小“重试”。长的说明不塞进按钮里（硬规则 29）。
struct RetryNote: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
            Button("重试", action: retry)
                .buttonStyle(.beamSoft)
                .controlSize(.small)
        }
    }
}

extension View {
    /// 放在可用空间的上三分之一处，不放正中（硬规则 11）。
    func upperThird() -> some View {
        GeometryReader { proxy in
            self
                .frame(maxWidth: .infinity)
                .padding(.top, proxy.size.height * 0.12)
        }
    }

    /// 浮在内容上面、写着一句话以上说明的提示条：纯色卡片、一圈细边、淡淡的影子。
    /// 不用玻璃（用户 2026-12-23：长字说明不要用液态玻璃，硬规则 29）。
    func noticeCard() -> some View {
        background {
            RoundedRectangle.beamCard
                .fill(Color.beamNotice)
                .shadow(color: .black.opacity(0.10), radius: 12, y: 3)
        }
        .overlay { RoundedRectangle.beamCard.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
    }
}

/// 列表行之间的分隔线：一个像素粗（不是 1pt，3 倍屏上 1pt 是 3 个像素，又粗又深），系统分隔线色，
/// 和系统列表、Telegram 一样（用户 2026-12-16 对照 Telegram 截图纠正的）。右端缩进 20。
struct HairlineDivider: View {
    var leading: CGFloat = 20
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(Color.beamSeparator)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, leading)
            .padding(.trailing, 20)
    }
}

/// 要提醒的异常（出错、要用户处理）：普通白底的一行，彩色圆点 + 红 / 蓝标题，下面一句说明。
/// 不加状态色底（用户 2026-12-14 否掉空大的彩色卡片）；平常的状态用 `MeStatusRow`。
struct StatusCard: View {
    let tone: StatusTone
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tone.color)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tone.color)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// 收尾那颗提交按钮的字：配 `.buttonStyle(.beamPrimary)`，居中，宽 220、高约 44。
/// 不做整宽，用户嫌整宽 50 高的按钮太大（2026-12-13）。
struct OnboardingButtonLabel: View {
    let title: String
    var isWorking = false

    var body: some View {
        ZStack {
            Text(title)
                .opacity(isWorking ? 0 : 1)
            if isWorking { WaitingDots() }
        }
        .font(.body.weight(.semibold))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .frame(minWidth: 220)
        .padding(.vertical, 5)
        .modifier(BusyLabel(title: title, isWorking: isWorking))
    }
}

extension View {
    /// 主按钮下面（旁边）的第二个选项：浅灰底的胶囊；文字用和主按钮一样大的 `ButtonLabel`，
    /// 两颗同宽同高，主次只靠深浅分清（docs/DESIGN.md 硬规则 30）。危险操作给按钮写 `role: .destructive`，字变红。
    func secondaryCapsule() -> some View { buttonStyle(.beamSoft) }
}

/// 页面里的按钮：实心胶囊，不用玻璃、不用蓝（用户 2026-12-25：“不是所有按钮都要用液体玻璃”）。
/// 主按钮黑底白字（深色反过来），次按钮浅灰底；危险的主按钮红底白字，次按钮红字。
/// 大小照 `controlSize`，和系统按钮一样在标签外面加一圈：配 `OnboardingButtonLabel` 正好约 220 × 44。
/// 玻璃只留给浮在内容上面的（导航栏、输入栏、看图和相机上的按钮），那些照旧用系统的 `.glass`。
struct BeamButtonStyle: ButtonStyle {
    enum Weight { case primary, soft }

    var weight: Weight
    var isDanger = false

    func makeBody(configuration: Configuration) -> some View {
        CapsuleLabel(configuration: configuration, weight: weight, isDanger: isDanger || configuration.role == .destructive)
    }

    // 不能叫 Body：会和 ButtonStyle 的关联类型 Body 撞名，编译不过。
    private struct CapsuleLabel: View {
        let configuration: Configuration
        let weight: Weight
        let isDanger: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize

        private var isSmall: Bool { controlSize == .small || controlSize == .mini }

        var body: some View {
            configuration.label
                .font(isSmall ? .subheadline.weight(.medium) : .body.weight(weight == .primary ? .semibold : .medium))
                .foregroundStyle(ink)
                .padding(.horizontal, isSmall ? 12 : 16)
                .padding(.vertical, isSmall ? 5 : (controlSize == .large ? 11 : 6))
                .background(fill, in: Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.68 : 1) : 0.38)
                // 小号的看着只有三十来点高，点的范围补到 44 左右。
                .contentShape(Rectangle().inset(by: isSmall ? -8 : -4))
        }

        private var ink: Color {
            switch weight {
            case .primary: isDanger ? .white : .beamOnInk
            case .soft: isDanger ? .beamDanger : .primary
            }
        }

        private var fill: Color {
            switch weight {
            case .primary: isDanger ? .beamDangerFill : .beamInk
            case .soft: .beamSoftFill
            }
        }
    }
}

extension ButtonStyle where Self == BeamButtonStyle {
    /// 一页里最要紧的那颗。
    static var beamPrimary: BeamButtonStyle { BeamButtonStyle(weight: .primary) }
    /// 收尾就是删除、退出、重置的那颗。
    static var beamDangerPrimary: BeamButtonStyle { BeamButtonStyle(weight: .primary, isDanger: true) }
    /// 次要的、零碎的。
    static var beamSoft: BeamButtonStyle { BeamButtonStyle(weight: .soft) }
}

/// 胶囊按钮的文字：和 `OnboardingButtonLabel` 一样高。几颗并排时传 `width: nil`，放进同一个定宽容器里排。
/// 只有文字，不收图标：按钮要么只放字，要么只放图标（docs/DESIGN.md 硬规则 26）。
struct ButtonLabel: View {
    let title: String
    /// nil：撑满外面给的宽度（几颗按钮在同一个定宽容器里排，合起来才严格一样宽）。
    var width: CGFloat? = 220
    var isWorking = false

    var body: some View {
        ZStack {
            Text(title)
                .opacity(isWorking ? 0 : 1)
            if isWorking { WaitingDots() }
        }
        .font(.body.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, width == nil ? 0 : 12)
        .frame(minWidth: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .padding(.vertical, 5)
        .modifier(BusyLabel(title: title, isWorking: isWorking))
    }
}

/// 按钮在等服务器时文字换成了三个点：旁白照样读按钮的名字，加一句“正在处理”。
private struct BusyLabel: ViewModifier {
    let title: String
    let isWorking: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(isWorking ? String(localized: "正在处理") : "")
    }
}

extension View {
    /// 可点区域往上下各补 `amount`，看着和排版都不变（规范：可点区域至少 44×44，小按钮用透明内边距补足）。
    /// 补出来的那圈在父视图外面也点得到；放在会裁剪点击的容器（横向 ScrollView）里时补不出去，那里改排版。
    func verticalHitPadding(_ amount: CGFloat) -> some View {
        padding(.vertical, amount)
            .contentShape(Rectangle())
            .padding(.vertical, -amount)
    }
}

/// 内容最宽多少：Mac 宽窗口、iPhone 横屏时不把行拉满整屏（docs/DESIGN.md“间距、布局、圆角”）。
enum ReadingWidth {
    /// 设置、详情这类卡片列表
    static let page: CGFloat = 640
    /// 会话的消息和输入栏
    static let conversation: CGFloat = 760
    /// 一条气泡
    static let bubble: CGFloat = 460
}

extension View {
    /// 最宽 `width`，在更宽的地方居中。
    func readingWidth(_ width: CGFloat) -> some View {
        frame(maxWidth: width).frame(maxWidth: .infinity)
    }

    /// 最宽 `width`，但短的还是照自己的宽度（`.frame(maxWidth:)` 会把短的也撑到那么宽）。
    func cappedWidth(_ width: CGFloat) -> some View {
        CappedWidth(width: width) { self }
    }

    /// “已拷贝”停 1.5 秒变回来，拷贝时一下触感。点按钮时 `copied += 1`，大于 0 就写“已拷贝”。
    func copiedFeedback(_ copied: Binding<Int>) -> some View {
        sensoryFeedback(.success, trigger: copied.wrappedValue) { old, new in new > old }
            .task(id: copied.wrappedValue) {
                guard copied.wrappedValue > 0 else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                copied.wrappedValue = 0
            }
    }

    /// Mac 上回车发送，Shift / Option + 回车换行；输入法正在选字时回车照旧归输入法。iPhone 上回车就是换行。
    @ViewBuilder func sendsOnReturn(_ send: @escaping () -> Void) -> some View {
        #if os(macOS)
        onKeyPress(keys: [.return], phases: .down) { press in
            let editor = NSApp.keyWindow?.firstResponder as? NSTextView
            if editor?.hasMarkedText() == true { return .ignored }
            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                guard let editor else { return .ignored }
                editor.insertText("\n", replacementRange: editor.selectedRange())
                return .handled
            }
            send()
            return .handled
        }
        #else
        self
        #endif
    }
}

private struct CappedWidth: Layout {
    let width: CGFloat

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: capped(ProposedViewSize(bounds.size)))
    }
}

/// 列表里带圆形图标的一行：圆形彩底白图标 + 标题 + 一行说明。“我的设备”和聊天页顶部的提醒共用，
/// 行高、字号一致（用户 2026-12-14 嫌提醒写了一大段、和“我的设备”大小不一样）。
struct IconRow: View {
    let systemImage: String
    /// 平常的入口用石墨灰；提醒传 `.accentColor`，要紧的传 `.beamDanger`。
    var tint: Color = .beamGraphite
    let title: String
    let subtitle: String
    var iconSize: CGFloat = 44

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize * 0.41, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(tint.gradient, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.beamSecondary)
                    .lineLimit(1)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, iconSize > 44 ? 0 : 2)
        .accessibilityElement(children: .combine)
    }
}

/// 列表里点了弹出 Sheet 的一行：和 NavigationLink 一样行尾带箭头。
struct DisclosureButtonRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 圆形头像：有图片用图片；没有就用名字首字，渐变实色底白字。颜色按 `colorSeed` 固定：人用账号、聊天用聊天 ID，
/// 到处都是这一种样子（原来自己、群成员是浅蓝底蓝字，和聊天列表里的不像同一套）。
struct Avatar: View {
    let name: String
    var image: Data? = nil
    var size: CGFloat = 44
    /// 没给就按名字。
    var colorSeed: String? = nil

    var body: some View {
        Group {
            if let picture = Self.picture(from: image) {
                picture
                    .resizable()
                    .scaledToFill()
            } else {
                Text(AvatarSeed.initial(of: name))
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Self.color(for: colorSeed ?? name).gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    /// 按稳定哈希给没有头像的聊天分配颜色，跨启动保持一致；通知扩展的 `LetterAvatar` 是同一套颜色，改了一起改。
    static func color(for seed: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .green, .teal]
        return palette[AvatarSeed.colorIndex(for: seed)]
    }

    private static func picture(from data: Data?) -> Image? {
        guard let data else { return nil }
        #if os(iOS)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #else
        return NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

/// 聊天的头像（群头像、私聊对方的头像）：先看内存缓存，没有再让 SDK 下缩略图；没下来、没头像时显示名字首字。
struct RoomAvatar: View {
    let name: String
    let url: String?
    var size: CGFloat = 44
    var colorSeed: String? = nil

    @Environment(AppModel.self) private var app
    /// 这一行刚下好的（地址对得上才用，行被复用给别的聊天时不串）。
    @State private var loaded: (url: String, data: Data)?

    /// 连上服务器了再试一次：断网、切到后台时没下成的，不然一直是首字。
    private struct LoadKey: Equatable {
        let url: String?
        let isOnline: Bool
    }

    var body: some View {
        Avatar(name: name, image: image, size: size, colorSeed: colorSeed)
            .task(id: LoadKey(url: url, isOnline: app.syncStatus == .online)) { await load() }
    }

    private var image: Data? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.data }
        return AvatarCache.data(for: url)
    }

    private func load() async {
        guard let url, AvatarCache.data(for: url) == nil, let chat = app.chat else { return }
        guard let data = await chat.avatarThumbnail(url), !Task.isCancelled else { return }
        AvatarCache.store(data, for: url)
        loaded = (url, data)
    }
}

/// 顶部提示：用户操作没成功、或做完要告诉一声。浮在顶上的一张玻璃小卡片，约 5 秒自己收起，点一下也收
/// （DESIGN.md“反馈”：错误用顶部提示，不挡底栏和新增按钮）。不用 alert：alert 挡住整个界面、非点“好”不可。
/// 开着旁白时多留一会儿，并把内容读出来。
private struct TopNoticeModifier: ViewModifier {
    let title: String
    @Binding var message: String?
    let tone: StatusTone

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    card(message)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: message) {
                            AccessibilityNotification.Announcement(String(localized: "\(title)。\(message)")).post()
                            try? await Task.sleep(for: .seconds(voiceOver ? 10 : 5))
                            guard !Task.isCancelled else { return }
                            self.message = nil
                        }
                }
            }
            .animation(Motion.standard(reduceMotion), value: message)
    }

    private func card(_ message: String) -> some View {
        Button { self.message = nil } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(tone.color)
                    .frame(width: 8, height: 8)
                    .padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tone.color)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.beamCard)
        }
        .buttonStyle(.plain)
        .noticeCard()
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: 520)
        .accessibilityElement(children: .combine)
        .accessibilityHint("点一下收起")
        .accessibilityIdentifier("top-notice")
    }
}

extension View {
    /// `message` 不是 nil 时在顶上提示，收起时置回 nil。错误用 `.danger`，提醒用 `.progress`，做成了用 `.success`。
    func topNotice(_ title: String, message: Binding<String?>, tone: StatusTone = .danger) -> some View {
        modifier(TopNoticeModifier(title: title, message: message, tone: tone))
    }
}

/// 弹出面板里的分组表单（“我”的二级页面用 `MePage`，见 CardList.swift）：底色、卡片色和别的页面用同一套（`beamBackground` / `beamSurface`，docs/DESIGN.md 硬规则 16），
/// 以后再调颜色只改 Theme 一处，表单跟着变。
/// 某一行自己写了 `.listRowBackground(...)`（比如透明的按钮行）照旧以它自己的为准。
struct BeamForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        Form {
            Group { content }
                .listRowBackground(Color.beamSurface)
                .listRowSeparatorTint(Color.beamSeparator)
        }
        .formStyle(.grouped)
        // 照 Luma：很浅的灰底、白卡片（用户 2026-12-18 定）；卡片之间空 24、一行 53 高，和“我”页一样（硬规则 28）。
        // 保留系统 Form（键盘避让、菜单、输入框焦点、左右滑都照系统的），只改样子。
        .listSectionSpacing(24)
        .environment(\.defaultMinListRowHeight, 53)
        .scrollContentBackground(.hidden)
        .background(Color.beamBackground)
        #else
        Form { content }
            .formStyle(.grouped)
        #endif
    }
}
