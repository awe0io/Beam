import SwiftUI

#if os(iOS)
/// 一级页面（聊天、文件）的顶栏，照 Luma（用户 2026-12-18“完全复刻”）：左上自己的头像（点了切到“我”）
/// 挨着页面标题，右上的按钮由各页自己放进 `.topBarTrailing`（系统把相邻的几颗合成一颗玻璃胶囊）。
/// 保留系统导航栏（不自画）：右滑返回、底栏随转场淡入淡出、旁白顺序都照系统的来；只把系统标题拿掉。
struct RootHeader<Title: View>: ViewModifier {
    let title: String
    @ViewBuilder var titleView: () -> Title

    func body(content: Content) -> some View {
        content
            // 标题还设着：旁白、多任务切换、返回菜单要用；显示上换成左上角自己画的那一行。
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 10) {
                        MyAvatarButton()
                        titleView()
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }
}

extension View {
    /// 一级页面的顶栏：头像 + 标题（24pt 粗体）。
    func rootHeader(_ title: String) -> some View {
        modifier(RootHeader(title: title) {
            RootTitleText(title: title)
        })
    }

    /// 一级页面的顶栏，标题位置放自定义的内容（文件页：点标题换聊天）。
    func rootHeader<Title: View>(_ title: String, @ViewBuilder titleView: @escaping () -> Title) -> some View {
        modifier(RootHeader(title: title, titleView: titleView))
    }
}

/// 顶栏的标题字：24pt 粗体（照 Luma），比系统大标题小，和头像放一行。
struct RootTitleText: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 24, weight: .bold))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 左上角自己的头像，点了切到“我”。
private struct MyAvatarButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.selectSection) private var selectSection

    private var name: String {
        app.pendingName ?? app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    var body: some View {
        Button {
            selectSection(.me)
        } label: {
            Avatar(name: name, image: app.profile.avatar, size: 36)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("我")
        .accessibilityHint("打开“我”")
    }
}
#endif

extension EnvironmentValues {
    /// 切到底栏的某一栏（左上角头像点了去“我”）。
    @Entry var selectSection: (AppSection) -> Void = { _ in }
}
