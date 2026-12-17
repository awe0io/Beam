import BeamCore
import Observation
import UserNotifications
#if os(iOS)
import UIKit
#endif

/// 推送通知（docs/M4.md“主程序”）：通知权限、APNs token、点通知进会话、前台时正在看的会话不弹、角标。
///
/// 只有 iPhone 上签了 App Group 的包（TestFlight / App Store）才用推送：免签包和 Mac 没有通知扩展，
/// 推来的只能是“新消息”，干脆不注册（Mac 的本地通知另做，见 M4 第 7 步）。
@MainActor @Observable
final class PushNotifications: NSObject {
    static let shared = PushNotifications()

    /// 这个安装包能不能收推送。
    static var isSupported: Bool {
        #if os(iOS)
        SharedContainer.url != nil
        #else
        false
        #endif
    }

    private(set) var authorization: UNAuthorizationStatus = .notDetermined {
        didSet { if authorization != oldValue { onChange?() } }
    }
    /// 给没给通知权限（允许、临时允许都算）。
    var isAllowed: Bool {
        #if os(iOS)
        [.authorized, .provisional, .ephemeral].contains(authorization)
        #else
        [.authorized, .provisional].contains(authorization)
        #endif
    }
    /// APNs 给的设备 token；没拿到是 nil。
    private(set) var token: Data?
    /// 点了通知要进的会话：`MainView` 解锁后、列表里有这个会话了才打开，打开后清掉。
    private(set) var pendingRoomID: String?
    /// 正在前台看的会话（可能不止一个窗口）：这些会话来的通知不弹横幅。
    @ObservationIgnored private var visibleRooms: [String: Int] = [:]
    /// token 到了、权限变了：AppModel 据此注册或删掉服务器上的推送注册（`AppModel.reconcilePush`）。
    @ObservationIgnored var onChange: (() -> Void)?

    // MARK: 权限

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        // 用户去系统设置里把通知从关闭改成开启、回到前台时，立刻向 APNs 要 token（Codex 审查）。
        if isAllowed, token == nil { registerIfAllowed() }
    }

    /// 第一次进聊天列表时问（不和“存恢复密码”的面板撞在一起，见 MainView）。已经问过的不再问，
    /// 给了权限就向系统要 token（每次启动都要一次，token 可能变）。
    func requestAuthorizationIfNeeded() async {
        guard Self.isSupported else { return }
        #if DEBUG
        // UI 测试（截图）不弹系统的权限框。
        if UITestLaunch.isActive { return }
        #endif
        await refreshAuthorization()
        if authorization == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            await refreshAuthorization()
        }
        registerIfAllowed()
    }

    /// 给了权限就向 APNs 要 token。
    func registerIfAllowed() {
        #if os(iOS)
        guard Self.isSupported, isAllowed else { return }
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func didRegister(token: Data) {
        self.token = token
        onChange?()
    }

    // MARK: 点通知、正在看的会话

    func open(roomID: String) {
        pendingRoomID = roomID
    }

    /// 取走要进的会话。
    func consumePendingRoom() -> String? {
        defer { pendingRoomID = nil }
        return pendingRoomID
    }

    /// 会话页出现在前台 / 离开前台。出现时把这个会话已经送达的通知收掉（看过了）。
    func setVisible(_ roomID: String, _ visible: Bool) {
        if visible {
            visibleRooms[roomID, default: 0] += 1
            removeDelivered(roomID: roomID)
        } else if let count = visibleRooms[roomID] {
            visibleRooms[roomID] = count > 1 ? count - 1 : nil
        }
    }

    func removeDelivered(roomID: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            let ids = await center.deliveredNotifications()
                .filter { $0.request.content.threadIdentifier == roomID }
                .map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// 角标跟着聊天列表的未读数走（读了别的设备上的、这里读了，推送不一定会来改）。
    func setBadge(_ count: Int) {
        guard Self.isSupported else { return }
        UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    /// 退出登录：清掉已送达的通知和角标，忘掉要进的会话。
    func clearAll() {
        pendingRoomID = nil
        visibleRooms = [:]
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
    }

    fileprivate func isVisible(_ roomID: String) -> Bool {
        visibleRooms[roomID] != nil
    }
}

extension PushNotifications: UNUserNotificationCenterDelegate {
    /// 前台来通知：正在看的那个会话不弹，其他照常横幅。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let roomID = PushPayload(userInfo: notification.request.content.userInfo).roomID
        let visible = await MainActor.run { roomID.map { self.isVisible($0) } ?? false }
        return visible ? [] : [.banner, .list, .sound, .badge]
    }

    /// 点了通知：是这次登录的推送才进会话（旧账号的、伪造的只打开 App）。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let payload = PushPayload(userInfo: response.notification.request.content.userInfo)
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              payload.isCurrent(), let roomID = payload.roomID else { return }
        await MainActor.run { self.open(roomID: roomID) }
    }
}

/// 签名里的推送环境：开发证书签的包推送走 APNs 沙盒，TestFlight / App Store 的走正式环境。
/// 两个环境的 token 不通用，Sygnal 里是两个 app（见 `Push.productionAppID`）。
enum PushEnvironment {
    static var appID: String {
        isDevelopment ? Push.developmentAppID : Push.productionAppID
    }

    /// 开发签名的包里有 embedded.mobileprovision，`aps-environment` 写在里面；TestFlight、App Store 的包没有这个文件。
    private static let isDevelopment: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "<key>aps-environment</key>") else { return false }
        let rest = text[range.upperBound...].prefix(80)
        return rest.contains("<string>development</string>")
    }()
}
