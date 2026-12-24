import BeamCore
import Foundation
import Testing
@testable import Beam

/// 会话里怎么分行：连着解不开的合成一行，前后的日期和尾巴不乱。
@Suite struct MessageRowTests {
    /// 2026-12-18 08:00 UTC。
    private let start = Date(timeIntervalSince1970: 1_797_580_800)

    private func message(_ id: String, _ kind: ChatMessage.Kind, from sender: String = "@a:x", minutes: Double) -> ChatMessage {
        ChatMessage(id: id, senderID: sender, senderName: sender, isOwn: sender == "@me:x", kind: kind,
                    date: start.addingTimeInterval(minutes * 60))
    }

    private func rows(_ messages: [ChatMessage]) throws -> [MessageRow] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        return MessageRow.rows(for: messages, showsSenderNames: false, now: start, calendar: calendar)
    }

    /// 每行写成一个词：日期、消息 ID（一段的最后一条带 *）、解不开的条数。
    private func summary(_ rows: [MessageRow]) -> [String] {
        rows.map { row in
            switch row.content {
            case .day: "day"
            case .message(let message, _, _): message.id + (row.endsGroup ? "*" : "")
            case .undecryptable(let count): "x\(count)"
            case .unread: "unread"
            }
        }
    }

    @Test func singleStaysABubble() throws {
        let rows = try rows([message("1", .undecryptable, minutes: 0), message("2", .text("好"), minutes: 1)])
        #expect(summary(rows) == ["day", "1", "2*"])
    }

    /// 不分谁发的、隔多久、跨没跨天，连着的只占一行，中间不插日期。
    @Test func runBecomesOneRow() throws {
        let rows = try rows([
            message("1", .undecryptable, minutes: 0),
            message("2", .undecryptable, from: "@me:x", minutes: 1),
            message("3", .undecryptable, minutes: 60),
            message("4", .undecryptable, minutes: 60 * 24),
        ])
        #expect(summary(rows) == ["day", "x4"])
        // 行的 ID 不跟着条数变，再多一条时不重建。
        #expect(rows.last?.id == "1")
    }

    /// 前面同一个人的那段到此为止，带尾巴；后面隔得近也另起一段。
    @Test func neighboursKeepTheirTails() throws {
        let rows = try rows([
            message("1", .text("早"), minutes: 0),
            message("2", .undecryptable, minutes: 1),
            message("3", .undecryptable, minutes: 2),
            message("4", .text("好"), minutes: 3),
        ])
        #expect(summary(rows) == ["day", "1*", "x2", "4*"])
    }

    /// 上面的日期是那串第一条的：后面的消息离第一条隔久了，要另写一行时间。
    @Test func dateIsShownAgainAfterALongRun() throws {
        let rows = try rows([
            message("1", .undecryptable, minutes: 0),
            message("2", .undecryptable, minutes: 60 * 24),
            message("3", .text("好"), minutes: 60 * 24 + 1),
        ])
        #expect(summary(rows) == ["day", "x2", "day", "3*"])
    }

    @Test func separateRunsStaySeparate() throws {
        let rows = try rows([
            message("1", .undecryptable, minutes: 0),
            message("2", .undecryptable, minutes: 1),
            message("3", .text("好"), minutes: 2),
            message("4", .undecryptable, minutes: 3),
            message("5", .undecryptable, minutes: 4),
        ])
        #expect(summary(rows) == ["day", "x2", "3*", "x2"])
    }

    // MARK: 未读分隔

    private func onServer(_ message: ChatMessage) -> ChatMessage {
        var message = message
        message.eventID = "$" + message.id
        return message
    }

    /// 未读线把同一人连着发的断成两段，也不让解不开的合到线上面去。
    @Test func unreadLineSplitsTheRun() throws {
        let messages = [
            message("1", .undecryptable, minutes: 0), message("2", .undecryptable, minutes: 1),
            message("3", .undecryptable, minutes: 2), message("4", .text("好"), minutes: 3),
        ].map(onServer)
        let rows = MessageRow.rows(for: messages, showsSenderNames: false, firstUnread: "$3", now: start)
        #expect(summary(rows) == ["day", "x2", "unread", "3", "4*"])
        #expect(MessageRow.rowID(containing: "2", messages: messages, rows: rows) == "1")
        #expect(MessageRow.rowID(containing: "4", messages: messages, rows: rows) == "4")
    }

    @Test func unreadCountsBackFromTheLatestAtOpening() {
        let old = [message("1", .text("a"), minutes: 0), message("2", .text("b"), minutes: 1)].map(onServer)
        let mine = onServer(message("3", .text("c"), from: "@me:x", minutes: 2))
        let latest = [message("4", .text("d"), minutes: 3), message("5", .text("e"), minutes: 4)].map(onServer)
        var tracker = UnreadTracker(unread: 3, latest: latest[1].date)
        // 先出来的是本机存的旧消息：还不能数。
        tracker?.update(old)
        #expect(tracker?.firstUnread == nil)
        tracker?.update(old + [mine] + latest)
        #expect(tracker?.firstUnread == "$2")
        // 后来的新消息不让线往下跑。
        tracker?.update(old + [mine] + latest + [onServer(message("6", .text("f"), minutes: 5))])
        #expect(tracker?.firstUnread == "$2")
    }

    /// 载入的不够多：等往前翻到了再画。
    @Test func unreadWaitsForOlderMessages() {
        let latest = onServer(message("9", .text("z"), minutes: 9))
        var tracker = UnreadTracker(unread: 2, latest: latest.date)
        tracker?.update([latest])
        #expect(tracker?.firstUnread == nil)
        tracker?.update([onServer(message("8", .text("y"), minutes: 8)), latest])
        #expect(tracker?.firstUnread == "$8")
        #expect(UnreadTracker(unread: 0, latest: .now) == nil)
    }
}
