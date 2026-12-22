import BeamCore
import Foundation
import Testing
@testable import Beam

/// 分步登录 / 注册状态机：顶部已完成小条、光束导轨充能进度、自建服务器进退与邀请码跨服切换。
@Suite struct SignInModelTests {
    @MainActor @Test func completedStepsTrackProgressAndHidePassword() {
        let model = SignInModel()
        #expect(model.step == .mode)
        #expect(model.completed.isEmpty)

        model.choose(.register)
        #expect(model.step == .username)
        #expect(model.completed.isEmpty)

        model.usernameText = "lin"
        // 格式对了能继续，但没查过有没有被占：不打勾，光也不填满。
        #expect(model.currentInputIsValid)
        #expect(!model.isInputVerified)
        #expect(model.inputProgress < 1)

        model.step = .invite
        #expect(model.completed.map(\.step) == [.password])

        model.edit(.mode)
        #expect(model.step == .mode)
        #expect(model.movedBack)
        #expect(model.completed.isEmpty)
    }

    @MainActor @Test func registerPasswordChargesConduitUpToEightCharacters() {
        let model = SignInModel()
        model.choose(.register)
        model.step = .password

        #expect(model.inputProgress == 0)
        model.password = "1234"
        #expect(!model.currentInputIsValid)
        #expect(model.inputProgress == 0.5)

        model.password = "12345678"
        #expect(model.currentInputIsValid)
        #expect(model.inputProgress == 1)
    }

    @MainActor @Test func goBackFromUnfinishedOwnServerResetsToBeamServer() {
        let model = SignInModel()
        model.useOwnServer()
        #expect(model.step == .server)
        #expect(model.usesOwnServer)
        #expect(model.serverText.isEmpty)

        model.goBack()
        #expect(model.step == .mode)
        #expect(!model.usesOwnServer)
        #expect(model.server == SignInModel.defaultServerURL)
    }

    /// 邀请文字写着别的服务器：点一下换过去，域名填好、邀请码留着。
    @MainActor @Test func inviteFromAnotherServerSwitchesOver() {
        let model = SignInModel()
        model.step = .invite
        model.inviteCode = "来 Beam 和我聊天吧。下载 Beam，注册时填这个邀请码：\n\nabc123\n\n注册时先把服务器改成 chat.example.org。"
        model.inviteCodeChanged()
        #expect(model.inviteCode == "abc123")
        #expect(model.inviteServer == "chat.example.org")
        model.useInviteServer()
        #expect(model.step == .server)
        #expect(model.serverText == "chat.example.org")
        #expect(model.usesOwnServer)
        #expect(model.inviteCode == "abc123")
        #expect(model.inviteServer == nil)
    }
}
