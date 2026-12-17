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

    // 两把校验位正确的恢复密码（0x8B 0x01 + 32 字节 + 异或校验，Base58），测试里现造的，不是谁的真钥匙。
    private let valid = "EsTB FJSP AFgX YALd KLBg LA1J 8NYd 7sY7 hyhG 7n1u FtU2 F9YR"
    private let other = "EsUF ia7p puCk QNbt VA41 cpuh yxFr 2KE1 8ugM sgXr HeNs bdMV"

    @Test func checksum() {
        #expect(RecoveryKeyFormat.hasValidChecksum(valid))
        #expect(RecoveryKeyFormat.hasValidChecksum(other))
        #expect(RecoveryKeyFormat.hasValidChecksum(sample))
        #expect(RecoveryKeyFormat.hasValidChecksum(valid.replacingOccurrences(of: " ", with: "")))
        // 认错一个字（相机把 B 看成 8）：校验位就对不上。
        #expect(!RecoveryKeyFormat.hasValidChecksum(valid.replacingOccurrences(of: "EsTB", with: "EsT8")))
        #expect(!RecoveryKeyFormat.hasValidChecksum("EsTB FJSP"))
    }

    @Test func scannedLines() {
        let groups = valid.split(separator: " ").map(String.init)
        let line1 = groups[0..<4].joined(separator: " ")
        let line2 = groups[4..<8].joined(separator: " ")
        let line3 = groups[8..<12].joined(separator: " ")
        // 打印出来分三行，上面有标题、下面有说明。
        #expect(RecoveryKeyFormat.fromScan(["Beam 聊天恢复密码", line1, line2, line3, "存到安全的地方"]) == valid)
        // 英文标题全是恢复密码里有的字母，也不碍事。
        #expect(RecoveryKeyFormat.fromScan(["Beam recovery key", line1, line2, line3]) == valid)
        // 一整行认出来，组之间的空格认丢了几个。
        #expect(RecoveryKeyFormat.fromScan([valid.replacingOccurrences(of: " ", with: "")]) == valid)
        // 少了一行、认错一个字：都不算。
        #expect(RecoveryKeyFormat.fromScan([line1, line2]) == nil)
        #expect(RecoveryKeyFormat.fromScan([line1.replacingOccurrences(of: "B", with: "8"), line2, line3]) == nil)
    }
}

