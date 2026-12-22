#if os(iOS)
import SwiftUI

/// 开屏的接续：系统开屏（Info.plist 的 `UILaunchScreen`：`LaunchBackground` 底色 + 正中的 `LaunchLogo`）
/// 一撤掉，这里先画一模一样的一帧，再让气泡朝你放大一点、整层淡出，露出下面已经画好的界面。
///
/// 启动直接进登录首屏（没登录、且已经看过欢迎页）时，这一层当场让位给 `SignInView`：
/// 登录页里的同一颗标志在屏幕正中接手，点亮光束后直接滑入首屏上方，不再先淡没再重新出现。
struct LaunchSplash: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(WelcomeView.seenKey) private var hasSeenWelcome = false
    @State private var isShown = true
    @State private var progress: CGFloat = 0
    /// 开屏那一刻的系统外观（窗口上 App 自己设的外观不影响 scene 的特征）。
    @State private var systemScheme: ColorScheme? = LaunchSplash.currentSystemScheme
    /// 只按启动第一帧定一次，后面登录成功或退出登录都不再变。
    @State private var handsOffToSignIn: Bool?

    private var shouldHandOffToSignIn: Bool {
        if let handsOffToSignIn { return handsOffToSignIn }
        #if DEBUG
        if UITestLaunch.isActive { return false }
        #endif
        return app.session == nil && hasSeenWelcome && app.restoreProblem == nil
    }

    var body: some View {
        Group {
            if isShown && !shouldHandOffToSignIn {
                ZStack {
                    Color("LaunchBackground")
                    Image("LaunchLogo")
                        .scaleEffect(reduceMotion ? 1 : 1 + 0.12 * progress)
                }
                .ignoresSafeArea()
                .opacity(1 - progress)
                .environment(\.colorScheme, systemScheme ?? colorScheme)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task {
                    #if DEBUG
                    if UITestLaunch.isActive {
                        isShown = false
                        return
                    }
                    #endif
                    // 和系统开屏一样的这一帧停一会儿，再开始动画。
                    try? await Task.sleep(for: .milliseconds(500))
                    withAnimation(Motion.launch(reduceMotion)) {
                        progress = 1
                    } completion: {
                        isShown = false
                    }
                }
            }
        }
        .onAppear {
            if handsOffToSignIn == nil {
                let handOff = shouldHandOffToSignIn
                handsOffToSignIn = handOff
                if handOff { isShown = false }
            }
        }
    }

    private static var currentSystemScheme: ColorScheme? {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        return switch scene?.traitCollection.userInterfaceStyle {
        case .dark: .dark
        case .light: .light
        default: nil
        }
    }
}
#endif
