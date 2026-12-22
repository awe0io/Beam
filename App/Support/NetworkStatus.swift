import Foundation
import Network
import Observation

/// 现在的网络是不是按流量计费（蜂窝、个人热点、低数据模式）。“自动下载文件：仅无线局域网”看它。
/// 断网后又连上时发 `didReconnect` 通知（没传成的姓名等着它重试）。
@MainActor
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()
    static let didReconnect = Notification.Name("io.awe0.beam.network.didReconnect")

    private(set) var isExpensive = false
    private(set) var isOnline = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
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
