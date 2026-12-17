#if os(macOS)
import AppKit
import BeamCore
import Observation
import SwiftUI

/// Mac 应用锁的窗口级遮罩与生命周期控制器：
/// - 覆盖所有已登记的业务主窗口，锁定时隐藏窗口工具栏、收起输入焦点、屏蔽底层交互。
/// - 递归屏蔽所有挂在主窗口上的独立 Sheet（例如聊天恢复密码、重认证、设备密码、服务器管理），
///   既隐藏子视图并铺不透明底色（防 Mission Control / 窗口缩略图泄密），又设透明与忽略鼠标事件；
///   由于 AppKit 在窗口挂着 Sheet 时会拦截主窗口点击，此时在主窗口内容区正上方盖一个同级（`.normal`）
///   的独立 `LockCoverWindow` 接管点击与回车，绝不高于普通窗口（切去别的 App 时自然退到后面，不霸屏）。
/// - 覆盖所有 Mac 锁定触发：冷启动、菜单栏手动锁定（⌘L）、隐藏（⌘H）、全部窗口最小化、系统锁屏、
///   系统休眠 / 合盖、快速用户切换、以及切走后超时自动锁定（由 `BeamCore.MacLockSchedule` 判定）。
@MainActor @Observable
final class MacAppLockController {
    static let shared = MacAppLockController()

