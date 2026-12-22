import SwiftUI

/// 第一次打开、还没登录时的欢迎页，照 Apple 系统 App 首次打开的样子（股票、天气）：
/// 大标题、三行功能、底部一句说明和“继续”。看过一次就不再出现（`hasSeenWelcome`），
/// 退出登录后直接进登录页。
///
/// 动画只表达出场、不循环，节奏和版式照 welcome-login 规范（取自 WelcomeKit / UIOnboarding）：
/// 停 0.12 秒 → 标题淡入上移 14pt → 三行间隔 0.1 秒依次上移 18pt → 按钮上移 16pt、从 94% 放大。
/// 出场完之前按钮不能点（没看清就跳过）。减弱动态效果时同样的顺序只淡入。
struct WelcomeView: View {
    static let seenKey = "hasSeenWelcome"

    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTitleVisible = false
    @State private var visibleFeatureCount = 0
    @State private var isActionVisible = false
    @State private var continued = 0

    private struct Feature: Identifiable {
        let systemImage: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private let features = [
        Feature(systemImage: "lock.shield", title: String(localized: "端到端加密"), detail: String(localized: "消息和文件只有你和对方能看到，服务器也看不到。")),
        Feature(systemImage: "photo.on.rectangle.angled", title: String(localized: "原画质互传"), detail: String(localized: "照片、视频、文件原样传送，一个像素都不压缩。")),
        Feature(systemImage: "laptopcomputer.and.iphone", title: String(localized: "手机电脑互通"), detail: String(localized: "聊天列表顶上就是“我的设备”，自己的手机和电脑之间随手互传。")),
    ]

    var body: some View {
        GeometryReader { proxy in
            // 宽于 500（iPad、Mac）：内容最宽 520，顶部 64、左右 44；手机顶部 72、左右 42。
            let isWide = proxy.size.width > 500
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    title
                        .reveal(isTitleVisible, rise: 14, reduceMotion: reduceMotion,
                                animation: .easeOut(duration: 0.34))
                    Color.clear.frame(height: 28)
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                            row(feature)
                                .reveal(index < visibleFeatureCount, rise: 18, reduceMotion: reduceMotion,
                                        animation: .spring(response: 0.58, dampingFraction: 0.86))
                        }
                    }
                }
                .padding(.top, isWide ? 64 : 72)
                .padding(.horizontal, isWide ? 44 : 42)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                footer
                    .padding(.horizontal, isWide ? 44 : 42)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .reveal(isActionVisible, rise: 16, scale: 0.94, reduceMotion: reduceMotion,
                            animation: .spring(response: 0.56, dampingFraction: 0.84))
            }
        }
        // 开屏、欢迎页、登录页同一个底色，中间不跳。
        .background(Color.beamChatBackground.ignoresSafeArea())
        .sensoryFeedback(.impact(weight: .medium), trigger: isTitleVisible) { _, visible in visible }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: visibleFeatureCount) { old, new in new > old }
        .sensoryFeedback(.success, trigger: isActionVisible) { _, visible in visible }
        .sensoryFeedback(.selection, trigger: continued)
        .task { await playEntrance() }
    }

    /// 按顺序推进出场的几个状态；离开页面时任务取消，停在哪就是哪。
    private func playEntrance() async {
        guard !isActionVisible else { return }
        try? await Task.sleep(for: .seconds(0.12))
        isTitleVisible = true
        try? await Task.sleep(for: .seconds(0.34))
        for count in 1...features.count {
            guard !Task.isCancelled else { return }
            visibleFeatureCount = count
            try? await Task.sleep(for: .seconds(0.10))
        }
        try? await Task.sleep(for: .seconds(0.10))
        guard !Task.isCancelled else { return }
        isActionVisible = true
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("欢迎使用")
            Text("Beam")
                .foregroundStyle(Color.accentColor)
        }
        .font(.largeTitle.bold())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: feature.systemImage)
                .font(.title)
                .foregroundStyle(Color.accentColor)
                .frame(width: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                    .font(.headline)
                Text(feature.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("服务器只存加密后的内容，看不到你发了什么。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                LegalLinksText()
            }
            // 引导流程里唯一的提交按钮：居中的玻璃胶囊，不整宽（硬规则 19）。
            Button {
                continued += 1
                onContinue()
            } label: {
                OnboardingButtonLabel(title: String(localized: "继续"))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            // 出场完之前不能点，没看清就跳过（UIOnboarding 的做法）。
            .disabled(!isActionVisible)
            .accessibilityIdentifier("welcome-continue")
        }
    }
}

private extension View {
    /// 出场：从下方淡入上移（可带一点放大）；减弱动态效果时只淡入，不位移、不缩放。
    func reveal(_ visible: Bool, rise: CGFloat, scale: CGFloat = 1, reduceMotion: Bool, animation: Animation) -> some View {
        opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : rise)
            .scaleEffect(visible || reduceMotion ? 1 : scale)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : animation, value: visible)
    }
}
