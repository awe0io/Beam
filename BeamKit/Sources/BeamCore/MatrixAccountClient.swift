import Foundation
import Security

/// 登录成功后服务器发的凭据。存进钥匙串（`CredentialStore`），不含密码。
/// M1 接 matrix-rust-sdk 时，把它交给 SDK 的 `restoreSession`。
public struct MatrixCredentials: Codable, Sendable, Equatable {
    /// 完整的 Matrix ID，`@lin:beam.awe0.com`。
    public var userID: String
    public var deviceID: String
    /// 服务器的客户端地址（发现得到的 base_url）。
    public var homeserver: URL
    public var accessToken: String
    /// 本机聊天数据库（SDK 的 SQLite）的加密密钥，32 字节随机数，和令牌存在同一个钥匙串项里，
    /// 一起存、一起删。旧版本存的凭据没有这一项（nil）：那时建的库没加密，继续按不加密打开，
    /// 下次重新登录才换成加密库，不迁移、不丢东西。
    public var storeKey: Data?
    /// 扫码登录（OAuth）的会话才有：SDK 用它换新的访问令牌。用过一次就作废，
    /// 旧的再拿去用，服务器会把整台设备删掉，所以只能经 `CredentialVault` 更新。
    public var refreshToken: String?
    /// 扫码登录（OAuth）的会话才有：SDK 的 `Session.oauthData`（客户端 ID 和签发方，JSON）。
    public var oauthData: String?
    /// 本机数据库目录名。扫码登录前还不知道用户 ID 和设备 ID，先起一个随机名字，登录后随凭据存下来；
    /// 密码登录的没有（nil），目录按用户 ID + 设备 ID 算。
    public var storeFolder: String?
    /// 扫码登录（OAuth）的会话才有：登录那时服务器元数据里的签发方（issuer）。退出时只把令牌交给和它同源的吊销地址，
    /// 服务器后来把元数据改到别处也骗不走（#180）。旧版本存的没有这一项（nil），按服务器地址本身核对。
    public var oauthIssuer: String?

    public init(
        userID: String, deviceID: String, homeserver: URL, accessToken: String, storeKey: Data? = nil,
        refreshToken: String? = nil, oauthData: String? = nil, storeFolder: String? = nil, oauthIssuer: String? = nil
    ) {
        self.userID = userID
        self.deviceID = deviceID
        self.homeserver = homeserver
        self.accessToken = accessToken
        self.storeKey = storeKey
        self.refreshToken = refreshToken
        self.oauthData = oauthData
        self.storeFolder = storeFolder
        self.oauthIssuer = oauthIssuer
    }

    /// 扫码登录（OAuth）的会话：令牌由 SDK 自己刷新，失效了只能重新扫码，不能用密码登录接着用。
    public var usesOAuth: Bool { oauthData != nil }

    /// 本机聊天库实际用的目录名：扫码登录的用存下来的随机名字，密码登录的按用户 ID + 设备 ID 算。
    public var localStoreFolder: String {
        storeFolder ?? Self.storeFolderName(userID: userID, deviceID: deviceID)
    }

    /// 文件名里只留字母数字，`@lin:beam.awe0.com` + `ABCDEF` → `lin_beam_awe0_com-ABCDEF`。
    public static func storeFolderName(userID: String, deviceID: String) -> String {
        func clean(_ text: String) -> String {
            String(text.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        }
        return "\(clean(userID))-\(clean(deviceID))"
    }

    /// 新的随机数据库密钥。
    public static func makeStoreKey() -> Data {
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        precondition(status == errSecSuccess, "系统随机数不可用") // l10n: 不翻（开发者看的）
        return key
    }
}

/// 账号接口出的错，`message` 是给用户看的一句人话。
public enum MatrixAccountError: Error, Sendable, Equatable {
    /// 连不上服务器（断网、域名不对、超时）。
    case cannotConnect
    /// 地址能连上，但不是 Matrix 服务器。
    case notMatrixServer
    /// 登录时用户名或密码不对（M_FORBIDDEN）。
    case wrongCredentials
    /// 用邮箱登录时的密码不对或者没这个账号（服务器不分）。
    case wrongEmailOrPassword
    /// 重置密码：这个邮箱没绑过账号。
    case emailNotRegistered
    case accountDeactivated
    case usernameTaken
    case invalidUsername
    /// 用户名在保留的范围里（M_EXCLUSIVE）。
    case usernameReserved
    /// 账户 ID 一年只能改一次，还没到时间。
    case usernameChangedRecently
    /// 二维码是 Beam 服务器上的账户 ID，自己的账号在别的服务器：查不了是谁。
    case userOnBeamServer
    case weakPassword
    /// 注册令牌（邀请码）不对。
    case invalidRegistrationToken
    /// 邮箱格式不对，或者服务器不收这个域名。
    case invalidEmail
    /// 邮箱已经注册过账号。
    case emailTaken
    /// 服务器没把验证码发出去。
    case emailNotSent
    /// 验证码不对，还能试几次。
    case wrongEmailCode(triesLeft: Int)
    /// 验证码过期、试满了，或者已经发了新的：要重新发。
    case emailCodeExpired
    /// 注册到一半，服务器那边的记录没了（邮箱验证也跟着作废）：要重新验证邮箱。
    case registrationExpired
    /// 服务器不开放注册。
    case registrationClosed
    /// 改密码时服务器不收密码确认（比如登录交给了 OAuth），App 里改不了。
    case passwordChangeUnsupported
    /// 服务器要求的注册步骤 Beam 不会做（比如人机验证，或者要验证邮箱但不会发验证码）。
    case unsupportedRegistration
    /// 访问令牌失效（M_UNKNOWN_TOKEN），要重新登录，本机数据清掉。
    case invalidToken
    /// 软退出（M_UNKNOWN_TOKEN + soft_logout: true）：令牌作废了，但这台设备还在，
    /// 重新输入密码、用同一个设备 ID 登录后接着用本机的聊天记录和钥匙。
    case softLoggedOut
    /// 重新输入密码时服务器给了个新设备（原来那台设备已经被删了），本机数据用不上了。
    case deviceReplaced
    case rateLimited
    /// 服务器回的东西看不懂。
    case invalidResponse
    /// 其他服务器错误。
    case server(status: Int, errcode: String?)
    /// 另一个窗口已经登录了。
    case alreadySignedIn
    /// 登录成功了，但凭据存不进钥匙串。
    case keychainFailed
    /// 注销账号时服务器不收密码确认，App 里注销不了。
    case deactivationUnsupported
    /// 账号被服务器管理员锁定了（M_USER_LOCKED，举报处置的默认动作）。数据都在，解锁后接着用。
    case accountLocked
    /// 注销做了一半：服务器上的密钥备份删了（或删到一半），注销那一步服务器明确没做。账号还在、能接着用。
    case deactivationIncomplete
    /// 备份删了，注销的请求发出去了但没收到回复（断网）：不知道账号注销成了没有。
    case deactivationUncertain
    /// 这个账号是服务器唯一的管理员，服务器不让注销（tuwunel：Cannot deactivate the last admin）。
    case lastAdmin
    /// 调管理接口，但这个账号不是服务器管理员（403 M_FORBIDDEN）。
    case notServerAdmin
    /// 服务器注册不验证邮箱，邀请码不能关。
    case inviteSwitchNeedsEmail
    /// 服务器配置文件里写着固定的邀请码，接口收不回来，邀请码关不掉。
    case fixedInviteCode
    /// 管理员要处理的账号服务器上没有（404）。
    case userNotFound
    /// 苹果登录没核对上（身份令牌不对、服务器没开）。
    case appleRejected
    /// 用苹果确认过太久了，要再确认一次。
    case appleExpired
    /// 这个苹果账号还没关联 Beam 账号。
    case appleUnlinked
    /// 这个苹果账号或这个 Beam 账号已经关联了别的。
    case appleLinkedElsewhere
    /// 苹果没给验证过的邮箱，服务器注册又要邮箱。
    case appleNoEmail
    /// 苹果账号的邮箱已经注册过 Beam 账号。
    case appleEmailTaken
    /// 用苹果确认的是另一个 Beam 账号，不是现在登录的这个。
    case appleOtherAccount

    public var message: String { message(locale: nil) }

