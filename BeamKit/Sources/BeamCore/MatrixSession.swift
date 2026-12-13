import Foundation

/// 登录时填的三项：服务器、用户名、密码。界面上分三步问（见 App 的 SignInView）。
public struct SignInRequest: Sendable, Equatable {
    public var homeserver: URL
    public var localpart: String
    public var password: String

    public init(homeserver: URL, localpart: String, password: String) {
        self.homeserver = homeserver
        self.localpart = localpart
        self.password = password
    }
}

/// 登录之后的账号信息。
public struct SessionInfo: Sendable, Equatable, Codable {
    public var userID: MatrixUserID
    public var homeserver: URL
    public var deviceID: String?

    public init(userID: MatrixUserID, homeserver: URL, deviceID: String? = nil) {
        self.userID = userID
        self.homeserver = homeserver
        self.deviceID = deviceID
    }
}

/// 聊天记录（密钥）有没有备份到服务器。“我”页顶部状态卡片显示它。
public enum KeyBackupState: Sendable, Equatable {
    /// 已备份。
    case enabled
    /// 没开备份，换设备会看不到以前的消息。
    case disabled
    /// 还不知道（没连上服务器，或占位实现）。
    case unknown
}

public enum MatrixSessionError: Error, Sendable, Equatable {
    case invalidRequest
}

/// App 和 Matrix 之间的接口。界面只认这个协议，不直接碰 Matrix SDK，
/// 这样 macOS（官方预编译 SDK 没有 macOS 版本）和测试都能用替身。
///
/// M1 用 matrix-rust-components-swift 的 `ClientBuilder` 实现真正的登录、
/// 同步和密钥备份；现在只有 `PlaceholderMatrixSession`。
public protocol MatrixSession: Sendable {
    /// 上次登录留下的账号，没有就是 nil。
    func restore() async -> SessionInfo?
    func signIn(_ request: SignInRequest) async throws -> SessionInfo
    func signOut() async
    func keyBackupState() async -> KeyBackupState
}

/// 占位实现：不连网络，检查一下输入就当作登录成功，只存在内存里（重开 App 要重新登录）。
/// 只为了让界面骨架能走通，M1 换成真实实现。
public actor PlaceholderMatrixSession: MatrixSession {
    private var current: SessionInfo?

    public init(signedIn: SessionInfo? = nil) {
        current = signedIn
    }

    public func restore() async -> SessionInfo? {
        current
    }

    public func signIn(_ request: SignInRequest) async throws -> SessionInfo {
        guard
            !request.password.isEmpty,
            let localpart = MatrixUserID.localpart(fromInput: request.localpart),
            let host = request.homeserver.host(percentEncoded: false),
            !host.isEmpty
        else {
            throw MatrixSessionError.invalidRequest
        }
        let info = SessionInfo(
            userID: MatrixUserID(localpart: localpart, server: host),
            homeserver: request.homeserver
        )
        current = info
        return info
    }

    public func signOut() async {
        current = nil
    }

    public func keyBackupState() async -> KeyBackupState {
        .unknown
    }
}
