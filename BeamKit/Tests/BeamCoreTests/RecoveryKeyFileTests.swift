import Foundation
import Testing
@testable import BeamCore

@Suite struct RecoveryKeyFileTests {
    private let date = Date(timeIntervalSince1970: 1_797_229_800) // 2026-12-14 06:30 UTC
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    @Test func fileNameHasAccountAndTime() {
        #expect(RecoveryKeyFile.fileName(localpart: "alice", date: date, timeZone: tokyo, locale: .zhHans) == "Beam 聊天恢复密码 alice 2026-12-14 1530.txt")
        #expect(RecoveryKeyFile.fileName(localpart: "alice", date: date, timeZone: tokyo, locale: .english) == "Beam recovery key alice 2026-12-14 1530.txt")
    }

    @Test func fileNameHasNoColonsOrSlashes() {
        let name = RecoveryKeyFile.fileName(localpart: "a/b:c", date: date, timeZone: tokyo)
        #expect(!name.contains(":"))
        #expect(!name.contains("/"))
    }

    @Test func contentsCarryKeyAndAccount() {
        let text = RecoveryKeyFile.contents(key: "EsTc LW2K", userID: "@alice:beam.awe0.com", date: date, timeZone: tokyo)
        #expect(text.contains("EsTc LW2K"))
        #expect(text.contains("@alice:beam.awe0.com"))
        #expect(text.contains("2026-12-14 15:30"))
    }
}
