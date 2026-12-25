import BeamCore
import SwiftUI

@main
struct BeamApp: App {
    @State private var app = AppModel.launch()
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    #if os(macOS)
    @State private var lock = AppLock.shared
    #endif

    init() {
        #if DEBUG
        // UI 测试每次从欢迎页和默认外观开始。
        if UITestLaunch.isActive {
            UserDefaults.standard.removeObject(forKey: WelcomeView.seenKey)
            UserDefaults.standard.removeObject(forKey: AppAppearance.storageKey)
        }
        if UITestLaunch.isUnitTest { return }
        #endif
        // 没登录就要用到登录首屏的粒子，编译着色器先在后台做。
        if app.session == nil { DustKit.warmUp() }
    }

    private var resolvedColorScheme: ColorScheme? {
        #if DEBUG
        if let override = UITestLaunch.colorScheme { return override }
        #endif
        return appearance.colorScheme
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(app)
                #if os(iOS)
                .overlay { LaunchSplash(app: app) }
                #endif
                .preferredColorScheme(resolvedColorScheme)
                .onAppear { AppAppearance.apply(resolvedColorScheme) }
                .onChange(of: resolvedColorScheme) { _, scheme in
                    AppAppearance.apply(scheme)
                }
        }
        #if os(macOS)
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(after: .appSettings) {
                Button("锁定 Beam") {
                    MacAppLockController.shared.lockManually()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(app.session == nil || !lock.isEnabled || lock.isLocked)
            }
        }
        #endif
    }

    #if os(iOS)
    @UIApplicationDelegateAdaptor(QuickActionAppDelegate.self) private var quickActionDelegate
    #else
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var macDelegate
    #endif
}

