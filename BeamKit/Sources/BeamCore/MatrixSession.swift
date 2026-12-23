import Foundation

/// 登录时填的：服务器（发现后的客户端地址）、邮箱（服务器支持时）或用户名、密码。
public struct SignInRequest: Sendable, Equatable {
    public enum Account: Sendable, Equatable {
        case email(String), username(String)
    }

    public var homeserver: URL
    public var account: Account
    public var password: String

    public init(homeserver: URL, account: Account, password: String) {
        self.homeserver = homeserver
        self.account = account
        self.password = password
    }

    public init(homeserver: URL, localpart: String, password: String) {
        self.init(homeserver: homeserver, account: .username(localpart), password: password)
    }
}

/// 注册时填的：比登录多一个邀请码（服务器的注册令牌）；先不带，服务器要了再填。
public struct RegisterRequest: Sendable, Equatable {
    public var homeserver: URL
    public var localpart: String
    public var password: String
    public var registrationToken: String?
    /// 核对过验证码的邮箱（服务器要的话）。
    public var email: EmailProof?
    /// 上次停在半路时服务器给的会话（`RegistrationPaused.session`）。
    public var session: String?

    public init(
        homeserver: URL, localpart: String, password: String, registrationToken: String?,
        email: EmailProof? = nil, session: String? = nil
    ) {
        self.homeserver = homeserver
        self.localpart = localpart
        self.password = password
        self.registrationToken = registrationToken
        self.email = email
        self.session = session
    }
}

/// 登录之后的账号信息（界面用，不含令牌）。
public struct SessionInfo: Sendable, Equatable {
    public var userID: MatrixUserID
    public var homeserver: URL
    public var deviceID: String?
    /// 扫码登录（OAuth）的会话：失效了要重新扫码，不能输密码接着用。
    public var usesOAuth: Bool

    public init(userID: MatrixUserID, homeserver: URL, deviceID: String? = nil, usesOAuth: Bool = false) {
        self.userID = userID
        self.homeserver = homeserver
        self.deviceID = deviceID
        self.usesOAuth = usesOAuth
    }

    /// 从服务器发的凭据得出。用户 ID 格式不合本地规则时（别的服务器的老账号）按第一个冒号拆。
    public init(_ credentials: MatrixCredentials) {
        let userID = MatrixUserID(credentials.userID) ?? {
            var text = credentials.userID
            if text.hasPrefix("@") { text.removeFirst() }
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            return MatrixUserID(localpart: parts.first ?? text, server: parts.count > 1 ? parts[1] : (credentials.homeserver.host() ?? ""))
        }()
        self.init(userID: userID, homeserver: credentials.homeserver, deviceID: credentials.deviceID, usesOAuth: credentials.usesOAuth)
    }
}

/// 启动后在后台核对一次令牌的结果。
public enum SessionValidation: Sendable, Equatable {
    /// 服务器认这个令牌。
    case valid
    /// 服务器明确说令牌失效（401 / M_UNKNOWN_TOKEN），本机凭据已清掉，要重新登录。
    case invalid
    /// 没核对成（断网、服务器出错）。保持登录，下次再验。
    case unreachable
    /// 软退出：令牌作废了，但本机数据留着，重新输入密码（`reauthenticate`）后接着用。
    case softLoggedOut
    /// 本来就没登录。
    case signedOut
    /// 账号被服务器管理员锁定了（M_USER_LOCKED）。令牌和本机数据都留着，解锁后接着用。
    case locked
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
    /// 启动时没能恢复登录的原因。nil：没问题（有账号就恢复了，没有就是真没登录过）。
    var restoreProblem: RestoreProblem? { get }
    /// 钥匙串上次读不出来：再读一次，读到了就接着用；读得出来但里面没有是 nil（去正常登录）。
    /// 还是读不出来抛 `RestoreProblem.keychainUnreadable`；
    /// 读出来的是没存上新令牌之前的旧凭据时清掉、抛 `RestoreProblem.tokensNotSaved`，要重新登录。
    func retryRestore() async throws -> SessionInfo?
    /// 不要读不出来的那份了，清掉，接着走正常登录（本机那个账号的聊天数据就打不开了）。
    /// 返回真的放弃了：已经登录着（另一个窗口刚恢复成功）时什么都不做，返回 false。
    @discardableResult
    func discardUnreadableCredentials() async -> Bool
    /// 用户填的服务器 → 客户端地址（`.well-known` 发现 + 确认是 Matrix 服务器）。
    func discoverHomeserver(_ input: String) async throws -> URL
    /// 注册前查用户名有没有被占。
    func checkUsernameAvailable(_ localpart: String, on homeserver: URL) async throws
    func signIn(_ request: SignInRequest) async throws -> SessionInfo
    /// 还差邮箱或邀请码时抛 `RegistrationPaused`。
    func register(_ request: RegisterRequest) async throws -> SessionInfo

