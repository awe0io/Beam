import Foundation

/// 邮箱登录、找回密码、换邮箱（服务端见 server/mailcode/login.py）。

/// 这台服务器在邮箱这块会什么（`GET /_beam/email`）。不是 Beam 的服务器什么都没有。
public struct EmailSupport: Sendable, Equatable {
    /// 会发 6 位验证码：注册能验证邮箱、忘了密码能自己找回。
    public var sendsCodes: Bool
    /// 用邮箱登录；没有就照标准 Matrix 用用户名。
    public var signsIn: Bool
    /// 有账户 ID 登记：注册时随机起，进去后能改（Username.swift）。
    public var usernames: Bool

    public init(sendsCodes: Bool, signsIn: Bool, usernames: Bool = false) {
        self.sendsCodes = sendsCodes
        self.signsIn = signsIn
        self.usernames = usernames
    }

    public static let none = EmailSupport(sendsCodes: false, signsIn: false)
}

/// 验证码用来干什么：三个发码接口不一样，对“这个邮箱注册过没有”的要求也相反。
public enum EmailCodePurpose: Sendable, Equatable {
    case register, resetPassword, changeEmail

    var path: String {
        switch self {
        case .register: "register"
        case .resetPassword: "account/password"
        case .changeEmail: "account/3pid"
        }
    }
}

extension MatrixAccountClient {
    /// 断网、限流、服务器出错都抛错，不能当成“不支持”：那样会让人用用户名去登录一台只认邮箱的服务器。
    public func emailSupport(homeserver: URL) async throws -> EmailSupport {
        let (data, response) = try await send("GET", homeserver.appending(path: "_beam/email"))
        if response.statusCode == 429 { throw MatrixAccountError.rateLimited }
        if response.statusCode >= 500 { throw MatrixAccountError.cannotConnect }
        guard response.statusCode == 200, let info = try? JSONDecoder().decode(EmailInfo.self, from: data) else { return .none }
        return EmailSupport(sendsCodes: info.codeLength == 6, signsIn: info.login == true, usernames: info.usernames == true)
    }

    /// `POST /_beam/email/login`，回应和 Matrix 的 `/login` 一样。
    public func login(homeserver: URL, email: String, password: String, deviceName: String) async throws -> MatrixCredentials {
        let (data, response) = try await send(
            "POST", homeserver.appending(path: "_beam/email/login"),
            body: EmailLoginBody(email: email, password: password, deviceName: deviceName), timeout: 60)
        guard response.statusCode == 200 else {
            let error = Self.error(from: data, status: response.statusCode, during: .login)
            throw error == .wrongCredentials ? MatrixAccountError.wrongEmailOrPassword : error
        }
        return try credentials(from: data, homeserver: homeserver)
    }

    /// 忘了登录密码：拿核对过验证码的邮箱设一个新的，不用登录。
    public func resetPassword(homeserver: URL, proof: EmailProof, new: String, signOutOtherDevices: Bool) async throws {
        let (data, response) = try await send(
            "POST", homeserver.appending(path: "_matrix/client/v3/account/password"),
            body: ResetPasswordBody(newPassword: new, logoutDevices: signOutOtherDevices, auth: .init(proof: Proof(proof))))
        if response.statusCode == 200 { return }
        let error = Self.error(from: data, status: response.statusCode, during: .register)
        // 证明用过了、过期了，或者服务器不认：重新收一次验证码。
        throw error == .registrationClosed ? MatrixAccountError.registrationExpired : error
    }

