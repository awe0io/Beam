import Foundation
import Synchronization
import Testing
@testable import BeamCore

// 响应的格式照本机 tuwunel v2.1.0（scripts/dev-tuwunel.sh）实际返回的抄。

// MARK: - URLProtocol 桩

struct RecordedRequest: Sendable {
    var method: String
    var path: String
    var query: String?
    var authorization: String?
    var body: Data?

    var json: [String: Any] {
        guard let body, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
        return object
    }
}

struct StubReply: Sendable {
    var status: Int
    var body: String

    static func json(_ status: Int, _ body: String) -> StubReply { StubReply(status: status, body: body) }
    /// 连不上（断网）。
    static let offline = StubReply(status: -1, body: "")
}

final class StubServer: Sendable {
    typealias Handler = @Sendable (RecordedRequest) -> StubReply

    private struct State {
        var handler: Handler?
        var log: [RecordedRequest] = []
    }

    private let state = Mutex(State())
    static let shared = StubServer()

    /// 换上这一个测试的路由，清空记录，返回走桩的 URLSession。
    func session(_ handler: @escaping Handler) -> URLSession {
        state.withLock { $0 = State(handler: handler) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    var log: [RecordedRequest] { state.withLock { $0.log } }

    func handle(_ request: RecordedRequest) -> StubReply {
        state.withLock { state in
            state.log.append(request)
            return state.handler?(request) ?? .json(404, #"{"errcode":"M_NOT_FOUND","error":"no stub"}"#)
        }
    }
}

final class StubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path() ?? "",
            query: request.url?.query(),
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            body: request.httpBody ?? request.httpBodyStream.map(Self.readAll)
        )
        let reply = StubServer.shared.handle(recorded)
        guard reply.status > 0, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

// MARK: - 测试

private let base = URL(string: "https://beam.example.com")!
private let versionsOK = StubReply.json(200, #"{"versions":["v1.11","v1.12"],"unstable_features":{}}"#)
private let notFound = StubReply.json(404, #"{"errcode":"M_NOT_FOUND","error":"M_NOT_FOUND: Not found."}"#)
private let credentials = MatrixCredentials(
    userID: "@lin:beam.example.com", deviceID: "DEV1", homeserver: base, accessToken: "token-1")

/// 每个用到的地方一份独立的 UserDefaults：没存上令牌的记录不跨测试、不留到下次跑。
private func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: "beam.tests.\(UUID().uuidString)")!
}

/// 用同一个桩（URLProtocol 的路由是全局的），所以串行跑。
@Suite(.serialized) struct MatrixAccountClientTests {
    private func makeClient(_ handler: @escaping StubServer.Handler) -> MatrixAccountClient {
        MatrixAccountClient(session: StubServer.shared.session(handler))
    }

    // MARK: 发现

    @Test func discoveryFollowsWellKnown() async throws {
        let client = makeClient { request in
            switch (request.path) {
            case "/.well-known/matrix/client":
                .json(200, #"{"m.homeserver":{"base_url":"https://matrix.example.com/"}}"#)
            case "/_matrix/client/versions" where request.query == nil:
                versionsOK
            default:
                notFound
            }
        }
        let url = try await client.discoverHomeserver(" Example.com ")
        #expect(url.absoluteString == "https://matrix.example.com")
        let log = StubServer.shared.log
        #expect(log.map(\.path) == ["/.well-known/matrix/client", "/_matrix/client/versions"])
    }

    @Test func discoveryNeverDowngradesToHTTP() async throws {
        // .well-known 把 https 的服务器指向明文的局域网地址：不跟，用填的地址本身。
        let client = makeClient { request in
            switch request.path {
            case "/.well-known/matrix/client":
                .json(200, #"{"m.homeserver":{"base_url":"http://192.168.1.2:8008"}}"#)
            case "/_matrix/client/versions":
                versionsOK
            default:
                notFound
            }
        }
        let url = try await client.discoverHomeserver("beam.example.com")
        #expect(url == base)
    }

    @Test func discoveryFallsBackToTheServerItself() async throws {
        // 本机 tuwunel 没配 .well-known，回 404。
        let client = makeClient { request in
            request.path == "/_matrix/client/versions" ? versionsOK : notFound
        }
        let url = try await client.discoverHomeserver("beam.example.com")
        #expect(url == base)
    }

    @Test func discoveryRejectsNonMatrixServers() async {
        let client = makeClient { _ in .json(200, "<html>hello</html>") }
        await #expect(throws: MatrixAccountError.notMatrixServer) {
            try await client.discoverHomeserver("example.com")
        }
        await #expect(throws: MatrixAccountError.notMatrixServer) {
            try await client.discoverHomeserver("not a server")
        }
    }

    @Test func discoveryOffline() async {
        let client = makeClient { _ in .offline }
        await #expect(throws: MatrixAccountError.cannotConnect) {
            try await client.discoverHomeserver("beam.example.com")
        }
    }

    // MARK: 登录

    @Test func loginSendsPasswordWithUserIdentifier() async throws {
        let client = makeClient { _ in
            .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"abc","home_server":"beam.example.com","device_id":"nA8Oh7piiu"}"#)
        }
        let result = try await client.login(homeserver: base, localpart: "lin", password: "pw", deviceName: "Beam iPhone")
        #expect(result == MatrixCredentials(userID: "@lin:beam.example.com", deviceID: "nA8Oh7piiu", homeserver: base, accessToken: "abc"))

        let request = try #require(StubServer.shared.log.first)
        #expect(request.method == "POST")
        #expect(request.path == "/_matrix/client/v3/login")
        let body = request.json
        #expect(body["type"] as? String == "m.login.password")
        #expect(body["password"] as? String == "pw")
        #expect(body["initial_device_display_name"] as? String == "Beam iPhone")
        let identifier = try #require(body["identifier"] as? [String: Any])
        #expect(identifier["type"] as? String == "m.id.user")
        #expect(identifier["user"] as? String == "lin")
    }

    @Test func loginWrongPassword() async {
        let client = makeClient { _ in
            .json(403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: Wrong username or password."}"#)
        }
        await #expect(throws: MatrixAccountError.wrongCredentials) {
            try await client.login(homeserver: base, localpart: "lin", password: "bad", deviceName: "Beam iPhone")
        }
    }

    // MARK: 注册

