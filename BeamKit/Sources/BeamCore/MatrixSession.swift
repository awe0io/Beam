import Foundation

/// 登录时填的：服务器（发现后的客户端地址）、用户名、密码。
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

/// 注册时填的：比登录多一个邀请码（服务器的注册令牌）。
public struct RegisterRequest: Sendable, Equatable {
    public var homeserver: URL
    public var localpart: String
    public var password: String
    public var registrationToken: String

    public init(homeserver: URL, localpart: String, password: String, registrationToken: String) {
        self.homeserver = homeserver
        self.localpart = localpart
        self.password = password
        self.registrationToken = registrationToken
    }
}

/// 登录之后的账号信息（界面用，不含令牌）。
public struct SessionInfo: Sendable, Equatable {
    public var userID: MatrixUserID
    public var homeserver: URL
    public var deviceID: String?

    public init(userID: MatrixUserID, homeserver: URL, deviceID: String? = nil) {
        self.userID = userID
        self.homeserver = homeserver
        self.deviceID = deviceID
    }

    /// 从服务器发的凭据得出。用户 ID 格式不合本地规则时（别的服务器的老账号）按第一个冒号拆。
    public init(_ credentials: MatrixCredentials) {
        let userID = MatrixUserID(credentials.userID) ?? {
            var text = credentials.userID
            if text.hasPrefix("@") { text.removeFirst() }
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            return MatrixUserID(localpart: parts.first ?? text, server: parts.count > 1 ? parts[1] : (credentials.homeserver.host() ?? ""))
        }()
        self.init(userID: userID, homeserver: credentials.homeserver, deviceID: credentials.deviceID)
    }
}

/// 聊天记录（密钥）有没有备份到服务器。“我”页顶部状态卡片显示它。
public enum KeyBackupState: Sendable, Equatable {
    /// 已备份。
    case enabled
    /// 没开备份，换设备会看不到以前的消息。
    case disabled
    /// 还不知道（没连上服务器，或还没接入）。
    case unknown
}

/// 启动后在后台核对一次令牌的结果。
public enum SessionValidation: Sendable, Equatable {
    /// 服务器认这个令牌。
    case valid
    /// 服务器明确说令牌失效（401 / M_UNKNOWN_TOKEN），本机凭据已清掉，要重新登录。
    case invalid
    /// 没核对成（断网、服务器出错）。保持登录，下次再验。
    case unreachable
    /// 本来就没登录。
    case signedOut
}

public enum MatrixSessionError: Error, Sendable, Equatable {
    case invalidRequest
}

/// App 和 Matrix 之间的接口。界面只认这个协议，不直接碰 Matrix SDK，
/// 这样 macOS（官方预编译 SDK 没有 macOS 版本）和测试都能用替身。
///
/// 实现是 `RESTMatrixSession`（只管账号：登录、注册、核对令牌、退出）。聊天在 `ChatService`：
/// iOS 上拿这里的 `credentials()` 交给 matrix-rust-sdk 恢复登录、同步。
public protocol MatrixSession: Sendable {
    /// 本机存着的账号（上次登录留下的令牌），不联网。启动时有它就直接进主界面。
    var restoredSession: SessionInfo? { get }
    /// 用户填的服务器 → 客户端地址（`.well-known` 发现 + 确认是 Matrix 服务器）。
    func discoverHomeserver(_ input: String) async throws -> URL
    /// 注册前查用户名有没有被占。
    func checkUsernameAvailable(_ localpart: String, on homeserver: URL) async throws
    func signIn(_ request: SignInRequest) async throws -> SessionInfo
    func register(_ request: RegisterRequest) async throws -> SessionInfo
    /// 拿存着的令牌问服务器还认不认（whoami）。失效就清掉本机凭据。
    func validate() async -> SessionValidation
    /// 让服务器作废令牌，再清本机凭据。服务器连不上也照样清本机。
    func signOut() async
    func keyBackupState() async -> KeyBackupState
    /// 现在登录的凭据（含令牌），交给 Matrix SDK 恢复登录、开始同步。没登录或演示账号是 nil。
    func credentials() async -> MatrixCredentials?
}