    /// `locale` 为 nil 跟界面语言；测试里显式传。
    public func message(locale: Locale?) -> String {
        switch self {
        case .cannotConnect: localized("连不上服务器，检查一下网络和地址", locale: locale)
        case .notMatrixServer: localized("这个地址上没有 Matrix 服务器，检查一下", locale: locale)
        case .wrongCredentials: localized("用户名或密码不对", locale: locale)
        case .wrongEmailOrPassword: localized("邮箱或密码不对", locale: locale)
        case .emailNotRegistered: localized("这个邮箱还没注册过，检查一下有没有写错", locale: locale)
        case .accountDeactivated: localized("这个账号已经停用了", locale: locale)
        case .usernameTaken: localized("这个用户名已经有人用了，换一个", locale: locale)
        case .invalidUsername: localized("用户名只能有小写字母、数字和 . _ = - / +", locale: locale)
        case .usernameReserved: localized("这个用户名不能用，换一个", locale: locale)
        case .usernameChangedRecently: localized("账户 ID 一年只能改一次，还没到时间", locale: locale)
        case .userOnBeamServer: localized("对方用的是 Beam 的服务器，你的账号在别的服务器上，加不了", locale: locale)
        case .weakPassword: localized("密码太简单了，换个长一点的", locale: locale)
        case .invalidRegistrationToken: localized("邀请码不对，或者已经用完、过期了；找邀请你的人要一个新的", locale: locale)
        case .invalidEmail: localized("这个邮箱不能用，检查一下有没有写错", locale: locale)
        case .emailTaken: localized("这个邮箱已经注册过了，直接登录，或者换一个", locale: locale)
        case .emailNotSent: localized("验证码没发出去，检查一下邮箱，或者稍后再试", locale: locale)
        case .wrongEmailCode(let triesLeft): localized("验证码不对，还能试 \(triesLeft) 次", locale: locale)
        case .emailCodeExpired: localized("验证码失效了，重新发送一个", locale: locale)
        case .registrationExpired: localized("邮箱验证过期了，再收一次验证码", locale: locale)
        case .registrationClosed: localized("这个服务器现在不开放注册", locale: locale)
        case .passwordChangeUnsupported: localized("这个服务器不能在 App 里改密码", locale: locale)
        case .unsupportedRegistration: localized("这个服务器的注册方式 Beam 还不支持", locale: locale)
        case .invalidToken: localized("登录已失效，请重新登录", locale: locale)
        case .softLoggedOut: localized("登录已过期，输入密码继续", locale: locale)
        case .deviceReplaced: localized("这台设备已经在服务器上被移除了，要退出后重新登录", locale: locale)
        case .rateLimited: localized("试得太频繁了，等一会儿再试", locale: locale)
        case .invalidResponse: localized("服务器的回应看不懂，稍后再试", locale: locale)
        case .server: localized("服务器出了点问题，稍后再试", locale: locale)
        case .alreadySignedIn: localized("已经在另一个窗口登录了", locale: locale)
        case .keychainFailed: localized("登录信息没存进钥匙串，请再试一次", locale: locale)
        case .deactivationUnsupported: localized("这个服务器不能在 App 里注销账号，请联系服务器管理员", locale: locale)
        case .accountLocked: localized("这个账号被服务器管理员锁定了，暂时不能用", locale: locale)
        case .deactivationIncomplete: localized("服务器上的聊天备份已经删了（或删了一部分），但账号没注销成。账号还在，可以再注销一次；不注销的话，去“聊天恢复密码”重新开启", locale: locale)
        case .deactivationUncertain: localized("服务器上的聊天备份已经删了，注销的请求发出去了但没收到回复，不知道注销成了没有。连上网后：回到登录页就是注销成了；还能用就是没注销，可以再注销一次", locale: locale)
        case .lastAdmin: localized("这是服务器唯一的管理员账号，服务器不让注销。先把别的账号设成管理员", locale: locale)
        case .notServerAdmin: localized("这个账号不是服务器管理员", locale: locale)
        case .inviteSwitchNeedsEmail: localized("这台服务器注册不验证邮箱，邀请码不能关", locale: locale)
        case .fixedInviteCode: localized("服务器配置里写着固定的邀请码，要先去掉它才能关", locale: locale)
        case .userNotFound: localized("没有这个账户 ID，核对一下", locale: locale)
        case .appleRejected: localized("Apple 登录没通过，再试一次", locale: locale)
        case .appleExpired: localized("确认过期了，再用 Apple 确认一次", locale: locale)
        case .appleUnlinked: localized("这个 Apple 账号还没关联 Beam 账号", locale: locale)
        case .appleLinkedElsewhere: localized("这个 Apple 账号或这个 Beam 账号已经关联了别的", locale: locale)
        case .appleNoEmail: localized("Apple 没给邮箱，不能这样注册；返回用邮箱注册", locale: locale)
        case .appleEmailTaken: localized("这个 Apple 账号的邮箱已经注册过了，输登录密码就能关联", locale: locale)
        case .appleOtherAccount: localized("这个 Apple 账号关联的是别的 Beam 账号", locale: locale)
        }
    }

    /// 发生在哪个接口上：同一个 errcode 在不同接口上意思不一样（M_FORBIDDEN 登录时是密码不对）。
    public enum Operation: Sendable {
        case login, register, authenticated
    }

    /// 按 HTTP 状态码和 Matrix errcode 归类。
    /// 401 只有服务器明说 M_UNKNOWN_TOKEN 才算令牌失效；没有 errcode 的 401（代理、网关出错）、
    /// M_MISSING_TOKEN（请求头被弄丢了，Beam 自己总会带）都当作暂时的服务器错误，不清本机数据。
    public static func from(status: Int, errcode: String?, softLogout: Bool = false, during operation: Operation) -> MatrixAccountError {
        switch errcode {
        case "M_UNKNOWN_TOKEN": return softLogout ? .softLoggedOut : .invalidToken
        case "M_USER_DEACTIVATED": return .accountDeactivated
        case "M_USER_LOCKED": return .accountLocked
        case "M_USER_IN_USE": return .usernameTaken
        case "M_INVALID_USERNAME": return .invalidUsername
        case "M_EXCLUSIVE": return .usernameReserved
        case "M_WEAK_PASSWORD": return .weakPassword
        case "M_LIMIT_EXCEEDED": return .rateLimited
        case "M_FORBIDDEN":
            switch operation {
            case .login: return .wrongCredentials
            case .register: return .registrationClosed
            case .authenticated: break
            }
        default: break
        }
        if status == 429 { return .rateLimited }
        return .server(status: status, errcode: errcode)
    }
}

/// 注册停在半路，等用户填下一项（不是出错）。
public struct RegistrationPaused: Error, Sendable, Equatable {
    public enum Need: Sendable, Equatable {
        /// 验证邮箱。`inviteFollows`：后面还要邀请码，先说一声。
        case email(inviteFollows: Bool)
        case invite
    }

    public var need: Need
    /// 服务器记着做完哪几步的会话，接着注册时带回去：邮箱验证绑在它上面，换一个就要重新验证。
    public var session: String

    public init(need: Need, session: String) {
        self.need = need
        self.session = session
    }
}

/// 一次邮箱验证：`sid` 是服务器给的，`clientSecret` 是本机生成的。核对过验证码以后拿它注册。
public struct EmailProof: Sendable, Equatable {
    public var sid: String
    public var clientSecret: String