    @Test func registerWithRegistrationTokenTakesTwoSteps() async throws {
        let client = makeClient { request in
            guard let auth = request.json["auth"] as? [String: Any] else {
                return .json(401, #"{"flows":[{"stages":["m.login.registration_token"]}],"session":"S1"}"#)
            }
            guard auth["type"] as? String == "m.login.registration_token",
                  auth["token"] as? String == "beam-dev-token",
                  auth["session"] as? String == "S1"
            else { return .json(400, #"{"errcode":"M_BAD_JSON","error":"bad"}"#) }
            return .json(200, #"{"access_token":"tok","user_id":"@alice:beam.example.com","device_id":"tjyTJs3E1j"}"#)
        }
        let result = try await client.register(
            homeserver: base, localpart: "alice", password: "pw-alice-1", registrationToken: " beam-dev-token ", deviceName: "Beam Mac")
        #expect(result == MatrixCredentials(userID: "@alice:beam.example.com", deviceID: "tjyTJs3E1j", homeserver: base, accessToken: "tok"))

        let log = StubServer.shared.log
        #expect(log.count == 2)
        #expect(log.allSatisfy { $0.method == "POST" && $0.path == "/_matrix/client/v3/register" })
        #expect(log[0].json["auth"] == nil)
        #expect(log[0].json["username"] as? String == "alice")
        #expect(log[1].json["password"] as? String == "pw-alice-1")
        #expect(log[1].json["initial_device_display_name"] as? String == "Beam Mac")
    }

    @Test func registerAsksForATokenOnlyWhenNeeded() async {
        let client = makeClient { _ in
            .json(401, #"{"flows":[{"stages":["m.login.registration_token"]}],"session":"S1"}"#)
        }
        await #expect(throws: RegistrationPaused(need: .invite, session: "S1")) {
            try await client.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: nil, deviceName: "Beam iPhone")
        }
        #expect(StubServer.shared.log.count == 1)
    }

    @Test func registerWithWrongToken() async {
        let client = makeClient { request in
            if request.json["auth"] == nil {
                return .json(401, #"{"flows":[{"stages":["m.login.registration_token"]}],"session":"S1"}"#)
            }
            return .json(401, #"{"flows":[{"stages":["m.login.registration_token"]}],"session":"S2","errcode":"M_FORBIDDEN","error":"Invalid registration token."}"#)
        }
        await #expect(throws: MatrixAccountError.invalidRegistrationToken) {
            try await client.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: "nope", deviceName: "Beam iPhone")
        }
        #expect(StubServer.shared.log.count == 2)
    }

    /// 要邮箱的服务器（tuwunel 把邀请码列在前面）：先停下来要邮箱，再要邀请码，最后带着同一个 session 注册好。
    @Test func registerVerifiesEmailThenAsksForAnInvite() async throws {
        let client = makeClient { request in
            let flows = #""flows":[{"stages":["m.login.registration_token","m.login.email.identity"]}],"session":"S1""#
            if request.path == "/_beam/email" { return .json(200, #"{"code_length":6,"code_lifetime":600}"#) }
            guard let auth = request.json["auth"] as? [String: Any] else { return .json(401, "{\(flows)}") }
            guard auth["session"] as? String == "S1" else { return .json(403, #"{"errcode":"M_FORBIDDEN","error":"UIAA session does not exist."}"#) }
            switch auth["type"] as? String {
            case "m.login.email.identity":
                let creds = auth["threepid_creds"] as? [String: String]
                guard creds == ["sid": "sid1", "client_secret": "secret1"] else {
                    return .json(401, "{\(flows),\"errcode\":\"M_FORBIDDEN\",\"error\":\"Email address has not been validated.\"}")
                }
                return .json(401, "{\(flows),\"completed\":[\"m.login.email.identity\"]}")
            case "m.login.registration_token":
                return .json(200, #"{"access_token":"tok","user_id":"@alice:beam.example.com","device_id":"D"}"#)
            default:
                return .json(401, "{\(flows),\"completed\":[\"m.login.email.identity\"]}")
            }
        }
        func register(token: String? = nil, email: EmailProof? = nil, session: String? = nil) async throws -> MatrixCredentials {
            try await client.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: token,
                                      email: email, session: session, deviceName: "Beam iPhone")
        }
        let proof = EmailProof(sid: "sid1", clientSecret: "secret1")
        await #expect(throws: RegistrationPaused(need: .email(inviteFollows: true), session: "S1")) { try await register() }
        await #expect(throws: MatrixAccountError.registrationExpired) { try await register(email: EmailProof(sid: "x", clientSecret: "y")) }
        await #expect(throws: RegistrationPaused(need: .invite, session: "S1")) { try await register(email: proof) }
        // 邀请码那一步接着同一个 session，不再交一遍邮箱。
        let before = StubServer.shared.log.count
        let done = try await register(token: "invite", email: proof, session: "S1")
        #expect(done.accessToken == "tok")
        let last = StubServer.shared.log.dropFirst(before).compactMap { ($0.json["auth"] as? [String: Any])?["type"] as? String }
        #expect(last == ["m.login.registration_token"])
        await #expect(throws: MatrixAccountError.registrationExpired) { try await register(token: "invite", email: proof, session: "gone") }
    }

    // MARK: 邮箱登录

    /// 断网、限流、服务器出错都不能当成“不用邮箱”。
    @Test func emailSupport() async throws {
        #expect(try await makeClient { _ in .json(200, #"{"code_length":6,"login":true}"#) }.emailSupport(homeserver: base)
            == EmailSupport(sendsCodes: true, signsIn: true))
        #expect(try await makeClient { _ in .json(200, #"{"code_length":6}"#) }.emailSupport(homeserver: base)
            == EmailSupport(sendsCodes: true, signsIn: false))
        #expect(try await makeClient { _ in .json(200, #"{"code_length":6,"login":true,"usernames":true}"#) }
            .emailSupport(homeserver: base).usernames)
        #expect(try await makeClient { _ in .json(404, #"{"errcode":"M_UNRECOGNIZED"}"#) }.emailSupport(homeserver: base) == .none)
        await #expect(throws: MatrixAccountError.rateLimited) { try await makeClient { _ in .json(429, "{}") }.emailSupport(homeserver: base) }
        await #expect(throws: MatrixAccountError.cannotConnect) { try await makeClient { _ in .json(502, "{}") }.emailSupport(homeserver: base) }
        await #expect(throws: (any Error).self) { try await makeClient { _ in .offline }.emailSupport(homeserver: base) }
    }

    @Test func emailLogin() async throws {
        let client = makeClient { request in
            request.path == "/_beam/email/login" && request.json["password"] as? String == "right"
                ? .json(200, #"{"access_token":"tok","user_id":"@lin:beam.example.com","device_id":"D"}"#)
                : .json(403, #"{"errcode":"M_FORBIDDEN","error":""}"#)
        }
        let done = try await client.login(homeserver: base, email: "a@example.com", password: "right", deviceName: "Beam iPhone")
        #expect(done.userID == "@lin:beam.example.com")
        #expect(StubServer.shared.log.last?.json["email"] as? String == "a@example.com")
        #expect(StubServer.shared.log.last?.json["initial_device_display_name"] as? String == "Beam iPhone")
        await #expect(throws: MatrixAccountError.wrongEmailOrPassword) {
            try await client.login(homeserver: base, email: "a@example.com", password: "wrong", deviceName: "Beam iPhone")
        }
    }

    @Test func emailPasswordReset() async throws {
        let client = makeClient { request in
            switch request.path {
            case "/_matrix/client/v3/account/password/email/requestToken":
                request.json["email"] as? String == "a@example.com"
                    ? .json(200, #"{"sid":"sid1"}"#) : .json(400, #"{"errcode":"M_THREEPID_NOT_FOUND","error":""}"#)
            case "/_matrix/client/v3/account/password":
                ((request.json["auth"] as? [String: Any])?["threepid_creds"] as? [String: String])?["sid"] == "sid1"
                    ? .json(200, "{}") : .json(401, #"{"flows":[],"session":"S","errcode":"M_FORBIDDEN","error":""}"#)
            default: .json(404, #"{"errcode":"M_UNRECOGNIZED","error":""}"#)
            }
        }
        func send(_ email: String) async throws -> String {
            try await client.sendEmailCode(homeserver: base, email: email, for: .resetPassword, clientSecret: "secret1", attempt: 1)
        }
        #expect(try await send("a@example.com") == "sid1")
        await #expect(throws: MatrixAccountError.emailNotRegistered) { try await send("b@example.com") }
        try await client.resetPassword(
            homeserver: base, proof: EmailProof(sid: "sid1", clientSecret: "secret1"), new: "new-password", signOutOtherDevices: true)
        let body = StubServer.shared.log.last?.json
        #expect(body?["new_password"] as? String == "new-password")
        #expect(body?["logout_devices"] as? Bool == true)
        await #expect(throws: MatrixAccountError.registrationExpired) {
            try await client.resetPassword(
                homeserver: base, proof: EmailProof(sid: "gone", clientSecret: "x"), new: "new-password", signOutOtherDevices: false)
        }
    }

    /// 要邮箱、但不会发验证码的服务器（只会发链接）：当场说不支持，不让人白填。
    @Test func emailRegistrationNeedsTheCodeService() async {
        let client = makeClient { request in
            request.path == "/_beam/email"
                ? .json(404, #"{"errcode":"M_UNRECOGNIZED","error":"Not found"}"#)
                : .json(401, #"{"flows":[{"stages":["m.login.email.identity"]}],"session":"S1"}"#)
        }
        await #expect(throws: MatrixAccountError.unsupportedRegistration) {
            try await client.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: nil, deviceName: "Beam iPhone")
        }
    }

    @Test func emailCodeRequests() async throws {
        let client = makeClient { request in
            switch (request.path, request.json["email"] as? String, request.json["code"] as? String) {
            case ("/_matrix/client/v3/register/email/requestToken", "a@example.com", _):
                .json(200, #"{"sid":"sid1"}"#)
            case ("/_matrix/client/v3/register/email/requestToken", "used@example.com", _):
                .json(400, #"{"errcode":"M_THREEPID_IN_USE","error":"in use"}"#)
            case ("/_matrix/client/v3/register/email/requestToken", "bad", _):
                .json(400, #"{"errcode":"M_INVALID_PARAM","error":"malformed"}"#)
            case ("/_matrix/client/v3/register/email/requestToken", _, _):
                .json(500, #"{"errcode":"M_UNKNOWN","error":"Failed to send email"}"#)
            case ("/_beam/email/verify", _, "123456"): .json(200, "{}")
            case ("/_beam/email/verify", _, "000000"): .json(400, #"{"errcode":"IO.AWE0.BEAM_CODE_WRONG","error":"Wrong code","tries_left":3}"#)
            default: .json(400, #"{"errcode":"IO.AWE0.BEAM_CODE_EXPIRED","error":"expired"}"#)
            }
        }
        func send(_ email: String) async throws -> String {
            try await client.sendEmailCode(homeserver: base, email: email, clientSecret: "secret1", attempt: 2)
        }
        #expect(try await send("a@example.com") == "sid1")
        #expect(StubServer.shared.log.last?.json["send_attempt"] as? Int == 2)
        #expect(StubServer.shared.log.last?.json["client_secret"] as? String == "secret1")
        await #expect(throws: MatrixAccountError.emailTaken) { try await send("used@example.com") }
        await #expect(throws: MatrixAccountError.invalidEmail) { try await send("bad") }
        await #expect(throws: MatrixAccountError.emailNotSent) { try await send("other@example.com") }

        let proof = EmailProof(sid: "sid1", clientSecret: "secret1")
        try await client.verifyEmailCode(homeserver: base, proof: proof, code: "123456")
        await #expect(throws: MatrixAccountError.wrongEmailCode(triesLeft: 3)) {
            try await client.verifyEmailCode(homeserver: base, proof: proof, code: "000000")
        }
        await #expect(throws: MatrixAccountError.emailCodeExpired) {
            try await client.verifyEmailCode(homeserver: base, proof: proof, code: "111111")
        }
    }

    @Test func registerWithTakenOrBadUsername() async {
        let taken = makeClient { _ in
            .json(400, #"{"errcode":"M_USER_IN_USE","error":"M_USER_IN_USE: User ID is not available."}"#)
        }
        await #expect(throws: MatrixAccountError.usernameTaken) {
            try await taken.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: "t", deviceName: "Beam iPhone")
        }
        let invalid = makeClient { _ in
            .json(400, #"{"errcode":"M_INVALID_USERNAME","error":"M_INVALID_USERNAME: Username al ice contains disallowed characters"}"#)
        }
        await #expect(throws: MatrixAccountError.invalidUsername) {
            try await invalid.register(homeserver: base, localpart: "al ice", password: "pw", registrationToken: "t", deviceName: "Beam iPhone")
        }
    }

    @Test func registerWithUnsupportedStages() async {
        let client = makeClient { _ in
            .json(401, #"{"flows":[{"stages":["m.login.recaptcha","m.login.email.identity"]}],"session":"S1"}"#)
        }
        await #expect(throws: MatrixAccountError.unsupportedRegistration) {
            try await client.register(homeserver: base, localpart: "alice", password: "pw", registrationToken: "t", deviceName: "Beam iPhone")
        }
    }

    @Test func usernameAvailability() async throws {
        let client = makeClient { request in
            request.query == "username=bob"
                ? .json(200, #"{"available":true}"#)
                : .json(400, #"{"errcode":"M_USER_IN_USE","error":"M_USER_IN_USE: User ID is not available."}"#)
        }
        try await client.checkUsernameAvailable(homeserver: base, localpart: "bob")
        await #expect(throws: MatrixAccountError.usernameTaken) {
            try await client.checkUsernameAvailable(homeserver: base, localpart: "alice")
        }
        #expect(StubServer.shared.log.allSatisfy { $0.method == "GET" && $0.path == "/_matrix/client/v3/register/available" })
    }

    // MARK: 令牌

    @Test func whoamiSendsTheToken() async throws {
        let client = makeClient { _ in .json(200, #"{"user_id":"@lin:beam.example.com","device_id":"DEV1"}"#) }
        #expect(try await client.whoami(credentials) == "@lin:beam.example.com")
        let request = try #require(StubServer.shared.log.first)
        #expect(request.path == "/_matrix/client/v3/account/whoami")
        #expect(request.authorization == "Bearer token-1")
    }

    @Test func whoamiWithRevokedToken() async {
        let client = makeClient { _ in .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"M_UNKNOWN_TOKEN: Unknown access token."}"#) }
        await #expect(throws: MatrixAccountError.invalidToken) {
            try await client.whoami(credentials)
        }
    }

    @Test func logoutToleratesRevokedToken() async throws {
        let client = makeClient { _ in .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"M_UNKNOWN_TOKEN: Unknown access token."}"#) }
        try await client.logout(credentials)
        let request = try #require(StubServer.shared.log.first)
        #expect(request.method == "POST")
        #expect(request.path == "/_matrix/client/v3/logout")
        #expect(request.authorization == "Bearer token-1")
    }

    // MARK: RESTMatrixSession（凭据存取）

    private func makeSession(store: InMemoryCredentialStore, _ handler: @escaping StubServer.Handler) -> RESTMatrixSession {
        RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: makeClient(handler), defaults: isolatedDefaults())
    }

    @Test func signInStoresCredentialsAndSignOutClearsThem() async throws {
        let store = InMemoryCredentialStore()
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/login":
                .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"abc","device_id":"D2"}"#)
            case "/_matrix/client/v3/logout":
                .json(200, "{}")
            default:
                notFound
            }
        }
        #expect(session.restoredSession == nil)
        let info = try await session.signIn(SignInRequest(homeserver: base, localpart: "lin", password: "pw"))
        #expect(info == SessionInfo(userID: MatrixUserID(localpart: "lin", server: "beam.example.com"), homeserver: base, deviceID: "D2"))
        #expect(try store.load()?.accessToken == "abc")
        // 新登录配一把 32 字节的数据库密钥，和令牌存在一起。
        #expect(try store.load()?.storeKey?.count == 32)

        // 重开 App：从存的凭据恢复，不联网。
        let reopened = RESTMatrixSession(
            store: store, deviceName: "Beam iPhone", client: makeClient { _ in .offline }, defaults: isolatedDefaults())
        #expect(reopened.restoredSession == info)

        await session.signOut()
        #expect(try store.load() == nil)
        #expect(StubServer.shared.log.isEmpty == false)
    }

    @Test func secondSignInIsRejectedAndItsTokenRevoked() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/login":
                .json(200, #"{"user_id":"@bob:beam.example.com","access_token":"other","device_id":"D3"}"#)
            case "/_matrix/client/v3/logout":
                .json(200, "{}")
            default:
                notFound
            }
        }
        await #expect(throws: MatrixAccountError.alreadySignedIn) {
            try await session.signIn(SignInRequest(homeserver: base, localpart: "bob", password: "pw"))
        }
        // 先登录的那个原样留着。
        #expect(try store.load() == credentials)
        #expect(await session.credentials() == credentials)
    }

    @Test func oldCredentialsWithoutStoreKeyStillDecode() throws {
        let json = #"{"userID":"@lin:beam.example.com","deviceID":"D","homeserver":"https://beam.example.com","accessToken":"t"}"#
        let decoded = try JSONDecoder().decode(MatrixCredentials.self, from: Data(json.utf8))
        #expect(decoded.storeKey == nil)
        #expect(decoded.accessToken == "t")
    }

    @Test func signOutClearsEvenWhenOffline() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { _ in .offline }
        #expect(await session.signOut() == false)
        #expect(try store.load() == nil)
        #expect(await session.credentials() == nil)
    }

    /// 退出时把这个账号的本机库记成待删（App 删干净了再销账），断网退出也一样。
    @Test func signOutRecordsLocalStoreForRemoval() async throws {
        let suite = "beam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = InMemoryCredentialStore(credentials)
        let session = RESTMatrixSession(
            store: store, deviceName: "Beam iPhone", client: makeClient { _ in .offline }, defaults: defaults)
        await session.signOut()
        let check = try #require(UserDefaults(suiteName: suite))
        #expect(AbandonedStores.pending(defaults: check) == ["lin_beam_example_com-DEV1"])
    }

    /// 上次记了待删、凭据却还在（钥匙串没清掉）：重开读到同一份凭据，它的库正在用，从名单里拿掉。
    @Test func restoredSessionKeepsItsStore() throws {
        let suite = "beam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        AbandonedStores.record("lin_beam_example_com-DEV1", defaults: defaults)
        AbandonedStores.record("old-folder", defaults: defaults)
        let session = RESTMatrixSession(
            store: InMemoryCredentialStore(credentials), deviceName: "Beam iPhone",
            client: makeClient { _ in .offline }, defaults: defaults)
        #expect(session.restoredSession != nil)
        let check = try #require(UserDefaults(suiteName: suite))
        #expect(AbandonedStores.pending(defaults: check) == ["old-folder"])
    }

    @Test func localStoreFolderNames() {
        #expect(credentials.localStoreFolder == "lin_beam_example_com-DEV1")
        var scanned = credentials
        scanned.storeFolder = "F00D"
        #expect(scanned.localStoreFolder == "F00D")
    }

    /// 软退出（令牌过期但设备还在）时退出：本机照样清，但要报告设备没删掉。
    @Test func softLoggedOutSignOutReportsDeviceKept() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            request.path == "/_matrix/client/v3/logout"
                ? .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"expired","soft_logout":true}"#) : notFound
        }
        #expect(await session.signOut() == false)
        #expect(try store.load() == nil)
    }

    /// 先让服务器删设备再清本机：logout 请求带的是还没清掉的令牌，成功了报告成功。
    @Test func signOutRevokesBeforeForgetting() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            request.path == "/_matrix/client/v3/logout" ? .json(200, "{}") : notFound
        }
        #expect(await session.signOut() == true)
        #expect(try store.load() == nil)
        #expect(StubServer.shared.log.contains { $0.path == "/_matrix/client/v3/logout" })
    }

    @Test func validateDropsRevokedToken() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { _ in
            .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"M_UNKNOWN_TOKEN: Unknown access token."}"#)
        }
        #expect(session.restoredSession?.userID.description == "@lin:beam.example.com")
        #expect(await session.validate() == .invalid)
        #expect(try store.load() == nil)
        #expect(await session.validate() == .signedOut)
    }

    @Test func softLogoutKeepsDataAndReauthenticatesSameDevice() async throws {
        var keyed = credentials
        keyed.storeKey = Data(repeating: 9, count: 32)
        let store = InMemoryCredentialStore(keyed)
        let expired = makeSession(store: store) { _ in
            .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"expired","soft_logout":true}"#)
        }
        #expect(await expired.validate() == .softLoggedOut)
        // 软退出不清本机凭据（数据库密钥还在）。
        #expect(try store.load() == keyed)

        let session = makeSession(store: store) { request in
            request.path == "/_matrix/client/v3/login"
                ? .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"token-2","device_id":"DEV1"}"#)
                : notFound
        }
        _ = try await session.reauthenticate(password: "pw")
        let login = try #require(StubServer.shared.log.last)
        let body = try #require(login.body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["device_id"] as? String == "DEV1")
        let saved = try #require(try store.load())
        #expect(saved.accessToken == "token-2")
        #expect(saved.storeKey == keyed.storeKey)
    }

    @Test func reauthenticateRejectsReplacedDevice() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/login":
                .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"token-3","device_id":"NEW"}"#)
            case "/_matrix/client/v3/logout":
                .json(200, "{}")
            default:
                notFound
            }
        }
        await #expect(throws: MatrixAccountError.deviceReplaced) {
            try await session.reauthenticate(password: "pw")
        }
        #expect(try store.load() == credentials)
    }

    /// 备份删了、注销那一步失败：如实报“删了一半”，凭据留着、账号照常能用（#118）。
    @Test func deactivationFailingAfterBackupDeletionSaysSo() async throws {
        let store = InMemoryCredentialStore(credentials)
        let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/delete_devices":
                request.json["auth"] == nil ? .json(401, uia) : .json(200, "{}")
            case "/_matrix/client/v3/account/deactivate":
                request.json["auth"] == nil ? .json(401, uia) : .json(500, #"{"errcode":"M_UNKNOWN","error":"boom"}"#)
            default:
                notFound
            }
        }
        await #expect(throws: MatrixAccountError.deactivationIncomplete) {
            try await session.deactivate(password: "pw-1")
        }
        #expect(try store.load() == credentials)
    }

    /// 删备份删到一半断网：备份可能已经少了，如实报“删了一半”，不去注销（第二轮审查）。
    @Test func backupDeletionFailingHalfwaySaysSo() async throws {
        let store = InMemoryCredentialStore(credentials)
        let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let session = makeSession(store: store) { request in
            switch (request.method, request.path) {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                request.json["auth"] == nil ? .json(401, uia) : .json(200, "{}")
            case ("GET", "/_matrix/client/v3/room_keys/version"):
                .json(200, #"{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{},"count":0,"etag":"1","version":"1"}"#)
            case ("DELETE", "/_matrix/client/v3/room_keys/version/1"):
                .offline
            default:
                notFound
            }
        }
        await #expect(throws: MatrixAccountError.deactivationIncomplete) {
            try await session.deactivate(password: "pw-1")
        }
        #expect(!StubServer.shared.log.contains { $0.path.contains("account/deactivate") })
        #expect(try store.load() == credentials)
    }

    /// 注销的回复丢了、再试时令牌已经作废：上一次其实成了，当成注销成功、清掉凭据（第二轮审查）。
    @Test func deactivationWhoseReplyWasLostCountsAsDone() async throws {
        let store = InMemoryCredentialStore(credentials)
        let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let attempts = Counter()
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/delete_devices":
                return request.json["auth"] == nil ? .json(401, uia) : .json(200, "{}")
            case "/_matrix/client/v3/account/deactivate":
                if request.json["auth"] == nil {
                    return attempts.next() == 0
                        ? .json(401, uia)
                        : .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"Unknown access token."}"#)
                }
                return .offline
            default:
                return notFound
            }
        }
        try await session.deactivate(password: "pw-1")
        #expect(try store.load() == nil)
    }

    /// 注销的回复丢了，再试时服务器说密码不对（账号注销后有的版本这么回，#183）：问一次令牌还认不认再定。
    @Test(arguments: [
        (.json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"Unknown access token."}"#), nil),
        (.json(403, #"{"errcode":"M_USER_DEACTIVATED","error":"deactivated"}"#), nil),
        (.json(200, #"{"user_id":"@lin:beam.example.com"}"#), .deactivationIncomplete),
        (.json(502, "bad gateway"), .deactivationUncertain),
        (.offline, .deactivationUncertain),
    ] as [(StubReply, MatrixAccountError?)])
    func deactivationRetryRefusedAsksWhetherItWorked(whoami: StubReply, expected: MatrixAccountError?) async throws {
        let store = InMemoryCredentialStore(credentials)
        let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let refused = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1","errcode":"M_FORBIDDEN","error":"Invalid username or password."}"#
        let attempts = Counter()
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/delete_devices":
                return request.json["auth"] == nil ? .json(401, uia) : .json(200, "{}")
            case "/_matrix/client/v3/account/deactivate":
                if request.json["auth"] == nil { return .json(401, uia) }
                return attempts.next() == 0 ? .offline : .json(401, refused)
            case "/_matrix/client/v3/account/whoami":
                return whoami
            default:
                return notFound
            }
        }
        var thrown: MatrixAccountError?
        do { try await session.deactivate(password: "pw-1") } catch let error as MatrixAccountError { thrown = error }
        #expect(thrown == expected)
        // 确认注销了才清凭据。
        #expect(try store.load() == (expected == nil ? nil : credentials))
    }

    /// 两次都没收到回复：不知道成了没有，不说“账号还在”，凭据留着（第二轮审查）。
    @Test func deactivationWithoutAnyReplyIsUncertain() async throws {
        let store = InMemoryCredentialStore(credentials)
        let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v3/delete_devices":
                request.json["auth"] == nil ? .json(401, uia) : .json(200, "{}")
            case "/_matrix/client/v3/account/deactivate":
                request.json["auth"] == nil ? .json(401, uia) : .offline
            default:
                notFound
            }
        }
        await #expect(throws: MatrixAccountError.deactivationUncertain) {
            try await session.deactivate(password: "pw-1")
        }
        #expect(try store.load() == credentials)
    }

    /// 被管理员锁定：tuwunel v2.1.1 回 401 M_USER_LOCKED + soft_logout（本机实测）。不当成连不上，也不清凭据。
    @Test func validateReportsLockedAccountAndKeepsToken() async throws {
        let store = InMemoryCredentialStore(credentials)
        let locked = makeSession(store: store) { _ in
            .json(401, #"{"errcode":"M_USER_LOCKED","soft_logout":true,"error":"M_USER_LOCKED: This account has been locked."}"#)
        }
        #expect(await locked.validate() == .locked)
        #expect(try store.load() == credentials)
    }

    @Test func validateKeepsTokenWhenServerUnreachable() async throws {
        let store = InMemoryCredentialStore(credentials)
        let offline = makeSession(store: store) { _ in .offline }
        #expect(await offline.validate() == .unreachable)
        #expect(try store.load() == credentials)

        let broken = makeSession(store: store) { _ in .json(502, "bad gateway") }
        #expect(await broken.validate() == .unreachable)
        #expect(try store.load() == credentials)

        let fine = makeSession(store: store) { _ in .json(200, #"{"user_id":"@lin:beam.example.com"}"#) }
        #expect(await fine.validate() == .valid)
    }

    // MARK: 扫码登录（OAuth）的会话

    private var oauthCredentials: MatrixCredentials {
        MatrixCredentials(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", homeserver: base, accessToken: "access-1",
            storeKey: Data(repeating: 7, count: 32), refreshToken: "refresh-1",
            oauthData: #"{"client_id":"client-abc","issuer":"https://beam.example.com/"}"#, storeFolder: "F00D")
    }

    @Test func oldCredentialsWithoutOAuthFieldsStillDecode() throws {
        let json = #"{"userID":"@lin:beam.example.com","deviceID":"D","homeserver":"https://beam.example.com","accessToken":"t"}"#
        let decoded = try JSONDecoder().decode(MatrixCredentials.self, from: Data(json.utf8))
        #expect(decoded.refreshToken == nil)
        #expect(decoded.oauthData == nil)
        #expect(decoded.storeFolder == nil)
        #expect(!decoded.usesOAuth)
    }

    @Test func oauthSessionIsNotCheckedWithWhoami() async throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        // 访问令牌可能过期了：问 whoami 会被误判成失效。不该发任何请求。
        let session = makeSession(store: store) { _ in
            .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#)
        }
        #expect(session.restoredSession?.usesOAuth == true)
        #expect(await session.validate() == .valid)
        #expect(StubServer.shared.log.isEmpty)
        #expect(try store.load() == oauthCredentials)
    }

    @Test func oauthSessionCannotReauthenticateWithPassword() async throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        let session = makeSession(store: store) { _ in notFound }
        await #expect(throws: MatrixAccountError.invalidToken) {
            try await session.reauthenticate(password: "pw")
        }
        #expect(StubServer.shared.log.isEmpty)
    }

    @Test func oauthSignOutRevokesTokens() async throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_matrix/client/v1/auth_metadata":
                .json(200, #"{"issuer":"https://beam.example.com/","revocation_endpoint":"https://beam.example.com/_tuwunel/oidc/revoke"}"#)
            case "/_tuwunel/oidc/revoke":
                .json(200, "{}")
            default:
                notFound
            }
        }
        #expect(await session.signOut() == true)
        #expect(try store.load() == nil)
        let revokes = StubServer.shared.log.filter { $0.path == "/_tuwunel/oidc/revoke" }
        #expect(revokes.count == 2)
        let first = try #require(revokes.first?.body.flatMap { String(data: $0, encoding: .utf8) })
        #expect(first == "client_id=client-abc&token=refresh-1&token_type_hint=refresh_token")
        // 不走 /logout：过期的访问令牌在那里只会得到 401。
        #expect(!StubServer.shared.log.contains { $0.path == "/_matrix/client/v3/logout" })
    }

    /// 吊销地址不是签发方的（别的主机、别的端口、HTTP、别的 scheme、空的、没有）：一个令牌都不发，算没吊销成（#180）。
    @Test(arguments: [
        #""https://evil.example.net/revoke""#, #""https://beam.example.com:8443/revoke""#,
        #""https://beam.example.com.evil.net/revoke""#, #""https://beam.example.com@evil.net/revoke""#,
        #""http://beam.example.com/revoke""#, #""file:///etc/hosts""#, #""beam://revoke""#, #""/revoke""#, #""""#, "null",
    ])
    func oauthTokensNeverGoToUntrustedEndpoint(_ endpoint: String) async throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        // 被控的服务器连 issuer 也能一起改成外面的：不能信它。
        let session = makeSession(store: store) { request in
            request.path == "/_matrix/client/v1/auth_metadata"
                ? .json(200, #"{"issuer":"https://evil.example.net/","revocation_endpoint":\#(endpoint)}"#)
                : .json(200, "{}")
        }
        #expect(await session.signOut() == false)
        #expect(StubServer.shared.log.map(\.path) == ["/_matrix/client/v1/auth_metadata"])
        #expect(try store.load() == nil)
    }

    /// 签发方在另一个域名（MAS 单独部署）：登录时记下来的就认。
    @Test func oauthSignOutUsesIssuerRememberedAtLogin() async throws {
        var remembered = oauthCredentials
        remembered.oauthIssuer = "https://account.example.com/"
        let session = makeSession(store: InMemoryCredentialStore(remembered)) { request in
            switch request.path {
            case "/_matrix/client/v1/auth_metadata":
                .json(200, #"{"issuer":"https://account.example.com/","revocation_endpoint":"https://account.example.com/oauth2/revoke"}"#)
            case "/oauth2/revoke":
                .json(200, "{}")
            default:
                notFound
            }
        }
        #expect(await session.signOut() == true)
        #expect(StubServer.shared.log.filter { $0.path == "/oauth2/revoke" }.count == 2)
    }

    /// 吊销时服务器让跳到别处：不跟，令牌不会被转发出去。
    @Test func revocationRefusesRedirects() async throws {
        let request = URLRequest(url: URL(string: "https://evil.example.net/")!)
        let task = URLSession.shared.dataTask(with: request)
        defer { task.cancel() }
        let response = try #require(HTTPURLResponse(url: base, statusCode: 307, httpVersion: nil, headerFields: nil))
        let next = await withCheckedContinuation { continuation in
            RedirectRefuser().urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                continuation.resume(returning: $0)
            }
        }
        #expect(next == nil)
    }

    /// 扫码登录的审批页、吊销地址都用它核对（#180 #181）。
    @Test func trustedOAuthURLNeedsSameSecureOrigin() {
        func trusted(_ text: String?, _ issuer: String = "https://beam.example.com/") -> Bool {
            MatrixAccountClient.trustedOAuthURL(text, issuer: issuer) != nil
        }
        #expect(trusted("https://beam.example.com/_tuwunel/oidc/device?user_code=ABCDE-FGHIJ"))
        #expect(trusted("HTTPS://Beam.Example.com:443/device"))
        #expect(!trusted(nil))
        #expect(!trusted(""))
        #expect(!trusted("not a url"))
        #expect(!trusted("http://beam.example.com/device"))
        #expect(!trusted("javascript:alert(1)"))
        #expect(!trusted("https://evil.example.net/device"))
        #expect(!trusted("https://beam.example.com:444/device"))
        #expect(!trusted("https://user:pw@beam.example.com/device"))
        // 签发方自己不是 HTTPS：什么都不认。
        #expect(!trusted("http://beam.example.com/device", "http://beam.example.com/"))
        #expect(!trusted("https://beam.example.com/device", ""))
    }

    @Test func oauthIssuerComesFromMetadata() async throws {
        let client = makeClient { _ in .json(200, #"{"issuer":"https://beam.example.com/"}"#) }
        #expect(await client.oauthIssuer(homeserver: base) == "https://beam.example.com/")
        let insecure = makeClient { _ in .json(200, #"{"issuer":"http://beam.example.com/"}"#) }
        #expect(await insecure.oauthIssuer(homeserver: base) == nil)
        let none = makeClient { _ in notFound }
        #expect(await none.oauthIssuer(homeserver: base) == nil)
    }

    @Test func vaultKeepsStoreKeyAndFolderWhenTokensRefresh() throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: isolatedDefaults())
        #expect(vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-2", refreshToken: "refresh-2", oauthData: nil))
        let saved = try #require(try store.load())
        #expect(saved.accessToken == "access-2")
        #expect(saved.refreshToken == "refresh-2")
        #expect(saved.storeKey == oauthCredentials.storeKey)
        #expect(saved.storeFolder == "F00D")
        #expect(saved.oauthData == oauthCredentials.oauthData)
        #expect(vault.current == saved)
    }

    @Test func vaultIgnoresTokensForAnotherDevice() throws {
        let store = InMemoryCredentialStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: isolatedDefaults())
        #expect(!vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "OTHER", accessToken: "x", refreshToken: "y", oauthData: nil))
        try vault.clear()
        #expect(!vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "x", refreshToken: "y", oauthData: nil))
        #expect(try store.load() == nil)
    }

    /// 钥匙串写不进去时，内存里照样换成新令牌：旧的 refresh token 已经作废，再用会让服务器删掉设备。
    @Test func vaultUsesNewTokensEvenIfKeychainFails() throws {
        let vault = CredentialVault(store: FailingStore(oauthCredentials), current: oauthCredentials, defaults: isolatedDefaults())
        #expect(vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-2", refreshToken: "refresh-2", oauthData: nil))
        #expect(vault.current?.refreshToken == "refresh-2")
    }

    @Test func oauthClientIDIsReadFromSDKData() {
        #expect(MatrixAccountClient.oauthClientID(#"{"client_id":"abc","issuer":"x"}"#) == "abc")
        #expect(MatrixAccountClient.oauthClientID("not json") == nil)
        #expect(MatrixAccountClient.oauthClientID(nil) == nil)
    }
}

