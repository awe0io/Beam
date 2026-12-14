import SwiftUI

/// 第一次打开、还没登录时的欢迎页，照 Apple 系统 App 首次打开的样子（股票、天气）：
/// 大标题、三行功能、底部一句说明和“继续”。看过一次就不再出现（`hasSeenWelcome`），
/// 退出登录后直接进登录页。
///
/// 动画只表达出场、不循环：标题从下方 16pt 淡入上移，三行依次错开 80ms，按钮最后淡入；
/// 减弱动态效果时只淡入，不位移。
struct WelcomeView: View {
    static let seenKey = "hasSeenWelcome"

    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var continued = 0

    private struct Feature: Identifiable {
        let systemImage: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private let features = [
        Feature(systemImage: "lock.shield", title: "端到端加密", detail: "消息和文件只有你和对方能看到，服务器也看不到。"),
        Feature(systemImage: "photo.on.rectangle.angled", title: "原画质互传", detail: "照片、视频、文件原样传送，一个像素都不压缩。"),
        Feature(systemImage: "laptopcomputer.and.iphone", title: "手机电脑互通", detail: "聊天列表顶上就是“我的设备”，自己的手机和电脑之间随手互传。"),
    ]

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // 标题放在可用空间的上三分之一处。
                    Color.clear.frame(height: max(16, proxy.size.height * 0.12))
                    title
                        .entrance(appeared, delay: 0, reduceMotion: reduceMotion)
                    Color.clear.frame(height: 44)
                    VStack(alignment: .leading, spacing: 28) {
                        ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                            row(feature)
                                .entrance(appeared, delay: 0.12 + 0.08 * Double(index), reduceMotion: reduceMotion)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.beamBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            footer
                .padding(.horizontal, 28)
                .padding(.bottom, 8)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .opacity(appeared ? 1 : 0)
                .animation(Motion.standard(reduceMotion).delay(0.45), value: appeared)
        }
        .sensoryFeedback(.selection, trigger: continued)
        .onAppear { appeared = true }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("欢迎使用")
            Text("Beam")
                .foregroundStyle(Color.accentColor)
        }
        .font(.system(size: 34, weight: .bold))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: feature.systemImage)
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                    .font(.system(size: 17, weight: .semibold))
                Text(feature.detail)
                    .font(.system(size: 15))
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
                    .font(.system(size: 13))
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
                OnboardingButtonLabel(title: "继续")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("welcome-continue")
        }
    }
}

private extension View {
    /// 出场：从下方 16pt 淡入上移；减弱动态效果时只淡入。
    func entrance(_ appeared: Bool, delay: Double, reduceMotion: Bool) -> some View {
        opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 16)
            .animation(Motion.standard(reduceMotion).delay(delay), value: appeared)
    }
}
