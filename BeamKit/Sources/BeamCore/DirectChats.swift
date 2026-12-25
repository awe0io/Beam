import Foundation

/// 账号数据 `m.direct`：哪些聊天是私聊，写成 `{"对方的 ID": ["会话 ID", …]}`。所有客户端共用一份，每次都是整份写回去。
public enum DirectChats {
    public static let eventType = "m.direct"

    /// 把这些私聊（会话 → 对方）补进服务器现在的那份，返回要写回去的整份；都已经记着就是 nil，不用写。
    /// 原有的内容照样留着。现在的那份看不懂也返回 nil：宁可不补，也不把它盖掉。
    /// - Parameter current: 服务器现在的那份；从来没写过是 nil。
    public static func adding(_ chats: [String: String], to current: Data?) -> String? {
        var content: [String: Any] = [:]
        if let current {
            guard let object = try? JSONSerialization.jsonObject(with: current) as? [String: Any] else { return nil }
            content = object
        }
        // 记在谁名下都算私聊（SDK 也这么看）。
        var known: Set<String> = []
        for case let rooms as [Any] in content.values { known.formUnion(rooms.compactMap { $0 as? String }) }
        let missing = chats.filter { !known.contains($0.key) }
        guard !missing.isEmpty else { return nil }
        for (roomID, userID) in missing.sorted(by: { $0.key < $1.key }) {
            var rooms = content[userID] as? [Any] ?? []
            rooms.append(roomID)
            content[userID] = rooms
        }
        guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }
}