    /// 当前正由独立 `LockCoverWindow` 盖住的主窗口 ID（有 Sheet 时才需要；无 Sheet 时主窗口内直接显示锁屏）。
    private(set) var coveredWindowIDs: Set<ObjectIdentifier> = []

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
        weak var parent: NSWindow?
        let originalAlpha: CGFloat
        let originalIgnoresMouseEvents: Bool
        weak var shieldView: SheetShieldView?
        let hiddenSubviews: [WeakView]
    }

    private struct WeakView {
        weak var view: NSView?
    }

    @ObservationIgnored private var registeredWindows: [ObjectIdentifier: WeakWindow] = [:]
    @ObservationIgnored private var windowObservers: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    @ObservationIgnored private var savedToolbarVisibility: [ObjectIdentifier: Bool] = [:]
    @ObservationIgnored private var shieldedSheets: [ObjectIdentifier: ShieldedSheet] = [:]
    @ObservationIgnored private var coverWindows: [ObjectIdentifier: LockCoverWindow] = [:]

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
            if wasLocked || !coverWindows.isEmpty || !shieldedSheets.isEmpty || !savedToolbarVisibility.isEmpty {
                removeAllLockPresentations(restoreKeyWindow: false)
            }
            return
        }

        isLocked = locked
        if locked {
            cancelPendingTimeout()
            reconcileLockedWindows(makeCoverKey: !wasLocked && NSApplication.shared.isActive)
            // 冷启动时 didBecomeActive 可能早于视图挂载：如果已在前台且需要提示，补弹一次解锁。
            if !wasLocked, shouldPromptUnlock, NSApplication.shared.isActive {
                Task { @MainActor in
                    MacAppLockController.shared.promptUnlockIfNeeded()
                }
            }
        } else if wasLocked || !coverWindows.isEmpty || !shieldedSheets.isEmpty || !savedToolbarVisibility.isEmpty {
            schedule.noteUnlocked(at: Date())
            shouldPromptUnlock = false
            cancelPendingTimeout()
            removeAllLockPresentations(restoreKeyWindow: NSApplication.shared.isActive)
        }
    }

    /// 正向登记 `RootView` 所在的业务主窗口（不碰系统面板、菜单窗口和锁屏覆盖窗自己）。
    func register(_ window: NSWindow) {
        installSystemObserversIfNeeded()
        guard !(window is LockCoverWindow),
              !(window is NSOpenPanel),
              !(window is NSSavePanel),
              window.sheetParent == nil else { return }

        let id = ObjectIdentifier(window)
        guard registeredWindows[id]?.window == nil else {
            if isLocked { reconcileLockedWindows(makeCoverKey: false) }
            return
        }

        registeredWindows[id] = WeakWindow(window: window)
        installWindowObservers(for: window, id: id)

        if isLocked {
            reconcileLockedWindows(makeCoverKey: NSApplication.shared.isActive)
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

    /// 任意入口解锁成功（包括点独立覆盖窗上的按钮）时立刻还原窗口和 Sheet。
    func handleUnlocked() {
        sync(signedIn: isSessionActive, locked: false)
    }

    /// 返回当前仍存活的业务主窗口（不含系统面板、Sheet、锁屏覆盖窗），供点通知或点 Dock 恢复窗口。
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
        let syncGeometry: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { MacAppLockController.shared.syncCoverGeometry(for: id) }
        }
        let reconcileSoon: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let controller = MacAppLockController.shared
                guard controller.isLocked else { return }
                controller.reconcileLockedWindows(makeCoverKey: false)
                // `willBeginSheet` 时新 Sheet 可能下一帧才进 `window.sheets`，补一帧确认。
                Task { @MainActor in
                    guard controller.isLocked else { return }
                    controller.reconcileLockedWindows(makeCoverKey: NSApplication.shared.isActive)
                }
            }
        }

        windowObservers[id] = [
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: syncGeometry),
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: syncGeometry),
            center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main, using: syncGeometry),
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main, using: syncGeometry),
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main, using: syncGeometry),
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main, using: reconcileSoon),
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main, using: reconcileSoon),
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main, using: reconcileSoon),
            center.addObserver(forName: NSWindow.didBecomeMainNotification, object: window, queue: .main, using: reconcileSoon),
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

    private func unregister(_ id: ObjectIdentifier) {
        registeredWindows.removeValue(forKey: id)
        if let tokens = windowObservers.removeValue(forKey: id) {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }
        savedToolbarVisibility.removeValue(forKey: id)
        removeCoverWindow(for: id)
        pruneDeadShieldedSheets()
    }

    private func handleWindowMiniaturized(_ id: ObjectIdentifier) {
        coverWindows[id]?.orderOut(nil)
        pruneDeadWindows()
        let liveWindows = registeredWindows.values.compactMap(\.window)
        guard !liveWindows.isEmpty else { return }
        if liveWindows.allSatisfy({ $0.isMiniaturized || !$0.isVisible }) {
            lockFromSystemEvent()
        }
    }

    private func handleWindowDeminiaturized(_ id: ObjectIdentifier) {
        guard isLocked else { return }
        syncCoverGeometry(for: id)
        if shouldPromptUnlock, NSApplication.shared.isActive {
            promptUnlockIfNeeded()
        }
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
        reconcileLockedWindows(makeCoverKey: true)
        promptUnlockIfNeeded()
    }

    private func scheduleTimeout(until deadline: Date) {
        timeoutTask?.cancel()
        let delay = max(0, deadline.timeIntervalSinceNow)
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            guard !NSApplication.shared.isActive else { return }
            self.lockFromSystemEvent()
        }
    }

    private func cancelPendingTimeout() {
        timeoutTask?.cancel()
        timeoutTask = nil
        schedule.cancelPending()
    }

    private func promptUnlockIfNeeded() {
        guard shouldPromptUnlock, AppLock.shared.isLocked, !AppLock.shared.isAuthenticating else { return }
        shouldPromptUnlock = false
        Task { @MainActor in
            await AppLock.shared.unlock()
            MacAppLockController.shared.sync(signedIn: MacAppLockController.shared.isSessionActive,
                                             locked: AppLock.shared.isLocked)
        }
    }

    private var hasActiveSystemPanel: Bool {
        NSApplication.shared.windows.contains { ($0 is NSOpenPanel || $0 is NSSavePanel) && $0.isVisible }
    }

    // MARK: - 窗口与 Sheet 遮罩管理

    private func reconcileLockedWindows(makeCoverKey: Bool) {
        pruneDeadWindows()
        var activeSheetIDs = Set<ObjectIdentifier>()

        for (id, box) in registeredWindows {
            guard let window = box.window else { continue }
            if savedToolbarVisibility[id] == nil {
                savedToolbarVisibility[id] = window.toolbar?.isVisible ?? false
            }
            window.toolbar?.isVisible = false
            window.makeFirstResponder(nil)

            let sheets = allSheets(of: window)
            for sheet in sheets {
                let sheetID = ObjectIdentifier(sheet)
                activeSheetIDs.insert(sheetID)
                shield(sheet, parent: window)
            }

            if !sheets.isEmpty {
                showCoverWindow(for: window, id: id, topAnchor: sheets.last ?? window, makeKey: makeCoverKey)
            } else {
                removeCoverWindow(for: id)
            }
        }

        // 锁着期间某个 Sheet 自行关掉了：清理它的旧记录。
        for sheetID in Array(shieldedSheets.keys) where !activeSheetIDs.contains(sheetID) {
            unshieldSheet(id: sheetID)
        }
    }

    private func removeAllLockPresentations(restoreKeyWindow: Bool) {
        pruneDeadWindows()

        for id in Array(coverWindows.keys) {
            removeCoverWindow(for: id)
        }

        var topSheetToFocus: NSWindow?
        for sheetID in Array(shieldedSheets.keys) {
            if let sheet = shieldedSheets[sheetID]?.sheet, sheet.isVisible {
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

    private func shield(_ sheet: NSWindow, parent: NSWindow) {
        let id = ObjectIdentifier(sheet)
        if let existing = shieldedSheets[id], existing.sheet != nil {
            sheet.makeFirstResponder(nil)
            sheet.alphaValue = 0
            sheet.ignoresMouseEvents = true
            return
        }

        sheet.makeFirstResponder(nil)
        let originalAlpha = sheet.alphaValue
        let originalIgnores = sheet.ignoresMouseEvents

        var hiddenSubviews: [WeakView] = []
        var shieldView: SheetShieldView?
        if let contentView = sheet.contentView {
            for subview in contentView.subviews where !subview.isHidden {
                subview.isHidden = true
                hiddenSubviews.append(WeakView(view: subview))
            }
            let shield = SheetShieldView(frame: contentView.bounds)
            shield.autoresizingMask = [.width, .height]
            contentView.addSubview(shield, positioned: .above, relativeTo: nil)
            shieldView = shield
        }

        sheet.alphaValue = 0
        sheet.ignoresMouseEvents = true
        shieldedSheets[id] = ShieldedSheet(
            sheet: sheet,
            parent: parent,
            originalAlpha: originalAlpha,
            originalIgnoresMouseEvents: originalIgnores,
            shieldView: shieldView,
            hiddenSubviews: hiddenSubviews
        )
    }

    private func unshieldSheet(id: ObjectIdentifier) {
        guard let record = shieldedSheets.removeValue(forKey: id) else { return }
        record.shieldView?.removeFromSuperview()
        for box in record.hiddenSubviews {
            box.view?.isHidden = false
        }
        if let sheet = record.sheet {
            sheet.alphaValue = record.originalAlpha
            sheet.ignoresMouseEvents = record.originalIgnoresMouseEvents
        }
    }

    private func showCoverWindow(for window: NSWindow, id: ObjectIdentifier, topAnchor: NSWindow, makeKey: Bool) {
        let cover = coverWindows[id] ?? makeCoverWindow(for: window, id: id)
        cover.appearance = window.effectiveAppearance
        // 严格同业务主窗口同级（.normal），切去别的 App 时自然退到后面，绝不霸屏。
        cover.level = window.level

        let targetFrame = window.convertToScreen(window.contentLayoutRect)
        guard window.isVisible, !window.isMiniaturized, targetFrame.width > 0, targetFrame.height > 0 else {
            cover.orderOut(nil)
            return
        }

        cover.setFrame(targetFrame, display: true)
        cover.order(.above, relativeTo: topAnchor.windowNumber)
        if makeKey, !AppLock.shared.isAuthenticating {
            cover.makeKeyAndOrderFront(nil)
        }
    }

    private func makeCoverWindow(for window: NSWindow, id: ObjectIdentifier) -> LockCoverWindow {
        let frame = window.convertToScreen(window.contentLayoutRect)
        let cover = LockCoverWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        cover.isOpaque = true
        cover.backgroundColor = .windowBackgroundColor
        cover.hasShadow = false
        cover.isReleasedWhenClosed = false
        cover.hidesOnDeactivate = false
        cover.level = window.level
        cover.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        cover.appearance = window.effectiveAppearance
        cover.contentView = NSHostingView(rootView: AppLockScreen(lock: AppLock.shared))
        coverWindows[id] = cover
        coveredWindowIDs.insert(id)
        return cover
    }

    private func removeCoverWindow(for id: ObjectIdentifier) {
        if let cover = coverWindows.removeValue(forKey: id) {
            cover.orderOut(nil)
            cover.close()
        }
        coveredWindowIDs.remove(id)
    }

    private func syncCoverGeometry(for id: ObjectIdentifier) {
        guard isLocked, let window = registeredWindows[id]?.window else { return }
        let sheets = allSheets(of: window)
        guard !sheets.isEmpty else {
            removeCoverWindow(for: id)
            return
        }
        showCoverWindow(for: window, id: id, topAnchor: sheets.last ?? window, makeKey: false)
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
            shieldedSheets.removeValue(forKey: id)
        }
    }
}

/// 盖在挂着 Sheet 的主窗口内容区上的独立 `.normal` 级别锁屏窗：
/// 无边框、可成为 keyWindow 接管点击与回车、禁止 Esc 关闭。
private final class LockCoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) {}
}

/// 锁定时盖在 Sheet 内容区上的不透明纯色视图，防止 Mission Control 或系统窗口缩略图露出明文。
private final class SheetShieldView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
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