/// 钥匙串读写出问题时的恢复（#34）。每个测试用自己的 UserDefaults，不碰真实设置。
@Suite struct CredentialRestoreTests {
    private func makeDefaults() -> UserDefaults { isolatedDefaults() }

    /// 这些测试不联网。
    private let offline = MatrixAccountClient()

    private var oauthCredentials: MatrixCredentials {
        MatrixCredentials(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", homeserver: base, accessToken: "access-1",
            storeKey: Data(repeating: 7, count: 32), refreshToken: "refresh-1",
            oauthData: #"{"client_id":"client-abc","issuer":"https://beam.example.com/"}"#, storeFolder: "F00D")
    }

    /// 新令牌没存进钥匙串就被关掉：下次启动不拿钥匙串里已经用过的 refresh token 恢复，清掉，要求重新登录。
    @Test func unsavedRefreshedTokensAreNotRestored() throws {
        // 会话拿走的那个实例不再在这里用（Swift 6 的发送检查）：核对时按同一个名字另开一个。
        let suite = "beam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = SwitchableStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: defaults)
        store.failsSave = true
        #expect(vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-2", refreshToken: "refresh-2", oauthData: nil))
        #expect(vault.hasUnsavedTokens)

        store.failsSave = false
        let reopened = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(reopened.restoredSession == nil)
        #expect(reopened.restoreProblem == .tokensNotSaved)
        #expect(try store.load() == nil)
        // 作废的库目录记下来等着删（#69）。
        let check = try #require(UserDefaults(suiteName: suite))
        #expect(AbandonedStores.pending(defaults: check) == ["F00D"])
        AbandonedStores.removed("F00D", defaults: check)
        #expect(AbandonedStores.pending(defaults: check).isEmpty)
    }

    /// 回到前台重试存成功了：记录清掉，下次照常恢复新令牌。
    @Test func retryingSaveClearsTheMarker() throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: defaults)
        store.failsSave = true
        vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-2", refreshToken: "refresh-2", oauthData: nil)
        #expect(!vault.retryPendingSave())
        store.failsSave = false
        #expect(vault.retryPendingSave())
        #expect(!vault.hasUnsavedTokens)

