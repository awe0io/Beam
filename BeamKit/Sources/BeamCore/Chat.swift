import Foundation

/// 聊天列表里的一行。
public struct RoomSummary: Identifiable, Sendable, Equatable, Hashable {
    public enum Membership: Sendable, Equatable, Hashable {
        case joined
        /// 别人邀请我，还没接受。
        case invited
    }

    public var id: String
    public var name: String
    /// 最后一条消息的预览，比如“晚上见”“[图片]”“[文件] 合同.pdf”。
    public var preview: String?
    /// 群聊最后一条消息的发送者名字（展示“名字：消息”）。
    public var lastSenderName: String?
    /// 最后一条消息是不是自己发的（群聊里展示“你：消息”）。
    public var lastMessageIsOwn: Bool
    /// 最后一条是通话记录。
    public var lastMessageIsCall = false
    public var lastActivity: Date?
    public var unreadCount: Int
    public var isDirect: Bool
    public var membership: Membership
    /// 头像的 mxc 地址：群的头像；私聊没设群头像时用对方的头像。没有就显示名字首字。
    public var avatarURL: String?
    /// 服务器的管理房间（tuwunel 的 `#admins:服务器`）：只有管理员在里面，服务器的通知（新用户注册等，英文）
    /// 发到这里，也在这里输管理命令。不是聊天，不放聊天列表，放“我 → 高级 → 服务器管理”。
    public var isServerConsole: Bool
    /// 邀请我的人的完整 ID（`@amy:example.com`），看对方主页、拉黑用。
    public var inviterID: String?
    /// 邀请我的人的姓名。没设过、本机还不知道是 nil。
    public var inviterName: String?
    /// 已加入的私聊里对方的完整 ID（`@amy:example.com`），建群、拉人时直接列出已有好友供勾选。
    public var directUserID: String?
    /// 置顶（Matrix 的 `m.favourite` 标签，别的客户端也认）：排在“我的设备”下面、别的聊天上面。
    public var isPinned: Bool
    /// 静音（这个聊天的推送规则设成不提醒）：不推送、不弹本地通知、不算进角标，未读数变灰。
    public var isMuted: Bool
    /// 手动标成未读（`m.marked_unread`）：没有新消息也显示一个未读标记。
    public var isMarkedUnread: Bool

    public init(
        id: String, name: String, preview: String? = nil, lastSenderName: String? = nil, lastMessageIsOwn: Bool = false,
        lastActivity: Date? = nil, unreadCount: Int = 0, isDirect: Bool = false, membership: Membership = .joined,
        isServerConsole: Bool = false, inviterID: String? = nil, inviterName: String? = nil, directUserID: String? = nil,
        isPinned: Bool = false, isMuted: Bool = false, isMarkedUnread: Bool = false
    ) {
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.isMarkedUnread = isMarkedUnread
        self.inviterID = inviterID
        self.inviterName = inviterName
        self.directUserID = directUserID
        self.id = id
        self.name = name
        self.preview = preview
        self.lastSenderName = lastSenderName
        self.lastMessageIsOwn = lastMessageIsOwn
        self.lastActivity = lastActivity
        self.unreadCount = unreadCount
        self.isDirect = isDirect
        self.membership = membership
        self.isServerConsole = isServerConsole
    }

    /// 列表里算不算“有未读”：有未读消息，或者手动标成了未读（左右滑“标为未读”）。
    public var hasUnread: Bool { unreadCount > 0 || isMarkedUnread }

    /// 聊天列表的顺序：置顶的在前，其余照旧（服务器给的按最近活动排的顺序），两组内部顺序都不变。
    public static func pinnedFirst(_ rooms: [RoomSummary]) -> [RoomSummary] {
        rooms.filter(\.isPinned) + rooms.filter { !$0.isPinned }
    }

    /// tuwunel 管理房间的别名：`#admins:` + 服务器名（带端口的话连端口）。
    public static func serverConsoleAlias(userID: String) -> String? {
        guard userID.contains(":"), let server = userID.split(separator: ":", maxSplits: 1).last, !server.isEmpty else { return nil }
        return "#admins:\(server)"
    }

    /// 房间自己写的别名像管理房间（聊天列表里藏起来用）。任何房间都能把自己的别名写成这个，
    /// 所以真要当管理房间用（不加密、发管理命令）以 `ChatService.serverConsoleRoomID()` 问服务器的为准。
    public static func isServerConsoleAlias(_ alias: String?, userID: String) -> Bool {
        guard let alias, let expected = serverConsoleAlias(userID: userID) else { return false }
        return alias == expected
    }

    /// 标成已读，先在界面上生效。`activity` 是点的那一刻最后一条消息的时间：之后又来了新消息，
    /// 已读回执管不到它，未读数照服务器给的，不清零。
    public mutating func markRead(upTo activity: Date?) {
        isMarkedUnread = false
        if lastActivity == activity { unreadCount = 0 }
    }
}

/// 没起名字的会话（私聊、建群时没填群名）显示的名字：用里面别人的姓名拼。
///
/// SDK 也会算一个，但写死了英文，有人还没接受邀请时还数错：“小红, and 2 others”（其实一共就拉了两个人）、“2 people”、
/// “Empty Room (was 小明)”（matrix-sdk-base 的 display_name.rs），不用它的。
public enum UnnamedChat {
    /// 最多写出几个人的姓名，再多写“等几人”。
    static let maxNames = 4

    /// - names: 知道姓名的人（不算自己）。一个都不知道是 nil。
    /// - others: 除自己以外一共几个人，可能比 `names` 多（还没拿全）。
    public static func title(names: [String], others: Int, locale: Locale? = nil) -> String? {
        guard !names.isEmpty else { return nil }
        let others = max(others, names.count)
        let shown = names.prefix(maxNames).joined(separator: localized("、", locale: locale))
        // 写全了就只写名字；没写全的写一共几人，和群聊详情里一样连自己也算上。
        return names.count == others && others <= maxNames
            ? shown : localized("\(shown) 等 \(others + 1) 人", locale: locale)
    }
}

