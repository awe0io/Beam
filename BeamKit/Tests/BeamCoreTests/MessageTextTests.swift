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
}
