import Foundation
import Testing
@testable import BeamCore

@Suite struct MessageTextTests {
    @Test func findsWebLinks() {
        let text = "看看 https://example.com/a?b=1 和 beam.awe0.com 吧"
        let links = MessageText.links(in: text)
        #expect(links.map(\.url.absoluteString) == ["https://example.com/a?b=1", "http://beam.awe0.com"])
        #expect(String(text[links[0].range]) == "https://example.com/a?b=1")
        #expect(String(text[links[1].range]) == "beam.awe0.com")
    }

    @Test func ignoresPlainTextEmailAndPhone() {
        #expect(MessageText.links(in: "今天吃什么").isEmpty)
        #expect(MessageText.links(in: "发到 lin@example.com").isEmpty)
        #expect(MessageText.links(in: "电话 +81 90-1234-5678。").isEmpty)
    }

    @Test func attributedKeepsTextAndMarksOnlyTheLink() {
        let attributed = MessageText.attributed("链接：https://example.com 结束")
        #expect(String(attributed.characters) == "链接：https://example.com 结束")
        let linked = attributed.runs.compactMap { run in run.link.map { (String(attributed[run.range].characters), $0) } }
        #expect(linked.count == 1)
        #expect(linked.first?.0 == "https://example.com")
        #expect(linked.first?.1 == URL(string: "https://example.com"))
    }

    /// 写进 JSON 要转义的多占一个字节，汉字占三个；别的控制字符写成 `\u001b` 占六个。
    @Test func countsBytesAsWrittenIntoJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        for text in ["hello", "你好", "第一行\n第二行", #"他说 "行" \ 不行"#, "a\tb\r\nc", "\u{1b}[0m", "👍🏽"] {
            // 去掉前后的引号。
            let encoded = try encoder.encode(text).count - 2
            #expect(MessageText.jsonBytes(of: text) == encoded, "\(text)")
        }
    }

    /// 太长的服务器不收，还会堵住后面的消息：发之前就拦下。改消息时新的字要带两份，只能装一半。
    @Test func refusesTextThatDoesNotFitInOneMessage() {
        #expect(MessageText.fits(String(repeating: "a", count: 45_000)))
        #expect(!MessageText.fits(String(repeating: "a", count: 45_001)))
        #expect(MessageText.fits(String(repeating: "中", count: 15_000)))
        #expect(!MessageText.fits(String(repeating: "中", count: 15_001)))
        #expect(!MessageText.fits(String(repeating: "\n", count: 23_000)))
        #expect(MessageText.fits(String(repeating: "中", count: 7_500), editing: true))
        #expect(!MessageText.fits(String(repeating: "中", count: 7_501), editing: true))
    }
}
