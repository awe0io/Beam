import BeamCore
import Observation
import UserNotifications
#if os(iOS)
import UIKit
#endif

/// 通知（docs/M4.md“主程序”与第 7 步）：通知权限、点通知进会话、前台正在看的会话不弹、角标。
///
/// - iPhone 上签了 App Group 的包（TestFlight / App Store）走远程推送（APNs + Sygnal + NSE 解密）；
///   免签包没有 App Group 和通知扩展，不注册推送。
/// - Mac 走本机同步触发的本地通知，不经推送网关和 APNs。
@MainActor @Observable
final class PushNotifications: NSObject {
    static let shared = PushNotifications()

    /// 这个安装包能不能收通知（iPhone 签名包用远程推送，Mac 用本地通知）。
    static var isSupported: Bool {
        #if os(iOS)
        SharedContainer.url != nil
        #else
        Bundle.main.bundleURL.pathExtension == "app"
        #endif
    }

    /// 这个安装包用不用远程推送（APNs + Sygnal pusher）。Mac 只用本地通知，不注册 pusher。
    static var supportsRemotePush: Bool {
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
        guard Self.isSupported else { return }
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        // 用户去系统设置里把通知从关闭改成开启、回到前台时，立刻向 APNs 要 token（Codex 审查）。
        if isAllowed, token == nil { registerIfAllowed() }
    }

    /// 有了第一个聊天、或把自己的二维码、账户 ID 给出去以后问（不和通行密钥的面板撞在一起，见 MainView）。已经问过的不再问，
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
        removeDelivered { $0.threadIdentifier == roomID }
    }

    /// App 自己已经在响了、打完了：收掉那条“语音来电”。
    func removeRinging(roomID: String) {
        removeDelivered { $0.threadIdentifier == roomID && $0.categoryIdentifier == CallAlert.category }
    }

    /// 只清掉已送达的通知（保留角标），例如刚打开应用锁时清掉之前带明文的旧通知。
    func removeAllDelivered() {
        guard Self.isSupported else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// 清掉已送达的、带发送者或正文的通知，只写“新消息”的留着。
    func removeDetailedDelivered() {
        removeDelivered { !NotificationText(title: $0.title, subtitle: $0.subtitle, body: $0.body).isFallback }
    }

    /// 退出登录后再收一遍不属于当前登录的通知：通知扩展是另一个进程，记号清掉的那一刻它可能刚核对完、
    /// 正把解好的内容交给系统，`clearAll()` 之后才出现在通知中心（#188）。马上收一次，过几秒再收一次。
    /// 这期间重新登录了也不要紧：新登录的通知带新记号，不会被收掉。
    func sweepStale() {
        removeStale()
        Task {
            try? await Task.sleep(for: .seconds(3))
            removeStale()
        }
    }

    private func removeStale() {
        removeDelivered { !PushPayload(userInfo: $0.userInfo).isCurrent() }
    }

    private func removeDelivered(where matches: @escaping @Sendable (UNNotificationContent) -> Bool) {
        guard Self.isSupported else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let ids = await center.deliveredNotifications()
                .filter { matches($0.request.content) }
                .map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    #if os(macOS)
    /// Mac 本地通知：同步收到新消息或新邀请时投递。正在前台未上锁看着的会话不投递；
    /// 附带 `beam.session` 和 `room_id`，点通知时校验当前登录会话再跳转。
    func postLocal(_ item: LocalNotificationItem) {
        guard Self.isSupported, isAllowed else { return }
        guard !isVisible(item.roomID) else { return }
        let content = UNMutableNotificationContent()
        content.title = item.text.title
        content.subtitle = item.text.subtitle
        content.body = item.text.body
        content.sound = .default
        content.threadIdentifier = item.roomID
        content.userInfo = [
            "room_id": item.roomID,
            "beam": ["session": PushSession.ensure()],
        ]
        let request = UNNotificationRequest(identifier: item.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
    #endif

    /// 角标跟着聊天列表的未读数走（读了别的设备上的、这里读了，推送不一定会来改）。
    func setBadge(_ count: Int) {
        guard Self.isSupported else { return }
        UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    /// 退出登录：清掉已送达的通知和角标，忘掉要进的会话。
    func clearAll() {
        pendingRoomID = nil
        visibleRooms = [:]
        guard Self.isSupported else { return }
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
    }

    fileprivate func isVisible(_ roomID: String) -> Bool {
        visibleRooms[roomID] != nil
    }
}

extension PushNotifications: UNUserNotificationCenterDelegate {
    /// 前台来通知：正在看的那个会话不弹，表情回应这类安静的不弹，其他照常横幅。
    /// 角标不照推送里的写：那是服务器算的总数，App 开着时按聊天列表的未读走（`AppModel.updateBadge`）。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // App 开着时来电走系统来电界面，不再弹一条通知。
        if notification.request.content.categoryIdentifier == CallAlert.category { return [] }
        let roomID = PushPayload(userInfo: notification.request.content.userInfo).roomID
        let visible = await MainActor.run { roomID.map { self.isVisible($0) } ?? false }
        guard !visible, notification.request.content.interruptionLevel != .passive else { return [] }
        return [.banner, .list, .sound]
    }

    /// 点了通知：是这次登录的推送/本地通知才进会话（旧账号的、伪造的只打开 App）。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let payload = PushPayload(userInfo: response.notification.request.content.userInfo)
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let roomID = payload.isCurrent() ? payload.roomID : nil
        await MainActor.run {
            if let roomID { self.open(roomID: roomID) }
            #if os(macOS)
            MacAppLifecycle.shared.revealWindowForNotification()
            #endif
        }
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
