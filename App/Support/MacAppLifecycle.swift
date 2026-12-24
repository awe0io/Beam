#if os(macOS)
import AppKit
import Observation
import SwiftUI
import UserNotifications

/// Mac 应用代理（docs/M4.md 第 7 步）：
/// - 安装本地通知代理（点击横幅时解锁并跳到对应会话）。
/// - 关掉最后一个窗口后留在 Dock 里继续同步，不退出 App，确保后台能继续收本地通知。
/// - 点击 Dock 图标或通知时恢复最小化窗口，所有窗口都关了就重新打开主窗口。
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 主窗口只要一个，不给“新建标签页”。
        NSWindow.allowsAutomaticWindowTabbing = false
        if PushNotifications.isSupported {
            UNUserNotificationCenter.current().delegate = PushNotifications.shared
            Task { await PushNotifications.shared.refreshAuthorization() }
        }
        MacAppLifecycle.shared.installObserversIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        return !MacAppLifecycle.shared.restoreOrOpenWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MacAppLifecycle.shared.handleWillTerminate()
    }
}

/// Mac 同步与前台活跃状态控制器：
/// - 跟踪 App 是否真正处在前台（`NSApp.isActive`）：macOS 上 `scenePhase` 切到别的 App 时常仍为 `.active`，
///   会话页用它区分“真的在看这个会话”和“窗口只是挂在别的 App 后面”，避免后台漏弹通知或误发已读回执。
/// - 监听系统休眠 / 唤醒：休眠时停同步，唤醒时恢复同步与令牌核对；窗口最小化、隐藏、全部关闭均不停同步。
@MainActor @Observable
final class MacAppLifecycle {
    static let shared = MacAppLifecycle()

    /// Beam 现在是不是用户最前面的活跃应用（切走或 ⌘H 隐藏为 false）。
    private(set) var isAppActive: Bool = NSApplication.shared.isActive

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var openMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    private init() {}

    func attach(app: AppModel, openMainWindow: @escaping @MainActor () -> Void) {
        self.app = app
        self.openMainWindow = openMainWindow
        isAppActive = NSApplication.shared.isActive && !NSApplication.shared.isHidden
        installObserversIfNeeded()
    }

    func installObserversIfNeeded() {
        guard !isObserving else { return }
        isObserving = true

        let appCenter = NotificationCenter.default
        appObservers = [
            appCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLifecycle.shared.handleDidBecomeActive() }
            },
            appCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLifecycle.shared.isAppActive = false }
            },
            appCenter.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLifecycle.shared.isAppActive = false }
            },
            appCenter.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    MacAppLifecycle.shared.isAppActive = NSApplication.shared.isActive && !NSApplication.shared.isHidden
                }
            },
        ]

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLifecycle.shared.handleWillSleep() }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLifecycle.shared.handleDidWake() }
            },
        ]
    }

    /// 点击通知时把 Beam 带到前台：有可见窗口置顶，全最小化就恢复，窗口都关了就新开主窗口。
    func revealWindowForNotification() {
        NSApplication.shared.unhide(nil)
        NSApplication.shared.activate()
        restoreOrOpenWindow()
    }

    @discardableResult
    func restoreOrOpenWindow() -> Bool {
        let windows = MacAppLockController.shared.liveBusinessWindows()
        if let visible = windows.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            visible.makeKeyAndOrderFront(nil)
            return true
        } else if let minimized = windows.first(where: { $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
            return true
        } else if let any = windows.first {
            any.makeKeyAndOrderFront(nil)
            return true
        } else if let openMainWindow {
            openMainWindow()
            return true
        }
        return false
    }

    func handleWillTerminate() {
        app?.macWillTerminate()
    }

    private func handleDidBecomeActive() {
        isAppActive = !NSApplication.shared.isHidden
        guard let app else { return }
        Task { await app.macDidBecomeActive() }
    }

    private func handleWillSleep() {
        guard let app else { return }
        Task { await app.macWillSleep() }
    }

    private func handleDidWake() {
        guard let app else { return }
        Task { await app.macDidWake() }
    }
}

/// 挂在 Mac 会话页里的零尺寸探针：跟踪所在窗口是不是未最小化且可见。
struct MacWindowVisibilityProbe: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isVisible: $isVisible) }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        let coordinator = context.coordinator
        view.onWindowChange = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        context.coordinator.isVisible = $isVisible
        context.coordinator.attach(to: view.window)
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor final class Coordinator {
        var isVisible: Binding<Bool>
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(isVisible: Binding<Bool>) {
            self.isVisible = isVisible
        }

        func attach(to window: NSWindow?) {
            if observedWindow === window {
                update(from: window)
                return
            }
            detach()
            observedWindow = window
            guard let window else {
                setVisible(false)
                return
            }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.setVisible(false) }
                },
                center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update(from: self?.observedWindow) }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.setVisible(false) }
                },
            ]
            update(from: window)
        }

        func detach() {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
            observers = []
            observedWindow = nil
        }

        private func update(from window: NSWindow?) {
            guard let window else {
                setVisible(false)
                return
            }
            setVisible(window.isVisible && !window.isMiniaturized)
        }

        private func setVisible(_ value: Bool) {
            guard isVisible.wrappedValue != value else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isVisible.wrappedValue != value else { return }
                self.isVisible.wrappedValue = value
            }
        }
    }
}
#endif
