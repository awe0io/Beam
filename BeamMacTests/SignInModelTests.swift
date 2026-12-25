import BeamCore
import Foundation
import Synchronization
import Testing
@testable import Beam

extension AppTests {
    /// 分步登录 / 注册，对着假服务器走。
    @Suite @MainActor struct SignIn {
        /// 用邮箱登录、注册要邮箱和邀请码的服务器；验证码是 246810，邀请码是 abc123。记下每次请求。
        /// `used@example.com` 注册过了，密码是 password123；用户名 taken 被占了。
        private final class Server: Sendable {
            let requests = Mutex<[(route: String, body: String)]>([])
            /// 装没装 Beam 的邮箱服务。
            let hasEmail: Bool
            /// 登录都连不上。
            let isLoginDown = Mutex(false)
            /// 账户 ID 随机给（服务器有登记）。
            let assignsID: Bool
            /// 接下来几次注册说名字被占了。
            let takenReplies = Mutex(0)

            init(hasEmail: Bool, assignsID: Bool) {
                self.hasEmail = hasEmail
                self.assignsID = assignsID
            }

            func bodies(_ route: String) -> [String] {
                requests.withLock { $0.filter { $0.route == route }.map(\.body) }
            }

            func answer(_ route: String, _ body: String) -> (Int, String) {
                requests.withLock { $0.append((route, body)) }
                let flows = #""flows":[{"stages":["m.login.registration_token","m.login.email.identity"]}],"session":"S1""#
                let notFound = (404, #"{"errcode":"M_NOT_FOUND"}"#)
                switch route {
                case "GET /_matrix/client/v3/register/available":
                    return (200, #"{"available":true}"#)
                case Route.info:
                    return hasEmail ? (200, #"{"code_length":6,"code_lifetime":600,"login":true,"usernames":\#(assignsID)}"#) : notFound
                case Route.send:
                    if body.contains("down@example.com") { return (500, #"{"errcode":"M_UNKNOWN"}"#) }
                    return body.contains("used@example.com") ? (400, #"{"errcode":"M_THREEPID_IN_USE"}"#) : (200, #"{"sid":"sid1"}"#)
                case Route.sendReset:
                    return body.contains("used@example.com") ? (200, #"{"sid":"sid2"}"#) : (400, #"{"errcode":"M_THREEPID_NOT_FOUND"}"#)
                case Route.verify:
                    return body.contains("246810") ? (200, "{}") : (400, #"{"errcode":"IO.AWE0.BEAM_CODE_WRONG","tries_left":4}"#)
                case Route.reset:
                    return body.contains("sid2") ? (200, "{}") : (401, "{\(flows),\"errcode\":\"M_FORBIDDEN\"}")
                case Route.login:
                    if isLoginDown.withLock({ $0 }) { return (502, "{}") }
                    return body.contains("password123") || body.contains("new-password")
                        ? (200, Self.account) : (403, #"{"errcode":"M_FORBIDDEN","error":""}"#)
                case Route.register:
                    let isTaken = takenReplies.withLock { left in
                        guard left > 0, body.contains(#""username""#) else { return false }
                        left -= 1
                        return true
                    }
                    if isTaken { return (400, #"{"errcode":"M_USER_IN_USE"}"#) }
                    if body.contains("abc123") { return (200, Self.account) }
                    if body.contains("m.login.registration_token") {
                        return (401, "{\(flows),\"completed\":[\"m.login.email.identity\"],\"errcode\":\"M_FORBIDDEN\"}")
                    }
                    return (401, body.contains(#""auth""#) ? "{\(flows),\"completed\":[\"m.login.email.identity\"]}" : "{\(flows)}")
                default: return notFound
                }
            }

            private static let account = #"{"user_id":"@lin:beam.awe0.com","access_token":"token-1","device_id":"DEV1"}"#
        }

        private enum Route {
            static let register = "POST /_matrix/client/v3/register"
            static let send = "POST /_matrix/client/v3/register/email/requestToken"
            static let sendReset = "POST /_matrix/client/v3/account/password/email/requestToken"
            static let reset = "POST /_matrix/client/v3/account/password"
            static let info = "GET /_beam/email"
            static let verify = "POST /_beam/email/verify"
            static let login = "POST /_beam/email/login"
        }

        private func start(hasEmail: Bool = true, assignsID: Bool = false) throws -> (Server, AppModel, SignInModel) {
            let server = Server(hasEmail: hasEmail, assignsID: assignsID)
            // UserDefaults 本身线程安全，只是没标 Sendable。
            nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: "BeamMacTests-\(UUID().uuidString)"))
            let session = RESTMatrixSession(
                store: InMemoryCredentialStore(), deviceName: "Beam Mac",
                client: StubServer.client { server.answer($0, $1) }, defaults: defaults)
            return (server, AppModel(matrix: session) { _, _ in FakeChatService { _ in } }, SignInModel())
        }

        /// 填好邮箱、收到验证码、核对过，停在设密码。
        private func verifyEmail(_ model: SignInModel, _ app: AppModel) async {
            await model.choose(.register, with: app)
            model.emailText = "lin@example.com"
            await model.submit(with: app)
            model.codeText = "246810"
            await model.submit(with: app)
        }

        // MARK: 登录和注册一个入口

        /// 边打边说还差什么，写对了打勾；域名像是打错了给一个改法，点了替他改。
        @Test func theEmailIsCheckedWhileTyping() async throws {
            let (_, app, model) = try start()
            await model.continueWithEmail(with: app)
            var states: [SignInModel.Rule.State] = []
            for text in ["", "lin", "lin@", "lin@gmial.com", "lin @gmail.com"] {
                model.emailText = text
                states.append(try #require(model.rules.first).state)
                #expect(!model.isInputVerified)
            }
            #expect(states == [.waiting, .waiting, .waiting, .met, .problem])
            #expect(model.emailSuggestion == nil)
            model.emailText = "lin@gmial.com"
            #expect(model.emailSuggestion == "lin@gmail.com")
            model.acceptEmailSuggestion()
            #expect(model.emailText == "lin@gmail.com")
            #expect(model.emailSuggestion == nil)
            #expect(model.isInputVerified)
        }

        /// 注册过的邮箱直接输密码，不发信；退回去换成没注册过的就建新账号，再换回来又是登录。
        @Test func theEmailDecidesBetweenSigningInAndRegistering() async throws {
            let (server, app, model) = try start()
            #expect(model.mergesEntries)
            await model.continueWithEmail(with: app)
            #expect(model.step == .email)
            #expect(server.bodies(Route.register).isEmpty)
            model.emailText = "used@example.com"
            await model.submit(with: app)
            #expect(model.step == .password)
            #expect(model.mode == .signIn)
            #expect(model.error == nil)
            #expect(model.emailCode.sent == nil)
            #expect(model.canResetPassword)
            model.password = "wrong"

            model.goBack()
            model.emailText = "lin@example.com"
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.mode == .register)
            #expect(model.inviteFollows)
            #expect(model.password.isEmpty)
            #expect(model.completed.map(\.value) == ["lin@example.com"])
            #expect(model.rules.contains { $0.id == "new" })
            model.codeText = "246810"
            await model.submit(with: app)
            #expect(model.step == .password)
            model.password = "password456"

            // 没换邮箱：填过的还在，不重新收码。
            model.goBack()
            await model.submit(with: app)
            #expect(model.step == .password)
            #expect(model.password == "password456")
            #expect(server.bodies(Route.send).count == 2)

            model.edit(.email)
            model.emailText = "used@example.com"
            await model.submit(with: app)
            #expect(model.mode == .signIn)
            #expect(model.password.isEmpty)
            model.password = "password123"
            await model.submit(with: app)
            #expect(app.session?.userID.localpart == "lin")
        }

        /// 信没发出去：留在邮箱一步说清楚，不能当成注册过。
        @Test func aFailedCodeStaysOnTheEmail() async throws {
            let (_, app, model) = try start()
            await model.continueWithEmail(with: app)
            model.emailText = "down@example.com"
            await model.submit(with: app)
            #expect(model.step == .email)
            #expect(model.error == MatrixAccountError.emailNotSent.message)
        }

        /// 不会用邮箱登录的服务器分不出来：首屏还是登录、注册两个按钮。
        @Test func plainMatrixServersKeepTwoEntries() async throws {
            let (_, app, model) = try start(hasEmail: false)
            await model.continueWithEmail(with: app)
            #expect(model.step == .username)
            #expect(!model.decidesByEmail)
            #expect(!model.mergesEntries)
        }

        // MARK: 登录

        @Test func signsInWithEmail() async throws {
            let (server, app, model) = try start()
            await model.choose(.signIn, with: app)
            #expect(model.step == .email)
            model.emailText = " used@example.com "
            await model.submit(with: app)
            #expect(model.step == .password)
            #expect(model.completed.map(\.value) == ["used@example.com"])
            model.password = "wrong"
            await model.submit(with: app)
            #expect(model.error == MatrixAccountError.wrongEmailOrPassword.message)
            model.password = "password123"
            await model.submit(with: app)
            #expect(app.session?.userID.localpart == "lin")
            #expect(server.bodies(Route.login).last?.contains("used@example.com") == true)
        }

        /// 不会用邮箱登录的服务器照旧用用户名，也不提忘了密码。
        @Test func plainMatrixServersUseTheUsername() async throws {
            let (_, app, model) = try start(hasEmail: false)
            await model.choose(.signIn, with: app)
            #expect(model.step == .username)
            model.usernameText = "lin"
            await model.submit(with: app)
            #expect(model.step == .password)
            #expect(!model.canResetPassword)
            model.goBack()
            #expect(model.step == .username)
            model.goBack()
            #expect(model.step == .mode)

            await model.choose(.register, with: app)
            #expect(model.step == .password)
        }

        @Test func forgottenPasswordIsResetByEmail() async throws {
            let (server, app, model) = try start()
            await model.choose(.signIn, with: app)
            model.emailText = "used@example.com"
            await model.submit(with: app)
            #expect(model.canResetPassword)
            await model.forgotPassword(with: app)
            #expect(model.step == .code)
            #expect(!model.movedBack)

            // 想起来了：退回去还是登录；再点一次不重复发。
            model.goBack()
            #expect(model.step == .password)
            #expect(model.mode == .signIn)
            await model.forgotPassword(with: app)
            #expect(server.bodies(Route.sendReset).count == 1)

            model.codeText = "246810"
            #expect(model.codeTextChanged())
            await model.submit(with: app)
            #expect(model.step == .newPassword)
            model.newPassword = "short"
            await model.submit(with: app)
            #expect(server.bodies(Route.reset).isEmpty)

            // 密码改好了、登录没连上：停在密码一步，新密码填着。
            model.newPassword = "new-password"
            server.isLoginDown.withLock { $0 = true }
            await model.submit(with: app)
            #expect(server.bodies(Route.reset).count == 1)
            #expect(model.step == .password)
            #expect(model.password == "new-password")
            #expect(model.error != nil)
            server.isLoginDown.withLock { $0 = false }
            await model.submit(with: app)
            #expect(app.session != nil)
            #expect(server.bodies(Route.reset).count == 1)
        }

        // MARK: 注册

        @Test func registersStepByStep() async throws {
            let (server, app, model) = try start()
            await model.choose(.register, with: app)
            #expect(model.step == .email)
            #expect(model.inviteFollows)

            model.emailText = "lin@"
            await model.submit(with: app)
            #expect(model.error != nil)
            #expect(server.bodies(Route.send).isEmpty)

            model.emailText = "used@example.com"
            await model.submit(with: app)
            #expect(model.step == .email)
            #expect(model.error == MatrixAccountError.emailTaken.message)

            model.emailText = " lin+beam@example.com "
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.emailCode.sent?.email == "lin+beam@example.com")
            #expect(model.emailCode.wait(at: .now) > 50)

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

            #expect(model.step == .password)
            #expect(model.rules.first?.state == .waiting)
            model.password = "1234"
            #expect(model.rules.first?.state == .waiting)
            #expect(model.rules.first?.text.contains("4") == true)
            await model.submit(with: app)
            #expect(model.step == .password)
            model.password = "password123"
            #expect(model.isInputVerified)
            #expect(model.rules.first?.state == .met)
            await model.submit(with: app)

            #expect(model.step == .name)
            model.nameText = " 林 "
            #expect(model.rules.first?.text.contains("林") == true)
            await model.submit(with: app)

            #expect(model.step == .username)
            #expect(model.completed.map(\.step) == [.email])
            model.usernameText = "lin:example.org"
            await model.submit(with: app)
            #expect(model.step == .username)
            model.usernameText = "lin"
            // 格式对了能继续，但还没查过有没有被占：不打勾。
            #expect(model.currentInputIsValid)
            #expect(!model.isInputVerified)
            #expect(model.rules.map(\.state) == [.met, .waiting, .info])
            await model.submit(with: app)
            #expect(model.step == .invite)
            #expect(model.completed.map(\.step) == [.email, .username])

            // 邀请码错了留在这一步，接着同一个会话，不用重新收验证码。
            model.inviteCode = "nope"
            await model.submit(with: app)
            #expect(model.step == .invite)
            #expect(model.error == MatrixAccountError.invalidRegistrationToken.message)
            #expect(server.bodies(Route.register).last?.contains(#""session":"S1""#) == true)
            model.inviteCode = "abc123"
            await model.submit(with: app)
            let session = try #require(app.session)
            #expect(server.bodies(Route.verify).count == 2)
            // 姓名去掉空格记着，连上了就传。
            #expect(app.pendingName == "林" || app.chat != nil)
            UserDefaults.standard.removeObject(forKey: "pendingDisplayName.\(session.userID)")
        }

        /// 账户 ID 随机给：不问用户名，填完姓名（不能空着）就去注册。
        @Test func theAccountIDIsAssigned() async throws {
            let (server, app, model) = try start(assignsID: true)
            await verifyEmail(model, app)
            model.password = "password123"
            await model.submit(with: app)
            #expect(model.step == .name)
            // 问过一次要不要邀请码，不算注册。
            let asked = server.bodies(Route.register).count
            for blank in ["", "  ", "\u{200B}"] {
                model.nameText = blank
                #expect(!model.currentInputIsValid)
                await model.submit(with: app)
                #expect(model.step == .name)
                #expect(model.error != nil)
            }
            #expect(server.bodies(Route.register).count == asked)

            model.nameText = "林"
            await model.submit(with: app)
            #expect(model.step == .invite)
            let first = try #require(Self.username(in: server.bodies(Route.register).last))
            #expect(first.wholeMatch(of: /b[0-9]{7}/) != nil)
            model.inviteCode = "abc123"
            await model.submit(with: app)
            let session = try #require(app.session)
            // 前后是同一个：上一次没成就接着用它。
            #expect(Self.username(in: server.bodies(Route.register).last) == first)
            UserDefaults.standard.removeObject(forKey: "pendingDisplayName.\(session.userID)")
        }

        /// 随机的撞上了别人的：换一个再来，不用人管。
        @Test func aTakenRandomIDIsReplaced() async throws {
            let (server, app, model) = try start(assignsID: true)
            await verifyEmail(model, app)
            model.password = "not-registered"
            await model.submit(with: app)
            model.nameText = "林"
            let asked = server.bodies(Route.register).count
            server.takenReplies.withLock { $0 = 1 }
            await model.submit(with: app)
            #expect(model.step == .invite)
            #expect(model.error == nil)
            let tried = Set(server.bodies(Route.register).dropFirst(asked).compactMap { Self.username(in: $0) })
            #expect(tried.count == 2)
        }

        /// 上次其实注册成了、回应丢了：再来一次说被占，拿刚填的邮箱和密码登上去。
        @Test func aLostRegistrationIsPickedUp() async throws {
            let (server, app, model) = try start(assignsID: true)
            await verifyEmail(model, app)
            model.password = "password123"
            await model.submit(with: app)
            model.nameText = "林"
            server.takenReplies.withLock { $0 = 1 }
            await model.submit(with: app)
            let session = try #require(app.session)
            #expect(server.bodies(Route.login).count == 1)
            UserDefaults.standard.removeObject(forKey: "pendingDisplayName.\(session.userID)")
        }

        private static func username(in body: String?) -> String? {
            guard let body, let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
            return json["username"] as? String
        }

        /// 退回邮箱没改就不再发一封，核对过的连码都不用再填；换了邮箱才发，而且是新的一次验证。
        @Test func goingBackDoesNotResendUnlessTheAddressChanges() async throws {
            let (server, app, model) = try start()
            await model.choose(.register, with: app)
            model.emailText = "a@example.com"
            await model.submit(with: app)
            model.goBack()
            #expect(model.step == .email)
            #expect(model.movedBack)
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(server.bodies(Route.send).count == 1)
            await model.resendCode(with: app)
            #expect(server.bodies(Route.send).count == 1)

            model.codeText = "246810"
            await model.submit(with: app)
            #expect(model.step == .password)
            model.goBack()
            #expect(model.step == .email)
            await model.submit(with: app)
            #expect(model.step == .password)
            #expect(server.bodies(Route.send).count == 1)

            model.edit(.email)
            model.emailText = "b@example.com"
            await model.submit(with: app)
            #expect(model.step == .code)
            #expect(model.emailCode.sent?.email == "b@example.com")
            #expect(model.emailCode.proof == nil)
            #expect(server.bodies(Route.send).count == 2)
        }

        /// 换邮箱没发成：退回原来的邮箱，原来那个码照样能用。
        @Test func failedAddressChangeKeepsTheOldCode() async throws {
            let (server, app, model) = try start()
            await model.choose(.register, with: app)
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
            #expect(server.bodies(Route.send).count == 2)
            model.codeText = "246810"
            #expect(model.codeTextChanged())
            await model.submit(with: app)
            #expect(model.step == .password)
        }

        // MARK: 换服务器

        @Test func goBackFromUnfinishedOwnServerResetsToBeamServer() throws {
            let (_, _, model) = try start()
            model.useOwnServer()
            #expect(model.step == .server)
            #expect(model.usesOwnServer)
            #expect(model.serverText.isEmpty)

            model.goBack()
            #expect(model.step == .mode)
            #expect(!model.usesOwnServer)
            #expect(model.server == SignInModel.defaultServerURL)
        }

        /// 邀请文字写着别的服务器：点一下换过去，域名填好、邀请码留着；没换就退回邀请码。
        @Test func inviteFromAnotherServerSwitchesOver() async throws {
            let (_, app, model) = try start()
            await verifyEmail(model, app)
            model.password = "password123"
            await model.submit(with: app)
            await model.submit(with: app)
            model.usernameText = "lin"
            await model.submit(with: app)
            #expect(model.step == .invite)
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

    @Suite struct EmailInput {
        @Test func acceptsRealAddressesOnly() {
            for good in ["a@b.co", "lin+beam@mail.example.com", " 名字@example.com "] { #expect(EmailCode.email(from: good) != nil, "\(good)") }
            for bad in ["", "a", "a@b", "@b.co", "a@", "a@.co", "a@b.", "a b@c.co", "a@b@c.co"] { #expect(EmailCode.email(from: bad) == nil, "\(bad)") }
        }

        @Test func picksTheCodeOutOfPastedText() {
            #expect(EmailCode.code(from: "123 456") == "123456")
            #expect(EmailCode.code(from: "1234567") == "123456")
            #expect(EmailCode.code(from: "2026 年 246810 是你的验证码，10 分钟") == "246810")
            #expect(EmailCode.code(from: "abc") == "")
        }
    }
}