/// 从已加入的私聊里提取出的好友（建群、拉人时直接勾选，不用凭记忆手敲账户 ID）。
public struct DirectContact: Identifiable, Hashable, Sendable {
    public let user: MatrixUserID
    public let name: String
    public var id: String { user.description }

    public init(user: MatrixUserID, name: String) {
        self.user = user
        self.name = name
    }

    /// 保持聊天列表的最近活跃顺序，按完整用户 ID 去重。
    public static func from(rooms: [RoomSummary]) -> [DirectContact] {
        var seen: Set<String> = []
        var result: [DirectContact] = []
        for room in rooms where room.isDirect && room.membership == .joined && !room.isServerConsole {
            guard let raw = room.directUserID, let user = MatrixUserID(raw), seen.insert(user.description).inserted else {
                continue
            }
            let trimmed = room.name.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(DirectContact(user: user, name: trimmed.isEmpty ? user.localpart : trimmed))
        }
        return result
    }
}

/// 会话里的一条消息。
public struct ChatMessage: Identifiable, Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        case text(String)
        /// 照片、视频、文件、语音。原文件，不压缩。
        case attachment(Attachment)
        /// 分享的位置。
        case location(SharedLocation)
        case poll(Poll)
        /// 打过的一次语音、视频通话。
        case call(CallRecord)
        /// 收到了但解不开（缺密钥）。
        case undecryptable
        /// 撤回了的消息（自己或对方撤回）。
        case redacted
        /// Beam 还显示不了的消息（别的客户端发的贴纸这类）：界面上的一句说明（跟界面语言，比如“贴纸”/“Sticker”），
        /// 和举报时交给服务器的固定中文说明（`report`，不随语言变）。
        case unsupported(String, report: String)
    }

    /// 这条消息回复的是哪条：发的人和那条的一行预览。
    public struct Reply: Sendable, Equatable, Hashable {
        public var senderName: String
        public var preview: String

        public init(senderName: String, preview: String) {
            self.senderName = senderName
            self.preview = preview
        }
    }

    public enum AttachmentKind: Sendable, Equatable, Hashable {
        case image, video, audio, file
    }

    public enum SendState: Sendable, Equatable, Hashable {
        /// 还在发；带文件时有上传进度（0…1）。
        case sending(progress: Double?)
        case sent
        /// 没发出去。`reason` 是给人看的原因；`canRetry` 为 false 时只能删掉（比如要发的文件已经不在了）。
        case failed(reason: String, canRetry: Bool)
    }

    /// 时间线里稳定的 ID（本地回显和服务器回执是同一个）。
    public var id: String
    public var senderID: String
    public var senderName: String
    public var isOwn: Bool
    public var kind: Kind
    public var date: Date
    public var sendState: SendState
    /// 回复的那条（没有就是 nil）。
    public var replyTo: Reply?
    /// 已经到了服务器（有事件 ID）：才能回复、撤回、举报。
    public var isOnServer: Bool
    /// 改过（气泡下面写“已编辑”）。
    public var isEdited = false
    /// 最近一次修改服务器没收下（排进队列以后才失败的，比如权限变了）：气泡下面标红，长按能再改一次。
    public var editFailed = false
    /// 自己发的文字、SDK 说还能改：长按菜单里有“编辑”。
    public var canEdit = false
    /// 带格式的字（粗体、链接这些）；普通文字是 nil，照 `kind` 里的显示。
    public var formatted: FormattedText?
    /// 表情回应，按第一次出现的先后。
    public var reactions: [Reaction] = []
    /// 读到这一条为止的别人（读回执挂在每个人读到的最新一条上，不含自己）。
    public var readBy: Set<String> = []

    /// 自己最后一条发到服务器的消息读到了没有：那条和它后面的消息上，别人的读回执合起来有几个人。
    /// 没有自己发的、最后一条还没到服务器（还在发、发失败）时是 nil，气泡下面不写。
    /// Matrix 没有“送达”回执，读的人数是 0 就是“已发送”。
    public static func readStatus(of messages: [ChatMessage]) -> (messageID: String, readers: Int)? {
        guard let index = messages.lastIndex(where: { $0.isOwn }), messages[index].isOnServer,
              case .sent = messages[index].sendState else { return nil }
        let readers = messages[index...].reduce(into: Set<String>()) { $0.formUnion($1.readBy) }
        return (messages[index].id, readers.count)
    }

    /// 一种表情回应：表情、几个人点了、有没有自己（自己点过的再点一下就撤掉）。
    public struct Reaction: Sendable, Equatable, Hashable, Identifiable {
        public var key: String
        public var count: Int
        public var includesMe: Bool
        public var id: String { key }

        public init(key: String, count: Int, includesMe: Bool) {
            self.key = key
            self.count = count
            self.includesMe = includesMe
        }
    }

    /// 长按菜单里那一排常用表情。
    public static let quickReactions = ["👍", "❤️", "😂", "🙏"]

    public init(
        id: String, senderID: String, senderName: String, isOwn: Bool,
        kind: Kind, date: Date, sendState: SendState = .sent, replyTo: Reply? = nil, isOnServer: Bool = true
    ) {
        self.replyTo = replyTo
        self.isOnServer = isOnServer
        self.id = id
        self.senderID = senderID
        self.senderName = senderName
        self.isOwn = isOwn
        self.kind = kind
        self.date = date
        self.sendState = sendState
    }

    /// 聊天列表里的一行预览。
    public var preview: String {
        Self.preview(of: kind)
    }

    public static func preview(of kind: Kind, locale: Locale? = nil) -> String {
        switch kind {
        case .text(let body):
            return body
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .attachment(let attachment):
            let label = attachment.kind.label(locale: locale)
            switch attachment.kind {
            case .image, .video, .audio:
                return label
            case .file:
                let name = attachment.filename.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? label : "\(label) \(name)"
            }
        case .location:
            return localized("[位置]", locale: locale)
        case .poll(let poll):
            return localized("[投票] \(poll.question)", locale: locale)
        case .call(let record):
            return record.preview(locale: locale)
        case .undecryptable:
            return localized("无法解密的消息", locale: locale)
        case .redacted:
            return localized("消息已撤回", locale: locale)
        case .unsupported(let what, _):
            return "[\(what)]"
        }
    }

    /// 举报时附给管理员的内容：文字消息是原文，别的写一句固定的中文（举报理由的格式固定，不随举报人的语言变，
    /// 见 docs/ARCHITECTURE.md“本地化”）。
    public var reportContent: String {
        switch kind {
        case .text(let body): body
        case .attachment(let attachment):
            switch attachment.kind {
            case .image: "[图片] \(attachment.filename)" // l10n: 不翻
            case .video: "[视频] \(attachment.filename)" // l10n: 不翻
            case .audio: "[语音] \(attachment.filename)" // l10n: 不翻
            case .file: "[文件] \(attachment.filename)" // l10n: 不翻
            }
        case .location(let location): "[位置] \(location.coordinateText)" // l10n: 不翻
        case .poll(let poll):
            "[投票] \(poll.question)：\(poll.options.map(\.text).joined(separator: "、"))" // l10n: 不翻
        case .call(let record): record.reportText
        case .undecryptable: "无法解密的消息" // l10n: 不翻
        case .redacted: "消息已撤回" // l10n: 不翻
        case .unsupported(_, let report): "[\(report)]"
        }
    }
}

