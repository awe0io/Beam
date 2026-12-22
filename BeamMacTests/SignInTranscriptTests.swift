import BeamCore
import Foundation
import Testing
@testable import Beam

/// 登录 / 注册那段“聊天”从上到下有什么：发出去、等、没过、回去改，气泡各在各的位置。
@Suite struct SignInTranscriptTests {
    private typealias Done = SignInModel.CompletedStep

    private func ids(
        completed: [SignInModel.CompletedStep] = [], step: SignInModel.Step, isRevealed: Bool = true,
        pending: SignInTranscript.Pending? = nil, error: String? = nil
    ) -> [String] {
        SignInTranscript.items(
            notice: nil, completed: completed, step: step, isRevealed: isRevealed, pending: pending, error: error
        ).map(\.id)
    }

    @Test func startsWithDotsThenTheQuestion() {
        #expect(ids(step: .mode, isRevealed: false) == ["typing"])
        #expect(ids(step: .mode) == ["question-1", "extras-1"])
    }

    /// 等服务器：回答已经在右边，下面打点；过了以后是同一条（id 不变），不重新出场。
    @Test func pendingAnswerKeepsItsIdentityWhenDone() {
        let mode = Done(step: .mode, value: "注册")
        let waiting = ids(completed: [mode], step: .username, pending: .init(step: .username, value: "lin"))
        #expect(waiting == ["question-1", "answer-1", "question-2", "answer-2", "typing"])
        let done = ids(completed: [mode, Done(step: .username, value: "lin")], step: .password, isRevealed: false)
        #expect(done == ["question-1", "answer-1", "question-2", "answer-2", "typing"])
    }

    /// 没过：回答收走，原处是一句哪里不对；还在等的时候不显示上一次的错。
    @Test func errorReplacesTheAnswer() {
        #expect(ids(step: .username, error: "被占了") == ["question-2", "error"])
        #expect(ids(step: .username, pending: .init(step: .username, value: "lin"), error: "被占了")
            == ["question-2", "answer-2", "typing"])
    }

    /// 服务器说用户名不行、退回用户名那一步：密码那条不能还挂着。
    @Test func pendingFromAnotherStepIsDropped() {
        #expect(ids(step: .username, pending: .init(step: .password, value: "x")) == ["question-2"])
    }

    @Test func passwordIsAlwaysMasked() {
        #expect(SignInTranscript.value(for: .password, text: "abc") == SignInTranscript.maskedPassword)
        #expect(SignInTranscript.value(for: .password, text: "a much longer password") == SignInTranscript.maskedPassword)
        #expect(SignInTranscript.value(for: .username, text: " lin ") == "lin")
        let items = SignInTranscript.items(
            notice: nil, completed: [Done(step: .password, value: "secret")], step: .invite,
            isRevealed: true, pending: nil, error: nil)
        #expect(items.contains(.answer(.password, value: SignInTranscript.maskedPassword, isPending: false, isLatest: true)))
    }

    /// 只有最后一条做完的写“轻点可修改”，等服务器时不写。
    @Test func onlyTheLatestAnswerShowsTheHint() {
        let completed = [Done(step: .mode, value: "注册"), Done(step: .username, value: "lin")]
        func latest(_ pending: SignInTranscript.Pending?) -> [SignInModel.Step] {
            SignInTranscript.items(notice: nil, completed: completed, step: .password, isRevealed: true, pending: pending, error: nil)
                .compactMap { if case .answer(let step, _, _, true) = $0 { step } else { nil } }
        }
        #expect(latest(nil) == [.username])
        #expect(latest(.init(step: .password, value: "")) == [])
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
