#if os(iOS)
import SwiftUI

/// 开屏的接续：系统开屏（Info.plist 的 `UILaunchScreen`：`LaunchBackground` 底色 + 正中的 `LaunchLogo`）
/// 一撤掉，这里先画一模一样的一帧，再让气泡朝你放大一点、整层淡出，露出下面已经画好的界面。
/// 气泡先停 0.5 秒再走：原来只等一帧（约 0.1 秒）就淡出，开屏看着只闪了一下（用户 2026-12-18 录屏）。
/// 下面的界面同时在画，停的这会儿正好让聊天列表载好。
///
/// 系统开屏只跟随系统外观，App 里选了浅色 / 深色也不管，所以这层也按系统外观画，接得上不闪。
///
/// 接下来是欢迎页时，气泡放大到欢迎页那颗标志一样大再淡出，两颗正好叠上（`WelcomeMark.side`）。
///
/// 启动直接进登录首屏（没登录、且已经看过欢迎页）时，这一层当场让位给 `SignInView`：
/// 登录页里的同一颗标志在屏幕正中接手，点亮光束后直接滑入首屏上方，不再先淡没再重新出现。
struct LaunchSplash: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isShown: Bool
    @State private var progress: CGFloat = 0
    private let leadsToWelcome: Bool
    /// 开屏那一刻的系统外观（窗口上 App 自己设的外观不影响 scene 的特征）。
    @State private var systemScheme: ColorScheme? = LaunchSplash.currentSystemScheme

    /// 这一层盖在 `RootView` 外面，环境里没有 `AppModel`，由外面传进来。
    /// 要不要让位只在创建时定一次，后面登录成功或退出登录都不再变。
    init(app: AppModel) {
        let isSignedOut = app.session == nil && app.restoreProblem == nil
        let hasSeenWelcome = UserDefaults.standard.bool(forKey: WelcomeView.seenKey)
        let handsOffToSignIn = isSignedOut && hasSeenWelcome
        leadsToWelcome = isSignedOut && !hasSeenWelcome
        var isShown = !handsOffToSignIn
        #if DEBUG
        if UITestLaunch.isActive { isShown = false }
        #endif
        _isShown = State(initialValue: isShown)
    }

    var body: some View {
        if isShown {
            GeometryReader { proxy in
                let growth = leadsToWelcome ? WelcomeMark.side(in: proxy.size) / SignInView.splashMarkSize - 1 : 0.12
                ZStack {
                    Color("LaunchBackground")
                    Image("LaunchLogo")
                        .scaleEffect(reduceMotion ? 1 : 1 + growth * progress)
                }
            }
            .ignoresSafeArea()
            .opacity(1 - progress)
            .environment(\.colorScheme, systemScheme ?? colorScheme)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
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
