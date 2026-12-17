import LocalAuthentication
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 应用锁：打开后每次退到后台就锁上，回来要 Face ID / Touch ID（不行就用锁屏密码）解锁。
/// iPhone 上切出去（多任务界面、下拉控制中心）时整个界面盖住，别人从多任务界面看不到聊天。
/// 只是本机的一个开关（记在 UserDefaults，不是秘密）；不加密任何东西，聊天库本来就是加密的。
@MainActor @Observable
final class AppLock {
    static let shared = AppLock()
    private static let key = "appLockEnabled"

    private(set) var isEnabled: Bool
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false

    private init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.key)
        isEnabled = enabled
        isLocked = enabled
    }

    /// 本机用什么解锁：设置里那一行和锁屏的按钮都用它的名字和图标。
    struct Method {
        let name: String
        let systemImage: String
    }

    static var method: Method {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: Method(name: "Face ID", systemImage: "faceid")
        case .touchID: Method(name: "Touch ID", systemImage: "touchid")
        case .opticID: Method(name: "Optic ID", systemImage: "opticid")
        default: Method(name: "密码", systemImage: "lock.fill")
        }
    }

    /// 打开前先验一次，确认本机能解锁、是本人在开。返回 nil 是开好了，否则是一句给人看的原因。
    func enable() async -> String? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return (error as? LAError)?.code == .passcodeNotSet
                ? "这台设备没设锁屏密码，先在系统设置里设一个。"
                : "这台设备现在没法验证身份。"
        }
        let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                        localizedReason: "打开应用锁")) ?? false
        guard passed else { return nil }
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Self.key)
        return nil
    }

    /// 没登录时不锁（登录页没什么可藏的，登录完也不该马上被锁住）。
    func release() {
        isLocked = false
    }

    func disable() {
        isEnabled = false
        isLocked = false
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// 退到后台时调：开着锁就锁上，键盘也收起来（锁屏盖着时打的字不能进到下面的输入框）。
    func lock() {
        guard isEnabled else { return }
        isLocked = true
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    /// 回到前台、点“解锁”时调。设备后来把锁屏密码关了：没法验证，锁也就没意义了，直接关掉
    /// （关锁屏密码要先输入它，等于已经验过本人）。别的原因暂时验不了（系统忙、正在打电话等）：
    /// 照样锁着，等用户再点（第二轮审查：以前一律关掉，等于一失败就放行）。
    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if (error as? LAError)?.code == .passcodeNotSet { disable() }
            return
        }
        let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                        localizedReason: "解锁 Beam")) ?? false
        if passed { isLocked = false }
    }
}

/// 锁屏：系统的空状态样式，一个小胶囊按钮（规范硬规则 11、19）。
/// 没锁、只是暂时不在前台（多任务界面、App 里弹了系统的粘贴确认、权限框）时只盖一层底色，
/// 不写“已锁定”、不放解锁按钮（Gemini 第二轮审查：开了应用锁后，弹系统框会闪一下“Beam 已锁定”）。
struct AppLockScreen: View {
    let lock: AppLock

    var body: some View {
        if lock.isLocked {
            lockedView
        } else {
            Color.beamBackground
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }

    private var lockedView: some View {
        let method = AppLock.method
        return ContentUnavailableView {
            Label("Beam 已锁定", systemImage: "lock.fill")
        } description: {
            Text("解锁后才能看聊天。")
        } actions: {
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("用 \(method.name) 解锁", systemImage: method.systemImage)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(lock.isAuthenticating)
            .accessibilityIdentifier("app-lock-unlock")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.beamBackground)
    }
}

/// “我”页的一行：开关应用锁。打开要先验一次；关掉直接关（能看到这页说明已经解锁了）。
struct AppLockToggle: View {
    @Binding var problem: String?
    @State private var lock = AppLock.shared

    var body: some View {
        let method = AppLock.method
        Toggle(isOn: Binding(
            get: { lock.isEnabled },
            set: { on in
                if on {
                    Task { problem = await lock.enable() }
                } else {
                    lock.disable()
                }
            }
        )) {
            EmptyView()
        }
        .labelsHidden()
        .disabled(lock.isAuthenticating)
        .accessibilityLabel("\(method.name) 锁")
    }
}

#if os(iOS)
/// iPhone 上锁屏放在单独一个窗口里，层级比弹出的面板、全屏看图都高；放在根视图上的话，
/// 正弹着的面板会露在锁屏上面。跟着所在窗口的场景走，多窗口（iPad）每个窗口各一个。
struct AppLockWindow: UIViewRepresentable {
    let isShown: Bool
    let lock: AppLock

    func makeCoordinator() -> Coordinator { Coordinator(lock: lock) }

    func makeUIView(context: Context) -> SceneProbe {
        let probe = SceneProbe()
        probe.coordinator = context.coordinator
        return probe
    }

    func updateUIView(_ view: SceneProbe, context: Context) {
        context.coordinator.isShown = isShown
        context.coordinator.update(scene: view.window?.windowScene, style: view.window?.overrideUserInterfaceStyle ?? .unspecified)
    }

    /// 不画东西，只为了知道自己在哪个窗口场景里（放进窗口时再更新一次）。
    final class SceneProbe: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.update(scene: window?.windowScene, style: window?.overrideUserInterfaceStyle ?? .unspecified)
        }
    }

    @MainActor final class Coordinator {
        let lock: AppLock
        var isShown = false
        private var window: UIWindow?

        init(lock: AppLock) { self.lock = lock }

        func update(scene: UIWindowScene?, style: UIUserInterfaceStyle) {
            if let window, window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
            if isShown {
                guard let scene else { return }
                let window = window ?? makeWindow(scene, style: style)
                let wasHidden = window.isHidden
                window.layer.removeAllAnimations()
                window.alpha = 1
                window.isHidden = false
                if wasHidden {
                    UIAccessibility.post(notification: .screenChanged, argument: window)
                }
            } else if let window, !window.isHidden {
                // 解锁：淡出（锁上必须马上盖住，不做动画）。
                let duration = UIAccessibility.isReduceMotionEnabled ? 0.15 : 0.22
                UIView.animate(withDuration: duration, animations: { window.alpha = 0 }) { finished in
                    if finished, !self.isShown {
                        window.isHidden = true
                        UIAccessibility.post(notification: .screenChanged, argument: nil)
                    }
                }
            }
        }

        private func makeWindow(_ scene: UIWindowScene, style: UIUserInterfaceStyle) -> UIWindow {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.overrideUserInterfaceStyle = style
            window.accessibilityViewIsModal = true
            let host = UIHostingController(rootView: AppLockScreen(lock: lock))
            host.view.backgroundColor = .clear
            host.view.accessibilityViewIsModal = true
            window.rootViewController = host
            self.window = window
            return window
        }
    }
}
#endif
