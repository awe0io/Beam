import BeamCore
import SwiftUI

@main
struct BeamApp: App {
    @State private var app = AppModel.launch()
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system

    init() {
        #if DEBUG
        // UI 测试每次从欢迎页和默认外观开始。
        if UITestLaunch.isActive {
            UserDefaults.standard.removeObject(forKey: WelcomeView.seenKey)
            UserDefaults.standard.removeObject(forKey: AppAppearance.storageKey)
        }
        #endif
    }

    private var resolvedColorScheme: ColorScheme? {
        #if DEBUG
        if let override = UITestLaunch.colorScheme { return override }
        #endif
        return appearance.colorScheme
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(resolvedColorScheme)
                .onAppear { AppAppearance.apply(resolvedColorScheme) }
                .onChange(of: resolvedColorScheme) { _, scheme in
                    AppAppearance.apply(scheme)
                }
        }
        #if os(macOS)
        .defaultSize(width: 960, height: 640)
        #endif
    }

    #if os(iOS)
    @UIApplicationDelegateAdaptor(QuickActionAppDelegate.self) private var quickActionDelegate
    #endif
}

/// 第一次打开先看欢迎页，没登录时走分步登录，登录后进主界面。钥匙串里有令牌就直接进主界面，
/// 启动和回到前台时在后台核对一次，服务器说失效才退回登录页。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WelcomeView.seenKey) private var hasSeenWelcome = false
    /// 这个窗口的标识：多窗口时 AppModel 按前台窗口数决定同步的开停。
    @State private var sceneID = UUID()
    @State private var lock = AppLock.shared
    /// 刚启动或刚从后台回来：开着应用锁就自动弹一次 Face ID。验证弹窗本身也会让窗口
    /// 变成非活跃再回来，只认从后台回来的那次，取消了就等用户点“解锁”，不反复弹。
    @State private var shouldPromptUnlock = true

    /// 盖不盖锁屏。iPhone 上只要不在前台（多任务界面、控制中心）就盖住，多任务界面的截图里看不到聊天。
    private var showsLock: Bool {
        guard app.session != nil, lock.isEnabled else { return false }
        #if os(iOS)
        return lock.isLocked || scenePhase != .active
        #else
        return lock.isLocked
        #endif
    }

    var body: some View {
        ZStack {
            if app.restoreProblem == .keychainUnreadable {
                CredentialsUnavailableView()
                    .transition(.opacity)
            } else if app.session != nil, app.accountLocked {
                AccountLockedView()
                    .transition(.opacity)
            } else if app.session != nil {
                // 重新输入密码后换了聊天服务：整个主界面重建，旧会话页不再拿着旧连接。
                MainView()
                    .id(app.sessionGeneration)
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
        .animation(Motion.standard(reduceMotion), value: app.restoreProblem)
        .animation(Motion.standard(reduceMotion), value: app.accountLocked)
        .animation(Motion.standard(reduceMotion), value: hasSeenWelcome)
        .task { await app.validateSession() }
        // initial: 窗口出现时已经在前台也要登记，不然它退到后台时不会停同步。
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                Task { await app.sceneBecameActive(sceneID) }
                // 钥匙串暂时读不出来（session 也是 nil）不算没登录：读出来后直接进主界面，得还锁着（第二轮审查）。
                if app.session == nil, app.restoreProblem != .keychainUnreadable {
                    lock.release()
                } else if shouldPromptUnlock, lock.isLocked {
                    Task { await lock.unlock() }
                }
                shouldPromptUnlock = false
            case .background:
                shouldPromptUnlock = true
                if app.markSceneInactive(sceneID) {
                    if app.session != nil { lock.lock() }
                    Task { await app.pauseChat() }
                }
            default:
                break
            }
        }
        .onDisappear {
            if app.markSceneInactive(sceneID) {
                Task { await app.pauseChat() }
            }
        }
        // 退出登录后不锁；重新登录也不会马上被锁住。
        .onChange(of: app.session == nil) { _, signedOut in
            if signedOut, app.restoreProblem != .keychainUnreadable { lock.release() }
        }
        #if os(iOS)
        .background { AppLockWindow(isShown: showsLock, lock: lock) }
        #else
        .overlay { if showsLock { AppLockScreen(lock: lock).transition(.opacity) } }
        .animation(Motion.standard(reduceMotion), value: showsLock)
        #endif
        // 软退出：盖一层“输入密码继续”，关不掉，只能输密码或退出这个账号。
        .sheet(isPresented: Binding(get: { app.needsPassword && app.session != nil }, set: { _ in })) {
            ReauthenticateSheet()
                .interactiveDismissDisabled()
        }
    }
}
