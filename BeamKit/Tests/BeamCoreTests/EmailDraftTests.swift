import Testing
@testable import BeamCore

@Suite struct EmailDraftTests {
    /// 从头打到尾，每一步说的都是接下来要打的。
    @Test func saysWhatIsMissingWhileTyping() {
        #expect(EmailDraft("") == .missing(.everything))
        #expect(EmailDraft("  ") == .missing(.everything))
        #expect(EmailDraft("lin") == .missing(.at))
        #expect(EmailDraft("@example.com") == .missing(.name))
        for unfinished in ["lin@", "lin@example", "lin@example.", "lin@.com", "lin@example..com", "lin@example.c"] {
            #expect(EmailDraft(unfinished) == .missing(.domain), "\(unfinished)")
        }
        #expect(EmailDraft("lin@example.co") == .complete(address: "lin@example.co", suggestion: nil))
        #expect(EmailDraft(" lin+beam@mail.example.com ").address == "lin+beam@mail.example.com")
    }

    @Test func saysWhatIsWrong() {
        #expect(EmailDraft("lin chen@example.com") == .problem(.space))
        #expect(EmailDraft("lin@a@example.com") == .problem(.severalAts))
        #expect(EmailDraft("lin＠example.com") == .problem(.chinesePunctuation))
        #expect(EmailDraft("lin@example。com") == .problem(.chinesePunctuation))
        #expect(EmailDraft("lin@example。com").address == nil)
    }

    @Test func suggestsTheLikelyDomain() {
        for (typed, wanted) in [
            ("lin@gmial.com", "lin@gmail.com"), ("Lin@GMIAL.com", "Lin@gmail.com"), ("lin@qq.con", "lin@qq.com"),
            ("lin@gmial.con", "lin@gmail.com"), ("lin@outlok.com", "lin@outlook.com"),
        ] {
            #expect(EmailDraft(typed) == .complete(address: typed, suggestion: wanted))
        }
        // 真有的邮箱、正打到一半的不提。
        for fine in ["lin@mail.com", "lin@ymail.com", "lin@gmail.co", "lin@gmail.com", "lin@qq.com", "lin@example.com"] {
            #expect(EmailDraft(fine) == .complete(address: fine, suggestion: nil), "\(fine)")
        }
    }
}
