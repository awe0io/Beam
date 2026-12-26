import Foundation

/// 主叫发进聊天、用来叫醒对方的那条（to-device 消息不触发推送）。单独的事件类型，不是消息：不算未读，聊天里不显示。
/// 语音还是视频写在类型里：通知扩展读不到自定义事件的内容，只看得到类型。
public enum CallRing {
    private static let prefix = "io.awe0.beam.call.ring."

    public static func eventType(isVideo: Bool) -> String { prefix + (isVideo ? "video" : "voice") }

    public static func content(callID: String) throws -> String {
        String(decoding: try JSONEncoder().encode(["call_id": callID]), as: UTF8.self)
    }

    /// 从 SDK 的报错（`Unsupported Event Type: …`）里认：返回是不是视频，不是来电就是 nil。
    public static func isVideo(in text: String) -> Bool? {
        if text.contains(eventType(isVideo: true)) { return true }
        return text.contains(eventType(isVideo: false)) ? false : nil
    }

    /// 通知上写的字。
    public static func title(isVideo: Bool, locale: Locale? = nil) -> String {
        isVideo ? localized("视频来电", locale: locale) : localized("语音来电", locale: locale)
    }
}

/// 打完以后聊天里留的一条记录。由主叫发。
///
/// 发成 `m.room.message`，种类写在 `msgtype` 里（`io.awe0.beam.call.voice.missed`）：聊天列表的预览、通知扩展只拿得到
/// `msgtype` 和 `body`，读不到自己加的字段。`body` 给旧版 Beam 和别的客户端看。
public struct CallRecord: Sendable, Equatable, Hashable {
    public enum Outcome: String, Sendable, Hashable, CaseIterable {
        case answered
        /// 没人接。
        case missed
        /// 主叫自己取消了。
        case cancelled
        case declined
        case busy
        case failed
    }

    public var isVideo: Bool
    public var outcome: Outcome
    /// 接通了多久；没接通、读不到是 nil。
    public var duration: TimeInterval?

    public init(isVideo: Bool, outcome: Outcome, duration: TimeInterval? = nil) {
        self.isVideo = isVideo
        self.outcome = outcome
        self.duration = duration
    }

    private static let prefix = "io.awe0.beam.call."
    /// 自己加的字段：通话编号、时长。
    static let contentKey = "io.awe0.beam.call"

    public var msgtype: String { "\(Self.prefix)\(isVideo ? "video" : "voice").\(outcome.rawValue)" }

    public init?(msgtype: String) {
        guard msgtype.hasPrefix(Self.prefix) else { return nil }
        let parts = msgtype.dropFirst(Self.prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "video" || parts[0] == "voice",
              let outcome = Outcome(rawValue: String(parts[1])) else { return nil }
        self.init(isVideo: parts[0] == "video", outcome: outcome)
    }

    public func content(callID: String) throws -> String {
        var details: [String: Any] = ["id": callID]
        if let duration { details["duration"] = Int(duration.rounded()) }
        let content: [String: Any] = ["msgtype": msgtype, "body": body, Self.contentKey: details]
        return String(decoding: try JSONSerialization.data(withJSONObject: content, options: .sortedKeys), as: UTF8.self)
    }

    /// 从整条事件的 JSON 里读时长（秒），一天以上的不信。
    public static func duration(inEventJSON json: String) -> TimeInterval? {
        guard let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let content = event["content"] as? [String: Any], let details = content[contentKey] as? [String: Any],
              let seconds = details["duration"] as? Double, (0...86_400).contains(seconds) else { return nil }
        return seconds
    }

    private var body: String {
        let kind = isVideo ? "视频通话" : "语音通话" // l10n: 不翻
        switch outcome {
        case .answered: return duration.map { "\(kind) \(Self.clock($0))" } ?? kind
        case .missed, .cancelled, .busy: return "未接\(kind)" // l10n: 不翻
        case .declined: return "\(kind)已拒接" // l10n: 不翻
        case .failed: return "\(kind)没接通" // l10n: 不翻
        }
    }

    /// 3:05、1:02:03。
    public static func clock(_ duration: TimeInterval) -> String {
        let total = Int(max(0, duration.isFinite ? duration : 0))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    /// 气泡里写的字。`isOwn`：自己打出去的。
    public func title(isOwn: Bool, locale: Locale? = nil) -> String {
        switch outcome {
        case .answered:
            return isVideo ? localized("视频通话", locale: locale) : localized("语音通话", locale: locale)
        case .missed:
            return isOwn ? localized("对方没接", locale: locale) : localized("未接来电", locale: locale)
        case .cancelled:
            return isOwn ? localized("已取消", locale: locale) : localized("未接来电", locale: locale)
        case .busy:
            return isOwn ? localized("对方正忙", locale: locale) : localized("未接来电", locale: locale)
        case .declined:
            return isOwn ? localized("对方没接", locale: locale) : localized("已拒接", locale: locale)
        case .failed:
            return localized("没接通", locale: locale)
        }
    }

    /// 别人打来没接到的，标红。
    public func isMissed(isOwn: Bool) -> Bool {
        !isOwn && [.missed, .cancelled, .busy].contains(outcome)
    }

    /// 聊天列表里的一行；不分谁打的。
    func preview(locale: Locale?) -> String {
        isVideo ? localized("[视频通话]", locale: locale) : localized("[语音通话]", locale: locale)
    }

    /// 举报时交给服务器的说明。
    var reportText: String { "[\(body)]" }
}
