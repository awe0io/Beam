import Foundation
import Network
import Observation

/// 现在的网络是不是按流量计费（蜂窝、个人热点、低数据模式）。“自动下载文件：仅无线局域网”看它。
/// 断网后又连上时发 `didReconnect` 通知（没传成的姓名等着它重试）。
/// 要叫一次 `start` 才开始看：国行 iPhone 第一次打开时，登录首屏露全之前 App 不碰网络，
/// 联网权限弹窗才不会盖在 hello 上（用户 2026-12-25 两次说到）。
@MainActor
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()
    static let didReconnect = Notification.Name("io.awe0.beam.network.didReconnect")

    private(set) var isExpensive = false
    private(set) var isOnline = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    @ObservationIgnored private var hasStarted = false

    private init() {}

    /// 登录首屏露全了、或者已经登录时叫。叫几次都行。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        monitor.pathUpdateHandler = { path in
            let expensive = path.isExpensive || path.isConstrained
            let online = path.status == .satisfied
            Task { @MainActor in
                let status = NetworkStatus.shared
                status.isExpensive = expensive
                let reconnected = online && !status.isOnline
                status.isOnline = online
                if reconnected { NotificationCenter.default.post(name: NetworkStatus.didReconnect, object: nil) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.awe0.beam.network"))
    }
}
