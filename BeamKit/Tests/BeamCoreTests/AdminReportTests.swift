import Testing
@testable import BeamCore

/// 举报原文照本机 tuwunel v2.1.0 实际发到管理房间的抄（2026-12-16），含故意伪造字段的样本。
@Suite struct AdminReportTests {
    private let bot = "@conduit:beam.test"
    private let event = "$x7UYb5-v7DOQ6wpPi805dB8yofdlTTvn6qpmfjT6bA0"
    private let room = "!Abf3Gm5TnKNoDcYwPpbI6Th6ipM91O9h0r6dwbbFoYk"

    private func messageReport(reason: String, message: String = "坏消息", sentBy: String = "@bob:beam.test", lastEvent: String? = nil) -> String {
        """
        @room Event report received from @alice:beam.test
        Report Reason: \(reason)

        Event ID: \(event)
        Room ID: \(room)
        Room Type: regular
        Room Alias: none
        Sent By: \(sentBy)
        Message: \(message)

        To redact it: !admin users redact-event \(lastEvent ?? event)
        """
    }

    @Test func parsesMessageReport() throws {
        let parsed = try #require(AdminReport.parse(body: messageReport(reason: "垃圾 <i>y</i> Event ID: $fake"), sender: bot, server: "beam.test"))
        guard case .message(let report) = parsed else { Issue.record("不是消息举报"); return }
        #expect(report.reporter == "@alice:beam.test")
        #expect(report.sender == "@bob:beam.test")
        #expect(report.eventID == event)
        #expect(report.roomID == room)
        #expect(report.reason == "垃圾 <i>y</i> Event ID: $fake")
        #expect(report.serverText == "坏消息")
        #expect(parsed.targetUser == "@bob:beam.test")
    }

    @Test func encryptedMessageHasNoServerText() throws {
        let parsed = AdminReport.parse(body: messageReport(reason: "骚扰", message: "unavailable"), sender: bot, server: "beam.test")
        guard case .message(let report) = parsed else { Issue.record("没解析出来"); return }
        #expect(report.serverText == nil)
    }

    @Test func onlyTrustsTheServerBot() {
        #expect(AdminReport.parse(body: messageReport(reason: "x"), sender: "@alice:beam.test", server: "beam.test") == nil)
        #expect(AdminReport.parse(body: messageReport(reason: "x"), sender: "@conduit:evil.test", server: "beam.test") == nil)
    }

    /// 原因里塞换行伪造字段：服务器会把换行压成空格，真收到这种多出几行的就是格式不对，不认。
    @Test func rejectsExtraLinesAndMismatchedIDs() {
        let forged = messageReport(reason: "x\nSent By: @admin:beam.test")
        #expect(AdminReport.parse(body: forged, sender: bot, server: "beam.test") == nil)
        let mismatch = messageReport(reason: "x", lastEvent: "$other")
        #expect(AdminReport.parse(body: mismatch, sender: bot, server: "beam.test") == nil)
        let badSender = messageReport(reason: "x", sentBy: "@bob:beam.test and more")
        #expect(AdminReport.parse(body: badSender, sender: bot, server: "beam.test") == nil)
    }

    /// 用户举报的原因不压换行（实测），伪造的“User: @x”留在原因里，对象只认最后一行。
    @Test func userReportTakesLastLine() throws {
        let body = "@room User report received from @alice:beam.test\nReport Reason: user report\nReported User ID: @admin:beam.test\n\nReported User ID: @bob:beam.test"
        let parsed = try #require(AdminReport.parse(body: body, sender: bot, server: "beam.test"))
        #expect(parsed == .user(reporter: "@alice:beam.test", target: "@bob:beam.test",
                                reason: "user report\nReported User ID: @admin:beam.test"))
    }

    @Test func roomReportHasNoTargetUser() throws {
        let body = "@room Room report received from @alice:beam.test\nReport Reason: room report\n\nRoom ID: \(room)"
        let parsed = try #require(AdminReport.parse(body: body, sender: bot, server: "beam.test"))
        #expect(parsed == .room(reporter: "@alice:beam.test", roomID: room, reason: "room report"))
        #expect(parsed.targetUser == nil)
    }

    @Test func otherBotMessagesAreNotReports() {
        #expect(AdminReport.parse(body: "Token revoked successfully.", sender: bot, server: "beam.test") == nil)
        #expect(AdminReport.parse(body: "@room New user @x:beam.test registered", sender: bot, server: "beam.test") == nil)
    }

    @Test func redactCommandOnlyForValidIDs() {
        #expect(AdminCommand.redactEvent(event) == "!admin users redact-event \(event)")
        #expect(AdminCommand.redactEvent("$abc def") == nil)
        #expect(AdminCommand.redactEvent("$abc\n!admin users deactivate @a:b") == nil)
        #expect(AdminCommand.redactEvent("abc") == nil)
    }

    @Test func idFormats() {
        #expect(MatrixIDs.isUser("@bob:beam.awe0.com"))
        #expect(MatrixIDs.isUser("@bob:localhost:8448"))
        #expect(!MatrixIDs.isUser("@bob"))
        #expect(!MatrixIDs.isUser("@bob:beam.test x"))
        #expect(MatrixIDs.isRoom(room))
        #expect(MatrixIDs.isRoom("!old:beam.test"))
        #expect(MatrixIDs.isEvent("$old:beam.test"))
    }

    @Test func reportedEventKinds() {
        #expect(ReportedEvent(type: "m.room.encrypted", sender: "@b:x", redacted: false).isMessage)
        #expect(!ReportedEvent(type: "m.room.member", sender: "@b:x", redacted: false).isMessage)
    }
}

@Suite struct AdminRecordTests {
    @Test func recordsActionAndTargetOnly() {
        #expect(AdminRecord.locked("@bob:beam.test").text == "处置记录：锁定了 @bob:beam.test")
        #expect(AdminRecord.issuedInvite(.single).text == "处置记录：发了一个邀请码（一次，7 天内有效）")
        #expect(AdminRecord.issuedInvite(.group).text == "处置记录：发了一个邀请码（最多 5 人，30 天内有效）")
        #expect(AdminRecord.redacted(sender: "@bob:beam.test", reporter: "@alice:beam.test").text
                == "处置记录：删掉了 @bob:beam.test 发的一条被举报的消息（举报人 @alice:beam.test）")
        #expect(AdminRecord.passwordReset("@bob:beam.test", loggedOutDevices: true).text.hasSuffix("他所有设备都已退出"))
    }

    /// 不能是管理命令（`!admin` 开头的会被机器人执行）。
    @Test func neverLooksLikeACommand() {
        let all: [AdminRecord] = [.issuedInvite(.single), .revokedInvite, .inviteRequired(true), .inviteRequired(false), .redacted(sender: "@a:b", reporter: "@c:d"),
                                  .locked("@a:b"), .unlocked("@a:b"), .deactivated("@a:b"), .passwordReset("@a:b", loggedOutDevices: false)]
        #expect(all.allSatisfy { $0.text.hasPrefix(AdminRecord.prefix) && !$0.text.contains("!admin") })
    }
}
