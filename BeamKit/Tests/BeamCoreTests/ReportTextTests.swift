import Testing
@testable import BeamCore

@Suite struct ReportTextTests {
    @Test func keepsShortMessagesWhole() {
        #expect(ReportText.message(reason: "其他", content: "你好") == "其他（举报人附上的消息内容）：你好")
    }

    /// 服务器按 UTF-8 字节算：中文一个字 3 字节，667 个字就超 2000。
    @Test func truncatesLongChineseToServerLimit() {
        let text = ReportText.message(reason: "骚扰或威胁", content: String(repeating: "长", count: 1000))
        #expect(text.utf8.count <= ReportText.maxBytes)
        #expect(text.hasPrefix("骚扰或威胁（举报人附上的消息内容）：长长"))
        #expect(text.hasSuffix("长…"))
    }

    @Test func neverSplitsAnEmoji() {
        let family = "👨‍👩‍👧"
        let text = ReportText.truncated(String(repeating: family, count: 200), maxBytes: 100)
        #expect(text.utf8.count <= 100)
        #expect(text.dropLast().allSatisfy { String($0) == family })
    }

    @Test func exactlyAtLimitStaysWhole() {
        let text = String(repeating: "a", count: ReportText.maxBytes)
        #expect(ReportText.truncated(text, maxBytes: ReportText.maxBytes) == text)
    }
}
