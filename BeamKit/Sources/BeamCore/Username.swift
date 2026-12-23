import Foundation

/// 账户 ID（代码里叫 username）：找人用的，像微信号，和建好就不能改的 Matrix ID 是两回事（docs/ACCOUNT_ID.md）。
/// 注册时随机起 Matrix ID，没改过的人账户 ID 就是 Matrix ID 里那一段；登记在服务器上（server/mailcode/usernames.py），一年能改一次。
public enum Username {
    public static let lengths = 5...20

    /// 注册时起的 Matrix ID：`b` 加 7 位数字，念得出来。
    public static func randomAccountID(using generator: inout some RandomNumberGenerator) -> String {
        let digits = String(Int.random(in: 0...9_999_999, using: &generator))
        return "b" + String(repeating: "0", count: 7 - digits.count) + digits
    }

    public static func randomAccountID() -> String {
        var generator = SystemRandomNumberGenerator()
        return randomAccountID(using: &generator)
    }

    /// 输入框里打的：去掉空白、开头的 `@`，转小写。
    public static func clean(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("@") ? String(text.dropFirst()) : text
    }

    /// 样子对不对（和服务器同一套规矩）。保留的、有人用的要问服务器。
    public static func isWellFormed(_ name: String) -> Bool {
        lengths.contains(name.count)
            && name.wholeMatch(of: /[a-z][a-z0-9]*(_[a-z0-9]+)*/) != nil
            && name.wholeMatch(of: /b[0-9]{7}/) == nil
    }
}

/// 自己现在的账户 ID。
public struct OwnUsername: Sendable, Equatable {
    /// nil：Matrix ID 里那一段是别人的账户 ID，自己又没起过。
    public var name: String?
    /// 下次什么时候能改，现在就能改是 nil。
    public var nextChange: Date?

    public init(name: String?, nextChange: Date? = nil) {
        self.name = name
        self.nextChange = nextChange
    }
}

/// 输入框里填的、二维码里写的“找谁”。账户 ID 要问服务器是哪个账号，不能直接拼成 Matrix ID：那可能是另一个人。
public enum ContactAddress: Hashable, Sendable {
    case username(String, server: String)
    case account(MatrixUserID)

    /// 还没问到是谁时给人看的写法。
    public var text: String {
        switch self {
        case .username(let name, _): "@\(name)"
        case .account(let user): user.description
        }
    }

    public var server: String {
        switch self {
        case .username(_, let server): server
        case .account(let user): user.server
        }
    }
}

extension MatrixAccountClient {
    /// `GET /_beam/username`。
    public func ownUsername(_ credentials: MatrixCredentials) async throws -> OwnUsername {
        let (data, response) = try await send(
            "GET", credentials.homeserver.appending(path: "_beam/username"), token: credentials.accessToken)
        return try Self.ownUsername(from: data, response)
    }

    /// `POST /_beam/username`。`onlyChecking` 只问行不行，不真改。
    public func changeUsername(to name: String, onlyChecking: Bool, credentials: MatrixCredentials) async throws -> OwnUsername {
        let (data, response) = try await send(
            "POST", credentials.homeserver.appending(path: "_beam/username"),
            body: ChangeUsernameBody(username: name, check: onlyChecking), token: credentials.accessToken)
        return try Self.ownUsername(from: data, response)
    }

    /// `POST /_beam/username/find`：这个账户 ID 现在是谁的。没有这个人抛 `userNotFound`，没问成抛别的，不能当成没有。
    public func findUser(username: String, credentials: MatrixCredentials) async throws -> MatrixUserID {
        let (data, response) = try await send(
            "POST", credentials.homeserver.appending(path: "_beam/username/find"),
            body: ["username": username], token: credentials.accessToken)
        if response.statusCode == 404, (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode == "M_NOT_FOUND" {
            throw MatrixAccountError.userNotFound
        }
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(FoundReply.self, from: data), let user = MatrixUserID(body.userID) else {
            throw MatrixAccountError.invalidResponse
        }
        return user
    }

    /// `POST /_beam/username/names`：这些账号现在的账户 ID。没改过的不在结果里；值是 nil 的要显示完整 ID。
    public func usernames(of userIDs: [String], credentials: MatrixCredentials) async throws -> [String: String?] {
        let (data, response) = try await send(
            "POST", credentials.homeserver.appending(path: "_beam/username/names"),
            body: ["user_ids": userIDs], token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(NamesReply.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.names
    }

    private static func ownUsername(from data: Data, _ response: HTTPURLResponse) throws -> OwnUsername {
        guard response.statusCode == 200 else {
            switch (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode {
            case "IO.AWE0.BEAM_USERNAME_TOO_SOON": throw MatrixAccountError.usernameChangedRecently
            // 样子在本机查过了，服务器还说不行就是保留的。
            case "M_INVALID_USERNAME": throw MatrixAccountError.usernameReserved
            default: throw error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        guard let body = try? JSONDecoder().decode(OwnReply.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return OwnUsername(name: body.username, nextChange: body.nextChange.map { Date(timeIntervalSince1970: Double($0) / 1000) })
    }

    private struct OwnReply: Decodable {
        var username: String?
        var nextChange: Int64?
        enum CodingKeys: String, CodingKey { case username, nextChange = "next_change" }
    }

    private struct ChangeUsernameBody: Encodable {
        var username: String
        var check: Bool
    }

    private struct FoundReply: Decodable {
        var userID: String
        enum CodingKeys: String, CodingKey { case userID = "user_id" }
    }

    private struct NamesReply: Decodable { var names: [String: String?] }
}

extension MatrixSession {
    /// 演示账号、测试里的桩用不到账户 ID。
    public func ownUsername() async throws -> OwnUsername { throw MatrixAccountError.cannotConnect }
    public func changeUsername(to name: String, onlyChecking: Bool) async throws -> OwnUsername { throw MatrixAccountError.cannotConnect }
    public func findUser(username: String) async throws -> MatrixUserID { throw MatrixAccountError.cannotConnect }
    public func usernames(of userIDs: [String]) async throws -> [String: String?] { throw MatrixAccountError.cannotConnect }
}
