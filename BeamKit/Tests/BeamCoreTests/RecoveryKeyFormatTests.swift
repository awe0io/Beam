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
}
