#if os(macOS)
import AppKit
import BeamCore
import Observation
import Quartz
import SwiftUI

/// Mac 应用锁的窗口级遮罩与生命周期控制器。锁没锁只看 `AppLock.shared`（进程里唯一的状态），这里只管
/// 窗口登记、系统事件和把锁屏画到每个窗口里：
/// - 业务主窗口：`RootView` 自己盖锁屏（SwiftUI overlay），这里隐藏工具栏、收起输入焦点。
/// - 挂在主窗口上的 Sheet（恢复密码、重认证、验证邀请……，包括 Sheet 上再弹的 Sheet）：在 Sheet 自己的内容区里
///   原地盖一层锁屏（隐藏原来的子视图，铺不透明的 `AppLockScreen`，带解锁按钮）。AppKit 挂着 Sheet 时父窗口不收点击，
///   最上面那个 Sheet 的按钮就是能点的那个；全屏、换桌面、拖窗口都由 AppKit 自己管
///   （第二轮审查：以前另开一个盖在上面的锁屏窗，会被带到别的桌面、`sheets.last` 也不一定是最上面那个）。
/// - 锁着时关掉快速查看的面板。
/// - 锁定触发：冷启动、菜单栏手动锁定（⌘L）、隐藏（⌘H）、全部窗口最小化、系统锁屏、
///   系统休眠 / 合盖、快速用户切换、以及切走后超时自动锁定（由 `BeamCore.MacLockSchedule` 判定）。
@MainActor @Observable
final class MacAppLockController {
    static let shared = MacAppLockController()

    @ObservationIgnored private var isSessionActive = false
    @ObservationIgnored private var isLocked = false
    /// 从冷启动、隐藏、最小化、系统锁屏、休眠或切走超时回来时自动弹一次 Touch ID / 密码；
    /// 主动按 ⌘L 手动锁完后留在当前界面不立刻弹，切走再回来才自动弹。
    @ObservationIgnored private var shouldPromptUnlock = true
    @ObservationIgnored private var schedule = MacLockSchedule()
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingSystem = false

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    private struct ShieldedSheet {
        weak var sheet: NSWindow?
        weak var shieldView: NSView?
        let hiddenSubviews: [WeakView]
        let observers: [NSObjectProtocol]
    }

    private struct WeakView {
        weak var view: NSView?
    }

    @ObservationIgnored private var registeredWindows: [ObjectIdentifier: WeakWindow] = [:]
    @ObservationIgnored private var windowObservers: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    @ObservationIgnored private var savedToolbarVisibility: [ObjectIdentifier: Bool] = [:]
    @ObservationIgnored private var shieldedSheets: [ObjectIdentifier: ShieldedSheet] = [:]

    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []

    private init() {}

    /// `RootView` 里窗口探针同步登录态与锁定态，以及系统事件触发锁定时同步调用。
    func sync(signedIn: Bool, locked: Bool) {
        installSystemObserversIfNeeded()
        let wasLocked = isLocked
        isSessionActive = signedIn

        if !signedIn || !AppLock.shared.isEnabled {
            cancelPendingTimeout()
            isLocked = false
            shouldPromptUnlock = true
            if wasLocked || !shieldedSheets.isEmpty || !savedToolbarVisibility.isEmpty {
                removeAllLockPresentations(restoreKeyWindow: false)
            }
            return
        }

        isLocked = locked
        if locked {
            cancelPendingTimeout()
            reconcileLockedWindows(makeTopKey: !wasLocked && NSApplication.shared.isActive)
            if !wasLocked { closeQuickLook() }
            // 冷启动时 didBecomeActive 可能早于视图挂载：如果已在前台且需要提示，补弹一次解锁。
            if !wasLocked, shouldPromptUnlock, NSApplication.shared.isActive {
                Task { @MainActor in
                    MacAppLockController.shared.promptUnlockIfNeeded()
                }
            }
        } else if wasLocked || !shieldedSheets.isEmpty || !savedToolbarVisibility.isEmpty {
            schedule.noteUnlocked(at: Date())
            shouldPromptUnlock = false
            cancelPendingTimeout()
            removeAllLockPresentations(restoreKeyWindow: NSApplication.shared.isActive)
        }
    }