    // 邮箱（EmailAccount.swift）。
    /// 服务器会不会发验证码、能不能用邮箱登录。问不到抛错，不当成不会。
    func emailSupport(on homeserver: URL) async throws -> EmailSupport
    /// 注册要不要邮箱、邀请码。只能问会发验证码的服务器。
    func registrationPolicy(on homeserver: URL) async throws -> RegistrationPolicy
    /// 往邮箱发验证码，返回 sid。
    func sendEmailCode(
        to email: String, for purpose: EmailCodePurpose, clientSecret: String, attempt: Int, on homeserver: URL) async throws -> String
    /// 核对邮箱验证码。
    func verifyEmailCode(_ code: String, proof: EmailProof, on homeserver: URL) async throws
    /// 没登录时用邮箱重置登录密码。
    func resetPassword(_ new: String, proof: EmailProof, signOutOtherDevices: Bool, on homeserver: URL) async throws
    /// 现在登录的账号绑的邮箱，没绑是 nil。
    func boundEmail() async throws -> String?
    /// 换邮箱（要登录密码），返回换好的。
    func changeEmail(password: String, proof: EmailProof) async throws -> String

    // 账户 ID（Username.swift）。服务器有没有这套看 `EmailSupport.usernames`。
    func ownUsername() async throws -> OwnUsername
    /// 改账户 ID，一年一次。`onlyChecking` 只问行不行。
    func changeUsername(to name: String, onlyChecking: Bool) async throws -> OwnUsername
    /// 这个账户 ID 现在是谁的，没有抛 `userNotFound`。
    func findUser(username: String) async throws -> MatrixUserID
    /// 这些账号的账户 ID（一次最多 50 个），没改过的不在结果里，值是 nil 的显示完整 ID。
    func usernames(of userIDs: [String]) async throws -> [String: String?]

    /// 拿存着的令牌问服务器还认不认（whoami）。失效就清掉本机凭据。
    func validate() async -> SessionValidation
    /// 软退出后重新输入密码：用同一个设备 ID 登录，换新令牌，数据库密钥沿用。
    func reauthenticate(password: String) async throws -> SessionInfo
    /// 先让服务器作废令牌（删掉这台设备），再清本机凭据；服务器连不上也照样清本机。
    /// 返回服务器那边成没成：没成的话这台设备还挂在账号上，要提醒用户去别的设备移除。
    @discardableResult
    func signOut() async -> Bool
    /// 现在登录的凭据（含令牌），交给 Matrix SDK 恢复登录、开始同步。没登录或演示账号是 nil。
    func credentials() async -> MatrixCredentials?
    /// 凭据的唯一读写口，交给聊天服务：SDK 刷新令牌后经它写回（见 `CredentialVault`）。演示账号是 nil。
    nonisolated var vault: CredentialVault? { get }
    /// 扫码登录（电脑）成功后采用 SDK 拿到的凭据。数据库密钥和目录在登录前就定好了，原样存。
    /// 存不进钥匙串、或另一个窗口抢先登录了，就作废这次的令牌并抛错。
    func adoptQRLogin(_ credentials: MatrixCredentials) async throws -> SessionInfo
    /// 现在登录的服务器支不支持扫码登录电脑（手机上显不显示入口）。
    func supportsQRLogin() async -> Bool
    /// 这个账号登录着的所有设备（含本机）。
    func devices() async throws -> [AccountDevice]
    /// 改一台设备的显示名（本机或其他已登录设备）。
    func renameDevice(_ deviceID: String, to name: String) async throws
    /// 直接问服务器读通行密钥找回记录（没存过是 nil，连不上抛错）。
    func passkeyRecoveryStore() async throws -> PasskeyRecoveryStore?
    /// 把通行密钥找回记录写回服务器账号数据。
    func savePasskeyRecoveryStore(_ store: PasskeyRecoveryStore) async throws
    /// 直接问服务器读当前 4S 默认密钥 ID（没开恢复密码是 nil）。
    func defaultSecretStorageKeyID() async throws -> String?
    /// 让另一台设备退出。服务器要确认是本人时抛 `DeviceRemovalError`：要密码就带上 `password` 再调一次。
    func removeDevice(_ deviceID: String, password: String?) async throws
    /// 改密码（要当前密码确认）；`signOutOtherDevices` 让别的设备都退出，这台不受影响。
    func changePassword(current: String, new: String, signOutOtherDevices: Bool) async throws
    /// 注销账号（要密码确认）。服务器注销成功后清掉本机凭据；没成功（密码不对、断网）什么都不动。
    func deactivate(password: String) async throws

    // 苹果登录（AppleAccount.swift）。
    /// 服务器开没开苹果登录；问不到是 nil。
    func supportsApple(server: String, on homeserver: URL) async -> Bool?
    func appleChallenge(server: String, on homeserver: URL) async throws -> AppleChallenge
    /// 核对苹果给的身份令牌，换来后面几个方法要的 `AppleIdentity`。
    func confirmApple(_ challenge: AppleChallenge, identityToken: String, authorizationCode: String?) async throws -> AppleIdentity
    func signInWithApple(_ identity: AppleIdentity) async throws -> SessionInfo
    /// 起用户名建号，再登录。还差邀请码时抛 `RegistrationPaused`。
    func registerWithApple(_ identity: AppleIdentity, username: String, invite: String?) async throws -> SessionInfo
    /// 已有的账号还没关联苹果：用邮箱和登录密码关联上，再登录。
    func signInByLinkingApple(_ identity: AppleIdentity, email: String, password: String) async throws -> SessionInfo
    /// 现在登录的账号关联了苹果没有。
    func hasLinkedApple() async throws -> Bool
    /// 给现在登录的账号关联苹果（要登录密码）。
    func linkApple(_ identity: AppleIdentity, password: String) async throws
    /// 软退出后用苹果接着用，和输密码一样沿用原来的设备。
    func reauthenticate(apple identity: AppleIdentity) async throws -> SessionInfo
    /// 设登录密码，不用原来的密码。
    func setPassword(_ new: String, apple identity: AppleIdentity) async throws
    /// 用苹果确认来注销。返回苹果那边的授权撤销了没有。
    func deactivate(apple identity: AppleIdentity) async throws -> Bool