    /// 账号绑着的邮箱；没绑是 nil。换邮箱时旧的没解掉会有两个，取最后绑的。
    public func boundEmail(_ credentials: MatrixCredentials) async throws -> String? {
        let (data, response) = try await send(
            "GET", credentials.homeserver.appending(path: "_matrix/client/v3/account/3pid"), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(BoundReply.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.threepids.filter { $0.medium == "email" }.max { ($0.addedAt ?? 0) < ($1.addedAt ?? 0) }?.address
    }

    /// `POST /_beam/email/change`：换成 `proof` 证明过的那个邮箱，要登录密码。返回换好的邮箱。
    public func changeEmail(password: String, proof: EmailProof, credentials: MatrixCredentials) async throws -> String {
        let (data, response) = try await send(
            "POST", credentials.homeserver.appending(path: "_beam/email/change"),
            body: ChangeEmailBody(password: password, sid: proof.sid, clientSecret: proof.clientSecret),
            token: credentials.accessToken, timeout: 60)
        if response.statusCode == 200 {
            guard let body = try? JSONDecoder().decode(ChangedReply.self, from: data) else { throw MatrixAccountError.invalidResponse }
            return body.email
        }
        switch (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode {
        case "M_FORBIDDEN": throw MatrixAccountError.wrongCredentials
        case "M_THREEPID_IN_USE": throw MatrixAccountError.emailTaken
        case "M_THREEPID_AUTH_FAILED", "M_NOT_FOUND": throw MatrixAccountError.registrationExpired
        default: throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
    }

    private struct EmailInfo: Decodable {
        var codeLength: Int?
        var login: Bool?
        var usernames: Bool?
        enum CodingKeys: String, CodingKey { case codeLength = "code_length", login, usernames }
    }

    private struct EmailLoginBody: Encodable {
        var email: String
        var password: String
        var deviceName: String
        enum CodingKeys: String, CodingKey { case email, password, deviceName = "initial_device_display_name" }
    }

    private struct Proof: Encodable {
        var sid: String
        var clientSecret: String
        init(_ proof: EmailProof) { (sid, clientSecret) = (proof.sid, proof.clientSecret) }
        enum CodingKeys: String, CodingKey { case sid, clientSecret = "client_secret" }
    }

    private struct ResetPasswordBody: Encodable {
        struct Auth: Encodable {
            var type = MatrixAccountClient.emailStage
            var proof: Proof
            enum CodingKeys: String, CodingKey { case type, proof = "threepid_creds" }
        }
        var newPassword: String
        var logoutDevices: Bool
        var auth: Auth
        enum CodingKeys: String, CodingKey { case auth, newPassword = "new_password", logoutDevices = "logout_devices" }
    }

    private struct ChangeEmailBody: Encodable {
        var password: String
        var sid: String
        var clientSecret: String
        enum CodingKeys: String, CodingKey { case password, sid, clientSecret = "client_secret" }
    }

    private struct ChangedReply: Decodable { var email: String }

    private struct BoundReply: Decodable {
        struct Entry: Decodable {
            var medium: String
            var address: String
            var addedAt: Int64?
            enum CodingKeys: String, CodingKey { case medium, address, addedAt = "added_at" }
        }
        var threepids: [Entry]
    }
}

extension MatrixSession {
    /// 演示账号、测试里的桩用不到邮箱。
    public func emailSupport(on homeserver: URL) async throws -> EmailSupport { .none }
    public func registrationPolicy(on homeserver: URL) async throws -> RegistrationPolicy { throw MatrixAccountError.unsupportedRegistration }
    public func sendEmailCode(
        to email: String, for purpose: EmailCodePurpose, clientSecret: String, attempt: Int, on homeserver: URL
    ) async throws -> String { throw MatrixAccountError.unsupportedRegistration }
    public func verifyEmailCode(_ code: String, proof: EmailProof, on homeserver: URL) async throws {
        throw MatrixAccountError.unsupportedRegistration
    }
    public func resetPassword(_ new: String, proof: EmailProof, signOutOtherDevices: Bool, on homeserver: URL) async throws {
        throw MatrixAccountError.passwordChangeUnsupported
    }
    public func boundEmail() async throws -> String? { nil }
    public func changeEmail(password: String, proof: EmailProof) async throws -> String { throw MatrixAccountError.passwordChangeUnsupported }
}
