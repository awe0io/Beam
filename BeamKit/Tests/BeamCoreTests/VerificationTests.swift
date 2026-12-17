import Foundation
import Testing
@testable import BeamCore

@Suite struct VerificationTests {
    @Test func cancelCodesMapToReasons() {
        #expect(VerificationCancel(code: "m.accepted", reason: "", cancelledByUs: false) == .acceptedElsewhere)
        #expect(VerificationCancel(code: "m.timeout", reason: "", cancelledByUs: false) == .timedOut)
        // 自己点了“不一样”也算表情不一致，不当成普通的“我们取消的”。
        #expect(VerificationCancel(code: "m.mismatched_sas", reason: "", cancelledByUs: true) == .mismatch)
        #expect(VerificationCancel(code: "m.user", reason: "", cancelledByUs: true) == .byUs)
        #expect(VerificationCancel(code: "m.user", reason: "对方取消", cancelledByUs: false) == .other("对方取消"))
    }

    @Test func emojiNamesFollowTheInterfaceLanguage() {
        #expect(VerificationEmoji(symbol: "🐶", englishName: "Dog", locale: .zhHans).name == "狗")
        #expect(VerificationEmoji(symbol: "📌", englishName: "Pin", locale: .zhHans).name != "Pin")
        // 英文界面用规范的英文原名，和别的客户端一字不差。
        #expect(VerificationEmoji(symbol: "🔧", englishName: "Spanner", locale: .english).name == "Spanner")
        // 规范里 64 个表情都有中文名。
        #expect(VerificationEmoji.chineseNames.count == 64)
        // 没有翻译的就用原文。
        #expect(VerificationEmoji(symbol: "?", englishName: "Something", locale: .zhHans).name == "Something")
    }
}

@Suite struct VerificationDeclinesTests {
    private func request(from sender: String, own: Bool = false) -> VerificationRequest {
        VerificationRequest(flowID: UUID().uuidString, senderID: sender, deviceID: "D", deviceName: nil, isOwnDevice: own)
    }

    @Test func declinedSenderIsSuppressedUntilTheCooldownEnds() {
        var declines = VerificationDeclines()
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(!declines.shouldSuppress(request(from: "@eve:x"), now: start))
        declines.recordDecline(of: "@eve:x", now: start)
        #expect(declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(9 * 60)))
        #expect(!declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(11 * 60)))
        // 别人不受影响。
        #expect(!declines.shouldSuppress(request(from: "@bob:x"), now: start))
    }

    @Test func cooldownDoublesAndIsCappedAtADay() {
        var declines = VerificationDeclines()
        let start = Date(timeIntervalSince1970: 1_000_000)
        declines.recordDecline(of: "@eve:x", now: start)
        declines.recordDecline(of: "@eve:x", now: start)
        // 第二次：20 分钟。
        #expect(declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(19 * 60)))
        #expect(!declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(21 * 60)))
        for _ in 0..<20 { declines.recordDecline(of: "@eve:x", now: start) }
        #expect(declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(23 * 3600)))
        #expect(!declines.shouldSuppress(request(from: "@eve:x"), now: start.addingTimeInterval(25 * 3600)))
    }

    @Test func ownDevicesAndForgottenSendersAreNeverSuppressed() {
        var declines = VerificationDeclines()
        let now = Date(timeIntervalSince1970: 1_000_000)
        declines.recordDecline(of: "@me:x", now: now)
        #expect(!declines.shouldSuppress(request(from: "@me:x", own: true), now: now))
        declines.recordDecline(of: "@eve:x", now: now)
        declines.forget("@eve:x")
        #expect(!declines.shouldSuppress(request(from: "@eve:x"), now: now))
    }
}