/// 直接调 Matrix 客户端-服务器接口的实现：发现、登录、注册、whoami、退出；凭据存在 `CredentialStore`
/// （App 里是钥匙串）。iOS 和 macOS 都能用。
public actor RESTMatrixSession: MatrixSession {
    public nonisolated let restoredSession: SessionInfo?

    private let client: MatrixAccountClient
    private let store: any CredentialStore
    private let deviceName: String
    private var current: MatrixCredentials?

    /// - Parameter deviceName: 新登录的设备在“已登录的设备”里显示的名字，比如“Beam iPhone”。
    public init(store: any CredentialStore, deviceName: String, client: MatrixAccountClient = MatrixAccountClient()) {
        self.client = client
        self.store = store
        self.deviceName = deviceName
        // 钥匙串读不出来（比如格式变了）当作没登录，重新登录会覆盖它。
        let saved = try? store.load()
        current = saved
        restoredSession = saved.map(SessionInfo.init)
    }

    /// 现在的凭据，交给 matrix-rust-sdk 的 `restoreSession`。
    public func credentials() -> MatrixCredentials? {
        current
    }

    public func discoverHomeserver(_ input: String) async throws -> URL {
        try await client.discoverHomeserver(input)
    }

    public func checkUsernameAvailable(_ localpart: String, on homeserver: URL) async throws {
        try await client.checkUsernameAvailable(homeserver: homeserver, localpart: localpart)
    }

    public func signIn(_ request: SignInRequest) async throws -> SessionInfo {
        let credentials = try await client.login(
            homeserver: request.homeserver, localpart: request.localpart, password: request.password, deviceName: deviceName)
        return adopt(credentials)
    }

    public func register(_ request: RegisterRequest) async throws -> SessionInfo {
        let credentials = try await client.register(
            homeserver: request.homeserver, localpart: request.localpart, password: request.password,
            registrationToken: request.registrationToken, deviceName: deviceName)
        return adopt(credentials)
    }

    public func validate() async -> SessionValidation {
        guard let checking = current else { return .signedOut }
        do {
            try await client.whoami(checking)
            return .valid
        } catch MatrixAccountError.invalidToken {
            // 核对期间换了账号（退出再登录），就不动新的那份。
            if current == checking { forget() }
            return .invalid
        } catch {
            return .unreachable
        }
    }

    public func signOut() async {
        guard let credentials = current else { return }
        forget()
        try? await client.logout(credentials)
    }

    public func keyBackupState() async -> KeyBackupState {
        .unknown
    }

    private func adopt(_ credentials: MatrixCredentials) -> SessionInfo {
        current = credentials
        // 存不进钥匙串也让这次登录成功，只是下次打开要重新登录。
        try? store.save(credentials)
        return SessionInfo(credentials)
    }

    private func forget() {
        current = nil
        try? store.clear()
    }
}

/// 占位实现：不连网络，检查一下输入就当作登录成功，只存在内存里。
/// 只给 UI 测试（截图时直接以演示账号进主界面）用。
public actor PlaceholderMatrixSession: MatrixSession {
    public nonisolated let restoredSession: SessionInfo?
    private var current: SessionInfo?

    public init(signedIn: SessionInfo? = nil) {
        restoredSession = signedIn
        current = signedIn
    }

    public func discoverHomeserver(_ input: String) async throws -> URL {
        guard let url = HomeserverAddress.normalize(input) else { throw MatrixSessionError.invalidRequest }
        return url
    }

    public func checkUsernameAvailable(_ localpart: String, on homeserver: URL) async throws {}

    public func signIn(_ request: SignInRequest) async throws -> SessionInfo {
        try accept(homeserver: request.homeserver, localpart: request.localpart, password: request.password)
    }

    public func register(_ request: RegisterRequest) async throws -> SessionInfo {
        try accept(homeserver: request.homeserver, localpart: request.localpart, password: request.password)
    }

    public func validate() async -> SessionValidation {
        current == nil ? .signedOut : .valid
    }

    public func signOut() async {
        current = nil
    }

    public func keyBackupState() async -> KeyBackupState {
        .unknown
    }

    public func credentials() async -> MatrixCredentials? {
        nil
    }

    public func currentSession() -> SessionInfo? {
        current
    }

    private func accept(homeserver: URL, localpart: String, password: String) throws -> SessionInfo {
        guard
            !password.isEmpty,
            let localpart = MatrixUserID.localpart(fromInput: localpart),
            let host = homeserver.host(percentEncoded: false),
            !host.isEmpty
        else {
            throw MatrixSessionError.invalidRequest
        }
        let info = SessionInfo(userID: MatrixUserID(localpart: localpart, server: host), homeserver: homeserver)
        current = info
        return info
    }
}
