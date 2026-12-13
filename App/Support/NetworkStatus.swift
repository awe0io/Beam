import Foundation
import Network
import Observation

/// 现在的网络是不是按流量计费（蜂窝、个人热点、低数据模式）。“自动下载文件：仅无线局域网”看它。
@MainActor
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()

    private(set) var isExpensive = false
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let expensive = path.isExpensive || path.isConstrained
            Task { @MainActor in
                NetworkStatus.shared.isExpensive = expensive
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.awe0.beam.network"))
    }
}
