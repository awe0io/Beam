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