/// 位置消息（`m.location`）：坐标从 geo URI（RFC 5870，比如 `geo:30.72,111.30;u=9.1`）里读，
/// 只在本机显示坐标，不请求地图；点了才交给“地图”打开。
public struct SharedLocation: Sendable, Equatable, Hashable {
    public var latitude: Double
    public var longitude: Double
    /// 发的人写的说明（地点名），没有就是 nil。
    public var title: String?

    public init(latitude: Double, longitude: Double, title: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.title = title
    }

    /// 读不出坐标（不是 geo URI、数不对、超出范围）就是 nil。
    public init?(geoURI: String, title: String? = nil) {
        let trimmed = geoURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("geo:") else { return nil }
        let coordinates = trimmed.dropFirst(4).prefix { $0 != ";" && $0 != "?" }
        let parts = coordinates.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let latitude = Double(parts[0]), let longitude = Double(parts[1]),
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        let note = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = note?.isEmpty == false ? note : nil
    }

    /// 发出去的 geo URI，带精度（米）时写 `;u=`。
    public func geoURI(accuracy: Double? = nil) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        let point = String(format: "geo:%.6f,%.6f", locale: posix, latitude, longitude)
        guard let accuracy, accuracy > 0, accuracy.isFinite else { return point }
        return point + String(format: ";u=%.0f", locale: posix, accuracy.rounded(.up))
    }

    /// “30.72281, 111.30551”：小数点后 5 位（约 1 米），不随界面语言变。
    public var coordinateText: String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    }

    /// 在“地图”App 里打开这个点（`maps:`，两个平台都认；不用 https 的地图链接，
    /// 不然会被会话页的应用内浏览器接走，打开的是网页版）。
    public var mapsURL: URL {
        var components = URLComponents()
        var items = [URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude))]
        if let title { items.append(URLQueryItem(name: "q", value: title)) }
        components.queryItems = items
        let query = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return URL(string: "maps://?" + query)!
    }
}

/// 消息里的附件（收到的或自己发的）。
public struct Attachment: Sendable, Equatable, Hashable {
    public var kind: ChatMessage.AttachmentKind
    public var filename: String
    public var mimeType: String?
    public var size: Int64?
    public var width: Int?
    public var height: Int?
    public var duration: TimeInterval?
    /// SDK 的媒体来源（JSON，含加密密钥），下载时交回给 SDK。
    public var source: String
    /// 实况照片配对的视频（只有 Beam 发的实况照片有，见 `LivePhotoContent`）。
    public var livePhotoVideo: LivePhotoVideo?
    /// 预览小图的媒体来源（JSON），照片、视频才有；旧消息和别的客户端发的可能没有。
    public var thumbnailSource: String?
    /// 语音消息的波形（0…1，可能是空的）；普通音频文件是 nil。
    public var waveform: [Float]?

    public init(
        kind: ChatMessage.AttachmentKind, filename: String, mimeType: String? = nil, size: Int64? = nil,
        width: Int? = nil, height: Int? = nil, duration: TimeInterval? = nil, source: String,
        livePhotoVideo: LivePhotoVideo? = nil, thumbnailSource: String? = nil, waveform: [Float]? = nil
    ) {
        self.waveform = waveform
        self.thumbnailSource = thumbnailSource
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.width = width
        self.height = height
        self.duration = duration
        self.source = source
        self.livePhotoVideo = livePhotoVideo
    }

    public var isVoiceMessage: Bool { kind == .audio && waveform != nil }

    /// 能不能直接显示成图片（气泡里的画面、文件库的格子）：照片用小图或原图；视频只有带预览小图才行，
    /// 没有小图的视频（旧消息、别的客户端发的）不能拿原视频当图片下（最大 100 MiB），显示成视频占位，点开再下。
    public var hasImagePreview: Bool {
        switch kind {
        case .image: true
        case .video: thumbnailSource != nil
        default: false
        }
    }

    /// 气泡里显示图片的宽高比（高 / 宽），不知道就当 3:4。限制在 1:3 到 3:1 之间。
    public var aspectRatio: Double {
        guard let width, let height, width > 0, height > 0 else { return 0.75 }
        return min(3, max(1.0 / 3, Double(height) / Double(width)))
    }
}