        let reopened = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(reopened.restoreProblem == nil)
        #expect(reopened.restoredSession != nil)
        #expect(try store.load()?.refreshToken == "refresh-2")
    }

    /// 钥匙串读不出来不等于没登录：不清、不当作没登录，再读一次读到了就接着用。
    @Test func unreadableKeychainCanBeRetried() async throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(credentials)
        store.failsLoad = true
        let session = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(session.restoredSession == nil)
        #expect(session.restoreProblem == .keychainUnreadable)
        await #expect(throws: RestoreProblem.keychainUnreadable) { try await session.retryRestore() }

        store.failsLoad = false
        #expect(try await session.retryRestore() == SessionInfo(credentials))
        #expect(await session.credentials() == credentials)
    }

    /// 第一次读不出来、后来读得出来但里面没有（比如新装的）：是 nil，不当作还读不出来。
    @Test func retryWithEmptyKeychainIsNotAFailure() async throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(nil)
        store.failsLoad = true
        let session = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(session.restoreProblem == .keychainUnreadable)

        store.failsLoad = false
        #expect(try await session.retryRestore() == nil)
    }

    /// 第一次读不出来、新令牌也没存上：钥匙串好了以后读出来的是作废的旧凭据，不能用，清掉要求重新登录。
    @Test func retryRejectsStaleTokens() async throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: defaults)
        store.failsSave = true
        vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-2", refreshToken: "refresh-2", oauthData: nil)
        store.failsLoad = true
        let session = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(session.restoreProblem == .keychainUnreadable)

        store.failsLoad = false
        await #expect(throws: RestoreProblem.tokensNotSaved) { try await session.retryRestore() }
        #expect(try store.load() == nil)
        #expect(await session.credentials() == nil)
    }

    /// SDK 启动时把没变的令牌原样过一遍：已经存过了，重写失败也不能把它标成没存上。
    @Test func unchangedTokensAreNotMarkedUnsaved() throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(oauthCredentials)
        let vault = CredentialVault(store: store, current: oauthCredentials, defaults: defaults)
        store.failsSave = true
        #expect(vault.refreshTokens(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", accessToken: "access-1", refreshToken: "refresh-1", oauthData: nil))
        #expect(!vault.hasUnsavedTokens)

        store.failsSave = false
        let reopened = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(reopened.restoredSession != nil)
    }

    /// 重新输密码换来的新令牌没存进钥匙串：记一笔、回到前台重试；没重试成就关掉，下次照样恢复（库不丢），
    /// 记录留着，服务器说旧令牌失效时按软退出处理（#69）。
    @Test func unsavedReauthenticatedTokensAreMarked() throws {
        let suite = "beam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = SwitchableStore(credentials)
        let vault = CredentialVault(store: store, current: credentials, defaults: defaults)
        var renewed = credentials
        renewed.accessToken = "access-renewed"
        store.failsSave = true
        #expect(!vault.renew(renewed))
        #expect(vault.hasUnsavedTokens)
        #expect(vault.current?.accessToken == "access-renewed")

        // 会话用同一份设置的另一个实例：这里的 vault 之后还要用（Swift 6 不让把同一个实例交给 actor 后再用）。
        let reopened = RESTMatrixSession(
            store: store, deviceName: "Beam iPhone", client: offline, defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(reopened.restoredSession == SessionInfo(credentials))
        #expect(reopened.restoreProblem == nil)
        let marker = UnsavedTokensMarker(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(marker.matchesDevice(credentials))
        // 重启后手上是旧令牌：回到前台的“重试存”不能把旧令牌存回去、清掉记录（Codex 审查）。
        let restarted = CredentialVault(
            store: SwitchableStore(credentials), current: credentials, defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(!restarted.hasUnsavedTokens)
        #expect(restarted.retryPendingSave())
        #expect(marker.matchesDevice(credentials))

        store.failsSave = false
        #expect(vault.retryPendingSave())
        #expect(!vault.hasUnsavedTokens)
        #expect(try store.load()?.accessToken == "access-renewed")
    }

    /// 用户明确放弃：清掉钥匙串，接着能正常登录。
    @Test func discardingUnreadableCredentialsClearsThem() async throws {
        let defaults = makeDefaults()
        let store = SwitchableStore(credentials)
        store.failsLoad = true
        let session = RESTMatrixSession(store: store, deviceName: "Beam iPhone", client: offline, defaults: defaults)
        #expect(await session.discardUnreadableCredentials())
        store.failsLoad = false
        #expect(try store.load() == nil)
    }

    /// 已经登录着（钥匙串后来读出来了）：放弃不动凭据，告诉调用方没放弃，App 也就不去删本机的库。
    @Test func discardingWhileSignedInDoesNothing() async throws {
        let session = RESTMatrixSession(store: SwitchableStore(credentials), deviceName: "Beam iPhone", client: offline,
                                        defaults: makeDefaults())
        #expect(await session.discardUnreadableCredentials() == false)
        #expect(await session.credentials() != nil)
    }

    /// 待删名单：记了能读出来，同一个只记一次，不认带斜杠的（不会删到别处去）。
    @Test func abandonedStoresRecordsSafeFoldersOnce() {
        let defaults = makeDefaults()
        AbandonedStores.record("lin_beam_test-ABC", defaults: defaults)
        AbandonedStores.record("lin_beam_test-ABC", defaults: defaults)
        AbandonedStores.record("../etc", defaults: defaults)
        #expect(AbandonedStores.pending(defaults: defaults) == ["lin_beam_test-ABC"])
        AbandonedStores.removed("lin_beam_test-ABC", defaults: defaults)
        #expect(AbandonedStores.pending(defaults: defaults).isEmpty)
    }
}

/// 可以切换读、写失败的钥匙串。
private final class SwitchableStore: CredentialStore, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var saved: MatrixCredentials?
    private var _failsLoad = false
    private var _failsSave = false

    init(_ saved: MatrixCredentials?) { self.saved = saved }

    var failsLoad: Bool {
        get { lock.withLock { _failsLoad } }
        set { lock.withLock { _failsLoad = newValue } }
    }

    var failsSave: Bool {
        get { lock.withLock { _failsSave } }
        set { lock.withLock { _failsSave = newValue } }
    }

    func load() throws -> MatrixCredentials? {
        try lock.withLock {
            if _failsLoad { throw Failure() }
            return saved
        }
    }

    func save(_ credentials: MatrixCredentials) throws {
        try lock.withLock {
            if _failsSave { throw Failure() }
            saved = credentials
        }
    }

    func clear() throws {
        lock.withLock { saved = nil }
    }
}

/// 读得出、写不进的钥匙串。
private final class FailingStore: CredentialStore {
    struct Failure: Error {}
    private let saved: MatrixCredentials?
    init(_ saved: MatrixCredentials?) { self.saved = saved }
    func load() throws -> MatrixCredentials? { saved }
    func save(_ credentials: MatrixCredentials) throws { throw Failure() }
    func clear() throws { throw Failure() }
}

@Suite struct MatrixAccountErrorTests {
    @Test func mapsErrcodes() {
        #expect(MatrixAccountError.from(status: 403, errcode: "M_FORBIDDEN", during: .login) == .wrongCredentials)
        #expect(MatrixAccountError.from(status: 403, errcode: "M_FORBIDDEN", during: .register) == .registrationClosed)
        #expect(MatrixAccountError.from(status: 403, errcode: "M_FORBIDDEN", during: .authenticated) == .server(status: 403, errcode: "M_FORBIDDEN"))
        #expect(MatrixAccountError.from(status: 403, errcode: "M_USER_DEACTIVATED", during: .login) == .accountDeactivated)
        #expect(MatrixAccountError.from(status: 401, errcode: "M_USER_LOCKED", softLogout: true, during: .login) == .accountLocked)
        #expect(MatrixAccountError.from(status: 401, errcode: "M_USER_LOCKED", softLogout: true, during: .authenticated) == .accountLocked)
        #expect(MatrixAccountError.from(status: 400, errcode: "M_USER_IN_USE", during: .register) == .usernameTaken)
        #expect(MatrixAccountError.from(status: 400, errcode: "M_INVALID_USERNAME", during: .register) == .invalidUsername)
        #expect(MatrixAccountError.from(status: 400, errcode: "M_EXCLUSIVE", during: .register) == .usernameReserved)
        #expect(MatrixAccountError.from(status: 400, errcode: "M_WEAK_PASSWORD", during: .register) == .weakPassword)
        #expect(MatrixAccountError.from(status: 429, errcode: "M_LIMIT_EXCEEDED", during: .login) == .rateLimited)
        #expect(MatrixAccountError.from(status: 429, errcode: nil, during: .login) == .rateLimited)
        #expect(MatrixAccountError.from(status: 401, errcode: "M_UNKNOWN_TOKEN", during: .authenticated) == .invalidToken)
        #expect(MatrixAccountError.from(status: 401, errcode: "M_UNKNOWN_TOKEN", softLogout: true, during: .authenticated) == .softLoggedOut)
        // 不是服务器明说的令牌失效（代理丢了请求头、网关回的 401）不清本机数据。
        #expect(MatrixAccountError.from(status: 401, errcode: "M_MISSING_TOKEN", during: .authenticated) == .server(status: 401, errcode: "M_MISSING_TOKEN"))
        #expect(MatrixAccountError.from(status: 401, errcode: nil, during: .authenticated) == .server(status: 401, errcode: nil))
        #expect(MatrixAccountError.from(status: 500, errcode: nil, during: .login) == .server(status: 500, errcode: nil))
    }

    @Test func messagesArePlainChinese() {
        #expect(MatrixAccountError.wrongCredentials.message(locale: .zhHans) == "用户名或密码不对")
        #expect(MatrixAccountError.invalidRegistrationToken.message(locale: .zhHans) == "邀请码不对，或者已经用完、过期了；找邀请你的人要一个新的")
        #expect(MatrixAccountError.cannotConnect.message(locale: .zhHans) == "连不上服务器，检查一下网络和地址")
        #expect(MatrixAccountError.wrongCredentials.message(locale: .english) == "Incorrect username or password.")
        // 不把 errcode 这类技术名词给用户看。
        #expect(!MatrixAccountError.server(status: 500, errcode: "M_UNKNOWN").message.contains("M_"))
    }

    @Test func trimsBaseURL() {
        #expect(MatrixAccountClient.trimmedBaseURL("https://beam.awe0.com/")?.absoluteString == "https://beam.awe0.com")
        #expect(MatrixAccountClient.trimmedBaseURL("https://example.com/matrix//")?.absoluteString == "https://example.com/matrix")
        #expect(MatrixAccountClient.trimmedBaseURL("ftp://example.com") == nil)
        #expect(MatrixAccountClient.trimmedBaseURL("not a url") == nil)
        #expect(MatrixAccountClient.trimmedBaseURL("http://matrix.example.com") == nil)
        #expect(MatrixAccountClient.trimmedBaseURL("http://127.0.0.1:18990/")?.absoluteString == "http://127.0.0.1:18990")
    }

    @Test func picksASupportedFlow() {
        typealias Flow = MatrixAccountClient.Flow
        let flows = [Flow(stages: ["m.login.email.identity"]), Flow(stages: ["m.login.registration_token", "m.login.dummy"])]
        #expect(MatrixAccountClient.nextStage(flows: flows, completed: []) == "m.login.email.identity")
        // 服务器不会发验证码：跳过只要邮箱的那条，走邀请码那条。
        let noCodes = MatrixAccountClient.supportedStages.subtracting(["m.login.email.identity"])
        #expect(MatrixAccountClient.nextStage(flows: flows, completed: [], supported: noCodes) == "m.login.registration_token")
        #expect(MatrixAccountClient.nextStage(flows: flows, completed: ["m.login.registration_token"], supported: noCodes) == "m.login.dummy")
        #expect(MatrixAccountClient.nextStage(flows: [Flow(stages: ["m.login.recaptcha"])], completed: []) == nil)
    }

    @Test func sessionInfoFromCredentials() {
        let info = SessionInfo(credentials)
        #expect(info.userID == MatrixUserID(localpart: "lin", server: "beam.example.com"))
        #expect(info.deviceID == "DEV1")
        let odd = SessionInfo(MatrixCredentials(userID: "@Old.User:matrix.org", deviceID: "D", homeserver: base, accessToken: "t"))
        #expect(odd.userID.description == "@Old.User:matrix.org")
    }
}

@Suite struct PlaceholderMatrixSessionTests {
    @Test func signsInWithoutNetworkAndSignsOut() async throws {
        let session = PlaceholderMatrixSession()
        #expect(session.restoredSession == nil)

        let info = try await session.signIn(SignInRequest(homeserver: base, localpart: "@Lin", password: "secret"))
        #expect(info.userID.description == "@lin:beam.example.com")
        #expect(await session.validate() == .valid)
        await session.signOut()
        #expect(await session.validate() == .signedOut)
    }

    @Test func rejectsIncompleteRequests() async {
        let session = PlaceholderMatrixSession()
        await #expect(throws: MatrixSessionError.invalidRequest) {
            try await session.signIn(SignInRequest(homeserver: base, localpart: "lin", password: ""))
        }
    }
}