    public init(sid: String, clientSecret: String) {
        self.sid = sid
        self.clientSecret = clientSecret
    }
}

/// 不跟着服务器跳转：带令牌的表单跳到别的主机就泄露了。跳转的那个 3xx 原样当结果（不是 200，算失败）。
final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Matrix 客户端-服务器接口里账号相关的几个（发现、登录、注册、whoami、退出），
/// 纯 URLSession，iOS 和 macOS 都能用。不存任何东西，存凭据是 `RESTMatrixSession` 的事。
public struct MatrixAccountClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = MatrixAccountClient.defaultSession) {
        self.session = session
    }

    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    // MARK: 服务器发现

    /// 用户填的服务器（`beam.awe0.com`）→ 客户端地址。先读 `/.well-known/matrix/client` 的
    /// `m.homeserver.base_url`，没有就用填的地址本身；再用 `/_matrix/client/versions` 确认是 Matrix 服务器。
    public func discoverHomeserver(_ input: String) async throws -> URL {
        guard let server = HomeserverAddress.normalize(input) else { throw MatrixAccountError.notMatrixServer }
        let base = await wellKnownBaseURL(for: server) ?? server
        let (data, response) = try await send("GET", base.appending(path: "_matrix/client/versions"))
        guard response.statusCode == 200,
              let versions = try? JSONDecoder().decode(VersionsResponse.self, from: data),
              !versions.versions.isEmpty
        else { throw MatrixAccountError.notMatrixServer }
        return base
    }

    /// `.well-known` 读不到、格式不对都当作没有（很多服务器不配），不算错。
    private func wellKnownBaseURL(for server: URL) async -> URL? {
        guard let (data, response) = try? await send("GET", server.appending(path: ".well-known/matrix/client")),
              response.statusCode == 200,
              let body = try? JSONDecoder().decode(WellKnown.self, from: data),
              let raw = body.homeserver?.baseURL
        else { return nil }
        // 用户填的是 https，`.well-known` 不能把它降成明文 http（配错了或被改了，密码就明文发出去了）。
        guard let url = Self.trimmedBaseURL(raw),
              server.scheme != "https" || url.scheme?.lowercased() == "https"
        else { return nil }
        return url
    }

    /// `https://beam.awe0.com/` → `https://beam.awe0.com`；只认 https，明文 http 只给本机和局域网。
    static func trimmedBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              let host = url.host(percentEncoded: false), !host.isEmpty,
              scheme == "https" || (scheme == "http" && HomeserverAddress.isLocal(host: host))
        else { return nil }
        return url
    }

    // MARK: 登录、注册

    /// `POST /_matrix/client/v3/login`，用户名 + 密码。
    /// - Parameter deviceID: 软退出后重新输入密码时带上原来的设备 ID，服务器就沿用这台设备（钥匙和聊天记录都还能用）。
    public func login(
        homeserver: URL, localpart: String, password: String, deviceName: String, deviceID: String? = nil
    ) async throws -> MatrixCredentials {
        let body = LoginBody(identifier: .init(user: localpart), password: password, deviceName: deviceName, deviceID: deviceID)
        let (data, response) = try await send("POST", homeserver.appending(path: "_matrix/client/v3/login"), body: body)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .login) }
        return try credentials(from: data, homeserver: homeserver)
    }

    /// `GET /_matrix/client/v3/register/available`：注册时在“用户名”一步先查一下，被占了当场说。
    public func checkUsernameAvailable(homeserver: URL, localpart: String) async throws {
        var components = URLComponents(url: homeserver.appending(path: "_matrix/client/v3/register/available"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "username", value: localpart)]
        guard let url = components?.url else { throw MatrixAccountError.invalidResponse }
        let (data, response) = try await send("GET", url)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .register) }
        guard let body = try? JSONDecoder().decode(AvailableResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
        if !body.available { throw MatrixAccountError.usernameTaken }
    }

    /// `POST /_matrix/client/v3/register`，走交互式认证（UIAA）：先不带 auth 发一次，服务器回 401
    /// 和要做的步骤（flows）、session；再一步步带上验证过的邮箱、邀请码重发。缺哪样就抛 `RegistrationPaused`，
    /// 填好以后带着它的 `session` 再调一次。服务器直接开放注册（200）或要 `m.login.dummy` 也能走通。
    public func register(
        homeserver: URL, localpart: String, password: String, registrationToken: String?,
        email: EmailProof? = nil, session resumed: String? = nil, deviceName: String
    ) async throws -> MatrixCredentials {
        let url = homeserver.appending(path: "_matrix/client/v3/register")
        // 接着上次的：只带 session，服务器会说做完了哪几步。
        var auth: AuthBody? = resumed.map { AuthBody(session: $0) }
        var sent: String?
        var stages: Set<String>?
        // 每轮完成一步，最多几步就够了；防止服务器一直要同一步时死循环。
        for _ in 0..<6 {
            let body = RegisterBody(username: localpart, password: password, deviceName: deviceName, auth: auth)
            let (data, response) = try await send("POST", url, body: body)
            if response.statusCode == 200 { return try credentials(from: data, homeserver: homeserver) }
            guard response.statusCode == 401,
                  let challenge = try? JSONDecoder().decode(ErrorBody.self, from: data),
                  let flows = challenge.flows, let session = challenge.session
            else {
                // 服务器不认这个 session 了（重启、清理过），或者邮箱验证绑在别的 session 上。
                let errcode = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode
                if (auth?.type == nil && auth != nil && errcode == "M_FORBIDDEN")
                    || (sent == Self.emailStage && (errcode == "M_FORBIDDEN" || errcode == "M_THREEPID_AUTH_FAILED")) {
                    throw MatrixAccountError.registrationExpired
                }
                throw Self.error(from: data, status: response.statusCode, during: .register)
            }

            // 带了邀请码还被打回来（M_FORBIDDEN），就是邀请码不对；带的是邮箱，就是那次验证不算数了。
            if challenge.errcode == "M_FORBIDDEN" {
                if sent == Self.registrationTokenStage {
                    // 邮箱验证放太久失效了，服务器也回 M_FORBIDDEN，只是“做完的”里没了邮箱。
                    let lostEmail = email != nil && !(challenge.completed ?? []).contains(Self.emailStage)
                    throw lostEmail ? MatrixAccountError.registrationExpired : .invalidRegistrationToken
                }
                if sent == Self.emailStage { throw MatrixAccountError.registrationExpired }
            }
            if let errcode = challenge.errcode, errcode != "M_FORBIDDEN" {
                throw MatrixAccountError.from(status: 401, errcode: errcode, during: .register)
            }

            let completed = Set(challenge.completed ?? [])
            // 标准 Matrix 只会发验证链接；会不会发验证码先问一声，不会就不走要邮箱的 flow（还有别的就走别的）。
            var supported = stages ?? Self.supportedStages
            if stages == nil, email == nil, flows.contains(where: { $0.stages.contains(Self.emailStage) }) {
                let sendsCodes = await sendsEmailCodes(homeserver)
                if !sendsCodes { supported.remove(Self.emailStage) }
            }
            stages = supported
            guard let next = Self.nextStage(flows: flows, completed: completed, supported: supported) else {
                throw MatrixAccountError.unsupportedRegistration
            }
            sent = next
            switch next {
            case Self.emailStage:
                guard let email else {
                    let needsInvite = !completed.contains(Self.registrationTokenStage)
                        && flows.contains { $0.stages.allSatisfy(supported.contains) && $0.stages.contains(Self.registrationTokenStage) }
                    throw RegistrationPaused(need: .email(inviteFollows: needsInvite), session: session)
                }
                auth = AuthBody(type: next, session: session, email: .init(sid: email.sid, clientSecret: email.clientSecret))
            case Self.registrationTokenStage:
                guard let token = registrationToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
                    throw RegistrationPaused(need: .invite, session: session)
                }
                auth = AuthBody(type: next, session: session, token: token)
            default:
                auth = AuthBody(type: next, session: session)
            }
        }
        throw MatrixAccountError.unsupportedRegistration
    }

    static let registrationTokenStage = "m.login.registration_token"
    static let emailStage = "m.login.email.identity"
    static let supportedStages: Set<String> = [emailStage, registrationTokenStage, "m.login.dummy"]

    /// 挑一条每一步 Beam 都会做的 flow，返回它下一步还没完成的那步；没有能走的 flow 返回 nil。
    /// 各步不分先后（tuwunel 把邀请码列在前面），Beam 一律先验证邮箱，邀请码在后面。
    static func nextStage(flows: [Flow], completed: Set<String>, supported: Set<String> = supportedStages) -> String? {
        for flow in flows where flow.stages.allSatisfy(supported.contains) {
            let left = flow.stages.filter { !completed.contains($0) }
            if left.contains(emailStage) { return emailStage }
            if let next = left.first { return next }
        }
        return nil
    }

    /// 这台服务器会不会发 6 位验证码（server/mailcode/）。
    func sendsEmailCodes(_ homeserver: URL) async -> Bool {
        (try? await emailSupport(homeserver: homeserver))?.sendsCodes == true
    }

    /// `POST /_matrix/client/v3/register/email/requestToken`（重置密码、换邮箱是另外两个）：往邮箱发一个验证码，返回 sid。
    /// - Parameter attempt: 同一个 `clientSecret` 每要一封新的就加一；不加，服务器当成重复请求，不会再发。
    public func sendEmailCode(
        homeserver: URL, email: String, for purpose: EmailCodePurpose = .register, clientSecret: String, attempt: Int
    ) async throws -> String {
        let (data, response) = try await send(
            "POST", homeserver.appending(path: "_matrix/client/v3/\(purpose.path)/email/requestToken"),
            body: EmailTokenBody(clientSecret: clientSecret, email: email, sendAttempt: attempt))
        if response.statusCode == 200 {
            guard let body = try? JSONDecoder().decode(EmailTokenResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
            return body.sid
        }
        switch Self.errcode(in: data) {
        case "M_THREEPID_IN_USE": throw MatrixAccountError.emailTaken
        case "M_THREEPID_NOT_FOUND": throw MatrixAccountError.emailNotRegistered
        case "M_INVALID_PARAM", "M_THREEPID_DENIED": throw MatrixAccountError.invalidEmail
        default: throw response.statusCode == 429 ? MatrixAccountError.rateLimited : .emailNotSent
        }
    }

    /// `POST /_beam/email/verify`：核对验证码。对了以后拿 `proof` 去注册；回应丢了再问一遍也还是对的。
    public func verifyEmailCode(homeserver: URL, proof: EmailProof, code: String) async throws {
        let (data, response) = try await send(
            "POST", homeserver.appending(path: "_beam/email/verify"),
            body: EmailCodeBody(sid: proof.sid, clientSecret: proof.clientSecret, code: code))
        if response.statusCode == 200 { return }
        let body = try? JSONDecoder().decode(EmailCodeError.self, from: data)
        switch body?.errcode {
        case "IO.AWE0.BEAM_CODE_WRONG": throw MatrixAccountError.wrongEmailCode(triesLeft: body?.triesLeft ?? 1)
        case "IO.AWE0.BEAM_CODE_EXPIRED": throw MatrixAccountError.emailCodeExpired
        default: throw Self.error(from: data, status: response.statusCode, during: .register)
        }
    }

    // MARK: 带令牌的接口

    /// `GET /_matrix/client/v3/account/whoami`：令牌还有效就返回用户 ID；失效抛 `.invalidToken`。
    @discardableResult
    public func whoami(_ credentials: MatrixCredentials) async throws -> String {
        let (data, response) = try await send(
            "GET", credentials.homeserver.appending(path: "_matrix/client/v3/account/whoami"), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(WhoAmIResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.userID
    }

    /// `POST /_matrix/client/v3/logout`：让服务器作废这个令牌（这台设备从“已登录的设备”里消失）。
    /// 令牌本来就失效了不抛错。返回设备是不是已经没了：软退出（令牌过期、设备还在）是 false，
    /// 要提醒用户去别的设备把它删掉。
    @discardableResult
    public func logout(_ credentials: MatrixCredentials) async throws -> Bool {
        let (data, response) = try await send(
            "POST", credentials.homeserver.appending(path: "_matrix/client/v3/logout"), body: EmptyBody(), token: credentials.accessToken)
        guard response.statusCode == 200 else {
            let error = Self.error(from: data, status: response.statusCode, during: .authenticated)
            if error == .invalidToken { return true }
            if error == .softLoggedOut { return false }
            throw error
        }
        return true
    }

    /// `GET /_matrix/client/v3/devices`：这个账号登录着的所有设备（含本机）。
    public func devices(_ credentials: MatrixCredentials) async throws -> [AccountDevice] {
        let (data, response) = try await send(
            "GET", credentials.homeserver.appending(path: "_matrix/client/v3/devices"), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.error(from: data, status: response.statusCode, during: .authenticated) }
        guard let body = try? JSONDecoder().decode(DevicesResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.devices.map {
            let ip = $0.lastSeenIP?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AccountDevice(
                id: $0.deviceID,
                name: $0.displayName,
                lastSeen: $0.lastSeenTS.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                lastSeenIP: ip?.isEmpty == true ? nil : ip
            )
        }
    }

    /// `PUT /_matrix/client/v3/devices/{deviceId}`：给本机或账号下的其他设备改显示名（不用输密码确认）。
    public func renameDevice(_ deviceID: String, to displayName: String, credentials: MatrixCredentials) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v3/devices").appending(component: deviceID)
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let (data, response) = try await send("PUT", url, body: RenameDeviceBody(displayName: trimmed), token: credentials.accessToken)
        guard response.statusCode == 200 else {
            throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
    }

    // MARK: 通行密钥找回（直接读写服务器账号数据，不依赖本机同步缓存）

    private func accountDataURL(type: String, credentials: MatrixCredentials) -> URL {
        credentials.homeserver
            .appending(path: "_matrix/client/v3/user")
            .appending(component: credentials.userID)
            .appending(path: "account_data")
            .appending(component: type)
    }

    /// 读账号数据里保存的通行密钥记录；服务器还没存过（404）返回 nil，连不上或令牌失效抛错。
    public func passkeyRecoveryStore(_ credentials: MatrixCredentials) async throws -> PasskeyRecoveryStore? {
        let (data, response) = try await send(
            "GET", accountDataURL(type: PasskeyRecovery.accountDataType, credentials: credentials), token: credentials.accessToken)
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else {
            throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
        guard let store = try? JSONDecoder().decode(PasskeyRecoveryStore.self, from: data) else {
            throw MatrixAccountError.invalidResponse
        }
        return store
    }

    /// 写账号数据 `io.awe0.beam.passkey_recovery`（多设备可能同时改，调用方写前先现读再合并）。
    public func savePasskeyRecoveryStore(_ store: PasskeyRecoveryStore, credentials: MatrixCredentials) async throws {
        let (data, response) = try await send(
            "PUT", accountDataURL(type: PasskeyRecovery.accountDataType, credentials: credentials),
            body: store, token: credentials.accessToken)
        guard response.statusCode == 200 else {
            throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
    }

    /// 读当前 4S 默认密钥 ID（`m.secret_storage.default_key`）；没开恢复密码（404）返回 nil。
    public func defaultSecretStorageKeyID(_ credentials: MatrixCredentials) async throws -> String? {
        let (data, response) = try await send(
            "GET", accountDataURL(type: PasskeyRecovery.defaultSecretStorageKeyType, credentials: credentials),
            token: credentials.accessToken)
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else {
            throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
        guard let body = try? JSONDecoder().decode(DefaultSecretStorageKeyBody.self, from: data) else {
            throw MatrixAccountError.invalidResponse
        }
        guard let trimmed = body.key?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// `DELETE /_matrix/client/v3/devices/{deviceId}`：让那台设备退出（令牌作废、设备删掉）。
    /// 服务器要先确认是本人（交互式认证，规范 v1.x 10.12.2）：
    /// - 不带 `password` 时服务器回 401 和可选的方式：有密码这一种就抛 `.needsPassword`，没有抛 `.needsBrowser`；
    /// - 带 `password` 时用 `m.login.password` 重发一次，密码不对抛 `.wrongCredentials`。
    /// 设备已经不在了（404 + M_NOT_FOUND）也算成功；别的 404（比如服务器把登录交给 OAuth 后 Synapse 回
    /// M_UNRECOGNIZED，什么都没删）当作这里删不了，抛 `.needsBrowser` 去账号管理网页。
    public func deleteDevice(_ deviceID: String, credentials: MatrixCredentials, password: String?) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v3/devices").appending(component: deviceID)
        var auth: PasswordAuthBody?
        // 第一轮拿 session 和可选方式，第二轮带密码；不会多于两轮。
        for _ in 0..<2 {
            let (data, response) = try await send("DELETE", url, body: DeleteDeviceBody(auth: auth), token: credentials.accessToken)
            switch response.statusCode {
            case 200:
                return
            case 404:
                let errcode = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode
                if errcode == "M_NOT_FOUND" { return }
                throw DeviceRemovalError.needsBrowser
            case 401:
                guard let challenge = try? JSONDecoder().decode(ErrorBody.self, from: data),
                      let flows = challenge.flows
                else { throw Self.error(from: data, status: 401, during: .authenticated) }
                if auth != nil {
                    // 带了密码还被打回来：M_FORBIDDEN 是密码不对，别的照常归类。
                    if challenge.errcode == "M_FORBIDDEN" { throw MatrixAccountError.wrongCredentials }
                    throw Self.error(from: data, status: 401, during: .authenticated)
                }
                guard flows.contains(where: { $0.stages == [Self.passwordStage] }) else { throw DeviceRemovalError.needsBrowser }
                guard let password, !password.isEmpty else { throw DeviceRemovalError.needsPassword }
                auth = PasswordAuthBody(identifier: .init(user: credentials.userID), password: password, session: challenge.session)
            default:
                throw Self.error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        throw MatrixAccountError.invalidResponse
    }

    static let passwordStage = "m.login.password"

    /// `POST /_matrix/client/v3/account/password`：改密码。和删设备一样先要确认是本人（交互式认证）：
    /// 第一轮不带 auth 拿 session，第二轮用 `m.login.password` 带上当前密码。
    /// 当前密码不对抛 `.wrongCredentials`，新密码太简单抛 `.weakPassword`，服务器不收密码确认抛 `.passwordChangeUnsupported`。
    /// `signOutOtherDevices` 为 true 时服务器让别的设备都退出（本机令牌不受影响，本机实测 tuwunel 如此）。
    public func changePassword(
        current: String, new: String, signOutOtherDevices: Bool, credentials: MatrixCredentials
    ) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v3/account/password")
        var auth: PasswordAuthBody?
        for _ in 0..<2 {
            let body = ChangePasswordBody(newPassword: new, logoutDevices: signOutOtherDevices, auth: auth)
            let (data, response) = try await send("POST", url, body: body, token: credentials.accessToken)
            switch response.statusCode {
            case 200:
                return
            case 401:
                guard let challenge = try? JSONDecoder().decode(ErrorBody.self, from: data),
                      let flows = challenge.flows
                else { throw Self.error(from: data, status: 401, during: .authenticated) }
                if auth != nil {
                    if challenge.errcode == "M_FORBIDDEN" { throw MatrixAccountError.wrongCredentials }
                    throw Self.error(from: data, status: 401, during: .authenticated)
                }
                guard flows.contains(where: { $0.stages == [Self.passwordStage] }) else {
                    throw MatrixAccountError.passwordChangeUnsupported
                }
                auth = PasswordAuthBody(identifier: .init(user: credentials.userID), password: current, session: challenge.session)
            default:
                throw Self.error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        throw MatrixAccountError.invalidResponse
    }

    /// 注销账号（`/account/deactivate`，要密码确认）：服务器停用账号、删掉所有设备和令牌，用户名不能再注册。
    /// `erase: true` 请服务器尽量删掉这个账号的数据（加密消息别人设备上的副本不受影响）。
    /// 本机 tuwunel 核实（2026-12-15）：先不带 auth 回 401 + flows `[m.login.password]`；密码不对 401 + M_FORBIDDEN；
    /// 唯一的管理员 403 + M_FORBIDDEN “Cannot deactivate the last admin”；成功 200，之后令牌失效，登录回 M_USER_DEACTIVATED。
    public func deactivate(password: String, credentials: MatrixCredentials) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v3/account/deactivate")
        var auth: PasswordAuthBody?
        for _ in 0..<2 {
            let body = DeactivateBody(auth: auth, erase: true)
            let (data, response) = try await send("POST", url, body: body, token: credentials.accessToken)
            switch response.statusCode {
            case 200:
                return
            case 401:
                guard let challenge = try? JSONDecoder().decode(ErrorBody.self, from: data),
                      let flows = challenge.flows
                else { throw Self.error(from: data, status: 401, during: .authenticated) }
                if auth != nil {
                    if challenge.errcode == "M_FORBIDDEN" { throw MatrixAccountError.wrongCredentials }
                    throw Self.error(from: data, status: 401, during: .authenticated)
                }
                guard flows.contains(where: { $0.stages == [Self.passwordStage] }) else {
                    throw MatrixAccountError.deactivationUnsupported
                }
                auth = PasswordAuthBody(identifier: .init(user: credentials.userID), password: password, session: challenge.session)
            case 403:
                let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
                if body?.errcode == "M_FORBIDDEN", body?.error?.localizedCaseInsensitiveContains("admin") == true {
                    throw MatrixAccountError.lastAdmin
                }
                throw Self.error(from: data, status: 403, during: .authenticated)
            default:
                throw Self.error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        throw MatrixAccountError.invalidResponse
    }

    /// 注销前把 `erase` 管不到的先删掉：服务器上的密钥备份（tuwunel 2.1.0 停用账号不删它，源码和本机实测核实过）。
    /// 顺序要紧，中途失败也不能落到“备份没了、账号还在”：
    /// 1. 先核对密码（`POST /delete_devices` 带空列表，交互式认证；密码对了什么也不删），密码不对抛 `.wrongCredentials`；
    /// 2. 自己是管理员、又没有别的管理员，服务器不让注销（抛 `.lastAdmin`），这时什么都不动；
    /// 3. 删密钥备份：`GET /room_keys/version` 只给最新一版，删了它旧的那版就露出来，一直删到 404。
    /// 之后再调 `deactivate`。上传的文件客户端删不了，由服务器每小时清一次（`server/deploy/beam-media-cleanup.sh`）。
    public func prepareDeactivation(password: String, credentials: MatrixCredentials) async throws {
        try await verifyPassword(password, credentials: credentials)
        try await prepareDeactivation(credentials: credentials)
    }

    /// 同上，不核对密码：用苹果确认过是本人了。
    func prepareDeactivation(credentials: MatrixCredentials) async throws {
        // 管理接口问不到（别的服务器的反代没开放 `/_synapse/admin`：404 或 M_UNRECOGNIZED）就当不是管理员，
        // 照常注销（Codex 审查：不然这种服务器上谁都注销不了）；真是唯一的管理员，服务器自己也会拒。
        // 别的失败（断网、超时、5xx、回的东西看不懂）不能当成“不是管理员”：那样唯一的管理员会先删了备份、
        // 再被服务器拒绝注销。这时整个停下，什么都不删（Codex 优化审查）。
        let isAdmin: Bool
        do {
            isAdmin = try await isServerAdmin(credentials)
        } catch MatrixAccountError.server(let status, let errcode) where status == 404 || errcode == "M_UNRECOGNIZED" {
            isAdmin = false
        }
        if isAdmin {
            // 维护账号 @beam-ops 也是管理员，但它不会处理举报，不算“还有别的管理员”。
            let ops = MatrixUserID(credentials.userID).map { AdminReport.opsID(server: $0.server) }
            let others = try await adminUsers(deactivated: false, credentials: credentials)
                .filter { $0.admin && $0.name != credentials.userID && $0.name != ops }
            if others.isEmpty { throw MatrixAccountError.lastAdmin }
        }
        try await deleteKeyBackups(credentials)
    }

    /// 只核对密码：`POST /delete_devices`，设备列表为空，第一轮拿 session，第二轮带密码。本机 tuwunel 实测：
    /// 密码不对 401 + M_FORBIDDEN，对了 200 `{}`，设备一个没少。
    func verifyPassword(_ password: String, credentials: MatrixCredentials) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v3/delete_devices")
        var auth: PasswordAuthBody?
        for _ in 0..<2 {
            let (data, response) = try await send(
                "POST", url, body: DeleteDevicesBody(devices: [], auth: auth), token: credentials.accessToken)
            switch response.statusCode {
            case 200:
                // 第一轮没带密码就 200：服务器没要求确认，密码根本没核对过。不能当成密码对了往下删备份（#118）。
                guard auth != nil else { throw MatrixAccountError.deactivationUnsupported }
                return
            case 401:
                guard let challenge = try? JSONDecoder().decode(ErrorBody.self, from: data),
                      let flows = challenge.flows
                else { throw Self.error(from: data, status: 401, during: .authenticated) }
                if auth != nil {
                    if challenge.errcode == "M_FORBIDDEN" { throw MatrixAccountError.wrongCredentials }
                    throw Self.error(from: data, status: 401, during: .authenticated)
                }
                guard flows.contains(where: { $0.stages == [Self.passwordStage] }) else {
                    throw MatrixAccountError.deactivationUnsupported
                }
                auth = PasswordAuthBody(identifier: .init(user: credentials.userID), password: password, session: challenge.session)
            default:
                throw Self.error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        throw MatrixAccountError.invalidResponse
    }

    /// 删掉服务器上自己的所有密钥备份版本。没有备份（404 M_NOT_FOUND）就是删完了。
    /// 删过的版本再删服务器也回 200，所以拿到同一个版本号两次就抛错，免得死循环。
    /// 不按固定次数截断（Codex 审查：截在中途会落到“备份删了一半、账号没注销”）；1000 只是防服务器出毛病的兜底。
    /// 发出过删除请求以后再出错（断网、服务器出错）：备份可能已经删了一部分，抛 `.deactivationIncomplete`，
    /// 不照原错误报（界面会说“什么都没动”，第二轮审查）。
    func deleteKeyBackups(_ credentials: MatrixCredentials) async throws {
        var sentDelete = false
        do {
            try await deleteKeyBackups(credentials, sentDelete: &sentDelete)
        } catch {
            if sentDelete { throw MatrixAccountError.deactivationIncomplete }
            throw error
        }
    }

    private func deleteKeyBackups(_ credentials: MatrixCredentials, sentDelete: inout Bool) async throws {
        let base = credentials.homeserver.appending(path: "_matrix/client/v3/room_keys/version")
        var deleted: Set<String> = []
        for _ in 0...1000 {
            let (data, response) = try await send("GET", base, token: credentials.accessToken)
            switch response.statusCode {
            case 200:
                guard let version = (try? JSONDecoder().decode(BackupVersion.self, from: data))?.version,
                      deleted.insert(version).inserted
                else { throw MatrixAccountError.invalidResponse }
                sentDelete = true
                let (data, response) = try await send("DELETE", base.appending(component: version), token: credentials.accessToken)
                switch response.statusCode {
                case 200: continue
                case 404 where Self.errcode(in: data) == "M_NOT_FOUND": continue
                default: throw Self.error(from: data, status: response.statusCode, during: .authenticated)
                }
            case 404 where Self.errcode(in: data) == "M_NOT_FOUND":
                return
            default:
                throw Self.error(from: data, status: response.statusCode, during: .authenticated)
            }
        }
        throw MatrixAccountError.invalidResponse
    }

    /// 吊销扫码登录（OAuth）的令牌：先 refresh token 再访问令牌，服务器随之删掉这台设备。
    /// 出错不抛（退出时本机照样清），返回服务器有没有都收下；没有的话，残留的设备用户可以在“已登录的设备”里再删。
    /// 吊销地址是服务器元数据里给的，令牌只发给和签发方同源的 HTTPS 地址，也不跟着跳转走（#180）；不合格算没吊销成。
    @discardableResult
    public func revoke(_ credentials: MatrixCredentials) async -> Bool {
        guard let endpoint = await revocationEndpoint(credentials),
              let clientID = Self.oauthClientID(credentials.oauthData) else { return false }
        var tokens: [(String, String)] = []
        if let refresh = credentials.refreshToken { tokens.append((refresh, "refresh_token")) }
        tokens.append((credentials.accessToken, "access_token"))
        for (token, hint) in tokens {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(["token": token, "token_type_hint": hint, "client_id": clientID])
            // 第一个就没成（多半是连不上）：后面的也不用等了。
            guard let (_, response) = try? await session.data(for: request, delegate: RedirectRefuser()),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        }
        return true
    }

    private func revocationEndpoint(_ credentials: MatrixCredentials) async -> URL? {
        let text = await authMetadata(homeserver: credentials.homeserver)?["revocation_endpoint"] as? String
        // 只信登录时记下的签发方，不信这次元数据里写的：能改吊销地址的服务器也能一起改 issuer。
        return Self.trustedOAuthURL(text, issuer: credentials.oauthIssuer ?? credentials.homeserver.absoluteString)
    }

    /// 服务器 OAuth 元数据里的签发方，没开 OAuth、连不上或不是 HTTPS 是 nil。
    public func oauthIssuer(homeserver: URL) async -> String? {
        guard let issuer = await authMetadata(homeserver: homeserver)?["issuer"] as? String,
              Self.trustedOAuthURL(issuer, issuer: issuer) != nil else { return nil }
        return issuer
    }

    /// 服务器（或扫码时对面那台电脑）给的 OAuth 地址能不能用：必须是 HTTPS、和 `issuer` 同源（主机和端口都一样）、
    /// 不带用户名密码。不合格返回 nil，调用方不能打开它、也不能往那里发令牌（#180 #181）。
    public static func trustedOAuthURL(_ text: String?, issuer: String) -> URL? {
        guard let text, let url = URL(string: text), let origin = secureOrigin(url),
              let expected = URL(string: issuer).flatMap(secureOrigin), origin == expected else { return nil }
        return url
    }

    /// `主机:端口`；不是 HTTPS、没有主机、带用户名密码的是 nil。
    private static func secureOrigin(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), !host.isEmpty,
              url.user() == nil, url.password() == nil else { return nil }
        return "\(host):\(url.port ?? 443)"
    }

    /// 服务器支不支持扫码登录电脑（手机给电脑授权）：OAuth 元数据里有设备授权地址、并且支持 device_code。
    /// 连不上、服务器没开 OAuth 都算不支持，手机上就不显示“扫码登录电脑”。
    public func supportsQRLogin(homeserver: URL) async -> Bool {
        guard let metadata = await authMetadata(homeserver: homeserver) else { return false }
        return Self.supportsDeviceGrant(metadata)
    }

    static func supportsDeviceGrant(_ metadata: [String: Any]) -> Bool {
        guard let endpoint = metadata["device_authorization_endpoint"] as? String, !endpoint.isEmpty,
              let grants = metadata["grant_types_supported"] as? [String] else { return false }
        return grants.contains("urn:ietf:params:oauth:grant-type:device_code")
    }

    /// 服务器的 OAuth 元数据（MSC2965 `auth_metadata`），没开 OAuth 或连不上是 nil。
    private func authMetadata(homeserver: URL) async -> [String: Any]? {
        let url = homeserver.appending(path: "_matrix/client/v1/auth_metadata")
        guard let result = try? await session.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: result.0) as? [String: Any]
    }

    /// SDK 的 `oauthData` 是 JSON，取出里面的 `client_id`。
    static func oauthClientID(_ oauthData: String?) -> String? {
        guard let data = oauthData?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["client_id"] as? String
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8) ?? Data()
    }

    // MARK: 服务器管理（tuwunel 的管理接口，格式同 Synapse；只有管理员能调，别人 403）

    /// `GET /_synapse/admin/v1/users/{userId}/admin`：自己是不是服务器管理员。不是的话服务器回 403，这里返回 false。
    public func isServerAdmin(_ credentials: MatrixCredentials) async throws -> Bool {
        let url = credentials.homeserver.appending(path: "_synapse/admin/v1/users")
            .appending(component: credentials.userID).appending(component: "admin")
        let (data, response) = try await send("GET", url, token: credentials.accessToken)
        switch response.statusCode {
        case 200:
            guard let body = try? JSONDecoder().decode(AdminFlag.self, from: data) else { throw MatrixAccountError.invalidResponse }
            return body.admin
        case 403 where Self.errcode(in: data) == "M_FORBIDDEN":
            return false
        default:
            throw Self.error(from: data, status: response.statusCode, during: .authenticated)
        }
    }

    /// `GET /_synapse/admin/v1/registration_tokens`：所有邀请码（含用完、过期的，也含配置文件里的固定码）。
    public func registrationTokens(_ credentials: MatrixCredentials) async throws -> [RegistrationToken] {
        let (data, response) = try await send("GET", Self.tokensURL(credentials), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
        guard let body = try? JSONDecoder().decode(TokensResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return body.registrationTokens
    }

    /// `POST /_synapse/admin/v1/registration_tokens/new`：发一个新码，服务器随机生成。
    public func issueRegistrationToken(
        usesAllowed: Int, validFor: TimeInterval, now: Date = .now, credentials: MatrixCredentials
    ) async throws -> RegistrationToken {
        let expiry = Int64(((now.timeIntervalSince1970 + validFor) * 1000).rounded())
        let (data, response) = try await send(
            "POST", Self.tokensURL(credentials).appending(component: "new"),
            body: NewTokenBody(usesAllowed: usesAllowed, expiryTime: expiry), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
        guard let token = try? JSONDecoder().decode(RegistrationToken.self, from: data) else { throw MatrixAccountError.invalidResponse }
        return token
    }

    /// `DELETE /_synapse/admin/v1/registration_tokens/{token}`：收回。已经不在了（404）也算收回了。
    public func revokeRegistrationToken(_ token: String, credentials: MatrixCredentials) async throws {
        let (data, response) = try await send(
            "DELETE", Self.tokensURL(credentials).appending(component: token), token: credentials.accessToken)
        switch response.statusCode {
        case 200: return
        case 404 where Self.errcode(in: data) == "M_NOT_FOUND": return
        default: throw Self.adminError(from: data, status: response.statusCode)
        }
    }

    /// 现在注册要不要邮箱、邀请码：发一次不带 auth 的注册，看服务器要哪几步。
    /// 只问装了 Beam 验证码服务的服务器（tuwunel 一定先回 401，不会真的注册）。别的服务器可能什么都不要、
    /// 一问就建了个账号，而且不验证邮箱本来就不让关邀请码，不用问：抛 `.inviteSwitchNeedsEmail`，界面上没有开关。
    public func registrationPolicy(homeserver: URL) async throws -> RegistrationPolicy {
        guard await sendsEmailCodes(homeserver) else { throw MatrixAccountError.inviteSwitchNeedsEmail }
        // 用随机给的那种样子：服务器锁上以后（docs/ACCOUNT_ID.md），别的样子在说要什么之前就被拒了。
        let probe = RegisterBody(username: Username.randomAccountID(), password: UUID().uuidString, deviceName: "Beam", auth: nil)
        let (data, response) = try await send("POST", homeserver.appending(path: "_matrix/client/v3/register"), body: probe)
        guard response.statusCode == 401, let flows = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.flows, !flows.isEmpty else {
            throw Self.error(from: data, status: response.statusCode, during: .register)
        }
        // 每一条流程都要它，才算必填。
        return RegistrationPolicy(requiresInvite: flows.allSatisfy { $0.stages.contains(Self.registrationTokenStage) },
                                  requiresEmail: flows.allSatisfy { $0.stages.contains(Self.emailStage) })
    }

    /// 打开或关掉“注册要邀请码”，返回改完以后服务器实际的样子。
    /// 关掉会收回所有邀请码；常驻码最后收，中途断了也还是要邀请码，不会半开着。
    public func setInviteRequired(_ required: Bool, credentials: MatrixCredentials) async throws -> RegistrationPolicy {
        // 没有验证码服务的服务器在这里就停下，一个码都不动。
        let current = try await registrationPolicy(homeserver: credentials.homeserver)
        let tokens = try await registrationTokens(credentials)
        if required {
            if !tokens.contains(where: \.isKeeper) {
                let (data, response) = try await send(
                    "POST", Self.tokensURL(credentials).appending(component: "new"),
                    body: KeeperBody(token: RegistrationToken.makeKeeperName()), token: credentials.accessToken)
                guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
            }
        } else {
            // 不验证邮箱又不要邀请码，谁都能随便注册：不让关。
            guard current.requiresEmail else {
                throw MatrixAccountError.inviteSwitchNeedsEmail
            }
            // 先收不限次数的：里面可能有写在服务器配置里的固定码，收不回来就停下，别的码还没动。
            let fixed = tokens.filter { $0.isUnlimited && !$0.isKeeper }
            for token in fixed {
                do {
                    try await revokeRegistrationToken(token.token, credentials: credentials)
                } catch MatrixAccountError.notServerAdmin {
                    throw MatrixAccountError.fixedInviteCode
                }
            }
            for token in tokens.filter({ !$0.isUnlimited }) + tokens.filter(\.isKeeper) {
                try await revokeRegistrationToken(token.token, credentials: credentials)
            }
        }
        return try await registrationPolicy(homeserver: credentials.homeserver)
    }

    /// `GET /_synapse/admin/v2/users/{userId}`：一个账号是不是管理员、锁了没有、停用了没有。没这个人（404）是 nil。
    public func adminUserStatus(_ userID: String, credentials: MatrixCredentials) async throws -> AdminUserStatus? {
        let url = credentials.homeserver.appending(path: "_synapse/admin/v2/users").appending(component: userID)
        let (data, response) = try await send("GET", url, token: credentials.accessToken)
        switch response.statusCode {
        case 200:
            guard let status = try? JSONDecoder().decode(AdminUserStatus.self, from: data) else { throw MatrixAccountError.invalidResponse }
            return status
        case 404 where Self.errcode(in: data) == "M_NOT_FOUND":
            return nil
        default:
            throw Self.adminError(from: data, status: response.statusCode)
        }
    }

    /// `PUT /_matrix/client/v1/admin/lock/{userId}`：锁定（马上登出、登不进来，账号和数据都在）或解锁。
    /// 服务器不让锁自己和别的管理员（403）。
    public func setUserLocked(_ userID: String, locked: Bool, credentials: MatrixCredentials) async throws {
        let url = credentials.homeserver.appending(path: "_matrix/client/v1/admin/lock").appending(component: userID)
        let (data, response) = try await send("PUT", url, body: LockBody(locked: locked), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
    }

    /// `POST /_synapse/admin/v1/deactivate/{userId}`：停用账号（不可恢复：清掉密码、设备、资料，退出所有聊天）。
    /// 不擦除历史消息（erase: false）。
    public func deactivateUser(_ userID: String, credentials: MatrixCredentials) async throws {
        let url = credentials.homeserver.appending(path: "_synapse/admin/v1/deactivate").appending(component: userID)
        let (data, response) = try await send("POST", url, body: DeactivateUserBody(), token: credentials.accessToken)
        guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
    }

    /// `POST /_synapse/admin/v1/reset_password/{userId}`：给忘了密码的人换一个新密码（服务器不查强度，调用方给够强的）。
    /// `logoutDevices` 为 true 时他所有设备都退出（怀疑账号被盗时用），否则已经登录的设备照常用。
    public func resetPassword(
        _ userID: String, newPassword: String, logoutDevices: Bool, credentials: MatrixCredentials
    ) async throws {
        let url = credentials.homeserver.appending(path: "_synapse/admin/v1/reset_password").appending(component: userID)
        let (data, response) = try await send(
            "POST", url, body: ResetPasswordBody(newPassword: newPassword, logoutDevices: logoutDevices), token: credentials.accessToken)
        switch response.statusCode {
        case 200: return
        case 404 where Self.errcode(in: data) == "M_NOT_FOUND": throw MatrixAccountError.userNotFound
        default: throw Self.adminError(from: data, status: response.statusCode)
        }
    }

    /// `GET /_synapse/admin/v3/users?deactivated=true|false`：只要已停用的，或只要没停用的（v3 的含义；v2 不一样，别换）。
    /// 一页 100 个，`next_token` 给下一页的 `from`。服务器自己的机器人账号算“已停用的管理员”，调用方自己排除。
    public func adminUsers(deactivated: Bool, credentials: MatrixCredentials) async throws -> [AdminUserEntry] {
        var users: [AdminUserEntry] = []
        var from: String?
        for _ in 0..<100 {
            var url = credentials.homeserver.appending(path: "_synapse/admin/v3/users")
            var query = [URLQueryItem(name: "deactivated", value: deactivated ? "true" : "false"),
                         URLQueryItem(name: "limit", value: "100")]
            if let from { query.append(URLQueryItem(name: "from", value: from)) }
            url.append(queryItems: query)
            let (data, response) = try await send("GET", url, token: credentials.accessToken)
            guard response.statusCode == 200 else { throw Self.adminError(from: data, status: response.statusCode) }
            guard let page = try? JSONDecoder().decode(UsersPage.self, from: data) else { throw MatrixAccountError.invalidResponse }
            users += page.users
            guard let next = page.nextToken, !page.users.isEmpty else { return users }
            from = next
        }
        // 一万个账号还没翻完：当失败，不拿半截列表当清完了（Codex 审查）。
        throw MatrixAccountError.invalidResponse
    }

    /// `GET /_synapse/admin/v1/rooms/{roomId}/context/{eventId}?limit=0`：被举报的那条是什么、谁发的、删了没有。
    /// 不存在（404）是 nil。接口还会返回房间的部分状态，这里只读要的三项，别的不留。
    public func reportedEvent(roomID: String, eventID: String, credentials: MatrixCredentials) async throws -> ReportedEvent? {
        var url = credentials.homeserver.appending(path: "_synapse/admin/v1/rooms").appending(component: roomID)
            .appending(component: "context").appending(component: eventID)
        url.append(queryItems: [URLQueryItem(name: "limit", value: "0")])
        let (data, response) = try await send("GET", url, token: credentials.accessToken)
        switch response.statusCode {
        case 200:
            guard let body = try? JSONDecoder().decode(EventContextResponse.self, from: data) else { throw MatrixAccountError.invalidResponse }
            return ReportedEvent(type: body.event.type, sender: body.event.sender, redacted: body.event.unsigned?.redactedBecause != nil)
        case 404 where Self.errcode(in: data) == "M_NOT_FOUND":
            return nil
        default:
            throw Self.adminError(from: data, status: response.statusCode)
        }
    }

    private static func tokensURL(_ credentials: MatrixCredentials) -> URL {
        credentials.homeserver.appending(path: "_synapse/admin/v1/registration_tokens")
    }

    private static func errcode(in data: Data) -> String? {
        (try? JSONDecoder().decode(ErrorBody.self, from: data))?.errcode
    }

    /// 管理接口的 403 是“不是管理员”（配置文件里的固定码不让收回也是 403，界面上不会去收回它）。
    private static func adminError(from data: Data, status: Int) -> MatrixAccountError {
        if status == 403, errcode(in: data) == "M_FORBIDDEN" { return .notServerAdmin }
        return error(from: data, status: status, during: .authenticated)
    }

    // MARK: 收发

    func send(
        _ method: String, _ url: URL, body: (any Encodable)? = nil, token: String? = nil, timeout: TimeInterval? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw MatrixAccountError.invalidResponse }
            return (data, http)
        } catch let error as MatrixAccountError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw MatrixAccountError.cannotConnect
        }
    }

    func credentials(from data: Data, homeserver: URL) throws -> MatrixCredentials {
        guard let body = try? JSONDecoder().decode(LoginResponse.self, from: data),
              let deviceID = body.deviceID
        else { throw MatrixAccountError.invalidResponse }
        return MatrixCredentials(userID: body.userID, deviceID: deviceID, homeserver: homeserver, accessToken: body.accessToken)
    }

    static func error(from data: Data, status: Int, during operation: MatrixAccountError.Operation) -> MatrixAccountError {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        return .from(status: status, errcode: body?.errcode, softLogout: body?.softLogout ?? false, during: operation)
    }
}

// MARK: - 请求和响应的格式（Matrix 规范 v1.x）

extension MatrixAccountClient {
    struct Flow: Decodable, Equatable {
        var stages: [String]
    }

    struct ErrorBody: Decodable {
        var errcode: String?
        var error: String?
        var flows: [Flow]?
        var session: String?
        var completed: [String]?
        var softLogout: Bool?

        enum CodingKeys: String, CodingKey {
            case errcode, error, flows, session, completed
            case softLogout = "soft_logout"
        }
    }

    private struct WellKnown: Decodable {
        struct Homeserver: Decodable {
            var baseURL: String?
            enum CodingKeys: String, CodingKey { case baseURL = "base_url" }
        }
        var homeserver: Homeserver?
        enum CodingKeys: String, CodingKey { case homeserver = "m.homeserver" }
    }

    private struct AdminFlag: Decodable {
        var admin: Bool
    }

    private struct TokensResponse: Decodable {
        var registrationTokens: [RegistrationToken]
        enum CodingKeys: String, CodingKey { case registrationTokens = "registration_tokens" }
    }

    private struct ResetPasswordBody: Encodable {
        var newPassword: String
        var logoutDevices: Bool
        enum CodingKeys: String, CodingKey {
            case newPassword = "new_password"
            case logoutDevices = "logout_devices"
        }
    }

    private struct LockBody: Encodable {
        var locked: Bool
    }

    private struct DeactivateUserBody: Encodable {
        var erase = false
    }

    private struct UsersPage: Decodable {
        var users: [AdminUserEntry]
        var nextToken: String?
        enum CodingKeys: String, CodingKey { case users, nextToken = "next_token" }
    }

    private struct BackupVersion: Decodable {
        var version: String
    }

    private struct DeleteDevicesBody: Encodable {
        var devices: [String]
        var auth: PasswordAuthBody?
    }

    private struct EventContextResponse: Decodable {
        struct Event: Decodable {
            struct Unsigned: Decodable {
                /// 只看有没有，内容不管。
                var redactedBecause: AnyDecodable?
                enum CodingKeys: String, CodingKey { case redactedBecause = "redacted_because" }
            }
            var type: String
            var sender: String
            var unsigned: Unsigned?
        }
        var event: Event
    }

    /// 什么 JSON 都收、什么都不留：只用来判断某个字段在不在。
    private struct AnyDecodable: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    /// 常驻码：不限次数、不过期（不带那两项就是）。
    private struct KeeperBody: Encodable { var token: String }

    private struct NewTokenBody: Encodable {
        var usesAllowed: Int
        var expiryTime: Int64
        enum CodingKeys: String, CodingKey {
            case usesAllowed = "uses_allowed"
            case expiryTime = "expiry_time"
        }
    }

    private struct VersionsResponse: Decodable {
        var versions: [String]
    }

    private struct AvailableResponse: Decodable {
        var available: Bool
    }

    private struct LoginBody: Encodable {
        struct Identifier: Encodable {
            var type = "m.id.user"
            var user: String
        }
        var type = "m.login.password"
        var identifier: Identifier
        var password: String
        var deviceName: String
        var deviceID: String?

        enum CodingKeys: String, CodingKey {
            case type, identifier, password
            case deviceName = "initial_device_display_name"
            case deviceID = "device_id"
        }
    }

    private struct AuthBody: Encodable {
        struct Email: Encodable {
            var sid: String
            var clientSecret: String
            enum CodingKeys: String, CodingKey {
                case sid
                case clientSecret = "client_secret"
            }
        }

        /// nil：只带 session，问服务器做完了哪几步。
        var type: String?
        var session: String
        var token: String?
        var email: Email?

        enum CodingKeys: String, CodingKey {
            case type, session, token
            case email = "threepid_creds"
        }
    }

    private struct EmailTokenBody: Encodable {
        var clientSecret: String
        var email: String
        var sendAttempt: Int
        enum CodingKeys: String, CodingKey {
            case email
            case clientSecret = "client_secret"
            case sendAttempt = "send_attempt"
        }
    }

    private struct EmailTokenResponse: Decodable { var sid: String }

    private struct EmailCodeBody: Encodable {
        var sid: String
        var clientSecret: String
        var code: String
        enum CodingKeys: String, CodingKey {
            case sid, code
            case clientSecret = "client_secret"
        }
    }

    private struct EmailCodeError: Decodable {
        var errcode: String?
        var triesLeft: Int?
        enum CodingKeys: String, CodingKey {
            case errcode
            case triesLeft = "tries_left"
        }
    }

    private struct RegisterBody: Encodable {
        var username: String
        var password: String
        var deviceName: String
        var auth: AuthBody?

        enum CodingKeys: String, CodingKey {
            case username, password, auth
            case deviceName = "initial_device_display_name"
        }
    }

    private struct EmptyBody: Encodable {}

    private struct DevicesResponse: Decodable {
        struct Device: Decodable {
            var deviceID: String
            var displayName: String?
            var lastSeenIP: String?
            var lastSeenTS: Int64?
            enum CodingKeys: String, CodingKey {
                case deviceID = "device_id"
                case displayName = "display_name"
                case lastSeenIP = "last_seen_ip"
                case lastSeenTS = "last_seen_ts"
            }
        }
        var devices: [Device]
    }

    private struct RenameDeviceBody: Encodable {
        var displayName: String
        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
        }
    }

    private struct DefaultSecretStorageKeyBody: Decodable {
        var key: String?
    }

    private struct PasswordAuthBody: Encodable {
        struct Identifier: Encodable {
            var type = "m.id.user"
            var user: String
        }
        var type = MatrixAccountClient.passwordStage
        var identifier: Identifier
        var password: String
        var session: String?
    }

    private struct DeleteDeviceBody: Encodable {
        var auth: PasswordAuthBody?
    }

    private struct DeactivateBody: Encodable {
        var auth: PasswordAuthBody?
        var erase: Bool
    }

    private struct ChangePasswordBody: Encodable {
        var newPassword: String
        var logoutDevices: Bool
        var auth: PasswordAuthBody?
        enum CodingKeys: String, CodingKey {
            case newPassword = "new_password"
            case logoutDevices = "logout_devices"
            case auth
        }
    }

    private struct LoginResponse: Decodable {
        var userID: String
        var accessToken: String
        var deviceID: String?
        enum CodingKeys: String, CodingKey {
            case userID = "user_id"
            case accessToken = "access_token"
            case deviceID = "device_id"
        }
    }

    private struct WhoAmIResponse: Decodable {
        var userID: String
        enum CodingKeys: String, CodingKey { case userID = "user_id" }
    }
}