/// 要发出去的本机文件（已经拷到 App 自己的临时目录）。
public struct OutgoingFile: Sendable, Equatable {
    public var url: URL
    public var kind: ChatMessage.AttachmentKind
    public var filename: String
    public var mimeType: String?
    public var size: Int64?
    public var width: Int?
    public var height: Int?
    public var duration: TimeInterval?
    /// 实况照片配对的视频（.mov），和照片一起发。
    public var livePhotoVideo: URL?
    /// 录的语音消息的波形（0…1）；别的文件是 nil。
    public var waveform: [Float]?

    public init(
        url: URL, kind: ChatMessage.AttachmentKind, filename: String, mimeType: String? = nil, size: Int64? = nil,
        width: Int? = nil, height: Int? = nil, duration: TimeInterval? = nil, livePhotoVideo: URL? = nil,
        waveform: [Float]? = nil
    ) {
        self.waveform = waveform
        self.livePhotoVideo = livePhotoVideo
        self.url = url
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.width = width
        self.height = height
        self.duration = duration
    }
}

extension ChatMessage.AttachmentKind {
    func label(locale: Locale? = nil) -> String {
        switch self {
        case .image: localized("[图片]", locale: locale)
        case .video: localized("[视频]", locale: locale)
        case .audio: localized("[语音]", locale: locale)
        case .file: localized("[文件]", locale: locale)
        }
    }
}

/// Matrix SDK 推来的列表增量（聊天列表、时间线都是这种），和 SDK 的 diff 一一对应，
/// 这样增量逻辑能在没有 SDK 的地方测试。
public enum ListDiff<Element> {
    case append([Element])
    case clear
    case pushFront(Element)
    case pushBack(Element)
    case popFront
    case popBack
    case insert(Int, Element)
    case set(Int, Element)
    case remove(Int)
    case truncate(Int)
    case reset([Element])
}

extension ListDiff {
    /// 换一种元素：只对这条增量自己带的元素（追加、插入、替换的那几个）调 `transform`，
    /// 不碰列表里原有的。两份列表（原始条目、换算后的）应用同一串增量，下标始终对得上。
    public func map<T>(_ transform: (Element) throws -> T) rethrows -> ListDiff<T> {
        switch self {
        case .append(let values): return try .append(values.map(transform))
        case .clear: return .clear
        case .pushFront(let value): return try .pushFront(transform(value))
        case .pushBack(let value): return try .pushBack(transform(value))
        case .popFront: return .popFront
        case .popBack: return .popBack
        case .insert(let index, let value): return try .insert(index, transform(value))
        case .set(let index, let value): return try .set(index, transform(value))
        case .remove(let index): return .remove(index)
        case .truncate(let length): return .truncate(length)
        case .reset(let values): return try .reset(values.map(transform))
        }
    }
}

extension ListDiff {
    /// `map` 的异步版（换算要等 SDK 的时候用）：同样只换算这条增量自己带的元素，按顺序一个个等。
    public func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> ListDiff<T> {
        switch self {
        case .append(let values):
            var mapped: [T] = []
            for value in values { mapped.append(try await transform(value)) }
            return .append(mapped)
        case .clear: return .clear
        case .pushFront(let value): return try await .pushFront(transform(value))
        case .pushBack(let value): return try await .pushBack(transform(value))
        case .popFront: return .popFront
        case .popBack: return .popBack
        case .insert(let index, let value): return try await .insert(index, transform(value))
        case .set(let index, let value): return try await .set(index, transform(value))
        case .remove(let index): return .remove(index)
        case .truncate(let length): return .truncate(length)
        case .reset(let values):
            var mapped: [T] = []
            for value in values { mapped.append(try await transform(value)) }
            return .reset(mapped)
        }
    }
}

extension Array {
    /// 按顺序应用一批增量。下标越界的那条跳过（SDK 不该发这种，发了也别崩）。
    public mutating func apply(_ diffs: [ListDiff<Element>]) {
        for diff in diffs { apply(diff) }
    }

    public mutating func apply(_ diff: ListDiff<Element>) {
        switch diff {
        case .append(let values): append(contentsOf: values)
        case .clear: removeAll()
        case .pushFront(let value): insert(value, at: 0)
        case .pushBack(let value): append(value)
        case .popFront: if !isEmpty { removeFirst() }
        case .popBack: if !isEmpty { removeLast() }
        case .insert(let index, let value): if index >= 0, index <= count { insert(value, at: index) }
        case .set(let index, let value): if indices.contains(index) { self[index] = value }
        case .remove(let index): if indices.contains(index) { remove(at: index) }
        case .truncate(let length): if length >= 0, length < count { removeLast(count - length) }
        case .reset(let values): self = values
        }
    }
}

/// 重置加密身份前，服务器要怎么确认是本人。
public enum IdentityResetAuth: Sendable, Equatable {
    /// 不用确认。
    case none
    /// 输登录密码。
    case password
    /// 在浏览器里批准（扫码登录的设备没有密码）。
    case browser(URL)
}

public enum ChatServiceError: Error, Sendable, Equatable {
    /// 这台设备上还不能聊天（Mac 版还没有 Matrix SDK）。
    case unavailable
    /// 没有这个用户。
    case userNotFound
    /// 不能和自己开私聊（自己的设备之间用“我的设备”）。
    case cannotChatWithSelf
    case roomNotFound
    /// 输入的聊天恢复密码不对。
    case wrongRecoveryKey
    /// 要取消的消息已经发出去了（取消晚了一步）。
    case alreadySent
    /// 服务器或 SDK 的错误，已经是能给人看的话。
    case failed(String)
}

extension ChatServiceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unavailable: localized("这台设备上暂时不能聊天")
        case .userNotFound: localized("找不到这个用户，检查一下账户 ID")
        case .cannotChatWithSelf: localized("这是你自己，自己的设备之间用“我的设备”互传")
        case .roomNotFound: localized("找不到这个聊天")
        case .wrongRecoveryKey: localized("没找回来，通行密钥与当前加密备份不匹配，请重试或在已登录的其他设备上验证")
        case .alreadySent: localized("已经发出去了，没能取消")
        case .failed(let message): message
        }
    }
}

