import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 空状态：系统的 ContentUnavailableView，放在可用空间的上三分之一处，不放正中（硬规则 11）。
struct EmptyState: View {
    let title: String
    let systemImage: String
    let message: String
    /// 有就在说明下面放一个小号玻璃胶囊“重试”（规范第 11 条：小一号的系统按钮）。
    var retry: (() -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                    .frame(height: proxy.size.height * 0.12)
                ContentUnavailableView {
                    Label(title, systemImage: systemImage)
                } description: {
                    Text(message)
                } actions: {
                    if let retry {
                        Button("重试", action: retry)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                    }
                }
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// 列表行之间的分隔线：一个像素粗（不是 1pt，3 倍屏上 1pt 是 3 个像素，又粗又深），系统分隔线色，
/// 和系统列表、Telegram 一样（用户 2026-12-16 对照 Telegram 截图纠正的）。右端缩进 20。
struct HairlineDivider: View {
    var leading: CGFloat = 20
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, leading)
            .padding(.trailing, 20)
    }
}

/// 要提醒的异常（出错、要用户处理）：普通白底的一行，彩色圆点 + 红 / 蓝标题，下面一句说明。
/// 不加状态色底（用户 2026-12-14 否掉空大的彩色卡片）；平常的状态用 `StatusValueRow`。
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
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// 分组里显示状态的一行：左边名称，行尾状态文字用状态色（红、蓝、绿，未知灰）；说明放分组脚注。
/// 不做带底色的大卡片（用户 2026-12-14：绿字可以，空大的彩色卡片不要）。
struct StatusValueRow: View {
    let title: String
    let value: String
    let tone: StatusTone

    var body: some View {
        LabeledContent(title) {
            Text(value)
                .foregroundStyle(tone == .neutral ? Color.secondary : tone.color)
        }
    }
}

/// 还没接上的功能。用 Sheet 打开，下拉就能关；macOS 的 Sheet 不能下拉，才放一个“完成”。
struct PlaceholderSheet: View {
    let feature: PlaceholderFeature

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EmptyState(title: feature.title, systemImage: feature.systemImage, message: feature.message)
                .background(Color.beamBackground)
                .navigationTitle(feature.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                #endif
        }
        #if os(iOS)
        .presentationDetents([.fraction(0.72), .large])
        #else
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}

/// 骨架阶段还没做的功能，各自一句人话说明。
enum PlaceholderFeature: String, Identifiable {
    case newGroup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newGroup: "新建群聊"
        }
    }

    var systemImage: String {
        switch self {
        case .newGroup: "person.3"
        }
    }

    var message: String {
        switch self {
        case .newGroup: "拉几位好友建一个加密群聊。下个版本开放。"
        }
    }
}

/// 引导流程（欢迎页、登录注册）唯一的提交按钮：玻璃胶囊，居中，宽 220、高约 44。
/// 不做整宽，用户嫌整宽 50 高的按钮太大（2026-12-13）。
struct OnboardingButtonLabel: View {
    let title: String
    var isWorking = false

    var body: some View {
        ZStack {
            Text(title)
                .opacity(isWorking ? 0 : 1)
            if isWorking {
                ProgressView()
            }
        }
        .font(.body.weight(.semibold))
        .frame(width: 220)
        .padding(.vertical, 5)
    }
}

/// 玻璃胶囊按钮的文字：和 `OnboardingButtonLabel` 一样高。几颗并排时传 `width: nil`，放进同一个定宽容器里排。
struct ButtonLabel: View {
    let title: String
    var systemImage: String?
    /// nil：撑满外面给的宽度（几颗按钮在同一个定宽容器里排，合起来才严格一样宽）。
    var width: CGFloat? = 220
    var isWorking = false

    var body: some View {
        ZStack {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Text(title)
                }
            }
            .opacity(isWorking ? 0 : 1)
            if isWorking { ProgressView() }
        }
        .font(.body.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .padding(.vertical, 5)
    }
}

/// 列表里带圆形图标的一行：44pt 圆底白图标 + 标题 + 一行说明。“我的设备”和聊天页顶部的提醒共用，
/// 行高、字号一致（用户 2026-12-14 嫌提醒写了一大段、和“我的设备”大小不一样）。
struct IconRow: View {
    let systemImage: String
    var tint: Color = .accentColor
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(tint, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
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

/// 圆形头像：有图片用图片，没有就用名字首字（浅强调色底、强调色字）。
struct Avatar: View {
    let name: String
    var image: Data? = nil
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let picture = Self.picture(from: image) {
                picture
                    .resizable()
                    .scaledToFill()
            } else {
                Text(name.first.map { String($0).uppercased() } ?? "?")
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.accentColor.opacity(0.15))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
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
                            AccessibilityNotification.Announcement("\(title)。\(message)").post()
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
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.beamCard)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .beamCard)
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
