import Foundation
import Testing
@testable import BeamMatrix

/// 屏蔽名单整份写回服务器时的样子（协议测试 `t_blocked_users` 核对服务器认这个）。
struct BlockedUsersTests {
    @Test func listsEveryBlockedUser() throws {
        let content = try MatrixChatService.blockedUsersContent(["@amy:example.com", "@bob:example.com"])
        let decoded = try JSONDecoder().decode([String: [String: [String: String]]].self, from: Data(content.utf8))
        #expect(decoded == ["ignored_users": ["@amy:example.com": [:], "@bob:example.com": [:]]])
    }

    /// 最后一个也取消了：写空名单，不是没有这一项。
    @Test func anEmptyListIsStillWritten() throws {
        #expect(try MatrixChatService.blockedUsersContent([]) == #"{"ignored_users":{}}"#)
    }
}