    /// 正向登记 `RootView` 所在的业务主窗口（不碰系统面板和 Sheet）。
    func register(_ window: NSWindow) {
        installSystemObserversIfNeeded()
        guard !(window is NSOpenPanel),
              !(window is NSSavePanel),
              window.sheetParent == nil else { return }

        let id = ObjectIdentifier(window)
        guard registeredWindows[id]?.window == nil else {
            if isLocked { reconcileLockedWindows(makeTopKey: false) }
            return
        }

        registeredWindows[id] = WeakWindow(window: window)
        installWindowObservers(for: window, id: id)

        if isLocked {
            reconcileLockedWindows(makeTopKey: NSApplication.shared.isActive)
        }
    }

    /// 菜单栏“锁定 Beam”（⌘L）：立即锁住所有窗口与 Sheet，停在锁屏界面不马上弹 Touch ID。
    func lockManually() {
        installSystemObserversIfNeeded()
        guard isSessionActive, AppLock.shared.isEnabled else { return }
        cancelPendingTimeout()
        shouldPromptUnlock = false
        AppLock.shared.lock()
        sync(signedIn: isSessionActive, locked: AppLock.shared.isLocked)
    }

    /// 用户在设置里改了自动锁定时间：清掉旧倒计时，按新选项生效。
    func timeoutChanged() {
        cancelPendingTimeout()
    }

    /// 任意入口解锁成功（包括点 Sheet 里的解锁按钮）时立刻还原窗口和 Sheet。
    func handleUnlocked() {
        sync(signedIn: isSessionActive, locked: false)
    }

    /// 返回当前仍存活的业务主窗口（不含系统面板、Sheet），供点通知或点 Dock 恢复窗口。
    func liveBusinessWindows() -> [NSWindow] {
        pruneDeadWindows()
        return registeredWindows.values.compactMap(\.window)
    }

    // MARK: - 系统与窗口生命周期触发