/// 聊天恢复密码（Matrix 的恢复密钥 + 服务器上的密钥备份）的状态。
public enum RecoveryStatus: Sendable, Equatable {
    /// 还不知道（刚启动、还在和服务器核对，或断网）。
    case unknown
    /// 已开启，这台设备也拿到了全部钥匙。
    case enabled
    /// 没开启：换手机或重装后会看不到以前的消息。
    case disabled
    /// 这个账号开过，但这台设备还没输入恢复密码，以前的消息解不开。
    case needsRecoveryKey
}

/// 同步的连接状态。
public enum SyncStatus: Sendable, Equatable {
    /// 正在连（刚启动、重连中）。
    case connecting
    /// 连上了。
    case online
    /// 连不上（断网、服务器挂了），SDK 会自己等网络回来再连。
    case offline
}

/// 会话页标题下面的连接状态（Gemini 优化审查：断网时停在会话里看不出来）。
public enum ConnectionNotice {
    /// 连得上是 nil，照常显示原来的副标题。手机没网优先说没网（连服务器自然也连不上）。
    /// - Parameter sync: 聊天服务报的同步状态；还没报过（刚启动）是 nil，不算断。
    public static func subtitle(networkAvailable: Bool, sync: SyncStatus?, locale: Locale? = nil) -> String? {
        if !networkAvailable { return localized("没有网络", locale: locale) }
        if sync == .offline { return localized("没连上服务器，正在重试", locale: locale) }
        return nil
    }
}

/// 退出登录前要不要提醒。
public enum SignOutRisk: Sendable, Equatable {
    /// 放心退。
    case none
    /// 这是最后一台登录着的设备，又没开聊天恢复密码：退了以前的消息就再也看不到了。
    case losesHistory
    /// 没开聊天恢复密码，还有别的设备登录着：那些设备不一定有这台的钥匙（比如这台收的消息另一台没解开过），
    /// 退了这台上的一些消息可能就看不到了（#118：原来只看是不是最后一台，别的设备在就放行）。
    case noRecovery
    /// 问不到服务器，不知道是不是最后一台。
    case unknown
    /// 刚给的恢复密码用户还没点“已经存好”。
    case unsavedRecoveryKey
    /// 开了恢复密码，但这台设备上还有钥匙没传上去（没网或等超时了）。
    case backupNotUploaded
}

/// 自己的资料：姓名和头像（头像是已经下载好的图片数据）。
public struct OwnProfile: Sendable, Equatable {
    public var displayName: String?
    public var avatar: Data?

    public init(displayName: String? = nil, avatar: Data? = nil) {
        self.displayName = displayName
        self.avatar = avatar
    }
}

/// 打开的一个会话。用完调 `close()`。
public protocol ChatRoom: AnyObject, Sendable {
    var id: String { get }
    /// 消息从旧到新，每次有变化推一整份。
    func messages() -> AsyncStream<[ChatMessage]>
    /// “我的设备”或私聊里出现了不该有的人时的一句警告（nil 是正常）。有警告时不让发。
    func membershipWarning() -> AsyncStream<String?>
    /// 加密身份变了、还没确认的人（好友换了手机或重装）。有的话 SDK 不往这个会话发，
    /// 界面顶上说明，用户确认后继续（docs/M2.md §2.3）。
    func identityChanges() -> AsyncStream<[IdentityChange]>
    /// 确认是本人换了设备（可以一次确认几个人）：记住新身份；都确认完了自动重发卡住的消息、重新打开发送。
    /// 传界面上显示的那几条（带 `round`）：之后对方又变了（round 不一样）就不认，让用户再确认一次。
    func acceptIdentityChanges(_ changes: [IdentityChange]) async throws
    func send(text: String) async throws
    /// 发可能带格式的字；`messageID` 是在回复的那条（`ChatMessage.id`），不是回复就是 nil。
    func send(text: FormattedText, replyingTo messageID: String?) async throws
    /// 改自己发的一条文字（`ChatMessage.canEdit`）。
    func edit(messageID: String, text: FormattedText) async throws
    /// 上次改没改成（`ChatMessage.editFailed`）的那条再改一次：`text` 是 nil 就按原样重发卡住的那次修改，
    /// 否则先扔掉卡住的那次再按新的字改。改失败时 SDK 在本机已经把气泡换成新字了，
    /// 所以“和气泡上一样”不代表没改，不能当成没改动直接收起（第二轮审查）。
    func retryEdit(messageID: String, text: FormattedText?) async throws
    /// 发一个位置。`accuracy` 是精度（米）。
    func send(location: SharedLocation, accuracy: Double?, replyingTo messageID: String?) async throws
    func send(poll: PollDraft) async throws
    /// 投票：`optionIDs` 是现在选着的全部选项，空的就是撤掉自己的票。
    func vote(messageID: String, optionIDs: [String]) async throws
    /// 结束自己发起的投票，不能再打开。
    func endPoll(messageID: String) async throws
    /// 点一个表情回应：没点过就加上，点过就撤掉。
    func toggleReaction(_ key: String, messageID: String) async throws
    /// 撤回一条消息（自己的；对方看到“消息已撤回”）。
    func redact(messageID: String) async throws
    /// 举报一条消息。内容是端到端加密的，服务器看不到，所以把能给的明文（文字消息的内容）写进理由里。
    func report(messageID: String, reason: String) async throws
    /// 服务器允许的单个文件上限（字节），问不到是 nil。
    func uploadLimit() async -> Int64?
    /// 发原文件（不压缩）。超过服务器上限时报错。`replyingTo` 是在回复的那条（`ChatMessage.id`），不是回复就是 nil。
    func send(file: OutgoingFile, replyingTo messageID: String?) async throws
    /// 重发一条没发出去的消息（同时重新打开这个会话的发送，断网失败后 SDK 会把它停掉）。
    func retrySend(messageID: String) async throws
    /// 删掉一条没发出去的消息（不再发）。已经发出去了（取消晚了）抛 `.alreadySent`。
    func discardUnsent(messageID: String) async throws
    /// 下载附件的原文件到本机，返回文件地址（下过的直接用缓存）。`progress` 报 0…1（下过的不报）。
    func download(_ attachment: Attachment, progress: (@Sendable (Double) -> Void)?) async throws -> URL
    /// 气泡里显示的图：有预览小图就下小图，没有（旧消息）才下原图。
    func imageData(for attachment: Attachment) async throws -> Data
    /// 往前加载更早的消息。返回 true 表示已经到最早了。
    func loadOlder() async throws -> Bool
    /// 把最新的消息标为已读。没发成（断网）返回 false，界面下次再发。
    /// - Parameter publicly: false 发私有回执：只有自己的设备同步已读，别人看不到（“我 → 高级 → 发送已读回执”关掉时）。
    func markAsRead(publicly: Bool) async -> Bool
    func close()
}

