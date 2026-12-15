import Foundation
import Testing
@testable import BeamCore

@Suite struct RecoveryKeyFormatTests {
    /// Matrix 规范里的示例恢复密钥。
    private let sample = "EsTc LW2K PGiF wKEA 3As5 g5c4 BXwk qeeJ ZJV8 Q9fu gUMN UE4d"

    @Test func groupsEveryFourCharacters() {
        #expect(RecoveryKeyFormat.grouped("EsTcLW2KPGiF") == "EsTc LW2K PGiF")
        #expect(RecoveryKeyFormat.grouped("EsTcL") == "EsTc L")
        #expect(RecoveryKeyFormat.grouped("EsTc ") == "EsTc")
        // 粘贴进来的带换行、多余空格也整理好。
        #expect(RecoveryKeyFormat.grouped(" EsTc\nLW2K   PGiF \n") == "EsTc LW2K PGiF")
        #expect(RecoveryKeyFormat.grouped(sample) == sample)
        #expect(RecoveryKeyFormat.grouped("") == "")
    }

    @Test func sampleKeyIsComplete() {
        #expect(RecoveryKeyFormat.count(sample) == 48)
        #expect(RecoveryKeyFormat.isComplete(sample))
        #expect(!RecoveryKeyFormat.isComplete(String(sample.dropLast())))
    }

    @Test func flagsCharactersBase58DoesNotUse() {
        #expect(RecoveryKeyFormat.invalidCharacters("Es0c OIl0") == ["0", "O", "I", "l"])
        #expect(RecoveryKeyFormat.invalidCharacters(sample).isEmpty)
        let withZero = "0" + sample.dropFirst()
        #expect(!RecoveryKeyFormat.isComplete(withZero))
    }

    @Test func extractsTheKeyFromTheSavedFile() {
        let key = "EsTc LW2K PGiF 8cHh 2bQm 9vNz wXyA bCdE fGhJ kLmN pQrS tUvW"
        let file = RecoveryKeyFile.contents(key: key, userID: "@alice:example.com", date: Date(timeIntervalSince1970: 0))
        #expect(RecoveryKeyFormat.extract(from: file) == key)
        // 连着 48 个、没分组的也认。
        #expect(RecoveryKeyFormat.extract(from: "我的：" + key.replacingOccurrences(of: " ", with: "") + "。") == key)
        #expect(RecoveryKeyFormat.extract(from: "Beam 聊天恢复密码\n账号：@alice:example.com") == nil)
        #expect(RecoveryKeyFormat.extract(from: "EsTc LW2K") == nil)
    }
}
