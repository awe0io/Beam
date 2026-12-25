import Foundation

/// Mac 上要投递的一条本地通知（由 `LocalNotificationPlanner` 从聊天列表变化中算出）。
public struct LocalNotificationItem: Sendable, Equatable {
    public var identifier: String
    public var roomID: String
    public var text: NotificationText

    public init(identifier: String, roomID: String, text: NotificationText) {
        self.identifier = identifier
        self.roomID = roomID
        self.text = text
    }
}

/// 一次聊天列表更新后要做的本地通知动作：发哪些新通知、清掉哪些房间的已送达通知。
public struct LocalNotificationPlan: Sendable, Equatable {
    public var post: [LocalNotificationItem]
    public var clearRoomIDs: [String]

    public init(post: [LocalNotificationItem] = [], clearRoomIDs: [String] = []) {
        self.post = post
        self.clearRoomIDs = clearRoomIDs
    }
}

/// Mac 本地通知规划器（docs/M4.md 第 7 步）：
///
/// 根据同步推来的 `RoomSummary` 列表判断哪些房间来了新消息或新邀请、哪些房间已读或离开该收掉旧通知：
/// - 启动或换账号后先处于未武装（`isArmed == false`），只建基线快照、不弹窗，避免冷启动把历史未读全弹一遍。
/// - `arm(at:)` 之后才开始产出通知；之后才补上来的旧消息（滑到底分页加载出几周前的未读，或者第一轮同步慢、
///   把没开着时来的晚几秒带回来）早于武装时刻之前 `historyWindow` 的，也静默记下，不弹。
/// - 只认“最新一条换成了更新的”，不看未读数涨没涨：来一条消息时 SDK 先推未读数、约 10 毫秒后才推最新一条（实测），
///   看未读数会拿上一条的内容先弹一次；会话里往前翻、补回漏掉的消息时，未读数也会自己往上涨。
/// - 系统休眠/唤醒不调 `reset()`，保持基线，醒来后同步到休眠期间别人发且未读的消息照常提醒；
///   若已在其他设备读过（`unreadCount == 0`），不会弹并清掉旧通知。
/// - 开启应用锁时（`hideDetails == true`）一律用 `NotificationText.fallback`（只显示“新消息”），不露发送者、群名和正文。
public struct LocalNotificationPlanner: Sendable {
    /// 最新活动时间早于武装时刻超过这个窗口的，是分页或首轮同步补回来的历史，不弹通知。
    public static let historyWindow: TimeInterval = 120

    private struct Snapshot: Equatable {
        var membership: RoomSummary.Membership
        var unreadCount: Int
    }

    private var snapshots: [String: Snapshot] = [:]
    /// 每个房间里提醒过的、或者不用提醒的（武装前就在、静音时来的）最新一条的时间：比它新的才弹。
    private var announced: [String: Date] = [:]
    public private(set) var isArmed = false
    private var armedAt: Date?
    private var sequence = 0

    public init() {}

    /// 退出登录、换账号、重建聊天服务时重置：回到未武装状态，重新建基线。
    public mutating func reset() {
        snapshots = [:]
        announced = [:]
        isArmed = false
        armedAt = nil
    }

    /// 首次连上服务器并消化完初始列表后调用，开始对后续新消息与新邀请产生通知。幂等。
    public mutating func arm(at now: Date = Date()) {
        guard !isArmed else { return }
        isArmed = true
        armedAt = now
    }

