#if os(iOS)
import Observation
import UIKit
import UserNotifications

/// 主屏长按 App 图标的快捷入口（`UIApplicationShortcutItems`）。
enum QuickAction: String, Equatable {
    case sendToMyDevices = "io.awe0.beam.send-to-my-devices"
}

/// 接住冷启动（`configurationForConnecting`）和热启动（`windowScene(_:performActionFor:)`）送来的快捷入口，
/// 交给 `MainView` 切到“聊天 → 我的设备”。只保留最近 15 秒内的触发：未登录时点进来、过了很久再登录完不会突然跳走。
@MainActor
@Observable
final class QuickActionCenter {
    static let shared = QuickActionCenter()

    private(set) var token = 0
    private var pending: (action: QuickAction, at: ContinuousClock.Instant)?

    @discardableResult
    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = QuickAction(rawValue: item.type) else { return false }
        pending = (action, .now)
        token += 1
        return true
    }

    func consumeRecent() -> QuickAction? {
        guard let current = pending else { return nil }
        pending = nil
        guard ContinuousClock.now - current.at < .seconds(15) else { return nil }
        return current.action
    }
}

/// App 的 UIApplicationDelegate：快捷入口，加上推送（通知的代理要在启动完成前设好，冷启动点通知才接得到）。
final class QuickActionAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = PushNotifications.shared
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotifications.shared.didRegister(token: deviceToken)
    }

    /// 拿不到 token（没网、模拟器）：不注册，下次启动再要。
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            QuickActionCenter.shared.handle(item)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(QuickActionCenter.shared.handle(shortcutItem))
    }
}
#endif