// MARK: - 已登录的设备（和上面共用一个桩，所以放进同一个串行的 suite）

extension MatrixAccountClientTests {
    private static let devicesBody = #"""
    {"devices":[
      {"device_id":"DEV1","display_name":"Beam iPhone","last_seen_ip":"1.2.3.4","last_seen_ts":1765700000000},
      {"device_id":"MAC9","display_name":null,"last_seen_ts":null},
      {"device_id":"OLD2","display_name":"Element"}
    ]}
    """#

    @Test func listsDevices() async throws {
        let client = makeClient { request in
            request.path == "/_matrix/client/v3/devices" ? .json(200, Self.devicesBody) : notFound
        }
        let devices = try await client.devices(credentials)
        #expect(devices.map(\.id) == ["DEV1", "MAC9", "OLD2"])
        #expect(devices[0].name == "Beam iPhone")
        #expect(devices[0].lastSeenIP == "1.2.3.4")
        #expect(devices[0].lastSeen == Date(timeIntervalSince1970: 1_765_700_000))
        #expect(devices[1].displayName == "MAC9")
        #expect(devices[1].lastSeenIP == nil)
        #expect(devices[2].lastSeen == nil)
        #expect(StubServer.shared.log.first?.authorization == "Bearer token-1")
    }

    @Test func renamesDeviceWithoutUIAA() async throws {
        let client = makeClient { request in
            guard request.method == "PUT", request.path == "/_matrix/client/v3/devices/DEV1" else { return notFound }
            #expect(request.json["display_name"] as? String == "主用手机")
            return .json(200, "{}")
        }
        try await client.renameDevice("DEV1", to: "  主用手机 ", credentials: credentials)
        #expect(StubServer.shared.log.first?.authorization == "Bearer token-1")
    }

    @Test func deleteDeviceAsksForPasswordThenSendsIt() async throws {
        let challenge = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        let handler: StubServer.Handler = { request in
            guard request.method == "DELETE", request.path == "/_matrix/client/v3/devices/MAC9" else { return notFound }
            guard let auth = request.json["auth"] as? [String: Any] else { return .json(401, challenge) }
            guard auth["password"] as? String == "pw" else {
                return .json(401, #"{"errcode":"M_FORBIDDEN","error":"Invalid password","flows":[{"stages":["m.login.password"]}],"session":"uia-1"}"#)
            }
            return .json(200, "{}")
        }
        let client = makeClient(handler)
        await #expect(throws: DeviceRemovalError.needsPassword) {
            try await client.deleteDevice("MAC9", credentials: credentials, password: nil)
        }
        await #expect(throws: MatrixAccountError.wrongCredentials) {
            try await client.deleteDevice("MAC9", credentials: credentials, password: "nope")
        }
        try await client.deleteDevice("MAC9", credentials: credentials, password: "pw")
        let sent = try #require(StubServer.shared.log.last?.json["auth"] as? [String: Any])
        #expect(sent["type"] as? String == "m.login.password")
        #expect(sent["session"] as? String == "uia-1")
        #expect((sent["identifier"] as? [String: Any])?["user"] as? String == "@lin:beam.example.com")
    }

    /// 响应照本机 tuwunel 实测抄的（2026-12-14）。
    @Test func changePasswordConfirmsWithCurrentPassword() async throws {
        let challenge = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-2"}"#
        let handler: StubServer.Handler = { request in
            guard request.method == "POST", request.path == "/_matrix/client/v3/account/password" else { return notFound }
            guard let auth = request.json["auth"] as? [String: Any] else { return .json(401, challenge) }
            guard auth["password"] as? String == "old-pw-1" else {
                return .json(401, #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-3","errcode":"M_FORBIDDEN","error":"Invalid username or password."}"#)
            }
            return .json(200, "{}")
        }
        let client = makeClient(handler)
        await #expect(throws: MatrixAccountError.wrongCredentials) {
            try await client.changePassword(current: "nope", new: "new-pw-22", signOutOtherDevices: false, credentials: credentials)
        }
        try await client.changePassword(current: "old-pw-1", new: "new-pw-22", signOutOtherDevices: true, credentials: credentials)
        let sent = try #require(StubServer.shared.log.last?.json)
        #expect(sent["new_password"] as? String == "new-pw-22")
        #expect(sent["logout_devices"] as? Bool == true)
        let auth = try #require(sent["auth"] as? [String: Any])
        #expect(auth["type"] as? String == "m.login.password")
        #expect(auth["session"] as? String == "uia-2")
        #expect((auth["identifier"] as? [String: Any])?["user"] as? String == "@lin:beam.example.com")
        #expect(StubServer.shared.log.allSatisfy { $0.authorization == "Bearer token-1" })
    }

    @Test func changePasswordWithoutPasswordFlowIsUnsupported() async {
        let client = makeClient { _ in .json(401, #"{"flows":[{"stages":["m.login.sso"]}],"session":"s"}"#) }
        await #expect(throws: MatrixAccountError.passwordChangeUnsupported) {
            try await client.changePassword(current: "a", new: "b", signOutOtherDevices: false, credentials: credentials)
        }
    }

    /// 注销账号：响应照本机 tuwunel 实测抄的（2026-12-15）。
    @Test func deactivateConfirmsWithPassword() async throws {
        let challenge = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-9"}"#
        let handler: StubServer.Handler = { request in
            guard request.method == "POST", request.path == "/_matrix/client/v3/account/deactivate" else { return notFound }
            guard let auth = request.json["auth"] as? [String: Any] else { return .json(401, challenge) }
            guard auth["password"] as? String == "pw-1" else {
                return .json(401, #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-10","errcode":"M_FORBIDDEN","error":"Invalid username or password."}"#)
            }
            return .json(200, #"{"id_server_unbind_result":"no-support"}"#)
        }
        let client = makeClient(handler)
        await #expect(throws: MatrixAccountError.wrongCredentials) {
            try await client.deactivate(password: "nope", credentials: credentials)
        }
        try await client.deactivate(password: "pw-1", credentials: credentials)
        let sent = try #require(StubServer.shared.log.last?.json)
        #expect(sent["erase"] as? Bool == true)
        let auth = try #require(sent["auth"] as? [String: Any])
        #expect(auth["type"] as? String == "m.login.password")
        #expect(auth["session"] as? String == "uia-9")
        #expect((auth["identifier"] as? [String: Any])?["user"] as? String == "@lin:beam.example.com")
    }

    @Test func deactivatingTheLastAdminIsRefused() async {
        let client = makeClient { request in
            guard request.json["auth"] != nil else {
                return .json(401, #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"s"}"#)
            }
            return .json(403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: Cannot deactivate the last admin of this server. Make another user an admin first."}"#)
        }
        await #expect(throws: MatrixAccountError.lastAdmin) {
            try await client.deactivate(password: "pw-1", credentials: credentials)
        }
    }

    @Test func deleteDeviceWithoutPasswordFlowNeedsBrowser() async throws {
        let client = makeClient { _ in .json(401, #"{"flows":[{"stages":["org.matrix.cross_signing_reset"]}],"session":"s"}"#) }
        await #expect(throws: DeviceRemovalError.needsBrowser) {
            try await client.deleteDevice("MAC9", credentials: credentials, password: nil)
        }
    }

    @Test func deleteDeviceTreatsMissingDeviceAsDone() async throws {
        let client = makeClient { _ in notFound }
        try await client.deleteDevice("GONE", credentials: credentials, password: nil)
    }

    /// 登录交给 OAuth 的服务器（Synapse + MAS）删设备回 404 M_UNRECOGNIZED，其实什么都没删。
    @Test func deleteDeviceUnsupportedHereNeedsBrowser() async throws {
        let client = makeClient { _ in .json(404, #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#) }
        await #expect(throws: DeviceRemovalError.needsBrowser) {
            try await client.deleteDevice("MAC9", credentials: credentials, password: nil)
        }
    }

    @Test func deleteDeviceReportsRevokedToken() async throws {
        let client = makeClient { _ in .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"Unknown access token."}"#) }
        await #expect(throws: MatrixAccountError.invalidToken) {
            try await client.deleteDevice("MAC9", credentials: credentials, password: nil)
        }
    }

    @Test func sessionRefusesToRemoveItself() async throws {
        let session = makeSession(store: InMemoryCredentialStore(credentials)) { _ in .json(200, "{}") }
        await #expect(throws: MatrixSessionError.invalidRequest) {
            try await session.removeDevice("DEV1", password: nil)
        }
        #expect(StubServer.shared.log.isEmpty)
    }

    /// 扫码登录的访问令牌过期：等 SDK 把新令牌写进 vault，用新的再试一次。
    @Test func oauthSessionRetriesWithRefreshedToken() async throws {
        let oauth = MatrixCredentials(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", homeserver: base, accessToken: "old",
            refreshToken: "r1", oauthData: #"{"client_id":"c"}"#)
        let session = makeSession(store: InMemoryCredentialStore(oauth)) { request in
            request.authorization == "Bearer new"
                ? .json(200, Self.devicesBody)
                : .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#)
        }
        let vault = try #require(session.vault)
        Task {
            try await Task.sleep(for: .milliseconds(300))
            vault.refreshTokens(userID: oauth.userID, deviceID: oauth.deviceID, accessToken: "new", refreshToken: "r2", oauthData: nil)
        }
        let devices = try await session.devices()
        #expect(devices.count == 3)
        #expect(StubServer.shared.log.map(\.authorization) == ["Bearer old", "Bearer new"])
    }

    /// 服务器回 soft_logout: true 的 M_UNKNOWN_TOKEN 时，扫码登录的会话同样等新令牌再试。
    @Test func oauthSessionRetriesAfterSoftLogout() async throws {
        let oauth = MatrixCredentials(
            userID: "@lin:beam.example.com", deviceID: "QRDEV", homeserver: base, accessToken: "old",
            refreshToken: "r1", oauthData: #"{"client_id":"c"}"#)
        let session = makeSession(store: InMemoryCredentialStore(oauth)) { request in
            request.authorization == "Bearer new"
                ? .json(200, "{}")
                : .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"expired","soft_logout":true}"#)
        }
        let vault = try #require(session.vault)
        Task {
            try await Task.sleep(for: .milliseconds(300))
            vault.refreshTokens(userID: oauth.userID, deviceID: oauth.deviceID, accessToken: "new", refreshToken: "r2", oauthData: nil)
        }
        try await session.removeDevice("MAC9", password: nil)
        #expect(StubServer.shared.log.map(\.authorization) == ["Bearer old", "Bearer new"])
    }
}

@Suite struct AccountDeviceTests {
    @Test func currentDeviceFirstThenMostRecent() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let devices = [
            AccountDevice(id: "A", name: "旧手机", lastSeen: now.addingTimeInterval(-86_400 * 30)),
            AccountDevice(id: "B", name: nil, lastSeen: nil),
            AccountDevice(id: "ME", name: "Beam iPhone", lastSeen: now.addingTimeInterval(-86_400 * 60)),
            AccountDevice(id: "C", name: "Beam Mac", lastSeen: now),
        ]
        #expect(AccountDevice.sorted(devices, current: "ME").map(\.id) == ["ME", "C", "A", "B"])
    }

    @Test func lastSeenWording() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 2026-12-14 15:00 东京
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)))
        #expect(AccountDevice.lastSeenText(now.addingTimeInterval(-20), now: now, calendar: calendar, locale: .zhHans) == "刚刚")
        #expect(AccountDevice.lastSeenText(now.addingTimeInterval(-5 * 60), now: now, calendar: calendar, locale: .zhHans) == "5 分钟前")
        #expect(AccountDevice.lastSeenText(now.addingTimeInterval(-3 * 3600), now: now, calendar: calendar, locale: .zhHans) == "3 小时前")
        #expect(AccountDevice.lastSeenText(now.addingTimeInterval(-20 * 3600), now: now, calendar: calendar, locale: .zhHans) == "昨天")
        #expect(AccountDevice.lastSeenText(now.addingTimeInterval(-6 * 86_400), now: now, calendar: calendar, locale: .zhHans) == "12月8日 周二")
    }

    @Test func blankNameFallsBackToID() {
        #expect(AccountDevice(id: "XYZ", name: "  ").displayName == "XYZ")
    }

    @Test func duplicateNamesGetDeviceID() {
        let names = AccountDevice.distinctNames([
            AccountDevice(id: "AAA", name: "Beam iPhone"),
            AccountDevice(id: "BBB", name: "Beam iPhone "),
            AccountDevice(id: "CCC", name: "Beam Mac"),
            AccountDevice(id: "DDD", name: nil),
        ], locale: .zhHans)
        #expect(names == ["AAA": "Beam iPhone（AAA）", "BBB": "Beam iPhone（BBB）", "CCC": "Beam Mac", "DDD": "DDD"])
        #expect(AccountDevice.distinctNames([AccountDevice(id: "A", name: "X"), AccountDevice(id: "B", name: "X")], locale: .english)
            == ["A": "X (A)", "B": "X (B)"])
    }

    @Test func activityTextIncludesLastSeenAndIP() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)))
        let seen = now.addingTimeInterval(-5 * 60)
        #expect(AccountDevice(id: "A", name: "Beam iPhone", lastSeen: seen, lastSeenIP: "198.51.100.8")
            .activityText(now: now, calendar: calendar, locale: .zhHans) == "最后活跃 5 分钟前 · 198.51.100.8")
        #expect(AccountDevice(id: "A", name: "Beam iPhone", lastSeen: seen, lastSeenIP: "198.51.100.8")
            .activityText(now: now, calendar: calendar, locale: .english) == "Active 5 min ago · 198.51.100.8")
        #expect(AccountDevice(id: "B", name: "Beam Mac", lastSeen: nil, lastSeenIP: "203.0.113.9")
            .activityText(now: now, calendar: calendar) == "IP 203.0.113.9")
        #expect(AccountDevice(id: "C", name: "iPad").systemImage == "ipad")
        #expect(AccountDevice(id: "D", name: "Beam Mac").systemImage == "laptopcomputer")
        #expect(AccountDevice(id: "E", name: "Beam iPhone").systemImage == "iphone")
    }
}

// MARK: - 服务器管理：邀请码（响应照本机 tuwunel v2.1.0 实际返回的抄）

extension MatrixAccountClientTests {
    private static let tokensBody = #"""
    {"registration_tokens":[
      {"token":"beam-dev-token","uses_allowed":null,"pending":0,"completed":0,"expiry_time":null},
      {"token":"LviRYB25pCFQUQIe","uses_allowed":1,"pending":0,"completed":0,"expiry_time":1798017526000}
    ]}
    """#
    private static let forbidden = StubReply.json(
        403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: Only server administrators can use this endpoint"}"#)

    @Test func checksServerAdmin() async throws {
        let admin = makeClient { request in
            // URL 里 @ 和 : 编不编码都行，服务器两种都认。
            request.path.removingPercentEncoding == "/_synapse/admin/v1/users/@lin:beam.example.com/admin" ? .json(200, #"{"admin":true}"#) : notFound
        }
        #expect(try await admin.isServerAdmin(credentials))
        #expect(StubServer.shared.log.first?.authorization == "Bearer token-1")

        let someoneElse = makeClient { _ in Self.forbidden }
        #expect(try await someoneElse.isServerAdmin(credentials) == false)

        let offline = makeClient { _ in .offline }
        await #expect(throws: MatrixAccountError.cannotConnect) { try await offline.isServerAdmin(credentials) }
    }

    @Test func listsRegistrationTokens() async throws {
        let client = makeClient { request in
            request.method == "GET" && request.path == "/_synapse/admin/v1/registration_tokens" ? .json(200, Self.tokensBody) : notFound
        }
        let tokens = try await client.registrationTokens(credentials)
        #expect(tokens.map(\.token) == ["beam-dev-token", "LviRYB25pCFQUQIe"])
        #expect(tokens[0].isUnlimited)
        #expect(tokens[1].usesAllowed == 1)
        #expect(tokens[1].expiry == Date(timeIntervalSince1970: 1_798_017_526))
    }

    @Test func issuesTokenWithUsesAndExpiry() async throws {
        let client = makeClient { request in
            guard request.method == "POST", request.path == "/_synapse/admin/v1/registration_tokens/new" else { return notFound }
            return .json(200, #"{"token":"NEWCODE123456789","uses_allowed":1,"pending":0,"completed":0,"expiry_time":1798017526000}"#)
        }
        let now = Date(timeIntervalSince1970: 1_797_412_726)
        let token = try await client.issueRegistrationToken(usesAllowed: 1, validFor: 7 * 86400, now: now, credentials: credentials)
        #expect(token.token == "NEWCODE123456789")
        let body = try #require(StubServer.shared.log.first).json
        #expect(body["uses_allowed"] as? Int == 1)
        #expect((body["expiry_time"] as? NSNumber)?.int64Value == 1_798_017_526_000)
    }

    private final class InviteCodes: Sendable {
        /// 名字 → 是不是不限次数。
        private let codes: Mutex<[String: Bool]>
        init(_ initial: [String: Bool]) { codes = Mutex(initial) }
        var all: [String: Bool] { codes.withLock { $0 } }
        func set(_ name: String, _ unlimited: Bool?) { codes.withLock { $0[name] = unlimited } }
    }

    /// 一台会记账的假服务器：有码就要邀请码，和 tuwunel 一样（server/tests/protocol.py“邀请码开关”）。
    private func inviteServer(_ initial: [String: Bool], email: Bool = true, fixed: String? = nil) -> (MatrixAccountClient, InviteCodes) {
        let codes = InviteCodes(initial)
        let client = makeClient { request in
            let base = "/_synapse/admin/v1/registration_tokens"
            switch (request.method, request.path) {
            case ("GET", "/_beam/email"):
                return .json(200, #"{"code_length":6,"code_lifetime":600}"#)
            case ("GET", base):
                let list = codes.all.map { name, unlimited in
                    unlimited ? #"{"token":"\#(name)","uses_allowed":null,"expiry_time":null}"# : #"{"token":"\#(name)","uses_allowed":1,"expiry_time":4102444800000}"#
                }
                return .json(200, #"{"registration_tokens":[\#(list.joined(separator: ","))]}"#)
            case ("POST", base + "/new"):
                let name = request.json["token"] as? String ?? "random"
                codes.set(name, true)
                return .json(200, #"{"token":"\#(name)","uses_allowed":null,"expiry_time":null}"#)
            case ("DELETE", _):
                let name = String(request.path.split(separator: "/").last ?? "")
                if name == fixed { return Self.forbidden }
                codes.set(name, nil)
                return .json(200, "{}")
            default:
                var stages = codes.all.isEmpty ? [] : ["m.login.registration_token"]
                if email { stages.append("m.login.email.identity") }
                let list = stages.map { "\"\($0)\"" }.joined(separator: ",")
                return .json(401, #"{"flows":[{"stages":[\#(list)]}],"session":"S"}"#)
            }
        }
        return (client, codes)
    }

    @Test func turningInvitesOffRevokesEveryCodeKeeperLast() async throws {
        let keeper = "beam-invite-required-abc"
        let (client, codes) = inviteServer([keeper: true, "ONE": false, "TWO": false])
        let policy = try await client.setInviteRequired(false, credentials: credentials)
        #expect(policy == RegistrationPolicy(requiresInvite: false, requiresEmail: true))
        #expect(codes.all.isEmpty)
        let deleted = StubServer.shared.log.filter { $0.method == "DELETE" }.map(\.path)
        #expect(deleted.count == 3)
        #expect(deleted.last?.hasSuffix(keeper) == true)
    }

    @Test func turningInvitesOnAddsOneKeeper() async throws {
        let (client, codes) = inviteServer([:])
        #expect(try await client.setInviteRequired(true, credentials: credentials).requiresInvite)
        #expect(try await client.setInviteRequired(true, credentials: credentials).requiresInvite)
        let names = Array(codes.all.keys)
        #expect(names.count == 1)
        #expect(names.allSatisfy { RegistrationToken(token: $0, usesAllowed: nil, expiry: nil).isKeeper && $0.count == 64 })
    }

    /// 没有验证码服务的服务器（自建的可能什么都不要就能注册）：不拿注册接口去试，不会建出账号来，码也不动。
    @Test func policyNeverRegistersOnOtherServers() async throws {
        let client = makeClient { request in
            request.path.hasSuffix("/register") ? .json(200, #"{"user_id":"@probe:beam.example.com"}"#) : notFound
        }
        await #expect(throws: MatrixAccountError.inviteSwitchNeedsEmail) { try await client.registrationPolicy(homeserver: base) }
        await #expect(throws: MatrixAccountError.inviteSwitchNeedsEmail) { try await client.setInviteRequired(true, credentials: credentials) }
        #expect(StubServer.shared.log.allSatisfy { $0.method == "GET" && $0.path == "/_beam/email" })
    }

    @Test func invitesStayOnWithoutEmailOrWithAFixedCode() async throws {
        let (noEmail, kept) = inviteServer(["ONE": false], email: false)
        await #expect(throws: MatrixAccountError.inviteSwitchNeedsEmail) { try await noEmail.setInviteRequired(false, credentials: credentials) }
        #expect(kept.all.count == 1)

        let (fixed, codes) = inviteServer(["FIXED": true, "ONE": false], fixed: "FIXED")
        await #expect(throws: MatrixAccountError.fixedInviteCode) { try await fixed.setInviteRequired(false, credentials: credentials) }
        // 别的码还没动。
        #expect(codes.all.count == 2)
    }

    @Test func revokeTreatsMissingAsDoneAndForbiddenAsNotAdmin() async throws {
        let gone = makeClient { request in
            request.method == "DELETE" && request.path == "/_synapse/admin/v1/registration_tokens/OLD" ? notFound : .json(500, "{}")
        }
        try await gone.revokeRegistrationToken("OLD", credentials: credentials)

        let notAdmin = makeClient { _ in Self.forbidden }
        await #expect(throws: MatrixAccountError.notServerAdmin) { try await notAdmin.revokeRegistrationToken("X", credentials: credentials) }
        await #expect(throws: MatrixAccountError.notServerAdmin) { _ = try await notAdmin.registrationTokens(credentials) }
    }
}

@Suite struct RegistrationTokenTests {
    private let now = Date(timeIntervalSince1970: 1_797_412_726)

    @Test func status() {
        #expect(RegistrationToken(token: "a", usesAllowed: 1, expiry: now.addingTimeInterval(60)).status(now: now) == .active)
        #expect(RegistrationToken(token: "b", usesAllowed: 1, completed: 1, expiry: nil).status(now: now) == .usedUp)
        // 正在注册的也占名额。
        #expect(RegistrationToken(token: "c", usesAllowed: 2, pending: 1, completed: 1, expiry: nil).status(now: now) == .usedUp)
        #expect(RegistrationToken(token: "d", usesAllowed: nil, expiry: now).status(now: now) == .expired)
        #expect(RegistrationToken(token: "e", usesAllowed: nil, expiry: nil).isUnlimited)
    }

    @Test func shareTextPutsCodeOnItsOwnLine() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let token = RegistrationToken(token: "LviRYB25pCFQUQIe", usesAllowed: 1, expiry: Date(timeIntervalSince1970: 1_798_017_526))
        let text = InviteShareText.text(for: token, calendar: calendar, now: now, locale: .zhHans)
        #expect(text == "来 Beam 和我聊天吧。下载 Beam，注册时填这个邀请码：\n\nLviRYB25pCFQUQIe\n\n12月23日 18:18前有效，只能用一次。")
        let other = InviteShareText.text(for: token, server: "matrix.example.com", calendar: calendar, now: now, locale: .zhHans)
        #expect(other.contains("\n\nLviRYB25pCFQUQIe\n\n注册时先把服务器改成 matrix.example.com。\n12月23日"))
        let group = RegistrationToken(token: "X", usesAllowed: 5, expiry: nil)
        #expect(InviteShareText.text(for: group, calendar: calendar, now: now, locale: .zhHans).hasSuffix("\n\nX\n\n最多 5 个人用。"))
        let english = InviteShareText.text(for: token, server: "matrix.example.com", calendar: calendar, now: now, locale: .english)
        #expect(english.hasPrefix("Chat with me on Beam. Download Beam and enter this invite code when you sign up:\n\nLviRYB25pCFQUQIe\n\n"
            + "Before you sign up, change the server to matrix.example.com.\nValid until Dec 23"))
        #expect(english.hasSuffix(". Single use."))
    }

    @Test func parsePastedInviteText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let token = RegistrationToken(token: "LviRYB25pCFQUQIe", usesAllowed: 1, expiry: Date(timeIntervalSince1970: 1_798_017_526))
        // App 自己生成的那段话原样粘回来。
        let plain = InviteShareText.text(for: token, calendar: calendar, now: now, locale: .zhHans)
        #expect(InviteShareText.parse(plain) == .init(token: "LviRYB25pCFQUQIe", server: nil))
        let other = InviteShareText.text(for: token, server: "matrix.example.com", calendar: calendar, now: now, locale: .zhHans)
        #expect(InviteShareText.parse(other) == .init(token: "LviRYB25pCFQUQIe", server: "matrix.example.com"))
        // 英文的邀请文字（朋友的界面是英文）粘到中文界面也认得，反过来也一样。
        for language in [Locale.english, .zhHans] {
            let text = InviteShareText.text(for: token, server: "matrix.example.com", calendar: calendar, now: now, locale: language)
            #expect(InviteShareText.parse(text) == .init(token: "LviRYB25pCFQUQIe", server: "matrix.example.com"))
        }
        #expect(InviteShareText.parse("Invite code: abc123, valid until Friday") == .init(token: "abc123", server: nil))
        // 聊天软件转发时前后多了空格、换行。
        #expect(InviteShareText.parse("  \n" + plain.replacingOccurrences(of: "\n", with: " \n") + "\n\n")?.token == "LviRYB25pCFQUQIe")
        // 别人手打的一行。
        #expect(InviteShareText.parse("邀请码：abc123，明天前有效") == .init(token: "abc123", server: nil))
        #expect(InviteShareText.parse("邀请码: abc123") == .init(token: "abc123", server: nil))
        // 只填了码本身、或者没有码：不动。
        #expect(InviteShareText.parse("LviRYB25pCFQUQIe") == nil)
        #expect(InviteShareText.parse("邀请码：\n\n") == nil)
        #expect(InviteShareText.parse("我的邀请码：\n还没发给你") == nil)
    }
}

// MARK: - 服务器管理：处理举报（响应照本机 tuwunel v2.1.0 实际返回的抄）

extension MatrixAccountClientTests {
    @Test func readsUserStatus() async throws {
        let client = makeClient { request in
            guard request.path.removingPercentEncoding == "/_synapse/admin/v2/users/@bob:beam.example.com" else { return notFound }
            return .json(200, #"{"name":"@bob:beam.example.com","is_guest":false,"admin":false,"deactivated":false,"locked":true,"shadow_banned":false,"suspended":false,"erased":false,"consent_ts":null,"creation_ts":0,"last_seen_ts":1797413935498,"displayname":"bob"}"#)
        }
        let status = try await client.adminUserStatus("@bob:beam.example.com", credentials: credentials)
        #expect(status == AdminUserStatus(admin: false, deactivated: false, locked: true, displayName: "bob"))

        let missing = makeClient { _ in .json(404, #"{"errcode":"M_NOT_FOUND","error":"M_NOT_FOUND: User not found"}"#) }
        #expect(try await missing.adminUserStatus("@nobody:beam.example.com", credentials: credentials) == nil)
    }

    @Test func locksAndDeactivates() async throws {
        let client = makeClient { request in
            switch (request.method, request.path.removingPercentEncoding) {
            case ("PUT", "/_matrix/client/v1/admin/lock/@bob:beam.example.com"): .json(200, #"{"locked":true}"#)
            case ("POST", "/_synapse/admin/v1/deactivate/@bob:beam.example.com"): .json(200, #"{"id_server_unbind_result":"success"}"#)
            default: notFound
            }
        }
        try await client.setUserLocked("@bob:beam.example.com", locked: true, credentials: credentials)
        #expect(StubServer.shared.log.last?.json["locked"] as? Bool == true)
        try await client.deactivateUser("@bob:beam.example.com", credentials: credentials)
        #expect(StubServer.shared.log.last?.json["erase"] as? Bool == false)

        let selfLock = makeClient { _ in .json(403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: You cannot suspend or lock your own account"}"#) }
        await #expect(throws: MatrixAccountError.notServerAdmin) {
            try await selfLock.setUserLocked("@lin:beam.example.com", locked: true, credentials: credentials)
        }
    }

    @Test func readsReportedEvent() async throws {
        let client = makeClient { request in
            guard request.path.removingPercentEncoding == "/_synapse/admin/v1/rooms/!r:beam.example.com/context/$e1", request.query == "limit=0"
            else { return notFound }
            return .json(200, #"{"start":"a","end":"b","events_before":[],"state":[{"type":"m.room.create"}],"event":{"type":"m.room.message","sender":"@bob:beam.example.com","event_id":"$e1","content":{},"unsigned":{"redacted_because":{"type":"m.room.redaction"}}}}"#)
        }
        let event = try await client.reportedEvent(roomID: "!r:beam.example.com", eventID: "$e1", credentials: credentials)
        #expect(event == ReportedEvent(type: "m.room.message", sender: "@bob:beam.example.com", redacted: true))
    }
}

// MARK: - 服务器管理：重置密码

extension MatrixAccountClientTests {
    @Test func resetsPassword() async throws {
        let client = makeClient { request in
            guard request.method == "POST",
                  request.path.removingPercentEncoding == "/_synapse/admin/v1/reset_password/@bob:beam.example.com"
            else { return .json(404, #"{"errcode":"M_NOT_FOUND","error":"M_NOT_FOUND: User not found"}"#) }
            return .json(200, "{}")
        }
        try await client.resetPassword("@bob:beam.example.com", newPassword: "abcd-efgh-jkmn-pqrs", logoutDevices: false, credentials: credentials)
        let body = try #require(StubServer.shared.log.first).json
        #expect(body["new_password"] as? String == "abcd-efgh-jkmn-pqrs")
        #expect(body["logout_devices"] as? Bool == false)

        await #expect(throws: MatrixAccountError.userNotFound) {
            try await client.resetPassword("@nobody:beam.example.com", newPassword: "x", logoutDevices: true, credentials: credentials)
        }
    }
}

/// 注销真删干净：响应照本机 tuwunel v2.1.0 实测抄的（2026-12-16）。
extension MatrixAccountClientTests {
    private static let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
    private static let noBackup = StubReply.json(404, #"{"errcode":"M_NOT_FOUND","error":"M_NOT_FOUND: Key backup does not exist."}"#)

    /// 先核对密码（空列表删设备），不是管理员就删光所有备份版本（删了新的，旧的露出来）。
    @Test func prepareDeactivationDeletesEveryBackupVersion() async throws {
        let versions = Locked(["101", "103"])
        let client = makeClient { request in
            switch (request.method, request.path) {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                guard let auth = request.json["auth"] as? [String: Any] else { return .json(401, Self.uia) }
                #expect((request.json["devices"] as? [Any])?.isEmpty == true)
                return auth["password"] as? String == "pw-1" ? .json(200, "{}")
                    : .json(401, #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-2","errcode":"M_FORBIDDEN","error":"Invalid username or password."}"#)
            case ("GET", let path) where path.hasSuffix("/admin"):
                return .json(403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: Only server administrators can use this endpoint"}"#)
            case ("GET", "/_matrix/client/v3/room_keys/version"):
                guard let latest = versions.withLock({ $0.last }) else { return Self.noBackup }
                return .json(200, #"{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{"public_key":"b"},"count":0,"etag":"104","version":"\#(latest)"}"#)
            case ("DELETE", let path) where path.hasPrefix("/_matrix/client/v3/room_keys/version/"):
                let version = String(path.split(separator: "/").last ?? "")
                versions.withLock { $0.removeAll { $0 == version } }
                return .json(200, "{}")
            default:
                return notFound
            }
        }
        await #expect(throws: MatrixAccountError.wrongCredentials) {
            try await client.prepareDeactivation(password: "nope", credentials: credentials)
        }
        #expect(versions.withLock { $0.count } == 2)
        try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
        #expect(versions.withLock { $0.isEmpty })
        let deletes = StubServer.shared.log.filter { $0.method == "DELETE" }.map(\.path)
        #expect(deletes == ["/_matrix/client/v3/room_keys/version/103", "/_matrix/client/v3/room_keys/version/101"])
    }

    /// 唯一的管理员：服务器不让注销，备份一个都不能先删。维护账号 @beam-ops 不算别的管理员。
    @Test func lastAdminKeepsBackup() async throws {
        let client = makeClient { request in
            switch (request.method, request.path.removingPercentEncoding ?? "") {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                return request.json["auth"] == nil ? .json(401, Self.uia) : .json(200, "{}")
            case ("GET", "/_synapse/admin/v1/users/@lin:beam.example.com/admin"):
                return .json(200, #"{"admin":true}"#)
            case ("GET", "/_synapse/admin/v3/users"):
                #expect(request.query?.contains("deactivated=false") == true)
                return .json(200, #"{"users":[{"name":"@lin:beam.example.com","is_guest":false,"admin":true,"deactivated":false,"shadow_banned":false,"displayname":"lin","creation_ts":0,"erased":false,"last_seen_ts":1,"locked":false},{"name":"@bob:beam.example.com","admin":false,"deactivated":false},{"name":"@beam-ops:beam.example.com","admin":true,"deactivated":false}],"next_token":null,"total":3}"#)
            default:
                return notFound
            }
        }
        await #expect(throws: MatrixAccountError.lastAdmin) {
            try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
        }
        #expect(!StubServer.shared.log.contains { $0.path.contains("room_keys") })
    }

    /// 别的服务器没开放管理接口（反代回 404）：当不是管理员，照常删备份。
    @Test func prepareDeactivationWithoutAdminAPI() async throws {
        let client = makeClient { request in
            switch (request.method, request.path) {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                return request.json["auth"] == nil ? .json(401, Self.uia) : .json(200, "{}")
            case ("GET", "/_matrix/client/v3/room_keys/version"):
                return Self.noBackup
            default:
                return .json(404, "<html>not found</html>")
            }
        }
        try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
    }

    /// 问管理员身份时出了别的错（5xx、回的东西看不懂、断网）：不能当成“不是管理员”，备份一个都不删。
    @Test(arguments: [
        StubReply.json(500, #"{"errcode":"M_UNKNOWN","error":"boom"}"#),
        StubReply.json(502, "<html>bad gateway</html>"),
        StubReply.json(200, #"{"unexpected":true}"#),
        StubReply.offline,
    ])
    func adminCheckFailureKeepsBackup(adminResponse: StubReply) async throws {
        let client = makeClient { request in
            switch (request.method, request.path.removingPercentEncoding ?? "") {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                return request.json["auth"] == nil ? .json(401, Self.uia) : .json(200, "{}")
            case ("GET", "/_synapse/admin/v1/users/@lin:beam.example.com/admin"):
                return adminResponse
            default:
                return notFound
            }
        }
        await #expect(throws: MatrixAccountError.self) {
            try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
        }
        #expect(!StubServer.shared.log.contains { $0.path.contains("room_keys") })
    }

    /// 管理接口回 M_UNRECOGNIZED（服务器不认这个接口）：和 404 一样当不是管理员，照常删备份。
    @Test func prepareDeactivationWithUnrecognizedAdminAPI() async throws {
        let client = makeClient { request in
            switch (request.method, request.path) {
            case ("POST", "/_matrix/client/v3/delete_devices"):
                return request.json["auth"] == nil ? .json(401, Self.uia) : .json(200, "{}")
            case ("GET", "/_matrix/client/v3/room_keys/version"):
                return Self.noBackup
            default:
                return .json(400, #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
            }
        }
        try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
    }

    /// 第一轮不带密码服务器就回 200：密码没核对过，不能往下删备份（#118）。
    @Test func passwordCheckWithoutChallengeStopsDeactivation() async throws {
        let client = makeClient { request in
            request.path == "/_matrix/client/v3/delete_devices" ? .json(200, "{}") : notFound
        }
        await #expect(throws: MatrixAccountError.deactivationUnsupported) {
            try await client.prepareDeactivation(password: "pw-1", credentials: credentials)
        }
        #expect(!StubServer.shared.log.contains { $0.path.hasPrefix("/_matrix/client/v3/room_keys") })
    }

    @Test func noBackupIsFine() async throws {
        let client = makeClient { request in
            request.path == "/_matrix/client/v3/room_keys/version" ? Self.noBackup : notFound
        }
        try await client.deleteKeyBackups(credentials)
    }

    /// v3 的用户列表按 next_token 翻页。
    @Test func listsDeactivatedUsersAcrossPages() async throws {
        let client = makeClient { request in
            guard request.path == "/_synapse/admin/v3/users" else { return notFound }
            if request.query?.contains("from=1") == true {
                return .json(200, #"{"users":[{"name":"@conduit:beam.example.com","is_guest":false,"admin":true,"deactivated":true}],"next_token":null,"total":2}"#)
            }
            #expect(request.query?.contains("deactivated=true") == true)
            return .json(200, #"{"users":[{"name":"@alice:beam.example.com","is_guest":false,"admin":false,"deactivated":true,"shadow_banned":false,"displayname":null,"creation_ts":0,"erased":true,"last_seen_ts":null,"locked":false}],"next_token":"1","total":2}"#)
        }
        let users = try await client.adminUsers(deactivated: true, credentials: credentials)
        #expect(users.map(\.name) == ["@alice:beam.example.com", "@conduit:beam.example.com"])
    }

    // MARK: 通行密钥找回账号数据

    @Test func passkeyRecoveryAccountDataRoundtripAnd404() async throws {
        let saved = Locked<Data?>(nil)
        let client = makeClient { request in
            let expectedPath = "/_matrix/client/v3/user/@lin:beam.example.com/account_data/io.awe0.beam.passkey_recovery"
            guard request.path == expectedPath else { return notFound }
            #expect(request.authorization == "Bearer token-1")
            if request.method == "PUT" {
                saved.withLock { $0 = request.body }
                return .json(200, "{}")
            }
            if request.method == "GET" {
                if let body = saved.withLock({ $0 }), let text = String(data: body, encoding: .utf8) {
                    return .json(200, text)
                }
                return notFound
            }
            return notFound
        }

        // 没存过：404 返回 nil。
        #expect(try await client.passkeyRecoveryStore(credentials) == nil)

        // 写入并读回。
        let record = PasskeyRecoveryRecord(
            credentialID: Data([1, 2, 3, 4]),
            salt: Data(repeating: 9, count: 32),
            secretStorageKeyID: "4s-key-1",
            sealedBox: Data([5, 6, 7, 8]),
            createdAt: 1_700_000_000_000
        )
        let store = PasskeyRecoveryStore(records: [record])
        try await client.savePasskeyRecoveryStore(store, credentials: credentials)
        #expect(try await client.passkeyRecoveryStore(credentials) == store)
    }

    @Test func defaultSecretStorageKeyIDReadsValueAndHandles404() async throws {
        let present = Locked(false)
        let client = makeClient { request in
            let expectedPath = "/_matrix/client/v3/user/@lin:beam.example.com/account_data/m.secret_storage.default_key"
            guard request.path == expectedPath, request.method == "GET" else { return notFound }
            return present.withLock { $0 } ? .json(200, #"{"key":"  abc123  "}"#) : notFound
        }
        #expect(try await client.defaultSecretStorageKeyID(credentials) == nil)
        present.withLock { $0 = true }
        #expect(try await client.defaultSecretStorageKeyID(credentials) == "abc123")
    }
}

/// 桩里跨请求记状态用（Mutex 不能被逃逸闭包捕获）。
private final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<T: Sendable>(_ body: (inout sending Value) -> sending T) -> T { mutex.withLock(body) }
}

@Suite struct TemporaryPasswordTests {
    @Test func formatAndAlphabet() {
        let password = TemporaryPassword.make()
        let groups = password.split(separator: "-")
        #expect(groups.count == 4)
        #expect(groups.allSatisfy { $0.count == 4 })
        #expect(password.replacingOccurrences(of: "-", with: "").allSatisfy { TemporaryPassword.alphabet.contains($0) })
        #expect(!"0o1li".contains { TemporaryPassword.alphabet.contains($0) })
        #expect(TemporaryPassword.make() != TemporaryPassword.make())
    }

    @Test func shareTextPutsPasswordOnItsOwnLine() {
        #expect(TemporaryPassword.shareText("abcd-efgh-jkmn-pqrs").contains("\n\nabcd-efgh-jkmn-pqrs\n\n"))
    }
}

/// 桩服务器里数第几次请求。
private final class Counter: Sendable {
    private let value = Mutex(0)

    func next() -> Int {
        value.withLock { value in
            defer { value += 1 }
            return value
        }
    }
}

// MARK: - 苹果登录（响应格式照 server/mailcode/apple.py）

private let apple = AppleIdentity(homeserver: base, session: "S", userID: "@lin:beam.example.com")

extension MatrixAccountClientTests {
    /// 和服务端 `nonce_for` 算的一样；服务器名用 App 传进来的，不用服务器报的。
    @Test func appleNonceMatchesTheServer() async throws {
        let client = makeClient { _ in .json(200, #"{"challenge":"abc","server":"evil.example.com"}"#) }
        let challenge = try await client.appleChallenge(homeserver: base, server: "beam.example.com")
        #expect(challenge.nonce == "d91faf37969ad40e27ace2089874d3023b90ed72e12325dc5a5d64933eca3dd4")
    }

    @Test func appleIsOfferedOnlyByTheExpectedServer() async {
        let ok = makeClient { _ in .json(200, #"{"client_id":"io.awe0.beam","server":"beam.example.com"}"#) }
        #expect(await ok.supportsApple(homeserver: base, server: "beam.example.com") == true)
        #expect(await ok.supportsApple(homeserver: base, server: "other.example.com") == false)
        let off = makeClient { _ in notFound }
        #expect(await off.supportsApple(homeserver: base, server: "beam.example.com") == false)
        let down = makeClient { _ in .offline }
        #expect(await down.supportsApple(homeserver: base, server: "beam.example.com") == nil, "问不到不能当成没开")
    }

    /// 先建号、差邀请码停下来；填了再来一次就建好并登录，凭据存下来。
    @Test func appleRegistrationPausesForTheInviteThenSignsIn() async throws {
        let store = InMemoryCredentialStore()
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_beam/apple/register":
                request.json["invite"] == nil
                    ? .json(400, #"{"errcode":"IO.AWE0.BEAM_INVITE_REQUIRED","error":""}"#)
                    : .json(200, #"{"user_id":"@lin:beam.example.com"}"#)
            case "/_beam/apple/login":
                .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"abc","device_id":"D2"}"#)
            default: notFound
            }
        }
        let new = AppleIdentity(homeserver: base, session: "S", userID: nil)
        await #expect(throws: RegistrationPaused(need: .invite, session: "")) {
            _ = try await session.registerWithApple(new, username: "lin", invite: nil)
        }
        let info = try await session.registerWithApple(new, username: "lin", invite: "code")
        #expect(info.userID.localpart == "lin")
        #expect(try store.load()?.accessToken == "abc")
    }

    @Test(arguments: [
        ("IO.AWE0.BEAM_APPLE_EXPIRED", MatrixAccountError.appleExpired),
        ("IO.AWE0.BEAM_APPLE_UNLINKED", .appleUnlinked),
        ("IO.AWE0.BEAM_APPLE_LINKED", .appleLinkedElsewhere),
        ("IO.AWE0.BEAM_APPLE_NO_EMAIL", .appleNoEmail),
        ("IO.AWE0.BEAM_INVITE_WRONG", .invalidRegistrationToken),
        ("M_THREEPID_IN_USE", .appleEmailTaken),
        ("M_USER_IN_USE", .usernameTaken),
    ])
    func appleErrors(errcode: String, expected: MatrixAccountError) async {
        let client = makeClient { _ in .json(400, "{\"errcode\":\"\(errcode)\",\"error\":\"\"}") }
        await #expect(throws: expected) { _ = try await client.registerWithApple(apple, username: "lin", invite: nil) }
    }

    /// 用苹果确认的是别人（或者没关联过）：设密码、注销一概不发出去。
    @Test(arguments: [
        ("@mia:beam.example.com", MatrixAccountError.appleOtherAccount),
        (nil, .appleUnlinked),
    ] as [(String?, MatrixAccountError)])
    func appleOfAnotherAccountCannotTouchThisOne(userID: String?, expected: MatrixAccountError) async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { _ in .json(200, "{}") }
        let other = AppleIdentity(homeserver: base, session: "S", userID: userID)
        await #expect(throws: expected) { try await session.setPassword("new-password", apple: other) }
        await #expect(throws: expected) { _ = try await session.deactivate(apple: other) }
        await #expect(throws: expected) { _ = try await session.reauthenticate(apple: other) }
        #expect(StubServer.shared.log.isEmpty)
        #expect(try store.load() == credentials)
    }

    /// 看绑的邮箱、换邮箱。
    @Test func boundEmailAndChange() async throws {
        let session = makeSession(store: InMemoryCredentialStore(credentials)) { request in
            switch request.path {
            case "/_matrix/client/v3/account/3pid":
                .json(200, #"{"threepids":[{"medium":"msisdn","address":"1","added_at":9},{"medium":"email","address":"old@example.com","added_at":1},{"medium":"email","address":"new@example.com","added_at":2}]}"#)
            case "/_beam/email/change":
                request.json["password"] as? String == "right"
                    ? .json(200, #"{"email":"next@example.com"}"#) : .json(403, #"{"errcode":"M_FORBIDDEN","error":""}"#)
            default: notFound
            }
        }
        #expect(try await session.boundEmail() == "new@example.com")
        let proof = EmailProof(sid: "sid1", clientSecret: "secret1")
        #expect(try await session.changeEmail(password: "right", proof: proof) == "next@example.com")
        #expect(StubServer.shared.log.last?.json["client_secret"] as? String == "secret1")
        await #expect(throws: MatrixAccountError.wrongCredentials) { try await session.changeEmail(password: "wrong", proof: proof) }
    }

    /// 还没登录时用邮箱和登录密码关联苹果，关联好接着登录。
    @Test func appleLinksAnExistingAccountBeforeSigningIn() async throws {
        let store = InMemoryCredentialStore()
        let session = makeSession(store: store) { request in
            switch (request.path, request.json["password"] as? String) {
            case ("/_beam/apple/link", "right"): .json(200, #"{"user_id":"@lin:beam.example.com"}"#)
            case ("/_beam/apple/link", _): .json(403, #"{"errcode":"M_FORBIDDEN","error":""}"#)
            case ("/_beam/apple/login", _): .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"token-2","device_id":"DEV2"}"#)
            default: notFound
            }
        }
        let new = AppleIdentity(homeserver: base, session: "S", userID: nil, email: "a@example.com", emailTaken: true)
        await #expect(throws: MatrixAccountError.wrongEmailOrPassword) {
            _ = try await session.signInByLinkingApple(new, email: "a@example.com", password: "wrong")
        }
        #expect(try store.load() == nil)
        #expect(try await session.signInByLinkingApple(new, email: "a@example.com", password: "right").deviceID == "DEV2")
        #expect(StubServer.shared.log.contains { $0.path == "/_beam/apple/link" && $0.json["email"] as? String == "a@example.com" })
    }

    /// 注销：先删钥匙备份，成功后清凭据；苹果那边撤没撤销原样告诉界面。
    @Test func appleDeactivationDeletesBackupsFirst() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            request.path == "/_beam/apple/deactivate" ? .json(200, #"{"revoked":false}"#) : notFound
        }
        #expect(try await session.deactivate(apple: apple) == false)
        let paths = StubServer.shared.log.map(\.path)
        #expect(paths.last == "/_beam/apple/deactivate")
        #expect(paths.contains("/_matrix/client/v3/room_keys/version"))
        #expect(try store.load() == nil)
    }

    /// 注销的回应丢了：令牌已经不认了就是注销成了，还认就是没成。
    @Test(arguments: [true, false]) func appleDeactivationWithLostReply(gone: Bool) async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            switch request.path {
            case "/_beam/apple/deactivate": .offline
            case "/_matrix/client/v3/account/whoami":
                gone ? .json(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":""}"#) : .json(200, #"{"user_id":"@lin:beam.example.com"}"#)
            default: notFound
            }
        }
        if gone {
            #expect(try await session.deactivate(apple: apple) == false)
            #expect(try store.load() == nil)
        } else {
            await #expect(throws: MatrixAccountError.deactivationIncomplete) { _ = try await session.deactivate(apple: apple) }
            #expect(try store.load() == credentials)
        }
    }

    /// 软退出后用苹果接着用：带上原来的设备 ID。
    @Test func appleReauthenticationKeepsTheDevice() async throws {
        let store = InMemoryCredentialStore(credentials)
        let session = makeSession(store: store) { request in
            request.path == "/_beam/apple/login" && request.json["device_id"] as? String == "DEV1"
                ? .json(200, #"{"user_id":"@lin:beam.example.com","access_token":"token-2","device_id":"DEV1"}"#) : notFound
        }
        #expect(try await session.reauthenticate(apple: apple).deviceID == "DEV1")
        #expect(try store.load()?.accessToken == "token-2")
    }

    /// 关联：已经关联着这个账号就算成，关联着别人的不动。
    @Test func appleLinking() async throws {
        let session = makeSession(store: InMemoryCredentialStore(credentials)) { request in
            guard request.path == "/_beam/apple/link" else { return notFound }
            return request.json["password"] as? String == "right"
                ? .json(200, #"{"user_id":"@lin:beam.example.com"}"#) : .json(403, #"{"errcode":"M_FORBIDDEN","error":""}"#)
        }
        let new = AppleIdentity(homeserver: base, session: "S", userID: nil)
        try await session.linkApple(new, password: "right")
        #expect(StubServer.shared.log.last?.json["username"] as? String == "lin")
        await #expect(throws: MatrixAccountError.wrongCredentials) { try await session.linkApple(new, password: "wrong") }
        try await session.linkApple(apple, password: "wrong")
        await #expect(throws: MatrixAccountError.appleLinkedElsewhere) {
            try await session.linkApple(AppleIdentity(homeserver: base, session: "S", userID: "@mia:beam.example.com"), password: "right")
        }
    }
}

/// 账户 ID：响应格式照 server/mailcode/usernames.py。
extension MatrixAccountClientTests {
    @Test func changesTheAccountID() async throws {
        let client = makeClient { request in
            guard request.path == "/_beam/username" else { return .json(404, #"{"errcode":"M_UNRECOGNIZED"}"#) }
            guard request.method == "POST" else { return .json(200, #"{"username":"b0000001","next_change":null}"#) }
            return switch request.json["username"] as? String {
            case "taken": .json(400, #"{"errcode":"M_USER_IN_USE","error":"Username is taken"}"#)
            case "admin": .json(400, #"{"errcode":"M_INVALID_USERNAME","error":""}"#)
            case "again": .json(403, #"{"errcode":"IO.AWE0.BEAM_USERNAME_TOO_SOON","error":"","next_change":1800000000000}"#)
            default: .json(200, #"{"username":"linlin","next_change":1800000000000}"#)
            }
        }
        #expect(try await client.ownUsername(credentials) == OwnUsername(name: "b0000001"))
        #expect(try await client.changeUsername(to: "linlin", onlyChecking: true, credentials: credentials)
            == OwnUsername(name: "linlin", nextChange: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(StubServer.shared.log.last?.json["check"] as? Bool == true)
        await #expect(throws: MatrixAccountError.usernameTaken) {
            try await client.changeUsername(to: "taken", onlyChecking: true, credentials: credentials)
        }
        await #expect(throws: MatrixAccountError.usernameReserved) {
            try await client.changeUsername(to: "admin", onlyChecking: true, credentials: credentials)
        }
        await #expect(throws: MatrixAccountError.usernameChangedRecently) {
            try await client.changeUsername(to: "again", onlyChecking: false, credentials: credentials)
        }
    }

    /// 只有服务器明说没有才算没有；没问成的不能当成没有这个人。
    @Test func findsPeopleByAccountID() async throws {
        let client = makeClient { request in
            switch request.json["username"] as? String {
            case "linlin": .json(200, #"{"user_id":"@b0000001:beam.example.com"}"#)
            case "nobody": .json(404, #"{"errcode":"M_NOT_FOUND","error":""}"#)
            default: .json(502, "{}")
            }
        }
        #expect(try await client.findUser(username: "linlin", credentials: credentials).description == "@b0000001:beam.example.com")
        await #expect(throws: MatrixAccountError.userNotFound) { try await client.findUser(username: "nobody", credentials: credentials) }
        await #expect(throws: MatrixAccountError.server(status: 502, errcode: nil)) { try await client.findUser(username: "down", credentials: credentials) }
    }

    /// 没改过的不在里面；值是 null 的（那一段是别人的账户 ID）要和“不在里面”分得开。
    @Test func namesKeepNull() async throws {
        let client = makeClient { _ in .json(200, #"{"names":{"@b0000001:beam.example.com":"linlin","@old:beam.example.com":null}}"#) }
        let names = try await client.usernames(
            of: ["@b0000001:beam.example.com", "@old:beam.example.com", "@amy:beam.example.com"], credentials: credentials)
        #expect(names.count == 2)
        #expect(names["@b0000001:beam.example.com"] == .some("linlin"))
        #expect(names["@old:beam.example.com"] == .some(nil))
        #expect(names["@amy:beam.example.com"] == nil)
    }
}

@Suite struct AccountIDFormatTests {
    @Test func randomOnesAreReservedForRegistration() {
        for _ in 0..<200 {
            let id = Username.randomAccountID()
            #expect(id.wholeMatch(of: /b[0-9]{7}/) != nil)
            #expect(!Username.isWellFormed(id))
        }
    }

    @Test func rules() {
        for good in ["linlin", "lin_2", "a1234", "b12345678", "a_b_c"] { #expect(Username.isWellFormed(good), "\(good)") }
        for bad in ["", "lin", "1linlin", "_linlin", "linlin_", "lin__lin", "lin-lin", "Linlin", "林林林林林",
                    "abcdefghijklmnopqrstu", "b1234567"] { #expect(!Username.isWellFormed(bad), "\(bad)") }
        #expect(Username.clean(" @LinLin\n") == "linlin")
    }
}
