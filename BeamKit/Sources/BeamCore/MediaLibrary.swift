import Foundation

/// “照片和文件”页（聊天详情、文件页）：一个会话里收发过的附件，按天分组、从新到旧，顶部筛选。
public enum MediaLibrary {
    public enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all, photos, videos, documents

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "全部"
            case .photos: "照片"
            case .videos: "视频"
            case .documents: "文档"
            }
        }

        func includes(_ kind: ChatMessage.AttachmentKind) -> Bool {
            switch self {
            case .all: true
            case .photos: kind == .image
            case .videos: kind == .video
            case .documents: kind == .file || kind == .audio
            }
        }
    }

    /// 一天：照片和视频排成网格，文档和语音排成列表放在下面。
    public struct Section: Identifiable, Equatable, Sendable {
        public var title: String
        public var media: [Item]
        public var files: [Item]
        /// 不用标题：隔年的同一天标题一样。
        public var id: String { (media.first ?? files.first)?.id ?? title }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public var messageID: String
        public var attachment: Attachment
        public var date: Date
        public var senderName: String
        public var isOwn: Bool
        public var id: String { messageID }
    }

    /// 发送中、没发出去的不算（还不在服务器上）；撤回的、解不开的本来就不是附件。
    public static func sections(_ messages: [ChatMessage], filter: Filter, now: Date = .now,
                                calendar: Calendar = .current) -> [Section] {
        var sections: [Section] = []
        for message in messages.reversed() {
            guard case .attachment(let attachment) = message.kind, message.sendState == .sent,
                  filter.includes(attachment.kind) else { continue }
            let item = Item(messageID: message.id, attachment: attachment, date: message.date,
                            senderName: message.senderName, isOwn: message.isOwn)
            let title = RelativeDay.title(for: message.date, now: now, calendar: calendar)
            if sections.last?.title != title {
                sections.append(Section(title: title, media: [], files: []))
            }
            if attachment.kind == .image || attachment.kind == .video {
                sections[sections.count - 1].media.append(item)
            } else {
                sections[sections.count - 1].files.append(item)
            }
        }
        return sections
    }
}
