#if os(iOS)
import SwiftUI

/// 开屏的接续：系统开屏（Info.plist 的 `UILaunchScreen`：`LaunchBackground` 底色 + 正中的 `LaunchLogo`）
/// 一撤掉，这里先画一模一样的一帧，再让气泡朝你放大一点、整层淡出，露出下面已经画好的界面。
/// 气泡先停 0.5 秒再走：原来只等一帧（约 0.1 秒）就淡出，开屏看着只闪了一下（用户 2026-12-18 录屏）。
/// 下面的界面同时在画，停的这会儿正好让聊天列表载好。
///
/// 系统开屏只跟随系统外观，App 里选了浅色 / 深色也不管，所以这层也按系统外观画，接得上不闪。
struct LaunchSplash: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isShown = true
    @State private var progress: CGFloat = 0
    /// 开屏那一刻的系统外观（窗口上 App 自己设的外观不影响 scene 的特征）。
    @State private var systemScheme: ColorScheme? = LaunchSplash.currentSystemScheme

    var body: some View {
        if isShown {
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
