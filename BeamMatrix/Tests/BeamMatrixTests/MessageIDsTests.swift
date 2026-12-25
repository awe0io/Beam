import Testing
@testable import BeamMatrix

/// 退到后台再回来，时间线重建、SDK 的号从 0 重新数：界面拿着的编号还得指着原来那条消息。
struct MessageIDsTests {
    @Test func theSameEventKeepsItsIDAcrossTimelines() {
        let shared = MessageIDs()
        var before = TimelineIDs(shared: shared, prefix: "a")
        let first = before.id(uniqueID: "0", eventID: "$1")
        let second = before.id(uniqueID: "1", eventID: "$2")
        #expect(first != second)

        // 后台来了两条新的，重建后只有最新一页：0 号成了 $2。
        var after = TimelineIDs(shared: shared, prefix: "b")
        #expect(after.id(uniqueID: "0", eventID: "$2") == second)
        #expect(after.id(uniqueID: "1", eventID: "$3") != second)
        // $1 不在这一页里，照样认得出是哪个事件。
        #expect(shared.eventID(for: first) == "$1")
    }

    @Test func aSentMessageKeepsItsID() {
        let shared = MessageIDs()
        var timeline = TimelineIDs(shared: shared, prefix: "a")
        let sending = timeline.id(uniqueID: "7", eventID: nil)
        #expect(shared.eventID(for: sending) == nil)
        #expect(timeline.id(uniqueID: "7", eventID: "$sent") == sending)
        #expect(shared.eventID(for: sending) == "$sent")

        var reopened = TimelineIDs(shared: shared, prefix: "b")
        #expect(reopened.id(uniqueID: "0", eventID: "$sent") == sending)
    }

    /// 没发出去的在新的时间线里是另一个号，不和旧的撞。
    @Test func unsentMessagesNeverShareAnID() {
        let shared = MessageIDs()
        var before = TimelineIDs(shared: shared, prefix: "a")
        var after = TimelineIDs(shared: shared, prefix: "b")
        #expect(before.id(uniqueID: "0", eventID: nil) != after.id(uniqueID: "0", eventID: nil))
    }

    /// “照片和文件”先看到了自己刚发的那条：会话里的编号不跟着换，两个编号都指着同一个事件。
    @Test func anotherTimelineSeeingItFirstDoesNotRenameIt() {
        let shared = MessageIDs()
        var chat = TimelineIDs(shared: shared, prefix: "a")
        var media = TimelineIDs(shared: shared, prefix: "b")
        let sending = chat.id(uniqueID: "3", eventID: nil)
        let seen = media.id(uniqueID: "0", eventID: "$sent")
        #expect(chat.id(uniqueID: "3", eventID: "$sent") == sending)
        #expect(shared.eventID(for: sending) == "$sent")
        #expect(shared.eventID(for: seen) == "$sent")
    }
}
