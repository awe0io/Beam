import BeamCore
import Testing
@testable import Beam

extension AppTests {
    /// 群里“邀请成员”选的名单。
    @MainActor @Suite struct MemberPickerTests {
        private let amy = DirectContact(user: MatrixUserID(localpart: "b1000001", server: "beam.test"), name: "小艾")
        private let bob = DirectContact(user: MatrixUserID(localpart: "b1000002", server: "beam.test"), name: "小宝")

        /// 一个成了、一个没成：再点一次只请没成的，成了的也不能再选。
        @Test func retryInvitesOnlyTheRest() async throws {
            let chat = FakeChatService()
            chat.uninvitable.withLock { $0 = [bob.user] }
            let picker = MemberPickerModel()
            picker.toggle(amy)
            picker.toggle(bob)

            #expect(try await picker.invite(to: "!group", using: chat).map(\.name) == ["小艾"])
            #expect(picker.members.map(\.name) == ["小宝"])
            picker.toggle(amy)
            #expect(picker.members.map(\.name) == ["小宝"])

            chat.uninvitable.withLock { $0 = [] }
            #expect(try await picker.invite(to: "!group", using: chat).map(\.name) == ["小宝"])
            #expect(picker.members.isEmpty)
            #expect(chat.invitations.withLock { $0 } == [[amy.user, bob.user], [bob.user]])
        }
    }
}
