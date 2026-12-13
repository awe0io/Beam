import BeamCore
import SwiftUI

@main
struct BeamApp: App {
    @State private var app = AppModel.launch()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                #if DEBUG
                .preferredColorScheme(UITestLaunch.colorScheme)
                #if os(iOS)
                .task {
                    // 等窗口建好再放慢。
                    await Task.yield()
                    UITestLaunch.applyAnimationSpeed()
                }
                #endif
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 960, height: 640)
        #endif
    }
}

/// 没登录时走分步登录，登录后进主界面。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if app.session != nil {
                MainView()
                    .transition(.opacity)
            } else {
                SignInView()
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard(reduceMotion), value: app.session)
    }
}