    // 服务器管理（只有管理员能用）。
    /// 自己是不是服务器管理员；问不到（断网）抛错。
    func isServerAdmin() async throws -> Bool
    func registrationTokens() async throws -> [RegistrationToken]
    func issueRegistrationToken(_ kind: InviteKind) async throws -> RegistrationToken
    func revokeRegistrationToken(_ token: String) async throws
    /// 现在注册要不要邮箱、邀请码。
    func registrationPolicy() async throws -> RegistrationPolicy
    /// 打开或关掉“注册要邀请码”（关掉会收回所有邀请码），返回改完以后服务器实际的样子。
    func setInviteRequired(_ required: Bool) async throws -> RegistrationPolicy
    func adminUserStatus(_ userID: String) async throws -> AdminUserStatus?
    func setUserLocked(_ userID: String, locked: Bool) async throws
    func deactivateUser(_ userID: String) async throws
    func reportedEvent(roomID: String, eventID: String) async throws -> ReportedEvent?
    func resetUserPassword(_ userID: String, newPassword: String, logoutDevices: Bool) async throws
}

/// 启动时恢复登录出的问题。
public enum RestoreProblem: Error, Sendable, Equatable {
    /// 钥匙串暂时读不出来（不等于没有）：不能当没登录，不然重新登录会盖掉里面的数据库密钥。
    case keychainUnreadable
    /// 扫码登录的设备上次换了新令牌、没存进钥匙串：钥匙串里那份已经作废，拿它去刷新服务器会删掉整台设备，
    /// 所以不恢复，要重新登录。
    case tokensNotSaved
}