public extension ChatRoom {
    func download(_ attachment: Attachment) async throws -> URL {
        try await download(attachment, progress: nil)
    }
}

/// 会话里有人的加密身份变了。
public struct IdentityChange: Sendable, Equatable, Identifiable {
    public let userID: String
    /// 显示名，没有就是用户 ID。
    public let name: String
    /// 第几次变化（服务内部编号）。确认时带回去，核对是不是用户看到的那一次（#118）。
    public let round: Int
    public var id: String { userID }

    public init(userID: String, name: String, round: Int = 0) {
        self.userID = userID
        self.name = name
        self.round = round
    }
}

/// 登录之后的聊天：同步、聊天列表、会话、私聊、“我的设备”。
/// 实现是 BeamMatrix 的 `MatrixChatService`（iOS 和 Mac）；UI 测试用 `UnavailableChatService`。
public protocol ChatService: AnyObject, Sendable {
    /// 恢复登录、开始同步。可以重复调。
    func start() async throws
    /// 用户要马上重连（聊天列表下拉）：不等退避（断开后的重试间隔会一路加到 60 秒），现在就再试一次。
    func reconnect() async
    /// 停止同步（退到后台、退出登录前）。
    func stop() async
    /// 退到后台：停同步，等正在发的发完，再放开 SDK 和数据库（共享容器里的库挂起时拿着文件锁，系统会杀掉 App）。
    /// 回到前台 `start()` 重建；打开着的会话的消息流会结束，界面重新打开。没有共享容器时和 `stop()` 一样。
    func suspend() async
    /// 注册推送（docs/M4.md“推送”）：每次启动调一次，同一个 pushkey + appID 重复注册是覆盖，不会多出一条。
    func registerPush(_ registration: PushRegistration) async throws
    /// 删掉一条推送注册（退出登录、token 换了、换了推送环境）。
    func unregisterPush(pushkey: String, appID: String) async throws
    /// 停止同步并删掉这个账号在本机的聊天数据库（退出登录时）。
    func wipe() async
    /// 停止同步、放开数据库，但不删（软退出后重新输入密码前，换新令牌要重建服务）。之后还能 `wipe()`。
    func close() async
    /// 服务器说令牌不认了（SDK 推的）：true 是软退出（重新输入密码就能接着用），false 是彻底失效。
    func authErrors() -> AsyncStream<Bool>
    /// 同步连上了没有（聊天页顶部的“没连上服务器”看它）。
    func syncStatus() -> AsyncStream<SyncStatus>
    /// 聊天列表（不含“我的设备”），按最近活动排，每次有变化推一整份。
    func rooms() -> AsyncStream<[RoomSummary]>
    /// 聊天列表一页一页地给（很多会话时），滑到底时要下一页。
    func loadMoreRooms() async
    func open(roomID: String) async throws -> any ChatRoom
    /// 打开服务器的管理房间：不开启加密（tuwunel 禁止管理房间加密，管理命令也只认明文）。
    /// 只认 `serverConsoleRoomID()` 问出来的那个房间，别的房间照样走 `open`（必须加密）。
    func openServerConsole(roomID: String) async throws -> any ChatRoom
    /// 管理房间的真实 ID：问服务器 `#admins:自己的服务器` 指向哪个房间（只有服务器自己能设这个别名），
    /// 而且自己已经加入。不是管理员、问不到（断网）都是 nil。不能只信房间自己写的别名，谁都能写成这个。
    func serverConsoleRoomID() async -> String?
    /// 只看这个会话里的照片、视频、文件和语音（“照片和文件”页用）：只读，不改加密、不碰发送队列。
    func openMedia(roomID: String) async throws -> any ChatRoom
    /// 和某人的私聊：已有就用那个，没有就建一个加密的并邀请对方。返回会话 ID。
    func directChat(with user: MatrixUserID) async throws -> String
    /// “我的设备”会话（只有自己的加密会话），第一次用时建。返回会话 ID。
    func myDevicesRoom() async throws -> String
    /// 查这个人在不在、叫什么（建群加人时当场核对）。找不到抛 `userNotFound`。
    func displayName(of user: MatrixUserID) async throws -> String
    /// 建一个加密群聊并邀请这些人（不能有自己）。名字是 nil 时各家客户端按成员名字显示。返回会话 ID。
    func createGroup(name: String?, members: [MatrixUserID]) async throws -> String
    /// 把这些人邀请进一个群聊（聊天详情里“邀请成员”），返回没邀请成的人。私聊、“我的设备”不能加人。
    func invite(_ users: [MatrixUserID], to roomID: String) async throws -> [MatrixUserID]
    func acceptInvite(roomID: String) async throws
    func declineInvite(roomID: String) async throws
    /// 自己的姓名和头像，变了就推一份新的。
    func ownProfile() -> AsyncStream<OwnProfile>
    func setDisplayName(_ name: String) async throws
    /// 上传新头像（已经缩好的 JPEG / PNG）。
    func setAvatar(_ data: Data, mimeType: String) async throws
    /// 别人或群的头像缩略图（`RoomSummary.avatarURL`），下不下来是 nil。下过的 SDK 存在本机加密库里。
    func avatarThumbnail(_ url: String) async -> Data?
    /// 下载过的附件原文件占了多少字节（“我 → 清理附件缓存”）。
    func attachmentCacheSize() async -> Int64
    /// 删掉下载过的附件原文件；聊天记录不动，再点开会重新下。
    func clearAttachmentCache() async
    /// 会话详情：成员、私聊对方的完整 ID、是否加密。
    func roomDetails(roomID: String) async throws -> RoomDetails
    /// 改群名（`RoomDetails.canRename` 才行）。
    func renameRoom(roomID: String, to name: String) async throws
    /// 退出会话并从列表里删掉（私聊对方那边还在）。
    func leave(roomID: String) async throws
    /// 置顶 / 取消置顶（聊天列表左右滑）。
    func setPinned(roomID: String, _ pinned: Bool) async throws
    /// 静音 / 取消静音：改这个聊天的推送规则（服务器不再推送），别的设备也跟着静音。
    func setMuted(roomID: String, _ muted: Bool) async throws
    /// 标为已读（发已读回执、清掉“标为未读”；`publicly` 同会话里的已读回执设置）/ 标为未读。
    func setRead(roomID: String, _ read: Bool, publicly: Bool) async throws
    /// 拉黑：服务器不再把对方的消息和邀请发给我（Matrix 的忽略用户），已有的消息也看不到了。
    func block(userID: String) async throws
    func unblock(userID: String) async throws
    /// 拉黑了的人（直接问服务器）。问不到就抛错，别当成“一个都没有”。
    func blockedUsers() async throws -> [String]
    /// 举报一个人（发给服务器管理员）。
    func report(userID: String, reason: String) async throws
    /// 举报整个会话（群聊）。
    func report(roomID: String, reason: String) async throws

