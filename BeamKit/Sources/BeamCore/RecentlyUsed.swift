/// 最近用过的几个，按键存取；放不下了挤掉最久没用的。
/// 聊天服务拿它留着最近看过的会话（`MatrixChatService.warmRooms`）：再进去不用重新打开。
public struct RecentlyUsed<Value> {
    private let limit: Int
    /// 最近用过的在最后。
    private var entries: [(key: String, value: Value)] = []

    public init(limit: Int) {
        self.limit = max(limit, 0)
    }

    /// 从最久没用到最近用过。
    public var keys: [String] { entries.map(\.key) }

    /// 取出来就算用过一次。
    public mutating func value(for key: String) -> Value? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.value
    }

    public mutating func insert(_ value: Value, for key: String) {
        entries.removeAll { $0.key == key }
        entries.append((key, value))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    public mutating func remove(_ key: String) {
        entries.removeAll { $0.key == key }
    }

    public mutating func removeAll() {
        entries = []
    }
}