/// 直接调 Matrix 客户端-服务器接口的实现：发现、登录、注册、whoami、退出；凭据存在 `CredentialStore`
/// （App 里是钥匙串）。iOS 和 macOS 都能用。
public actor RESTMatrixSession: MatrixSession {
    public nonisolated let restoredSession: SessionInfo?
    public nonisolated let restoreProblem: RestoreProblem?

    private let store: any CredentialStore
    private let defaults: UserDefaults
    private let client: MatrixAccountClient
    private let deviceName: String
    private let credentialVault: CredentialVault
    private var reauthenticating: Task<SessionInfo, Error>?
    /// 正在退出（等服务器作废令牌）：这期间重新登录拿到的令牌不采用。
    private var signingOut = false

    public nonisolated var vault: CredentialVault? { credentialVault }
    /// 现在的凭据，总是从 vault 读（SDK 可能在后台刷新了令牌）。
    private var current: MatrixCredentials? { credentialVault.current }

    /// - Parameter deviceName: 新登录的设备在“已登录的设备”里显示的名字，比如“Beam iPhone”。
    public init(
        store: any CredentialStore, deviceName: String, client: MatrixAccountClient = MatrixAccountClient(),
        defaults: UserDefaults = SharedContainer.defaults
    ) {
        self.store = store
        self.defaults = defaults
        self.client = client
        self.deviceName = deviceName
        var saved: MatrixCredentials?
        var problem: RestoreProblem?
        let marker = UnsavedTokensMarker(defaults: defaults)
        if defaults.bool(forKey: Self.pendingClearKey) {
            // 上次退出时钥匙串没删掉：先补删，删不掉就当没登录，绝不拿旧令牌接着用。
            if (try? store.clear()) != nil { defaults.removeObject(forKey: Self.pendingClearKey) }
        } else {
            do {
                saved = try store.load()
            } catch {
                // 读不出来不等于没有：不能当没登录（重新登录会盖掉里面的数据库密钥），让用户重试或明确放弃。
                problem = .keychainUnreadable
            }
            if let stale = saved, stale.usesOAuth, marker.matchesDevice(stale) {
                // 新令牌没存上就被关掉了：钥匙串里的 refresh token 已经用过，再用服务器会删掉设备。
                // 它的库目录（扫码登录是随机名字）记下来等着删，重新扫码会建新目录，旧的就没人管了（#69）。
                AbandonedStores.record(stale.storeFolder, defaults: defaults)
                saved = nil
                problem = .tokensNotSaved
                if (try? store.clear()) == nil { defaults.set(true, forKey: Self.pendingClearKey) }
                marker.clear()
            }
        }
        // 正在用的库不能当成待删的（上次退出记了待删、钥匙串却没清掉，这次又读到了同一份凭据）。
        if let saved { AbandonedStores.removed(saved.localStoreFolder, defaults: defaults) }
        credentialVault = CredentialVault(store: store, current: saved, defaults: defaults)
        restoredSession = saved.map(SessionInfo.init)
        restoreProblem = problem
    }

    public func retryRestore() async throws -> SessionInfo? {
        guard current == nil else { return nil }
        let loaded: MatrixCredentials?
        do {
            loaded = try store.load()
        } catch {
            throw RestoreProblem.keychainUnreadable
        }
        guard let saved = loaded else { return nil }
        // 和启动时一样：没存上新令牌之前的旧凭据不能用（refresh token 已经用过）。
        let marker = UnsavedTokensMarker(defaults: defaults)
        if saved.usesOAuth, marker.matchesDevice(saved) {
            AbandonedStores.record(saved.storeFolder, defaults: defaults)
            if (try? store.clear()) == nil { defaults.set(true, forKey: Self.pendingClearKey) }
            marker.clear()
            throw RestoreProblem.tokensNotSaved
        }
        AbandonedStores.removed(saved.localStoreFolder, defaults: defaults)
        credentialVault.restore(saved)
        return SessionInfo(saved)
    }

    @discardableResult
    public func discardUnreadableCredentials() async -> Bool {
        guard current == nil else { return false }
        if (try? store.clear()) == nil { defaults.set(true, forKey: Self.pendingClearKey) }
        return true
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
        let credentials = switch request.account {
        case .email(let email):
            try await client.login(homeserver: request.homeserver, email: email, password: request.password, deviceName: deviceName)
        case .username(let name):
            try await client.login(homeserver: request.homeserver, localpart: name, password: request.password, deviceName: deviceName)
        }
        return try await adopt(credentials)
    }

    public func register(_ request: RegisterRequest) async throws -> SessionInfo {
        let credentials = try await client.register(
            homeserver: request.homeserver, localpart: request.localpart, password: request.password,
            registrationToken: request.registrationToken, email: request.email, session: request.session, deviceName: deviceName)
        return try await adopt(credentials)
    }

    public func emailSupport(on homeserver: URL) async throws -> EmailSupport {
        try await client.emailSupport(homeserver: homeserver)
    }

    public func registrationPolicy(on homeserver: URL) async throws -> RegistrationPolicy {
        try await client.registrationPolicy(homeserver: homeserver)
    }

    public func sendEmailCode(
        to email: String, for purpose: EmailCodePurpose, clientSecret: String, attempt: Int, on homeserver: URL
    ) async throws -> String {
        try await client.sendEmailCode(homeserver: homeserver, email: email, for: purpose, clientSecret: clientSecret, attempt: attempt)
    }

    public func resetPassword(_ new: String, proof: EmailProof, signOutOtherDevices: Bool, on homeserver: URL) async throws {
        try await client.resetPassword(homeserver: homeserver, proof: proof, new: new, signOutOtherDevices: signOutOtherDevices)
    }

    public func boundEmail() async throws -> String? {
        try await authorized { try await self.client.boundEmail($0) }
    }

    public func changeEmail(password: String, proof: EmailProof) async throws -> String {
        try await authorized { try await self.client.changeEmail(password: password, proof: proof, credentials: $0) }
    }

    public func ownUsername() async throws -> OwnUsername {
        try await authorized { try await self.client.ownUsername($0) }
    }

    public func changeUsername(to name: String, onlyChecking: Bool) async throws -> OwnUsername {
        try await authorized { try await self.client.changeUsername(to: name, onlyChecking: onlyChecking, credentials: $0) }
    }

    public func findUser(username: String) async throws -> MatrixUserID {
        try await authorized { try await self.client.findUser(username: username, credentials: $0) }
    }

    public func usernames(of userIDs: [String]) async throws -> [String: String?] {
        try await authorized { try await self.client.usernames(of: userIDs, credentials: $0) }
    }

    public func verifyEmailCode(_ code: String, proof: EmailProof, on homeserver: URL) async throws {
        try await client.verifyEmailCode(homeserver: homeserver, proof: proof, code: code)
    }

    public func validate() async -> SessionValidation {
        guard let checking = current else { return .signedOut }
        // 扫码登录的会话：访问令牌 7 天就过期，SDK 会自己用 refresh token 换新的；这里拿着可能过期的令牌去问，
        // 会被误判成失效。交给 SDK，它换不来新令牌时会回调 didReceiveAuthError。
        if checking.usesOAuth { return .valid }
        do {
            try await client.whoami(checking)
            return .valid
        } catch MatrixAccountError.invalidToken {
            // 核对期间凭据换了（退出再登录、重新输入密码换了令牌）：这个结果说的是旧令牌，不算数。
            guard current == checking else { return current == nil ? .signedOut : .valid }
            // 上次重新输密码换来的新令牌没存进钥匙串（现在手上是作废的旧令牌）：设备和本机的库都还在，
            // 再输一次密码就能接着用，不能当彻底失效把库删了（#69）。
            if UnsavedTokensMarker(defaults: defaults).matchesDevice(checking) { return .softLoggedOut }
            forget()
            return .invalid
        } catch MatrixAccountError.softLoggedOut {
            guard current == checking else { return current == nil ? .signedOut : .valid }
            return .softLoggedOut
        } catch MatrixAccountError.accountLocked {
            // 原来落到下面当成“连不上”，界面一直说连不上服务器（#118）。
            guard current == checking else { return current == nil ? .signedOut : .valid }
            return .locked
        } catch {
            return .unreachable
        }
    }

    /// 多个窗口同时提交时只发一次登录：同一个设备 ID 登录两次，后回来的那次作废令牌会把设备删掉，
    /// 前一次的重新登录也就白做了。后来的直接等前一次的结果。
    public func reauthenticate(password: String) async throws -> SessionInfo {
        try await reauthenticate { client, old, user, deviceName in
            try await client.login(
                homeserver: old.homeserver, localpart: user.localpart, password: password, deviceName: deviceName, deviceID: old.deviceID)
        }
    }

    public func reauthenticate(apple identity: AppleIdentity) async throws -> SessionInfo {
        try requireCurrentAccount(identity)
        return try await reauthenticate { client, old, _, deviceName in
            try await client.loginWithApple(identity, deviceName: deviceName, deviceID: old.deviceID)
        }
    }

    private typealias Relogin = @Sendable (MatrixAccountClient, MatrixCredentials, MatrixUserID, String) async throws -> MatrixCredentials

    private func reauthenticate(_ login: @escaping Relogin) async throws -> SessionInfo {
        if let pending = reauthenticating { return try await pending.value }
        let task = Task { try await self.performReauthenticate(login) }
        reauthenticating = task
        defer { reauthenticating = nil }
        return try await task.value
    }

    private func performReauthenticate(_ login: Relogin) async throws -> SessionInfo {
        // 扫码登录的会话不能用密码换令牌（那会变成另一种会话），只能重新扫码。
        guard let old = current, !old.usesOAuth, let user = MatrixUserID(old.userID) else { throw MatrixAccountError.invalidToken }
        let fresh = try await login(client, old, user, deviceName)
        // 服务器换了设备：原来那台已经被删，本机的钥匙对不上新设备，不能拿旧库接着用。
        guard fresh.deviceID == old.deviceID, fresh.userID == old.userID else {
            try? await client.logout(fresh)
            throw MatrixAccountError.deviceReplaced
        }
        // 等的时候已经退出了（或正在退出）：作废新令牌，不复活账号。
        guard current == old, !signingOut else {
            try? await client.logout(fresh)
            throw MatrixAccountError.invalidToken
        }
        var renewed = fresh
        renewed.storeKey = old.storeKey
        // 存不进钥匙串也不能作废新令牌：设备 ID 是原来那台，作废就等于把设备连同钥匙一起删了。
        // 这次先在内存里用新令牌，下次打开读到的还是旧令牌，最多再输一次密码。
        credentialVault.renew(renewed)
        return SessionInfo(renewed)
    }

    /// 扫码登录（OAuth）的会话用 OAuth 的吊销接口（RFC 7009）：访问令牌过期了 `/logout` 会回 401，
    /// 服务器上的设备删不掉；吊销接口收到过期的令牌也照样吊销。
    @discardableResult
    public func signOut() async -> Bool {
        guard let credentials = current else { return true }
        // 先吊销再清：清完就没有令牌了，吊销失败也没法再试。中途被杀掉，下次打开还是登录着，可以再退一次。
        // 等服务器期间另一个窗口正在重新输密码：`signingOut` 让它作废拿到的新令牌，不在退出时存进来。
        signingOut = true
        defer { signingOut = false }
        let removed: Bool
        if credentials.usesOAuth {
            removed = await client.revoke(credentials)
        } else {
            removed = (try? await client.logout(credentials)) ?? false
        }
        forget()
        return removed
    }

    /// 采用新登录的凭据：配上新的数据库密钥，先存进钥匙串再生效。
    /// - 已经登录着别的（另一个窗口抢先登录了）：不动现在的，把新令牌作废。
    /// - 存不进钥匙串：不让登录成功（否则下次打开会掉回旧状态），也把新令牌作废。
    private func adopt(_ fresh: MatrixCredentials) async throws -> SessionInfo {
        var credentials = fresh
        credentials.storeKey = MatrixCredentials.makeStoreKey()
        guard current == nil else {
            try? await client.logout(fresh)
            throw MatrixAccountError.alreadySignedIn
        }
        do {
            try credentialVault.replace(with: credentials)
        } catch {
            try? await client.logout(fresh)
            throw MatrixAccountError.keychainFailed
        }
        defaults.removeObject(forKey: Self.pendingClearKey)
        // 新登录用的库目录不能在待删名单里（保险：设备 ID、扫码登录的目录名都是新的，正常不会撞上）。
        AbandonedStores.removed(credentials.localStoreFolder, defaults: defaults)
        return SessionInfo(credentials)
    }

    public func adoptQRLogin(_ credentials: MatrixCredentials) async throws -> SessionInfo {
        guard credentials.storeKey != nil, credentials.storeFolder != nil else { throw MatrixSessionError.invalidRequest }
        guard current == nil else {
            await client.revoke(credentials)
            throw MatrixAccountError.alreadySignedIn
        }
        do {
            try credentialVault.replace(with: credentials)
        } catch {
            await client.revoke(credentials)
            throw MatrixAccountError.keychainFailed
        }
        defaults.removeObject(forKey: Self.pendingClearKey)
        // 新登录用的库目录不能在待删名单里（保险：设备 ID、扫码登录的目录名都是新的，正常不会撞上）。
        AbandonedStores.removed(credentials.localStoreFolder, defaults: defaults)
        return SessionInfo(credentials)
    }

    public func supportsQRLogin() async -> Bool {
        guard let homeserver = current?.homeserver else { return false }
        return await client.supportsQRLogin(homeserver: homeserver)
    }

    public func devices() async throws -> [AccountDevice] {
        try await authorized { try await self.client.devices($0) }
    }

    public func renameDevice(_ deviceID: String, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MatrixSessionError.invalidRequest }
        try await authorized { try await self.client.renameDevice(deviceID, to: trimmed, credentials: $0) }
    }

    public func passkeyRecoveryStore() async throws -> PasskeyRecoveryStore? {
        try await authorized { try await self.client.passkeyRecoveryStore($0) }
    }

    public func savePasskeyRecoveryStore(_ store: PasskeyRecoveryStore) async throws {
        try await authorized { try await self.client.savePasskeyRecoveryStore(store, credentials: $0) }
    }

    public func defaultSecretStorageKeyID() async throws -> String? {
        try await authorized { try await self.client.defaultSecretStorageKeyID($0) }
    }

    public func removeDevice(_ deviceID: String, password: String?) async throws {
        // 本机不从这里退出（那要清本机数据，走 signOut）。
        guard deviceID != current?.deviceID else { throw MatrixSessionError.invalidRequest }
        try await authorized { try await self.client.deleteDevice(deviceID, credentials: $0, password: password) }
    }

    public func changePassword(current: String, new: String, signOutOtherDevices: Bool) async throws {
        try await authorized {
            try await self.client.changePassword(
                current: current, new: new, signOutOtherDevices: signOutOtherDevices, credentials: $0)
        }
    }

    public func deactivate(password: String) async throws {
        // 等服务器期间别的窗口重新输密码拿到的新令牌也作废（和退出一样）。
        signingOut = true
        defer { signingOut = false }
        try await authorized { credentials in
            // 先删 erase 管不到的密钥备份（之前先核对密码、确认不是唯一的管理员），再注销。
            // 注销以后令牌就作废了，没法反过来先注销再删。
            try await self.client.prepareDeactivation(password: password, credentials: credentials)
            do {
                try await self.client.deactivate(password: password, credentials: credentials)
            } catch MatrixAccountError.cannotConnect {
                // 备份已经删了：网络抖一下就再试一次，尽量别停在“删了一半”。
                try? await Task.sleep(for: .seconds(1))
                do {
                    try await self.client.deactivate(password: password, credentials: credentials)
                } catch MatrixAccountError.invalidToken, MatrixAccountError.accountDeactivated {
                    // 上一次其实注销成了、只是回复丢了：令牌跟着作废了（刚才核对密码时还能用，中间只做了注销）。
                    // 当成注销成功（第二轮审查：以前一律说“账号还在”）。
                } catch MatrixAccountError.wrongCredentials {
                    // 账号注销后有的版本对密码确认回 M_FORBIDDEN，和“密码不对”分不开（#183）。密码刚才核对过是对的，
                    // 所以单独问一次这个令牌还认不认：不认了就是上一次注销成了。
                    try await self.confirmDeactivated(credentials)
                } catch MatrixAccountError.cannotConnect {
                    // 两次都没收到回复：不知道服务器做没做，不能说“账号还在”。
                    throw MatrixAccountError.deactivationUncertain
                } catch {
                    throw MatrixAccountError.deactivationIncomplete
                }
            } catch {
                // 原来照原错误报，界面说“什么都没动”，其实备份已经没了（#118）。
                throw MatrixAccountError.deactivationIncomplete
            }
        }
        // 服务器那边账号已经停用、令牌全部作废：本机凭据清掉。
        forget()
    }

    // MARK: 苹果登录

    public func supportsApple(server: String, on homeserver: URL) async -> Bool? {
        await client.supportsApple(homeserver: homeserver, server: server)
    }

    public func appleChallenge(server: String, on homeserver: URL) async throws -> AppleChallenge {
        try await client.appleChallenge(homeserver: homeserver, server: server)
    }

    public func confirmApple(_ challenge: AppleChallenge, identityToken: String, authorizationCode: String?) async throws -> AppleIdentity {
        try await client.confirmApple(challenge, identityToken: identityToken, authorizationCode: authorizationCode)
    }

    public func signInWithApple(_ identity: AppleIdentity) async throws -> SessionInfo {
        try await adopt(try await client.loginWithApple(identity, deviceName: deviceName))
    }

    public func registerWithApple(_ identity: AppleIdentity, username: String, invite: String?) async throws -> SessionInfo {
        _ = try await client.registerWithApple(identity, username: username, invite: invite)
        return try await signInWithApple(identity)
    }

    public func signInByLinkingApple(_ identity: AppleIdentity, email: String, password: String) async throws -> SessionInfo {
        try await client.linkApple(identity, email: email, password: password)
        return try await signInWithApple(identity)
    }

    public func hasLinkedApple() async throws -> Bool {
        try await authorized { try await self.client.hasLinkedApple($0) }
    }

    public func linkApple(_ identity: AppleIdentity, password: String) async throws {
        guard let current, current.homeserver == identity.homeserver, let user = MatrixUserID(current.userID) else {
            throw MatrixAccountError.invalidToken
        }
        if let linked = identity.userID {
            guard linked == current.userID else { throw MatrixAccountError.appleLinkedElsewhere }
            return
        }
        try await client.linkApple(identity, localpart: user.localpart, password: password)
    }

    public func setPassword(_ new: String, apple identity: AppleIdentity) async throws {
        try requireCurrentAccount(identity)
        try await client.setPassword(new, apple: identity)
    }

    public func deactivate(apple identity: AppleIdentity) async throws -> Bool {
        try requireCurrentAccount(identity)
        signingOut = true
        defer { signingOut = false }
        let revoked = try await authorized { credentials in
            // 和用密码注销一样：先确认不是唯一的管理员、删掉密钥备份，再注销。
            try await self.client.prepareDeactivation(credentials: credentials)
            do {
                return try await self.client.deactivate(apple: identity)
            } catch {
                // 回应丢了、服务器半路出错：账号到底还在不在，问一次令牌还认不认。
                try await self.confirmDeactivated(credentials)
                return false
            }
        }
        forget()
        return revoked
    }

    /// 用苹果确认的必须是现在登录的这个账号，不然会改到、注销掉另一个账号。
    private func requireCurrentAccount(_ identity: AppleIdentity) throws {
        guard let current else { throw MatrixAccountError.invalidToken }
        guard let userID = identity.userID else { throw MatrixAccountError.appleUnlinked }
        guard userID == current.userID, identity.homeserver == current.homeserver else { throw MatrixAccountError.appleOtherAccount }
    }

    /// 注销到底成了没有：令牌被服务器作废了就是成了（注销会作废所有令牌，刚才它还能用），正常返回。
    /// 令牌还能用是没成；问不到（断网、服务器出错）不知道。
    private func confirmDeactivated(_ credentials: MatrixCredentials) async throws {
        do {
            try await client.whoami(credentials)
        } catch MatrixAccountError.invalidToken, MatrixAccountError.accountDeactivated {
            return
        } catch MatrixAccountError.accountLocked, MatrixAccountError.softLoggedOut {
            throw MatrixAccountError.deactivationIncomplete
        } catch {
            throw MatrixAccountError.deactivationUncertain
        }
        throw MatrixAccountError.deactivationIncomplete
    }

    public func isServerAdmin() async throws -> Bool {
        try await authorized { try await self.client.isServerAdmin($0) }
    }

    public func registrationTokens() async throws -> [RegistrationToken] {
        try await authorized { try await self.client.registrationTokens($0) }
    }

    public func issueRegistrationToken(_ kind: InviteKind) async throws -> RegistrationToken {
        try await authorized {
            try await self.client.issueRegistrationToken(
                usesAllowed: kind.usesAllowed, validFor: TimeInterval(kind.validDays * 86400), credentials: $0)
        }
    }

    public func revokeRegistrationToken(_ token: String) async throws {
        try await authorized { try await self.client.revokeRegistrationToken(token, credentials: $0) }
    }

    public func registrationPolicy() async throws -> RegistrationPolicy {
        try await authorized { try await self.client.registrationPolicy(homeserver: $0.homeserver) }
    }

    public func setInviteRequired(_ required: Bool) async throws -> RegistrationPolicy {
        try await authorized { try await self.client.setInviteRequired(required, credentials: $0) }
    }

    public func adminUserStatus(_ userID: String) async throws -> AdminUserStatus? {
        try await authorized { try await self.client.adminUserStatus(userID, credentials: $0) }
    }

    public func setUserLocked(_ userID: String, locked: Bool) async throws {
        try await authorized { try await self.client.setUserLocked(userID, locked: locked, credentials: $0) }
    }

    public func deactivateUser(_ userID: String) async throws {
        try await authorized { try await self.client.deactivateUser(userID, credentials: $0) }
    }

    public func reportedEvent(roomID: String, eventID: String) async throws -> ReportedEvent? {
        try await authorized { try await self.client.reportedEvent(roomID: roomID, eventID: eventID, credentials: $0) }
    }

    public func resetUserPassword(_ userID: String, newPassword: String, logoutDevices: Bool) async throws {
        try await authorized {
            try await self.client.resetPassword(userID, newPassword: newPassword, logoutDevices: logoutDevices, credentials: $0)
        }
    }

    /// 用最新的令牌调一个带令牌的接口。扫码登录（OAuth）的访问令牌会过期，过期了由 SDK 用 refresh token
    /// 换新的（SDK 自己的请求被拒时才换，同步一直在跑，最多等一轮长轮询）：这里等 vault 里的令牌换掉再试一次，
    /// 不自己去刷新（refresh token 只能用一次，两边一起刷会把设备弄丢，见 `CredentialVault`）。
    private func authorized<T: Sendable>(_ call: @Sendable (MatrixCredentials) async throws -> T) async throws -> T {
        guard let credentials = current else { throw MatrixAccountError.invalidToken }
        do {
            return try await call(credentials)
        } catch let error as MatrixAccountError where credentials.usesOAuth && (error == .invalidToken || error == .softLoggedOut) {
            // 软退出（soft_logout: true）对扫码登录的会话也一样：令牌过期了，等 SDK 换新的。
            let deadline = ContinuousClock.now + Self.tokenRefreshWait
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(500))
                guard let fresh = current, fresh.userID == credentials.userID, fresh.deviceID == credentials.deviceID else {
                    throw MatrixAccountError.invalidToken
                }
                if fresh.accessToken != credentials.accessToken { return try await call(fresh) }
            }
            throw MatrixAccountError.invalidToken
        }
    }

    /// 等 SDK 换新令牌最多多久：比同步的长轮询（30 秒）稍长。
    static let tokenRefreshWait = Duration.seconds(35)

    /// 钥匙串删不掉时记下来，下次启动先补删（见 init）。
    private func forget() {
        // 本机聊天库（数据库、解密过的附件）先记成待删，App 删干净了再销账（`AbandonedStores.removed`）。
        // 删的时候出错、或者凭据清完还没删就被杀掉，下次启动照样补删（Codex 优化审查）。
        AbandonedStores.record(current?.localStoreFolder, defaults: defaults)
        do {
            try credentialVault.clear()
        } catch {
            defaults.set(true, forKey: Self.pendingClearKey)
        }
    }

    private static let pendingClearKey = "credentials.pendingClear"
}

