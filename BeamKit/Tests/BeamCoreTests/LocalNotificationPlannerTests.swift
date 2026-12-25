import Foundation
import Testing
@testable import BeamCore

@Suite struct LocalNotificationPlannerTests {
    private let baseTime = Date(timeIntervalSince1970: 1_750_000_000)

    @Test func seedingBeforeArmingNeverNotifies() {
        var planner = LocalNotificationPlanner()
        let initial = [
            RoomSummary(
                id: "!a:b", name: "小林", preview: "昨天的消息", lastSenderName: "小林",
                lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(-3600),
                unreadCount: 3, isDirect: true, membership: .joined
            ),
            RoomSummary(
                id: "!inv:b", name: "小王", isDirect: true, membership: .invited, inviterID: "@wang:b"
            ),
        ]

        let plan = planner.process(rooms: initial, hideDetails: false, now: baseTime)
        #expect(plan.post.isEmpty)
        #expect(plan.clearRoomIDs.isEmpty)
        #expect(!planner.isArmed)

        // 武装后再收到同一份列表，不重复弹。
        planner.arm(at: baseTime)
        #expect(planner.isArmed)
        let afterArm = planner.process(rooms: initial, hideDetails: false, now: baseTime.addingTimeInterval(1))
        #expect(afterArm.post.isEmpty)
        #expect(afterArm.clearRoomIDs.isEmpty)
    }