    // 聊天恢复密码

    /// 恢复密码的状态，变了就推一份新的。
    func recoveryStatus() -> AsyncStream<RecoveryStatus>
    /// 开启：生成恢复密码，把以前消息的钥匙备份到服务器。返回恢复密码（只有这一次能看到）。
    func enableRecovery() async throws -> String
    /// 换一个新的恢复密码（旧的作废），返回新的。
    func resetRecoveryKey() async throws -> String
    /// 在这台设备上输入恢复密码，解开以前的消息。
    func recover(with key: String) async throws
    /// 忘了恢复密码：开始重置加密身份（以前的加密消息在这台设备上再也解不开）。返回要怎么确认是本人。
    func startIdentityReset() async throws -> IdentityResetAuth
    /// 确认是本人后重置（`password` 只在要登录密码时给）；`enableRecovery` 为 true 时顺便开启新备份并返回内存密钥，
    /// 不支持通行密钥的平台传 false，只重置加密身份不遗留待保存密钥。
    func finishIdentityReset(password: String?, enableRecovery: Bool) async throws -> String?
    /// 不重置了。
    func cancelIdentityReset() async
    /// 退出前看看会不会丢聊天记录。
    func signOutRisk() async -> SignOutRisk
    /// 退出前等还没传完的钥匙传上去（最多等 `timeout`）。传完了（或没开恢复密码、没什么要传）返回 true。
    func finishBackupUpload(timeout: Duration) async -> Bool
    /// 扫到电脑上的登录二维码（`QRPayload.decode` 取出的字节）后，给电脑授权登录。
    /// 二维码不对抛 `QRLoginError.notLoginCode`。
    func grantQRLogin(_ qrCode: Data) async throws -> any QRGrant

    // 设备验证（见 Verification.swift）
    /// 这台设备验证了没有：先报一次现在的，之后跟着变。
    func deviceVerification() -> AsyncStream<DeviceVerification>
    /// 验证过程中的事（收到请求、表情、完成、取消）。
    func verificationEvents() -> AsyncStream<VerificationEvent>
    /// 这个账号还有别的设备能用来验证这台。nil：没查成（断网之类），不等于没有。
    func canVerifyWithOtherDevice() async -> Bool?
    /// 请自己的其他设备来验证这台。
    func requestVerification() async throws
    /// 向好友发起身份验证（比对 7 个表情）。这台设备自己必须先已验证。
    func requestUserVerification(userID: String) async throws
    /// 接受另一台设备发来的请求，开始比对。
    func acceptVerification(_ request: VerificationRequest) async throws
    /// 拒绝另一台设备发来的请求（不是本人的设备），对方马上知道。
    func declineVerification(_ request: VerificationRequest) async
    /// 两边的表情一样（true）还是不一样（false）。
    func confirmVerification(matches: Bool) async throws
    /// 中途放弃，免得对方干等到超时。
    func cancelVerification() async

    /// 服务器的账号管理网页上“移除这台设备”的地址：服务器不收密码确认时，到网页上去移除。没有是 nil。
    func deviceRemovalURL(_ deviceID: String) async -> URL?
    /// 账号管理网页上“注销账号”的地址：扫码登录的账号没有密码、服务器也不收密码确认时，到网页上注销
    /// （App Store 5.1.1(v)，第二轮审查）。没有是 nil。
    func accountDeactivationURL() async -> URL?
}

/// UI 测试（演示账号）用：列表是空的，打开会话报“暂时不能聊天”。
public final class UnavailableChatService: ChatService {
    public init() {}

    public func start() async throws {}
    public func reconnect() async {}
    public func stop() async {}
    public func suspend() async {}
    public func registerPush(_ registration: PushRegistration) async throws {}
    public func unregisterPush(pushkey: String, appID: String) async throws {}
    public func wipe() async {}

    public func loadMoreRooms() async {}