    /// 处理一份最新的聊天列表，返回要发的通知和要清理通知的房间 ID。
    public mutating func process(
        rooms: [RoomSummary], hideDetails: Bool, now: Date = Date()
    ) -> LocalNotificationPlan {
        // 已加入的服务器管理房间不在聊天列表里，也不弹窗打扰；邀请（被设为管理员）照常提示。
        let visible = rooms.filter { !($0.isServerConsole && $0.membership == .joined) }

        if !isArmed {
            snapshots = Self.makeSnapshots(visible)
            for room in visible { _ = isNewMessage(in: room) }
            return LocalNotificationPlan()
        }

        var post: [LocalNotificationItem] = []
        var clearRoomIDs: [String] = []
        let currentIDs = Set(visible.map(\.id))

        // 离开、被踢或拒绝邀请的房间：清掉之前留下的已送达通知。
        for (id, prev) in snapshots where !currentIDs.contains(id) {
            if prev.unreadCount > 0 || prev.membership == .invited {
                clearRoomIDs.append(id)
            }
        }

        for room in visible {
            let previous = snapshots[room.id]
            switch room.membership {
            case .invited:
                guard previous == nil else { continue }
                // 远程邀请通常没有 lastActivity（nil），算新邀请；带时间则要求足够新。
                if isRecentEnough(room.lastActivity, defaultWhenNil: true, now: now) {
                    let text = hideDetails ? NotificationText.fallback : Self.inviteText(for: room)
                    post.append(LocalNotificationItem(
                        identifier: nextIdentifier(prefix: "beam.invite", roomID: room.id),
                        roomID: room.id,
                        text: text
                    ))
                }
            case .joined:
                if room.unreadCount <= 0 {
                    if let previous, previous.unreadCount > 0 || previous.membership == .invited {
                        clearRoomIDs.append(room.id)
                    }
                    continue
                }
                // 静音了的聊天不弹（推送那边服务器也不推），但要记下来：取消静音后不把静音时来的再弹出来。
                guard isNewMessage(in: room), !room.isMuted,
                      isRecentEnough(room.lastActivity, defaultWhenNil: false, now: now) else { continue }

                let text = hideDetails ? NotificationText.fallback : Self.messageText(for: room)
                post.append(LocalNotificationItem(
                    identifier: nextIdentifier(prefix: "beam.msg", roomID: room.id),
                    roomID: room.id,
                    text: text
                ))
            }
        }

        snapshots = Self.makeSnapshots(visible)
        return LocalNotificationPlan(post: post, clearRoomIDs: clearRoomIDs)
    }

    /// 最新一条是别人发的、比记着的那条新；是的话记下来，同一条不会再算第二次。
    /// 自己发的不记：还没发出去的那条用的是这台 Mac 的时钟，快了会把对方紧接着发来的盖过去。
    private mutating func isNewMessage(in room: RoomSummary) -> Bool {
        guard !room.lastMessageIsOwn, let activity = room.lastActivity else { return false }
        if let known = announced[room.id], activity <= known { return false }
        announced[room.id] = activity
        return true
    }

    private func isRecentEnough(_ activity: Date?, defaultWhenNil: Bool, now: Date) -> Bool {
        guard let activity else { return defaultWhenNil }
        let reference = armedAt ?? now
        return activity >= reference.addingTimeInterval(-Self.historyWindow)
    }

    private mutating func nextIdentifier(prefix: String, roomID: String) -> String {
        sequence += 1
        return "\(prefix).\(sequence).\(roomID)"
    }

    private static func makeSnapshots(_ rooms: [RoomSummary]) -> [String: Snapshot] {
        Dictionary(rooms.map {
            ($0.id, Snapshot(membership: $0.membership, unreadCount: $0.unreadCount))
        }, uniquingKeysWith: { _, latest in latest })
    }

    private static func messageText(for room: RoomSummary) -> NotificationText {
        let sender = room.lastSenderName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return NotificationText.message(
            sender: sender.isEmpty ? room.name : sender,
            room: room.name,
            isDirect: room.isDirect,
            preview: room.preview
        )
    }

    private static func inviteText(for room: RoomSummary) -> NotificationText {
        let sender: String
        if room.isDirect {
            let name = room.name.trimmingCharacters(in: .whitespacesAndNewlines)
            sender = name.isEmpty ? (room.inviterID ?? "") : name
        } else {
            // 写姓名，和 iPhone 上的推送一样；没设姓名才写 ID。
            sender = NotificationText.senderName(
                displayName: room.inviterName, userID: room.inviterID ?? "", isAmbiguous: false)
        }
        return NotificationText.invite(sender: sender, room: room.name, isDirect: room.isDirect)
    }
}