/// 占位实现：不连网络，检查一下输入就当作登录成功，只存在内存里。
/// 只给 UI 测试（截图时直接以演示账号进主界面）用。
public actor PlaceholderMatrixSession: MatrixSession {
    public nonisolated let restoredSession: SessionInfo?
    public nonisolated var restoreProblem: RestoreProblem? { nil }
    public nonisolated var vault: CredentialVault? { nil }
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
        let name = switch request.account {
        case .email(let email): email.split(separator: "@").first.map(String.init) ?? ""
        case .username(let name): name
        }
        return try accept(homeserver: request.homeserver, localpart: name, password: request.password)
    }

    public func register(_ request: RegisterRequest) async throws -> SessionInfo {
        try accept(homeserver: request.homeserver, localpart: request.localpart, password: request.password)
    }

    public func validate() async -> SessionValidation {
        current == nil ? .signedOut : .valid
    }

    public func reauthenticate(password: String) async throws -> SessionInfo {
        guard let current else { throw MatrixAccountError.invalidToken }
        return current
    }

    @discardableResult
    public func signOut() async -> Bool {
        current = nil
        return true
    }

    public func retryRestore() async throws -> SessionInfo? { nil }

    public func discardUnreadableCredentials() async -> Bool { false }

    public func credentials() async -> MatrixCredentials? {
        nil
    }

    public func adoptQRLogin(_ credentials: MatrixCredentials) async throws -> SessionInfo {
        let info = SessionInfo(credentials)
        current = info
        return info
    }

    public func supportsQRLogin() async -> Bool {
        false
    }

    /// 演示账号：只有本机一台。
    public func devices() async throws -> [AccountDevice] {
        guard let current else { throw MatrixAccountError.invalidToken }
        return [AccountDevice(id: current.deviceID ?? "DEMO", name: "Beam iPhone", lastSeen: .now)]
    }

    public func renameDevice(_ deviceID: String, to name: String) async throws {
        guard current != nil else { throw MatrixAccountError.invalidToken }
    }

    public func passkeyRecoveryStore() async throws -> PasskeyRecoveryStore? { nil }
    public func savePasskeyRecoveryStore(_ store: PasskeyRecoveryStore) async throws {}
    public func defaultSecretStorageKeyID() async throws -> String? { nil }

    public func removeDevice(_ deviceID: String, password: String?) async throws {}

    public func changePassword(current: String, new: String, signOutOtherDevices: Bool) async throws {}

    public func deactivate(password: String) async throws {
        current = nil
    }

    public func isServerAdmin() async throws -> Bool { false }
    public func registrationTokens() async throws -> [RegistrationToken] { throw MatrixAccountError.notServerAdmin }
    public func issueRegistrationToken(_ kind: InviteKind) async throws -> RegistrationToken { throw MatrixAccountError.notServerAdmin }
    public func revokeRegistrationToken(_ token: String) async throws { throw MatrixAccountError.notServerAdmin }
    public func registrationPolicy() async throws -> RegistrationPolicy { throw MatrixAccountError.notServerAdmin }
    public func setInviteRequired(_ required: Bool) async throws -> RegistrationPolicy { throw MatrixAccountError.notServerAdmin }
    public func adminUserStatus(_ userID: String) async throws -> AdminUserStatus? { throw MatrixAccountError.notServerAdmin }
    public func setUserLocked(_ userID: String, locked: Bool) async throws { throw MatrixAccountError.notServerAdmin }
    public func deactivateUser(_ userID: String) async throws { throw MatrixAccountError.notServerAdmin }
    public func reportedEvent(roomID: String, eventID: String) async throws -> ReportedEvent? { throw MatrixAccountError.notServerAdmin }
    public func resetUserPassword(_ userID: String, newPassword: String, logoutDevices: Bool) async throws {
        throw MatrixAccountError.notServerAdmin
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

/// 凭据已经作废、再也打不开的本机聊天库目录（扫码登录的随机目录名）。记在钥匙串之外，App 启动时删，
/// 删掉了再划掉；没删成下次再删。只记确认作废的（新令牌没存上、退出登录、用户放弃了读不出来的钥匙串），
/// 钥匙串只是一时读不出来的不算：那种还能恢复。
public enum AbandonedStores {
    static let key = "credentials.abandonedStoreFolders"

    public static func record(_ folder: String?, defaults: UserDefaults = SharedContainer.defaults) {
        guard let folder, isSafe(folder) else { return }
        var folders = pending(defaults: defaults)
        guard !folders.contains(folder) else { return }
        folders.append(folder)
        defaults.set(folders, forKey: key)
    }

    public static func pending(defaults: UserDefaults = SharedContainer.defaults) -> [String] {
        (defaults.stringArray(forKey: key) ?? []).filter(isSafe)
    }

    public static func removed(_ folder: String, defaults: UserDefaults = SharedContainer.defaults) {
        defaults.set(pending(defaults: defaults).filter { $0 != folder }, forKey: key)
    }

    /// 只认单层目录名，不会删到别处去。
    static func isSafe(_ folder: String) -> Bool {
        !folder.isEmpty && folder != "." && folder != ".." && !folder.contains("/")
    }
}