/// 第一次打开先看欢迎页，没登录时走分步登录，登录后进主界面。钥匙串里有令牌就直接进主界面，
/// 启动和回到前台时在后台核对一次，服务器说失效才退回登录页。
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @AppStorage(WelcomeView.seenKey) private var hasSeenWelcome = false
    /// 这个窗口的标识：多窗口时 AppModel 按前台窗口数决定同步的开停。
    @State private var sceneID = UUID()
    @State private var lock = AppLock.shared
    /// 启动第一屏是不是直接落在登录页：是的话登录页从开屏正中的标志直接接续动画；
    /// 只要先经过了欢迎页、主界面或钥匙串恢复页，之后再进登录页都不走开屏位移。
    @State private var canHandOffFromLaunch = true
    /// 刚看完欢迎页：登录页在它底下就位，粒子从写好的那个字散开。进过别的页面就作废。
    @State private var welcomeWord: Path?
    #if os(iOS)
    /// 刚启动或刚从后台回来：开着应用锁就自动弹一次 Face ID。验证弹窗本身也会让窗口
    /// 变成非活跃再回来，只认从后台回来的那次，取消了就等用户点“解锁”，不反复弹。
    @State private var shouldPromptUnlock = true
    #endif

    /// 盖不盖锁屏。iPhone 上只要不在前台（多任务界面、控制中心）就盖住，多任务界面的截图里看不到聊天。
    private var showsLock: Bool {
        guard app.session != nil, lock.isEnabled else { return false }
        #if os(iOS)
        return lock.isLocked || scenePhase != .active
        #else
        return lock.isLocked
        #endif
    }

    /// 锁着时不弹新的面板。
    private var sheetsBlockedByLock: Bool {
        #if os(macOS)
        return showsLock
        #else
        return false
        #endif
    }

    /// 登录首屏的粒子从哪儿来：刚看完欢迎页是那个字，启动直接进登录页是开屏的标志，其余没有。
    private var signInArrival: DustArrival? {
        if let welcomeWord { return reduceMotion ? nil : .word(welcomeWord) }
        #if os(iOS)
        #if DEBUG
        if UITestLaunch.isActive { return nil }
        #endif
        return canHandOffFromLaunch ? .mark(SignInView.splashMarkSize) : nil
        #else
        return nil
        #endif
    }

    private func endLaunchHandOff() {
        canHandOffFromLaunch = false
        welcomeWord = nil
    }

    var body: some View {
        ZStack {
            if app.restoreProblem == .keychainUnreadable {
                CredentialsUnavailableView()
                    .transition(.opacity)
                    .onAppear { endLaunchHandOff() }
            } else if app.session != nil, app.accountLocked {
                AccountLockedView()
                    .transition(.opacity)
                    .onAppear { endLaunchHandOff() }
            } else if app.session != nil {
                // 重新输入密码后换了聊天服务：整个主界面重建，旧会话页不再拿着旧连接。
                MainView()
                    .id(app.sessionGeneration)
                    .transition(.opacity)
                    .onAppear { endLaunchHandOff() }
            } else if !hasSeenWelcome {
                // 看完或跳过：欢迎页盖在已经就位的登录页上淡掉，玻璃字化开时底下同一个位置就是粒子。
                WelcomeView { word in
                    welcomeWord = word
                    hasSeenWelcome = true
                }
                .transition(.opacity)
                .zIndex(2)
                .onAppear { canHandOffFromLaunch = false }
            } else {
                // 登录成功：键盘当场收起，整页有确定终点地放大一点淡出（不拖弹簧长尾），露出下面的主界面。
                SignInView(arrival: signInArrival)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: welcomeWord == nil ? .opacity : .identity,
                        removal: .opacity.combined(with: .scale(scale: 1.04))))
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.25 : 0.6), value: hasSeenWelcome)
        .animation(Motion.launch(reduceMotion), value: app.session)
        .animation(Motion.standard(reduceMotion), value: app.restoreProblem)
        .animation(Motion.standard(reduceMotion), value: app.accountLocked)
        #if os(macOS)
        // Mac 锁着时隐藏底层内容但不销毁视图（保住聊天位置和已打开的 Sheet），同时断掉交互和读屏。
        .opacity(showsLock ? 0 : 1)
        .allowsHitTesting(!showsLock)
        .accessibilityHidden(showsLock)
        #endif
        .task { await app.validateSession() }
        // 看欢迎页的时候就先问好，进登录页时按钮已经在了。
        .task { if app.session == nil { await app.refreshAppleOffer() } }
        // 系统相机扫好友二维码（https://beam.awe0.com/u/<账户 ID>）：未登录或锁着时先暂存，进主界面解锁后弹确认。
        .onOpenURL { IncomingContactLinks.shared.handle($0) }
        #if os(macOS)
        .onAppear {
            MacAppLifecycle.shared.attach(app: app) { openWindow(id: "main") }
        }
        #endif
        // initial: 窗口出现时已经在前台也要登记，不然它退到后台时不会停同步。
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                SensitiveMedia.shared.refreshPolicy()
                Task { await app.sceneBecameActive(sceneID) }
                // 钥匙串暂时读不出来（开机后还没解锁过）时 session 也是空的：那不是退出登录，别把锁放掉，
                // 不然等钥匙串能读、会话回来时就没锁了（第二轮审查）。
                #if os(iOS)
                if app.session == nil {
                    if app.restoreProblem != .keychainUnreadable { lock.release() }
                } else if shouldPromptUnlock, lock.isLocked {
                    Task { await lock.unlock() }
                }
                shouldPromptUnlock = false
                #else
                if app.session == nil, app.restoreProblem != .keychainUnreadable {
                    lock.release()
                }
                #endif
            case .background:
                SensitiveMedia.shared.hideAllRevealed()
                #if os(iOS)
                shouldPromptUnlock = true
                if app.markSceneInactive(sceneID) {
                    if app.session != nil { lock.lock() }
                    Task { await app.pauseChat() }
                }
                #else
                // Mac 最小化、隐藏或切走不停同步，留着收本地通知（docs/M4.md 第 7 步）。
                app.markSceneInactive(sceneID)
                #endif
            default:
                break
            }
        }
        .onDisappear {
            #if os(iOS)
            if app.markSceneInactive(sceneID) {
                Task { await app.pauseChat() }
            }
            #else
            // Mac 关掉最后一个窗口后进程留在 Dock 继续同步，不在这里停。
            app.markSceneInactive(sceneID)
            #endif
        }
        // 退出登录后不锁；重新登录也不会马上被锁住。
        .onChange(of: app.session == nil) { _, signedOut in
            if signedOut, app.restoreProblem != .keychainUnreadable { lock.release() }
        }
        // 上锁时重新盖上之前点开的敏感图片、视频。
        .onChange(of: lock.isLocked) { _, locked in
            if locked { SensitiveMedia.shared.hideAllRevealed() }
        }
        #if os(iOS)
        .background { AppLockWindow(isShown: showsLock, lock: lock) }
        #else
        .background { MacAppLockWindowProbe(isSignedIn: app.session != nil, isLocked: showsLock) }
        .overlay { if showsLock { AppLockScreen(lock: lock).transition(.opacity) } }
        // 上锁不带动画，一下盖住（淡出的那几帧里聊天还看得见）；解锁才淡入。
        .animation(showsLock ? nil : Motion.standard(reduceMotion), value: showsLock)
        #endif
        // 软退出：盖一层“输入密码继续”，关不掉，只能输密码或退出这个账号。
        // Mac 锁着时先收起，解锁后再弹（iPhone 上锁屏窗口盖得住面板）。
        .sheet(isPresented: Binding(get: { app.needsPassword && app.session != nil && !sheetsBlockedByLock }, set: { _ in })) {
            ReauthenticateSheet()
                .interactiveDismissDisabled()
        }
    }
}
