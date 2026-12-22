import BeamCore
import Foundation
import Synchronization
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

extension AppTests {
    /// 注册时的邮箱、验证码两步，对着假服务器走。
    @Suite @MainActor struct EmailSignUp {
        /// 要邮箱和邀请码；验证码是 246810；`used@example.com` 注册过了。记下每次请求。
        private final class Server: Sendable {
            let requests = Mutex<[(route: String, body: String)]>([])

            func bodies(_ route: String) -> [String] {
                requests.withLock { $0.filter { $0.route == route }.map(\.body) }
            }

            func answer(_ route: String, _ body: String) -> (Int, String) {
                requests.withLock { $0.append((route, body)) }
                let flows = #""flows":[{"stages":["m.login.registration_token","m.login.email.identity"]}],"session":"S1""#
                switch route {
                case SignUp.available: return (200, #"{"available":true}"#)
                case SignUp.info: return (200, #"{"code_length":6,"code_lifetime":600}"#)
                case SignUp.send:
                    if body.contains("down@example.com") { return (500, #"{"errcode":"M_UNKNOWN"}"#) }
                    return body.contains("used@example.com") ? (400, #"{"errcode":"M_THREEPID_IN_USE"}"#) : (200, #"{"sid":"sid1"}"#)
                case SignUp.verify:
                    return body.contains("246810") ? (200, "{}") : (400, #"{"errcode":"IO.AWE0.BEAM_CODE_WRONG","tries_left":4}"#)
                case SignUp.register:
                    if body.contains("m.login.registration_token") {
                        return (401, "{\(flows),\"completed\":[\"m.login.email.identity\"],\"errcode\":\"M_FORBIDDEN\"}")
                    }
                    let done = body.contains("m.login.email.identity") || body.contains(#""auth""#)
                    return (401, done ? "{\(flows),\"completed\":[\"m.login.email.identity\"]}" : "{\(flows)}")
                default: return (404, #"{"errcode":"M_NOT_FOUND"}"#)
                }
            }
        }

        private enum SignUp {
            static let available = "GET /_matrix/client/v3/register/available"
            static let register = "POST /_matrix/client/v3/register"
            static let send = "POST /_matrix/client/v3/register/email/requestToken"
            static let info = "GET /_beam/email"
            static let verify = "POST /_beam/email/verify"
        }

        private func start() async throws -> (Server, AppModel, SignInModel) {
            let server = Server()
            // UserDefaults 本身线程安全，只是没标 Sendable。
            nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: "BeamMacTests-\(UUID().uuidString)"))
            let session = RESTMatrixSession(
                store: InMemoryCredentialStore(), deviceName: "Beam Mac",
                client: StubServer.client { server.answer($0, $1) }, defaults: defaults)
            let app = AppModel(matrix: session) { _, _ in FakeChatService { _ in } }
            let model = SignInModel()
            model.choose(.register)
            model.usernameText = "lin"
            await model.submit(with: app)
            model.password = "password123"
            await model.submit(with: app)
            return (server, app, model)
        }

        @Test func emailThenCodeThenInvite() async throws {
            let (server, app, model) = try await start()
            #expect(model.step == .email)
            #expect(model.inviteFollows)

            model.emailText = "lin@"
            await model.submit(with: app)
            #expect(model.error != nil)
            #expect(server.bodies(SignUp.send).isEmpty)

            model.emailText = "used@example.com"
            await model.submit(with: app)
            #expect(model.step == .email)
            #expect(model.error == MatrixAccountError.emailTaken.message)

            model.emailText = " lin+beam@example.com "
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.sentTo == "lin+beam@example.com")
            #expect(model.resendWait(at: .now) > 50)
            #expect(model.completed.map(\.step) == [.username, .email])

            model.codeText = "111111"
            #expect(model.codeTextChanged())
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.error == MatrixAccountError.wrongEmailCode(triesLeft: 4).message)
            // 同一个错码不自动再交。
            #expect(!model.codeTextChanged())

            model.codeText = "你的 Beam 验证码是 246810\n10 分钟内有效"
            #expect(model.codeTextChanged())
            #expect(model.codeText == "246810")
            await model.submit(with: app)
            #expect(model.step == .invite)

            // 邀请码错了留在这一步，接着同一个会话，不用重新收验证码。
            model.inviteCode = "nope"
            await model.submit(with: app)
            #expect(model.step == .invite)
            #expect(model.error == MatrixAccountError.invalidRegistrationToken.message)
            #expect(server.bodies(SignUp.register).last?.contains(#""session":"S1""#) == true)
            #expect(server.bodies(SignUp.verify).count == 2)
        }

        /// 退回邮箱没改就不再发一封；换了邮箱才发，而且是新的一次验证。
        @Test func goingBackDoesNotResendUnlessTheAddressChanges() async throws {
            let (server, app, model) = try await start()
            model.emailText = "a@example.com"
            await model.submit(with: app)
            model.goBack()
            #expect(model.step == .email)
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(server.bodies(SignUp.send).count == 1)
            await model.resendCode(with: app)
            #expect(server.bodies(SignUp.send).count == 1)

            model.goBack()
            model.emailText = "b@example.com"
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.sentTo == "b@example.com")
            #expect(server.bodies(SignUp.send).count == 2)
        }

        /// 换邮箱没发成：退回原来的邮箱，原来那个码照样能用。
        @Test func failedAddressChangeKeepsTheOldCode() async throws {
            let (server, app, model) = try await start()
            model.emailText = "a@example.com"
            await model.submit(with: app)
            model.goBack()
            model.emailText = "down@example.com"
            await model.submit(with: app)
            #expect(model.step == .email)
            #expect(model.error != nil)

            model.emailText = "a@example.com"
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(server.bodies(SignUp.send).count == 2)
            model.codeText = "246810"
            #expect(model.codeTextChanged())
            await model.submit(with: app)
            #expect(model.step == .invite)
        }
    }

    @Suite struct EmailInput {
        @Test func acceptsRealAddressesOnly() {
            for good in ["a@b.co", "lin+beam@mail.example.com", " 名字@example.com "] { #expect(SignInModel.email(from: good) != nil, "\(good)") }
            for bad in ["", "a", "a@b", "@b.co", "a@", "a@.co", "a@b.", "a b@c.co", "a@b@c.co"] { #expect(SignInModel.email(from: bad) == nil, "\(bad)") }
        }

        @Test func picksTheCodeOutOfPastedText() {
            #expect(SignInModel.code(from: "123 456") == "123456")
            #expect(SignInModel.code(from: "1234567") == "123456")
            #expect(SignInModel.code(from: "2026 年 246810 是你的验证码，10 分钟") == "246810")
            #expect(SignInModel.code(from: "abc") == "")
        }
    }
}