    public func rooms() -> AsyncStream<[RoomSummary]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    public func open(roomID: String) async throws -> any ChatRoom { throw ChatServiceError.unavailable }
    public func openServerConsole(roomID: String) async throws -> any ChatRoom { throw ChatServiceError.unavailable }
    public func serverConsoleRoomID() async -> String? { nil }
    public func openMedia(roomID: String) async throws -> any ChatRoom { throw ChatServiceError.unavailable }
    public func directChat(with user: MatrixUserID) async throws -> String { throw ChatServiceError.unavailable }
    public func myDevicesRoom() async throws -> String { throw ChatServiceError.unavailable }
    public func displayName(of user: MatrixUserID) async throws -> String { throw ChatServiceError.unavailable }
    public func createGroup(name: String?, members: [MatrixUserID]) async throws -> String { throw ChatServiceError.unavailable }
    public func invite(_ users: [MatrixUserID], to roomID: String) async throws -> [MatrixUserID] { throw ChatServiceError.unavailable }
    public func acceptInvite(roomID: String) async throws { throw ChatServiceError.unavailable }
    public func declineInvite(roomID: String) async throws { throw ChatServiceError.unavailable }

    public func ownProfile() -> AsyncStream<OwnProfile> {
        AsyncStream { $0.finish() }
    }

    public func setDisplayName(_ name: String) async throws { throw ChatServiceError.unavailable }
    public func setAvatar(_ data: Data, mimeType: String) async throws { throw ChatServiceError.unavailable }
    public func avatarThumbnail(_ url: String) async -> Data? { nil }
    public func attachmentCacheSize() async -> Int64 { 0 }
    public func clearAttachmentCache() async {}
    public func roomDetails(roomID: String) async throws -> RoomDetails { throw ChatServiceError.unavailable }
    public func renameRoom(roomID: String, to name: String) async throws { throw ChatServiceError.unavailable }
    public func leave(roomID: String) async throws { throw ChatServiceError.unavailable }
    public func setPinned(roomID: String, _ pinned: Bool) async throws { throw ChatServiceError.unavailable }
    public func setMuted(roomID: String, _ muted: Bool) async throws { throw ChatServiceError.unavailable }
    public func setRead(roomID: String, _ read: Bool, publicly: Bool) async throws { throw ChatServiceError.unavailable }
    public func block(userID: String) async throws { throw ChatServiceError.unavailable }
    public func unblock(userID: String) async throws { throw ChatServiceError.unavailable }
    public func blockedUsers() async throws -> [String] { [] }
    public func report(userID: String, reason: String) async throws { throw ChatServiceError.unavailable }
    public func report(roomID: String, reason: String) async throws { throw ChatServiceError.unavailable }

    public func recoveryStatus() -> AsyncStream<RecoveryStatus> {
        AsyncStream { $0.finish() }
    }

    public func close() async {}

    public func syncStatus() -> AsyncStream<SyncStatus> {
        AsyncStream { $0.finish() }
    }

    public func authErrors() -> AsyncStream<Bool> {
        AsyncStream { $0.finish() }
    }

    public func enableRecovery() async throws -> String { throw ChatServiceError.unavailable }
    public func resetRecoveryKey() async throws -> String { throw ChatServiceError.unavailable }
    public func recover(with key: String) async throws { throw ChatServiceError.unavailable }
    public func startIdentityReset() async throws -> IdentityResetAuth { throw ChatServiceError.unavailable }
    public func finishIdentityReset(password: String?, enableRecovery: Bool) async throws -> String? { throw ChatServiceError.unavailable }
    public func cancelIdentityReset() async {}
    public func signOutRisk() async -> SignOutRisk { .none }
    public func finishBackupUpload(timeout: Duration) async -> Bool { true }
    public func grantQRLogin(_ qrCode: Data) async throws -> any QRGrant { throw ChatServiceError.unavailable }
    public func deviceVerification() -> AsyncStream<DeviceVerification> {
        let (stream, continuation) = AsyncStream.makeStream(of: DeviceVerification.self)
        continuation.yield(.verified)
        continuation.finish()
        return stream
    }
    public func verificationEvents() -> AsyncStream<VerificationEvent> {
        AsyncStream { $0.finish() }
    }
    public func canVerifyWithOtherDevice() async -> Bool? { false }
    public func requestVerification() async throws { throw ChatServiceError.unavailable }
    public func requestUserVerification(userID: String) async throws { throw ChatServiceError.unavailable }
    public func acceptVerification(_ request: VerificationRequest) async throws { throw ChatServiceError.unavailable }
    public func declineVerification(_ request: VerificationRequest) async {}
    public func confirmVerification(matches: Bool) async throws { throw ChatServiceError.unavailable }
    public func cancelVerification() async {}
    public func deviceRemovalURL(_ deviceID: String) async -> URL? { nil }
    public func accountDeactivationURL() async -> URL? { nil }
}

/// 会话详情页要的东西。
public struct RoomDetails: Sendable, Equatable {
    public struct Member: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public var id: String
    public var name: String
    public var isDirect: Bool
    public var isEncrypted: Bool
    /// 现在在会话里的人（含自己）。
    public var members: [Member]
    /// 私聊的对方（只有私聊有）。人已经走了也有：还能举报、拉黑。
    public var otherUser: Member?
    /// 私聊的对方已经走了：删了聊天、拒绝了邀请。
    public var otherUserLeft: Bool
    /// 私聊对方的加密身份验证状态。
    public var peerVerification: PeerVerification
    /// 自己有没有权限改群名（群主、管理员才有）。
    public var canRename: Bool

    public init(id: String, name: String, isDirect: Bool, isEncrypted: Bool, members: [Member], otherUser: Member?,
                otherUserLeft: Bool = false, peerVerification: PeerVerification = .unverified, canRename: Bool = false) {
        self.otherUserLeft = otherUserLeft
        self.peerVerification = peerVerification
        self.canRename = canRename
        self.id = id
        self.name = name
        self.isDirect = isDirect
        self.isEncrypted = isEncrypted
        self.members = members
        self.otherUser = otherUser
    }
}
