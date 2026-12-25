import Foundation
import Testing
@testable import BeamCore

/// 接受私聊邀请以后补记 `m.direct`：缺的补上，原来的一个不少，看不懂的不碰。
struct DirectChatsTests {
    private func decode(_ content: String?) throws -> [String: [String]] {
        let content = try #require(content)
        return try JSONDecoder().decode([String: [String]].self, from: Data(content.utf8))
    }

    @Test func addsWhatIsMissingAndKeepsTheRest() throws {
        let current = Data(#"{"@amy:example.com":["!a:example.com"],"@bob:example.com":["!old:example.com"]}"#.utf8)
        let content = DirectChats.adding(
            ["!b:example.com": "@bob:example.com", "!c:example.com": "@carol:example.com"], to: current)
        #expect(try decode(content) == [
            "@amy:example.com": ["!a:example.com"],
            "@bob:example.com": ["!old:example.com", "!b:example.com"],
            "@carol:example.com": ["!c:example.com"],
        ])
    }

    /// 从来没有过私聊的账号，服务器上没有这一项（404）。
    @Test func startsANewListWhenThereIsNone() throws {
        #expect(try decode(DirectChats.adding(["!b:example.com": "@bob:example.com"], to: nil)) == ["@bob:example.com": ["!b:example.com"]])
    }

    /// 都记着了就不写。记在别人名下也算：SDK 只看有没有这个会话。
    @Test func writesNothingWhenEverythingIsThere() {
        let current = Data(#"{"@bob:example.com":["!b:example.com"],"@amy:example.com":["!c:example.com"]}"#.utf8)
        #expect(DirectChats.adding(["!b:example.com": "@bob:example.com", "!c:example.com": "@carol:example.com"], to: current) == nil)
        #expect(DirectChats.adding([:], to: nil) == nil)
    }

    /// 看不懂的不整份盖掉；里面有一项写法不对，别的照样留着。
    @Test func neverThrowsAwayWhatItCannotRead() throws {
        #expect(DirectChats.adding(["!b:example.com": "@bob:example.com"], to: Data("[]".utf8)) == nil)
        let odd = Data(#"{"@amy:example.com":["!a:example.com"],"x":1}"#.utf8)
        let content = try #require(DirectChats.adding(["!b:example.com": "@bob:example.com"], to: odd))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        #expect(object["@amy:example.com"] as? [String] == ["!a:example.com"])
        #expect(object["@bob:example.com"] as? [String] == ["!b:example.com"])
        #expect(object["x"] as? Int == 1)
    }
}
