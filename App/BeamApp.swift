import BeamCore
import SwiftUI

@main
struct BeamApp: App {
    @State private var app = AppModel.launch()

    init() {
        #if DEBUG
        // UI 测试每次从欢迎页开始。
        if UITestLaunch.isActive { UserDefaults.standard.removeObject(forKey: WelcomeView.seenKey) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                #if DEBUG
                .preferredColorScheme(UITestLaunch.colorScheme)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 960, height: 640)
        #endif
    }
}

/// 第一次打开先看欢迎页，没登录时走分步登录，登录后进主界面。钥匙串里有令牌就直接进主界面，
/// 启动和回到前台时在后台核对一次，服务器说失效才退回登录页。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WelcomeView.seenKey) private var hasSeenWelcome = false

    var body: some View {
        ZStack {
            if app.session != nil {
                MainView()
                    .transition(.opacity)
            } else if !hasSeenWelcome {
                // 点“继续”：欢迎页淡出，登录第一步淡入接上，不推入导航。
                WelcomeView { hasSeenWelcome = true }
                    .transition(.opacity)
            } else {
                SignInView()
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard(reduceMotion), value: app.session)
        .animation(Motion.standard(reduceMotion), value: hasSeenWelcome)
        .task { await app.validateSession() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task {
                    await app.validateSession()
                    await app.startChat()
                }
            case .background:
                Task { await app.pauseChat() }
            default:
                break
            }
        }
    }
}
