import CryptoKit
import Foundation

/// 苹果登录（服务端见 server/mailcode/apple.py）。App 弹系统的苹果登录，把身份令牌交给服务器核对，
/// 换来一个短期的 `session`；登录、注册、关联、设密码、注销都拿它去办。

/// 弹苹果登录之前向服务器要的一次性随机数。
public struct AppleChallenge: Sendable, Equatable {
    public var homeserver: URL
    /// 服务器名，写进 nonce 里。用 App 认定的那个，不用服务器自己报的：
    /// 不然别的服务器报个假名字，就能骗到一份拿去正式服登录的身份令牌。
    public var server: String
    public var challenge: String

    public init(homeserver: URL, server: String, challenge: String) {
        self.homeserver = homeserver
        self.server = server
        self.challenge = challenge
    }

    /// 交给苹果、苹果原样签进身份令牌里的 nonce。
    public var nonce: String {
        SHA256.hash(data: Data("beam-apple|\(server)|\(challenge)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// 服务器核对过的苹果身份。
public struct AppleIdentity: Sendable, Equatable {
    public var homeserver: URL
    public var session: String
    /// 关联着的账号；还没账号是 nil，要先起用户名。
    public var userID: String?
    /// 苹果给的邮箱（选了“隐藏邮件地址”就是苹果的转发地址）。
    public var email: String?
    /// 还没关联，但这个邮箱已经注册过 Beam：输登录密码关联上，不再建一个。
    public var emailTaken: Bool
    /// 是苹果的转发地址：看不出以前注册过没有，要问一声。
    public var hidesEmail: Bool

    public init(homeserver: URL, session: String, userID: String?, email: String? = nil, emailTaken: Bool = false, hidesEmail: Bool = false) {
        self.homeserver = homeserver
        self.session = session
        self.userID = userID
        self.email = email
        self.emailTaken = emailTaken
        self.hidesEmail = hidesEmail
    }
}

extension MatrixAccountClient {
    /// `GET /_beam/apple`：这台服务器开没开苹果登录、名字对不对。问不到（断网、服务器出错）是 nil。
    public func supportsApple(homeserver: URL, server: String) async -> Bool? {
        guard let (data, response) = try? await send("GET", homeserver.appending(path: "_beam/apple")) else { return nil }
        switch response.statusCode {
        case 200: return (try? JSONDecoder().decode(AppleInfo.self, from: data))?.server == server
        case 404: return false
        default: return nil
        }
    }

    public func appleChallenge(homeserver: URL, server: String) async throws -> AppleChallenge {
        let reply: ChallengeReply = try await apple("challenge", AppleRequest(), homeserver)
        return AppleChallenge(homeserver: homeserver, server: server, challenge: reply.challenge)
    }

    /// 把苹果给的身份令牌交给服务器核对。授权码留着注销时撤销用。
    public func confirmApple(_ challenge: AppleChallenge, identityToken: String, authorizationCode: String?) async throws -> AppleIdentity {
        let reply: SessionReply = try await apple(
            "session",
            AppleRequest(challenge: challenge.challenge, identityToken: identityToken, authorizationCode: authorizationCode),
            challenge.homeserver)
        return AppleIdentity(
            homeserver: challenge.homeserver, session: reply.session, userID: reply.userID,
            email: reply.email, emailTaken: reply.emailTaken ?? false, hidesEmail: reply.hiddenEmail ?? false)
    }

    public func loginWithApple(_ identity: AppleIdentity, deviceName: String, deviceID: String? = nil) async throws -> MatrixCredentials {
        let data = try await appleData(
            "login", AppleRequest(session: identity.session, deviceID: deviceID, deviceName: deviceName), identity.homeserver)
        return try credentials(from: data, homeserver: identity.homeserver)
    }

    /// 只建号不登录。回应丢了再调一次也没事，服务器会说已经注册好的是哪个。
    public func registerWithApple(_ identity: AppleIdentity, username: String, invite: String?) async throws -> String {
        let reply: UserReply = try await apple(
            "register", AppleRequest(session: identity.session, username: username, invite: invite), identity.homeserver, during: .register)
        return reply.userID
    }

    public func linkApple(_ identity: AppleIdentity, localpart: String, password: String) async throws {
        let _: UserReply = try await apple(
            "link", AppleRequest(session: identity.session, username: localpart, password: password), identity.homeserver, during: .login)
    }

    /// 还没登录时关联：用邮箱和登录密码证明账号是自己的。
    public func linkApple(_ identity: AppleIdentity, email: String, password: String) async throws {
        do {
            let _: UserReply = try await apple(
                "link", AppleRequest(session: identity.session, email: email, password: password), identity.homeserver, during: .login)
        } catch MatrixAccountError.wrongCredentials {
            throw MatrixAccountError.wrongEmailOrPassword
        }
    }

    public func setPassword(_ new: String, apple identity: AppleIdentity) async throws {
        _ = try await appleData("password", AppleRequest(session: identity.session, newPassword: new), identity.homeserver)
    }

    /// 返回苹果那边的授权撤销了没有。
    public func deactivate(apple identity: AppleIdentity) async throws -> Bool {
        let reply: DeactivateReply = try await apple(
            "deactivate", AppleRequest(session: identity.session, erase: true), identity.homeserver)
        return reply.revoked
    }

    public func hasLinkedApple(_ credentials: MatrixCredentials) async throws -> Bool {
        let (data, response) = try await send(
            "GET", credentials.homeserver.appending(path: "_beam/apple/link"), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(LinkReply.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.linked
    }

    private func apple<Reply: Decodable>(
        _ action: String, _ body: AppleRequest, _ homeserver: URL, during operation: MatrixAccountError.Operation = .authenticated
    ) async throws -> Reply {
        let data = try await appleData(action, body, homeserver, during: operation)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return reply
    }

    private func appleData(
        _ action: String, _ body: AppleRequest, _ homeserver: URL, during operation: MatrixAccountError.Operation = .authenticated
    ) async throws -> Data {
        // 服务器要转头去问苹果和 tuwunel，比一般接口慢。
        let (data, response) = try await send(
            "POST", homeserver.appending(path: "_beam/apple/\(action)"), body: body, timeout: 60)
        guard response.statusCode == 200 else { throw Self.appleError(from: data, status: response.statusCode, during: operation) }
        return data
    }

    static func appleError(from data: Data, status: Int, during operation: MatrixAccountError.Operation) -> any Error {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        switch body?.errcode {
        case "IO.AWE0.BEAM_APPLE_EXPIRED": return MatrixAccountError.appleExpired
        case "IO.AWE0.BEAM_APPLE_UNLINKED": return MatrixAccountError.appleUnlinked
        case "IO.AWE0.BEAM_APPLE_LINKED": return MatrixAccountError.appleLinkedElsewhere
        case "IO.AWE0.BEAM_APPLE_NO_EMAIL": return MatrixAccountError.appleNoEmail
        case "IO.AWE0.BEAM_INVITE_REQUIRED": return RegistrationPaused(need: .invite, session: "")
        case "IO.AWE0.BEAM_INVITE_WRONG": return MatrixAccountError.invalidRegistrationToken
        case "M_THREEPID_IN_USE": return MatrixAccountError.appleEmailTaken
        case "M_FORBIDDEN" where operation == .authenticated: return MatrixAccountError.appleRejected
        default: return error(from: data, status: status, during: operation)
        }
    }

    private struct AppleInfo: Decodable { var server: String }
    private struct ChallengeReply: Decodable { var challenge: String }
    private struct DeactivateReply: Decodable { var revoked: Bool }
    private struct LinkReply: Decodable { var linked: Bool }

    private struct SessionReply: Decodable {
        var session: String
        var userID: String?
        var email: String?
        var emailTaken: Bool?
        var hiddenEmail: Bool?
        enum CodingKeys: String, CodingKey {
            case session, email, userID = "user_id", emailTaken = "email_taken", hiddenEmail = "hidden_email"
        }
    }

    private struct UserReply: Decodable {
        var userID: String
        enum CodingKeys: String, CodingKey { case userID = "user_id" }
    }

    /// 几个接口的参数合在一起，nil 的不发。
    private struct AppleRequest: Encodable {
        var challenge: String?
        var identityToken: String?
        var authorizationCode: String?
        var session: String?
        var deviceID: String?
        var deviceName: String?
        var username: String?
        var email: String?
        var password: String?
        var invite: String?
        var newPassword: String?
        var erase: Bool?

        enum CodingKeys: String, CodingKey {
            case challenge, session, username, email, password, invite, erase
            case identityToken = "identity_token"
            case authorizationCode = "authorization_code"
            case deviceID = "device_id"
            case deviceName = "device_name"
            case newPassword = "new_password"
        }
    }
}

extension MatrixSession {
    /// 演示账号、测试里的桩没有苹果登录。
    public func supportsApple(server: String, on homeserver: URL) async -> Bool? { false }
    public func appleChallenge(server: String, on homeserver: URL) async throws -> AppleChallenge { throw MatrixAccountError.appleRejected }
    public func confirmApple(_ challenge: AppleChallenge, identityToken: String, authorizationCode: String?) async throws -> AppleIdentity {
        throw MatrixAccountError.appleRejected
    }
    public func signInWithApple(_ identity: AppleIdentity) async throws -> SessionInfo { throw MatrixAccountError.appleRejected }
    public func registerWithApple(_ identity: AppleIdentity, username: String, invite: String?) async throws -> SessionInfo {
        throw MatrixAccountError.appleRejected
    }
    public func signInByLinkingApple(_ identity: AppleIdentity, email: String, password: String) async throws -> SessionInfo {
        throw MatrixAccountError.appleRejected
    }
    public func hasLinkedApple() async throws -> Bool { false }
    public func linkApple(_ identity: AppleIdentity, password: String) async throws { throw MatrixAccountError.appleRejected }
    public func reauthenticate(apple identity: AppleIdentity) async throws -> SessionInfo { throw MatrixAccountError.appleRejected }
    public func setPassword(_ new: String, apple identity: AppleIdentity) async throws { throw MatrixAccountError.appleRejected }
    public func deactivate(apple identity: AppleIdentity) async throws -> Bool { throw MatrixAccountError.appleRejected }
}
