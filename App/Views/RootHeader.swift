import SwiftUI

#if os(iOS)
/// 一级页面（聊天、文件）的顶栏，照 Luma（用户 2026-12-18“完全复刻”）：左上页面标题（24pt 粗体），
/// 右上的按钮由各页自己放进 `.topBarTrailing`（系统把相邻的几颗合成一颗玻璃胶囊）。
/// 不放自己的头像（用户 2026-12-18：每页都有个头像多余，“我”在底栏里）。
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
                    // 工具栏给左上这一项的宽度会比内容窄，“聊天”被截成“…”、“文件”整个没了
                    // （用户 2026-12-22 录屏）：按内容要多宽就占多宽，太长才截。
                    IdealWidth(limit: 220) { titleView() }
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }
}

extension View {
    /// 一级页面的顶栏：左上标题（24pt 粗体）。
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

/// 顶栏的标题字：24pt 粗体（照 Luma），比系统大标题小。
struct RootTitleText: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 24, weight: .bold))
            .lineLimit(1)
            // 标题不参与压缩：文件页聊天名字太长时截名字，不截“文件”。
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

/// 不管外面给多宽，都按内容自己的宽度排，最多 `limit`（右边要留给按钮）。
private struct IdealWidth: Layout {
    let limit: CGFloat

    private func size(_ subviews: Subviews) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        guard ideal.width > limit else { return ideal }
        return content.sizeThatFits(ProposedViewSize(width: limit, height: nil))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size(subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(size(subviews)))
    }
}

#endif