    private func installSystemObserversIfNeeded() {
        guard !isObservingSystem else { return }
        isObservingSystem = true

        let appCenter = NotificationCenter.default
        appObservers = [
            // will：在系统拍隐藏前的快照之前就盖上；did 再核一次。
            appCenter.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.lockFromSystemEvent() }
            },
            appCenter.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.lockFromSystemEvent() }
            },
            appCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.handleResignActive() }
            },
            appCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.handleBecomeActive() }
            },
        ]

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.lockFromSystemEvent() }
            },
            workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.lockFromSystemEvent() }
            },
        ]

        let distributedCenter = DistributedNotificationCenter.default()
        distributedObservers = [
            distributedCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.lockFromSystemEvent() }
            },
        ]
    }

    private func installWindowObservers(for window: NSWindow, id: ObjectIdentifier) {
        let center = NotificationCenter.default
        windowObservers[id] = sheetObservers(for: window) + [
            // will：在最小化动画拍快照之前就盖上（最后一个窗口才锁，见 handleWindowWillMiniaturize）。
            center.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.handleWindowWillMiniaturize(id) }
            },
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.handleWindowMiniaturized(id) }
            },
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.handleWindowDeminiaturized(id) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MacAppLockController.shared.unregister(id) }
            },
        ]
    }

    /// 窗口（主窗口或 Sheet）上开始、结束挂 Sheet，成为焦点：锁着时马上把新 Sheet 也盖上。
    /// `willBeginSheet` 时新 Sheet 可能还没进 `sheets`，同步做一次、下一帧再补一次。
    private func sheetObservers(for window: NSWindow) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        // 挂上、收起 Sheet：下一帧把焦点交给最上面那层。
        let reconcileSoon: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let controller = MacAppLockController.shared
                guard controller.isLocked else { return }
                controller.reconcileLockedWindows(makeTopKey: false)
                Task { @MainActor in
                    guard controller.isLocked else { return }
                    controller.reconcileLockedWindows(makeTopKey: NSApplication.shared.isActive)
                }
            }
        }
        // 成了焦点：只补盖，不再挪焦点（Codex 审查：挪焦点又触发成为焦点，多窗口时会来回转圈）。
        let reconcileShieldsOnly: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let controller = MacAppLockController.shared
                guard controller.isLocked else { return }
                controller.reconcileLockedWindows(makeTopKey: false)
            }
        }
        return [
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main, using: reconcileSoon),
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main, using: reconcileSoon),
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main, using: reconcileShieldsOnly),
        ]
    }

    private func unregister(_ id: ObjectIdentifier) {
        registeredWindows.removeValue(forKey: id)
        if let tokens = windowObservers.removeValue(forKey: id) {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }
        savedToolbarVisibility.removeValue(forKey: id)
        pruneDeadShieldedSheets()
    }

    /// 最后一个看得见的窗口要最小化了：先锁上（不弹认证，窗口还原时再弹）。
    private func handleWindowWillMiniaturize(_ id: ObjectIdentifier) {
        pruneDeadWindows()
        let others = registeredWindows.filter { $0.key != id }.values.compactMap(\.window)
        if others.allSatisfy({ $0.isMiniaturized || !$0.isVisible }) {
            lockFromSystemEvent()
        }
    }

    private func handleWindowMiniaturized(_ id: ObjectIdentifier) {
        pruneDeadWindows()
        let liveWindows = registeredWindows.values.compactMap(\.window)
        guard !liveWindows.isEmpty else { return }
        if liveWindows.allSatisfy({ $0.isMiniaturized || !$0.isVisible }) {
            lockFromSystemEvent()
        }
    }

    private func handleWindowDeminiaturized(_ id: ObjectIdentifier) {
        guard isLocked else { return }
        reconcileLockedWindows(makeTopKey: NSApplication.shared.isActive)
        promptUnlockIfNeeded()
    }

    private func lockFromSystemEvent() {
        guard isSessionActive, AppLock.shared.isEnabled else { return }
        cancelPendingTimeout()
        shouldPromptUnlock = true
        AppLock.shared.lock()
        sync(signedIn: isSessionActive, locked: AppLock.shared.isLocked)
    }

    private func handleResignActive() {
        guard isSessionActive, AppLock.shared.isEnabled else { return }
        // 已经锁着（比如刚手动按过 ⌘L）又切去了别的 App：下次切回来自动弹一次解锁。
        if AppLock.shared.isLocked {
            if !AppLock.shared.isAuthenticating { shouldPromptUnlock = true }
            return
        }
        let action = schedule.resignActive(
            at: Date(),
            isEnabled: AppLock.shared.isEnabled,
            isSignedIn: isSessionActive,
            isLocked: AppLock.shared.isLocked,
            isAuthenticating: AppLock.shared.isAuthenticating,
            hasSystemPanel: hasActiveSystemPanel,
            timeout: AppLock.shared.macTimeout
        )
        switch action {
        case .ignore:
            break
        case .lockNow:
            lockFromSystemEvent()
        case .schedule(let deadline):
            scheduleTimeout(until: deadline)
        }
    }

    private func handleBecomeActive() {
        timeoutTask?.cancel()
        timeoutTask = nil
        if schedule.becameActive(
            at: Date(),
            isEnabled: AppLock.shared.isEnabled,
            isSignedIn: isSessionActive,
            isLocked: AppLock.shared.isLocked
        ) {
            lockFromSystemEvent()
        }
        guard isSessionActive, AppLock.shared.isEnabled, AppLock.shared.isLocked else { return }
        reconcileLockedWindows(makeTopKey: true)
        promptUnlockIfNeeded()
    }

    /// 截止时间到了再问 `MacLockSchedule`：还在别的 App 就锁；文件选择器还开着就过一会儿再核。
    private func scheduleTimeout(until deadline: Date) {
        timeoutTask?.cancel()
        let delay = max(0, deadline.timeIntervalSinceNow)
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            let action = self.schedule.deadlineReached(
                at: Date(),
                isActive: NSApplication.shared.isActive,
                hasSystemPanel: self.hasActiveSystemPanel,
                isEnabled: AppLock.shared.isEnabled,
                isSignedIn: self.isSessionActive,
                isLocked: AppLock.shared.isLocked
            )
            switch action {
            case .ignore: break
            case .lockNow: self.lockFromSystemEvent()
            case .recheck(let next): self.scheduleTimeout(until: next)
            }
        }
    }

    private func cancelPendingTimeout() {
        timeoutTask?.cancel()
        timeoutTask = nil
        schedule.cancelPending()
    }

    /// 自动弹一次认证：只在 App 在前台、没隐藏、有看得见的业务窗口时（第二轮审查：最后一个窗口最小化时 App 还是活跃的，
    /// 以前会马上弹，把还原窗口时该弹的那次用掉）。
    private func promptUnlockIfNeeded() {
        guard shouldPromptUnlock, AppLock.shared.isLocked, !AppLock.shared.isAuthenticating,
              NSApplication.shared.isActive, !NSApplication.shared.isHidden,
              liveBusinessWindows().contains(where: { $0.isVisible && !$0.isMiniaturized })
        else { return }
        shouldPromptUnlock = false
        Task { @MainActor in
            await AppLock.shared.unlock()
            MacAppLockController.shared.sync(signedIn: MacAppLockController.shared.isSessionActive,
                                             locked: AppLock.shared.isLocked)
        }
    }

    /// 文件选择器开着、而且用户还在用它。沙盒里的选择器由系统另一个进程画，开着时 Beam 自己也不算前台；
    /// 最前面已经是别的 App 了，就说明用户是开着选择器切走的，照常锁（第二轮审查）。
    private var hasActiveSystemPanel: Bool {
        guard NSApplication.shared.windows.contains(where: { ($0 is NSOpenPanel || $0 is NSSavePanel) && $0.isVisible })
        else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication else { return true }
        return front.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || front.bundleIdentifier?.hasPrefix("com.apple.appkit.xpc.openAndSavePanelService") == true
    }

    // MARK: - 窗口与 Sheet 遮罩管理

    private func reconcileLockedWindows(makeTopKey: Bool) {
        pruneDeadWindows()
        var activeSheetIDs = Set<ObjectIdentifier>()

        for (id, box) in registeredWindows {
            guard let window = box.window else { continue }
            if savedToolbarVisibility[id] == nil {
                // 冷启动就锁着时工具栏可能还没建好：当它是显示的，不然解锁后会把后来建好的工具栏藏掉。
                savedToolbarVisibility[id] = window.toolbar?.isVisible ?? true
            }
            window.toolbar?.isVisible = false
            resignFocus(in: window)

            for sheet in allSheets(of: window) {
                activeSheetIDs.insert(ObjectIdentifier(sheet))
                shield(sheet)
            }
        }

        // 只给一个窗口焦点：用户正在用的那个（原来的焦点窗口所在的主窗口），没有就挑第一个看得见的。
        // 焦点交给它最上面正在显示的 Sheet（`attachedSheet` 一层层往上找；`sheets` 里还有排队没显示的），
        // 回车、空格就是那里的解锁按钮。已经是焦点就不动，免得再触发一轮。
        if makeTopKey, !AppLock.shared.isAuthenticating, let target = focusTarget() {
            var top = target
            while let next = top.attachedSheet { top = next }
            if NSApplication.shared.keyWindow !== top { top.makeKeyAndOrderFront(nil) }
        }

        // 锁着期间某个 Sheet 自行关掉了：清理它的旧记录。
        for sheetID in Array(shieldedSheets.keys) where !activeSheetIDs.contains(sheetID) {
            unshieldSheet(id: sheetID)
        }
    }

    private func focusTarget() -> NSWindow? {
        let windows = registeredWindows.values.compactMap(\.window).filter { $0.isVisible && !$0.isMiniaturized }
        for candidate in [NSApplication.shared.keyWindow, NSApplication.shared.mainWindow] {
            var root = candidate
            while let parent = root?.sheetParent { root = parent }
            if let root, windows.contains(where: { $0 === root }) { return root }
        }
        return windows.first
    }

    /// 收起输入焦点。`makeFirstResponder(nil)` 可能被正在编辑的控件拒绝：先结束编辑再试一次。
    private func resignFocus(in window: NSWindow) {
        if !window.makeFirstResponder(nil) {
            window.endEditing(for: nil)
            window.makeFirstResponder(nil)
        }
    }

    private func closeQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return }
        let panel = QLPreviewPanel.shared()
        if panel?.isVisible == true { panel?.close() }
    }

    private func removeAllLockPresentations(restoreKeyWindow: Bool) {
        pruneDeadWindows()

        var topSheetToFocus: NSWindow?
        for sheetID in Array(shieldedSheets.keys) {
            if let sheet = shieldedSheets[sheetID]?.sheet, sheet.isVisible, sheet.attachedSheet == nil {
                topSheetToFocus = sheet
            }
            unshieldSheet(id: sheetID)
        }

        var fallbackMainWindow: NSWindow?
        for (id, wasVisible) in savedToolbarVisibility {
            if let window = registeredWindows[id]?.window {
                window.toolbar?.isVisible = wasVisible
                if fallbackMainWindow == nil, window.isVisible, !window.isMiniaturized {
                    fallbackMainWindow = window
                }
            }
        }
        savedToolbarVisibility.removeAll()

        if restoreKeyWindow {
            if let topSheetToFocus {
                topSheetToFocus.makeKeyAndOrderFront(nil)
            } else if let fallbackMainWindow {
                fallbackMainWindow.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// 在 Sheet 自己的内容区里原地盖锁屏：原来的子视图藏起来（窗口缩略图、调度中心里也看不到），
    /// 铺一层不透明的 `AppLockScreen`（带解锁按钮）。它上面再弹的 Sheet 也盯着，好马上盖上。
    private func shield(_ sheet: NSWindow) {
        let id = ObjectIdentifier(sheet)
        resignFocus(in: sheet)
        if let existing = shieldedSheets[id], existing.sheet != nil { return }
        guard let contentView = sheet.contentView else { return }

        var hiddenSubviews: [WeakView] = []
        for subview in contentView.subviews where !subview.isHidden {
            subview.isHidden = true
            hiddenSubviews.append(WeakView(view: subview))
        }
        let shield = NSHostingView(rootView: AppLockScreen(lock: AppLock.shared))
        shield.frame = contentView.bounds
        shield.autoresizingMask = [.width, .height]
        contentView.addSubview(shield, positioned: .above, relativeTo: nil)

        shieldedSheets[id] = ShieldedSheet(
            sheet: sheet,
            shieldView: shield,
            hiddenSubviews: hiddenSubviews,
            observers: sheetObservers(for: sheet)
        )
    }

    private func unshieldSheet(id: ObjectIdentifier) {
        guard let record = shieldedSheets.removeValue(forKey: id) else { return }
        for token in record.observers { NotificationCenter.default.removeObserver(token) }
        record.shieldView?.removeFromSuperview()
        for box in record.hiddenSubviews {
            box.view?.isHidden = false
        }
    }

    private func allSheets(of window: NSWindow) -> [NSWindow] {
        var result: [NSWindow] = []
        var queue = window.sheets
        while !queue.isEmpty {
            let sheet = queue.removeFirst()
            result.append(sheet)
            queue.append(contentsOf: sheet.sheets)
        }
        return result
    }

    private func pruneDeadWindows() {
        for (id, box) in registeredWindows where box.window == nil {
            unregister(id)
        }
    }

    private func pruneDeadShieldedSheets() {
        for (id, record) in shieldedSheets where record.sheet == nil {
            for token in record.observers { NotificationCenter.default.removeObserver(token) }
            shieldedSheets.removeValue(forKey: id)
        }
    }
}

/// 挂在 `RootView` 里的零尺寸探针：拿到所在 `NSWindow` 并同步登录态与锁定态。
struct MacAppLockWindowProbe: NSViewRepresentable {
    let isSignedIn: Bool
    let isLocked: Bool

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isSignedIn = isSignedIn
        view.isLocked = isLocked
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.isSignedIn = isSignedIn
        view.isLocked = isLocked
        if let window = view.window {
            MacAppLockController.shared.register(window)
        }
        MacAppLockController.shared.sync(signedIn: isSignedIn, locked: isLocked)
    }

    final class ProbeView: NSView {
        var isSignedIn = false
        var isLocked = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                MacAppLockController.shared.register(window)
            }
            MacAppLockController.shared.sync(signedIn: isSignedIn, locked: isLocked)
        }
    }
}
#endif