    /// 静音了的聊天（聊天列表左滑“静音”）来了新消息也不弹。
    @Test func mutedRoomsNeverNotify() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!m:b", name: "群", preview: "早", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(-60),
            unreadCount: 0, isMuted: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)
        room.unreadCount = 2
        room.lastActivity = baseTime.addingTimeInterval(5)
        #expect(planner.process(rooms: [room], hideDetails: false, now: baseTime.addingTimeInterval(6)).post.isEmpty)
        // 取消静音后的新消息照常弹。
        room.isMuted = false
        room.unreadCount = 3
        room.lastActivity = baseTime.addingTimeInterval(10)
        #expect(planner.process(rooms: [room], hideDetails: false, now: baseTime.addingTimeInterval(11)).post.count == 1)
    }

    @Test func notifiesOnNewDirectAndGroupMessages() {
        var planner = LocalNotificationPlanner()
        let dm = RoomSummary(
            id: "!dm:b", name: "小林", preview: "早", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(-60),
            unreadCount: 0, isDirect: true
        )
        let group = RoomSummary(
            id: "!grp:b", name: "周末爬山", preview: "好", lastSenderName: "小王",
            lastMessageIsOwn: true, lastActivity: baseTime.addingTimeInterval(-60),
            unreadCount: 0, isDirect: false
        )
        _ = planner.process(rooms: [dm, group], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        var dmNext = dm
        dmNext.preview = "晚上见"
        dmNext.unreadCount = 1
        dmNext.lastActivity = baseTime.addingTimeInterval(10)

        var groupNext = group
        groupNext.preview = "几点集合"
        groupNext.lastSenderName = "小李"
        groupNext.lastMessageIsOwn = false
        groupNext.unreadCount = 1
        groupNext.lastActivity = baseTime.addingTimeInterval(12)

        let plan = planner.process(rooms: [dmNext, groupNext], hideDetails: false, now: baseTime.addingTimeInterval(12))
        #expect(plan.post.count == 2)
        #expect(plan.post[0].roomID == "!dm:b")
        #expect(plan.post[0].text == NotificationText(title: "小林", body: "晚上见"))
        #expect(plan.post[1].roomID == "!grp:b")
        #expect(plan.post[1].text == NotificationText(title: "周末爬山", subtitle: "小李", body: "几点集合"))
        #expect(plan.clearRoomIDs.isEmpty)
    }

    @Test func ignoresOwnMessagesAndUnchangedMetadataUpdates() {
        var planner = LocalNotificationPlanner()
        let room = RoomSummary(
            id: "!r:b", name: "小林", preview: "旧消息", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 1, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        // 未读数和时间没变（例如后补解密更新了 preview 或头像加载完毕）：不重复弹。
        var decrypted = room
        decrypted.preview = "解出来的正文"
        let unchanged = planner.process(rooms: [decrypted], hideDetails: false, now: baseTime.addingTimeInterval(2))
        #expect(unchanged.post.isEmpty)

        // 自己在别的设备发了消息：不弹。
        var own = decrypted
        own.preview = "好的"
        own.lastMessageIsOwn = true
        own.lastActivity = baseTime.addingTimeInterval(5)
        own.unreadCount = 2
        let ownPlan = planner.process(rooms: [own], hideDetails: false, now: baseTime.addingTimeInterval(5))
        #expect(ownPlan.post.isEmpty)
    }

    @Test func notifiesWhenActivityAdvancesEvenWithSameUnreadCount() {
        var planner = LocalNotificationPlanner()
        let room = RoomSummary(
            id: "!r:b", name: "小林", preview: "第一条", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 1, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        // 例如先在手机上读完归 0，紧接着又来 1 条新消息合并在同一次同步推送里：未读数还是 1，但时间前进了。
        var next = room
        next.preview = "第二条"
        next.lastActivity = baseTime.addingTimeInterval(30)
        let plan = planner.process(rooms: [next], hideDetails: false, now: baseTime.addingTimeInterval(30))
        #expect(plan.post.count == 1)
        #expect(plan.post[0].text.body == "第二条")
    }

    /// 来一条消息，SDK 先推未读数（这时最新一条还是上一条），约 10 毫秒后才推最新一条（实测）：
    /// 只弹一次，写的是新来的那条。
    @Test func oneMessageNotifiesOnceWithItsOwnContent() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!r:b", name: "小林", preview: "旧消息", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        var posted: [String] = []
        for (index, text) in ["第一条", "第二条"].enumerated() {
            room.unreadCount = index + 1
            posted += planner.process(rooms: [room], hideDetails: false).post.map(\.text.body)
            room.preview = text
            room.lastActivity = baseTime.addingTimeInterval(Double(index + 1) * 10)
            posted += planner.process(rooms: [room], hideDetails: false).post.map(\.text.body)
        }
        #expect(posted == ["第一条", "第二条"])

        // 会话里往前翻，补回漏掉的几条，未读数自己往上涨：都是弹过的那条之前的，不再弹。
        room.unreadCount = 9
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
    }

    /// 反过来，最新一条先到、未读数后到：也照样弹一次。
    @Test func notifiesWhenCountArrivesAfterTheMessage() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!r:b", name: "小林", preview: "旧消息", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        room.preview = "新消息"
        room.lastActivity = baseTime.addingTimeInterval(10)
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
        room.unreadCount = 1
        #expect(planner.process(rooms: [room], hideDetails: false).post.map(\.text.body) == ["新消息"])
    }

    /// 取消静音，不把静音时来的那条再弹出来。
    @Test func unmutingDoesNotNotifyOldMessages() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!m:b", name: "群", preview: "早", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0, isMuted: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)
        room.unreadCount = 1
        room.lastActivity = baseTime.addingTimeInterval(5)
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
        room.isMuted = false
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
    }

    /// 自己刚发、还没到服务器的那条用的是这台 Mac 的时钟：快了几分钟，也不能把对方接着发来的盖过去。
    @Test func ownPendingMessageDoesNotHideTheReply() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!r:b", name: "小林", preview: "旧消息", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        room.preview = "在吗"
        room.lastMessageIsOwn = true
        room.lastActivity = baseTime.addingTimeInterval(300)
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
        room.preview = "在"
        room.lastMessageIsOwn = false
        room.lastActivity = baseTime.addingTimeInterval(20)
        room.unreadCount = 1
        #expect(planner.process(rooms: [room], hideDetails: false).post.map(\.text.body) == ["在"])
    }

    /// 第一轮同步慢，没开着时来的晚几秒才带回来：算历史未读，不弹。
    @Test func messagesFromBeforeLaunchStaySilentWhenSyncIsSlow() {
        var planner = LocalNotificationPlanner()
        var room = RoomSummary(
            id: "!r:b", name: "小林", preview: "昨天的", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(-86_400), unreadCount: 0, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        room.preview = "一小时前的"
        room.lastActivity = baseTime.addingTimeInterval(-3600)
        room.unreadCount = 4
        #expect(planner.process(rooms: [room], hideDetails: false).post.isEmpty)
        // 之后真来了新的照常弹。
        room.preview = "刚发的"
        room.lastActivity = baseTime.addingTimeInterval(8)
        room.unreadCount = 5
        #expect(planner.process(rooms: [room], hideDetails: false).post.map(\.text.body) == ["刚发的"])
    }

    @Test func suppressesOldPaginatedRoomsButNotifiesBrandNewRooms() {
        var planner = LocalNotificationPlanner()
        _ = planner.process(rooms: [], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        // 翻页加载出来的 2 天前的老未读房间：静默纳入基线，不弹窗。
        let oldRoom = RoomSummary(
            id: "!old:b", name: "旧群", preview: "前天的消息", lastSenderName: "小张",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(-172_800),
            unreadCount: 5, isDirect: false
        )
        // 武装后刚新建并收到新消息的房间：正常弹窗。
        let freshRoom = RoomSummary(
            id: "!new:b", name: "新朋友", preview: "你好", lastSenderName: "新朋友",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(5),
            unreadCount: 1, isDirect: true
        )

        let plan = planner.process(rooms: [freshRoom, oldRoom], hideDetails: false, now: baseTime.addingTimeInterval(5))
        #expect(plan.post.count == 1)
        #expect(plan.post[0].roomID == "!new:b")
        #expect(plan.post[0].text == NotificationText(title: "新朋友", body: "你好"))
    }

    @Test func notifiesOnNewInvitesOnceAndClearsWhenDeclinedOrAccepted() {
        var planner = LocalNotificationPlanner()
        _ = planner.process(rooms: [], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        let dmInvite = RoomSummary(
            id: "!inv1:b", name: "小林", isDirect: true, membership: .invited, inviterID: "@lin:b"
        )
        let groupInvite = RoomSummary(
            id: "!inv2:b", name: "设计组", isDirect: false, membership: .invited, inviterID: "@wang:b", inviterName: "小王"
        )
        let inviteFromNameless = RoomSummary(
            id: "!inv3:b", name: "读书会", isDirect: false, membership: .invited, inviterID: "@zhao:b"
        )

        let first = planner.process(
            rooms: [dmInvite, groupInvite, inviteFromNameless], hideDetails: false, now: baseTime.addingTimeInterval(3))
        #expect(first.post.count == 3)
        #expect(first.post[0].roomID == "!inv1:b")
        #expect(first.post[0].text.title == "小林")
        #expect(first.post[1].roomID == "!inv2:b")
        #expect(first.post[1].text.title == "设计组")
        // 写邀请人的姓名，不写 ID；没设姓名的才写 ID。
        #expect(first.post[1].text == NotificationText.invite(sender: "小王", room: "设计组", isDirect: false))
        #expect(!first.post[1].text.body.contains("@wang:b"))
        #expect(first.post[2].text.body.contains("@zhao:b"))

        // 还在邀请列表里不重复弹。
        let second = planner.process(
            rooms: [dmInvite, groupInvite, inviteFromNameless], hideDetails: false, now: baseTime.addingTimeInterval(6))
        #expect(second.post.isEmpty)

        // 接受了 inv1、拒绝了另外两个：旧邀请通知都要清掉。
        var accepted = dmInvite
        accepted.membership = .joined
        accepted.unreadCount = 0
        let third = planner.process(rooms: [accepted], hideDetails: false, now: baseTime.addingTimeInterval(9))
        #expect(third.post.isEmpty)
        #expect(Set(third.clearRoomIDs) == Set(["!inv1:b", "!inv2:b", "!inv3:b"]))
    }

    @Test func clearsDeliveredNotificationsWhenReadElsewhereOrLeft() {
        var planner = LocalNotificationPlanner()
        let room = RoomSummary(
            id: "!r:b", name: "小林", preview: "在吗", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 2, isDirect: true
        )
        _ = planner.process(rooms: [room], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        // 在 iPhone 上读完：未读归 0，清理 Mac 上的已送达通知。
        var read = room
        read.unreadCount = 0
        let plan = planner.process(rooms: [read], hideDetails: false, now: baseTime.addingTimeInterval(10))
        #expect(plan.post.isEmpty)
        #expect(plan.clearRoomIDs == ["!r:b"])
    }

    @Test func hidesDetailsWhenAppLockIsEnabled() {
        var planner = LocalNotificationPlanner()
        let room = RoomSummary(
            id: "!r:b", name: "机密群", preview: "旧", lastSenderName: "小林",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0, isDirect: false
        )
        _ = planner.process(rooms: [room], hideDetails: true, now: baseTime)
        planner.arm(at: baseTime)

        var next = room
        next.preview = "绝密正文"
        next.unreadCount = 1
        next.lastActivity = baseTime.addingTimeInterval(10)
        let invite = RoomSummary(id: "!inv:b", name: "秘密邀请", isDirect: true, membership: .invited, inviterID: "@a:b")

        let plan = planner.process(rooms: [next, invite], hideDetails: true, now: baseTime.addingTimeInterval(10))
        #expect(plan.post.count == 2)
        #expect(plan.post[0].text == .fallback)
        #expect(plan.post[1].text == .fallback)
    }

    @Test func ignoresJoinedServerConsoleAndResetsCleanly() {
        var planner = LocalNotificationPlanner()
        let console = RoomSummary(
            id: "!admin:b", name: "Server Admins", preview: "old", lastSenderName: "server",
            lastMessageIsOwn: false, lastActivity: baseTime, unreadCount: 0,
            isDirect: false, membership: .joined, isServerConsole: true
        )
        _ = planner.process(rooms: [console], hideDetails: false, now: baseTime)
        planner.arm(at: baseTime)

        var consoleNext = console
        consoleNext.preview = "new registration"
        consoleNext.unreadCount = 1
        consoleNext.lastActivity = baseTime.addingTimeInterval(5)
        let plan = planner.process(rooms: [consoleNext], hideDetails: false, now: baseTime.addingTimeInterval(5))
        #expect(plan.post.isEmpty)

        // 重置（换账号 / 退出登录）后回到未武装，下次更新只建基线不弹窗。
        planner.reset()
        #expect(!planner.isArmed)
        let afterReset = RoomSummary(
            id: "!other:b", name: "好友", preview: "你好", lastSenderName: "好友",
            lastMessageIsOwn: false, lastActivity: baseTime.addingTimeInterval(20),
            unreadCount: 3, isDirect: true
        )
        let seeded = planner.process(rooms: [afterReset], hideDetails: false, now: baseTime.addingTimeInterval(20))
        #expect(seeded.post.isEmpty)
    }
}
