import Synchronization

/// 界面上一条消息的编号（`ChatMessage.id`）。
///
/// SDK 给的 `uniqueId` 每打开一次时间线都从 0 重新数：退到后台会放开 SDK、回来重建时间线，同一个号就成了另一条消息。
/// 界面还拿着旧号（正在回复、正在改的那条，提前下好的视频），会改错、回复错、打开错。
/// 所以每条时间线的编号带自己的前缀，互不相撞；同一个事件在新的时间线里沿用原来的编号。
/// 整个聊天服务共用一份，只放内存。
final class MessageIDs: Sendable {
    private struct State {
        /// 事件 ID → 编号。
        var ids: [String: String] = [:]
        /// 编号 → 事件 ID。
        var events: [String: String] = [:]
    }
    private let state = Mutex(State())

    /// 这个编号是服务器上的哪个事件；还没发到服务器、不认识的是 nil。
    func eventID(for id: String) -> String? {
        state.withLock { $0.events[id] }
    }

    /// 这个事件以前用过的编号；第一次见就用 `fresh`。
    fileprivate func id(for eventID: String, fresh: String) -> String {
        state.withLock { state in
            let id = state.ids[eventID] ?? fresh
            state.ids[eventID] = id
            state.events[id] = eventID
            return id
        }
    }

    /// 自己发的那条到了服务器：编号不变，记下它的事件 ID。
    fileprivate func record(_ id: String, eventID: String) {
        state.withLock { state in
            state.events[id] = eventID
            if state.ids[eventID] == nil { state.ids[eventID] = id }
        }
    }
}

/// 一条时间线里的编号。SDK 的 `uniqueId` 在同一条时间线里不会重复用（清空重来也接着数）。
struct TimelineIDs {
    private let shared: MessageIDs
    private let prefix: String
    /// `uniqueId` → 编号：第一次见就定下来。自己发的先没有事件 ID、发到以后才有，编号不能跟着换。
    private var assigned: [String: String] = [:]

    init(shared: MessageIDs, prefix: String) {
        self.shared = shared
        self.prefix = prefix
    }

    mutating func id(uniqueID: String, eventID: String?) -> String {
        if let id = assigned[uniqueID] {
            if let eventID { shared.record(id, eventID: eventID) }
            return id
        }
        let fresh = "\(prefix)-\(uniqueID)"
        let id = eventID.map { shared.id(for: $0, fresh: fresh) } ?? fresh
        assigned[uniqueID] = id
        return id
    }
}
